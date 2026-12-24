import 'package:flutter/material.dart';

import '../../data/models/library_models.dart';
import '../../data/models/video_source.dart';
import '../../data/models/vod_models.dart';
import '../../data/repositories/library_repository.dart';
import '../../data/repositories/source_repository.dart';
import '../../services/app_player_controller.dart';
import '../../services/settings_service.dart';
import '../../services/vod_service.dart';
import '../widgets/player_viewport.dart';
import '../widgets/safe_cover_image.dart';
import '../widgets/vod_poster_card.dart';
import 'vod_detail_page.dart';

/// 首页：顶部继续观看快捷条 + 当前激活视频源分类筛选、海报网格与分页浏览。
class BrowsePage extends StatefulWidget {
  const BrowsePage({
    super.key,
    required this.sourceRepository,
    required this.settingsController,
    required this.vodService,
    required this.playerController,
    required this.historyRepository,
    required this.favoritesRepository,
    required this.onSelectTab,
    required this.onOpenDirectPlay,
  });

  final SourceRepository sourceRepository;
  final AppSettingsController settingsController;
  final VodService vodService;
  final AppPlayerController playerController;
  final WatchHistoryRepository historyRepository;
  final FavoritesRepository favoritesRepository;
  final ValueChanged<int> onSelectTab;
  final VoidCallback onOpenDirectPlay;

  @override
  State<BrowsePage> createState() => _BrowsePageState();
}

class _BrowsePageState extends State<BrowsePage> {
  String? _loadedSourceId;
  bool? _loadedAllowLan;
  String? _selectedTypeId;
  int _requestSeq = 0;

  List<VodCategory> _categories = const [];
  List<VodSummary> _items = const [];
  int _page = 1;
  int _pageCount = 1;
  bool _loading = false;
  bool _loadingMore = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    widget.sourceRepository.addListener(_onDependencyChanged);
    widget.settingsController.addListener(_onDependencyChanged);
    _syncWithActiveSource();
  }

  @override
  void dispose() {
    widget.sourceRepository.removeListener(_onDependencyChanged);
    widget.settingsController.removeListener(_onDependencyChanged);
    super.dispose();
  }

  void _onDependencyChanged() {
    _syncWithActiveSource();
  }

  VideoSource? get _activeSource {
    final sources = widget.sourceRepository.sources;
    if (sources.isEmpty) {
      return null;
    }
    return widget.sourceRepository
            .findById(widget.settingsController.activeSourceId) ??
        sources.first;
  }

  void _syncWithActiveSource() {
    final active = _activeSource;
    final allowLan = widget.settingsController.allowLanSources;
    if (active == null) {
      if (_loadedSourceId != null || _items.isNotEmpty) {
        _requestSeq += 1;
        setState(() {
          _loadedSourceId = null;
          _loadedAllowLan = allowLan;
          _selectedTypeId = null;
          _categories = const [];
          _items = const [];
          _page = 1;
          _pageCount = 1;
          _errorMessage = null;
          _loading = false;
          _loadingMore = false;
        });
      }
      return;
    }

    if (active.id != _loadedSourceId || allowLan != _loadedAllowLan) {
      _loadedSourceId = active.id;
      _loadedAllowLan = allowLan;
      _selectedTypeId = null;
      _loadPage(source: active, page: 1, append: false, forceRefresh: false);
    }
  }

  Future<void> _loadPage({
    required VideoSource source,
    required int page,
    required bool append,
    required bool forceRefresh,
  }) async {
    final requestSeq = ++_requestSeq;
    final requestTypeId = _selectedTypeId;

    setState(() {
      if (append) {
        _loadingMore = true;
      } else {
        _loading = true;
        _errorMessage = null;
      }
    });

    try {
      final result = await widget.vodService.fetchPage(
        source,
        typeId: requestTypeId,
        page: page,
        allowLan: widget.settingsController.allowLanSources,
        forceRefresh: forceRefresh,
      );
      if (!mounted ||
          requestSeq != _requestSeq ||
          _activeSource?.id != source.id ||
          _selectedTypeId != requestTypeId) {
        return;
      }
      setState(() {
        _categories = result.categories.isNotEmpty
            ? result.categories
            : _categories;
        _items = append ? [..._items, ...result.items] : result.items;
        _page = result.page;
        _pageCount = result.pageCount;
        _loading = false;
        _loadingMore = false;
        _errorMessage = null;
      });
    } catch (e) {
      if (!mounted ||
          requestSeq != _requestSeq ||
          _activeSource?.id != source.id ||
          _selectedTypeId != requestTypeId) {
        return;
      }
      setState(() {
        _loading = false;
        _loadingMore = false;
        _errorMessage = e.toString();
      });
    }
  }

  void _openDetail(
    VideoSource source,
    VodSummary summary, {
    bool autoResume = false,
  }) {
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
          autoResume: autoResume,
        ),
      ),
    );
  }

  void _resumeFromHistory(WatchHistoryEntry entry) {
    final source = widget.sourceRepository.findById(entry.sourceId);
    if (source == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('原视频源「${entry.sourceName}」已删除，无法继续播放。')),
      );
      return;
    }
    _openDetail(source, entry.toSummary(), autoResume: true);
  }

  Widget _buildContinueWatchingStrip(
    ThemeData theme,
    ColorScheme colorScheme,
    bool allowLan,
  ) {
    return ListenableBuilder(
      listenable: widget.historyRepository,
      builder: (context, _) {
        final recent = widget.historyRepository.items.take(8).toList();
        if (recent.isEmpty) {
          return const SizedBox.shrink();
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.history_rounded,
                    size: 18, color: colorScheme.primary),
                const SizedBox(width: 6),
                Text(
                  '继续观看',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () => widget.onSelectTab(2),
                  child: const Text('全部历史'),
                ),
              ],
            ),
            SizedBox(
              height: 82,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: recent.length,
                separatorBuilder: (_, _) => const SizedBox(width: 10),
                itemBuilder: (context, index) {
                  final entry = recent[index];
                  return _ContinueCard(
                    entry: entry,
                    allowLan: allowLan,
                    onTap: () => _resumeFromHistory(entry),
                  );
                },
              ),
            ),
            const SizedBox(height: 12),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final sources = widget.sourceRepository.sources;
    final active = _activeSource;

    if (active == null) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.video_library_outlined,
                      size: 52,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(height: 14),
                    Text(
                      '还没有配置视频源',
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '丁小宝盒子不内置任何视频源或媒体内容。请先前往“源管理”添加标准 JSON 接口或导入 M3U / M3U8 列表，或直接使用“直链播放”验证。',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        height: 1.55,
                      ),
                    ),
                    const SizedBox(height: 20),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        FilledButton.icon(
                          onPressed: () => widget.onSelectTab(3),
                          icon: const Icon(Icons.add_link_rounded),
                          label: const Text('去添加视频源'),
                        ),
                        OutlinedButton.icon(
                          onPressed: widget.onOpenDirectPlay,
                          icon: const Icon(Icons.play_arrow_rounded),
                          label: const Text('直链播放验证'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildContinueWatchingStrip(
            theme,
            colorScheme,
            widget.settingsController.allowLanSources,
          ),
          Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final src in sources) ...[
                        ChoiceChip(
                          label: Text(src.name),
                          selected: src.id == active.id,
                          onSelected: (_) =>
                              widget.settingsController.setActiveSourceId(src.id),
                        ),
                        const SizedBox(width: 8),
                      ],
                    ],
                  ),
                ),
              ),
              IconButton(
                tooltip: '刷新当前源',
                onPressed: _loading
                    ? null
                    : () => _loadPage(
                          source: active,
                          page: 1,
                          append: false,
                          forceRefresh: true,
                        ),
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
          if (_categories.isNotEmpty) ...[
            const SizedBox(height: 10),
            SizedBox(
              height: 40,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  ChoiceChip(
                    label: const Text('全部'),
                    selected: _selectedTypeId == null,
                    onSelected: (_) {
                      setState(() => _selectedTypeId = null);
                      _loadPage(
                        source: active,
                        page: 1,
                        append: false,
                        forceRefresh: false,
                      );
                    },
                  ),
                  const SizedBox(width: 8),
                  for (final cat in _categories) ...[
                    ChoiceChip(
                      label: Text(cat.name),
                      selected: _selectedTypeId == cat.id,
                      onSelected: (_) {
                        setState(() => _selectedTypeId = cat.id);
                        _loadPage(
                          source: active,
                          page: 1,
                          append: false,
                          forceRefresh: false,
                        );
                      },
                    ),
                    const SizedBox(width: 8),
                  ],
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _errorMessage != null
                    ? Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 480),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.error_outline_rounded,
                                size: 42,
                                color: colorScheme.error,
                              ),
                              const SizedBox(height: 10),
                              Text(
                                _errorMessage!,
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodyMedium,
                              ),
                              const SizedBox(height: 12),
                              FilledButton.icon(
                                onPressed: () => _loadPage(
                                  source: active,
                                  page: 1,
                                  append: false,
                                  forceRefresh: true,
                                ),
                                icon: const Icon(Icons.refresh_rounded),
                                label: const Text('重试'),
                              ),
                            ],
                          ),
                        ),
                      )
                    : _items.isEmpty
                        ? const Center(child: Text('当前分类暂无内容'))
                        : CustomScrollView(
                            slivers: [
                              SliverGrid(
                                gridDelegate:
                                    const SliverGridDelegateWithMaxCrossAxisExtent(
                                  maxCrossAxisExtent: 190,
                                  childAspectRatio: 0.68,
                                  crossAxisSpacing: 12,
                                  mainAxisSpacing: 12,
                                ),
                                delegate: SliverChildBuilderDelegate(
                                  (context, index) {
                                    final item = _items[index];
                                    return VodPosterCard(
                                      item: item,
                                      allowLan: widget
                                          .settingsController.allowLanSources,
                                      onTap: () => _openDetail(active, item),
                                    );
                                  },
                                  childCount: _items.length,
                                ),
                              ),
                              SliverToBoxAdapter(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 16,
                                  ),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Text(
                                        '第 $_page / $_pageCount 页',
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                          color: colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                      if (_page < _pageCount) ...[
                                        const SizedBox(width: 12),
                                        OutlinedButton(
                                          onPressed: _loadingMore
                                              ? null
                                              : () => _loadPage(
                                                    source: active,
                                                    page: _page + 1,
                                                    append: true,
                                                    forceRefresh: false,
                                                  ),
                                          child: Text(
                                            _loadingMore ? '加载中…' : '加载更多',
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
          ),
        ],
      ),
    );
  }
}

class _ContinueCard extends StatelessWidget {
  const _ContinueCard({
    required this.entry,
    required this.allowLan,
    required this.onTap,
  });

  final WatchHistoryEntry entry;
  final bool allowLan;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final sub = entry.positionMs > 0
        ? '${entry.episodeTitle} · ${formatPlaybackDuration(entry.position)}'
        : entry.episodeTitle;

    return SizedBox(
      width: 240,
      child: Card(
        clipBehavior: Clip.antiAlias,
        margin: EdgeInsets.zero,
        child: InkWell(
          onTap: onTap,
          child: Row(
            children: [
              SizedBox(
                width: 60,
                height: 82,
                child: SafeCoverImage(
                  url: entry.pic,
                  allowLan: allowLan,
                  fit: BoxFit.cover,
                  fallback: ColoredBox(
                    color: colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.55),
                    child: Icon(
                      Icons.play_arrow_rounded,
                      color: colorScheme.primary,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.vodName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        sub.isNotEmpty ? sub : entry.sourceName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const Spacer(),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: entry.durationMs > 0 ? entry.progress : 0,
                          minHeight: 4,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
