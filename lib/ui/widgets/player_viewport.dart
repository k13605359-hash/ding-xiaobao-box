import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../services/app_player_controller.dart';
import '../../services/settings_service.dart';

/// 格式化播放时间（mm:ss 或 hh:mm:ss）。
String formatPlaybackDuration(Duration d) {
  final totalSeconds = d.inSeconds < 0 ? 0 : d.inSeconds;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:${two(minutes)}:${two(seconds)}';
  }
  return '${two(minutes)}:${two(seconds)}';
}

/// 格式化倍速文本（如 1.0x / 1.25x / 1.5x / 2.0x）。
String formatPlaybackSpeed(double speed) {
  if ((speed * 100).round() % 25 == 0 && (speed * 10).round() % 10 != 0) {
    if ((speed * 100).round() % 10 != 0) {
      return '${speed.toStringAsFixed(2)}x';
    }
    return '${speed.toStringAsFixed(1)}x';
  }
  return '${speed.toStringAsFixed(1)}x';
}

/// 暗黑影院级通用播放器视口与控制栏：
/// - 即使在白天浅色模式下，视频画布与控制条始终维持高对比暗黑影院基调；
/// - 视频表面绝不叠加实时 `BackdropFilter` 高斯模糊，确保低显存与高帧率；
/// - 内置移动端手势与桌面端快捷键（非全屏下绝不误吞 Esc）；
/// - 0.5x–2.0x 倍速切换并自动记忆偏好；通过外部 `GlobalKey<VideoState>` 保活渲染面。
class PlayerViewport extends StatefulWidget {
  const PlayerViewport({
    super.key,
    required this.videoKey,
    required this.playerController,
    required this.settingsController,
    this.statusOverride,
    this.emptyHint = '请选择剧集开始播放',
    this.onPreviousEpisode,
    this.onNextEpisode,
  });

  final GlobalKey<VideoState> videoKey;
  final AppPlayerController playerController;
  final AppSettingsController settingsController;
  final String? statusOverride;
  final String emptyHint;
  final VoidCallback? onPreviousEpisode;
  final VoidCallback? onNextEpisode;

  @override
  State<PlayerViewport> createState() => _PlayerViewportState();
}

class _PlayerViewportState extends State<PlayerViewport> {
  static const Color _theaterBarBg = Color(0xFF0B111B);
  static const Color _theaterBorder = Color(0xFF1F2B3D);
  static const Color _primeAccent = Color(0xFF00A8E1);

  String? _osdMessage;
  Timer? _osdTimer;

  @override
  void dispose() {
    _osdTimer?.cancel();
    super.dispose();
  }

  void _showOsd(String text) {
    _osdTimer?.cancel();
    if (!mounted) return;
    setState(() => _osdMessage = text);
    _osdTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) {
        setState(() => _osdMessage = null);
      }
    });
  }

  Future<void> _setSpeed(double speed) async {
    final normalized = AppSettingsController.normalizeSpeed(speed);
    await widget.playerController.setRate(normalized);
    await widget.settingsController.setPlaybackSpeed(normalized);
    _showOsd('倍速 ${formatPlaybackSpeed(normalized)}');
  }

  Future<void> _stepSpeed(int delta) async {
    final next = AppSettingsController.stepSpeed(
      widget.playerController.rate,
      delta,
    );
    await _setSpeed(next);
  }

  Future<void> _seekBy(Duration delta) async {
    await widget.playerController.seekRelative(delta);
    final sec = delta.inSeconds;
    _showOsd(sec >= 0 ? '快进 $sec 秒' : '快退 ${-sec} 秒');
  }

  Future<void> _adjustVolume(double delta) async {
    final next = (widget.playerController.volume + delta).clamp(0.0, 100.0);
    await widget.playerController.setVolume(next);
    _showOsd('音量 ${next.round()}%');
  }

  Future<void> _toggleMute() async {
    await widget.playerController.toggleMute();
    _showOsd(
      widget.playerController.volume <= 0
          ? '已静音'
          : '取消静音（${widget.playerController.volume.round()}%）',
    );
  }

  Map<ShortcutActivator, VoidCallback> _buildDesktopShortcuts() {
    return {
      const SingleActivator(LogicalKeyboardKey.mediaPlayPause): () =>
          unawaited(widget.playerController.playOrPause()),
      const SingleActivator(LogicalKeyboardKey.space): () =>
          unawaited(widget.playerController.playOrPause()),
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
          unawaited(_seekBy(const Duration(seconds: -10))),
      const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
          unawaited(_seekBy(const Duration(seconds: 10))),
      const SingleActivator(LogicalKeyboardKey.arrowLeft, shift: true): () =>
          unawaited(_seekBy(const Duration(seconds: -30))),
      const SingleActivator(LogicalKeyboardKey.arrowRight, shift: true): () =>
          unawaited(_seekBy(const Duration(seconds: 30))),
      const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
          unawaited(_adjustVolume(5)),
      const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
          unawaited(_adjustVolume(-5)),
      const SingleActivator(LogicalKeyboardKey.keyM): () =>
          unawaited(_toggleMute()),
      const SingleActivator(LogicalKeyboardKey.bracketLeft): () =>
          unawaited(_stepSpeed(-1)),
      const SingleActivator(LogicalKeyboardKey.bracketRight): () =>
          unawaited(_stepSpeed(1)),
      const SingleActivator(LogicalKeyboardKey.keyF): () =>
          unawaited(widget.videoKey.currentState?.toggleFullscreen() ??
              Future<void>.value()),
      if (widget.onNextEpisode != null)
        const SingleActivator(LogicalKeyboardKey.keyN): widget.onNextEpisode!,
      if (widget.onPreviousEpisode != null)
        const SingleActivator(LogicalKeyboardKey.keyP):
            widget.onPreviousEpisode!,
    };
  }

  Widget _buildSpeedControlButton({required bool overlayStyle}) {
    final currentSpeed = widget.playerController.rate;
    final label = formatPlaybackSpeed(currentSpeed);

    return PopupMenuButton<double>(
      tooltip: '播放倍速（快捷键 [ / ]）',
      initialValue: AppSettingsController.normalizeSpeed(currentSpeed),
      onSelected: (value) => unawaited(_setSpeed(value)),
      itemBuilder: (context) => [
        for (final speed in AppSettingsController.supportedSpeeds)
          CheckedPopupMenuItem<double>(
            value: speed,
            checked: (speed - currentSpeed).abs() < 0.01,
            child: Text(
              speed == 1.0 ? '1.0x（正常）' : formatPlaybackSpeed(speed),
            ),
          ),
      ],
      child: overlayStyle
          ? Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            )
          : Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
              ),
              child: Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(
        [widget.playerController, widget.settingsController],
      ),
      builder: (context, _) {
        final player = widget.playerController;
        final videoController = player.videoController;
        final shortcuts = _buildDesktopShortcuts();

        final mobileNormalTheme = MaterialVideoControlsThemeData(
          seekGesture: true,
          seekOnDoubleTap: true,
          speedUpOnLongPress: true,
          speedUpFactor: 2.0,
          volumeGesture: true,
          initialVolume: (player.volume / 100.0).clamp(0.0, 1.0),
          onVolumeChanged: (v) => unawaited(player.setVolume(v * 100.0)),
          brightnessGesture: false,
          seekBarColor: Colors.white.withValues(alpha: 0.25),
          seekBarPositionColor: _primeAccent,
          seekBarThumbColor: Colors.white,
          bottomButtonBar: [
            const MaterialPositionIndicator(),
            const Spacer(),
            _buildSpeedControlButton(overlayStyle: true),
            const MaterialFullscreenButton(),
          ],
        );

        final mobileFullscreenTheme = mobileNormalTheme.copyWith(
          bottomButtonBarMargin: const EdgeInsets.only(
            left: 16,
            right: 8,
            bottom: 42,
          ),
          seekBarMargin: const EdgeInsets.only(
            left: 16,
            right: 16,
            bottom: 12,
          ),
        );

        final desktopNormalTheme = MaterialDesktopVideoControlsThemeData(
          modifyVolumeOnScroll: true,
          toggleFullscreenOnDoublePress: true,
          keyboardShortcuts: shortcuts,
          seekBarColor: Colors.white.withValues(alpha: 0.25),
          seekBarPositionColor: _primeAccent,
          seekBarThumbColor: Colors.white,
          bottomButtonBar: [
            const MaterialDesktopPlayOrPauseButton(),
            const MaterialDesktopVolumeButton(),
            const MaterialDesktopPositionIndicator(),
            const Spacer(),
            _buildSpeedControlButton(overlayStyle: true),
            const MaterialDesktopFullscreenButton(),
          ],
        );

        // 仅在全屏控件主题下绑定 Esc 退出全屏，非全屏绝不吞掉页面 Esc 键。
        final desktopFullscreenTheme = desktopNormalTheme.copyWith(
          keyboardShortcuts: {
            ...shortcuts,
            const SingleActivator(LogicalKeyboardKey.escape): () =>
                unawaited(widget.videoKey.currentState?.exitFullscreen() ??
                    Future<void>.value()),
          },
        );

        return Container(
          decoration: BoxDecoration(
            color: _theaterBarBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _theaterBorder),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AspectRatio(
                aspectRatio: 16 / 9,
                child: ColoredBox(
                  color: Colors.black,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (videoController != null)
                        MaterialVideoControlsTheme(
                          normal: mobileNormalTheme,
                          fullscreen: mobileFullscreenTheme,
                          child: MaterialDesktopVideoControlsTheme(
                            normal: desktopNormalTheme,
                            fullscreen: desktopFullscreenTheme,
                            child: Video(
                              key: widget.videoKey,
                              controller: videoController,
                            ),
                          ),
                        )
                      else
                        Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 64,
                                height: 64,
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.08),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.16),
                                  ),
                                ),
                                child: const Icon(
                                  Icons.play_arrow_rounded,
                                  size: 38,
                                  color: Colors.white,
                                ),
                              ),
                              const SizedBox(height: 10),
                              Text(
                                widget.emptyHint,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.72),
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (player.isOpening)
                        Positioned(
                          top: 12,
                          right: 12,
                          child: IgnorePointer(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.78),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  SizedBox(
                                    width: 12,
                                    height: 12,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: _primeAccent,
                                    ),
                                  ),
                                  SizedBox(width: 8),
                                  Text(
                                    '正在加载流…',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      if (_osdMessage != null)
                        Positioned(
                          top: 12,
                          left: 12,
                          child: IgnorePointer(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.78),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                _osdMessage!,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: const BoxDecoration(
                  color: _theaterBarBg,
                  border: Border(top: BorderSide(color: _theaterBorder)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        player.hasPlaybackError
                            ? player.statusText
                            : (widget.statusOverride ?? player.statusText),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.76),
                          fontSize: 12,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _buildSpeedControlButton(overlayStyle: false),
                    if (widget.onPreviousEpisode != null)
                      IconButton(
                        tooltip: '上一集（P）',
                        color: Colors.white,
                        onPressed: widget.onPreviousEpisode,
                        icon: const Icon(Icons.skip_previous_rounded),
                      ),
                    IconButton(
                      tooltip: '暂停/继续（Space）',
                      color: Colors.white,
                      onPressed: player.isOpening ? null : player.playOrPause,
                      icon: Icon(
                        player.isPlaying
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                      ),
                    ),
                    if (widget.onNextEpisode != null)
                      IconButton(
                        tooltip: '下一集（N）',
                        color: Colors.white,
                        onPressed: widget.onNextEpisode,
                        icon: const Icon(Icons.skip_next_rounded),
                      ),
                    IconButton(
                      tooltip: player.volume <= 0 ? '取消静音（M）' : '静音（M）',
                      color: Colors.white,
                      onPressed: _toggleMute,
                      icon: Icon(
                        player.volume <= 0
                            ? Icons.volume_off_rounded
                            : Icons.volume_up_rounded,
                      ),
                    ),
                    IconButton(
                      tooltip: '停止',
                      color: Colors.white70,
                      onPressed: player.stop,
                      icon: const Icon(Icons.stop_rounded),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 页面级桌面快捷键拦截器：在非输入框焦点时响应 Space / 方向键 / M / [ / ] / F / Esc / N / P。
class PlayerKeyboardScope extends StatelessWidget {
  const PlayerKeyboardScope({
    super.key,
    required this.child,
    required this.videoKey,
    required this.playerController,
    required this.settingsController,
    this.onPreviousEpisode,
    this.onNextEpisode,
  });

  final Widget child;
  final GlobalKey<VideoState> videoKey;
  final AppPlayerController playerController;
  final AppSettingsController settingsController;
  final VoidCallback? onPreviousEpisode;
  final VoidCallback? onNextEpisode;

  bool _isTypingInTextField() {
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext == null) return false;
    return focusContext.widget is EditableText;
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (_isTypingInTextField()) {
      return KeyEventResult.ignored;
    }

    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    final shift = keyboard.isShiftPressed;

    if (key == LogicalKeyboardKey.space && event is KeyDownEvent) {
      unawaited(playerController.playOrPause());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      unawaited(
        playerController.seekRelative(Duration(seconds: shift ? -30 : -10)),
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      unawaited(
        playerController.seekRelative(Duration(seconds: shift ? 30 : 10)),
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      unawaited(playerController.setVolume(playerController.volume + 5));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      unawaited(playerController.setVolume(playerController.volume - 5));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyM && event is KeyDownEvent) {
      unawaited(playerController.toggleMute());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.bracketLeft && event is KeyDownEvent) {
      final next =
          AppSettingsController.stepSpeed(playerController.rate, -1);
      unawaited(playerController.setRate(next));
      unawaited(settingsController.setPlaybackSpeed(next));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.bracketRight && event is KeyDownEvent) {
      final next =
          AppSettingsController.stepSpeed(playerController.rate, 1);
      unawaited(playerController.setRate(next));
      unawaited(settingsController.setPlaybackSpeed(next));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyF && event is KeyDownEvent) {
      unawaited(
        videoKey.currentState?.toggleFullscreen() ?? Future<void>.value(),
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape && event is KeyDownEvent) {
      if (videoKey.currentState?.isFullscreen() ?? false) {
        unawaited(videoKey.currentState!.exitFullscreen());
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.keyN &&
        event is KeyDownEvent &&
        onNextEpisode != null) {
      onNextEpisode!();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyP &&
        event is KeyDownEvent &&
        onPreviousEpisode != null) {
      onPreviousEpisode!();
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: child,
    );
  }
}
