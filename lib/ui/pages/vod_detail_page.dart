import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/security/security_guard.dart';
import '../../data/models/video_source.dart';
import '../../data/models/vod_models.dart';
import '../../services/app_player_controller.dart';
import '../../services/settings_service.dart';
import '../../services/vod_service.dart';

/// 详情与多线路选集播放页：复用全局单一 AppPlayerController，退出时仅 pause 绝不 dispose。
class VodDetailPage extends StatefulWidget {
  const VodDetailPage({
    super.key,
    required this.source,
    required this.summary,
    required this.vodService,
    required this.playerController,
    required this.settingsController,
  });

  final VideoSource source;
  final VodSummary summary;
  final VodService vodService;
  final AppPlayerController playerController;
  final AppSettingsController settingsController;

  @override
  State<VodDetailPage> createState() => _VodDetailPageState();
}

class _VodDetailPageState extends State<VodDetailPage> {
  VodDetail? _detail;
  bool _loading = true;
  String? _errorMessage;

  int _selectedLineIndex = 0;
  int? _selectedEpisodeIndex;
  String? _episodeHint;

  @override
  void initState() {
    super.initState();
    _loadDetail();
  }

  @override
  void dispose() {
    // 返回列表时暂停当前播放，但不销毁共享 Player 实例。
    widget.playerController.pause();
    super.dispose();
  }

  Future<void> _loadDetail() async {
    setState(() {
      _loading = true;
      _errorMessage = null;
    });

    try {
      final detail = await widget.vodService.fetchDetail(
        widget.source,
        widget.summary,
        allowLan: widget.settingsController.allowLanSources,
      );
      if (!mounted) return;
      final firstPlayable =
          detail.playSources.indexWhere((line) => line.hasPlayableEpisodes);
      setState(() {
        _detail = detail;
        _selectedLineIndex = firstPlayable >= 0 ? firstPlayable : 0;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errorMessage = e.toString();
      });
    }
  }

  Future<void> _selectEpisode(int epIndex, PlayEpisode episode) async {
    if (!episode.isDirectStream) {
      setState(() {
        _episodeHint = episode.blockReason ?? '非标准直链，暂不支持播放';
      });
      return;
    }

    setState(() {
      _selectedEpisodeIndex = epIndex;
      _episodeHint = null;
    });

    await widget.playerController.openRemoteStream(
      episode.url,
      title: '${_detail?.name ?? widget.summary.name} · ${episode.title}',
      httpHeaders: episode.httpHeaders,
      allowLan: widget.settingsController.allowLanSources,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(_detail?.name ?? widget.summary.name),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _errorMessage != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _errorMessage!,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: colorScheme.error),
                        ),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          onPressed: _loadDetail,
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('重试'),
                        ),
                      ],
                    ),
                  ),
                )
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final detail = _detail!;
                    final isWide = constraints.maxWidth >= 960;
                    final playerPanel = _buildPlayerPanel(theme, colorScheme);
                    final selectorPanel =
                        _buildLineAndEpisodePanel(detail, theme, colorScheme);
                    final metaPanel =
                        _buildMetadataPanel(detail, theme, colorScheme);

                    if (isWide) {
                      return SingleChildScrollView(
                        padding: const EdgeInsets.all(20),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              flex: 3,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  playerPanel,
                                  const SizedBox(height: 16),
                                  metaPanel,
                                ],
                              ),
                            ),
                            const SizedBox(width: 16),
                            Expanded(
                              flex: 2,
                              child: selectorPanel,
                            ),
                          ],
                        ),
                      );
                    }

                    return SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          playerPanel,
                          const SizedBox(height: 14),
                          selectorPanel,
                          const SizedBox(height: 14),
                          metaPanel,
                        ],
                      ),
                    );
                  },
                ),
    );
  }

  Widget _buildPlayerPanel(ThemeData theme, ColorScheme colorScheme) {
    return ListenableBuilder(
      listenable: widget.playerController,
      builder: (context, _) {
        final controller = widget.playerController.videoController;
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
                  child: controller != null
                      ? Video(controller: controller)
                      : Center(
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
                                '请选择右侧/下方剧集开始播放',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: Colors.white.withValues(alpha: 0.7),
                                ),
                              ),
                            ],
                          ),
                        ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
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
                      _episodeHint ?? widget.playerController.statusText,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '暂停/继续',
                    onPressed: widget.playerController.playOrPause,
                    icon: Icon(
                      widget.playerController.isPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                    ),
                  ),
                  IconButton(
                    tooltip: '停止',
                    onPressed: widget.playerController.stop,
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

  Widget _buildLineAndEpisodePanel(
    VodDetail detail,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    if (detail.playSources.isEmpty) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Text(
            '当前影片暂无可播放直链',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    final safeIndex = _selectedLineIndex.clamp(0, detail.playSources.length - 1);
    final activeLine = detail.playSources[safeIndex];

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '线路与选集',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            if (!detail.hasAnyPlayableSource) ...[
              const SizedBox(height: 8),
              Text(
                '当前影片暂无可播放直链',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.error,
                ),
              ),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var i = 0; i < detail.playSources.length; i++)
                  ChoiceChip(
                    label: Text(
                      detail.playSources[i].isNonDirectLine
                          ? '${detail.playSources[i].name}（非直链）'
                          : detail.playSources[i].name,
                    ),
                    selected: i == safeIndex,
                    onSelected: (_) {
                      setState(() {
                        _selectedLineIndex = i;
                        _selectedEpisodeIndex = null;
                        _episodeHint = detail.playSources[i].isNonDirectLine
                            ? '非标准直链，暂不支持播放'
                            : null;
                      });
                    },
                  ),
              ],
            ),
            const Divider(height: 24),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var j = 0; j < activeLine.episodes.length; j++)
                  _EpisodeButton(
                    episode: activeLine.episodes[j],
                    selected: _selectedEpisodeIndex == j,
                    onTap: () => _selectEpisode(j, activeLine.episodes[j]),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMetadataPanel(
    VodDetail detail,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    final allowLan = widget.settingsController.allowLanSources;
    final canLoadCover = detail.pic.trim().isNotEmpty &&
        SecurityGuard.checkUrl(detail.pic.trim(), allowLan: allowLan).allowed;
    final synopsis = detail.content.isNotEmpty ? detail.content : detail.blurb;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (canLoadCover) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.network(
                  detail.pic.trim(),
                  width: 96,
                  height: 132,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
              const SizedBox(width: 14),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    detail.name,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (detail.typeName.isNotEmpty)
                        Chip(
                          label: Text(detail.typeName),
                          visualDensity: VisualDensity.compact,
                        ),
                      if (detail.year.isNotEmpty)
                        Chip(
                          label: Text(detail.year),
                          visualDensity: VisualDensity.compact,
                        ),
                      if (detail.area.isNotEmpty)
                        Chip(
                          label: Text(detail.area),
                          visualDensity: VisualDensity.compact,
                        ),
                      if (detail.lang.isNotEmpty)
                        Chip(
                          label: Text(detail.lang),
                          visualDensity: VisualDensity.compact,
                        ),
                      if (detail.remarks.isNotEmpty)
                        Chip(
                          label: Text(detail.remarks),
                          visualDensity: VisualDensity.compact,
                        ),
                    ],
                  ),
                  if (detail.director.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      '导演：${detail.director}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                  if (detail.actor.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      '主演：${detail.actor}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                  if (synopsis.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      synopsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        height: 1.55,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EpisodeButton extends StatelessWidget {
  const _EpisodeButton({
    required this.episode,
    required this.selected,
    required this.onTap,
  });

  final PlayEpisode episode;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final label = episode.isDirectStream
        ? episode.title
        : '${episode.title}（非直链）';

    if (selected && episode.isDirectStream) {
      return FilledButton(
        onPressed: onTap,
        child: Text(label),
      );
    }

    return OutlinedButton(
      onPressed: onTap,
      child: Text(label),
    );
  }
}
