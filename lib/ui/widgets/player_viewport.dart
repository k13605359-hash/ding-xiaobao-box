import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/security/security_guard.dart';
import '../../services/app_player_controller.dart';
import '../../services/settings_service.dart';
import '../../services/subtitle_service.dart';
import 'picked_file.dart';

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

  @override
  State<PlayerViewport> createState() => _PlayerViewportState();
}

class _PlayerViewportState extends State<PlayerViewport> {
  static const Color _theaterBarBg = Color(0xFF0B111B);
  static const Color _theaterBorder = Color(0xFF1F2B3D);
  static const Color _primeAccent = Color(0xFF00A8E1);
  static const Color _osdBrightText = Color(0xFFF3F6FA);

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
  EdgeInsets _lastSyncedSubtitlePadding =
      const EdgeInsets.fromLTRB(16, 0, 16, 28);

  @override
  void initState() {
    super.initState();
    _observedPlaybackGen = widget.playerController.playbackGeneration;
    widget.playerController.addListener(_onPlayerStateTick);
  }

  void _onPlayerStateTick() {
    final gen = widget.playerController.playbackGeneration;
    if (gen != _observedPlaybackGen) {
      _observedPlaybackGen = gen;
      if (_tempSpeedActive) {
        _endTempSpeed(silent: true);
      }
    }
  }

  @override
  void dispose() {
    widget.playerController.removeListener(_onPlayerStateTick);
    if (_tempSpeedActive) {
      _tempSpeedActive = false;
      unawaited(widget.playerController.setRate(_rateBeforeTempSpeed));
    }
    _osdTimer?.cancel();
    super.dispose();
  }

  void _showOsd(String text, {bool pinned = false}) {
    _osdTimer?.cancel();
    if (!mounted) return;
    setState(() => _osdMessage = text);
    if (!pinned) {
      _osdTimer = Timer(const Duration(milliseconds: 1400), () {
        if (mounted) {
          setState(() => _osdMessage = null);
        }
      });
    }
  }

  void _clearOsd() {
    _osdTimer?.cancel();
    if (!mounted) return;
    setState(() => _osdMessage = null);
  }

  void _startTempSpeed() {
    if (!widget.settingsController.touchGesturesEnabled) return;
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

  void _handleCanvasTapDown() {
    widget.onRequestFocus?.call();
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
      unawaited(widget.playerController.seekRelative(Duration(seconds: deltaSec)));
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
      setState(() => _brightnessLevel = next);
      _showOsd('亮度 ${(next * 100).round()}%', pinned: true);
    } else {
      // 右侧上下滑：音量（0% ~ 100%）。
      final nextVol =
          (widget.playerController.volume + deltaRatio * 100.0).clamp(0.0, 100.0);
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

  void _syncSubtitleViewPadding(EdgeInsets desired) {
    if (desired == _lastSyncedSubtitlePadding) return;
    _lastSyncedSubtitlePadding = desired;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final state = widget.videoKey.currentState;
      if (state != null) {
        state.setSubtitleViewPadding(desired);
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
    await showModalBottomSheet<void>(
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
                      unawaited(player.selectSubtitleTrack(SubtitleTrack.no()));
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
                        ? () {
                            Navigator.of(sheetContext).pop();
                            unawaited(_loadRemoteSubtitle(anchorContext));
                          }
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
                        ? () {
                            Navigator.of(sheetContext).pop();
                            unawaited(_loadLocalSubtitle(anchorContext));
                          }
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
                                selected: (widget.settingsController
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
                                selected: widget.settingsController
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
                                selected: widget.settingsController
                                        .subtitleBgOpacityPreset ==
                                    bg,
                                onSelected: (_) => widget.settingsController
                                    .setSubtitleBgOpacityPreset(bg),
                              ),
                            FilterChip(
                              label: const Text('文字描边阴影'),
                              selected: widget
                                  .settingsController.subtitleShadowEnabled,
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
                            style: TextStyle(color: Theme.of(context).colorScheme.error),
                          ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            OutlinedButton(
                              onPressed: () =>
                                  unawaited(player.adjustSubtitleDelay(-0.5)),
                              child: const Text('-0.5s'),
                            ),
                            OutlinedButton(
                              onPressed: () =>
                                  unawaited(player.adjustSubtitleDelay(-0.1)),
                              child: const Text('-0.1s'),
                            ),
                            ActionChip(
                              key: const ValueKey('subtitle_delay_reset_chip'),
                              label: Text(
                                '${player.subtitleDelaySeconds >= 0 ? '+' : ''}${player.subtitleDelaySeconds.toStringAsFixed(1)}s（归零）',
                              ),
                              onPressed: () =>
                                  unawaited(player.setSubtitleDelay(0.0)),
                            ),
                            OutlinedButton(
                              onPressed: () =>
                                  unawaited(player.adjustSubtitleDelay(0.1)),
                              child: const Text('+0.1s'),
                            ),
                            OutlinedButton(
                              onPressed: () =>
                                  unawaited(player.adjustSubtitleDelay(0.5)),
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
  }

  bool _isSubtitleRequestStale(
    int reqSeq,
    int generation,
    String playingUrl,
  ) {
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
    final dialogCtx =
        (anchorContext != null && anchorContext.mounted) ? anchorContext : context;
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
          decoration: const InputDecoration(
            labelText: '字幕地址（http/https）',
          ),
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
      final loaded = await player.loadExternalSubtitleData(
        vtt,
        title: '远程字幕',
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
    final activeCtx =
        (anchorContext != null && anchorContext.mounted) ? anchorContext : context;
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
      const group = XTypeGroup(
        label: '字幕文件',
        extensions: ['vtt', 'srt'],
      );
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

        final touchGestures = widget.settingsController.touchGesturesEnabled;
        final isFullscreen = widget.videoKey.currentState?.isFullscreen() ?? false;
        final desiredSubPadding = isFullscreen
            ? const EdgeInsets.fromLTRB(16, 0, 16, 68)
            : const EdgeInsets.fromLTRB(16, 0, 16, 28);
        _syncSubtitleViewPadding(desiredSubPadding);

        final mobileNormalTheme = MaterialVideoControlsThemeData(
          // 自定义手势层统一接管滑动与长按（防双击冲突与 PointerCancel 卡死 2x）；
          // 关闭 touchGesturesEnabled 时一并禁用内置手势防误触。
          seekGesture: false,
          seekOnDoubleTap: touchGestures,
          speedUpOnLongPress: false,
          speedUpFactor: 2.0,
          volumeGesture: false,
          initialVolume: (player.volume / 100.0).clamp(0.0, 1.0),
          onVolumeChanged: (v) => unawaited(player.setVolume(v * 100.0)),
          brightnessGesture: false,
          shiftSubtitlesOnControlsVisibilityChange: true,
          seekBarColor: Colors.white.withValues(alpha: 0.30),
          seekBarPositionColor: _primeAccent,
          seekBarThumbColor: _osdBrightText,
          bottomButtonBar: [
            const MaterialPositionIndicator(),
            const Spacer(),
            _buildSpeedControlButton(overlayStyle: true),
            Builder(
              builder: (btnCtx) => IconButton(
                tooltip: '字幕',
                color: Colors.white,
                onPressed: () => unawaited(_openSubtitleSheet(btnCtx)),
                icon: Icon(
                  player.subtitlesEnabled
                      ? Icons.closed_caption_rounded
                      : Icons.closed_caption_disabled_rounded,
                ),
              ),
            ),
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
            Builder(
              builder: (btnCtx) => IconButton(
                tooltip: '字幕',
                color: Colors.white,
                onPressed: () => unawaited(_openSubtitleSheet(btnCtx)),
                icon: Icon(
                  player.subtitlesEnabled
                      ? Icons.closed_caption_rounded
                      : Icons.closed_caption_disabled_rounded,
                ),
              ),
            ),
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
                child: Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: (_) => _handleCanvasTapDown(),
                  onPointerUp: (_) => _endTempSpeed(),
                  onPointerCancel: (_) => _endTempSpeed(),
                  child: LayoutBuilder(
                    builder: (context, canvasConstraints) => GestureDetector(
                      key: const ValueKey('player_touch_gesture_layer'),
                      behavior: HitTestBehavior.translucent,
                      onLongPressStart: touchGestures
                          ? (_) => _startTempSpeed()
                          : null,
                      onLongPressEnd: touchGestures
                          ? (_) => _endTempSpeed()
                          : null,
                      onLongPressCancel: touchGestures ? _endTempSpeed : null,
                      onHorizontalDragStart: touchGestures
                          ? _handleHorizontalDragStart
                          : null,
                      onHorizontalDragUpdate: touchGestures
                          ? (d) => _handleHorizontalDragUpdate(
                                d,
                                canvasConstraints.maxWidth,
                              )
                          : null,
                      onHorizontalDragEnd: touchGestures
                          ? _handleHorizontalDragEnd
                          : null,
                      onHorizontalDragCancel: touchGestures
                          ? _handleHorizontalDragCancel
                          : null,
                      onVerticalDragStart: touchGestures
                          ? (d) => _handleVerticalDragStart(
                                d,
                                canvasConstraints.maxWidth,
                              )
                          : null,
                      onVerticalDragUpdate: touchGestures
                          ? (d) => _handleVerticalDragUpdate(
                                d,
                                canvasConstraints.maxHeight,
                              )
                          : null,
                      onVerticalDragEnd: touchGestures
                          ? _handleVerticalDragEnd
                          : null,
                      onVerticalDragCancel: touchGestures
                          ? _handleVerticalDragCancel
                          : null,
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
                              subtitleViewConfiguration:
                                  SubtitleViewConfiguration(
                                visible: player.subtitlesEnabled,
                                padding: desiredSubPadding,
                                style: TextStyle(
                                  height: 1.38,
                                  fontSize: widget
                                      .settingsController.subtitleFontSize,
                                  fontWeight: FontWeight.w600,
                                  color: widget.settingsController
                                      .subtitleColorPreset.color,
                                  backgroundColor: widget.settingsController
                                      .subtitleBgOpacityPreset.backgroundColor,
                                  shadows: widget.settingsController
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
                      if (player.hasPlaybackError && !player.isOpening)
                        Positioned.fill(
                          child: IgnorePointer(
                            child: Container(
                              color: Colors.black.withValues(alpha: 0.72),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 24,
                                vertical: 16,
                              ),
                              alignment: Alignment.center,
                              child: ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 460),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 14,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0xEE181F2C),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: const Color(0x66FF6B6B),
                                    ),
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(
                                        Icons.error_outline_rounded,
                                        color: Color(0xFFFF7A7A),
                                        size: 30,
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        player.statusText,
                                        textAlign: TextAlign.center,
                                        maxLines: 3,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 13,
                                          height: 1.45,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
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
                      if (_osdMessage != null)
                        Positioned(
                          top: 12,
                          left: 12,
                          child: IgnorePointer(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xDD0B111B),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.22),
                                ),
                              ),
                              child: Text(
                                _osdMessage!,
                                style: const TextStyle(
                                  color: _osdBrightText,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ),
                      if (widget.bottomRightOverlay != null)
                        Positioned(
                          right: 12,
                          bottom: 14,
                          child: widget.bottomRightOverlay!,
                        ),
                    ],
                  ),
                ),
                      ),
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
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final compact = constraints.maxWidth < 520;
                    final density = compact
                        ? VisualDensity.compact
                        : VisualDensity.standard;
                    final statusWidget = Text(
                      player.hasPlaybackError
                          ? player.statusText
                          : (widget.statusOverride ?? player.statusText),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: player.hasPlaybackError
                            ? const Color(0xFFFF9A9A)
                            : _osdBrightText,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    );
                    final actions = <Widget>[
                      _buildSpeedControlButton(overlayStyle: false),
                      IconButton(
                        tooltip: '字幕',
                        visualDensity: density,
                        color: Colors.white,
                        onPressed: () => unawaited(_openSubtitleSheet()),
                        icon: Icon(
                          player.subtitlesEnabled
                              ? Icons.closed_caption_rounded
                              : Icons.closed_caption_disabled_rounded,
                        ),
                      ),
                      if (widget.onPreviousEpisode != null)
                        IconButton(
                          tooltip: '上一集（P）',
                          visualDensity: density,
                          color: Colors.white,
                          onPressed: widget.onPreviousEpisode,
                          icon: const Icon(Icons.skip_previous_rounded),
                        ),
                      IconButton(
                        tooltip: '暂停/继续（Space）',
                        visualDensity: density,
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
                          visualDensity: density,
                          color: Colors.white,
                          onPressed: widget.onNextEpisode,
                          icon: const Icon(Icons.skip_next_rounded),
                        ),
                      IconButton(
                        tooltip: player.volume <= 0 ? '取消静音（M）' : '静音（M）',
                        visualDensity: density,
                        color: Colors.white,
                        onPressed: _toggleMute,
                        icon: Icon(
                          player.volume <= 0
                              ? Icons.volume_off_rounded
                              : Icons.volume_up_rounded,
                        ),
                      ),
                      PopupMenuButton<String>(
                        tooltip: '解码与手势',
                        icon: const Icon(
                          Icons.tune_rounded,
                          color: _osdBrightText,
                        ),
                        onSelected: (value) async {
                          if (value == 'compat_decode') {
                            final next =
                                !widget.settingsController.compatibleDecodeMode;
                            final settings = widget.settingsController;
                            final ok = await widget.playerController
                                .setCompatibleDecodeMode(next);
                            if (!ok) {
                              _showOsd('切换解码模式失败，请重试。');
                              return;
                            }
                            await settings.setCompatibleDecodeMode(next);
                            _showOsd(
                              next ? '已开启兼容解码模式（软解）' : '已恢复硬件加速解码',
                            );
                          } else if (value == 'touch_gestures') {
                            final next =
                                !widget.settingsController.touchGesturesEnabled;
                            await widget.settingsController
                                .setTouchGesturesEnabled(next);
                            if (!next) {
                              _endTempSpeed(silent: true);
                            }
                            _showOsd(
                              next ? '已开启触屏滑动与长按手势' : '已关闭触屏手势（防误触）',
                            );
                          }
                        },
                        itemBuilder: (_) => [
                          CheckedPopupMenuItem<String>(
                            value: 'compat_decode',
                            checked:
                                widget.settingsController.compatibleDecodeMode,
                            child: const Text('兼容解码模式（黑屏/花屏开启）'),
                          ),
                          CheckedPopupMenuItem<String>(
                            value: 'touch_gestures',
                            checked:
                                widget.settingsController.touchGesturesEnabled,
                            child: const Text('触屏滑动与长按手势'),
                          ),
                        ],
                      ),
                      IconButton(
                        tooltip: '停止',
                        visualDensity: density,
                        color: _osdBrightText,
                        onPressed: player.stop,
                        icon: const Icon(Icons.stop_rounded),
                      ),
                    ];
                    if (compact) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          statusWidget,
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 2,
                            runSpacing: 2,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: actions,
                          ),
                        ],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(child: statusWidget),
                        const SizedBox(width: 8),
                        ...actions,
                      ],
                    );
                  },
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
    final safeSeconds = remainingSeconds < 0 ? 0 : remainingSeconds;
    return Material(
      color: Colors.transparent,
      child: Container(
        key: const ValueKey('next_episode_countdown_card'),
        constraints: const BoxConstraints(maxWidth: 320),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xEB0B111B),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: const Color(0xFF00A8E1).withValues(alpha: 0.55),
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
              style: const TextStyle(
                color: Color(0xFFF3F6FA),
                fontSize: 13,
                fontWeight: FontWeight.w700,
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
                    backgroundColor: const Color(0xFF00A8E1),
                    foregroundColor: Colors.white,
                  ),
                  child: const Text('立即播放'),
                ),
                const SizedBox(width: 8),
                TextButton(
                  key: const ValueKey('next_episode_cancel'),
                  onPressed: onCancel,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: const Color(0xFFD6E0EC),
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
      focusNode: focusNode,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: child,
    );
  }
}
