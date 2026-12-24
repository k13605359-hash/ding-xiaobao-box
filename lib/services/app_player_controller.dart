import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/constants/app_meta.dart';
import '../core/network/safe_http_client.dart';
import '../core/security/log_sanitizer.dart';
import '../core/security/security_guard.dart';

/// 播放进度回调（用于观看历史与断点续播）。
typedef PlaybackProgressCallback = void Function(
  Duration position,
  Duration duration,
);

/// 应用级单一可复用播放器控制器：
/// - 遵循 media_kit 1.2.6 避坑规范（全局复用单一 Player，防 Windows #1449 重复 dispose）。
/// - 严格收紧 protocolWhitelist 为 ['tcp', 'tls', 'http', 'https', 'crypto']，防恶意 m3u8 借 libmpv 读本机文件。
/// - 显式 ytdl=no，封死 mpv ytdl_hook 换行注入（CVE-2026-123095）。
/// - 交给 libmpv 前预解析 DNS 并校验全部 IP（防域名指向内网/回环）。
///   边界说明：libmpv 内部 HTTP 302 跟随不经过本校验（内核能力边界，M2 二审已明示）。
/// - openRemoteStream 代次计数防切集竞态；处理生命周期恢复与退出前 stop()+dispose()。
/// - 弱网出错时最多自动重连 3 次（退避 + 点播续播）。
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
  int _retryCount = 0;
  int _openGeneration = 0;

  bool _isPlaying = false;
  bool _isBuffering = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double _rate = 1.0;
  double _volume = 100.0;
  double _volumeBeforeMute = 100.0;
  String _statusText = '就绪：请输入标准视频直链或从片源选择剧集播放。';
  String _currentTitle = '';
  String _currentUrlSanitized = '';

  String? _activeCleanUrl;
  Map<String, String> _activeHeaders = const {};
  bool _activeAllowLan = false;

  PlaybackProgressCallback? _onProgress;
  VoidCallback? _onCompleted;
  DateTime _lastProgressReport = DateTime.fromMillisecondsSinceEpoch(0);

  VideoController? get videoController => _videoController;
  bool get isPlaying => _isPlaying;
  bool get isBuffering => _isBuffering;
  Duration get position => _position;
  Duration get duration => _duration;
  double get rate => _rate;
  double get volume => _volume;
  String get statusText => _statusText;
  String get currentTitle => _currentTitle;
  String get currentUrlSanitized => _currentUrlSanitized;
  bool get hasActiveMedia =>
      _currentUrlSanitized.isNotEmpty || _activeCleanUrl != null;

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
        await platform.setProperty(
          'stream-lavf-o',
          'reconnect=1,reconnect_streamed=1,reconnect_delay_max=5',
        );
      }();
    }

    _subscriptions.addAll([
      player.stream.playing.listen((playing) {
        if (_disposed) return;
        _isPlaying = playing;
        if (!playing) {
          _reportProgress(force: true);
        }
        notifyListeners();
      }),
      player.stream.buffering.listen((buffering) {
        if (_disposed) return;
        _isBuffering = buffering;
        notifyListeners();
      }),
      player.stream.position.listen((pos) {
        if (_disposed) return;
        _position = pos;
        _reportProgress();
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
      player.stream.error.listen((error) {
        if (_disposed || error.isEmpty) return;
        final safeError = LogSanitizer.sanitize(error);
        _statusText = '播放异常：$safeError';
        notifyListeners();
        unawaited(_maybeRetryAfterError(safeError));
      }),
    ]);

    _player = player;
    _videoController = controller;
  }

  /// 校验并播放远程直链（所有播放入口统一走此方法，确保安全防线不被绕过）。
  ///
  /// [startPosition] 断点续播起点；[onProgress] 每 5 秒及暂停/停止/切换时回报进度；
  /// [onCompleted] 自然播完时回调（用于自动连播下一集）。
  Future<bool> openRemoteStream(
    String rawUrl, {
    String? title,
    Map<String, String> httpHeaders = const {},
    required bool allowLan,
    Duration? startPosition,
    double? rate,
    PlaybackProgressCallback? onProgress,
    VoidCallback? onCompleted,
  }) async {
    if (_disposed) {
      return false;
    }
    final generation = ++_openGeneration;

    final extracted = StreamUrlExtractor.extract(rawUrl);
    final cleanUrl = extracted.url;
    if (cleanUrl.isEmpty) {
      _statusText = '提示：播放地址为空，请先输入或选择有效的视频直链。';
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

    // DNS 前置校验：域名解析到回环/链路本地/保留（或未授权局域网）地址时拦截。
    // 测试模式下仅在显式注入 hostLookup 时执行，避免离线单测依赖外网 DNS。
    final host = securityCheck.normalizedUri!.host;
    if ((enableNativePlayer || _customHostLookup) &&
        !SecurityGuard.isIpLiteral(host)) {
      final dnsCheck = await _checkHostResolution(host, allowLan: allowLan);
      if (_disposed || generation != _openGeneration) {
        return false;
      }
      if (dnsCheck != null && !dnsCheck.allowed) {
        _statusText = dnsCheck.message;
        notifyListeners();
        return false;
      }
    }

    final mergedHeaders = _normalizeHeaders({
      ...extracted.headers,
      ...httpHeaders,
    });
    final sanitized = LogSanitizer.sanitize(cleanUrl);

    // 切换前先把上一段播放的进度落盘，再挂接新回调。
    _reportProgress(force: true);
    _onProgress = onProgress;
    _onCompleted = onCompleted;
    _lastProgressReport = DateTime.fromMillisecondsSinceEpoch(0);

    _activeCleanUrl = cleanUrl;
    _activeHeaders = mergedHeaders;
    _activeAllowLan = allowLan;
    _currentTitle = (title ?? '').trim();
    _currentUrlSanitized = sanitized;
    _manualStop = false;
    _retryCount = 0;
    _position = startPosition ?? Duration.zero;
    _duration = Duration.zero;
    if (rate != null) {
      _rate = rate;
    }

    if (!enableNativePlayer) {
      _statusText = '当前为测试模式，已校验并接收直链：$sanitized';
      notifyListeners();
      return true;
    }

    try {
      _ensureInitialized();
      _statusText = '正在加载：$sanitized';
      notifyListeners();
      await _nativeConfigured;
      if (_disposed || generation != _openGeneration) return false;

      // 显式写入/清空 mpv user-agent 与 referrer，避免上一片请求头残留。
      final platform = _player!.platform;
      if (platform is NativePlayer) {
        final ua = mergedHeaders['User-Agent'] ?? '';
        final ref = mergedHeaders['Referer'] ?? '';
        await platform.setProperty('user-agent', ua);
        await platform.setProperty('referrer', ref);
      }
      if (_disposed || generation != _openGeneration) return false;

      final start = (startPosition != null && startPosition > Duration.zero)
          ? startPosition
          : null;
      // 始终显式传 httpHeaders（空 Map 而非 null），避免 media_kit Media.cache 复用旧头。
      await _player!.open(
        Media(cleanUrl, httpHeaders: mergedHeaders, start: start),
      );
      if (_disposed || generation != _openGeneration) return false;
      await _player!.setRate(_rate);
      return true;
    } catch (e) {
      if (_disposed || generation != _openGeneration) return false;
      _statusText = '启动播放失败：${LogSanitizer.sanitize(e.toString())}';
      notifyListeners();
      return false;
    }
  }

  /// 返回 null 表示 DNS 不可用/超时（交由内核自行解析，攻击者亦无法借此指向内网）。
  Future<SecurityCheckResult?> _checkHostResolution(
    String host, {
    required bool allowLan,
  }) async {
    _statusText = '正在校验地址安全…';
    notifyListeners();
    try {
      final addresses = await _hostLookup(host).timeout(dnsCheckTimeout);
      if (addresses.isEmpty) return null;
      return SafeHttpClient.checkResolvedAddresses(
        addresses,
        allowLan: allowLan,
      );
    } catch (_) {
      return null;
    }
  }

  void _reportProgress({bool force = false}) {
    final callback = _onProgress;
    if (callback == null || _position <= Duration.zero) {
      return;
    }
    final now = DateTime.now();
    if (!force && now.difference(_lastProgressReport) < progressReportInterval) {
      return;
    }
    _lastProgressReport = now;
    callback(_position, _duration);
  }

  void _handleCompleted() {
    if (_duration > Duration.zero) {
      _position = _duration;
    }
    _reportProgress(force: true);
    final onCompleted = _onCompleted;
    if (onCompleted != null) {
      scheduleMicrotask(onCompleted);
    }
  }

  /// 测试辅助：模拟内核回报进度。
  @visibleForTesting
  void debugEmitProgress(Duration position, Duration duration) {
    _position = position;
    _duration = duration;
    _reportProgress(force: true);
  }

  /// 测试辅助：模拟当前集自然播完。
  @visibleForTesting
  void debugEmitCompleted() => _handleCompleted();

  Future<void> _maybeRetryAfterError(String safeError) async {
    final activeUrl = _activeCleanUrl;
    final player = _player;
    if (_disposed ||
        _manualStop ||
        _retrying ||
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
      _statusText = '播放中断，正在第 $attempt/3 次重连…（$safeError）';
      notifyListeners();
      await Future<void>.delayed(Duration(seconds: attempt));
      if (_disposed ||
          _manualStop ||
          generation != _openGeneration ||
          _activeCleanUrl != activeUrl) {
        return;
      }
      await player.open(Media(activeUrl, httpHeaders: _activeHeaders));
      if (lastPosition > Duration.zero && knownDuration > Duration.zero) {
        await player.seek(lastPosition);
      }
    } catch (e) {
      if (!_disposed) {
        _statusText = '重连失败：${LogSanitizer.sanitize(e.toString())}';
        notifyListeners();
      }
    } finally {
      _retrying = false;
    }
  }

  Future<void> playOrPause() async {
    final player = _player;
    if (player == null) {
      _statusText = '提示：当前没有正在播放的媒体，请先点击“播放”。';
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
    _reportProgress(force: true);
    _manualStop = true;
    _openGeneration += 1;
    final player = _player;
    if (player != null) {
      await player.stop();
    }
    if (_disposed) return;
    _isPlaying = false;
    _statusText = '已停止播放。';
    notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final player = _player;
    if (_disposed || player == null) {
      return;
    }
    if (state == AppLifecycleState.paused) {
      _wasPlayingBeforePause = _isPlaying;
      _reportProgress(force: true);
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

  /// 幂等释放（退出前先 stop 再 dispose，避免 Windows #1449 重复 dispose）。
  Future<void> disposeOnce() async {
    if (_disposed) {
      return;
    }
    _reportProgress(force: true);
    _disposed = true;
    _onProgress = null;
    _onCompleted = null;
    WidgetsBinding.instance.removeObserver(this);

    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    _subscriptions.clear();

    final player = _player;
    _player = null;
    _videoController = null;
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
