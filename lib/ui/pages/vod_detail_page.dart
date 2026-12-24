import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/security/security_guard.dart';
import '../../data/models/library_models.dart';
import '../../data/models/video_source.dart';
import '../../data/models/vod_models.dart';
import '../../data/repositories/library_repository.dart';
import '../../services/app_player_controller.dart';
import '../../services/settings_service.dart';
import '../../services/vod_service.dart';
import '../widgets/player_viewport.dart';
import '../widgets/safe_cover_image.dart';

/// 详情与多线路选集播放页：
/// - 复用全局单一 AppPlayerController，退出时仅 pause 绝不 dispose
/// - `GlobalKey<VideoState>` 保活 Video，跨 960px 断点缩放不重建渲染面
/// - 支持观看历史落盘、断点续播、自然播完自动连播下一集、收藏夹与全套快捷键/倍速/手势
class VodDetailPage extends StatefulWidget {
  const VodDetailPage({
    super.key,
    required this.source,
    required this.summary,
    required this.vodService,
    required this.playerController,
    required this.settingsController,
    required this.historyRepository,
    required this.favoritesRepository,
    this.autoResume = false,
  });

  final VideoSource source;
  final VodSummary summary;
  final VodService vodService;
  final AppPlayerController playerController;
  final AppSettingsController settingsController;
  final WatchHistoryRepository historyRepository;
  final FavoritesRepository favoritesRepository;
  final bool autoResume;

  @override
  State<VodDetailPage> createState() => _VodDetailPageState();
}

class _VodDetailPageState extends State<VodDetailPage> {
  final GlobalKey<VideoState> _videoKey = GlobalKey<VideoState>();
  final Object _callbackOwner = Object();

  VodDetail? _detail;
  bool _loading = true;
  String? _errorMessage;

  int _detailLoadSeq = 0;
  int _selectedLineIndex = 0;
  int? _selectedEpisodeIndex;
  String? _episodeHint;
  WatchHistoryEntry? _savedHistory;
  bool _hasPlayedInSession = false;

  @override
  void initState() {
    super.initState();
    _savedHistory = widget.historyRepository.findFor(
      widget.source.id,
      widget.summary.id,
    );
    unawaited(_loadDetail());
  }

  @override
  void dispose() {
    // 先同步刷入最后一次观看进度并立即解绑当前页回调（防止内存泄漏与后台误连播），再暂停共享 Player 实例。
    final flushFuture =
        widget.playerController.flushAndClearCallbacks(owner: _callbackOwner);
    unawaited(
      flushFuture.whenComplete(() => widget.playerController.pause()),
    );
    super.dispose();
  }

  int _resolveInitialLineIndex(VodDetail detail, WatchHistoryEntry? history) {
    if (detail.playSources.isEmpty) return 0;
    if (history != null) {
      if (history.lineName.isNotEmpty) {
        final byName = detail.playSources.indexWhere(
          (line) => line.name == history.lineName && line.hasPlayableEpisodes,
        );
        if (byName >= 0) return byName;
      }
      if (history.lineIndex >= 0 &&
          history.lineIndex < detail.playSources.length &&
          detail.playSources[history.lineIndex].hasPlayableEpisodes) {
        return history.lineIndex;
      }
    }
    final firstPlayable =
        detail.playSources.indexWhere((line) => line.hasPlayableEpisodes);
    return firstPlayable >= 0 ? firstPlayable : 0;
  }

  Future<void> _loadDetail() async {
    final loadSeq = ++_detailLoadSeq;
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
      if (!mounted || loadSeq != _detailLoadSeq) return;
      final saved = widget.historyRepository.findFor(
        widget.source.id,
        detail.id,
      );
      final initialLine = _resolveInitialLineIndex(detail, saved);
      setState(() {
        _detail = detail;
        _savedHistory = saved;
        _selectedLineIndex = initialLine;
        _loading = false;
      });

      if (widget.autoResume && saved != null && detail.playSources.isNotEmpty) {
        final line = detail.playSources[initialLine];
        if (saved.episodeIndex >= 0 &&
            saved.episodeIndex < line.episodes.length) {
          final ep = line.episodes[saved.episodeIndex];
          if (ep.isDirectStream) {
            final resumePos =
                widget.settingsController.resumePlayback && saved.canResume
                    ? saved.position
                    : null;
            unawaited(
              _selectEpisode(
                saved.episodeIndex,
                ep,
                startPosition: resumePos,
              ),
            );
          }
        }
      }
    } catch (e) {
      if (!mounted || loadSeq != _detailLoadSeq) return;
      setState(() {
        _loading = false;
        _errorMessage = e.toString();
      });
    }
  }

  int? _findAdjacentPlayableEpisode(int lineIndex, int currentEp, int step) {
    final detail = _detail;
    if (detail == null ||
        lineIndex < 0 ||
        lineIndex >= detail.playSources.length) {
      return null;
    }
    final episodes = detail.playSources[lineIndex].episodes;
    var idx = currentEp + step;
    while (idx >= 0 && idx < episodes.length) {
      if (episodes[idx].isDirectStream) {
        return idx;
      }
      idx += step;
    }
    return null;
  }

  void _playAdjacent(int step) {
    final detail = _detail;
    final currentEp = _selectedEpisodeIndex;
    if (detail == null || currentEp == null) return;
    final targetIdx =
        _findAdjacentPlayableEpisode(_selectedLineIndex, currentEp, step);
    if (targetIdx == null) return;
    final targetEp = detail.playSources[_selectedLineIndex].episodes[targetIdx];
    unawaited(_selectEpisode(targetIdx, targetEp, forceFromStart: true));
  }

  void _handleEpisodeCompleted(int lineIndex, int epIndex) {
    if (!mounted || !widget.settingsController.autoPlayNext) return;
    if (_selectedLineIndex != lineIndex || _selectedEpisodeIndex != epIndex) {
      return;
    }
    final detail = _detail;
    if (detail == null) return;
    final nextIdx = _findAdjacentPlayableEpisode(lineIndex, epIndex, 1);
    if (nextIdx == null) {
      setState(() => _episodeHint = '已播完当前线路最后一集。');
      return;
    }
    final nextEp = detail.playSources[lineIndex].episodes[nextIdx];
    unawaited(
      _selectEpisode(
        nextIdx,
        nextEp,
        forceFromStart: true,
        hintOverride: '自动连播下一集：${nextEp.title}',
      ),
    );
  }

  Future<void> _persistHistory({
    required int lineIndex,
    required PlaySource line,
    required int epIndex,
    required PlayEpisode episode,
    required Duration position,
    required Duration duration,
  }) {
    final detail = _detail;
    final rawPic =
        (detail?.pic.isNotEmpty ?? false) ? detail!.pic : widget.summary.pic;
    final entry = WatchHistoryEntry(
      sourceId: widget.source.id,
      sourceName: widget.source.name,
      vodId: detail?.id ?? widget.summary.id,
      vodName: detail?.name ?? widget.summary.name,
      pic: SecurityGuard.sanitizeHttpImageUrl(rawPic),
      typeId: detail?.typeId ?? widget.summary.typeId,
      typeName: detail?.typeName ?? widget.summary.typeName,
      lineIndex: lineIndex,
      lineName: line.name,
      episodeIndex: epIndex,
      episodeTitle: episode.title,
      positionMs: position.inMilliseconds,
      durationMs: duration.inMilliseconds,
      updatedAt: DateTime.now(),
    );
    _savedHistory = entry;
    return widget.historyRepository.upsert(entry);
  }

  Future<void> _selectEpisode(
    int epIndex,
    PlayEpisode episode, {
    Duration? startPosition,
    bool forceFromStart = false,
    String? hintOverride,
  }) async {
    if (!episode.isDirectStream) {
      setState(() {
        _episodeHint = episode.blockReason ?? '非标准直链，暂不支持播放';
      });
      return;
    }

    final detail = _detail;
    if (detail == null || detail.playSources.isEmpty) return;
    final lineIndex = _selectedLineIndex.clamp(0, detail.playSources.length - 1);
    final activeLine = detail.playSources[lineIndex];

    // 未指定起点且尚未在本次页面播放过时，若点击的正是上次未看完的集数，自动断点续播。
    var effectiveStart = startPosition;
    if (!forceFromStart &&
        effectiveStart == null &&
        !_hasPlayedInSession &&
        widget.settingsController.resumePlayback) {
      final saved = _savedHistory;
      if (saved != null &&
          saved.canResume &&
          saved.episodeIndex == epIndex &&
          (saved.lineName == activeLine.name || saved.lineIndex == lineIndex)) {
        effectiveStart = saved.position;
      }
    }

    final resumeHint = hintOverride ??
        ((effectiveStart != null && effectiveStart > Duration.zero)
            ? '已从 ${formatPlaybackDuration(effectiveStart)} 续播：${episode.title}'
            : null);

    setState(() {
      _selectedEpisodeIndex = epIndex;
      _hasPlayedInSession = true;
      _episodeHint = resumeHint;
    });

    final ok = await widget.playerController.openRemoteStream(
      episode.url,
      title: '${detail.name} · ${episode.title}',
      httpHeaders: episode.httpHeaders,
      allowLan: widget.settingsController.allowLanSources,
      startPosition: effectiveStart,
      rate: widget.settingsController.playbackSpeed,
      callbackOwner: _callbackOwner,
      onProgress: (pos, dur) => _persistHistory(
        lineIndex: lineIndex,
        line: activeLine,
        epIndex: epIndex,
        episode: episode,
        position: pos,
        duration: dur,
      ),
      onCompleted: () => _handleEpisodeCompleted(lineIndex, epIndex),
    );

    if (ok && mounted) {
      await _persistHistory(
        lineIndex: lineIndex,
        line: activeLine,
        epIndex: epIndex,
        episode: episode,
        position: effectiveStart ?? Duration.zero,
        duration: _savedHistory != null &&
                _savedHistory!.episodeIndex == epIndex &&
                _savedHistory!.lineIndex == lineIndex
            ? _savedHistory!.duration
            : Duration.zero,
      );
    }
  }

  Future<void> _toggleFavorite() async {
    final detail = _detail;
    final rawPic =
        (detail?.pic.isNotEmpty ?? false) ? detail!.pic : widget.summary.pic;
    final entry = FavoriteEntry(
      sourceId: widget.source.id,
      sourceName: widget.source.name,
      vodId: detail?.id ?? widget.summary.id,
      vodName: detail?.name ?? widget.summary.name,
      pic: SecurityGuard.sanitizeHttpImageUrl(rawPic),
      typeId: detail?.typeId ?? widget.summary.typeId,
      typeName: detail?.typeName ?? widget.summary.typeName,
      remarks: detail?.remarks ?? widget.summary.remarks,
      addedAt: DateTime.now(),
    );
    final added = await widget.favoritesRepository.toggle(entry);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(added ? '已加入收藏夹' : '已取消收藏'),
        duration: const Duration(milliseconds: 1400),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final vodId = _detail?.id ?? widget.summary.id;

    final hasPrev = _selectedEpisodeIndex != null &&
        _findAdjacentPlayableEpisode(
                _selectedLineIndex, _selectedEpisodeIndex!, -1) !=
            null;
    final hasNext = _selectedEpisodeIndex != null &&
        _findAdjacentPlayableEpisode(
                _selectedLineIndex, _selectedEpisodeIndex!, 1) !=
            null;

    return PlayerKeyboardScope(
      videoKey: _videoKey,
      playerController: widget.playerController,
      settingsController: widget.settingsController,
      onPreviousEpisode: hasPrev ? () => _playAdjacent(-1) : null,
      onNextEpisode: hasNext ? () => _playAdjacent(1) : null,
      child: Scaffold(
        appBar: AppBar(
          title: Text(_detail?.name ?? widget.summary.name),
          actions: [
            ListenableBuilder(
              listenable: widget.favoritesRepository,
              builder: (context, _) {
                final fav = widget.favoritesRepository
                    .isFavorite(widget.source.id, vodId);
                return IconButton(
                  tooltip: fav ? '取消收藏' : '加入收藏',
                  onPressed: _toggleFavorite,
                  icon: Icon(
                    fav
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    color: fav ? colorScheme.error : null,
                  ),
                );
              },
            ),
          ],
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
                      final playerPanel = PlayerViewport(
                        videoKey: _videoKey,
                        playerController: widget.playerController,
                        settingsController: widget.settingsController,
                        statusOverride: _episodeHint,
                        onPreviousEpisode:
                            hasPrev ? () => _playAdjacent(-1) : null,
                        onNextEpisode: hasNext ? () => _playAdjacent(1) : null,
                      );
                      final resumeBanner =
                          _buildResumeBanner(detail, theme, colorScheme);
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
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    playerPanel,
                                    if (resumeBanner != null) ...[
                                      const SizedBox(height: 12),
                                      resumeBanner,
                                    ],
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
                            if (resumeBanner != null) ...[
                              const SizedBox(height: 12),
                              resumeBanner,
                            ],
                            const SizedBox(height: 14),
                            selectorPanel,
                            const SizedBox(height: 14),
                            metaPanel,
                          ],
                        ),
                      );
                    },
                  ),
      ),
    );
  }

  Widget? _buildResumeBanner(
    VodDetail detail,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    final saved = _savedHistory;
    if (saved == null || _hasPlayedInSession || detail.playSources.isEmpty) {
      return null;
    }
    final safeLineIdx = _resolveInitialLineIndex(detail, saved);
    final line = detail.playSources[safeLineIdx];
    if (saved.episodeIndex < 0 || saved.episodeIndex >= line.episodes.length) {
      return null;
    }
    final ep = line.episodes[saved.episodeIndex];
    if (!ep.isDirectStream) return null;

    final progressText = saved.canResume
        ? '上次看到：${ep.title} · ${formatPlaybackDuration(saved.position)}'
        : '上次观看：${ep.title}';

    return Card(
      color: colorScheme.secondaryContainer.withValues(alpha: 0.45),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.history_rounded,
                    size: 18, color: colorScheme.primary),
                const SizedBox(width: 8),
                Text(
                  progressText,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            Wrap(
              spacing: 8,
              children: [
                FilledButton.tonalIcon(
                  onPressed: () {
                    setState(() => _selectedLineIndex = safeLineIdx);
                    unawaited(
                      _selectEpisode(
                        saved.episodeIndex,
                        ep,
                        startPosition:
                            widget.settingsController.resumePlayback &&
                                    saved.canResume
                                ? saved.position
                                : null,
                      ),
                    );
                  },
                  icon: const Icon(Icons.play_arrow_rounded, size: 18),
                  label: Text(saved.canResume ? '继续播放' : '继续看此集'),
                ),
                if (saved.canResume)
                  TextButton(
                    onPressed: () {
                      setState(() => _selectedLineIndex = safeLineIdx);
                      unawaited(
                        _selectEpisode(
                          saved.episodeIndex,
                          ep,
                          forceFromStart: true,
                        ),
                      );
                    },
                    child: const Text('从头播放'),
                  ),
              ],
            ),
          ],
        ),
      ),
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
            Row(
              children: [
                Expanded(
                  child: Text(
                    '线路与选集',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                ListenableBuilder(
                  listenable: widget.settingsController,
                  builder: (context, _) {
                    final autoNext = widget.settingsController.autoPlayNext;
                    return FilterChip(
                      label: const Text('自动连播'),
                      selected: autoNext,
                      visualDensity: VisualDensity.compact,
                      onSelected: (v) =>
                          unawaited(widget.settingsController.setAutoPlayNext(v)),
                    );
                  },
                ),
              ],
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
    final synopsis = detail.content.isNotEmpty ? detail.content : detail.blurb;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (detail.pic.trim().isNotEmpty) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SafeCoverImage(
                  url: detail.pic,
                  allowLan: allowLan,
                  width: 96,
                  height: 132,
                  fit: BoxFit.cover,
                  fallback: ColoredBox(
                    color: colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.55),
                    child: Icon(
                      Icons.movie_outlined,
                      color:
                          colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
                    ),
                  ),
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
