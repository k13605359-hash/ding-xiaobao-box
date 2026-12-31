import 'dart:async';

import 'package:flutter/material.dart';

import '../../data/models/library_models.dart';
import '../../data/models/vod_models.dart';
import '../../data/repositories/association_repository.dart';
import '../../data/repositories/library_repository.dart';
import '../../data/repositories/source_repository.dart';
import '../../services/aggregate_search_service.dart';
import '../../services/app_player_controller.dart';
import '../../services/follow_update_service.dart';
import '../../services/settings_service.dart';
import '../../services/subtitle_service.dart';
import '../../services/vod_service.dart';
import '../widgets/cinema_widgets.dart';
import '../widgets/player_viewport.dart';
import '../widgets/safe_cover_image.dart';
import 'vod_detail_page.dart';

/// 个人片库标签页。
enum LibraryTab { history, favorites, follows }

/// 个人片库页（由「我」入口进入）：集中管理「观看历史（断点续播）」与「我的收藏」。
class LibraryPage extends StatefulWidget {
  const LibraryPage({
    super.key,
    required this.sourceRepository,
    required this.settingsController,
    required this.vodService,
    required this.playerController,
    required this.historyRepository,
    required this.favoritesRepository,
    this.followRepository,
    this.followUpdateService,
    this.associationRepository,
    this.aggregateSearchService,
    this.subtitleService,
    this.initialTab = LibraryTab.history,
    this.embedded = false,
  });

  final SourceRepository sourceRepository;
  final AppSettingsController settingsController;
  final VodService vodService;
  final AppPlayerController playerController;
  final WatchHistoryRepository historyRepository;
  final FavoritesRepository favoritesRepository;
  final FollowRepository? followRepository;
  final FollowUpdateService? followUpdateService;
  final AssociationRepository? associationRepository;
  final AggregateSearchService? aggregateSearchService;
  final SubtitleService? subtitleService;
  final LibraryTab initialTab;
  final bool embedded;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  late LibraryTab _tab = widget.initialTab;
  bool _selectingHistory = false;
  final Set<String> _selectedHistoryKeys = {};
  bool _checkingFollows = false;

  @override
  void initState() {
    super.initState();
    widget.historyRepository.addListener(_pruneSelectedHistoryKeys);
    if (_tab == LibraryTab.follows) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _maybeAutoCheckFollows();
      });
    }
  }

  @override
  void dispose() {
    widget.historyRepository.removeListener(_pruneSelectedHistoryKeys);
    super.dispose();
  }

  void _pruneSelectedHistoryKeys() {
    if (_selectedHistoryKeys.isEmpty) return;
    final validKeys = {
      for (final item in widget.historyRepository.items) item.key,
    };
    final before = _selectedHistoryKeys.length;
    _selectedHistoryKeys.removeWhere((k) => !validKeys.contains(k));
    if (_selectedHistoryKeys.length != before && mounted) {
      setState(() {});
    }
  }

  void _maybeAutoCheckFollows() {
    final service = widget.followUpdateService;
    if (service == null || _tab != LibraryTab.follows) return;
    if (!service.shouldAutoCheck()) return;
    service.markAutoChecked();
    unawaited(_checkFollows(silent: true));
  }

  Future<void> _checkFollows({bool silent = false}) async {
    final service = widget.followUpdateService;
    if (service == null || _checkingFollows) return;
    setState(() => _checkingFollows = true);
    try {
      final report = await service.checkAll(
        allowLan: widget.settingsController.allowLanSources,
        allowLanProvider: () => widget.settingsController.allowLanSources,
      );
      if (!mounted || silent) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(report.summary)));
    } finally {
      if (mounted) setState(() => _checkingFollows = false);
    }
  }

  void _openItem({
    required String sourceId,
    required String sourceName,
    required VodSummary summary,
    required bool autoResume,
  }) {
    final source = widget.sourceRepository.findById(sourceId);
    if (source == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('原视频源「$sourceName」已删除或不存在，无法打开。')));
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => VodDetailPage(
          source: source,
          summary: summary,
          vodService: widget.vodService,
          playerController: widget.playerController,
          settingsController: widget.settingsController,
          historyRepository: widget.historyRepository,
          favoritesRepository: widget.favoritesRepository,
          sourceRepository: widget.sourceRepository,
          followRepository: widget.followRepository,
          associationRepository: widget.associationRepository,
          aggregateSearchService: widget.aggregateSearchService,
          subtitleService: widget.subtitleService,
          autoResume: autoResume,
        ),
      ),
    );
  }

  Future<void> _confirmClear({
    required String title,
    required String content,
    required Future<void> Function() onConfirmed,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('确认清空'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await onConfirmed();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final body = ListenableBuilder(
      listenable: Listenable.merge([
        widget.historyRepository,
        widget.favoritesRepository,
        widget.settingsController,
        if (widget.followRepository != null) widget.followRepository!,
      ]),
      builder: (context, _) {
        final historyItems = widget.historyRepository.items;
        final favoriteItems = widget.favoritesRepository.items;
        final followItems =
            widget.followRepository?.items ?? const <FollowEntry>[];
        final allowLan = widget.settingsController.allowLanSources;

        return Padding(
          padding: EdgeInsets.all(
            MediaQuery.sizeOf(context).height < 420 ? 8 : 16,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: SegmentedButton<LibraryTab>(
                              showSelectedIcon: false,
                              segments: [
                                ButtonSegment(
                                  value: LibraryTab.history,
                                  icon: const Icon(
                                    Icons.history_rounded,
                                    size: 18,
                                  ),
                                  label: Text('观看历史 (${historyItems.length})'),
                                ),
                                ButtonSegment(
                                  value: LibraryTab.favorites,
                                  icon: const Icon(
                                    Icons.favorite_rounded,
                                    size: 18,
                                  ),
                                  label: Text('我的收藏 (${favoriteItems.length})'),
                                ),
                                if (widget.followRepository != null)
                                  ButtonSegment(
                                    value: LibraryTab.follows,
                                    icon: Badge(
                                      isLabelVisible: followItems.any(
                                        (e) => e.hasUpdate,
                                      ),
                                      smallSize: 8,
                                      child: const Icon(
                                        Icons.notifications_outlined,
                                        size: 18,
                                      ),
                                    ),
                                    label: Text('追更 (${followItems.length})'),
                                  ),
                              ],
                              selected: {_tab},
                              onSelectionChanged: (sel) {
                                final next = sel.first;
                                setState(() => _tab = next);
                                if (next == LibraryTab.follows) {
                                  _maybeAutoCheckFollows();
                                }
                              },
                            ),
                          ),
                        ),
                      ),
                      if (widget.embedded && _tab == LibraryTab.follows)
                        IconButton(
                          tooltip: '检查更新',
                          onPressed: _checkingFollows
                              ? null
                              : () => _checkFollows(),
                          icon: _checkingFollows
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.refresh_rounded),
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  if (_tab == LibraryTab.history)
                    Expanded(
                      child: _buildHistoryView(
                        context,
                        historyItems,
                        allowLan,
                        theme,
                        colorScheme,
                      ),
                    )
                  else if (_tab == LibraryTab.follows)
                    Expanded(
                      child: _buildFollowsView(
                        context,
                        followItems,
                        allowLan,
                        theme,
                        colorScheme,
                      ),
                    )
                  else
                    Expanded(
                      child: _buildFavoritesView(
                        context,
                        favoriteItems,
                        allowLan,
                        theme,
                        colorScheme,
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );

    if (widget.embedded) {
      return body;
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(
          _tab == LibraryTab.history
              ? '观看历史'
              : _tab == LibraryTab.favorites
              ? '我的收藏'
              : '追更',
        ),
        actions: [
          if (_tab == LibraryTab.follows)
            IconButton(
              tooltip: '检查更新',
              onPressed: _checkingFollows ? null : () => _checkFollows(),
              icon: _checkingFollows
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh_rounded),
            ),
        ],
      ),
      body: body,
    );
  }

  Widget _buildHistoryView(
    BuildContext context,
    List<WatchHistoryEntry> items,
    bool allowLan,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    if (items.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          primary: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const MediaGlyph(Icons.history_rounded, large: true),
              const SizedBox(height: 10),
              Text(
                '暂无观看历史',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '播放影片后会自动记录观看进度，下次点击即可断点续播。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (!_selectingHistory && MediaQuery.sizeOf(context).height >= 420)
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 300),
                child: Text(
                  '点击任意条目可自动定位上次剧集与播放进度',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            TextButton.icon(
              onPressed: () => setState(() {
                _selectingHistory = !_selectingHistory;
                if (!_selectingHistory) _selectedHistoryKeys.clear();
              }),
              icon: Icon(
                _selectingHistory
                    ? Icons.close_rounded
                    : Icons.checklist_rounded,
                size: 18,
              ),
              label: Text(_selectingHistory ? '取消多选' : '多选'),
            ),
            if (_selectingHistory)
              TextButton.icon(
                onPressed: _selectedHistoryKeys.isEmpty
                    ? null
                    : () async {
                        await widget.historyRepository.removeMany(
                          _selectedHistoryKeys,
                        );
                        if (!mounted) return;
                        setState(() {
                          _selectedHistoryKeys.clear();
                          _selectingHistory = false;
                        });
                      },
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                label: Text('删除所选 (${_selectedHistoryKeys.length})'),
              ),
            TextButton.icon(
              onPressed: () => _confirmClear(
                title: '清空观看历史',
                content: '确定要清空全部 ${items.length} 条观看历史吗？此操作不可撤销。',
                onConfirmed: widget.historyRepository.clear,
              ),
              icon: const Icon(Icons.delete_sweep_outlined, size: 18),
              label: const Text('清空历史'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Expanded(
          child: ListView.separated(
            itemCount: items.length,
            separatorBuilder: (_, _) => const SizedBox(height: 10),
            itemBuilder: (context, index) {
              final entry = items[index];
              return _HistoryCard(
                entry: entry,
                allowLan: allowLan,
                allowLanProvider: () =>
                    widget.settingsController.allowLanSources,
                selecting: _selectingHistory,
                selected: _selectedHistoryKeys.contains(entry.key),
                onTap: () {
                  if (_selectingHistory) {
                    setState(() {
                      if (!_selectedHistoryKeys.add(entry.key)) {
                        _selectedHistoryKeys.remove(entry.key);
                      }
                    });
                    return;
                  }
                  _openItem(
                    sourceId: entry.sourceId,
                    sourceName: entry.sourceName,
                    summary: entry.toSummary(),
                    autoResume: true,
                  );
                },
                onDelete: () => widget.historyRepository.remove(entry.key),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildFavoritesView(
    BuildContext context,
    List<FavoriteEntry> items,
    bool allowLan,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    if (items.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          primary: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const MediaGlyph(Icons.favorite_border_rounded, large: true),
              const SizedBox(height: 10),
              Text(
                '还没有收藏任何影片',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '在影片详情页点击右上角心形图标，即可将影片加入收藏夹。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '收藏仅保存在本机，可在「我 → 播放设置与备份」中一键导出',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: 8),
            TextButton.icon(
              onPressed: () => _confirmClear(
                title: '清空收藏夹',
                content: '确定要清空全部 ${items.length} 条收藏吗？此操作不可撤销。',
                onConfirmed: widget.favoritesRepository.clear,
              ),
              icon: const Icon(Icons.delete_sweep_outlined, size: 18),
              label: const Text('清空收藏'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Expanded(
          child: GridView.builder(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 200,
              childAspectRatio: 0.66,
              crossAxisSpacing: 14,
              mainAxisSpacing: 14,
            ),
            itemCount: items.length,
            itemBuilder: (context, index) {
              final fav = items[index];
              return _FavoriteCard(
                entry: fav,
                allowLan: allowLan,
                allowLanProvider: () =>
                    widget.settingsController.allowLanSources,
                onTap: () => _openItem(
                  sourceId: fav.sourceId,
                  sourceName: fav.sourceName,
                  summary: fav.toSummary(),
                  autoResume: false,
                ),
                onRemove: () => widget.favoritesRepository.remove(fav.key),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildFollowsView(
    BuildContext context,
    List<FollowEntry> items,
    bool allowLan,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    if (items.isEmpty) {
      return Center(
        child: Text(
          '还没有追更作品。在详情页点击铃铛即可加入，进入片库时会自动检查新集。',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    return ListView.separated(
      itemCount: items.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final entry = items[index];
        return Card(
          child: ListTile(
            leading: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: 42,
                height: 58,
                child: SafeCoverImage(
                  url: entry.pic,
                  allowLan: allowLan,
                  allowLanProvider: () =>
                      widget.settingsController.allowLanSources,
                  fit: BoxFit.cover,
                  fallback: const Icon(Icons.movie_outlined),
                ),
              ),
            ),
            title: Row(
              children: [
                Expanded(
                  child: Text(
                    entry.vodName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (entry.hasUpdate)
                  Container(
                    width: 8,
                    height: 8,
                    margin: const EdgeInsets.only(left: 6),
                    decoration: BoxDecoration(
                      color: colorScheme.error,
                      shape: BoxShape.circle,
                    ),
                  ),
              ],
            ),
            subtitle: Text(
              [
                entry.sourceName,
                if (entry.remarks.isNotEmpty) entry.remarks,
                if (entry.knownEpisodeCount > 0)
                  '已知 ${entry.knownEpisodeCount} 集',
                if (entry.hasUpdate) '有新集',
              ].join(' · '),
            ),
            trailing: IconButton(
              tooltip: '取消追更',
              onPressed: () => widget.followRepository?.remove(entry.key),
              icon: const Icon(Icons.close_rounded),
            ),
            onTap: () {
              _openItem(
                sourceId: entry.sourceId,
                sourceName: entry.sourceName,
                summary: entry.toSummary(),
                autoResume: true,
              );
            },
          ),
        );
      },
    );
  }
}

class _HistoryCard extends StatelessWidget {
  const _HistoryCard({
    required this.entry,
    required this.allowLan,
    required this.onTap,
    required this.onDelete,
    this.allowLanProvider,
    this.selecting = false,
    this.selected = false,
  });

  final WatchHistoryEntry entry;
  final bool allowLan;
  final bool Function()? allowLanProvider;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  final bool selecting;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final String progressLabel;
    if (entry.isFinished) {
      progressLabel = '已看完';
    } else if (entry.durationMs > 0) {
      progressLabel =
          '已看 ${formatPlaybackDuration(entry.position)} / ${formatPlaybackDuration(entry.duration)}';
    } else if (entry.positionMs > 0) {
      progressLabel = '已看 ${formatPlaybackDuration(entry.position)}';
    } else {
      progressLabel = '刚刚开始';
    }

    return Card(
      color: selected ? colorScheme.primaryContainer : null,
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              if (selecting)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Icon(
                    selected
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    color: selected
                        ? Theme.of(context).colorScheme.primary
                        : Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SafeCoverImage(
                  url: entry.pic,
                  allowLan: allowLan,
                  allowLanProvider: allowLanProvider,
                  width: 64,
                  height: 96,
                  fit: BoxFit.cover,
                  fallback: ColoredBox(
                    color: colorScheme.surfaceContainerHigh,
                    child: Icon(
                      Icons.movie_outlined,
                      color: colorScheme.onSurfaceVariant.withValues(
                        alpha: 0.6,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.vodName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        if (entry.episodeTitle.isNotEmpty)
                          Text(
                            entry.episodeTitle,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        if (entry.sourceName.isNotEmpty)
                          Text(
                            entry.sourceName,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      progressLabel,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: LinearProgressIndicator(
                        value: entry.durationMs > 0 ? entry.progress : 0,
                        minHeight: 5,
                      ),
                    ),
                  ],
                ),
              ),
              if (!selecting)
                IconButton(
                  tooltip: '删除此记录',
                  onPressed: onDelete,
                  icon: const Icon(Icons.close_rounded, size: 18),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FavoriteCard extends StatelessWidget {
  const _FavoriteCard({
    required this.entry,
    required this.allowLan,
    required this.onTap,
    required this.onRemove,
    this.allowLanProvider,
  });

  final FavoriteEntry entry;
  final bool allowLan;
  final bool Function()? allowLanProvider;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Card(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  SafeCoverImage(
                    url: entry.pic,
                    allowLan: allowLan,
                    allowLanProvider: allowLanProvider,
                    fit: BoxFit.cover,
                    fallback: ColoredBox(
                      color: colorScheme.surfaceContainerHigh,
                      child: Icon(
                        Icons.movie_outlined,
                        size: 36,
                        color: colorScheme.onSurfaceVariant.withValues(
                          alpha: 0.6,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Material(
                      color: Colors.black.withValues(alpha: 0.58),
                      shape: const CircleBorder(),
                      child: IconButton(
                        tooltip: '取消收藏',
                        visualDensity: VisualDensity.compact,
                        iconSize: 18,
                        onPressed: onRemove,
                        icon: const Icon(
                          Icons.favorite_rounded,
                          color: Colors.redAccent,
                        ),
                      ),
                    ),
                  ),
                  if (entry.remarks.isNotEmpty)
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          entry.remarks,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.vodName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (entry.sourceName.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      entry.sourceName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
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
