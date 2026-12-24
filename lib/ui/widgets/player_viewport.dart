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

/// 通用播放器视口与控制栏（详情页与直链页共用）：
/// - 内置移动端手势（左右滑动进度、双击 ±10s、右侧上下音量、长按 2x 加速）
/// - 内置桌面端快捷键（Space 暂停、←/→ ±10s、↑/↓ 音量、M 静音、[ / ] 调速、F 全屏、Esc 退出、N/P 切集）
/// - 0.5x–2.0x 倍速切换并自动记忆偏好
/// - 通过外部 `GlobalKey<VideoState>` 保活 Video，避免跨断点缩放重建
class PlayerViewport extends StatefulWidget {
  const PlayerViewport({
    super.key,
    required this.videoKey,
    required this.playerController,
    required this.settingsController,
    this.statusOverride,
    this.emptyHint = '请选择右侧/下方剧集开始播放',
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
      const SingleActivator(LogicalKeyboardKey.escape): () =>
          unawaited(widget.videoKey.currentState?.exitFullscreen() ??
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
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
              ),
              child: Text(
                label,
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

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

        final desktopTheme = MaterialDesktopVideoControlsThemeData(
          modifyVolumeOnScroll: true,
          toggleFullscreenOnDoublePress: true,
          keyboardShortcuts: shortcuts,
          bottomButtonBar: [
            const MaterialDesktopPlayOrPauseButton(),
            const MaterialDesktopVolumeButton(),
            const MaterialDesktopPositionIndicator(),
            const Spacer(),
            _buildSpeedControlButton(overlayStyle: true),
            const MaterialDesktopFullscreenButton(),
          ],
        );

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black,
                    border: Border.all(
                      color: colorScheme.outlineVariant.withValues(alpha: 0.4),
                    ),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (videoController != null)
                        MaterialVideoControlsTheme(
                          normal: mobileNormalTheme,
                          fullscreen: mobileFullscreenTheme,
                          child: MaterialDesktopVideoControlsTheme(
                            normal: desktopTheme,
                            fullscreen: desktopTheme,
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
                              Icon(
                                Icons.play_circle_outline_rounded,
                                size: 52,
                                color: Colors.white.withValues(alpha: 0.55),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                widget.emptyHint,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: Colors.white.withValues(alpha: 0.7),
                                ),
                              ),
                            ],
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
                                color: Colors.black.withValues(alpha: 0.72),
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
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.4,
                ),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.statusOverride ?? player.statusText,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _buildSpeedControlButton(overlayStyle: false),
                  if (widget.onPreviousEpisode != null)
                    IconButton(
                      tooltip: '上一集（P）',
                      onPressed: widget.onPreviousEpisode,
                      icon: const Icon(Icons.skip_previous_rounded),
                    ),
                  IconButton(
                    tooltip: '暂停/继续（Space）',
                    onPressed: player.playOrPause,
                    icon: Icon(
                      player.isPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                    ),
                  ),
                  if (widget.onNextEpisode != null)
                    IconButton(
                      tooltip: '下一集（N）',
                      onPressed: widget.onNextEpisode,
                      icon: const Icon(Icons.skip_next_rounded),
                    ),
                  IconButton(
                    tooltip: player.volume <= 0 ? '取消静音（M）' : '静音（M）',
                    onPressed: _toggleMute,
                    icon: Icon(
                      player.volume <= 0
                          ? Icons.volume_off_rounded
                          : Icons.volume_up_rounded,
                    ),
                  ),
                  IconButton(
                    tooltip: '停止',
                    onPressed: player.stop,
                    icon: const Icon(Icons.stop_rounded),
                  ),
                ],
              ),
            ),
          ],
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
