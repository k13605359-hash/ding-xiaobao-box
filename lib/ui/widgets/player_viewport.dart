import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/security/security_guard.dart';
import '../../services/app_player_controller.dart';
import '../../services/settings_service.dart';
import '../../services/subtitle_service.dart';
import '../theme/app_theme.dart';
import 'cinema_widgets.dart';
import 'picked_file.dart';

part 'playback_controls.dart';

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
/// - 视频表面不叠加实时高斯模糊，降低显存占用；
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
    this.subtitleService,
    this.bottomRightOverlay,
    this.onRequestFocus,
    this.onOpenEpisodes,
  });

  final GlobalKey<VideoState> videoKey;
  final AppPlayerController playerController;
  final AppSettingsController settingsController;
  final String? statusOverride;
  final String emptyHint;
  final VoidCallback? onPreviousEpisode;
  final VoidCallback? onNextEpisode;
  final SubtitleService? subtitleService;
  final Widget? bottomRightOverlay;
  final VoidCallback? onRequestFocus;
  final Future<void> Function(BuildContext context)? onOpenEpisodes;

  @override
  State<PlayerViewport> createState() => _PlayerViewportState();
}

class _PlayerViewportState extends State<PlayerViewport> {
  static const double _singleRowWidth = 592;

  /// 全屏底部工具栏外层 left/right 8 + 深色衬底 horizontal 4 的合计水平内缩。
  /// 必须与 `_toolbar` 内 `LayoutBuilder` 实际拿到的可用宽度口径严格一致。
  static const double _fullscreenToolbarHorizontalInset = 24.0;

  // media_kit 全屏是另一条路由。普通/全屏共用状态，通过 controls 构建同一套画面控件。
  final _surface = ValueNotifier<int>(0);
  Timer? _hideTimer;
  Timer? _lockHintTimer;
  bool _controlsVisible = true;
  bool _locked = false;
  bool _lockHintVisible = false;
  bool _remaining = false;
  bool _draggingThumb = false;
  bool _menuOpen = false;

  void _repaintSurface() {
    if (mounted) _surface.value++;
  }

  void _setControls(bool visible) {
    _hideTimer?.cancel();
    if (_locked) return;
    if (_controlsVisible != visible) {
      _controlsVisible = visible;
      _repaintSurface();
    }
    if (visible &&
        !_menuOpen &&
        !_draggingThumb &&
        widget.playerController.isPlaying) {
      _hideTimer = Timer(const Duration(seconds: 4), () {
        if (mounted && !_menuOpen && !_draggingThumb) _setControls(false);
      });
    }
  }

  void _setDragging(bool value) {
    _draggingThumb = value;
    _setControls(true);
  }

  void _revealLockHint() {
    _lockHintTimer?.cancel();
    if (!_locked) return;
    if (!_lockHintVisible) {
      _lockHintVisible = true;
      _repaintSurface();
    }
    _lockHintTimer = Timer(const Duration(milliseconds: 3500), () {
      if (mounted && _locked) {
        _lockHintVisible = false;
        _repaintSurface();
      }
    });
  }

  void _unlockIfLocked() {
    if (!_locked) return;
    _lockHintTimer?.cancel();
    _locked = false;
    _lockHintVisible = false;
    if (mounted) {
      setState(() {});
      _repaintSurface();
      _setControls(true);
    }
  }

  void _toggleLock() {
    _hideTimer?.cancel();
    _lockHintTimer?.cancel();
    _endTempSpeed(silent: true);
    _handleHorizontalDragCancel();
    _handleVerticalDragCancel();
    _clearOsd();
    _draggingThumb = false;
    _lastTapAt = null;
    _lastDoubleTapAt = null;
    final nextLocked = !_locked;
    setState(() {
      _locked = nextLocked;
      _lockHintVisible = nextLocked;
    });
    _repaintSurface();
    if (nextLocked) {
      _revealLockHint();
    } else {
      _setControls(true);
    }
  }

  void _setMenuOpen(bool value) {
    if (!mounted) return;
    _menuOpen = value;
    _setControls(true);
  }

  Future<void> _present(Future<void> Function() open) async {
    if (_locked || _menuOpen) return;
    _setMenuOpen(true);
    try {
      await open();
    } finally {
      _setMenuOpen(false);
    }
  }

  Future<void> _openAudioSheet(BuildContext anchor) async {
    final player = widget.playerController;
    final generation = player.playbackGeneration;
    final track = await showModalBottomSheet<AudioTrack>(
      context: anchor,
      useRootNavigator: true,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _TrackSheet(player: player, generation: generation),
    );
    if (!mounted || track == null || generation != player.playbackGeneration) {
      return;
    }
    final ok = await player.selectAudioTrack(track, generation: generation);
    if (!mounted || generation != player.playbackGeneration) return;
    _showOsd(ok ? '音轨 · ${_TrackSheet.label(track)}' : '音轨切换失败');
  }

  @override
  void didUpdateWidget(covariant PlayerViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playerController != widget.playerController) {
      oldWidget.playerController.removeListener(_onPlayerStateTick);
      widget.playerController.addListener(_onPlayerStateTick);
    }
    // 片尾倒计时、选集回调由详情页更新，全屏路由也需要拿到新值。
    WidgetsBinding.instance.addPostFrameCallback((_) => _repaintSurface());
  }

  bool _wasPlaying = false;

  String? _osdMessage;
  Timer? _osdTimer;
  int _subtitleLoadSeq = 0;

  // 项 10：触屏手势与纯 Flutter 亮度遮罩状态
  double _brightnessLevel = 1.0;
  bool _tempSpeedActive = false;
  double _rateBeforeTempSpeed = 1.0;
  DateTime? _lastTapAt;
  DateTime? _lastDoubleTapAt;
  int _observedPlaybackGen = -1;
  bool _isHorizontalDragging = false;
  double _dragSeekDeltaSeconds = 0.0;
  bool _isVerticalDragging = false;
  bool _verticalDragIsLeft = false;
  TapDownDetails? _doubleTap;
  final _insets = Expando<EdgeInsets>();

  @override
  void initState() {
    super.initState();
    _observedPlaybackGen = widget.playerController.playbackGeneration;
    widget.playerController.addListener(_onPlayerStateTick);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onPlayerStateTick();
    });
  }

  void _onPlayerStateTick() {
    final playing = widget.playerController.isPlaying;
    if (playing != _wasPlaying) {
      _wasPlaying = playing;
      _setControls(true);
    }
    final gen = widget.playerController.playbackGeneration;
    if (gen != _observedPlaybackGen) {
      _observedPlaybackGen = gen;
      _draggingThumb = false;
      if (_tempSpeedActive) {
        _endTempSpeed(silent: true);
      }
      _unlockIfLocked();
    } else if (_locked &&
        !widget.playerController.hasActiveMedia &&
        !widget.playerController.isOpening) {
      _unlockIfLocked();
    }
  }

  @override
  void dispose() {
    widget.playerController.removeListener(_onPlayerStateTick);
    if (_tempSpeedActive) {
      _tempSpeedActive = false;
      unawaited(widget.playerController.setRate(_rateBeforeTempSpeed));
    }
    _hideTimer?.cancel();
    _lockHintTimer?.cancel();
    _surface.dispose();
    _osdTimer?.cancel();
    super.dispose();
  }

  void _showOsd(String text, {bool pinned = false}) {
    _osdTimer?.cancel();
    if (!mounted) return;
    _osdMessage = text;
    _repaintSurface();
    if (!pinned) {
      _osdTimer = Timer(const Duration(milliseconds: 1400), () {
        if (mounted) {
          _osdMessage = null;
          _repaintSurface();
        }
      });
    }
  }

  void _clearOsd() {
    _osdTimer?.cancel();
    if (!mounted) return;
    _osdMessage = null;
    _repaintSurface();
  }

  void _startTempSpeed() {
    if (_locked || !widget.settingsController.touchGesturesEnabled) return;
    final now = DateTime.now();
    // 禁止在双击触发窗口内误触发长按临时倍速。
    if (_lastDoubleTapAt != null &&
        now.difference(_lastDoubleTapAt!) < const Duration(milliseconds: 450)) {
      return;
    }
    if (_tempSpeedActive) return;
    _rateBeforeTempSpeed = widget.playerController.rate;
    _tempSpeedActive = true;
    unawaited(widget.playerController.setRate(2.0));
    _showOsd('2.0x 临时倍速中', pinned: true);
  }

  void _endTempSpeed({bool silent = false}) {
    if (!_tempSpeedActive) return;
    _tempSpeedActive = false;
    final restore = _rateBeforeTempSpeed;
    unawaited(widget.playerController.setRate(restore));
    if (silent) {
      _clearOsd();
    } else {
      _showOsd('已恢复 ${formatPlaybackSpeed(restore)}');
    }
  }

  void _handleCanvasTapDown({required bool requestFocus}) {
    if (requestFocus) {
      widget.onRequestFocus?.call();
    }
    final now = DateTime.now();
    if (_lastTapAt != null &&
        now.difference(_lastTapAt!) < const Duration(milliseconds: 320)) {
      _lastDoubleTapAt = now;
    }
    _lastTapAt = now;
  }

  void _handleHorizontalDragStart(DragStartDetails details) {
    if (!widget.settingsController.touchGesturesEnabled || _tempSpeedActive) {
      return;
    }
    _isHorizontalDragging = true;
    _dragSeekDeltaSeconds = 0.0;
  }

  void _handleHorizontalDragUpdate(
    DragUpdateDetails details,
    double viewportWidth,
  ) {
    if (!_isHorizontalDragging ||
        !widget.settingsController.touchGesturesEnabled) {
      return;
    }
    final width = viewportWidth <= 0 ? 320.0 : viewportWidth;
    final secondsDelta = (details.delta.dx / width) * 90.0;
    _dragSeekDeltaSeconds = (_dragSeekDeltaSeconds + secondsDelta).clamp(
      -600.0,
      600.0,
    );
    final player = widget.playerController;
    final deltaSec = _dragSeekDeltaSeconds.round();
    final targetMs = (player.position.inMilliseconds + deltaSec * 1000).clamp(
      0,
      player.duration.inMilliseconds > 0
          ? player.duration.inMilliseconds
          : 1 << 30,
    );
    final targetDur = Duration(milliseconds: targetMs);
    final sign = deltaSec >= 0 ? '+' : '';
    final durLabel = player.duration > Duration.zero
        ? ' / ${formatPlaybackDuration(player.duration)}'
        : '';
    _showOsd(
      '$sign${deltaSec}s · ${formatPlaybackDuration(targetDur)}$durLabel',
      pinned: true,
    );
  }

  void _handleHorizontalDragEnd(DragEndDetails details) {
    if (!_isHorizontalDragging) return;
    _isHorizontalDragging = false;
    final deltaSec = _dragSeekDeltaSeconds.round();
    _dragSeekDeltaSeconds = 0.0;
    if (deltaSec != 0) {
      unawaited(
        widget.playerController.seekRelative(Duration(seconds: deltaSec)),
      );
      _showOsd(deltaSec > 0 ? '快进 ${deltaSec}s' : '快退 ${-deltaSec}s');
    } else {
      _clearOsd();
    }
  }

  void _handleHorizontalDragCancel() {
    if (!_isHorizontalDragging) return;
    _isHorizontalDragging = false;
    _dragSeekDeltaSeconds = 0.0;
    _clearOsd();
  }

  void _handleVerticalDragStart(
    DragStartDetails details,
    double viewportWidth,
  ) {
    if (!widget.settingsController.touchGesturesEnabled || _tempSpeedActive) {
      return;
    }
    _isVerticalDragging = true;
    _verticalDragIsLeft = details.localPosition.dx < (viewportWidth / 2);
  }

  void _handleVerticalDragUpdate(
    DragUpdateDetails details,
    double viewportHeight,
  ) {
    if (!_isVerticalDragging ||
        !widget.settingsController.touchGesturesEnabled) {
      return;
    }
    final height = viewportHeight <= 0 ? 200.0 : viewportHeight;
    final deltaRatio = -details.delta.dy / height;
    if (_verticalDragIsLeft) {
      // 左侧上下滑：纯 Flutter 零权限亮度遮罩（30% ~ 100%）。
      final next = (_brightnessLevel + deltaRatio * 0.85).clamp(0.30, 1.00);
      _brightnessLevel = next;
      _showOsd('亮度 ${(next * 100).round()}%', pinned: true);
    } else {
      // 右侧上下滑：音量（0% ~ 100%）。
      final nextVol = (widget.playerController.volume + deltaRatio * 100.0)
          .clamp(0.0, 100.0);
      unawaited(widget.playerController.setVolume(nextVol));
      _showOsd('音量 ${nextVol.round()}%', pinned: true);
    }
  }

  void _handleVerticalDragEnd(DragEndDetails details) {
    if (!_isVerticalDragging) return;
    _isVerticalDragging = false;
    if (_verticalDragIsLeft) {
      _showOsd('亮度 ${(_brightnessLevel * 100).round()}%');
    } else {
      _showOsd('音量 ${widget.playerController.volume.round()}%');
    }
  }

  void _handleVerticalDragCancel() {
    if (!_isVerticalDragging) return;
    _isVerticalDragging = false;
    _clearOsd();
  }

  void _syncSubtitleViewPadding(VideoState? state, double bottom) {
    if (state == null) return;
    final desired = EdgeInsets.fromLTRB(16, 0, 16, bottom);
    if (_insets[state] == desired) return;
    _insets[state] = desired;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && state.mounted) state.setSubtitleViewPadding(desired);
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

  void _showFeedback(
    String text, {
    ScaffoldMessengerState? messenger,
    bool inFullscreen = false,
    bool isError = false,
  }) {
    final fullscreenNow =
        inFullscreen || (widget.videoKey.currentState?.isFullscreen() ?? false);
    if (!fullscreenNow && !isError) {
      _showOsd(text);
      return;
    }
    final activeMessenger =
        messenger ?? (mounted ? ScaffoldMessenger.maybeOf(context) : null);
    if (activeMessenger != null) {
      activeMessenger.showSnackBar(SnackBar(content: Text(text)));
    } else if (!fullscreenNow) {
      _showOsd(text);
    }
  }

  Future<void> _openSubtitleSheet([BuildContext? anchorContext]) async {
    final player = widget.playerController;
    final action = await showModalBottomSheet<String>(
      context: anchorContext ?? context,
      useRootNavigator: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final maxHeight = MediaQuery.of(sheetContext).size.height * 0.82;
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: ListenableBuilder(
              listenable: Listenable.merge([player, widget.settingsController]),
              builder: (context, _) {
                final tracks = player.subtitleTracks;
                final hasMedia = player.hasActiveMedia;
                return SingleChildScrollView(
                  primary: false,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Padding(
                        padding: EdgeInsets.fromLTRB(18, 0, 18, 8),
                        child: SectionHeading(
                          Icons.closed_caption_rounded,
                          '字幕与样式',
                        ),
                      ),
                      SwitchListTile(
                        dense: true,
                        title: const Text('显示字幕'),
                        value: player.subtitlesEnabled,
                        onChanged: (v) {
                          if (!v) _subtitleLoadSeq += 1;
                          unawaited(player.setSubtitlesEnabled(v));
                        },
                      ),
                      ListTile(
                        dense: true,
                        title: const Text('关闭字幕'),
                        trailing: player.selectedSubtitle.id == 'no'
                            ? const Icon(Icons.check_rounded)
                            : null,
                        onTap: () {
                          _subtitleLoadSeq += 1;
                          unawaited(
                            player.selectSubtitleTrack(SubtitleTrack.no()),
                          );
                        },
                      ),
                      ListTile(
                        dense: true,
                        title: const Text('自动选择内置字幕'),
                        onTap: () {
                          _subtitleLoadSeq += 1;
                          unawaited(
                            player.selectSubtitleTrack(SubtitleTrack.auto()),
                          );
                        },
                      ),
                      for (final track in tracks)
                        ListTile(
                          dense: true,
                          title: Text(
                            (track.title?.trim().isNotEmpty ?? false)
                                ? track.title!
                                : (track.language ?? '字幕轨 ${track.id}'),
                          ),
                          subtitle: track.language == null
                              ? null
                              : Text(track.language!),
                          trailing: player.selectedSubtitle.id == track.id
                              ? const Icon(Icons.check_rounded)
                              : null,
                          onTap: () {
                            _subtitleLoadSeq += 1;
                            unawaited(player.selectSubtitleTrack(track));
                          },
                        ),
                      const Divider(height: 1),
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.link_rounded),
                        enabled: hasMedia,
                        title: const Text('加载远程字幕（WebVTT / SRT）'),
                        subtitle: hasMedia
                            ? null
                            : const Text('请先开始播放剧集后再加载外挂字幕'),
                        onTap: hasMedia
                            ? () => Navigator.of(sheetContext).pop('remote')
                            : null,
                      ),
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.file_open_outlined),
                        enabled: hasMedia,
                        title: const Text('导入本地字幕文件'),
                        subtitle: hasMedia
                            ? null
                            : const Text('请先开始播放剧集后再加载外挂字幕'),
                        onTap: hasMedia
                            ? () => Navigator.of(sheetContext).pop('local')
                            : null,
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                const Text('字幕大小'),
                                for (final size in const [16.0, 22.0, 28.0])
                                  ChoiceChip(
                                    label: Text(
                                      size <= 16
                                          ? '小'
                                          : size >= 28
                                          ? '大'
                                          : '中',
                                    ),
                                    selected:
                                        (widget
                                                    .settingsController
                                                    .subtitleFontSize -
                                                size)
                                            .abs() <
                                        0.1,
                                    onSelected: (_) => widget.settingsController
                                        .setSubtitleFontSize(size),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                const Text('字幕颜色'),
                                for (final preset in SubtitleColorPreset.values)
                                  ChoiceChip(
                                    label: Text(preset.label),
                                    selected:
                                        widget
                                            .settingsController
                                            .subtitleColorPreset ==
                                        preset,
                                    onSelected: (_) => widget.settingsController
                                        .setSubtitleColorPreset(preset),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                const Text('底条背景'),
                                for (final bg in SubtitleBgOpacityPreset.values)
                                  ChoiceChip(
                                    label: Text(bg.label),
                                    selected:
                                        widget
                                            .settingsController
                                            .subtitleBgOpacityPreset ==
                                        bg,
                                    onSelected: (_) => widget.settingsController
                                        .setSubtitleBgOpacityPreset(bg),
                                  ),
                                FilterChip(
                                  label: const Text('文字描边阴影'),
                                  selected: widget
                                      .settingsController
                                      .subtitleShadowEnabled,
                                  onSelected: (v) => widget.settingsController
                                      .setSubtitleShadowEnabled(v),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            const Text(
                              '字幕时间轴偏移（±0.1s 微调）',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            if (player.subtitleDelayWriteFailed)
                              Text(
                                '字幕偏移调整失败，请重试。',
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                OutlinedButton(
                                  onPressed: () => unawaited(
                                    player.adjustSubtitleDelay(-0.5),
                                  ),
                                  child: const Text('-0.5s'),
                                ),
                                OutlinedButton(
                                  onPressed: () => unawaited(
                                    player.adjustSubtitleDelay(-0.1),
                                  ),
                                  child: const Text('-0.1s'),
                                ),
                                ActionChip(
                                  key: const ValueKey(
                                    'subtitle_delay_reset_chip',
                                  ),
                                  label: Text(
                                    '${player.subtitleDelaySeconds >= 0 ? '+' : ''}${player.subtitleDelaySeconds.toStringAsFixed(1)}s（归零）',
                                  ),
                                  onPressed: () =>
                                      unawaited(player.setSubtitleDelay(0.0)),
                                ),
                                OutlinedButton(
                                  onPressed: () => unawaited(
                                    player.adjustSubtitleDelay(0.1),
                                  ),
                                  child: const Text('+0.1s'),
                                ),
                                OutlinedButton(
                                  onPressed: () => unawaited(
                                    player.adjustSubtitleDelay(0.5),
                                  ),
                                  child: const Text('+0.5s'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        );
      },
    );
    if (!mounted || action == null) return;
    if (anchorContext != null && !anchorContext.mounted) {
      if (action == 'remote') {
        await _loadRemoteSubtitle(null);
      } else if (action == 'local') {
        await _loadLocalSubtitle(null);
      }
      return;
    }
    if (action == 'remote') {
      await _loadRemoteSubtitle(anchorContext);
    } else if (action == 'local') {
      await _loadLocalSubtitle(anchorContext);
    }
  }

  bool _isSubtitleRequestStale(int reqSeq, int generation, String playingUrl) {
    final player = widget.playerController;
    return !mounted ||
        reqSeq != _subtitleLoadSeq ||
        player.playbackGeneration != generation ||
        player.currentUrlSanitized != playingUrl;
  }

  Future<void> _loadRemoteSubtitle([BuildContext? anchorContext]) async {
    final fromFullscreen =
        (widget.videoKey.currentState?.isFullscreen() ?? false) ||
        (anchorContext != null && !identical(anchorContext, context));
    final dialogCtx = (anchorContext != null && anchorContext.mounted)
        ? anchorContext
        : context;
    final messenger = ScaffoldMessenger.maybeOf(dialogCtx);

    final player = widget.playerController;
    if (!player.hasActiveMedia) {
      _showFeedback(
        '请先开始播放剧集后再加载外挂字幕。',
        messenger: messenger,
        inFullscreen: fromFullscreen,
        isError: true,
      );
      return;
    }
    final reqSeq = ++_subtitleLoadSeq;
    final generation = player.playbackGeneration;
    final playingUrl = player.currentUrlSanitized;

    final controller = TextEditingController();
    final url = await showDialog<String>(
      context: dialogCtx,
      useRootNavigator: true,
      builder: (context) => AlertDialog(
        title: const Text('加载远程字幕'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(labelText: '字幕地址（http/https）'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('加载'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (url == null || url.isEmpty) return;
    if (!mounted || _isSubtitleRequestStale(reqSeq, generation, playingUrl)) {
      return;
    }
    try {
      final service = widget.subtitleService ?? SubtitleService();
      final vtt = await service.loadRemote(
        url,
        allowLan: widget.settingsController.allowLanSources,
        allowLanProvider: () => widget.settingsController.allowLanSources,
      );
      if (!mounted || _isSubtitleRequestStale(reqSeq, generation, playingUrl)) {
        return;
      }
      final loaded = await player.loadExternalSubtitleData(vtt, title: '远程字幕');
      if (!mounted || _isSubtitleRequestStale(reqSeq, generation, playingUrl)) {
        return;
      }
      if (!loaded) {
        _showFeedback(
          '播放器未就绪，无法加载字幕。',
          messenger: messenger,
          inFullscreen: fromFullscreen,
          isError: true,
        );
        return;
      }
      _showFeedback(
        '已加载远程字幕',
        messenger: messenger,
        inFullscreen: fromFullscreen,
      );
    } catch (e) {
      if (!mounted || _isSubtitleRequestStale(reqSeq, generation, playingUrl)) {
        return;
      }
      _showFeedback(
        '字幕加载失败：$e',
        messenger: messenger,
        inFullscreen: fromFullscreen,
        isError: true,
      );
    }
  }

  Future<void> _loadLocalSubtitle([BuildContext? anchorContext]) async {
    final fromFullscreen =
        (widget.videoKey.currentState?.isFullscreen() ?? false) ||
        (anchorContext != null && !identical(anchorContext, context));
    final activeCtx = (anchorContext != null && anchorContext.mounted)
        ? anchorContext
        : context;
    final messenger = ScaffoldMessenger.maybeOf(activeCtx);

    final player = widget.playerController;
    if (!player.hasActiveMedia) {
      _showFeedback(
        '请先开始播放剧集后再加载外挂字幕。',
        messenger: messenger,
        inFullscreen: fromFullscreen,
        isError: true,
      );
      return;
    }
    final reqSeq = ++_subtitleLoadSeq;
    final generation = player.playbackGeneration;
    final playingUrl = player.currentUrlSanitized;

    try {
      const group = XTypeGroup(label: '字幕文件', extensions: ['vtt', 'srt']);
      final file = await openFile(acceptedTypeGroups: const [group]);
      if (file == null) return;
      if (!mounted || _isSubtitleRequestStale(reqSeq, generation, playingUrl)) {
        return;
      }
      final localPath = file.path.trim();
      if (localPath.isNotEmpty && SecurityGuard.isUncOrDevicePath(localPath)) {
        _showFeedback(
          '字幕仅支持本机文件，不支持网络共享路径。',
          messenger: messenger,
          inFullscreen: fromFullscreen,
          isError: true,
        );
        return;
      }
      if (localPath.isNotEmpty) {
        final service = widget.subtitleService ?? SubtitleService();
        final vtt = await service.loadLocalFile(localPath);
        if (!mounted ||
            _isSubtitleRequestStale(reqSeq, generation, playingUrl)) {
          return;
        }
        final loaded = await player.loadExternalSubtitleData(
          vtt,
          title: file.name,
        );
        if (!mounted ||
            _isSubtitleRequestStale(reqSeq, generation, playingUrl)) {
          return;
        }
        if (!loaded) {
          _showFeedback(
            '播放器未就绪，无法加载字幕。',
            messenger: messenger,
            inFullscreen: fromFullscreen,
            isError: true,
          );
          return;
        }
        _showFeedback(
          '已加载本地字幕',
          messenger: messenger,
          inFullscreen: fromFullscreen,
        );
        return;
      }
      final bytes = await readPickedFile(file, maxBytes: 2 * 1024 * 1024);
      if (!mounted || _isSubtitleRequestStale(reqSeq, generation, playingUrl)) {
        return;
      }
      if (bytes == null) {
        _showFeedback(
          '字幕文件超过 2 MB 安全上限。',
          messenger: messenger,
          inFullscreen: fromFullscreen,
          isError: true,
        );
        return;
      }
      final service = widget.subtitleService ?? SubtitleService();
      final vtt = service.loadFromBytes(bytes);
      final loaded = await player.loadExternalSubtitleData(
        vtt,
        title: file.name,
      );
      if (!mounted || _isSubtitleRequestStale(reqSeq, generation, playingUrl)) {
        return;
      }
      if (!loaded) {
        _showFeedback(
          '播放器未就绪，无法加载字幕。',
          messenger: messenger,
          inFullscreen: fromFullscreen,
          isError: true,
        );
        return;
      }
      _showFeedback(
        '已加载本地字幕',
        messenger: messenger,
        inFullscreen: fromFullscreen,
      );
    } catch (e) {
      if (!mounted || _isSubtitleRequestStale(reqSeq, generation, playingUrl)) {
        return;
      }
      _showFeedback(
        '字幕导入失败：$e',
        messenger: messenger,
        inFullscreen: fromFullscreen,
        isError: true,
      );
    }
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
      const SingleActivator(LogicalKeyboardKey.keyF): () => unawaited(
        widget.videoKey.currentState?.toggleFullscreen() ??
            Future<void>.value(),
      ),
      if (widget.onNextEpisode != null)
        const SingleActivator(LogicalKeyboardKey.keyN): widget.onNextEpisode!,
      if (widget.onPreviousEpisode != null)
        const SingleActivator(LogicalKeyboardKey.keyP):
            widget.onPreviousEpisode!,
      const SingleActivator(LogicalKeyboardKey.escape): () => unawaited(
        widget.videoKey.currentState?.exitFullscreen() ?? Future<void>.value(),
      ),
    };
  }

  Widget _speedButton(BuildContext context) {
    final tokens = AppThemeTokens.of(context);
    final currentSpeed = widget.playerController.rate;
    return PopupMenuButton<double>(
      tooltip: '播放倍速（快捷键 [ / ]）',
      initialValue: AppSettingsController.normalizeSpeed(currentSpeed),
      onOpened: () => _setMenuOpen(true),
      onCanceled: () => _setMenuOpen(false),
      onSelected: (value) {
        _setMenuOpen(false);
        unawaited(_setSpeed(value));
      },
      itemBuilder: (context) => [
        for (final speed in AppSettingsController.supportedSpeeds)
          CheckedPopupMenuItem<double>(
            value: speed,
            checked: (speed - currentSpeed).abs() < 0.01,
            child: Text(speed == 1.0 ? '1.0x（正常）' : formatPlaybackSpeed(speed)),
          ),
      ],
      child: SizedBox(
        width: 54,
        height: 44,
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
            decoration: ShapeDecoration(
              color: currentSpeed == 1
                  ? Colors.white10
                  : Color.alphaBlend(
                      tokens.playerAccent.withValues(alpha: .24),
                      tokens.playerSurface,
                    ),
              shape: StadiumBorder(
                side: BorderSide(
                  color: currentSpeed == 1
                      ? tokens.playerText.withValues(alpha: .3)
                      : tokens.playerAccent,
                ),
              ),
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                formatPlaybackSpeed(currentSpeed),
                style: AppTheme.tabularStyle(
                  fontSize: 13,
                  color: tokens.playerText,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _preferencesButton(BuildContext context) {
    final tokens = AppThemeTokens.of(context);
    return SizedBox.square(
      dimension: 44,
      child: PopupMenuButton<String>(
        tooltip: '解码与手势',
        icon: Icon(Icons.tune_rounded, color: tokens.playerText),
        onOpened: () => _setMenuOpen(true),
        onCanceled: () => _setMenuOpen(false),
        onSelected: (value) async {
          _setMenuOpen(false);
          if (value == 'compat_decode') {
            final next = !widget.settingsController.compatibleDecodeMode;
            final settings = widget.settingsController;
            final ok = await widget.playerController.setCompatibleDecodeMode(
              next,
            );
            if (!ok) {
              _showOsd('切换解码模式失败，请重试。');
              return;
            }
            await settings.setCompatibleDecodeMode(next);
            _showOsd(next ? '已开启兼容解码模式（软解）' : '已恢复硬件加速解码');
          } else if (value == 'touch_gestures') {
            final next = !widget.settingsController.touchGesturesEnabled;
            await widget.settingsController.setTouchGesturesEnabled(next);
            if (!next) {
              _endTempSpeed(silent: true);
            }
            _showOsd(next ? '已开启触屏滑动与长按手势' : '已关闭触屏手势（防误触）');
          }
        },
        itemBuilder: (_) => [
          CheckedPopupMenuItem<String>(
            value: 'compat_decode',
            checked: widget.settingsController.compatibleDecodeMode,
            child: const Text('兼容解码模式（黑屏/花屏开启）'),
          ),
          CheckedPopupMenuItem<String>(
            value: 'touch_gestures',
            checked: widget.settingsController.touchGesturesEnabled,
            child: const Text('触屏滑动与长按手势'),
          ),
        ],
      ),
    );
  }

  Widget _toolbar(BuildContext context, {required bool fullscreen}) {
    final tokens = AppThemeTokens.of(context);
    final player = widget.playerController;
    final active = player.hasActiveMedia;
    final openEpisodes = widget.onOpenEpisodes;
    Widget button(
      String label,
      IconData icon,
      VoidCallback? press, {
      bool main = false,
    }) {
      return SizedBox.square(
        dimension: 44,
        child: IconButton(
          tooltip: label,
          padding: EdgeInsets.zero,
          style: main
              ? IconButton.styleFrom(
                  backgroundColor: tokens.playerAccent,
                  disabledBackgroundColor: Colors.white10,
                  foregroundColor: tokens.playerOnAccent,
                  disabledForegroundColor: Colors.white38,
                  hoverColor: Colors.white24,
                  shape: const CircleBorder(),
                )
              : null,
          color: main ? null : tokens.playerText,
          disabledColor: Colors.white30,
          icon: Icon(icon, size: main ? 28 : 23),
          onPressed: press,
        ),
      );
    }

    final transport = [
      button('上一集（P）', Icons.skip_previous_rounded, widget.onPreviousEpisode),
      button(
        '暂停/继续（Space）',
        player.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
        active ? player.playOrPause : null,
        main: true,
      ),
      button('下一集（N）', Icons.skip_next_rounded, widget.onNextEpisode),
      button(
        player.volume <= 0 ? '取消静音（M）' : '静音（M）',
        player.volume <= 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
        _toggleMute,
      ),
    ];
    final clock = _PlaybackTime(
      player: player,
      remaining: _remaining,
      onTap: () {
        setState(() => _remaining = !_remaining);
        _repaintSurface();
        _setControls(true);
      },
    );
    final tools = [
      _speedButton(context),
      button(
        '字幕',
        player.subtitlesEnabled
            ? Icons.closed_caption_rounded
            : Icons.closed_caption_disabled_rounded,
        () => _present(() => _openSubtitleSheet(context)),
      ),
      button(
        '音轨',
        Icons.multitrack_audio_rounded,
        () => _present(() => _openAudioSheet(context)),
      ),
      if (openEpisodes != null)
        button(
          '选集',
          Icons.video_library_outlined,
          () => _present(() => openEpisodes(context)),
        ),
      _preferencesButton(context),
      button('停止', Icons.stop_rounded, player.stop),
    ];
    final expand = button(
      fullscreen ? '退出全屏' : '全屏',
      fullscreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
      player.videoController == null
          ? null
          : () => unawaited(widget.videoKey.currentState?.toggleFullscreen()),
    );
    return LayoutBuilder(
      builder: (context, size) {
        if (size.maxWidth >= _singleRowWidth) {
          return Row(
            children: [
              ...transport,
              if (size.maxWidth >= 700)
                SizedBox(
                  width: 94,
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3,
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 5,
                      ),
                      overlayShape: const RoundSliderOverlayShape(
                        overlayRadius: 12,
                      ),
                      showValueIndicator: ShowValueIndicator.onDrag,
                    ),
                    child: Slider(
                      key: const ValueKey('player_volume'),
                      value: player.volume.clamp(0.0, 100.0),
                      max: 100,
                      label: '${player.volume.round()}%',
                      activeColor: tokens.playerAccent,
                      inactiveColor: Colors.white24,
                      onChangeStart: (_) => _setDragging(true),
                      onChangeEnd: (_) => _setDragging(false),
                      onChanged: (v) => unawaited(player.setVolume(v)),
                    ),
                  ),
                ),
              const SizedBox(width: 6),
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 142),
                    child: clock,
                  ),
                ),
              ),
              ...tools,
              expand,
            ],
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                ...transport,
                Expanded(child: clock),
                expand,
              ],
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: tools,
            ),
          ],
        );
      },
    );
  }

  Widget _buildFooter(BuildContext context) {
    final tokens = AppThemeTokens.of(context);
    final player = widget.playerController;
    return Container(
      decoration: BoxDecoration(
        color: tokens.playerSurface,
        border: Border(top: BorderSide(color: tokens.playerBorder)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final status = Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            child: Text(
              player.hasPlaybackError
                  ? player.statusText
                  : (widget.statusOverride ?? player.statusText),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: player.hasPlaybackError
                    ? tokens.playerAccent
                    : tokens.playerText.withValues(alpha: .82),
                fontSize: 12.5,
                fontWeight: FontWeight.w400,
              ),
            ),
          );
          final bar = _toolbar(context, fullscreen: false);
          if (constraints.maxWidth >= 920) {
            return Row(
              children: [
                Expanded(child: status),
                SizedBox(width: 700, child: bar),
              ],
            );
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [status, bar],
          );
        },
      ),
    );
  }

  Widget _gestures(BuildContext context, bool fullscreen) {
    final touchGestures = widget.settingsController.touchGesturesEnabled;
    final player = widget.playerController;
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => _handleCanvasTapDown(requestFocus: !fullscreen),
      onPointerSignal: (event) {
        if (event is PointerScrollEvent && player.hasActiveMedia) {
          GestureBinding.instance.pointerSignalResolver.register(event, (_) {
            unawaited(_adjustVolume(event.scrollDelta.dy < 0 ? 5 : -5));
          });
        }
      },
      onPointerUp: (_) => _endTempSpeed(),
      onPointerCancel: (_) => _endTempSpeed(),
      child: LayoutBuilder(
        builder: (context, canvasConstraints) => GestureDetector(
          key: const ValueKey('player_touch_gesture_layer'),
          behavior: HitTestBehavior.translucent,
          onTapUp: (tap) {
            if (tap.kind == PointerDeviceKind.mouse && player.hasActiveMedia) {
              unawaited(player.playOrPause());
              _setControls(true);
            } else {
              _setControls(!_controlsVisible);
            }
          },
          onDoubleTapDown: (details) => _doubleTap = details,
          onDoubleTap: () {
            final tap = _doubleTap;
            if (tap == null) return;
            if (tap.kind == PointerDeviceKind.mouse) {
              unawaited(widget.videoKey.currentState?.toggleFullscreen());
            } else if (touchGestures && player.hasActiveMedia) {
              final left =
                  tap.localPosition.dx < canvasConstraints.maxWidth / 2;
              unawaited(_seekBy(Duration(seconds: left ? -10 : 10)));
            }
          },
          onLongPressStart: touchGestures ? (_) => _startTempSpeed() : null,
          onLongPressEnd: touchGestures ? (_) => _endTempSpeed() : null,
          onLongPressCancel: touchGestures ? _endTempSpeed : null,
          onHorizontalDragStart: touchGestures
              ? _handleHorizontalDragStart
              : null,
          onHorizontalDragUpdate: touchGestures
              ? (d) =>
                    _handleHorizontalDragUpdate(d, canvasConstraints.maxWidth)
              : null,
          onHorizontalDragEnd: touchGestures ? _handleHorizontalDragEnd : null,
          onHorizontalDragCancel: touchGestures
              ? _handleHorizontalDragCancel
              : null,
          onVerticalDragStart: touchGestures
              ? (d) => _handleVerticalDragStart(d, canvasConstraints.maxWidth)
              : null,
          onVerticalDragUpdate: touchGestures
              ? (d) => _handleVerticalDragUpdate(d, canvasConstraints.maxHeight)
              : null,
          onVerticalDragEnd: touchGestures ? _handleVerticalDragEnd : null,
          onVerticalDragCancel: touchGestures
              ? _handleVerticalDragCancel
              : null,
        ),
      ),
    );
  }

  Widget _videoControls(VideoState state) => _canvas(state);
  Widget _canvas(VideoState? state) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        _surface,
        widget.playerController,
        widget.settingsController,
      ]),
      builder: (context, _) {
        final tokens = AppThemeTokens.of(context);
        final player = widget.playerController;
        final fullscreen = isFullscreen(context);
        final visible = _controlsVisible && !_locked;
        final hasVideo = state != null;
        final active = player.hasActiveMedia;
        return LayoutBuilder(
          builder: (context, canvas) {
            // 双行工具栏占位：与底部工具栏内部 LayoutBuilder 的换行阈值严格同口径。
            final footer = fullscreen
                ? (canvas.maxWidth -
                              MediaQuery.paddingOf(context).horizontal -
                              _fullscreenToolbarHorizontalInset <
                          _singleRowWidth
                      ? 96.0
                      : 52.0)
                : 0.0;
            _syncSubtitleViewPadding(
              state,
              visible && active
                  ? footer + 44 + MediaQuery.paddingOf(context).bottom
                  : fullscreen
                  ? 36
                  : 20,
            );
            Widget fade(Widget child) => ExcludeFocus(
              excluding: !visible,
              child: IgnorePointer(
                ignoring: !visible,
                child: AnimatedOpacity(
                  duration: AppTheme.quick,
                  opacity: visible ? 1 : 0,
                  curve: AppTheme.curve,
                  child: child,
                ),
              ),
            );
            final layer = MouseRegion(
              onHover: (_) => _setControls(true),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (!hasVideo)
                    IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: RadialGradient(
                            radius: 1,
                            colors: [
                              Color.alphaBlend(
                                tokens.playerAccent.withValues(alpha: .12),
                                tokens.playerSurface,
                              ),
                              Colors.black,
                            ],
                          ),
                        ),
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 46),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Flexible(
                                  child: Icon(
                                    Icons.play_circle_outline_rounded,
                                    size: 56,
                                    color: Colors.white70,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Flexible(
                                  child: Text(
                                    widget.emptyHint,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: tokens.playerText.withValues(
                                        alpha: .85,
                                      ),
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  // 纯 Flutter 零权限画面亮度遮罩（30% ~ 100%）。
                  if (_brightnessLevel < 0.999)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: ColoredBox(
                          key: const ValueKey('player_brightness_overlay'),
                          color: Colors.black.withValues(
                            alpha: (1.0 - _brightnessLevel).clamp(0.0, 0.70),
                          ),
                        ),
                      ),
                    ),
                  if (hasVideo)
                    fade(
                      IgnorePointer(
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    tokens.playerScrimBase.withValues(
                                      alpha: tokens.playerScrimTopAlpha,
                                    ),
                                    tokens.playerScrimBase.withValues(
                                      alpha: tokens.playerScrimTopAlpha,
                                    ),
                                    Colors.transparent,
                                  ],
                                  stops: const [0, .45, 1],
                                ),
                              ),
                            ),
                            DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    Colors.transparent,
                                    tokens.playerScrimBase.withValues(
                                      alpha: .80,
                                    ),
                                    tokens.playerScrimBase.withValues(
                                      alpha: tokens.playerScrimBottomAlpha,
                                    ),
                                  ],
                                  stops: const [0, .40, 1],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (!_locked)
                    _gestures(context, fullscreen)
                  else
                    GestureDetector(
                      key: const ValueKey('player_locked_shield'),
                      behavior: HitTestBehavior.opaque,
                      onPanStart: (_) {},
                      onTap: _revealLockHint,
                    ),
                  if (player.hasPlaybackError && !player.isOpening)
                    IgnorePointer(
                      child: ColoredBox(
                        color: tokens.playerScrimBase.withValues(alpha: .88),
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 40),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 440),
                              child: Text(
                                player.statusText,
                                textAlign: TextAlign.center,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: tokens.playerText,
                                  height: 1.5,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (!_locked && (player.isOpening || player.isBuffering))
                    Positioned(
                      top: 12,
                      right: 12,
                      child: IgnorePointer(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black87,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox.square(
                                dimension: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: tokens.playerAccent,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                player.isOpening ? '正在加载流…' : '缓冲中…',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  if (!_locked)
                    SafeArea(
                      top: fullscreen,
                      bottom: fullscreen,
                      left: fullscreen,
                      right: fullscreen,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (fullscreen)
                            Positioned(
                              top: 0,
                              left: 4,
                              right: 110,
                              child: fade(
                                Container(
                                  key: const ValueKey(
                                    'player_fullscreen_top_scrim',
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: tokens.playerScrimBase.withValues(
                                      alpha: .72,
                                    ),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Row(
                                    children: [
                                      IconButton(
                                        tooltip: '退出全屏播放',
                                        color: Colors.white,
                                        icon: const Icon(
                                          Icons.arrow_back_rounded,
                                        ),
                                        onPressed: () =>
                                            unawaited(exitFullscreen(context)),
                                      ),
                                      Expanded(
                                        child: Text(
                                          player.currentTitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontWeight: FontWeight.w600,
                                            fontSize: 16,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          if (hasVideo && active)
                            Positioned(
                              left: 0,
                              right: 0,
                              bottom: footer,
                              child: fade(
                                Container(
                                  key: const ValueKey(
                                    'player_fullscreen_seek_scrim',
                                  ),
                                  height: 44,
                                  decoration: BoxDecoration(
                                    color: tokens.playerScrimBase.withValues(
                                      alpha: .72,
                                    ),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: _SeekStrip(
                                    key: ValueKey(player.playbackGeneration),
                                    player: player,
                                    onDragging: _setDragging,
                                  ),
                                ),
                              ),
                            ),
                          if (fullscreen)
                            Positioned(
                              left: 8,
                              right: 8,
                              bottom: 4,
                              child: fade(
                                Container(
                                  key: const ValueKey(
                                    'player_fullscreen_bottom_scrim',
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: tokens.playerScrimBase.withValues(
                                      alpha: .72,
                                    ),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: _toolbar(context, fullscreen: true),
                                ),
                              ),
                            ),
                          if (widget.bottomRightOverlay != null)
                            Positioned(
                              right: 8,
                              left: 56,
                              bottom: visible && hasVideo ? footer + 40 : 10,
                              top: 4,
                              child: Align(
                                alignment: Alignment.bottomRight,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: widget.bottomRightOverlay!,
                                ),
                              ),
                            ),
                          Positioned(
                            top: fullscreen ? 54 : 12,
                            left: 32,
                            right: 32,
                            child: Center(child: _ScreenMessage(_osdMessage)),
                          ),
                        ],
                      ),
                    ),
                  if (fullscreen && (active || hasVideo || _locked))
                    SafeArea(
                      top: false,
                      bottom: false,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Padding(
                          padding: const EdgeInsets.only(left: 6),
                          child: IgnorePointer(
                            ignoring: _locked ? !_lockHintVisible : !visible,
                            child: AnimatedOpacity(
                              opacity: (_locked ? _lockHintVisible : visible)
                                  ? 1
                                  : 0,
                              duration: AppTheme.quick,
                              child: IconButton.filled(
                                key: ValueKey(
                                  _locked ? 'player_unlock' : 'player_lock',
                                ),
                                tooltip: _locked ? '解锁' : '锁定画面',
                                style: IconButton.styleFrom(
                                  fixedSize: const Size.square(46),
                                  backgroundColor: tokens.playerScrimBase
                                      .withValues(alpha: .71),
                                  foregroundColor: _locked
                                      ? tokens.playerAccent
                                      : tokens.playerText,
                                  side: BorderSide(
                                    color: tokens.playerText.withValues(
                                      alpha: .24,
                                    ),
                                  ),
                                ),
                                onPressed: _toggleLock,
                                icon: Icon(
                                  _locked
                                      ? Icons.lock_rounded
                                      : Icons.lock_open_rounded,
                                  size: 21,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            );
            if (_locked) {
              return Focus(
                autofocus: true,
                onKeyEvent: (_, event) {
                  if (event.logicalKey == LogicalKeyboardKey.escape) {
                    if (event is KeyDownEvent && fullscreen) {
                      _unlockIfLocked();
                      unawaited(exitFullscreen(context));
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  }
                  return KeyEventResult.handled;
                },
                child: layer,
              );
            }
            if (!fullscreen) return layer;
            return CallbackShortcuts(
              bindings: _buildDesktopShortcuts(),
              child: Focus(autofocus: true, child: layer),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.playerController,
        widget.settingsController,
      ]),
      builder: (context, _) {
        final tokens = AppThemeTokens.of(context);
        final player = widget.playerController;
        final videoController = player.videoController;
        final screen = MediaQuery.sizeOf(context);
        // 横屏小窗保留一行控制栏，超宽窗口限制内嵌画布的高度。
        final canvasLimit = screen.height < 440
            ? (screen.height - 160).clamp(140.0, 280.0)
            : screen.height * .72;
        return Container(
          decoration: BoxDecoration(
            color: tokens.playerSurface,
            borderRadius: BorderRadius.circular(tokens.panelRadius),
            border: Border.all(color: tokens.playerBorder),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                fit: FlexFit.loose,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: canvasLimit),
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: ColoredBox(
                      color: Colors.black,
                      child: videoController == null
                          ? _canvas(null)
                          : Video(
                              key: widget.videoKey,
                              controller: videoController,
                              controls: _videoControls,
                              onExitFullscreen: () async {
                                _unlockIfLocked();
                                await defaultExitNativeFullscreen();
                              },
                              subtitleViewConfiguration:
                                  SubtitleViewConfiguration(
                                    visible: player.subtitlesEnabled,
                                    padding: const EdgeInsets.fromLTRB(
                                      16,
                                      0,
                                      16,
                                      20,
                                    ),
                                    style: TextStyle(
                                      height: 1.38,
                                      fontSize: widget
                                          .settingsController
                                          .subtitleFontSize,
                                      fontWeight: FontWeight.w600,
                                      color: widget
                                          .settingsController
                                          .subtitleColorPreset
                                          .color,
                                      backgroundColor: widget
                                          .settingsController
                                          .subtitleBgOpacityPreset
                                          .backgroundColor,
                                      shadows:
                                          widget
                                              .settingsController
                                              .subtitleShadowEnabled
                                          ? const [
                                              Shadow(
                                                color: Color(0xEE000000),
                                                blurRadius: 4,
                                                offset: Offset(0, 1),
                                              ),
                                              Shadow(
                                                color: Color(0xCC000000),
                                                blurRadius: 2,
                                                offset: Offset(1, 0),
                                              ),
                                            ]
                                          : null,
                                    ),
                                  ),
                            ),
                    ),
                  ),
                ),
              ),
              _buildFooter(context),
            ],
          ),
        );
      },
    );
  }
}

/// 片尾「下一集」可取消倒计时浮窗卡片（项 8）。
class NextEpisodeCountdownCard extends StatelessWidget {
  const NextEpisodeCountdownCard({
    super.key,
    required this.nextEpisodeTitle,
    required this.remainingSeconds,
    required this.onPlayNow,
    required this.onCancel,
  });

  final String nextEpisodeTitle;
  final int remainingSeconds;
  final VoidCallback onPlayNow;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final tokens = AppThemeTokens.of(context);
    final safeSeconds = remainingSeconds < 0 ? 0 : remainingSeconds;
    return Material(
      color: Colors.transparent,
      child: Container(
        key: const ValueKey('next_episode_countdown_card'),
        constraints: const BoxConstraints(maxWidth: 320),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: tokens.playerSurface.withValues(alpha: .92),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: tokens.playerAccent.withValues(alpha: 0.55),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '即将播放下一集：$nextEpisodeTitle（${safeSeconds}s）',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: tokens.playerText,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                FilledButton.tonal(
                  key: const ValueKey('next_episode_play_now'),
                  onPressed: onPlayNow,
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    backgroundColor: tokens.playerAccent,
                    foregroundColor: tokens.playerOnAccent,
                  ),
                  child: const Text('立即播放'),
                ),
                const SizedBox(width: 8),
                TextButton(
                  key: const ValueKey('next_episode_cancel'),
                  onPressed: onCancel,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: tokens.playerText.withValues(alpha: .88),
                  ),
                  child: const Text('取消'),
                ),
              ],
            ),
          ],
        ),
      ),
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
    this.focusNode,
    this.onPreviousEpisode,
    this.onNextEpisode,
  });

  final Widget child;
  final GlobalKey<VideoState> videoKey;
  final AppPlayerController playerController;
  final AppSettingsController settingsController;
  final FocusNode? focusNode;
  final VoidCallback? onPreviousEpisode;
  final VoidCallback? onNextEpisode;

  bool _isTypingInTextField() {
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext == null) return false;
    if (focusContext.widget is EditableText) return true;
    return focusContext.findAncestorWidgetOfExactType<EditableText>() != null;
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
    final viewport = videoKey.currentContext
        ?.findAncestorStateOfType<_PlayerViewportState>();
    if (viewport != null) {
      if (viewport._locked) {
        final isPlayerKey =
            key == LogicalKeyboardKey.space ||
            key == LogicalKeyboardKey.mediaPlayPause ||
            key == LogicalKeyboardKey.arrowLeft ||
            key == LogicalKeyboardKey.arrowRight ||
            key == LogicalKeyboardKey.arrowUp ||
            key == LogicalKeyboardKey.arrowDown ||
            key == LogicalKeyboardKey.keyM ||
            key == LogicalKeyboardKey.bracketLeft ||
            key == LogicalKeyboardKey.bracketRight ||
            key == LogicalKeyboardKey.keyF ||
            key == LogicalKeyboardKey.keyN ||
            key == LogicalKeyboardKey.keyP;
        return isPlayerKey ? KeyEventResult.handled : KeyEventResult.ignored;
      }
      // 页面获得焦点时沿用播放器内的快捷键与 OSD；编辑框、组合键、非全屏 Esc 不接管。
      final repeatable = {
        LogicalKeyboardKey.arrowLeft,
        LogicalKeyboardKey.arrowRight,
        LogicalKeyboardKey.arrowUp,
        LogicalKeyboardKey.arrowDown,
      };
      if (key != LogicalKeyboardKey.escape &&
          (event is KeyDownEvent || repeatable.contains(key))) {
        for (final entry in viewport._buildDesktopShortcuts().entries) {
          if (entry.key.accepts(event, keyboard)) {
            entry.value();
            return KeyEventResult.handled;
          }
        }
      }
    }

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
      final next = AppSettingsController.stepSpeed(playerController.rate, -1);
      unawaited(playerController.setRate(next));
      unawaited(settingsController.setPlaybackSpeed(next));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.bracketRight && event is KeyDownEvent) {
      final next = AppSettingsController.stepSpeed(playerController.rate, 1);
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
      focusNode: focusNode,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: child,
    );
  }
}
