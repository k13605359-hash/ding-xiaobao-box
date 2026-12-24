import 'dart:async';
import 'dart:ui';

import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/constants/app_meta.dart';
import '../core/security/log_sanitizer.dart';
import '../core/security/security_guard.dart';

/// 应用级单一可复用播放器控制器：
/// - 遵循 media_kit 1.2.6 避坑规范（全局复用单一 Player，防 Windows #1449 重复 dispose）。
/// - 严格收紧 protocolWhitelist 为 ['tcp', 'tls', 'http', 'https', 'crypto']，防恶意 m3u8 借 libmpv 读本机文件。
/// - 处理切后台/回前台生命周期恢复与退出前 stop()+dispose()。
/// - 弱网出错时最多自动重连 3 次（退避 + 点播续播）。
class AppPlayerController extends ChangeNotifier with WidgetsBindingObserver {
  AppPlayerController({required this.enableNativePlayer}) {
    WidgetsBinding.instance.addObserver(this);
  }

  final bool enableNativePlayer;

  Player? _player;
  VideoController? _videoController;
  final List<StreamSubscription<dynamic>> _subscriptions = [];

  bool _disposed = false;
  bool _manualStop = false;
  bool _wasPlayingBeforePause = false;
  bool _retrying = false;
  int _retryCount = 0;

  bool _isPlaying = false;
  bool _isBuffering = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  String _statusText = '就绪：请输入标准视频直链或从片源选择剧集播放。';
  String _currentTitle = '';
  String _currentUrlSanitized = '';

  String? _activeCleanUrl;
  Map<String, String> _activeHeaders = const {};
  bool _activeAllowLan = false;

  VideoController? get videoController => _videoController;
  bool get isPlaying => _isPlaying;
  bool get isBuffering => _isBuffering;
  Duration get position => _position;
  Duration get duration => _duration;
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
      unawaited(platform.setProperty('network-timeout', '15'));
      unawaited(platform.setProperty('cache-secs', '30'));
      unawaited(
        platform.setProperty(
          'stream-lavf-o',
          'reconnect=1,reconnect_streamed=1,reconnect_delay_max=5',
        ),
      );
    }

    _subscriptions.addAll([
      player.stream.playing.listen((playing) {
        if (_disposed) return;
        _isPlaying = playing;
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
      }),
      player.stream.duration.listen((dur) {
        if (_disposed) return;
        _duration = dur;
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

  /// 校验并播放远程直链（所有播放入口统一走此方法，确保 6 道防线不绕过）。
  Future<bool> openRemoteStream(
    String rawUrl, {
    String? title,
    Map<String, String> httpHeaders = const {},
    required bool allowLan,
  }) async {
    if (_disposed) {
      return false;
    }

    final extracted = StreamUrlExtractor.extract(rawUrl);
    final cleanUrl = extracted.url;
    if (cleanUrl.isEmpty) {
      _statusText = '提示：播放地址为空，请先输入或选择有效的视频直链。';
      notifyListeners();
      return false;
    }

    final securityCheck = SecurityGuard.checkUrl(cleanUrl, allowLan: allowLan);
    if (!securityCheck.allowed) {
      _statusText = securityCheck.message;
      notifyListeners();
      return false;
    }

    if (!SecurityGuard.isDirectPlayableStreamUrl(cleanUrl)) {
      _statusText = '非标准直链，暂不支持播放。';
      notifyListeners();
      return false;
    }

    final mergedHeaders = _normalizeHeaders({
      ...extracted.headers,
      ...httpHeaders,
    });
    final sanitized = LogSanitizer.sanitize(cleanUrl);

    _activeCleanUrl = cleanUrl;
    _activeHeaders = mergedHeaders;
    _activeAllowLan = allowLan;
    _currentTitle = (title ?? '').trim();
    _currentUrlSanitized = sanitized;
    _manualStop = false;
    _retryCount = 0;

    if (!enableNativePlayer) {
      _statusText = '当前为测试模式，已校验并接收直链：$sanitized';
      notifyListeners();
      return true;
    }

    try {
      _ensureInitialized();
      _statusText = '正在加载：$sanitized';
      notifyListeners();

      // 显式写入/清空 mpv user-agent 与 referrer，避免上一片请求头残留。
      final platform = _player!.platform;
      if (platform is NativePlayer) {
        final ua = mergedHeaders['User-Agent'] ?? '';
        final ref = mergedHeaders['Referer'] ?? '';
        await platform.setProperty('user-agent', ua);
        await platform.setProperty('referrer', ref);
      }

      // 始终显式传 httpHeaders（空 Map 而非 null），避免 media_kit Media.cache 复用旧头。
      await _player!.open(Media(cleanUrl, httpHeaders: mergedHeaders));
      return true;
    } catch (e) {
      if (_disposed) return false;
      _statusText = '启动播放失败：${LogSanitizer.sanitize(e.toString())}';
      notifyListeners();
      return false;
    }
  }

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
    final lastPosition = player.state.position;
    final knownDuration = player.state.duration;

    try {
      _statusText = '播放中断，正在第 $attempt/3 次重连…（$safeError）';
      notifyListeners();
      await Future<void>.delayed(Duration(seconds: attempt));
      if (_disposed || _manualStop || _activeCleanUrl != activeUrl) {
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

  Future<void> stop() async {
    _manualStop = true;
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
    _disposed = true;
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
