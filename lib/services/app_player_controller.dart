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
import 'webdav_service.dart';

/// 播放进度回调（用于观看历史与断点续播，支持异步落盘等待）。
typedef PlaybackProgressCallback = FutureOr<void> Function(
  Duration position,
  Duration duration,
);

/// 显式播放内核协议白名单状态机（铁律 A）：
/// 杜绝本地播放放行 file 后切回直连远程流时因 _appliedProxyUrl 同为空串而短路跳过重写。
enum _NativeWhitelistMode {
  unknown,
  remoteStrict,
  remoteProxy,
  localOnly,
}

enum _ProxyApplyOutcome {
  applied,
  staleByNewerProxy,
  staleByStream,
  blocked,
  failed,
}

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
    this.nativeProxyWriteHookForTest,
    this.nativePropertyWriteHookForTest,
    this.nativePropertyReadHookForTest,
    this.nativeStopForTest,
    this.localOpenForTest,
    this.setSubtitleTrackOverrideForTest,
    this.onPostReconnectRestoreForTest,
  })  : _hostLookup = hostLookup ?? InternetAddress.lookup,
        _customHostLookup = hostLookup != null {
    WidgetsBinding.instance.addObserver(this);
  }

  static const Duration dnsCheckTimeout = Duration(seconds: 6);
  static const Duration progressReportInterval = Duration(seconds: 5);
  static const int _maxProxyReconcileAttempts = 3;

  /// 外挂字幕原生轨道同步等待超时（单测可缩短以直接覆盖超时回滚与并发切轨）。
  final Duration externalSyncTimeout;

  /// 测试模式下强制开启原生轨道同步确认流程，用于单测直接验证 P1-B / P1-C / P2-A。
  @visibleForTesting
  final bool requireExternalTrackSyncForTest;

  /// 测试辅助：可控异步代理应用回调，用于直接验证 A→B→A 快速切换的序号保护（P1-A）。
  @visibleForTesting
  final Future<bool> Function(ProxyResolution resolution)?
      proxyApplyOverrideForTest;

  /// 测试辅助：注入真实 _nativeProxyQueue 队内写入回调（不短路 FIFO 排队、代次核验与写前安全复核）。
  @visibleForTesting
  final Future<bool> Function(ProxyResolution liveRes, Uri? targetUri)?
      nativeProxyWriteHookForTest;

  /// 测试辅助：观测写入原生播放内核的属性（如 sub-delay / hwdec / demuxer-lavf-o / http-header-fields）。
  @visibleForTesting
  final Future<void> Function(String property, String value)?
      nativePropertyWriteHookForTest;

  @visibleForTesting
  final Future<String> Function(String property)? nativePropertyReadHookForTest;
  @visibleForTesting
  final Future<void> Function()? nativeStopForTest;
  @visibleForTesting
  final Future<bool> Function()? localOpenForTest;

  /// 测试辅助：可控异步字幕轨道写入回调，用于覆盖旧导入迟到抛错等异常并发链路（P1-C）。
  @visibleForTesting
  final Future<void> Function(SubtitleTrack track)?
      setSubtitleTrackOverrideForTest;

  /// 测试辅助：在重连 post-open 代理收口通过后回调（无原生播放器时也可断言倍速与进度恢复）。
  @visibleForTesting
  final void Function(double rate, Duration? seekPosition)?
      onPostReconnectRestoreForTest;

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
  int _retryToken = 0;
  bool _opening = false;
  bool _hasNativeStream = false;
  bool _nativeStopRequired = false;
  bool _mediaReady = false;
  bool _hasPlaybackError = false;
  Future<bool>? _pendingStop;
  ({Object? owner, Object token})? _pendingRequest;
  WebDavPlaybackRelay? _pendingRelay;
  WebDavPlaybackRelay? _webDavRelay;

  ({Object? owner, Object token})? get _pendingOpen => _pendingRequest;
  set _pendingOpen(({Object? owner, Object token})? request) {
    if (_pendingRelay != _webDavRelay) _pendingRelay?.close();
    _pendingRelay = null;
    _pendingRequest = request;
  }

  void _releaseRelay() {
    _wasPlayingBeforePause = false;
    _webDavRelay?.close();
    _webDavRelay = null;
  }

  // 内核只看见临时回环地址，控制器的权限、DNS 与重连校验始终针对真实远端。
  String? get _nativePlaybackUrl => _webDavRelay?.uri.toString() ?? _activeCleanUrl;
  @visibleForTesting
  String? get nativePlaybackUrlForTest => _nativePlaybackUrl;

  @visibleForTesting
  Map<String, String> get nativePlaybackHeadersForTest => _activeHeaders;

  ProxyResolution _playbackResolution(Uri? targetUri) => _webDavRelay != null
      ? const ProxyResolution.direct()
      : NetworkProxyRuntime.resolveFor(targetUri);
  String? _pendingOpenError;
  String? _pendingPlayingError;
  String? _pendingRetryError;
  int _retryCount = 0;
  int _openGeneration = 0;
  int _activeGeneration = 0;
  int _completedGeneration = -1;

  /// 测试辅助：在非原生测试模式下启用“零时长未就绪完播视为流解析失败”校验。
  @visibleForTesting
  bool strictUnreadyCompletedForTest = false;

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
  Future<void> _nativeProxyQueue = Future<void>.value();
  _NativeWhitelistMode _nativeWhitelistMode = _NativeWhitelistMode.unknown;
  bool _isLocalPlayback = false;
  double _subtitleDelaySeconds = 0.0;
  double? _requestedSubtitleDelay;
  int _subtitleDelaySeq = 0;
  bool _subtitleDelayWriteFailed = false;
  bool _compatibleDecodeMode = false;
  NetworkProxySettings? _lastAppliedProxySettings;
  ({
    NetworkProxySettings settings,
    int generation,
    Uri? targetUri,
    int? openGeneration,
    bool liveAllowLan,
    Future<_ProxyApplyOutcome> detailedFuture,
    Future<bool> boolFuture,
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
  int _playbackRequestEpoch = 0;
  int get playbackRequestEpoch => _playbackRequestEpoch;
  int get playbackGeneration => _openGeneration;

  /// 只暴露当前媒体实际枚举的内置轨，不接受来自 UI 的路径或外部 URI。
  List<AudioTrack> get audioTracks {
    final player = _player;
    if (_disposed || !hasActiveMedia || player == null) return const [];
    return List<AudioTrack>.unmodifiable(
      player.state.tracks.audio.where(
        (track) => !track.uri && (int.tryParse(track.id) ?? 0) > 0,
      ),
    );
  }

  AudioTrack? get selectedAudioTrack =>
      !_disposed && hasActiveMedia ? _player?.state.track.audio : null;

  /// 打开选单后若发生换集、重连或停播，旧选项立即失效。
  Future<bool> selectAudioTrack(
    AudioTrack track, {
    required int generation,
  }) async {
    final player = _player;
    if (player == null || track.uri || generation != _openGeneration) {
      return false;
    }
    final native = audioTracks.where((t) => t.id == track.id).firstOrNull;
    if (native == null) return false;
    try {
      await player.setAudioTrack(native);
      return !_disposed &&
          generation == _openGeneration &&
          hasActiveMedia &&
          player.state.track.audio.id == native.id;
    } catch (_) {
      return false;
    }
  }

  List<SubtitleTrack> get subtitleTracks =>
      List<SubtitleTrack>.unmodifiable(_subtitleTracks);
  SubtitleTrack get selectedSubtitle => _selectedSubtitle;
  bool get subtitlesEnabled => _subtitlesEnabled;
  String get externalSubtitleTitle => _externalSubtitleTitle;
  String get appliedProxyUrl => _appliedProxyUrl;
  bool get isLocalPlayback => _isLocalPlayback;
  double get subtitleDelaySeconds => _subtitleDelaySeconds;
  bool get subtitleDelayWriteFailed => _subtitleDelayWriteFailed;
  bool get compatibleDecodeMode => _compatibleDecodeMode;

  @visibleForTesting
  String get nativeWhitelistModeForTest => _nativeWhitelistMode.name;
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
        await _writeNativeProperty(
          'hwdec',
          _compatibleDecodeMode ? 'no' : 'auto-safe',
          platform: platform,
        );
        await _writeNativeProperty('sub-delay', '0.0', platform: platform);
        final initGen = NetworkProxyRuntime.generation;
        final initOpenGen = _openGeneration;
        final initActiveUrl = _activeCleanUrl;
        final initTarget =
            initActiveUrl != null ? Uri.tryParse(initActiveUrl) : null;
        if (_isLocalPlayback) return;
        final initRes = _playbackResolution(initTarget);
        await _applyProxyGuarded(
          forceDirect: _webDavRelay != null,
          platform: platform,
          targetUri: initTarget,
          expectedGen: initGen,
          expectedResolution: initRes,
          isStreamStale: () =>
              _openGeneration != initOpenGen ||
              _activeCleanUrl != initActiveUrl,
        );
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
          _pendingRetryError = null;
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
        if (_disposed || _manualStop || _pendingStop != null) return;
        if (_hasNativeStream &&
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
        if (_disposed || _manualStop || _pendingStop != null) return;
        final sub = track.subtitle;
        // 等待外挂字幕数字 ID 同步期间，忽略 data 正文及瞬态 no 事件回写覆盖（P1-C）。
        if (!_awaitingExternalTrackSync) {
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
      _pendingRetryError = null;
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
    if (_retrying) {
      // 重连 open() 等待期内核报错先暂存，待 finally 释放 _retrying 后统一结算，防止吞错或漏关 WebDAV 转发器。
      _pendingRetryError = safeError;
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
  Future<bool> _stopNativeSerialized(Player? player) {
    final prev = _pendingStop;
    late final Future<bool> task;
    task = () async {
      if (prev != null) await prev;
      _mediaReady = false;
      try {
        if (player != null) {
          await player.stop();
        } else {
          await nativeStopForTest!();
        }
        _hasNativeStream = false;
        _nativeStopRequired = false;
        return true;
      } catch (_) {
        // 停播失败意味着旧流仍可能运行，禁止在它上面切换协议白名单，直到下次原生停播真正成功才解除。
        _hasNativeStream = true;
        _nativeStopRequired = true;
        return false;
      }
    }();
    _pendingStop = task;
    task.whenComplete(() {
      if (identical(_pendingStop, task)) {
        _pendingStop = null;
      }
    });
    return task;
  }

  Future<bool> _stopBeforeOpen(int generation) async {
    final stopped = await (_pendingStop ?? _stopNativeSerialized(_player));
    if (_disposed || generation != _openGeneration) return false;
    if (!stopped) {
      _manualStop = true;
      _activeGeneration = 0;
      _isLocalPlayback = false;
      _activeCleanUrl = null;
      _isPlaying = false;
      _isBuffering = false;
      _hasPlaybackError = true;
      _statusText = '旧视频未能安全停播，已阻止切换，请重试。';
      notifyListeners();
    }
    return stopped;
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
    WebDavPlaybackRelay? webDavRelay,
  }) async {
    _playbackRequestEpoch++;
    if (webDavRelay != null && identical(webDavRelay, _webDavRelay)) {
      return false;
    }
    var started = false;
    try {
      started = await _openRemoteStream(
        rawUrl,
        title: title,
        httpHeaders: httpHeaders,
        allowLan: allowLan,
        allowLanProvider: allowLanProvider,
        startPosition: startPosition,
        rate: rate,
        onProgress: onProgress,
        onCompleted: onCompleted,
        callbackOwner: callbackOwner,
        webDavRelay: webDavRelay,
      );
      return started;
    } finally {
      if (!started && webDavRelay != null) {
        if (identical(webDavRelay, _webDavRelay)) {
          _activeCleanUrl = null;
          _manualStop = true;
          _releaseRelay();
        } else {
          webDavRelay.close();
        }
      }
    }
  }

  Future<bool> _openRemoteStream(
    String rawUrl, {
    String? title,
    required Map<String, String> httpHeaders,
    required bool allowLan,
    bool Function()? allowLanProvider,
    Duration? startPosition,
    double? rate,
    PlaybackProgressCallback? onProgress,
    VoidCallback? onCompleted,
    Object? callbackOwner,
    WebDavPlaybackRelay? webDavRelay,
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

    if (webDavRelay != null &&
        (webDavRelay.isClosed ||
            webDavRelay.targetUri != securityCheck.normalizedUri)) {
      _statusText = 'WebDAV 播放会话已过期或地址不匹配。';
      notifyListeners();
      return false;
    }
    final request = (owner: callbackOwner, token: Object());
    _pendingOpen = request;
    _pendingRelay = webDavRelay;

    // 使用唯一代理裁决源，保证 DNS 预检与 libmpv 实际通道 100% 一致（P0-A）。
    final targetUri = securityCheck.normalizedUri!;
    final host = targetUri.host;
    final initialProxyGen = NetworkProxyRuntime.generation;
    final proxyResolution = NetworkProxyRuntime.resolveFor(targetUri);
    var resolvedAddresses = const <InternetAddress>[];
    int? initialVerifiedDnsGen;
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
      // DNS 校验结果严格绑定签发时的代理代次：等待期间只要代次发生任何变化，
      // 旧 DNS 结果立即作废，交由后续 _reconcileProxyAndSafetyForPlayback 按最新代次重验。
      if (NetworkProxyRuntime.generation == initialProxyGen) {
        if (!dnsLookupRes.result.allowed) {
          _pendingOpen = null;
          _hasPlaybackError = true;
          _statusText = dnsLookupRes.result.message;
          notifyListeners();
          return false;
        }
        resolvedAddresses = dnsLookupRes.addresses;
        initialVerifiedDnsGen = initialProxyGen;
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
    }

    final mergedHeaders = _normalizeHeaders({
      ...extracted.headers,
      ...httpHeaders,
    });
    final effectiveHeaders = webDavRelay == null
        ? Map<String, String>.unmodifiable({
            'User-Agent': AppMeta.defaultBrowserUserAgent,
            ...mergedHeaders,
          })
        : const <String, String>{};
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
    if (webDavRelay?.isClosed ?? false) {
      _pendingOpen = null;
      return false;
    }
    _releaseRelay();
    _webDavRelay = webDavRelay;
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
    _retryToken += 1;
    _retryCount = 0;
    _hasPlaybackError = false;
    _mediaReady = false;
    _pendingOpenError = null;
    _pendingPlayingError = null;
    _pendingRetryError = null;
    _isLocalPlayback = false;
    _resetSubtitleDelay();
    _position = startPosition ?? Duration.zero;
    _duration = Duration.zero;
    _resetSubtitleState();
    if (rate != null) {
      _rate = rate;
    }

    if (!enableNativePlayer) {
      if ((_pendingStop != null || _hasNativeStream) &&
          !await _stopBeforeOpen(generation)) {
        return false;
      }
      if (webDavRelay != null ||
          proxyApplyOverrideForTest != null ||
          nativeProxyWriteHookForTest != null ||
          nativePropertyWriteHookForTest != null ||
          nativePropertyReadHookForTest != null ||
          _nativeWhitelistMode == _NativeWhitelistMode.localOnly ||
          _customHostLookup) {
        final reconcile = await _reconcileProxyAndSafetyForPlayback(
          cleanUrl: cleanUrl,
          targetUri: targetUri,
          allowLan: _activeAllowLan,
          allowLanProvider: allowLanProvider,
          isCancelled: () =>
              _disposed || _manualStop || generation != _openGeneration,
          announceChecking: false,
          initialResolvedAddresses: resolvedAddresses,
          initialVerifiedDnsGeneration: initialVerifiedDnsGen,
        );
        if (reconcile.cancelled || _disposed || generation != _openGeneration) {
          return false;
        }
        if (!reconcile.ok) {
          _hasPlaybackError = true;
          _isPlaying = false;
          _statusText = reconcile.blockMessage ?? '播放内核安全代理/白名单配置失败，已中止播放。';
          notifyListeners();
          return false;
        }
      }
      await _writeNativeProperty('sub-delay', '0.0');
      await _writeNativeProperty(
        'hwdec',
        _compatibleDecodeMode ? 'no' : 'auto-safe',
      );
      if (_disposed || generation != _openGeneration) return false;
      _hasNativeStream = nativeStopForTest != null;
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

      if ((_pendingStop != null || _hasNativeStream) &&
          !await _stopBeforeOpen(generation)) {
        return false;
      }

      // 显式写入有效默认浏览器 UA 并重置 referrer，防 CDN 403 与跨片请求头污染。
      final platform = _player!.platform;
      final nativePlatform = platform is NativePlayer ? platform : null;
      if (nativePlatform != null) {
        final ua = effectiveHeaders['User-Agent'] ??
            AppMeta.defaultBrowserUserAgent;
        final ref = effectiveHeaders['Referer'] ?? '';
        await nativePlatform.setProperty('user-agent', ua);
        await nativePlatform.setProperty('referrer', ref);
        await _writeNativeProperty('sub-delay', '0.0', platform: nativePlatform);
        await _writeNativeProperty(
          'hwdec',
          _compatibleDecodeMode ? 'no' : 'auto-safe',
          platform: nativePlatform,
        );
        if (_disposed || generation != _openGeneration) return false;
      }

      // 统一重裁决（上限 3 轮）：按最新代理写入内核，Proxy→Direct 强制补做 Fail-Closed DNS 与实时 allowLan 复核；
      // 校验通过到 player.open() 之间不再有任何 await（P1-A / P0-B）。
      final reconcile = await _reconcileProxyAndSafetyForPlayback(
        cleanUrl: cleanUrl,
        targetUri: targetUri,
        allowLan: _activeAllowLan,
        allowLanProvider: allowLanProvider,
        isCancelled: () =>
            _disposed || _manualStop || generation != _openGeneration,
        announceChecking: false,
        initialResolvedAddresses: resolvedAddresses,
        initialVerifiedDnsGeneration: initialVerifiedDnsGen,
        platform: nativePlatform,
      );
      if (reconcile.cancelled || _disposed || generation != _openGeneration) {
        return false;
      }
      if (!reconcile.ok) {
        _hasPlaybackError = true;
        _hasNativeStream = false;
        _mediaReady = false;
        _statusText = reconcile.blockMessage ?? '播放内核安全代理/白名单配置失败，已中止播放。';
        notifyListeners();
        return false;
      }

      final start = (startPosition != null && startPosition > Duration.zero)
          ? startPosition
          : null;
      _pendingOpenError = null;
      _hasNativeStream = true;
      await _player!.open(
        Media(_nativePlaybackUrl!, httpHeaders: effectiveHeaders, start: start),
      );
      if (_disposed || generation != _openGeneration) return false;
      // open 进行中若代理发生变更，按结构化结果收口（不误读旧 _hasPlaybackError，失败时 Fail-Closed 停播）。
      if (NetworkProxyRuntime.generation != reconcile.appliedGen) {
        final settled = await _settlePostOpenProxy(
          generation: generation,
          activeUrl: cleanUrl,
          player: _player,
        );
        if (!settled) {
          return false;
        }
      }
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
      // open 抛错时仍可能持有原生流，下一次切源必须先确认停播。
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
              // WebDAV 起播返回 false 时外层 finally 会立即关闭临时转发器，不再调度注定中止的假重连。
              if (webDavRelay == null) {
                unawaited(_maybeRetryAfterError(openErr));
              }
            }
          } else {
            notifyListeners();
          }
        }
      }
    }
  }

  /// 打开用户主动选择的本地视频文件（铁律 A）：
  /// - 先过 SecurityGuard.isSafeLocalMediaPath() 严拦截 UNC/设备路径/伪装协议/ADS/保留设备名；
  /// - 经 _nativeProxyQueue 将 demuxer-lavf-o 切为仅本地最小集合（file,crypto），绝不同时放行 http/https/httpproxy；
  /// - 同步清空 http-header-fields 与 sub-delay，并记录 _NativeWhitelistMode.localOnly；
  /// - 后续切回任何远程流或 stop() 时，强制重刷严格远程白名单并通过回读校验。
  Future<bool> openLocalFile(
    String rawPath, {
    String? title,
    double? rate,
    VoidCallback? onCompleted,
    Object? callbackOwner,
  }) async {
    _playbackRequestEpoch++;
    if (_disposed) {
      return false;
    }
    final trimmed = rawPath.trim();
    if (!SecurityGuard.isSafeLocalMediaPath(trimmed)) {
      _hasPlaybackError = true;
      _statusText = '安全拦截：不允许播放 UNC 网络共享、设备路径或非法本地路径。';
      notifyListeners();
      return false;
    }
    final file = File(trimmed);
    if (!file.existsSync()) {
      _hasPlaybackError = true;
      _statusText = '找不到所选本地文件，请确认文件未被移动或删除。';
      notifyListeners();
      return false;
    }

    final request = (owner: callbackOwner, token: Object());
    _pendingOpen = request;
    await _reportProgress(force: true);
    if (_disposed || _pendingOpen != request) {
      return false;
    }

    _pendingOpen = null;
    _releaseRelay();
    final generation = ++_openGeneration;
    _onProgress = null;
    _onCompleted = onCompleted;
    _callbackOwner = callbackOwner;
    _activeGeneration = generation;
    _completedGeneration = -1;
    _lastProgressReport = DateTime.fromMillisecondsSinceEpoch(0);

    _activeCleanUrl = null;
    _activeHeaders = const {};
    _activeAllowLan = false;
    _activeAllowLanProvider = null;
    _isLocalPlayback = true;
    _manualStop = false;
    _retrying = false;
    _retryToken += 1;
    _retryCount = 0;
    _hasPlaybackError = false;
    _mediaReady = false;
    _pendingOpenError = null;
    _pendingPlayingError = null;
    _pendingRetryError = null;
    _position = Duration.zero;
    _duration = Duration.zero;
    _resetSubtitleDelay();
    _resetSubtitleState();
    if (rate != null) {
      _rate = rate;
    }

    final fileName = _extractLocalFileName(trimmed);
    final displayTitle =
        (title ?? '').trim().isNotEmpty ? title!.trim() : fileName;
    _currentTitle = displayTitle;
    _currentUrlSanitized = displayTitle;

    _opening = true;
    _isPlaying = false;
    _isBuffering = true;
    try {
      _ensureInitialized();
      _statusText = '正在打开本地视频：$displayTitle';
      notifyListeners();
      await _nativeConfigured;
      if (_disposed || generation != _openGeneration) return false;

      if ((_pendingStop != null || _hasNativeStream) &&
          !await _stopBeforeOpen(generation)) {
        return false;
      }

      final platform = _player?.platform;
      final native = platform is NativePlayer ? platform : null;
      final localConfigured = await _enqueueNativeProxyWrite<bool>(() async {
        if (_disposed || _manualStop || generation != _openGeneration) {
          return false;
        }
        _nativeWhitelistMode = _NativeWhitelistMode.unknown;
        final ok = await _applyNativeProxy(native, localOnly: true);
        if (!ok || _disposed || generation != _openGeneration) return false;
        _nativeWhitelistMode = _NativeWhitelistMode.localOnly;
        _appliedProxyUrl = '';
        await _writeNativeProperty('sub-delay', '0.0', platform: native);
        await _writeNativeProperty(
          'hwdec',
          _compatibleDecodeMode ? 'no' : 'auto-safe',
          platform: native,
        );
        return true;
      });
      if (_disposed || generation != _openGeneration) return false;
      if (!localConfigured) {
        return await _failLocalOpen(generation, '本地播放安全白名单校验失败，已中止播放。');
      }

      _pendingOpenError = null;
      _hasNativeStream = enableNativePlayer || nativeStopForTest != null;
      if (enableNativePlayer) {
        await _player!.open(Media(trimmed));
        if (_disposed || generation != _openGeneration) return false;
        await _player!.setRate(_rate);
        if (_disposed || generation != _openGeneration) return false;
        _isPlaying = _player!.state.playing;
      } else {
        final playing = await localOpenForTest?.call() ?? true;
        if (_disposed || generation != _openGeneration) return false;
        _isPlaying = playing;
        _isBuffering = false;
      }
      final error = _pendingOpenError;
      _pendingOpenError = null;
      if (_isPlaying) {
        _pendingPlayingError = error;
        _mediaReady = true;
        _statusText = '正在播放本地视频：$displayTitle';
      } else if (error != null) {
        return await _failLocalOpen(generation, '打开本地视频失败：$error');
      }
      return true;
    } catch (_) {
      return await _failLocalOpen(generation, '打开本地视频失败，请检查文件格式与访问权限。');
    } finally {
      if (!_disposed && generation == _openGeneration) {
        _opening = false;
        notifyListeners();
      }
    }
  }

  Future<bool> _failLocalOpen(int generation, String message) async {
    if (_disposed || generation != _openGeneration) return false;
    await stop();
    if (!_disposed && _openGeneration == generation + 1 && !_hasPlaybackError) {
      _hasPlaybackError = true;
      _statusText = message;
      notifyListeners();
    }
    return false;
  }

  static String _extractLocalFileName(String path) {
    final normalized = path.replaceAll('\\', '/');
    final idx = normalized.lastIndexOf('/');
    return idx >= 0 && idx < normalized.length - 1
        ? normalized.substring(idx + 1)
        : normalized;
  }

  Future<bool> _writeNativeProperty(
    String property,
    String value, {
    NativePlayer? platform,
  }) async {
    final native = platform ??
        (_player?.platform is NativePlayer
            ? _player!.platform as NativePlayer
            : null);
    try {
      if (native != null) await native.setProperty(property, value);
      await nativePropertyWriteHookForTest?.call(property, value);
      return true;
    } catch (_) {
      return false;
    }
  }

  void _resetSubtitleDelay() {
    _subtitleDelaySeq++;
    _subtitleDelaySeconds = 0.0;
    _requestedSubtitleDelay = null;
    _subtitleDelayWriteFailed = false;
  }

  /// 设置字幕时间轴偏移（范围 -10.0s ～ +10.0s，步进 0.1s），实时写入 libmpv sub-delay。
  Future<bool> setSubtitleDelay(double seconds) async {
    if (_disposed) return false;
    final generation = _openGeneration;
    final clamped = (seconds.clamp(-10.0, 10.0) * 10).round() / 10.0;
    final normalized = clamped == -0.0 ? 0.0 : clamped;
    final seq = ++_subtitleDelaySeq;
    _requestedSubtitleDelay = normalized;
    final ok =
        await _writeNativeProperty('sub-delay', normalized.toStringAsFixed(1));
    if (_disposed || generation != _openGeneration || seq != _subtitleDelaySeq) {
      return false;
    }
    _requestedSubtitleDelay = null;
    _subtitleDelayWriteFailed = !ok;
    if (ok) _subtitleDelaySeconds = normalized;
    notifyListeners();
    return ok;
  }

  /// 按增量微调字幕时间轴偏移（如 ±0.1s / ±0.5s）。
  Future<bool> adjustSubtitleDelay(double delta) =>
      setSubtitleDelay((_requestedSubtitleDelay ?? _subtitleDelaySeconds) + delta);

  /// 切换兼容解码模式（开启时写 hwdec=no 软解，关闭时写 hwdec=auto-safe 硬解）。
  Future<bool> setCompatibleDecodeMode(bool enabled) async {
    if (_disposed) return false;
    if (_compatibleDecodeMode == enabled) return true;
    final ok = await _writeNativeProperty('hwdec', enabled ? 'no' : 'auto-safe');
    if (_disposed) return false;
    if (ok) {
      _compatibleDecodeMode = enabled;
    } else {
      _statusText = '切换解码模式失败，请重试。';
    }
    notifyListeners();
    return ok;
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
    if (_pendingOpen?.owner == owner || _callbackOwner == owner) {
      _playbackRequestEpoch++;
    }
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
    _releaseRelay();
    _manualStop = true;
    _retrying = false;
    _retryToken += 1;
    _activeGeneration = 0;
    final leaveGeneration = ++_openGeneration;
    _opening = false;
    _hasPlaybackError = false;
    _pendingOpenError = null;
    _pendingPlayingError = null;
    _pendingRetryError = null;
    await flushAndClearCallbacks(owner: owner);
    if (_disposed || _openGeneration != leaveGeneration) {
      return;
    }

    final wasLocalOnly = _needsWhitelistReset;
    _isLocalPlayback = false;
    _resetSubtitleDelay();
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

    await _finishStop(leaveGeneration, wasLocalOnly);
  }

  bool get _needsWhitelistReset =>
      _isLocalPlayback ||
      _nativeWhitelistMode == _NativeWhitelistMode.localOnly ||
      (_nativeWhitelistMode == _NativeWhitelistMode.unknown &&
          (_player != null || nativePropertyWriteHookForTest != null));

  Future<void> _finishStop(int generation, bool restoreWhitelist) async {
    bool stale() => _disposed || generation != _openGeneration;
    if (stale()) return;
    final stopped = (_player == null && nativeStopForTest == null) ||
        await _stopNativeSerialized(_player);
    if (stale()) return;
    if (!stopped) {
      // 停播失败意味着旧流（含本地沙盒流）仍可能存活，严禁在旧流上改写白名单或原生属性。
      _nativeWhitelistMode = _NativeWhitelistMode.unknown;
      _hasPlaybackError = true;
      _statusText = '原生播放器停播失败，已阻止切换，请重试。';
      notifyListeners();
      return;
    }
    await _writeNativeProperty('sub-delay', '0.0');
    if (stale()) return;
    var restored = !restoreWhitelist;
    if (restoreWhitelist) {
      // 等待 FIFO 外层返回后才允许重试，防止队内重入。任何一轮过期都不能确认恢复。
      for (var i = 0; i < _maxProxyReconcileAttempts; i++) {
        final result = await _applyProxyGuarded(
          targetUri: null,
          expectedGen: NetworkProxyRuntime.generation,
          expectedResolution: const ProxyResolution.direct(),
          forceDirect: true,
          isStreamStale: stale,
        );
        if (stale()) return;
        if (result.ok && !result.stale) {
          restored = true;
          break;
        }
      }
    } else {
      await _writeNativeProperty('http-header-fields', '');
      if (stale()) return;
    }
    if (!restored) {
      _nativeWhitelistMode = _NativeWhitelistMode.unknown;
      _hasPlaybackError = true;
      _statusText = '无法确认远程安全白名单已恢复，下次起播前将重新校验。';
      notifyListeners();
    }
  }

  static const String _unplayableStreamMessage =
      '当前线路无法解析视频流（可能是网页链接或已失效），请尝试切换其他 m3u8 线路或换源。';

  void _handleCompleted() {
    if (_disposed || _manualStop || _retrying) {
      return;
    }
    if (_opening) {
      if ((enableNativePlayer || strictUnreadyCompletedForTest) &&
          !_mediaReady &&
          _duration == Duration.zero &&
          _pendingOpenError == null) {
        _pendingOpenError = _unplayableStreamMessage;
      }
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
    // 真机打开网页分享页或无法识别的流时，libmpv 常直接发出 END_FILE（duration==0 且从未就绪）。
    // 此时绝不误触发自动连播，立即置错提示用户切换 m3u8 线路或换源，消除黑屏干转圈。
    if ((enableNativePlayer || strictUnreadyCompletedForTest) &&
        !_mediaReady &&
        _duration == Duration.zero) {
      _completedGeneration = _openGeneration;
      if (_webDavRelay != null) {
        _releaseRelay();
        _activeCleanUrl = null;
      }
      _isPlaying = false;
      _isBuffering = false;
      _hasPlaybackError = true;
      _statusText = _unplayableStreamMessage;
      notifyListeners();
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

  /// 测试辅助：读取/模拟断流自动重连状态。
  @visibleForTesting
  bool get isRetryingForTest => _retrying;

  @visibleForTesting
  int get retryCountForTest => _retryCount;

  @visibleForTesting
  set debugRetrying(bool value) => _retrying = value;

  /// 测试辅助：在无原生播放器时直接驱动真实 _maybeRetryAfterError 状态机，
  /// 覆盖 P1-C 重连打断字幕导入、P1-A 重连代理/DNS 重裁决与 _retryToken 守卫。
  @visibleForTesting
  Future<void> debugTriggerReconnect(
    String safeError, {
    Duration delay = Duration.zero,
    Future<void> Function()? onOpen,
    void Function(double rate, Duration? seekPosition)? onPostReconnectRestore,
  }) {
    _isPlaying = false;
    return _maybeRetryAfterError(
      safeError,
      delayOverride: delay,
      openOverrideForTest: onOpen,
      onPostReconnectRestore: onPostReconnectRestore,
      allowWithoutNativePlayerForTest: true,
    );
  }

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

  Future<void> _maybeRetryAfterError(
    String safeError, {
    Duration? delayOverride,
    Future<void> Function()? openOverrideForTest,
    void Function(double rate, Duration? seekPosition)? onPostReconnectRestore,
    bool allowWithoutNativePlayerForTest = false,
  }) async {
    final activeUrl = _activeCleanUrl;
    final player = _player;
    if (_disposed ||
        _manualStop ||
        _retrying ||
        _opening ||
        activeUrl == null) {
      return;
    }
    if (_retryCount >= 3) {
      // 第 3 次重连真正失败并再次报错耗尽时，才关闭 WebDAV 临时转发器（不依赖原生播放器句柄）。
      if (_webDavRelay != null && !_isPlaying) {
        _releaseRelay();
        _activeCleanUrl = null;
        _manualStop = true;
      }
      return;
    }
    if (player == null && !allowWithoutNativePlayerForTest) {
      return;
    }

    _retrying = true;
    final retryToken = ++_retryToken;
    _retryCount += 1;
    final attempt = _retryCount;
    final generation = _openGeneration;
    final lastPosition = player?.state.position ?? _position;
    final knownDuration = player?.state.duration ?? _duration;
    var openDispatched = false;
    String? caughtError;

    try {
      _hasPlaybackError = true;
      _statusText = '播放中断，正在第 $attempt/3 次重连…（$safeError）';
      notifyListeners();
      await Future<void>.delayed(delayOverride ?? Duration(seconds: attempt));
      if (_disposed ||
          _manualStop ||
          _isPlaying ||
          _retryCount == 0 ||
          generation != _openGeneration ||
          _activeCleanUrl != activeUrl) {
        return;
      }
      final liveAllowLan = _activeAllowLanProvider?.call() ?? _activeAllowLan;
      final urlCheck = SecurityGuard.checkUrl(activeUrl, allowLan: liveAllowLan);
      if (!urlCheck.allowed || urlCheck.normalizedUri == null) {
        _retryCount = 3;
        _hasPlaybackError = true;
        _statusText = '重连已拦截：${urlCheck.message}';
        notifyListeners();
        if (player != null) {
          await _stopNativeSerialized(player);
        }
        return;
      }
      final reconnectUri = urlCheck.normalizedUri!;
      final platform = player?.platform;
      final nativePlatform = platform is NativePlayer ? platform : null;

      // 合并重连代理与安全裁决为单一真相源（上限 3 轮，直连必做 Fail-Closed DNS + 实时 allowLan 复核）。
      final reconcile = await _reconcileProxyAndSafetyForPlayback(
        cleanUrl: activeUrl,
        targetUri: reconnectUri,
        allowLan: liveAllowLan,
        allowLanProvider: _activeAllowLanProvider,
        isCancelled: () =>
            _disposed ||
            _manualStop ||
            _isPlaying ||
            _retryCount == 0 ||
            generation != _openGeneration ||
            _activeCleanUrl != activeUrl,
        announceChecking: false,
        platform: nativePlatform,
      );
      if (reconcile.cancelled ||
          _disposed ||
          _manualStop ||
          generation != _openGeneration ||
          _activeCleanUrl != activeUrl) {
        return;
      }
      if (!reconcile.ok) {
        _retryCount = 3;
        _hasPlaybackError = true;
        _statusText =
            '重连已拦截：${reconcile.blockMessage ?? '安全白名单配置失败，已中止重连。'}';
        notifyListeners();
        if (player != null) {
          await _stopNativeSerialized(player);
        }
        return;
      }

      _pendingOpenError = null;
      _pendingPlayingError = null;
      _pendingRetryError = null;
      _hasNativeStream = player != null;
      // 重连会清空原生轨道列表，同步清空旧轨道 ID 映射防重连后与内置轨 ID 冲突（P2-B）。
      // 若重连打断了未确认的外挂导入，从 _pendingRollbackSnapshot 提取最初已确认基线，
      // 并立即递增 _externalLoadSeq + 作废在途等待，防止旧失败回调清空已确认外挂 X（P1-C）。
      final pendingSnap =
          _awaitingExternalTrackSync ? _pendingRollbackSnapshot : null;
      final confirmedExt = pendingSnap != null
          ? pendingSnap.activeExternal
          : (_awaitingExternalTrackSync ? null : _activeExternalSubtitle);
      final confirmedEnabled =
          pendingSnap != null ? pendingSnap.enabled : _subtitlesEnabled;
      final confirmedTitle = pendingSnap != null
          ? pendingSnap.externalTitle
          : (confirmedExt?.title ?? '');
      final reconnectSubSeq = ++_externalLoadSeq;
      _completeExternalSync(false);
      _pendingRollbackSnapshot = null;
      _awaitingExternalTrackSync = false;
      _preExternalTrackIds = const {};
      _externalByTrackId.clear();
      _subtitleTracks.clear();
      _usedExternalTitles.clear();
      _rememberedSubtitle = null;
      _subtitlesEnabled = confirmedEnabled;
      _activeExternalSubtitle = confirmedExt;
      _externalSubtitleTitle = confirmedExt != null ? confirmedTitle : '';
      _selectedSubtitle = SubtitleTrack.no();

      if (openOverrideForTest != null) {
        await openOverrideForTest();
      } else if (player != null) {
        await player.open(Media(_nativePlaybackUrl!, httpHeaders: _activeHeaders));
      }
      if (_disposed ||
          _manualStop ||
          generation != _openGeneration ||
          _activeCleanUrl != activeUrl) {
        return;
      }
      // open 进行中若代理发生变更，按结构化结果收口，绝不沿用重连起步的旧 _hasPlaybackError 误杀恢复。
      if (NetworkProxyRuntime.generation != reconcile.appliedGen) {
        final settled = await _settlePostOpenProxy(
          generation: generation,
          activeUrl: activeUrl,
          player: player,
        );
        if (!settled) {
          if (generation == _openGeneration && !_manualStop) {
            _retryCount = 3;
          }
          return;
        }
      }
      final seekTarget =
          (lastPosition > Duration.zero && knownDuration > Duration.zero)
              ? lastPosition
              : null;
      if (player != null) {
        await player.setRate(_rate);
        if (_disposed ||
            _manualStop ||
            generation != _openGeneration ||
            _activeCleanUrl != activeUrl) {
          return;
        }
        if (seekTarget != null) {
          await player.seek(seekTarget);
          if (_disposed ||
              _manualStop ||
              generation != _openGeneration ||
              _activeCleanUrl != activeUrl) {
            return;
          }
        }
      }
      openDispatched = true;
      (onPostReconnectRestore ?? onPostReconnectRestoreForTest)
          ?.call(_rate, seekTarget);
      // 将「外挂字幕恢复」与「播放流重连」彻底解耦：同步写入 _pendingRollbackSnapshot 后立即返回释放 _retrying，
      // 保证 3 秒字幕确认等待期内若再次断流，重连 2 可立刻启动并保住已确认外挂 X。
      if (_subtitlesEnabled &&
          confirmedExt != null &&
          reconnectSubSeq == _externalLoadSeq) {
        _usedExternalTitles.add(confirmedExt.title);
        unawaited(
          _restoreExternalSubtitleAfterReconnect(
            confirmedExt,
            expectedOpenGen: generation,
            expectedActiveUrl: activeUrl,
            expectedLoadSeq: reconnectSubSeq,
          ),
        );
      }
    } catch (e) {
      if (!_disposed && generation == _openGeneration) {
        final safe = LogSanitizer.sanitize(e.toString());
        caughtError = safe;
        _hasPlaybackError = true;
        _statusText = '重连失败：$safe';
        notifyListeners();
      }
    } finally {
      String? retryErr;
      var hadStreamErr = false;
      if (retryToken == _retryToken) {
        hadStreamErr = _pendingRetryError != null;
        retryErr = _pendingRetryError ?? caughtError;
        _pendingRetryError = null;
        _retrying = false;
      }
      final sameStream =
          !_disposed &&
          !_manualStop &&
          generation == _openGeneration &&
          _activeCleanUrl == activeUrl;
      if (sameStream && retryErr != null && _isPlaying) {
        // 重连收尾瞬间若内核短暂处于 playing=true（无论源自 stream.error 或 open() 抛错），
        // 统一交接给 _pendingPlayingError，沿用首播机制：一旦 playing 翻转为 false 立刻结算并释放转发器。
        _pendingPlayingError = retryErr;
      } else if (sameStream && !_isPlaying) {
        if (hadStreamErr && retryErr != null) {
          _hasPlaybackError = true;
          _statusText = '播放异常：$retryErr';
          notifyListeners();
        }
        if ((!openDispatched || retryErr != null) &&
            _retryCount >= 3 &&
            _hasPlaybackError &&
            _webDavRelay != null) {
          _releaseRelay();
          _activeCleanUrl = null;
          _manualStop = true;
        } else if (retryErr != null && _retryCount < 3 && openDispatched) {
          unawaited(_maybeRetryAfterError(retryErr));
        }
      }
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
    _playbackRequestEpoch++;
    _pendingOpen = null;
    _releaseRelay();
    _manualStop = true;
    _retrying = false;
    _retryToken += 1;
    _activeGeneration = 0;
    final stopGeneration = ++_openGeneration;
    _opening = false;
    _hasPlaybackError = false;
    _pendingOpenError = null;
    _pendingPlayingError = null;
    _pendingRetryError = null;
    await flushAndClearCallbacks();
    if (_disposed || _openGeneration != stopGeneration) {
      return;
    }
    final wasLocalOnly = _needsWhitelistReset;
    _isLocalPlayback = false;
    _resetSubtitleDelay();
    _isPlaying = false;
    _isBuffering = false;
    _activeCleanUrl = null;
    _currentUrlSanitized = '';
    _resetSubtitleState();
    _statusText = '已停止播放。';
    notifyListeners();

    await _finishStop(stopGeneration, wasLocalOnly);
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
      if (_webDavRelay != null && duration == Duration.zero) {
        unawaited(player.play());
      } else if (duration > Duration.zero) {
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
    _pendingOpen = null;
    _releaseRelay();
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
    _nativeStopRequired = false;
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
    final normalizedHttpProxy =
        actualHttpProxy.trim().replaceAll(RegExp('^["\']+|["\']+\$'), '');
    if (normalizedHttpProxy != expectedProxy) {
      return false;
    }
    final expectedStreamVal =
        expected.isProxied ? expectedProxy : 'none';
    final stream = actualStreamLavf.trim();
    if (stream.isEmpty || RegExp(r'[\r\n\0]').hasMatch(stream)) {
      return false;
    }
    final seenStreamKeys = <String>{};
    String? streamHttpProxy;
    for (final rawSeg in stream.split(',')) {
      final seg = rawSeg.trim();
      final eq = seg.indexOf('=');
      if (seg.isEmpty || eq <= 0 || eq == seg.length - 1) {
        return false;
      }
      final key = seg.substring(0, eq).trim().toLowerCase();
      if (key.isEmpty ||
          !RegExp(r'^[a-z0-9_-]+$').hasMatch(key) ||
          !seenStreamKeys.add(key)) {
        return false;
      }
      var val = seg.substring(eq + 1).trim();
      if (val.length >= 2 &&
          ((val.startsWith('"') && val.endsWith('"')) ||
              (val.startsWith("'") && val.endsWith("'")))) {
        val = val.substring(1, val.length - 1).trim();
      }
      if (val.isEmpty ||
          val.contains('=') ||
          val.contains(',') ||
          val.contains('"') ||
          val.contains("'")) {
        return false;
      }
      switch (key) {
        case 'http_proxy':
          if (val != expectedStreamVal) return false;
          streamHttpProxy = val;
        case 'reconnect':
        case 'reconnect_streamed':
        case 'reconnect_delay_max':
        case 'reconnect_at_eof':
        case 'reconnect_on_network_error':
        case 'rw_timeout':
        case 'timeout':
          if (!RegExp(r'^\d+$').hasMatch(val)) return false;
        default:
          return false;
      }
    }
    if (streamHttpProxy != expectedStreamVal) {
      return false;
    }

    // 完整结构化扫描整条 demuxer-lavf-o（兼容 libmpv 实际无括号回读、方括号与引号形态），
    // 严格限制后续允许的 lavf 键名与单值，杜绝无括号 ",foo=bar,file" 或 ",http_proxy=none,file" 绕过。
    final demuxer = actualDemuxerLavf.trim();
    if (demuxer.isEmpty || RegExp(r'[\r\n\0]').hasMatch(demuxer)) {
      return false;
    }
    final seenKeys = <String>{};
    List<String>? whitelistTokens;
    String? demuxerHttpProxy;
    var pos = 0;

    List<String>? parseStrictTokenList(String raw) {
      if (raw.contains('[') ||
          raw.contains(']') ||
          raw.contains('=') ||
          raw.contains('"') ||
          raw.contains("'")) {
        return null;
      }
      final parts = raw.split(',');
      final out = <String>[];
      for (final p in parts) {
        final tok = p.trim().toLowerCase();
        if (tok.isEmpty) return null;
        out.add(tok);
      }
      return out.isEmpty ? null : out;
    }

    while (pos < demuxer.length) {
      final eqIdx = demuxer.indexOf('=', pos);
      final commaIdx = demuxer.indexOf(',', pos);
      if (eqIdx == -1 || (commaIdx != -1 && commaIdx < eqIdx)) {
        return false;
      }
      final key = demuxer.substring(pos, eqIdx).trim().toLowerCase();
      if (key.isEmpty ||
          !RegExp(r'^[a-z0-9_-]+$').hasMatch(key) ||
          !seenKeys.add(key)) {
        return false;
      }
      pos = eqIdx + 1;
      if (pos >= demuxer.length) return false;

      if (key == 'protocol_whitelist') {
        String? outerQuote;
        if (demuxer[pos] == '"' || demuxer[pos] == "'") {
          outerQuote = demuxer[pos];
          pos += 1;
          if (pos >= demuxer.length) return false;
        }
        if (demuxer[pos] == '[') {
          final closeIdx = demuxer.indexOf(']', pos + 1);
          if (closeIdx <= pos + 1) return false;
          final parsed = parseStrictTokenList(demuxer.substring(pos + 1, closeIdx));
          if (parsed == null) return false;
          whitelistTokens = parsed;
          pos = closeIdx + 1;
          if (outerQuote != null) {
            if (pos >= demuxer.length || demuxer[pos] != outerQuote) {
              return false;
            }
            pos += 1;
          }
          if (pos < demuxer.length) {
            if (demuxer[pos] != ',') return false;
            pos += 1;
            if (pos >= demuxer.length) return false;
          }
        } else if (outerQuote != null) {
          final endQuote = demuxer.indexOf(outerQuote, pos);
          if (endQuote <= pos) return false;
          final parsed = parseStrictTokenList(demuxer.substring(pos, endQuote));
          if (parsed == null) return false;
          whitelistTokens = parsed;
          pos = endQuote + 1;
          if (pos < demuxer.length) {
            if (demuxer[pos] != ',') return false;
            pos += 1;
            if (pos >= demuxer.length) return false;
          }
        } else {
          final tokens = <String>[];
          while (pos < demuxer.length) {
            final nextComma = demuxer.indexOf(',', pos);
            final end = nextComma == -1 ? demuxer.length : nextComma;
            final seg = demuxer.substring(pos, end);
            if (seg.contains('=')) {
              break;
            }
            if (seg.contains('[') ||
                seg.contains(']') ||
                seg.contains('"') ||
                seg.contains("'")) {
              return false;
            }
            final tok = seg.trim().toLowerCase();
            if (tok.isEmpty) return false;
            tokens.add(tok);
            if (nextComma == -1) {
              pos = demuxer.length;
              break;
            }
            pos = nextComma + 1;
            if (pos >= demuxer.length) return false;
          }
          if (tokens.isEmpty) return false;
          whitelistTokens = tokens;
        }
      } else {
        String val;
        if (demuxer[pos] == '"' || demuxer[pos] == "'") {
          final q = demuxer[pos];
          final endQ = demuxer.indexOf(q, pos + 1);
          if (endQ <= pos + 1) return false;
          val = demuxer.substring(pos + 1, endQ).trim();
          pos = endQ + 1;
          if (pos < demuxer.length) {
            if (demuxer[pos] != ',') return false;
            pos += 1;
            if (pos >= demuxer.length) return false;
          }
        } else {
          final nextComma = demuxer.indexOf(',', pos);
          final end = nextComma == -1 ? demuxer.length : nextComma;
          val = demuxer.substring(pos, end).trim();
          if (nextComma == -1) {
            pos = demuxer.length;
          } else {
            pos = nextComma + 1;
            if (pos >= demuxer.length) return false;
          }
        }
        if (val.isEmpty ||
            val.contains(',') ||
            val.contains('=') ||
            val.contains('"') ||
            val.contains("'")) {
          return false;
        }
        switch (key) {
          case 'http_proxy':
            if (val != expectedStreamVal) return false;
            demuxerHttpProxy = val;
          case 'seg_max_retry':
          case 'rw_timeout':
          case 'timeout':
          case 'reconnect':
          case 'reconnect_streamed':
          case 'reconnect_delay_max':
            if (!RegExp(r'^\d+$').hasMatch(val)) return false;
          case 'strict':
          case 'allowed_extensions':
            if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(val)) return false;
          default:
            return false;
        }
      }
    }

    if (whitelistTokens == null ||
        whitelistTokens.isEmpty ||
        demuxerHttpProxy != expectedStreamVal) {
      return false;
    }
    // 铁律 A：远程白名单回读显式拉黑 file 协议。
    if (whitelistTokens.contains('file')) {
      return false;
    }
    final allowed = expected.isProxied
        ? const {'tcp', 'tls', 'http', 'https', 'crypto', 'httpproxy'}
        : const {'tcp', 'tls', 'http', 'https', 'crypto'};
    for (final token in whitelistTokens) {
      if (!allowed.contains(token)) {
        return false;
      }
    }
    if (!whitelistTokens.contains('http') ||
        !whitelistTokens.contains('https')) {
      return false;
    }
    if (expected.isProxied && !whitelistTokens.contains('httpproxy')) {
      return false;
    }
    return true;
  }

  Future<T> _enqueueNativeProxyWrite<T>(Future<T> Function() task) {
    final prev = _nativeProxyQueue;
    final completer = Completer<void>();
    _nativeProxyQueue = completer.future;
    return () async {
      try {
        await prev;
      } catch (_) {}
      try {
        return await task();
      } finally {
        if (!completer.isCompleted) {
          completer.complete();
        }
      }
    }();
  }

  /// 四入口统一代理写入守卫：
  /// - 真实 NativePlayer 与 nativeProxyWriteHookForTest 均经 _nativeProxyQueue 严格串行化
  ///   「流/代次校验 → 队内实时安全复核 → 三项写入 → 三项回读」（绝不在队内重入停播/入队，防死锁）；
  /// - 仅 applyNetworkProxy() 传递 expectedSeq 参与同代次去重，起播/重连/初始化按 NetworkProxyRuntime.generation 守卫；
  /// - 测试钩子 proxyApplyOverrideForTest 保持非 FIFO 并发代次守卫，兼容既有乱序测试。
  Future<({
    bool ok,
    bool stale,
    bool staleByStream,
    String? blockedMessage,
    int appliedGen,
    ProxyResolution resolution,
  })> _applyProxyGuarded({
    NativePlayer? platform,
    required Uri? targetUri,
    required int expectedGen,
    required ProxyResolution expectedResolution,
    int? expectedSeq,
    bool Function()? isStreamStale,
    bool Function(ProxyResolution writtenRes)? isPostWriteStreamStale,
    SecurityCheckResult Function(ProxyResolution liveRes)? preWriteSafetyCheck,
    bool forceDirect = false,
  }) async {
    bool isProxyStale() =>
        _disposed ||
        NetworkProxyRuntime.generation != expectedGen ||
        (expectedSeq != null && expectedSeq != _proxyApplySeq);

    bool isStreamExpired() => isStreamStale?.call() ?? false;

    bool isPostWriteExpired(ProxyResolution res) =>
        isPostWriteStreamStale != null
            ? isPostWriteStreamStale(res)
            : isStreamExpired();

    bool isAnyStale() => isProxyStale() || isStreamExpired();

    ({
      bool ok,
      bool stale,
      bool staleByStream,
      String? blockedMessage,
      int appliedGen,
      ProxyResolution resolution,
    }) staleResult(ProxyResolution res, {required bool streamExpired}) {
      return (
        ok: false,
        stale: true,
        staleByStream: streamExpired && !isProxyStale(),
        blockedMessage: null,
        appliedGen: expectedGen,
        resolution: res,
      );
    }

    ({
      bool ok,
      bool stale,
      bool staleByStream,
      String? blockedMessage,
      int appliedGen,
      ProxyResolution resolution,
    }) unstoppedBlocked(ProxyResolution res) {
      return (
        ok: false,
        stale: false,
        staleByStream: false,
        blockedMessage: '旧视频尚未安全停播，已阻止写入安全白名单。',
        appliedGen: expectedGen,
        resolution: res,
      );
    }

    if (proxyApplyOverrideForTest != null) {
      if (_nativeStopRequired) {
        return unstoppedBlocked(expectedResolution);
      }
      if (isAnyStale()) {
        return staleResult(
          expectedResolution,
          streamExpired: isStreamExpired(),
        );
      }
      final liveRes =
          forceDirect ? const ProxyResolution.direct() : expectedResolution;
      if (preWriteSafetyCheck != null) {
        final check = preWriteSafetyCheck(liveRes);
        if (!check.allowed) {
          return (
            ok: false,
            stale: false,
            staleByStream: false,
            blockedMessage: check.message,
            appliedGen: expectedGen,
            resolution: liveRes,
          );
        }
      }
      bool ok;
      try {
        ok = await proxyApplyOverrideForTest!(liveRes);
      } catch (_) {
        ok = false;
      }
      if (_nativeStopRequired) {
        _nativeWhitelistMode = _NativeWhitelistMode.unknown;
        return unstoppedBlocked(liveRes);
      }
      final postStreamExpired = isPostWriteExpired(liveRes);
      if (isProxyStale() || postStreamExpired) {
        return staleResult(liveRes, streamExpired: postStreamExpired);
      }
      return (
        ok: ok,
        stale: false,
        staleByStream: false,
        blockedMessage: null,
        appliedGen: expectedGen,
        resolution: liveRes,
      );
    }

    final native = platform ??
        (_player?.platform is NativePlayer
            ? _player!.platform as NativePlayer
            : null);
    final hook = nativeProxyWriteHookForTest;
    if (native == null &&
        (!enableNativePlayer || _player == null) &&
        hook == null &&
        nativePropertyWriteHookForTest == null &&
        nativePropertyReadHookForTest == null) {
      if (_nativeStopRequired) {
        return unstoppedBlocked(expectedResolution);
      }
      if (isAnyStale()) {
        return staleResult(
          expectedResolution,
          streamExpired: isStreamExpired(),
        );
      }
      final liveRes = forceDirect
          ? const ProxyResolution.direct()
          : NetworkProxyRuntime.resolveFor(targetUri);
      if (preWriteSafetyCheck != null) {
        final check = preWriteSafetyCheck(liveRes);
        if (!check.allowed) {
          return (
            ok: false,
            stale: false,
            staleByStream: false,
            blockedMessage: check.message,
            appliedGen: expectedGen,
            resolution: liveRes,
          );
        }
      }
      _nativeWhitelistMode = liveRes.isProxied
          ? _NativeWhitelistMode.remoteProxy
          : _NativeWhitelistMode.remoteStrict;
      _appliedProxyUrl = liveRes.mediaKitProxyUrl;
      return (
        ok: true,
        stale: false,
        staleByStream: false,
        blockedMessage: null,
        appliedGen: expectedGen,
        resolution: liveRes,
      );
    }

    return _enqueueNativeProxyWrite(() async {
      if (_nativeStopRequired) {
        return unstoppedBlocked(expectedResolution);
      }
      if (isAnyStale()) {
        return staleResult(
          expectedResolution,
          streamExpired: isStreamExpired(),
        );
      }
      final liveRes = forceDirect
          ? const ProxyResolution.direct()
          : NetworkProxyRuntime.resolveFor(targetUri);
      if (preWriteSafetyCheck != null) {
        final check = preWriteSafetyCheck(liveRes);
        if (!check.allowed) {
          return (
            ok: false,
            stale: false,
            staleByStream: false,
            blockedMessage: check.message,
            appliedGen: expectedGen,
            resolution: liveRes,
          );
        }
      }
      bool ok;
      if (native == null && hook != null) {
        try {
          ok = await hook(liveRes, targetUri);
        } catch (_) {
          ok = false;
        }
      } else {
        ok = await _applyNativeProxy(
          native,
          targetUri: targetUri,
          resolution: liveRes,
        );
      }
      if (_nativeStopRequired) {
        _nativeWhitelistMode = _NativeWhitelistMode.unknown;
        return unstoppedBlocked(liveRes);
      }
      final postStreamExpired = isPostWriteExpired(liveRes);
      if (isProxyStale() || postStreamExpired) {
        return staleResult(liveRes, streamExpired: postStreamExpired);
      }
      if (ok) {
        _nativeWhitelistMode = liveRes.isProxied
            ? _NativeWhitelistMode.remoteProxy
            : _NativeWhitelistMode.remoteStrict;
        _appliedProxyUrl = liveRes.mediaKitProxyUrl;
      } else {
        _nativeWhitelistMode = _NativeWhitelistMode.unknown;
      }
      return (
        ok: ok,
        stale: false,
        staleByStream: false,
        blockedMessage: null,
        appliedGen: expectedGen,
        resolution: liveRes,
      );
    });
  }

  /// 起播与重连共用的有限重裁决闭环（最多 3 轮：1 次初判 + 2 次重裁决）：
  /// - 实时锁定 NetworkProxyRuntime.generation 与 resolveFor(targetUri)；
  /// - 局部 DNS 校验结果严格绑定签发代次 verifiedDnsGeneration，任何代次变化均使旧 DNS 立即失效
  ///   （即使同一异步等待期间发生 Direct → Proxy → Direct 双切换，也必重跑新鲜 DNS）；
  /// - 经统一守卫写入内核前在队内同步复核代次、实时 allowLan 与已解析 IP，超 3 轮仍变动则 Fail-Closed 中止。
  Future<({
    bool ok,
    bool cancelled,
    String? blockMessage,
    int appliedGen,
    ProxyResolution resolution,
    List<InternetAddress> resolvedAddresses,
  })> _reconcileProxyAndSafetyForPlayback({
    required String cleanUrl,
    required Uri targetUri,
    required bool allowLan,
    bool Function()? allowLanProvider,
    required bool Function() isCancelled,
    required bool announceChecking,
    List<InternetAddress> initialResolvedAddresses = const [],
    int? initialVerifiedDnsGeneration,
    NativePlayer? platform,
  }) async {
    final host = targetUri.host;
    final isIpLiteral = SecurityGuard.isIpLiteral(host);
    var resolvedAddresses =
        isIpLiteral ? const <InternetAddress>[] : initialResolvedAddresses;
    var verifiedDnsGeneration =
        isIpLiteral ? null : initialVerifiedDnsGeneration;

    for (var attempt = 0; attempt < _maxProxyReconcileAttempts; attempt++) {
      if (isCancelled()) {
        return (
          ok: false,
          cancelled: true,
          blockMessage: null,
          appliedGen: NetworkProxyRuntime.generation,
          resolution: const ProxyResolution.direct(),
          resolvedAddresses: resolvedAddresses,
        );
      }
      final proxyGen = NetworkProxyRuntime.generation;
      // 网盘上游按真实目标裁决 DNS，只有播放器到临时回环端口这一段强制直连。
      final proxyRes = NetworkProxyRuntime.resolveFor(targetUri);
      if (proxyRes.isProxied ||
          (!isIpLiteral && verifiedDnsGeneration != proxyGen)) {
        verifiedDnsGeneration = null;
        resolvedAddresses = const <InternetAddress>[];
      }

      if (!proxyRes.isProxied &&
          !isIpLiteral &&
          verifiedDnsGeneration != proxyGen &&
          (enableNativePlayer || _customHostLookup)) {
        final liveAllowLan = allowLanProvider?.call() ?? allowLan;
        final dnsLookupRes = await _checkHostResolution(
          host,
          allowLan: liveAllowLan,
          allowLanProvider: allowLanProvider,
          announceChecking: announceChecking && attempt == 0,
        );
        if (isCancelled()) {
          return (
            ok: false,
            cancelled: true,
            blockMessage: null,
            appliedGen: proxyGen,
            resolution: proxyRes,
            resolvedAddresses: resolvedAddresses,
          );
        }
        if (NetworkProxyRuntime.generation != proxyGen) {
          verifiedDnsGeneration = null;
          resolvedAddresses = const <InternetAddress>[];
          continue;
        }
        if (!dnsLookupRes.result.allowed) {
          return (
            ok: false,
            cancelled: false,
            blockMessage: dnsLookupRes.result.message,
            appliedGen: proxyGen,
            resolution: proxyRes,
            resolvedAddresses: const <InternetAddress>[],
          );
        }
        verifiedDnsGeneration = proxyGen;
        resolvedAddresses = dnsLookupRes.addresses;
      }

      final liveAllowLan = allowLanProvider?.call() ?? allowLan;
      if (!liveAllowLan) {
        final urlRecheck = SecurityGuard.checkUrl(cleanUrl, allowLan: false);
        if (!urlRecheck.allowed) {
          return (
            ok: false,
            cancelled: false,
            blockMessage: urlRecheck.message,
            appliedGen: proxyGen,
            resolution: proxyRes,
            resolvedAddresses: resolvedAddresses,
          );
        }
        if (!proxyRes.isProxied && resolvedAddresses.isNotEmpty) {
          final ipRecheck = SafeHttpClient.checkResolvedAddresses(
            resolvedAddresses,
            allowLan: false,
          );
          if (!ipRecheck.allowed) {
            return (
              ok: false,
              cancelled: false,
              blockMessage: ipRecheck.message,
              appliedGen: proxyGen,
              resolution: proxyRes,
              resolvedAddresses: resolvedAddresses,
            );
          }
        }
      }

      final applyResult = await _applyProxyGuarded(
        forceDirect: _webDavRelay != null,
        platform: platform,
        targetUri: targetUri,
        expectedGen: proxyGen,
        expectedResolution: proxyRes,
        isStreamStale: isCancelled,
        preWriteSafetyCheck: (liveRes) {
          final currentAllowLan = allowLanProvider?.call() ?? allowLan;
          final urlCheck = SecurityGuard.checkUrl(
            cleanUrl,
            allowLan: currentAllowLan,
          );
          if (!urlCheck.allowed) {
            return urlCheck;
          }
          final upstream = _webDavRelay == null ? liveRes : proxyRes;
          if (!upstream.isProxied && !isIpLiteral) {
            if ((enableNativePlayer || _customHostLookup) &&
                (verifiedDnsGeneration != proxyGen ||
                    resolvedAddresses.isEmpty)) {
              return SecurityCheckResult.block(
                SecurityBlockReason.invalidUrl,
                '直连域名安全校验已过期，已中止播放。',
              );
            }
            if (resolvedAddresses.isNotEmpty) {
              return SafeHttpClient.checkResolvedAddresses(
                resolvedAddresses,
                allowLan: currentAllowLan,
              );
            }
          }
          return urlCheck;
        },
      );
      if (isCancelled()) {
        return (
          ok: false,
          cancelled: true,
          blockMessage: null,
          appliedGen: proxyGen,
          resolution: proxyRes,
          resolvedAddresses: resolvedAddresses,
        );
      }
      if (applyResult.blockedMessage != null) {
        return (
          ok: false,
          cancelled: false,
          blockMessage: applyResult.blockedMessage,
          appliedGen: proxyGen,
          resolution: proxyRes,
          resolvedAddresses: resolvedAddresses,
        );
      }
      if (NetworkProxyRuntime.generation != proxyGen) {
        continue;
      }
      if (!applyResult.ok) {
        return (
          ok: false,
          cancelled: false,
          blockMessage: '播放内核安全代理/白名单配置失败，已中止播放。',
          appliedGen: proxyGen,
          resolution: proxyRes,
          resolvedAddresses: resolvedAddresses,
        );
      }

      final finalAllowLan = allowLanProvider?.call() ?? allowLan;
      if (!finalAllowLan) {
        final finalUrlCheck =
            SecurityGuard.checkUrl(cleanUrl, allowLan: false);
        if (!finalUrlCheck.allowed) {
          return (
            ok: false,
            cancelled: false,
            blockMessage: finalUrlCheck.message,
            appliedGen: proxyGen,
            resolution: proxyRes,
            resolvedAddresses: resolvedAddresses,
          );
        }
        if (!proxyRes.isProxied && resolvedAddresses.isNotEmpty) {
          final finalIpCheck = SafeHttpClient.checkResolvedAddresses(
            resolvedAddresses,
            allowLan: false,
          );
          if (!finalIpCheck.allowed) {
            return (
              ok: false,
              cancelled: false,
              blockMessage: finalIpCheck.message,
              appliedGen: proxyGen,
              resolution: proxyRes,
              resolvedAddresses: resolvedAddresses,
            );
          }
        }
      }
      if (NetworkProxyRuntime.generation != proxyGen) {
        continue;
      }
      _appliedProxyUrl = applyResult.resolution.mediaKitProxyUrl;
      _lastAppliedProxySettings = NetworkProxyRuntime.current;
      return (
        ok: true,
        cancelled: false,
        blockMessage: null,
        appliedGen: proxyGen,
        resolution: applyResult.resolution,
        resolvedAddresses: resolvedAddresses,
      );
    }

    return (
      ok: false,
      cancelled: false,
      blockMessage: '代理配置持续变更，已安全中止本次播放，请稍后重试。',
      appliedGen: NetworkProxyRuntime.generation,
      resolution: const ProxyResolution.direct(),
      resolvedAddresses: const <InternetAddress>[],
    );
  }

  /// 代理变更后写入播放内核（按当前目标流动态切换 stream-lavf-o 与 demuxer-lavf-o），
  /// 内部统一串行代次保护与同目标/同流代次/同 allowLan 并发合并，彻底杜绝 A→B→A 与跨剧集旧结果回写污染（P1-A）。
  Future<bool> applyNetworkProxy() =>
      _startOrReuseNetworkProxyApply().boolFuture;

  Future<_ProxyApplyOutcome> _applyNetworkProxyDetailed() =>
      _startOrReuseNetworkProxyApply().detailedFuture;

  ({
    NetworkProxySettings settings,
    int generation,
    Uri? targetUri,
    int? openGeneration,
    bool liveAllowLan,
    Future<_ProxyApplyOutcome> detailedFuture,
    Future<bool> boolFuture,
  }) _startOrReuseNetworkProxyApply() {
    final activeUrl = _manualStop ? null : _activeCleanUrl;
    final targetUri = activeUrl != null ? Uri.tryParse(activeUrl) : null;
    final expectedSettings = NetworkProxyRuntime.current;
    final expectedGen = NetworkProxyRuntime.generation;
    final openGenKey = activeUrl != null ? _openGeneration : null;
    final observedOpenGen = _openGeneration;
    final liveAllowLan = _activeAllowLanProvider?.call() ?? _activeAllowLan;
    final inflight = _inflightProxyApply;
    if (inflight != null &&
        inflight.settings == expectedSettings &&
        inflight.generation == expectedGen &&
        inflight.targetUri == targetUri &&
        inflight.openGeneration == openGenKey &&
        inflight.liveAllowLan == liveAllowLan) {
      return inflight;
    }
    final seq = ++_proxyApplySeq;
    final res = NetworkProxyRuntime.resolveFor(targetUri);
    final detailedFuture = _runNetworkProxyApply(
      seq: seq,
      expectedGen: expectedGen,
      expectedSettings: expectedSettings,
      targetUri: targetUri,
      resolution: res,
      activeUrlAtStart: activeUrl,
      openGenAtStart: observedOpenGen,
    );
    final boolFuture = detailedFuture.then(
      (outcome) => outcome == _ProxyApplyOutcome.applied,
    );
    final entry = (
      settings: expectedSettings,
      generation: expectedGen,
      targetUri: targetUri,
      openGeneration: openGenKey,
      liveAllowLan: liveAllowLan,
      detailedFuture: detailedFuture,
      boolFuture: boolFuture,
    );
    _inflightProxyApply = entry;
    detailedFuture.whenComplete(() {
      if (identical(_inflightProxyApply, entry)) {
        _inflightProxyApply = null;
      }
    });
    return entry;
  }

  /// 统一在 _nativeProxyQueue 队外执行安全拦截停播与空闲直连收口（绝不在队内重入，防止死锁）：
  /// - 递增 _openGeneration 并记录 stopOpenGen，确保停播期间若用户起播新流 Y，空闲直连写绝不覆盖 Y；
  /// - 空闲收口强制传 forceDirect: true，避免 targetUri == null 在 system 模式下误写系统代理。
  Future<void> _abortActiveStreamOnProxyBlock({
    required String reason,
    required int seq,
    required int expectedGen,
    required NetworkProxySettings expectedSettings,
  }) async {
    // ① 先停播拦截（彻底清理 _activeCleanUrl 与字幕状态，并封顶 _retryCount 防止后台恢复或误重连）
    _releaseRelay();
    _manualStop = true;
    _wasPlayingBeforePause = false;
    _retrying = false;
    _retryCount = 3;
    _retryToken += 1;
    _opening = false;
    _activeGeneration = 0;
    final stopOpenGen = ++_openGeneration;
    _hasPlaybackError = true;
    _isPlaying = false;
    _isBuffering = false;
    _activeCleanUrl = null;
    _currentUrlSanitized = '';
    _resetSubtitleState();
    _statusText = '代理切换已拦截：$reason';
    notifyListeners();
    final player = _player;
    if (player != null) {
      final stopped = await _stopNativeSerialized(player);
      if (!stopped) {
        _nativeWhitelistMode = _NativeWhitelistMode.unknown;
        return;
      }
    }
    if (_disposed ||
        _openGeneration != stopOpenGen ||
        _activeCleanUrl != null ||
        seq != _proxyApplySeq ||
        NetworkProxyRuntime.generation != expectedGen ||
        NetworkProxyRuntime.current != expectedSettings) {
      return;
    }
    // ② 停播后再把空闲内核强制写成严格直连（严格白名单、http_proxy=none，绑定 stopOpenGen 防覆写新流 Y）
    final idleApply = await _applyProxyGuarded(
      targetUri: null,
      expectedGen: expectedGen,
      expectedResolution: const ProxyResolution.direct(),
      expectedSeq: seq,
      forceDirect: true,
      isStreamStale: () =>
          _openGeneration != stopOpenGen || _activeCleanUrl != null,
    );
    if (!_disposed &&
        _openGeneration == stopOpenGen &&
        _activeCleanUrl == null &&
        seq == _proxyApplySeq &&
        NetworkProxyRuntime.generation == expectedGen &&
        NetworkProxyRuntime.current == expectedSettings &&
        idleApply.ok) {
      _appliedProxyUrl = idleApply.resolution.mediaKitProxyUrl;
      _lastAppliedProxySettings = expectedSettings;
      notifyListeners();
    }
  }

  /// 起播/重连 open() 后若检测到代理变更，按结构化结果做有限收口（最多跟随 2 次更新切换）：
  /// - applied：继续倍速/进度/字幕恢复；
  /// - blocked / staleByStream：流已停播或已切集，直接中止；
  /// - failed / 持续 staleByNewerProxy：Fail-Closed 中止并停播已发出的 open()。
  Future<bool> _settlePostOpenProxy({
    required int generation,
    required String activeUrl,
    required Player? player,
  }) async {
    var outcome = await _applyNetworkProxyDetailed();
    for (var i = 0;
        outcome == _ProxyApplyOutcome.staleByNewerProxy &&
            i < 2 &&
            !_disposed &&
            !_manualStop &&
            generation == _openGeneration &&
            _activeCleanUrl == activeUrl;
        i++) {
      final inflight = _inflightProxyApply;
      if (inflight != null &&
          inflight.generation == NetworkProxyRuntime.generation &&
          inflight.openGeneration == generation) {
        final inflightOutcome = await inflight.detailedFuture;
        if (_disposed ||
            _manualStop ||
            generation != _openGeneration ||
            _activeCleanUrl != activeUrl) {
          return false;
        }
        outcome = inflightOutcome;
        if (outcome != _ProxyApplyOutcome.staleByNewerProxy) {
          break;
        }
        continue;
      }
      outcome = await _applyNetworkProxyDetailed();
    }
    if (_disposed ||
        _manualStop ||
        generation != _openGeneration ||
        _activeCleanUrl != activeUrl) {
      return false;
    }
    if (outcome == _ProxyApplyOutcome.applied) {
      return true;
    }
    if (outcome == _ProxyApplyOutcome.blocked ||
        outcome == _ProxyApplyOutcome.staleByStream) {
      return false;
    }
    if (_webDavRelay != null) {
      _releaseRelay();
      _activeCleanUrl = null;
      _manualStop = true;
    }
    _hasPlaybackError = true;
    _isPlaying = false;
    _hasNativeStream = false;
    _mediaReady = false;
    _statusText = '代理切换收口失败，已安全中止播放。';
    notifyListeners();
    if (player != null) {
      await _stopNativeSerialized(player);
    }
    return false;
  }

  Future<_ProxyApplyOutcome> _runNetworkProxyApply({
    required int seq,
    required int expectedGen,
    required NetworkProxySettings expectedSettings,
    required Uri? targetUri,
    required ProxyResolution resolution,
    required String? activeUrlAtStart,
    required int openGenAtStart,
  }) async {
    // 原生旧流尚未确认停播时（即使新起播已清 _manualStop、正等待第二次 stop），严禁写入远端代理或白名单。
    if (_nativeStopRequired) {
      _statusText = '旧视频尚未安全停播，已阻止切换代理，请先停止播放后重试。';
      notifyListeners();
      return _ProxyApplyOutcome.failed;
    }
    // 本地播放期间（铁律 A）绝不往本地会话写入 httpproxy 或打断本地播放；
    // 待 stop() 或 openRemoteStream() 时按最新代次强制重刷严格远程白名单。
    if (_isLocalPlayback) {
      return _ProxyApplyOutcome.applied;
    }
    // 原生停播失败时旧流仍可能存活（甚至处于 localOnly），严禁按空闲态向旧流写入远端代理或白名单。
    if ((_manualStop && _hasNativeStream) ||
        _nativeWhitelistMode == _NativeWhitelistMode.localOnly) {
      _statusText = '旧视频尚未安全停播，已阻止切换代理，请先停止播放后重试。';
      notifyListeners();
      return _ProxyApplyOutcome.failed;
    }
    final isActiveStream = activeUrlAtStart != null;
    bool isStreamExpired() => isActiveStream
        ? (_nativeStopRequired ||
            _manualStop ||
            _openGeneration != openGenAtStart ||
            _activeCleanUrl != activeUrlAtStart)
        : (_nativeStopRequired ||
            _openGeneration != openGenAtStart ||
            _activeCleanUrl != null ||
            _isLocalPlayback ||
            _hasNativeStream ||
            _nativeWhitelistMode == _NativeWhitelistMode.localOnly);

    // 若空闲期间发起的 apply 在写完瞬间恰遇新流起播，仅当新流所需代理通道与已写通道不一致时判过期，
    // 既杜绝 system+NO_PROXY 串写，又不误杀同代理代次的并发设置写入。
    bool isPostWriteExpired(ProxyResolution writtenRes) {
      if (isActiveStream) {
        return isStreamExpired();
      }
      if (_nativeStopRequired ||
          _isLocalPlayback ||
          _nativeWhitelistMode == _NativeWhitelistMode.localOnly ||
          (_manualStop && _hasNativeStream)) {
        return true;
      }
      if (_openGeneration == openGenAtStart && _activeCleanUrl == null) {
        return false;
      }
      final currentUrl = _manualStop ? null : _activeCleanUrl;
      if (currentUrl == null) return false;
      final currentRes = _playbackResolution(Uri.tryParse(currentUrl));
      return currentRes.isProxied != writtenRes.isProxied ||
          currentRes.mediaKitProxyUrl != writtenRes.mediaKitProxyUrl;
    }

    // 播放中（active stream）每次切向直连必做新鲜 URL + Fail-Closed DNS 预检（零跨切换缓存）：
    // 防止 Direct → Proxy → 撤 allowLan → Direct 或 DNS Rebinding 绕过校验。
    var resolvedAddresses = const <InternetAddress>[];
    if (isActiveStream && !resolution.isProxied && targetUri != null) {
      final liveAllowLan = _activeAllowLanProvider?.call() ?? _activeAllowLan;
      final urlCheckFirst =
          SecurityGuard.checkUrl(activeUrlAtStart, allowLan: liveAllowLan);
      ({SecurityCheckResult result, List<InternetAddress> addresses})? dnsRes;
      if (urlCheckFirst.allowed &&
          !SecurityGuard.isIpLiteral(targetUri.host) &&
          (enableNativePlayer || _customHostLookup)) {
        dnsRes = await _checkHostResolution(
          targetUri.host,
          allowLan: liveAllowLan,
          allowLanProvider: _activeAllowLanProvider,
          announceChecking: false,
        );
        if (_disposed ||
            seq != _proxyApplySeq ||
            NetworkProxyRuntime.generation != expectedGen ||
            NetworkProxyRuntime.current != expectedSettings) {
          return _ProxyApplyOutcome.staleByNewerProxy;
        }
        if (isStreamExpired()) {
          return _ProxyApplyOutcome.staleByStream;
        }
        if (dnsRes.result.allowed) {
          resolvedAddresses = dnsRes.addresses;
        }
      }
      if (isStreamExpired()) {
        return _ProxyApplyOutcome.staleByStream;
      }
      final recheckAllowLan =
          _activeAllowLanProvider?.call() ?? _activeAllowLan;
      final urlRecheck =
          SecurityGuard.checkUrl(activeUrlAtStart, allowLan: recheckAllowLan);
      final dnsBlocked = dnsRes != null && !dnsRes.result.allowed;
      final ipRecheck = (dnsRes == null ||
              dnsBlocked ||
              recheckAllowLan ||
              dnsRes.addresses.isEmpty)
          ? null
          : SafeHttpClient.checkResolvedAddresses(
              dnsRes.addresses,
              allowLan: false,
            );
      final blocked = !urlCheckFirst.allowed ||
          dnsBlocked ||
          !urlRecheck.allowed ||
          (ipRecheck != null && !ipRecheck.allowed);
      if (blocked) {
        final reason = !urlCheckFirst.allowed
            ? urlCheckFirst.message
            : dnsBlocked
                ? dnsRes.result.message
                : !urlRecheck.allowed
                    ? urlRecheck.message
                    : ipRecheck!.message;
        await _abortActiveStreamOnProxyBlock(
          reason: reason,
          seq: seq,
          expectedGen: expectedGen,
          expectedSettings: expectedSettings,
        );
        return _ProxyApplyOutcome.blocked;
      }
    }

    if (isStreamExpired()) {
      return _ProxyApplyOutcome.staleByStream;
    }

    final applyResult = await _applyProxyGuarded(
      forceDirect: _webDavRelay != null,
      targetUri: targetUri,
      expectedGen: expectedGen,
      expectedResolution: resolution,
      expectedSeq: seq,
      isStreamStale: isStreamExpired,
      isPostWriteStreamStale: isPostWriteExpired,
      preWriteSafetyCheck: isActiveStream
          ? (liveRes) {
              final currentAllowLan =
                  _activeAllowLanProvider?.call() ?? _activeAllowLan;
              final urlCheck = SecurityGuard.checkUrl(
                activeUrlAtStart,
                allowLan: currentAllowLan,
              );
              if (!urlCheck.allowed) {
                return urlCheck;
              }
              if (!liveRes.isProxied && resolvedAddresses.isNotEmpty) {
                return SafeHttpClient.checkResolvedAddresses(
                  resolvedAddresses,
                  allowLan: currentAllowLan,
                );
              }
              return urlCheck;
            }
          : null,
    );
    // 严格核对代次与最新配置：已被更新切换（如 A→B→A）取代的迟到结果绝不写回状态。
    if (_disposed ||
        seq != _proxyApplySeq ||
        NetworkProxyRuntime.generation != expectedGen ||
        NetworkProxyRuntime.current != expectedSettings) {
      return _ProxyApplyOutcome.staleByNewerProxy;
    }
    if (applyResult.blockedMessage != null) {
      if (isStreamExpired()) {
        return _ProxyApplyOutcome.staleByStream;
      }
      await _abortActiveStreamOnProxyBlock(
        reason: applyResult.blockedMessage!,
        seq: seq,
        expectedGen: expectedGen,
        expectedSettings: expectedSettings,
      );
      return _ProxyApplyOutcome.blocked;
    }
    if (applyResult.stale || isPostWriteExpired(applyResult.resolution)) {
      return (applyResult.staleByStream ||
              isPostWriteExpired(applyResult.resolution))
          ? _ProxyApplyOutcome.staleByStream
          : _ProxyApplyOutcome.staleByNewerProxy;
    }
    if (applyResult.ok) {
      _appliedProxyUrl = applyResult.resolution.mediaKitProxyUrl;
      _lastAppliedProxySettings = expectedSettings;
      notifyListeners();
      return _ProxyApplyOutcome.applied;
    }
    _statusText = '代理或安全白名单写入播放内核失败，下次起播前将强制校验并拦截。';
    notifyListeners();
    return _ProxyApplyOutcome.failed;
  }

  /// 关键属性由同一条 FIFO 路径写入并回读，不能仅凭写入调用完成确认安全。
  Future<bool> _applyNativeProxy(
    NativePlayer? platform, {
    Uri? targetUri,
    ProxyResolution resolution = const ProxyResolution.direct(),
    bool localOnly = false,
  }) async {
    if (platform == null && enableNativePlayer) return false;
    final options = <String, String>{
      'http-proxy': resolution.mediaKitProxyUrl,
      'stream-lavf-o': localOnly
          ? 'http_proxy=none'
          : NetworkProxyRuntime.mediaKitLavfOptionsFor(
              targetUri,
              resolution: resolution,
            ),
      'demuxer-lavf-o': localOnly
          ? 'allowed_extensions=ALL,protocol_whitelist=[file,crypto],http_proxy=none'
          : NetworkProxyRuntime.mediaKitDemuxerLavfOptionsFor(
              targetUri,
              resolution: resolution,
            ),
      'http-header-fields': '',
    };
    var ok = true;
    for (final entry in options.entries) {
      // P1-04：四项属性异步写入之间逐项复核停播状态与本地态，停播失败立即中止剩余写入。
      if (_nativeStopRequired || (!localOnly && _isLocalPlayback)) {
        return false;
      }
      if (!await _writeNativeProperty(entry.key, entry.value, platform: platform)) {
        ok = false;
      }
    }
    if (!ok || _nativeStopRequired || (!localOnly && _isLocalPlayback)) {
      return false;
    }
    final read = platform != null
        ? (String name) => platform.getProperty(name)
        : nativePropertyReadHookForTest;
    if (read == null) return !enableNativePlayer;
    try {
      final proxy = await read('http-proxy');
      final stream = await read('stream-lavf-o');
      final demuxer = await read('demuxer-lavf-o');
      final headers = await read('http-header-fields');
      if (headers.trim().isNotEmpty) return false;
      if (localOnly) {
        String normalize(String s) => s
            .replaceAll(RegExp(r'''["'\[\]]'''), '')
            .trim();
        return normalize(proxy).isEmpty &&
            normalize(stream) == 'http_proxy=none' &&
            normalize(demuxer) ==
                'allowed_extensions=ALL,protocol_whitelist=file,crypto,http_proxy=none';
      }
      return verifyNativeProxyReadback(
        expected: resolution,
        actualHttpProxy: proxy,
        actualStreamLavf: stream,
        actualDemuxerLavf: demuxer,
      );
    } catch (_) {
      return false;
    }
  }

  Future<void> _setNativeSubtitleTrack(SubtitleTrack track) async {
    if (setSubtitleTrackOverrideForTest != null) {
      await setSubtitleTrackOverrideForTest!(track);
      return;
    }
    await _player?.setSubtitleTrack(track);
  }

  /// 带 loadSeq + syncCompleter + 超时收敛的外挂字幕重挂 helper，
  /// 供断流重连恢复与 setSubtitlesEnabled(true) 共用，防止 _awaitingExternalTrackSync 永久卡死（P1-C）。
  Future<void> _restoreExternalSubtitleAfterReconnect(
    ({
      String vtt,
      String title,
      String baseTitle,
      String? syncedTrackId,
    }) ext, {
    required int expectedOpenGen,
    required String expectedActiveUrl,
    required int expectedLoadSeq,
  }) async {
    if (_disposed ||
        _manualStop ||
        expectedOpenGen != _openGeneration ||
        expectedActiveUrl != _activeCleanUrl ||
        expectedLoadSeq != _externalLoadSeq) {
      return;
    }
    await _reattachExternalSubtitle(
      ext,
      expectedLoadSeq: expectedLoadSeq,
      allocateTitle: false,
    );
  }

  Future<bool> _reattachExternalSubtitle(
    ({
      String vtt,
      String title,
      String baseTitle,
      String? syncedTrackId,
    }) ext, {
    required int expectedLoadSeq,
    required bool allocateTitle,
  }) async {
    if (_disposed || expectedLoadSeq != _externalLoadSeq) {
      return false;
    }
    final nativeTitle = allocateTitle
        ? _allocateExternalTrackTitle(ext.baseTitle)
        : ext.title;
    final updatedExt = (
      vtt: ext.vtt,
      title: nativeTitle,
      baseTitle: ext.baseTitle,
      syncedTrackId: null,
    );
    final needConfirmation =
        enableNativePlayer || requireExternalTrackSyncForTest;
    final syncCompleter = needConfirmation ? Completer<bool>() : null;
    _externalSyncCompleter = syncCompleter;
    // 重挂仅针对已确认的外挂字幕：等待确认期间仍保留 _pendingRollbackSnapshot 指向该已确认外挂，
    // 防止在重挂等待期内遭遇二次重连或关闭再开启时把已确认外挂误丢。
    if (needConfirmation) {
      _pendingRollbackSnapshot = (
        externalTitle: nativeTitle,
        activeExternal: updatedExt,
        selected: SubtitleTrack.no(),
        remembered: null,
        enabled: _subtitlesEnabled,
      );
    }
    _preExternalTrackIds = _subtitleTracks.map((t) => t.id).toSet();
    _externalSubtitleTitle = nativeTitle;
    _activeExternalSubtitle = updatedExt;
    final track = SubtitleTrack.data(
      updatedExt.vtt,
      title: nativeTitle,
      language: 'und',
    );
    _selectedSubtitle = track;
    _rememberedSubtitle = track;
    _awaitingExternalTrackSync = needConfirmation;
    notifyListeners();

    try {
      await _setNativeSubtitleTrack(track);
      if (_disposed || expectedLoadSeq != _externalLoadSeq) {
        return false;
      }
      if (syncCompleter != null) {
        final confirmed = await syncCompleter.future.timeout(
          externalSyncTimeout,
          onTimeout: () => false,
        );
        if (_disposed || expectedLoadSeq != _externalLoadSeq) {
          return false;
        }
        if (!confirmed) {
          if (identical(_externalSyncCompleter, syncCompleter)) {
            _completeExternalSync(false);
          }
          _pendingRollbackSnapshot = null;
          _awaitingExternalTrackSync = false;
          _preExternalTrackIds = const {};
          _selectedSubtitle = SubtitleTrack.no();
          _rememberedSubtitle = null;
          notifyListeners();
          return false;
        }
      }
      return true;
    } catch (_) {
      if (!_disposed && expectedLoadSeq == _externalLoadSeq) {
        if (identical(_externalSyncCompleter, syncCompleter)) {
          _completeExternalSync(false);
        }
        _pendingRollbackSnapshot = null;
        _awaitingExternalTrackSync = false;
        _preExternalTrackIds = const {};
        _selectedSubtitle = SubtitleTrack.no();
        _rememberedSubtitle = null;
        notifyListeners();
      }
      return false;
    }
  }

  Future<void> setSubtitlesEnabled(bool enabled) async {
    final pendingSnap =
        _awaitingExternalTrackSync ? _pendingRollbackSnapshot : null;
    final opSeq = ++_externalLoadSeq;
    _completeExternalSync(false);
    _pendingRollbackSnapshot = null;
    _awaitingExternalTrackSync = false;
    _preExternalTrackIds = const {};
    // 若打断了未确认外挂导入，先将状态归位到已确认基线，防止随后重新开启时未确认字幕复活（P1-C）。
    if (pendingSnap != null) {
      _activeExternalSubtitle = pendingSnap.activeExternal;
      _externalSubtitleTitle = pendingSnap.externalTitle;
      _rememberedSubtitle = pendingSnap.remembered;
    }
    _subtitlesEnabled = enabled;
    if (!enabled) {
      _selectedSubtitle = SubtitleTrack.no();
      notifyListeners();
      await _setNativeSubtitleTrack(SubtitleTrack.no());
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
      await _setNativeSubtitleTrack(remembered);
      return;
    }
    // 仅当重连清轨或尚无有效数字 id 时才重挂外挂字幕。
    final ext = _activeExternalSubtitle;
    if (ext != null) {
      await _reattachExternalSubtitle(
        ext,
        expectedLoadSeq: opSeq,
        allocateTitle: false,
      );
      return;
    }
    notifyListeners();
    await _setNativeSubtitleTrack(SubtitleTrack.auto());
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
      _externalSubtitleTitle = '';
    } else if (track.id == 'auto') {
      _rememberedSubtitle = track;
      _activeExternalSubtitle = null;
      _externalSubtitleTitle = '';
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
        _externalSubtitleTitle = '';
      }
    }
    notifyListeners();
    await _setNativeSubtitleTrack(track);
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
      await _setNativeSubtitleTrack(track);
      if (_disposed || loadSeq != _externalLoadSeq) {
        return false;
      }
      if (syncCompleter != null) {
        // 原生模式必须等待 libmpv tracks 流实际回报匹配唯一标题的新轨道才认定挂载成功（P1-B）。
        final confirmed = await syncCompleter.future.timeout(
          externalSyncTimeout,
          onTimeout: () => false,
        );
        if (_disposed || loadSeq != _externalLoadSeq) {
          return false;
        }
        if (!confirmed) {
          if (identical(_externalSyncCompleter, syncCompleter)) {
            _completeExternalSync(false);
          }
          rollbackIfCurrent();
          return false;
        }
      } else if (loadSeq == _externalLoadSeq) {
        _pendingRollbackSnapshot = null;
      }
      return true;
    } catch (_) {
      if (!_disposed && loadSeq == _externalLoadSeq) {
        if (identical(_externalSyncCompleter, syncCompleter)) {
          _completeExternalSync(false);
        }
        rollbackIfCurrent();
      }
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
