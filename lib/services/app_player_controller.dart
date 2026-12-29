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
    this.externalSyncTimeout = const Duration(seconds: 3),
    this.requireExternalTrackSyncForTest = false,
    this.proxyApplyOverrideForTest,
  })  : _hostLookup = hostLookup ?? InternetAddress.lookup,
        _customHostLookup = hostLookup != null {
    WidgetsBinding.instance.addObserver(this);
  }

  static const Duration dnsCheckTimeout = Duration(seconds: 6);
  static const Duration progressReportInterval = Duration(seconds: 5);

  /// 外挂字幕原生轨道同步等待超时（单测可缩短以直接覆盖超时回滚与并发切轨）。
  final Duration externalSyncTimeout;

  /// 测试模式下强制开启原生轨道同步确认流程，用于单测直接验证 P1-B / P1-C / P2-A。
  @visibleForTesting
  final bool requireExternalTrackSyncForTest;

  /// 测试辅助：可控异步代理应用回调，用于直接验证 A→B→A 快速切换的序号保护（P1-A）。
  @visibleForTesting
  final Future<bool> Function(ProxyResolution resolution)?
      proxyApplyOverrideForTest;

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
  bool _mediaReady = false;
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
  bool Function()? _activeAllowLanProvider;

  final List<SubtitleTrack> _subtitleTracks = [];
  SubtitleTrack _selectedSubtitle = SubtitleTrack.no();
  SubtitleTrack? _rememberedSubtitle;
  ({
    String vtt,
    String title,
    String baseTitle,
    String? syncedTrackId,
  })? _activeExternalSubtitle;
  final Map<String, ({String vtt, String baseTitle, String nativeTitle})>
      _externalByTrackId = {};
  final Set<String> _usedExternalTitles = {};
  ({
    String externalTitle,
    ({
      String vtt,
      String title,
      String baseTitle,
      String? syncedTrackId,
    })? activeExternal,
    SubtitleTrack selected,
    SubtitleTrack? remembered,
    bool enabled,
  })? _pendingRollbackSnapshot;
  Set<String> _preExternalTrackIds = const {};
  bool _awaitingExternalTrackSync = false;
  Completer<bool>? _externalSyncCompleter;
  int _externalLoadSeq = 0;
  bool _subtitlesEnabled = true;
  String _externalSubtitleTitle = '';
  String _appliedProxyUrl = '';
  int _proxyApplySeq = 0;
  NetworkProxySettings? _lastAppliedProxySettings;
  ({
    NetworkProxySettings settings,
    Uri? targetUri,
    Future<bool> future,
  })? _inflightProxyApply;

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
      !_opening &&
      !_hasPlaybackError &&
      (_currentUrlSanitized.isNotEmpty || _activeCleanUrl != null) &&
      (!enableNativePlayer || (_hasNativeStream && _mediaReady));
  int get playbackGeneration => _openGeneration;
  List<SubtitleTrack> get subtitleTracks =>
      List<SubtitleTrack>.unmodifiable(_subtitleTracks);
  SubtitleTrack get selectedSubtitle => _selectedSubtitle;
  bool get subtitlesEnabled => _subtitlesEnabled;
  String get externalSubtitleTitle => _externalSubtitleTitle;
  String get appliedProxyUrl => _appliedProxyUrl;
  @visibleForTesting
  NetworkProxySettings? get lastAppliedProxySettings =>
      _lastAppliedProxySettings;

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
        if (dur > Duration.zero && _hasNativeStream && !_manualStop) {
          _mediaReady = true;
          notifyListeners();
        }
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
        if (_hasNativeStream &&
            !_manualStop &&
            (tracks.video.any((t) => t.id != 'auto' && t.id != 'no') ||
                tracks.audio.any((t) => t.id != 'auto' && t.id != 'no'))) {
          _mediaReady = true;
        }
        final incoming = tracks.subtitle
            .where((t) => t.id != 'auto' && t.id != 'no')
            .toList();
        _handleNativeSubtitleTracks(incoming);
      }),
      player.stream.track.listen((track) {
        if (_disposed) return;
        final sub = track.subtitle;
        // 等待外挂字幕数字 ID 同步期间，忽略 data 正文临时事件回写覆盖。
        if (!_awaitingExternalTrackSync || sub.id == 'no') {
          _selectedSubtitle = sub;
        }
        if (sub.id != 'no' && sub.id.isNotEmpty && sub.id != 'auto') {
          SubtitleTrack? matched;
          for (final item in _subtitleTracks) {
            if (item.id == sub.id) {
              matched = item;
              break;
            }
          }
          if (matched != null) {
            _rememberedSubtitle = matched;
          }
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
      if (_hasNativeStream && !_manualStop) {
        _mediaReady = true;
      }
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
      _mediaReady = false;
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
    bool Function()? allowLanProvider,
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

    final liveAllowLan = allowLanProvider?.call() ?? allowLan;
    final securityCheck =
        SecurityGuard.checkUrl(cleanUrl, allowLan: liveAllowLan);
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

    // 使用唯一代理裁决源，保证 DNS 预检与 libmpv 实际通道 100% 一致（P0-A）。
    final targetUri = securityCheck.normalizedUri!;
    final host = targetUri.host;
    final proxyResolution = NetworkProxyRuntime.resolveFor(targetUri);
    var resolvedAddresses = const <InternetAddress>[];
    if ((enableNativePlayer || _customHostLookup) &&
        !proxyResolution.isProxied &&
        !SecurityGuard.isIpLiteral(host)) {
      final dnsLookupRes = await _checkHostResolution(
        host,
        allowLan: allowLanProvider?.call() ?? liveAllowLan,
        allowLanProvider: allowLanProvider,
        announceChecking: true,
      );
      if (_disposed || _pendingOpen != request) {
        return false;
      }
      if (!dnsLookupRes.result.allowed) {
        _pendingOpen = null;
        _hasPlaybackError = true;
        _statusText = dnsLookupRes.result.message;
        notifyListeners();
        return false;
      }
      resolvedAddresses = dnsLookupRes.addresses;
      // DNS 返回后再核对一次实时局域网开关与解析到的 IP（P0-B）。
      final postDnsAllowLan = allowLanProvider?.call() ?? liveAllowLan;
      if (!postDnsAllowLan) {
        final recheck =
            SecurityGuard.checkUrl(cleanUrl, allowLan: false);
        if (!recheck.allowed) {
          _pendingOpen = null;
          _hasPlaybackError = true;
          _statusText = recheck.message;
          notifyListeners();
          return false;
        }
        if (resolvedAddresses.isNotEmpty) {
          final ipRecheck = SafeHttpClient.checkResolvedAddresses(
            resolvedAddresses,
            allowLan: false,
          );
          if (!ipRecheck.allowed) {
            _pendingOpen = null;
            _hasPlaybackError = true;
            _statusText = ipRecheck.message;
            notifyListeners();
            return false;
          }
        }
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
    // 落盘异步等待后复核一次实时局域网权限与已解析 IP（P0-B）。
    final postFlushAllowLan = allowLanProvider?.call() ?? liveAllowLan;
    if (!postFlushAllowLan) {
      final postFlushCheck = SecurityGuard.checkUrl(cleanUrl, allowLan: false);
      if (!postFlushCheck.allowed) {
        _pendingOpen = null;
        _hasPlaybackError = true;
        _statusText = postFlushCheck.message;
        notifyListeners();
        return false;
      }
      if (resolvedAddresses.isNotEmpty) {
        final ipCheck = SafeHttpClient.checkResolvedAddresses(
          resolvedAddresses,
          allowLan: false,
        );
        if (!ipCheck.allowed) {
          _pendingOpen = null;
          _hasPlaybackError = true;
          _statusText = ipCheck.message;
          notifyListeners();
          return false;
        }
      }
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
    _activeAllowLan = allowLanProvider?.call() ?? allowLan;
    _activeAllowLanProvider = allowLanProvider;
    _currentTitle = (title ?? '').trim();
    _currentUrlSanitized = sanitized;
    _manualStop = false;
    _retrying = false;
    _retryCount = 0;
    _hasPlaybackError = false;
    _mediaReady = false;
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
        final proxyOk = await _applyNativeProxy(
          platform,
          targetUri: targetUri,
          resolution: proxyResolution,
        );
        // 必须在写入失败状态前先核对播放代次，防旧请求污染新剧集状态。
        if (_disposed || generation != _openGeneration) return false;
        if (!proxyOk) {
          _hasPlaybackError = true;
          _hasNativeStream = false;
          _mediaReady = false;
          _statusText = '播放内核安全代理/白名单配置失败，已中止播放。';
          notifyListeners();
          return false;
        }
        _appliedProxyUrl = proxyResolution.mediaKitProxyUrl;
      }
      if (_disposed || generation != _openGeneration) return false;

      // 最终调用原生 open 前再复核一次实时局域网权限与已解析 IP，彻底堵住初始化/停旧流窗口（P0-B）。
      final preOpenAllowLan = allowLanProvider?.call() ?? _activeAllowLan;
      if (!preOpenAllowLan) {
        final preOpenCheck = SecurityGuard.checkUrl(cleanUrl, allowLan: false);
        if (!preOpenCheck.allowed) {
          _hasPlaybackError = true;
          _hasNativeStream = false;
          _mediaReady = false;
          _statusText = preOpenCheck.message;
          notifyListeners();
          return false;
        }
        if (resolvedAddresses.isNotEmpty) {
          final ipCheck = SafeHttpClient.checkResolvedAddresses(
            resolvedAddresses,
            allowLan: false,
          );
          if (!ipCheck.allowed) {
            _hasPlaybackError = true;
            _hasNativeStream = false;
            _mediaReady = false;
            _statusText = ipCheck.message;
            notifyListeners();
            return false;
          }
        }
      }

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
        _mediaReady = true;
        _statusText = '正在播放：$sanitized';
      }
      return _isPlaying || _pendingOpenError == null;
    } catch (e) {
      if (_disposed || generation != _openGeneration) return false;
      _hasPlaybackError = true;
      _hasNativeStream = false;
      _mediaReady = false;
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
  /// 返回解析到的 IP 列表，供后续异步等待结束后二次复核实时局域网权限（P0-B）。
  Future<({SecurityCheckResult result, List<InternetAddress> addresses})>
      _checkHostResolution(
    String host, {
    required bool allowLan,
    bool Function()? allowLanProvider,
    required bool announceChecking,
  }) async {
    if (announceChecking) {
      _statusText = '正在校验地址安全…';
      notifyListeners();
    }
    try {
      final addresses = await _hostLookup(host).timeout(dnsCheckTimeout);
      // DNS 返回后再实时读取局域网开关，防止解析等待期间权限已撤销（P0-B）。
      final liveAllowLan = allowLanProvider?.call() ?? allowLan;
      return (
        result: SafeHttpClient.checkResolvedAddresses(
          addresses,
          allowLan: liveAllowLan,
        ),
        addresses: addresses,
      );
    } on TimeoutException {
      return (
        result: SecurityCheckResult.block(
          SecurityBlockReason.invalidUrl,
          '域名安全解析超时（${LogSanitizer.sanitize(host)}），已中止播放，请检查网络后重试。',
        ),
        addresses: const <InternetAddress>[],
      );
    } catch (_) {
      return (
        result: SecurityCheckResult.block(
          SecurityBlockReason.invalidUrl,
          '无法解析播放域名（${LogSanitizer.sanitize(host)}），已中止播放。',
        ),
        addresses: const <InternetAddress>[],
      );
    }
  }

  /// 重连前复检目标 URL 与最新 DNS 解析结果，防 TTL=0 的 DNS Rebinding 指向内网。
  Future<({SecurityCheckResult result, List<InternetAddress> addresses})>
      _verifyReconnectSafety(
    String targetUrl, {
    required bool allowLan,
    bool Function()? allowLanProvider,
  }) async {
    final liveAllowLan = allowLanProvider?.call() ?? allowLan;
    final urlCheck = SecurityGuard.checkUrl(targetUrl, allowLan: liveAllowLan);
    if (!urlCheck.allowed || urlCheck.normalizedUri == null) {
      return (result: urlCheck, addresses: const <InternetAddress>[]);
    }
    final targetUri = urlCheck.normalizedUri!;
    final host = targetUri.host;
    final proxyResolution = NetworkProxyRuntime.resolveFor(targetUri);
    if ((enableNativePlayer || _customHostLookup) &&
        !proxyResolution.isProxied &&
        !SecurityGuard.isIpLiteral(host)) {
      return _checkHostResolution(
        host,
        allowLan: liveAllowLan,
        allowLanProvider: allowLanProvider,
        announceChecking: false,
      );
    }
    return (result: urlCheck, addresses: const <InternetAddress>[]);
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
    _resetSubtitleState();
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
      allowLan: _activeAllowLanProvider?.call() ?? _activeAllowLan,
      allowLanProvider: _activeAllowLanProvider,
    );
    if (!res.result.allowed) {
      _statusText = '重连已拦截：${res.result.message}';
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
      final liveAllowLan = _activeAllowLanProvider?.call() ?? _activeAllowLan;
      final reconnectUri = Uri.tryParse(activeUrl);
      final reconnectProxy = NetworkProxyRuntime.resolveFor(reconnectUri);
      final safetyCheck = await _verifyReconnectSafety(
        activeUrl,
        allowLan: liveAllowLan,
        allowLanProvider: _activeAllowLanProvider,
      );
      if (_disposed ||
          _manualStop ||
          _isPlaying ||
          _retryCount == 0 ||
          generation != _openGeneration ||
          _activeCleanUrl != activeUrl) {
        return;
      }
      if (!safetyCheck.result.allowed) {
        _retryCount = 3;
        _hasPlaybackError = true;
        _statusText = '重连已拦截：${safetyCheck.result.message}';
        notifyListeners();
        await _stopNativeSerialized(player);
        return;
      }
      final platform = player.platform;
      if (platform is NativePlayer) {
        final proxyOk = await _applyNativeProxy(
          platform,
          targetUri: reconnectUri,
          resolution: reconnectProxy,
        );
        // 必须先复核播放代次再处理失败，避免旧重连失败误停已接管播放器的新剧集！
        if (_disposed ||
            _manualStop ||
            generation != _openGeneration ||
            _activeCleanUrl != activeUrl) {
          return;
        }
        if (!proxyOk) {
          _retryCount = 3;
          _hasPlaybackError = true;
          _statusText = '重连安全白名单配置失败，已中止重连。';
          notifyListeners();
          await _stopNativeSerialized(player);
          return;
        }
        _appliedProxyUrl = reconnectProxy.mediaKitProxyUrl;
      }
      if (_disposed ||
          _manualStop ||
          generation != _openGeneration ||
          _activeCleanUrl != activeUrl) {
        return;
      }
      // 最终 player.open() 前再复核一次实时局域网权限与已解析 IP（P0-B）。
      final preOpenAllowLan =
          _activeAllowLanProvider?.call() ?? _activeAllowLan;
      if (!preOpenAllowLan) {
        final urlRecheck = SecurityGuard.checkUrl(activeUrl, allowLan: false);
        final ipRecheck = safetyCheck.addresses.isEmpty
            ? null
            : SafeHttpClient.checkResolvedAddresses(
                safetyCheck.addresses,
                allowLan: false,
              );
        if (!urlRecheck.allowed || (ipRecheck != null && !ipRecheck.allowed)) {
          final reason =
              !urlRecheck.allowed ? urlRecheck.message : ipRecheck!.message;
          _retryCount = 3;
          _hasPlaybackError = true;
          _statusText = '重连已拦截：$reason';
          notifyListeners();
          await _stopNativeSerialized(player);
          return;
        }
      }
      _pendingOpenError = null;
      _pendingPlayingError = null;
      _hasNativeStream = true;
      // 重连会清空原生轨道列表，同步清空旧轨道 ID 映射防重连后与内置轨 ID 冲突（P2-B）。
      final confirmedExt =
          _awaitingExternalTrackSync ? null : _activeExternalSubtitle;
      _completeExternalSync(false);
      _pendingRollbackSnapshot = null;
      _awaitingExternalTrackSync = false;
      _externalByTrackId.clear();
      _subtitleTracks.clear();
      _usedExternalTitles.clear();
      _rememberedSubtitle = null;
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
      if (_subtitlesEnabled && confirmedExt != null) {
        _preExternalTrackIds = _subtitleTracks.map((t) => t.id).toSet();
        _usedExternalTitles.add(confirmedExt.title);
        final track = SubtitleTrack.data(
          confirmedExt.vtt,
          title: confirmedExt.title,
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
            allowLan: _activeAllowLanProvider?.call() ?? _activeAllowLan,
            allowLanProvider: _activeAllowLanProvider,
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
    _mediaReady = false;
    _completeExternalSync(false);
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

  void _completeExternalSync(bool confirmed) {
    final completer = _externalSyncCompleter;
    _externalSyncCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete(confirmed);
    }
  }

  void _handleNativeSubtitleTracks(List<SubtitleTrack> incoming) {
    _subtitleTracks
      ..clear()
      ..addAll(incoming);
    if (_awaitingExternalTrackSync && incoming.isNotEmpty) {
      final ext = _activeExternalSubtitle;
      final title = (ext?.title ?? _externalSubtitleTitle).trim();
      // 严格只认本次加载后新增且标题精确匹配的真实轨道，彻底取消任何盲选回退（P1-B / P2-A）。
      final added = incoming
          .where((t) => !_preExternalTrackIds.contains(t.id))
          .toList();
      SubtitleTrack? matched;
      if (added.isNotEmpty && title.isNotEmpty) {
        for (final t in added.reversed) {
          if ((t.title ?? '').trim() == title) {
            matched = t;
            break;
          }
        }
      }
      if (matched != null) {
        _selectedSubtitle = matched;
        _rememberedSubtitle = matched;
        if (ext != null) {
          _activeExternalSubtitle = (
            vtt: ext.vtt,
            title: ext.title,
            baseTitle: ext.baseTitle,
            syncedTrackId: matched.id,
          );
          _externalByTrackId[matched.id] = (
            vtt: ext.vtt,
            baseTitle: ext.baseTitle,
            nativeTitle: ext.title,
          );
        }
        _pendingRollbackSnapshot = null;
        _awaitingExternalTrackSync = false;
        _completeExternalSync(true);
      }
    }
    notifyListeners();
  }

  void _resetSubtitleState() {
    _completeExternalSync(false);
    _externalLoadSeq += 1;
    _pendingRollbackSnapshot = null;
    _subtitleTracks.clear();
    _selectedSubtitle = SubtitleTrack.no();
    _rememberedSubtitle = null;
    _externalSubtitleTitle = '';
    _activeExternalSubtitle = null;
    _externalByTrackId.clear();
    _usedExternalTitles.clear();
    _preExternalTrackIds = const {};
    _awaitingExternalTrackSync = false;
  }

  /// 校验原生内核回读的代理与协议白名单属性（Fail-Closed，P1-A）：
  /// - 仅解析 `protocol_whitelist=` 值本身，避免代理域名含 `data`/`file` 误判；
  /// - 要求 `demuxer-lavf-o` 非空且明确包含 `protocol_whitelist=`；
  /// - 直连时严禁出现 `httpproxy`，任何时候严禁出现 `file`/`data`/`ftp`/`smb` 等非白名单协议；
  /// - 同步核验 `http-proxy` 与 `stream-lavf-o` 中的 `http_proxy=` 选项一致。
  @visibleForTesting
  static bool verifyNativeProxyReadback({
    required ProxyResolution expected,
    required String actualHttpProxy,
    required String actualStreamLavf,
    required String actualDemuxerLavf,
  }) {
    final expectedProxy = expected.mediaKitProxyUrl;
    if (actualHttpProxy.trim() != expectedProxy) {
      return false;
    }
    final expectedStreamVal =
        expected.isProxied ? expectedProxy : 'none';
    final normalizedStream =
        actualStreamLavf.replaceAll('"', '').replaceAll("'", '');
    final streamProxyPattern = RegExp(
      '(?:^|,)http_proxy=${RegExp.escape(expectedStreamVal)}(?:,|\$)',
    );
    if (!streamProxyPattern.hasMatch(normalizedStream)) {
      return false;
    }
    if (actualDemuxerLavf.trim().isEmpty) {
      return false;
    }
    final match = RegExp(
      r'protocol_whitelist=([^=]+?)(?:,(?:seg_max_retry|strict|allowed_extensions|http_proxy)=|$)',
      caseSensitive: false,
    ).firstMatch(actualDemuxerLavf);
    if (match == null) {
      return false;
    }
    final rawList = (match.group(1) ?? '')
        .replaceAll('[', '')
        .replaceAll(']', '')
        .replaceAll('"', '')
        .replaceAll("'", '')
        .trim();
    if (rawList.isEmpty) {
      return false;
    }
    final tokens = rawList
        .split(',')
        .map((e) => e.trim().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toList();
    if (tokens.isEmpty) {
      return false;
    }
    final allowed = expected.isProxied
        ? const {'tcp', 'tls', 'http', 'https', 'crypto', 'httpproxy'}
        : const {'tcp', 'tls', 'http', 'https', 'crypto'};
    for (final token in tokens) {
      if (!allowed.contains(token)) {
        return false;
      }
    }
    if (!tokens.contains('http') || !tokens.contains('https')) {
      return false;
    }
    if (expected.isProxied && !tokens.contains('httpproxy')) {
      return false;
    }
    // 同步核验 demuxer-lavf-o 自身的 http_proxy= 值与预期一致（P1-A：防代理模式下残留 http_proxy=none）。
    final normalizedDemuxer =
        actualDemuxerLavf.replaceAll('"', '').replaceAll("'", '');
    if (!streamProxyPattern.hasMatch(normalizedDemuxer)) {
      return false;
    }
    return true;
  }

  /// 代理变更后写入播放内核（按当前目标流动态切换 stream-lavf-o 与 demuxer-lavf-o），
  /// 内部统一串行代次保护与同目标并发合并，彻底杜绝 A→B→A 快速切换时旧结果回写污染（P1-A）。
  Future<bool> applyNetworkProxy() {
    final targetUri =
        _activeCleanUrl != null ? Uri.tryParse(_activeCleanUrl!) : null;
    final expectedSettings = NetworkProxyRuntime.current;
    final inflight = _inflightProxyApply;
    if (inflight != null &&
        inflight.settings == expectedSettings &&
        inflight.targetUri == targetUri) {
      return inflight.future;
    }
    final seq = ++_proxyApplySeq;
    final res = NetworkProxyRuntime.resolveFor(targetUri);
    final future = _runNetworkProxyApply(
      seq: seq,
      expectedSettings: expectedSettings,
      targetUri: targetUri,
      resolution: res,
    );
    final entry = (
      settings: expectedSettings,
      targetUri: targetUri,
      future: future,
    );
    _inflightProxyApply = entry;
    future.whenComplete(() {
      if (identical(_inflightProxyApply, entry)) {
        _inflightProxyApply = null;
      }
    });
    return future;
  }

  Future<bool> _runNetworkProxyApply({
    required int seq,
    required NetworkProxySettings expectedSettings,
    required Uri? targetUri,
    required ProxyResolution resolution,
  }) async {
    bool ok;
    if (proxyApplyOverrideForTest != null) {
      try {
        ok = await proxyApplyOverrideForTest!(resolution);
      } catch (_) {
        ok = false;
      }
    } else {
      final player = _player;
      final platform = player?.platform;
      if (player == null || platform is! NativePlayer) {
        ok = true;
      } else {
        ok = await _applyNativeProxy(
          platform,
          targetUri: targetUri,
          resolution: resolution,
        );
      }
    }
    // 严格核对代次与最新配置：已被更新切换（如 A→B→A）取代的迟到结果绝不写回状态。
    if (_disposed ||
        seq != _proxyApplySeq ||
        NetworkProxyRuntime.current != expectedSettings) {
      return false;
    }
    if (ok) {
      _appliedProxyUrl = resolution.mediaKitProxyUrl;
      _lastAppliedProxySettings = expectedSettings;
    } else {
      _statusText = '代理或安全白名单写入播放内核失败，下次起播前将强制校验并拦截。';
    }
    notifyListeners();
    return ok;
  }

  Future<bool> _applyNativeProxy(
    NativePlayer platform, {
    Uri? targetUri,
    ProxyResolution? resolution,
  }) async {
    final res = resolution ?? NetworkProxyRuntime.resolveFor(targetUri);
    final proxy = res.mediaKitProxyUrl;
    final streamLavf = NetworkProxyRuntime.mediaKitLavfOptionsFor(
      targetUri,
      resolution: res,
    );
    final demuxerLavf = NetworkProxyRuntime.mediaKitDemuxerLavfOptionsFor(
      targetUri,
      resolution: res,
    );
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
      // 回读确认三项关键属性与安全白名单均已被原生内核接受（Fail-Closed，P1-A）。
      try {
        final actualProxy = await platform.getProperty('http-proxy');
        final actualStreamLavf = await platform.getProperty('stream-lavf-o');
        final actualDemuxer = await platform.getProperty('demuxer-lavf-o');
        ok = verifyNativeProxyReadback(
          expected: res,
          actualHttpProxy: actualProxy,
          actualStreamLavf: actualStreamLavf,
          actualDemuxerLavf: actualDemuxer,
        );
      } catch (_) {
        ok = false;
      }
    }
    return ok;
  }

  Future<void> setSubtitlesEnabled(bool enabled) async {
    _externalLoadSeq += 1;
    _completeExternalSync(false);
    _pendingRollbackSnapshot = null;
    _awaitingExternalTrackSync = false;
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
      _preExternalTrackIds = _subtitleTracks.map((t) => t.id).toSet();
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
    // 主动切换轨道立即作废在途的外挂字幕等待，防止旧等待超时后回滚覆盖用户最新选择（P1-C）。
    _externalLoadSeq += 1;
    _completeExternalSync(false);
    _pendingRollbackSnapshot = null;
    _selectedSubtitle = track;
    _subtitlesEnabled = track.id != 'no';
    _awaitingExternalTrackSync = false;
    if (track.id == 'no') {
      // 主动在轨道列表点击「关闭字幕」：不再在断流重连时强行恢复旧外挂。
      _activeExternalSubtitle = null;
    } else if (track.id == 'auto') {
      _rememberedSubtitle = track;
      _activeExternalSubtitle = null;
    } else if (track.id.isNotEmpty) {
      _rememberedSubtitle = track;
      final knownExt = _externalByTrackId[track.id];
      if (knownExt != null) {
        _activeExternalSubtitle = (
          vtt: knownExt.vtt,
          title: knownExt.nativeTitle,
          baseTitle: knownExt.baseTitle,
          syncedTrackId: track.id,
        );
        _externalSubtitleTitle = knownExt.nativeTitle;
      } else {
        // 切回内置字幕轨时清空 _activeExternalSubtitle，防断流重连误重挂旧外挂（P1-C）。
        _activeExternalSubtitle = null;
      }
    }
    notifyListeners();
    await _player?.setSubtitleTrack(track);
  }

  String _allocateExternalTrackTitle(String baseTitle) {
    if (!_usedExternalTitles.contains(baseTitle)) {
      _usedExternalTitles.add(baseTitle);
      return baseTitle;
    }
    var seq = 2;
    while (_usedExternalTitles.contains('$baseTitle ($seq)')) {
      seq += 1;
    }
    final unique = '$baseTitle ($seq)';
    _usedExternalTitles.add(unique);
    return unique;
  }

  /// 加载已规范为 WebVTT / SRT 的字幕文本（不把远程 URL 直接交给播放内核）。
  /// 返回 true 表示已成功写入播放器（或测试模式已受理）；无活动可播媒体或写入失败时回滚至最后已确认状态并返回 false。
  Future<bool> loadExternalSubtitleData(
    String raw, {
    String title = '外部字幕',
  }) async {
    if (enableNativePlayer && (_player == null || !hasActiveMedia)) {
      return false;
    }
    final baseTitle = title.trim().isEmpty ? '外部字幕' : title.trim();
    final vtt = SubtitleParser.toWebVtt(raw);

    // 若已存在同内容、同 ID 且同标题的当前会话原生轨道，直接复用，避免重复创建临时文件（P2-B）。
    for (final entry in _externalByTrackId.entries) {
      if (entry.value.vtt == vtt && entry.value.baseTitle == baseTitle) {
        final existingTrack = _subtitleTracks
            .where(
              (t) =>
                  t.id == entry.key &&
                  (t.title ?? '').trim() == entry.value.nativeTitle,
            )
            .firstOrNull;
        if (existingTrack != null) {
          await selectSubtitleTrack(existingTrack);
          return true;
        }
      }
    }

    // 仅在当前不存在挂起的未确认加载时记录“已确认基线快照”，
    // 防止连续导入 A→B 均失败时 B 错误回滚到未确认的 A（P1-C）。
    _pendingRollbackSnapshot ??= (
      externalTitle: _externalSubtitleTitle,
      activeExternal: _activeExternalSubtitle,
      selected: _selectedSubtitle,
      remembered: _rememberedSubtitle,
      enabled: _subtitlesEnabled,
    );

    _completeExternalSync(false);
    final loadSeq = ++_externalLoadSeq;
    final needConfirmation =
        enableNativePlayer || requireExternalTrackSyncForTest;
    final syncCompleter = needConfirmation ? Completer<bool>() : null;
    _externalSyncCompleter = syncCompleter;

    // 同一播放会话中同名连续导入（如多次导入「远程字幕」）自动分配唯一轨道标题，
    // 彻底避免前一次迟到轨道误确认当前导入（P1-B）。
    final nativeTitle = _allocateExternalTrackTitle(baseTitle);
    final track = SubtitleTrack.data(vtt, title: nativeTitle, language: 'und');
    _preExternalTrackIds = _subtitleTracks.map((t) => t.id).toSet();
    _externalSubtitleTitle = nativeTitle;
    _activeExternalSubtitle = (
      vtt: vtt,
      title: nativeTitle,
      baseTitle: baseTitle,
      syncedTrackId: null,
    );
    _selectedSubtitle = track;
    _rememberedSubtitle = track;
    _subtitlesEnabled = true;
    _awaitingExternalTrackSync = true;
    final appended = !needConfirmation &&
        !_subtitleTracks
            .any((t) => t.title == nativeTitle && t.id == track.id);
    if (appended) {
      _subtitleTracks.add(track);
    }
    notifyListeners();

    void rollbackIfCurrent() {
      if (_disposed || loadSeq != _externalLoadSeq) return;
      final snap = _pendingRollbackSnapshot;
      _pendingRollbackSnapshot = null;
      _awaitingExternalTrackSync = false;
      _preExternalTrackIds = const {};
      if (snap != null) {
        _externalSubtitleTitle = snap.externalTitle;
        _activeExternalSubtitle = snap.activeExternal;
        _selectedSubtitle = snap.selected;
        _rememberedSubtitle = snap.remembered;
        _subtitlesEnabled = snap.enabled;
      } else {
        _externalSubtitleTitle = '';
        _activeExternalSubtitle = null;
        _selectedSubtitle = SubtitleTrack.no();
        _rememberedSubtitle = null;
        _subtitlesEnabled = false;
      }
      if (appended) {
        _subtitleTracks.remove(track);
      }
      notifyListeners();
    }

    try {
      await _player?.setSubtitleTrack(track);
      if (syncCompleter != null) {
        // 原生模式必须等待 libmpv tracks 流实际回报匹配唯一标题的新轨道才认定挂载成功（P1-B）。
        final confirmed = await syncCompleter.future.timeout(
          externalSyncTimeout,
          onTimeout: () => false,
        );
        if (!confirmed) {
          rollbackIfCurrent();
          return false;
        }
      } else {
        _pendingRollbackSnapshot = null;
      }
      return true;
    } catch (_) {
      _completeExternalSync(false);
      rollbackIfCurrent();
      return false;
    }
  }

  /// 测试辅助：注入内置字幕轨列表。
  @visibleForTesting
  void debugSetSubtitleTracks(List<SubtitleTrack> tracks) {
    _subtitleTracks
      ..clear()
      ..addAll(tracks);
    notifyListeners();
  }

  /// 测试辅助：模拟原生播放器上报 `player.stream.tracks` 字幕轨列表。
  @visibleForTesting
  void debugHandleNativeTracks(List<SubtitleTrack> tracks) {
    _handleNativeSubtitleTracks(tracks);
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
