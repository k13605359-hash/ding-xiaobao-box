import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/constants/app_meta.dart';
import '../core/network/proxy_config.dart';
import '../core/network/safe_http_client.dart';
import '../core/security/log_sanitizer.dart';
import '../core/security/security_guard.dart';
import '../data/parsers/subtitle_parser.dart';

/// 播放进度回调（用于观看历史与断点续播，支持异步落盘等待）。
typedef PlaybackProgressCallback = FutureOr<void> Function(
  Duration position,
  Duration duration,
);

/// 应用级单一可复用播放器控制器：
/// - 遵循 media_kit 1.2.6 避坑规范（全局复用单一 Player，防 Windows #1449 重复 dispose）。
/// - 严格收紧 protocolWhitelist 为 ['tcp', 'tls', 'http', 'https', 'crypto']，防恶意 m3u8 借 libmpv 读本机文件。
/// - 显式 ytdl=no，封死 mpv ytdl_hook 换行注入（CVE-2026-123095）。
/// - 交给 libmpv 前预解析 DNS 并 Fail-Closed 校验全部 IP；断流重连前二次复检 DNS 并恢复倍速。
/// - 顺序 stop-before-open 与 owner 隔离 `leavePage(owner)`，杜绝跨片残影、并发 stop 竞态与误杀新片。
/// - 过滤 libmpv 软硬解回退等可恢复告警日志，绝不因非致命 error 日志误杀正常播放流。
class AppPlayerController extends ChangeNotifier with WidgetsBindingObserver {
  AppPlayerController({
    required this.enableNativePlayer,
    HostLookup? hostLookup,
  })  : _hostLookup = hostLookup ?? InternetAddress.lookup,
        _customHostLookup = hostLookup != null {
    WidgetsBinding.instance.addObserver(this);
  }

  static const Duration dnsCheckTimeout = Duration(seconds: 6);
  static const Duration progressReportInterval = Duration(seconds: 5);

  /// libmpv 常见可恢复解码/音频回退日志特征（不应触发断流重连或中断播放）。
  static const List<String> _recoverableLogHints = [
    'hwdec',
    'd3d11va',
    'dxva2',
    'mediacodec',
    'falling back to software',
    'hardware decoding',
    'unsupported pixel format',
  ];

  final bool enableNativePlayer;
  final HostLookup _hostLookup;
  final bool _customHostLookup;

  Player? _player;
  VideoController? _videoController;
  Future<void>? _nativeConfigured;
  final List<StreamSubscription<dynamic>> _subscriptions = [];

  bool _disposed = false;
  bool _manualStop = false;
  bool _wasPlayingBeforePause = false;
  bool _retrying = false;
  bool _opening = false;
  bool _hasNativeStream = false;
  bool _hasPlaybackError = false;
  Future<void>? _pendingStop;
  ({Object? owner, Object token})? _pendingOpen;
  String? _pendingOpenError;
  String? _pendingPlayingError;
  int _retryCount = 0;
  int _openGeneration = 0;
  int _activeGeneration = 0;
  int _completedGeneration = -1;

  bool _isPlaying = false;
  bool _isBuffering = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double _rate = 1.0;
  double _volume = 100.0;
  double _volumeBeforeMute = 100.0;
  String _statusText = '就绪：请从片库选择影片剧集开始播放。';
  String _currentTitle = '';
  String _currentUrlSanitized = '';

  String? _activeCleanUrl;
  Map<String, String> _activeHeaders = const {};
  bool _activeAllowLan = false;

  final List<SubtitleTrack> _subtitleTracks = [];
  SubtitleTrack _selectedSubtitle = SubtitleTrack.no();
  SubtitleTrack? _rememberedSubtitle;
  ({String vtt, String title})? _activeExternalSubtitle;
  bool _awaitingExternalTrackSync = false;
  bool _subtitlesEnabled = true;
  String _externalSubtitleTitle = '';
  String _appliedProxyUrl = '';

  PlaybackProgressCallback? _onProgress;
  VoidCallback? _onCompleted;
  Object? _callbackOwner;
  Future<void>? _pendingProgressFlush;
  Zone? _pendingFlushZone;
  DateTime _lastProgressReport = DateTime.fromMillisecondsSinceEpoch(0);

  VideoController? get videoController => _videoController;
  bool get isPlaying => _isPlaying;
  bool get isBuffering => _isBuffering;
  bool get isOpening => _opening;
  bool get hasPlaybackError => _hasPlaybackError;
  Duration get position => _position;
  Duration get duration => _duration;
  double get rate => _rate;
  double get volume => _volume;
  String get statusText => _statusText;
  String get currentTitle => _currentTitle;
  String get currentUrlSanitized => _currentUrlSanitized;
  bool get hasActiveMedia =>
      !_manualStop &&
      (_currentUrlSanitized.isNotEmpty || _activeCleanUrl != null);
  int get playbackGeneration => _openGeneration;
  List<SubtitleTrack> get subtitleTracks =>
      List<SubtitleTrack>.unmodifiable(_subtitleTracks);
  SubtitleTrack get selectedSubtitle => _selectedSubtitle;
  bool get subtitlesEnabled => _subtitlesEnabled;
  String get externalSubtitleTitle => _externalSubtitleTitle;
  String get appliedProxyUrl => _appliedProxyUrl;

  /// 判断 libmpv 报错日志是否为可恢复软解回退告警。
  @visibleForTesting
  static bool isRecoverableWarning(String error) {
    final lower = error.toLowerCase();
    for (final hint in _recoverableLogHints) {
      if (lower.contains(hint)) {
        return true;
      }
    }
    return false;
  }

  void _ensureInitialized() {
    if (!enableNativePlayer || _disposed || _player != null) {
      return;
    }

    final player = Player(
      configuration: const PlayerConfiguration(
        title: AppMeta.appName,
        bufferSize: 64 * 1024 * 1024,
        protocolWhitelist: ['tcp', 'tls', 'http', 'https', 'crypto'],
      ),
    );
    final controller = VideoController(player);

    final platform = player.platform;
    if (platform is NativePlayer) {
      _nativeConfigured = () async {
        // 安全加固：禁用 ytdl_hook（CVE-2026-123095 换行注入），必须在首次 open 前生效。
        await platform.setProperty('ytdl', 'no');
        await platform.setProperty('network-timeout', '15');
        await platform.setProperty('cache-secs', '30');
        await _applyNativeProxy(platform);
      }();
    }

    _subscriptions.addAll([
      player.stream.playing.listen(_handlePlayingChanged),
      player.stream.buffering.listen((buffering) {
        if (_disposed) return;
        _isBuffering = buffering;
        notifyListeners();
      }),
      player.stream.position.listen((pos) {
        if (_disposed) return;
        if (pos > _position) {
          // 仅在播放进度真正推进时清零重连次数，避免死链瞬态 playing=true 造成无限重连。
          _retryCount = 0;
          _hasPlaybackError = false;
          _pendingOpenError = null;
          _pendingPlayingError = null;
        }
        _position = pos;
        unawaited(_reportProgress());
      }),
      player.stream.duration.listen((dur) {
        if (_disposed) return;
        _duration = dur;
      }),
      player.stream.rate.listen((r) {
        if (_disposed) return;
        _rate = r;
      }),
      player.stream.volume.listen((v) {
        if (_disposed) return;
        _volume = v;
      }),
      player.stream.completed.listen((completed) {
        if (_disposed || !completed) return;
        _handleCompleted();
      }),
      player.stream.error.listen(_handleStreamError),
      player.stream.tracks.listen((tracks) {
        if (_disposed) return;
        final incoming = tracks.subtitle
            .where((t) => t.id != 'auto' && t.id != 'no')
            .toList();
        _subtitleTracks
          ..clear()
          ..addAll(incoming);
        if (_awaitingExternalTrackSync && incoming.isNotEmpty) {
          final title = _externalSubtitleTitle;
          final matched = incoming.lastWhere(
            (t) => title.isNotEmpty && t.title == title,
            orElse: () => incoming.last,
          );
          _selectedSubtitle = matched;
          _rememberedSubtitle = matched;
          _awaitingExternalTrackSync = false;
        }
        notifyListeners();
      }),
      player.stream.track.listen((track) {
        if (_disposed) return;
        final sub = track.subtitle;
        _selectedSubtitle = sub;
        if (sub.id != 'no' && sub.id.isNotEmpty && sub.id != 'auto') {
          SubtitleTrack? matched;
          for (final item in _subtitleTracks) {
            if (item.id == sub.id) {
              matched = item;
              break;
            }
          }
          _rememberedSubtitle = matched ?? sub;
        }
        notifyListeners();
      }),
    ]);

    _player = player;
    _videoController = controller;
  }

  void _handlePlayingChanged(bool playing) {
    if (_disposed) return;
    _isPlaying = playing;
    if (playing) {
      _hasPlaybackError = false;
      _pendingOpenError = null;
      _pendingPlayingError = null;
      if (!_manualStop && _hasNativeStream && _currentUrlSanitized.isNotEmpty) {
        _statusText = '正在播放：$_currentUrlSanitized';
      }
      notifyListeners();
      return;
    }
    if (!_opening) {
      unawaited(_reportProgress(force: true));
      final deferred = _pendingPlayingError;
      _pendingPlayingError = null;
      if (deferred != null && !_manualStop) {
        _hasPlaybackError = true;
        _statusText = '播放异常：$deferred';
        notifyListeners();
        unawaited(_maybeRetryAfterError(deferred));
        return;
      }
    }
    notifyListeners();
  }

  void _handleStreamError(String error) {
    if (_disposed ||
        _manualStop ||
        _pendingStop != null ||
        error.isEmpty ||
        isRecoverableWarning(error)) {
      return;
    }
    final safeError = LogSanitizer.sanitize(error);
    if (_opening) {
      // 起播期暂存致命错误，待 finally 复位 _opening 且未起播时再上报并触发重连。
      _pendingOpenError = safeError;
      return;
    }
    if (_isPlaying) {
      // 播中收到错误时不直接打断正常画面，若紧接着 playing 翻转为 false 则衔接提示与重连。
      _pendingPlayingError = safeError;
      return;
    }
    _hasPlaybackError = true;
    _statusText = '播放异常：$safeError';
    notifyListeners();
    unawaited(_maybeRetryAfterError(safeError));
  }

  /// 串行化原生 `player.stop()`，防止 `leavePage`/`stop` 与新页面 `openRemoteStream` 交错竞态。
  Future<void> _stopNativeSerialized(Player player) {
    final prev = _pendingStop;
    late final Future<void> task;
    task = () async {
      if (prev != null) {
        try {
          await prev;
        } catch (_) {}
      }
      try {
        await player.stop();
      } catch (_) {}
      _hasNativeStream = false;
    }();
    _pendingStop = task;
    task.whenComplete(() {
      if (identical(_pendingStop, task)) {
        _pendingStop = null;
      }
    });
    return task;
  }

  /// 校验并播放远程直链（所有播放入口统一走此方法，确保安全防线不被绕过）。
  ///
  /// 严格顺序：先完成 URL / 直链 / DNS 安全校验（校验不通过绝不误停当前正在播的合法流），
  /// 再刷盘旧进度、顺序停止旧原生流，最后配置请求头并打开新媒体。
  Future<bool> openRemoteStream(
    String rawUrl, {
    String? title,
    Map<String, String> httpHeaders = const {},
    required bool allowLan,
    Duration? startPosition,
    double? rate,
    PlaybackProgressCallback? onProgress,
    VoidCallback? onCompleted,
    Object? callbackOwner,
  }) async {
    if (_disposed) {
      return false;
    }

    final extracted = StreamUrlExtractor.extract(rawUrl);
    final cleanUrl = extracted.url;
    if (cleanUrl.isEmpty) {
      _statusText = '提示：播放地址为空，请先选择有效的剧集。';
      notifyListeners();
      return false;
    }

    final securityCheck = SecurityGuard.checkUrl(cleanUrl, allowLan: allowLan);
    if (!securityCheck.allowed || securityCheck.normalizedUri == null) {
      _statusText = securityCheck.message;
      notifyListeners();
      return false;
    }

    if (!SecurityGuard.isDirectPlayableStreamUrl(cleanUrl)) {
      _statusText = '非标准直链，暂不支持播放。';
      notifyListeners();
      return false;
    }

    final request = (owner: callbackOwner, token: Object());
    _pendingOpen = request;

    // 直连时执行本机 DNS 前置校验（Fail-Closed）；实际走代理时由代理端解析目标域名，
    // 跳过本机 DNS 预检但始终保留上方 SecurityGuard.checkUrl 对 IP 字面量与内网主机的拦截。
    final targetUri = securityCheck.normalizedUri!;
    final host = targetUri.host;
    final proxied = NetworkProxyRuntime.isProxied(targetUri);
    if ((enableNativePlayer || _customHostLookup) &&
        !proxied &&
        !SecurityGuard.isIpLiteral(host)) {
      final dnsCheck = await _checkHostResolution(
        host,
        allowLan: allowLan,
        announceChecking: true,
      );
      if (_disposed || _pendingOpen != request) {
        return false;
      }
      if (!dnsCheck.allowed) {
        _pendingOpen = null;
        _hasPlaybackError = true;
        _statusText = dnsCheck.message;
        notifyListeners();
        return false;
      }
    }

    final mergedHeaders = _normalizeHeaders({
      ...extracted.headers,
      ...httpHeaders,
    });
    final effectiveHeaders = Map<String, String>.unmodifiable({
      'User-Agent': AppMeta.defaultBrowserUserAgent,
      ...mergedHeaders,
    });
    final sanitized = LogSanitizer.sanitize(cleanUrl);

    // 切换前先把上一段播放的进度落盘，再挂接新回调与活跃代次。
    await _reportProgress(force: true);
    if (_disposed || _pendingOpen != request) {
      return false;
    }
    _pendingOpen = null;
    final generation = ++_openGeneration;
    _onProgress = onProgress;
    _onCompleted = onCompleted;
    _callbackOwner = callbackOwner;
    _activeGeneration = generation;
    _completedGeneration = -1;
    _lastProgressReport = DateTime.fromMillisecondsSinceEpoch(0);

    _activeCleanUrl = cleanUrl;
    _activeHeaders = effectiveHeaders;
    _activeAllowLan = allowLan;
    _currentTitle = (title ?? '').trim();
    _currentUrlSanitized = sanitized;
    _manualStop = false;
    _retrying = false;
    _retryCount = 0;
    _hasPlaybackError = false;
    _pendingOpenError = null;
    _pendingPlayingError = null;
    _position = startPosition ?? Duration.zero;
    _duration = Duration.zero;
    _resetSubtitleState();
    if (rate != null) {
      _rate = rate;
    }

    if (!enableNativePlayer) {
      _isPlaying = true;
      _statusText = '当前为测试模式，已校验并接收直链：$sanitized';
      notifyListeners();
      return true;
    }

    _opening = true;
    _isPlaying = false;
    _isBuffering = true;
    try {
      _ensureInitialized();
      _statusText = '正在加载：$sanitized';
      notifyListeners();
      await _nativeConfigured;
      if (_disposed || generation != _openGeneration) return false;

      // 等待前一次 leavePage/stop 正在进行的原生停播完成，避免晚到 stop() 误停新流。
      if (_pendingStop != null) {
        await _pendingStop;
        if (_disposed || generation != _openGeneration) return false;
      }

      // 顺序停止旧流再开新流，彻底避免并发 stop 竞态与上一片尾帧残留。
      if (_hasNativeStream && _player != null) {
        await _stopNativeSerialized(_player!);
        if (_disposed || generation != _openGeneration) return false;
      }

      // 显式写入有效默认浏览器 UA 并重置 referrer，防 CDN 403 与跨片请求头污染。
      final platform = _player!.platform;
      if (platform is NativePlayer) {
        final ua = effectiveHeaders['User-Agent'] ??
            AppMeta.defaultBrowserUserAgent;
        final ref = effectiveHeaders['Referer'] ?? '';
        await platform.setProperty('user-agent', ua);
        await platform.setProperty('referrer', ref);
        await _applyNativeProxy(platform, targetUri: targetUri);
      }
      if (_disposed || generation != _openGeneration) return false;

      final start = (startPosition != null && startPosition > Duration.zero)
          ? startPosition
          : null;
      _pendingOpenError = null;
      _hasNativeStream = true;
      await _player!.open(
        Media(cleanUrl, httpHeaders: effectiveHeaders, start: start),
      );
      if (_disposed || generation != _openGeneration) return false;
      await _player!.setRate(_rate);
      if (_disposed || generation != _openGeneration) return false;
      _isPlaying = _player!.state.playing;
      if (_isPlaying) {
        _statusText = '正在播放：$sanitized';
      }
      return _isPlaying || _pendingOpenError == null;
    } catch (e) {
      if (_disposed || generation != _openGeneration) return false;
      _hasPlaybackError = true;
      _statusText = '启动播放失败：${LogSanitizer.sanitize(e.toString())}';
      notifyListeners();
      return false;
    } finally {
      if (generation == _openGeneration) {
        _opening = false;
        final openErr = _pendingOpenError;
        _pendingOpenError = null;
        if (!_disposed) {
          if (openErr != null && !_manualStop) {
            if (_isPlaying) {
              // 若起播结束瞬间内核仍短暂报 playing=true，交接给播中待处理错误，防止随后停播时漏报。
              _pendingPlayingError = openErr;
              notifyListeners();
            } else {
              _hasPlaybackError = true;
              _statusText = '播放异常：$openErr';
              notifyListeners();
              unawaited(_maybeRetryAfterError(openErr));
            }
          } else {
            notifyListeners();
          }
        }
      }
    }
  }

  /// DNS 前置与重连安全校验（Fail-Closed：超时、异常或空解析结果均拒绝放行）。
  Future<SecurityCheckResult> _checkHostResolution(
    String host, {
    required bool allowLan,
    required bool announceChecking,
  }) async {
    if (announceChecking) {
      _statusText = '正在校验地址安全…';
      notifyListeners();
    }
    try {
      final addresses = await _hostLookup(host).timeout(dnsCheckTimeout);
      return SafeHttpClient.checkResolvedAddresses(
        addresses,
        allowLan: allowLan,
      );
    } on TimeoutException {
      return SecurityCheckResult.block(
        SecurityBlockReason.invalidUrl,
        '域名安全解析超时（${LogSanitizer.sanitize(host)}），已中止播放，请检查网络后重试。',
      );
    } catch (_) {
      return SecurityCheckResult.block(
        SecurityBlockReason.invalidUrl,
        '无法解析播放域名（${LogSanitizer.sanitize(host)}），已中止播放。',
      );
    }
  }

  /// 重连前复检目标 URL 与最新 DNS 解析结果，防 TTL=0 的 DNS Rebinding 指向内网。
  Future<SecurityCheckResult> _verifyReconnectSafety(
    String targetUrl, {
    required bool allowLan,
  }) async {
    final urlCheck = SecurityGuard.checkUrl(targetUrl, allowLan: allowLan);
    if (!urlCheck.allowed || urlCheck.normalizedUri == null) {
      return urlCheck;
    }
    final targetUri = urlCheck.normalizedUri!;
    final host = targetUri.host;
    final proxied = NetworkProxyRuntime.isProxied(targetUri);
    if ((enableNativePlayer || _customHostLookup) &&
        !proxied &&
        !SecurityGuard.isIpLiteral(host)) {
      return _checkHostResolution(
        host,
        allowLan: allowLan,
        announceChecking: false,
      );
    }
    return urlCheck;
  }

  Future<void> _reportProgress({bool force = false}) async {
    final callback = _onProgress;
    if (callback == null || _position <= Duration.zero) {
      return;
    }
    final now = DateTime.now();
    if (!force && now.difference(_lastProgressReport) < progressReportInterval) {
      return;
    }
    _lastProgressReport = now;
    final zone = Zone.current;
    final future = Future<void>.sync(() => callback(_position, _duration));
    _pendingProgressFlush = future;
    _pendingFlushZone = zone;
    try {
      await future;
    } catch (_) {
    } finally {
      if (identical(_pendingProgressFlush, future)) {
        _pendingProgressFlush = null;
        _pendingFlushZone = null;
      }
    }
  }

  /// 立即同步触发最后一次进度保存、解绑页面回调，并等待落盘完成。
  Future<void> flushAndClearCallbacks({Object? owner}) async {
    if (owner != null && _callbackOwner != owner) {
      return;
    }
    final pendingBefore = _pendingProgressFlush;
    final pendingZoneBefore = _pendingFlushZone;
    final flushFuture = _reportProgress(force: true);
    _onProgress = null;
    _onCompleted = null;
    _callbackOwner = null;
    await flushFuture;
    if (pendingBefore != null && identical(pendingZoneBefore, Zone.current)) {
      try {
        await pendingBefore;
      } catch (_) {}
    }
  }

  /// 离开影片详情页时安全释放本页占用的播放会话：
  /// - 若已有新页面接管播放（`owner` 不匹配），绝不误杀新页面的流；
  /// - 否则立即落盘进度、解绑回调、清空状态并彻底 `stop()` 原生内核，杜绝跨片残影与僵尸转圈。
  Future<void> leavePage(Object owner) async {
    if (_disposed) return;
    if (_pendingOpen?.owner == owner) {
      _pendingOpen = null;
      if (_activeGeneration == 0) {
        _hasPlaybackError = false;
        _statusText = '就绪：请从片库选择影片剧集开始播放。';
        notifyListeners();
      }
    }
    if (_callbackOwner != owner) {
      return;
    }
    _manualStop = true;
    _retrying = false;
    _activeGeneration = 0;
    final leaveGeneration = ++_openGeneration;
    _opening = false;
    _hasPlaybackError = false;
    _pendingOpenError = null;
    _pendingPlayingError = null;
    await flushAndClearCallbacks(owner: owner);
    if (_disposed || _openGeneration != leaveGeneration) {
      return;
    }

    _activeCleanUrl = null;
    _currentTitle = '';
    _currentUrlSanitized = '';
    _subtitleTracks.clear();
    _selectedSubtitle = SubtitleTrack.no();
    _externalSubtitleTitle = '';
    _isPlaying = false;
    _isBuffering = false;
    _position = Duration.zero;
    _duration = Duration.zero;
    _statusText = '就绪：请从片库选择影片剧集开始播放。';
    notifyListeners();

    final player = _player;
    if (player != null && _openGeneration == leaveGeneration) {
      await _stopNativeSerialized(player);
    }
  }

  void _handleCompleted() {
    if (_disposed || _manualStop || _retrying || _opening) {
      return;
    }
    if (_pendingOpen != null ||
        ((_pendingOpenError != null ||
                _pendingPlayingError != null ||
                _hasPlaybackError) &&
            _duration == Duration.zero) ||
        _activeGeneration == 0 ||
        _activeGeneration != _openGeneration ||
        _completedGeneration == _openGeneration) {
      return;
    }
    _completedGeneration = _openGeneration;
    if (_duration > Duration.zero) {
      _position = _duration;
    }
    unawaited(_reportProgress(force: true));
    final onCompleted = _onCompleted;
    final expectedGeneration = _openGeneration;
    if (onCompleted != null) {
      scheduleMicrotask(() {
        if (!_disposed &&
            !_manualStop &&
            !_retrying &&
            _pendingOpen == null &&
            _activeGeneration == expectedGeneration &&
            _openGeneration == expectedGeneration) {
          onCompleted();
        }
      });
    }
  }

  /// 测试辅助：模拟内核回报进度。
  @visibleForTesting
  void debugEmitProgress(Duration position, Duration duration) {
    _position = position;
    _duration = duration;
    unawaited(_reportProgress(force: true));
  }

  /// 测试辅助：模拟当前集自然播完。
  @visibleForTesting
  void debugEmitCompleted() => _handleCompleted();

  /// 测试辅助：模拟处于断流自动重连状态。
  @visibleForTesting
  set debugRetrying(bool value) => _retrying = value;

  /// 测试辅助：模拟起播进行中状态（验证快捷键保护与错误暂存）。
  @visibleForTesting
  set debugOpening(bool value) => _opening = value;

  /// 测试辅助：模拟起播结束并结算暂存错误。
  @visibleForTesting
  void debugFinishOpening({bool playing = false}) {
    _opening = false;
    _isPlaying = playing;
    final err = _pendingOpenError;
    _pendingOpenError = null;
    if (err != null && !_manualStop) {
      if (_isPlaying) {
        _pendingPlayingError = err;
        notifyListeners();
      } else {
        _hasPlaybackError = true;
        _statusText = '播放异常：$err';
        notifyListeners();
      }
    }
  }

  /// 测试辅助：模拟内核 stream.error 回调。
  @visibleForTesting
  void debugEmitError(String error) => _handleStreamError(error);

  /// 测试辅助：模拟内核 stream.playing 状态切换。
  @visibleForTesting
  void debugEmitPlaying(bool playing) => _handlePlayingChanged(playing);

  /// 测试辅助：校验当前活跃流重连前的 DNS / URL 安全性。
  @visibleForTesting
  Future<bool> debugVerifyActiveReconnectSafety() async {
    final activeUrl = _activeCleanUrl;
    if (activeUrl == null) {
      return false;
    }
    final res = await _verifyReconnectSafety(
      activeUrl,
      allowLan: _activeAllowLan,
    );
    if (!res.allowed) {
      _statusText = '重连已拦截：${res.message}';
      notifyListeners();
      return false;
    }
    return true;
  }

  Future<void> _maybeRetryAfterError(String safeError) async {
    final activeUrl = _activeCleanUrl;
    final player = _player;
    if (_disposed ||
        _manualStop ||
        _retrying ||
        _opening ||
        activeUrl == null ||
        player == null ||
        _retryCount >= 3) {
      return;
    }

    _retrying = true;
    _retryCount += 1;
    final attempt = _retryCount;
    final generation = _openGeneration;
    final lastPosition = player.state.position;
    final knownDuration = player.state.duration;

    try {
      _hasPlaybackError = true;
      _statusText = '播放中断，正在第 $attempt/3 次重连…（$safeError）';
      notifyListeners();
      await Future<void>.delayed(Duration(seconds: attempt));
      if (_disposed ||
          _manualStop ||
          _isPlaying ||
          _retryCount == 0 ||
          generation != _openGeneration ||
          _activeCleanUrl != activeUrl) {
        return;
      }
      final safety = await _verifyReconnectSafety(
        activeUrl,
        allowLan: _activeAllowLan,
      );
      if (_disposed ||
          _manualStop ||
          _isPlaying ||
          _retryCount == 0 ||
          generation != _openGeneration ||
          _activeCleanUrl != activeUrl) {
        return;
      }
      if (!safety.allowed) {
        _retryCount = 3;
        _hasPlaybackError = true;
        _statusText = '重连已拦截：${safety.message}';
        notifyListeners();
        await _stopNativeSerialized(player);
        return;
      }
      final platform = player.platform;
      if (platform is NativePlayer) {
        await _applyNativeProxy(platform, targetUri: Uri.tryParse(activeUrl));
      }
      if (_disposed ||
          _manualStop ||
          generation != _openGeneration ||
          _activeCleanUrl != activeUrl) {
        return;
      }
      _pendingOpenError = null;
      _pendingPlayingError = null;
      _hasNativeStream = true;
      await player.open(Media(activeUrl, httpHeaders: _activeHeaders));
      if (_disposed ||
          _manualStop ||
          generation != _openGeneration ||
          _activeCleanUrl != activeUrl) {
        return;
      }
      await player.setRate(_rate);
      if (lastPosition > Duration.zero && knownDuration > Duration.zero) {
        await player.seek(lastPosition);
      }
      final ext = _activeExternalSubtitle;
      if (_subtitlesEnabled && ext != null) {
        final track = SubtitleTrack.data(
          ext.vtt,
          title: ext.title,
          language: 'und',
        );
        _selectedSubtitle = track;
        _rememberedSubtitle = track;
        _awaitingExternalTrackSync = true;
        await player.setSubtitleTrack(track);
      }
    } catch (e) {
      if (!_disposed && generation == _openGeneration) {
        _hasPlaybackError = true;
        _statusText = '重连失败：${LogSanitizer.sanitize(e.toString())}';
        notifyListeners();
      }
    } finally {
      _retrying = false;
    }
  }

  Future<void> playOrPause() async {
    if (_opening) return;
    final player = _player;
    if (player == null) {
      _statusText = '提示：当前没有正在播放的媒体，请先选择剧集。';
      notifyListeners();
      return;
    }
    await player.playOrPause();
  }

  Future<void> pause() async {
    final player = _player;
    if (player == null) {
      return;
    }
    await player.pause();
  }

  Future<void> seekRelative(Duration delta) async {
    if (_opening) return;
    final player = _player;
    if (player == null) return;
    var target = player.state.position + delta;
    if (target < Duration.zero) target = Duration.zero;
    final dur = player.state.duration;
    if (dur > Duration.zero && target > dur) target = dur;
    await player.seek(target);
  }

  Future<void> setRate(double rate) async {
    _rate = rate;
    notifyListeners();
    await _player?.setRate(rate);
  }

  Future<void> setVolume(double volume) async {
    _volume = volume.clamp(0.0, 100.0);
    if (_volume > 0) {
      _volumeBeforeMute = _volume;
    }
    notifyListeners();
    await _player?.setVolume(_volume);
  }

  Future<void> toggleMute() async {
    if (_volume > 0) {
      _volumeBeforeMute = _volume;
      await setVolume(0);
    } else {
      await setVolume(_volumeBeforeMute > 0 ? _volumeBeforeMute : 100.0);
    }
  }

  Future<void> stop() async {
    _pendingOpen = null;
    _manualStop = true;
    _retrying = false;
    _activeGeneration = 0;
    final stopGeneration = ++_openGeneration;
    _opening = false;
    _hasPlaybackError = false;
    _pendingOpenError = null;
    _pendingPlayingError = null;
    await flushAndClearCallbacks();
    if (_disposed || _openGeneration != stopGeneration) {
      return;
    }
    _isPlaying = false;
    _isBuffering = false;
    _activeCleanUrl = null;
    _currentUrlSanitized = '';
    _resetSubtitleState();
    _statusText = '已停止播放。';
    notifyListeners();

    final player = _player;
    if (player != null && _openGeneration == stopGeneration) {
      await _stopNativeSerialized(player);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final player = _player;
    if (_disposed || player == null) {
      return;
    }
    if (state == AppLifecycleState.paused) {
      _wasPlayingBeforePause = _isPlaying;
      unawaited(_reportProgress(force: true));
      unawaited(player.pause());
    } else if (state == AppLifecycleState.resumed && _wasPlayingBeforePause) {
      _wasPlayingBeforePause = false;
      final duration = player.state.duration;
      final position = player.state.position;
      if (duration > Duration.zero) {
        unawaited(player.play().then((_) => player.seek(position)));
      } else if (_activeCleanUrl != null) {
        unawaited(
          openRemoteStream(
            _activeCleanUrl!,
            title: _currentTitle,
            httpHeaders: _activeHeaders,
            allowLan: _activeAllowLan,
            onProgress: _onProgress,
            onCompleted: _onCompleted,
            callbackOwner: _callbackOwner,
          ),
        );
      }
    }
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    await disposeOnce();
    return AppExitResponse.exit;
  }

  /// 幂等释放（退出前先等待进度刷盘与 stop 再 dispose，避免 Windows #1449 重复 dispose）。
  Future<void> disposeOnce() async {
    if (_disposed) {
      return;
    }
    final flushFuture = flushAndClearCallbacks();
    _disposed = true;
    _activeGeneration = 0;
    _opening = false;
    WidgetsBinding.instance.removeObserver(this);
    await flushFuture;

    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    _subscriptions.clear();

    final player = _player;
    _player = null;
    _videoController = null;
    _hasNativeStream = false;
    if (player != null) {
      try {
        await player.stop();
      } catch (_) {}
      try {
        await player.dispose();
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    unawaited(disposeOnce());
    super.dispose();
  }

  void _resetSubtitleState() {
    _subtitleTracks.clear();
    _selectedSubtitle = SubtitleTrack.no();
    _rememberedSubtitle = null;
    _externalSubtitleTitle = '';
    _activeExternalSubtitle = null;
    _awaitingExternalTrackSync = false;
  }

  /// 代理变更后写入播放内核（按当前目标流动态切换 stream-lavf-o 与 demuxer-lavf-o），
  /// 新请求与下次起播即生效。
  Future<void> applyNetworkProxy() async {
    final targetUri =
        _activeCleanUrl != null ? Uri.tryParse(_activeCleanUrl!) : null;
    final player = _player;
    if (player == null) {
      _appliedProxyUrl = NetworkProxyRuntime.mediaKitProxyUrlFor(targetUri);
      notifyListeners();
      return;
    }
    final platform = player.platform;
    if (platform is NativePlayer) {
      await _applyNativeProxy(platform, targetUri: targetUri);
      notifyListeners();
    } else {
      _appliedProxyUrl = NetworkProxyRuntime.mediaKitProxyUrlFor(targetUri);
      notifyListeners();
    }
  }

  Future<bool> _applyNativeProxy(
    NativePlayer platform, {
    Uri? targetUri,
  }) async {
    final proxy = NetworkProxyRuntime.mediaKitProxyUrlFor(targetUri);
    final streamLavf = NetworkProxyRuntime.mediaKitLavfOptionsFor(targetUri);
    final demuxerLavf =
        NetworkProxyRuntime.mediaKitDemuxerLavfOptionsFor(targetUri);
    var ok = true;
    try {
      await platform.setProperty('http-proxy', proxy);
    } catch (_) {
      ok = false;
    }
    try {
      // 不走代理时写入 http_proxy=none（非空值可随 ffio_copy_url_options 透传至 HLS 分片），
      // 彻底覆盖进程内 http_proxy / https_proxy 环境变量。
      await platform.setProperty('stream-lavf-o', streamLavf);
    } catch (_) {
      ok = false;
    }
    try {
      // 方案 A 动态切换 demuxer-lavf-o：仅实际走代理时允许 httpproxy，直连切回严格白名单；
      // 绝不放行 file / data / ftp / smb。
      await platform.setProperty('demuxer-lavf-o', demuxerLavf);
    } catch (_) {
      ok = false;
    }
    if (ok) {
      _appliedProxyUrl = proxy;
    }
    return ok;
  }

  Future<void> setSubtitlesEnabled(bool enabled) async {
    _subtitlesEnabled = enabled;
    if (!enabled) {
      _selectedSubtitle = SubtitleTrack.no();
      notifyListeners();
      await _player?.setSubtitleTrack(SubtitleTrack.no());
      return;
    }
    // 优先复用已同步的 mpv 数字 id 轨道（零新增临时文件，避免 FIX-06/09 冲突）。
    final remembered = _rememberedSubtitle;
    if (remembered != null &&
        remembered.id != 'no' &&
        remembered.id.isNotEmpty &&
        (!enableNativePlayer ||
            _subtitleTracks.any((t) => t.id == remembered.id))) {
      _selectedSubtitle = remembered;
      notifyListeners();
      await _player?.setSubtitleTrack(remembered);
      return;
    }
    // 仅当重连清轨或尚无有效数字 id 时才重挂外挂字幕。
    final ext = _activeExternalSubtitle;
    if (ext != null) {
      final track = SubtitleTrack.data(
        ext.vtt,
        title: ext.title,
        language: 'und',
      );
      _selectedSubtitle = track;
      _rememberedSubtitle = track;
      _awaitingExternalTrackSync = true;
      notifyListeners();
      await _player?.setSubtitleTrack(track);
      return;
    }
    notifyListeners();
    await _player?.setSubtitleTrack(SubtitleTrack.auto());
  }

  Future<void> selectSubtitleTrack(SubtitleTrack track) async {
    _selectedSubtitle = track;
    _subtitlesEnabled = track.id != 'no';
    if (track.id != 'no' && track.id.isNotEmpty) {
      _rememberedSubtitle = track;
    }
    notifyListeners();
    await _player?.setSubtitleTrack(track);
  }

  /// 加载已规范为 WebVTT / SRT 的字幕文本（不把远程 URL 直接交给播放内核）。
  /// 返回 true 表示已成功写入播放器（或测试模式已受理）；原生模式下无就绪播放器或无活动媒体时返回 false。
  Future<bool> loadExternalSubtitleData(
    String raw, {
    String title = '外部字幕',
  }) async {
    if (enableNativePlayer && (_player == null || !hasActiveMedia)) {
      return false;
    }
    final vtt = SubtitleParser.toWebVtt(raw);
    final track = SubtitleTrack.data(vtt, title: title, language: 'und');
    _externalSubtitleTitle = title;
    _activeExternalSubtitle = (vtt: vtt, title: title);
    _selectedSubtitle = track;
    _rememberedSubtitle = track;
    _subtitlesEnabled = true;
    _awaitingExternalTrackSync = true;
    if (!_subtitleTracks.any((t) => t.title == title && t.id == track.id)) {
      _subtitleTracks.add(track);
    }
    notifyListeners();
    await _player?.setSubtitleTrack(track);
    return true;
  }

  /// 测试辅助：注入内置字幕轨列表。
  @visibleForTesting
  void debugSetSubtitleTracks(List<SubtitleTrack> tracks) {
    _subtitleTracks
      ..clear()
      ..addAll(tracks);
    notifyListeners();
  }

  static Map<String, String> _normalizeHeaders(Map<String, String> raw) {
    if (raw.isEmpty) {
      return const {};
    }
    final normalized = <String, String>{};
    raw.forEach((key, value) {
      final cleanKey = key.replaceAll(RegExp(r'[\r\n\0]'), '').trim();
      final cleanValue = value.replaceAll(RegExp(r'[\r\n\0]'), '').trim();
      if (cleanKey.isEmpty || cleanValue.isEmpty) {
        return;
      }
      final lower = cleanKey.toLowerCase();
      if (lower == 'user-agent') {
        normalized['User-Agent'] = cleanValue;
      } else if (lower == 'referer' || lower == 'referrer') {
        normalized['Referer'] = cleanValue;
      } else {
        normalized[cleanKey] = cleanValue;
      }
    });
    return Map<String, String>.unmodifiable(normalized);
  }
}
