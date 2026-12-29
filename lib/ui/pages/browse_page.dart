import 'dart:async';

import 'package:flutter/material.dart';

import '../../data/models/library_models.dart';
import '../../data/models/search_models.dart';
import '../../data/models/video_source.dart';
import '../../data/models/vod_models.dart';
import '../../data/repositories/association_repository.dart';
import '../../data/repositories/library_repository.dart';
import '../../data/repositories/source_repository.dart';
import '../../services/aggregate_search_service.dart';
import '../../services/app_player_controller.dart';
import '../../services/settings_service.dart';
import '../../services/subtitle_service.dart';
import '../../services/vod_service.dart';
import '../theme/app_theme.dart';
import '../widgets/player_viewport.dart';
import '../widgets/safe_cover_image.dart';
import '../widgets/vod_poster_card.dart';
import 'vod_detail_page.dart';

/// 亚马逊 Prime Video 风格首页：
/// - 宽屏影院首图 Hero（仅在「全部」视图有片时展示，绝不使用视频高斯模糊）
/// - 继续观看横向进度条
/// - 分类胶囊筛选 + 响应式海报网格 + 分页加载（无多余中间切源栏，切源统一在右上角顶栏）
class BrowsePage extends StatefulWidget {
  const BrowsePage({
    super.key,
    required this.sourceRepository,
    required this.settingsController,
    required this.vodService,
    required this.playerController,
    required this.historyRepository,
    required this.favoritesRepository,
    this.followRepository,
    this.associationRepository,
    this.aggregateSearchService,
    this.subtitleService,
    required this.onOpenSources,
    required this.onOpenBatchImport,
    required this.onOpenHistory,
    this.refreshSignal,
  });

  final SourceRepository sourceRepository;
  final AppSettingsController settingsController;
  final VodService vodService;
  final AppPlayerController playerController;
  final WatchHistoryRepository historyRepository;
  final FavoritesRepository favoritesRepository;
  final FollowRepository? followRepository;
  final AssociationRepository? associationRepository;
  final AggregateSearchService? aggregateSearchService;
  final SubtitleService? subtitleService;
  final VoidCallback onOpenSources;
  final VoidCallback onOpenBatchImport;
  final VoidCallback onOpenHistory;
  final ValueNotifier<int>? refreshSignal;

  @override
  State<BrowsePage> createState() => _BrowsePageState();
}

class _BrowsePageState extends State<BrowsePage> {
  VideoSource? _loadedSource;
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
  String? _homeTagFilter;
  bool _crossSourceMode = false;
  List<AggregatedSearchHit> _crossSourceItems = const [];
  bool _crossSourceLoading = false;
  String? _crossSourceError;
  int _crossSourceSeq = 0;

  @override
  void initState() {
    super.initState();
    widget.sourceRepository.addListener(_onDependencyChanged);
    widget.settingsController.addListener(_onDependencyChanged);
    widget.refreshSignal?.addListener(_onExternalRefresh);
    _syncWithActiveSource();
  }

  @override
  void dispose() {
    widget.sourceRepository.removeListener(_onDependencyChanged);
    widget.settingsController.removeListener(_onDependencyChanged);
    widget.refreshSignal?.removeListener(_onExternalRefresh);
    super.dispose();
  }

  void _onDependencyChanged() {
    _syncWithActiveSource();
  }

  void _onExternalRefresh() {
    if (_crossSourceMode) {
      unawaited(_loadCrossSourceLatest(forceRefresh: true));
      return;
    }
    final active = _activeSource;
    if (active == null) return;
    _loadPage(source: active, page: 1, append: false, forceRefresh: true);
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
    final lanRevoked = _loadedAllowLan == true && !allowLan;
    final validTags = widget.sourceRepository.allTags;
    final validSources = <String, VideoSource>{
      for (final s in widget.sourceRepository.sources) s.id: s,
    };

    var crossDirty = false;
    var reloadCrossAfterLanRevoked = false;
    if (_homeTagFilter != null && !validTags.contains(_homeTagFilter)) {
      _homeTagFilter = null;
      crossDirty = true;
    }
    if (lanRevoked && (_crossSourceMode || _crossSourceItems.isNotEmpty)) {
      _crossSourceSeq += 1;
      _crossSourceItems = const [];
      _crossSourceLoading = false;
      _crossSourceError = null;
      crossDirty = true;
      if (_crossSourceMode && active != null) {
        reloadCrossAfterLanRevoked = true;
      }
    } else if (_crossSourceItems.isNotEmpty) {
      final cleaned = <AggregatedSearchHit>[];
      var hitListChanged = false;
      for (final group in _crossSourceItems) {
        final kept = group.hits
            .where((h) => validSources[h.source.id]?.url == h.source.url)
            .toList();
        if (kept.length != group.hits.length) {
          hitListChanged = true;
        }
        if (kept.isNotEmpty) {
          final primary = kept.first;
          final pic = kept
              .map((h) => h.summary.pic)
              .firstWhere((p) => p.trim().isNotEmpty, orElse: () => '');
          final remarks = kept
              .map((h) => h.summary.remarks)
              .firstWhere((r) => r.trim().isNotEmpty, orElse: () => '');
          cleaned.add(
            AggregatedSearchHit(
              titleKey: group.titleKey,
              displayName: primary.summary.name,
              pic: pic,
              remarks: remarks,
              typeName: primary.summary.typeName,
              hits: List<SearchSourceHit>.unmodifiable(kept),
              score: group.score,
            ),
          );
        }
      }
      if (hitListChanged || cleaned.length != _crossSourceItems.length) {
        _crossSourceItems = cleaned;
        crossDirty = true;
      }
    }

    if (active == null) {
      if (_loadedSource != null ||
          _items.isNotEmpty ||
          _crossSourceItems.isNotEmpty ||
          _homeTagFilter != null ||
          crossDirty) {
        _requestSeq += 1;
        _crossSourceSeq += 1;
        setState(() {
          _loadedSource = null;
          _loadedAllowLan = allowLan;
          _selectedTypeId = null;
          _categories = const [];
          _items = const [];
          _page = 1;
          _pageCount = 1;
          _errorMessage = null;
          _loading = false;
          _loadingMore = false;
          _homeTagFilter = null;
          _crossSourceItems = const [];
          _crossSourceLoading = false;
          _crossSourceError = null;
        });
      }
      return;
    }

    if (active.id != _loadedSource?.id ||
        active.url != _loadedSource?.url ||
        allowLan != _loadedAllowLan) {
      _loadedSource = active;
      _loadedAllowLan = allowLan;
      _selectedTypeId = null;
      _categories = const [];
      _items = const [];
      _loadPage(source: active, page: 1, append: false, forceRefresh: false);
      if (reloadCrossAfterLanRevoked) {
        unawaited(_loadCrossSourceLatest(forceRefresh: true));
      }
    } else if (reloadCrossAfterLanRevoked) {
      unawaited(_loadCrossSourceLatest(forceRefresh: true));
    } else if (crossDirty && mounted) {
      setState(() {});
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
        allowLanProvider: () => widget.settingsController.allowLanSources,
        forceRefresh: forceRefresh,
      );
      if (!mounted ||
          requestSeq != _requestSeq ||
          _activeSource?.id != source.id ||
          _activeSource?.url != source.url ||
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
          _activeSource?.url != source.url ||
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
    final current = widget.sourceRepository.findById(source.id);
    if (current == null || current.url != source.url) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('视频源「${source.name}」已删除或已变更，无法打开详情。')),
      );
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => VodDetailPage(
          source: current,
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

  Future<void> _toggleFeaturedFavorite(
    VideoSource source,
    VodSummary item,
  ) async {
    final added = await widget.favoritesRepository.toggle(
      FavoriteEntry(
        sourceId: source.id,
        sourceName: source.name,
        vodId: item.id,
        vodName: item.name,
        pic: item.pic,
        typeId: item.typeId,
        typeName: item.typeName,
        remarks: item.remarks,
        addedAt: DateTime.now(),
      ),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(added ? '已加入收藏夹' : '已取消收藏'),
        duration: const Duration(milliseconds: 1300),
      ),
    );
  }

  Future<void> _loadCrossSourceLatest({bool forceRefresh = false}) async {
    final sources = _homeTagFilter == null
        ? widget.sourceRepository.sources
        : widget.sourceRepository.sourcesWithTag(_homeTagFilter);
    final requestSeq = ++_crossSourceSeq;
    if (sources.isEmpty) {
      setState(() {
        _crossSourceMode = true;
        _crossSourceItems = const [];
        _crossSourceLoading = false;
        _crossSourceError = null;
      });
      return;
    }
    setState(() {
      _crossSourceMode = true;
      _crossSourceLoading = true;
      _crossSourceError = null;
    });
    final hits = <SearchSourceHit>[];
    var failedCount = 0;
    var cursor = 0;
    const timeout = Duration(seconds: 10);
    Future<void> worker() async {
      while (true) {
        final idx = cursor;
        if (idx >= sources.length) return;
        cursor += 1;
        final source = sources[idx];
        try {
          final page = await widget.vodService
              .fetchPage(
                source,
                page: 1,
                allowLan: widget.settingsController.allowLanSources,
                allowLanProvider: () =>
                    widget.settingsController.allowLanSources,
                forceRefresh: forceRefresh,
                timeout: timeout,
              )
              .timeout(timeout);
          if (requestSeq != _crossSourceSeq) return;
          final liveSource = widget.sourceRepository.findById(source.id);
          if (liveSource == null || liveSource.url != source.url) {
            continue;
          }
          for (final item in page.items.take(8)) {
            hits.add(
              SearchSourceHit(
                source: liveSource,
                summary: item,
                lineCount: AggregateSearchService.countPlayLines(item.playFrom),
              ),
            );
          }
        } catch (_) {
          failedCount += 1;
        }
      }
    }

    await Future.wait([
      for (var i = 0; i < 4 && i < sources.length; i++) worker(),
    ]);
    if (!mounted || requestSeq != _crossSourceSeq) return;
    // 全部并发请求汇总写回前再次按当前最新源列表过滤，防 A 先返回后被删、B 稍后返回又把 A 写回（P1-F）。
    final validSources = <String, VideoSource>{
      for (final s in widget.sourceRepository.sources) s.id: s,
    };
    final liveHits = hits
        .where((h) => validSources[h.source.id]?.url == h.source.url)
        .toList();
    setState(() {
      _crossSourceItems = AggregateSearchService.aggregateHits(
        liveHits,
        keyword: '',
      );
      _crossSourceLoading = false;
      if (liveHits.isEmpty && failedCount == sources.length) {
        _crossSourceError = '跨源最新内容加载失败，请检查网络或视频源配置。';
      }
    });
  }

  Widget _buildHomeExploreBar(ThemeData theme, ColorScheme colorScheme) {
    final tags = widget.sourceRepository.allTags;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              ActionChip(
                avatar: const Icon(Icons.hub_outlined, size: 16),
                label: Text(_crossSourceMode ? '返回当前源' : '跨源最新'),
                onPressed: () {
                  if (_crossSourceMode) {
                    _crossSourceSeq += 1;
                    setState(() {
                      _crossSourceMode = false;
                      _crossSourceItems = const [];
                      _crossSourceLoading = false;
                    });
                    return;
                  }
                  unawaited(_loadCrossSourceLatest());
                },
              ),
              if (tags.isNotEmpty)
                FilterChip(
                  label: const Text('全部标签'),
                  selected: _homeTagFilter == null,
                  onSelected: (_) {
                    setState(() => _homeTagFilter = null);
                    if (_crossSourceMode) {
                      unawaited(_loadCrossSourceLatest());
                    }
                  },
                ),
              for (final tag in tags)
                FilterChip(
                  label: Text(tag),
                  selected: _homeTagFilter == tag,
                  onSelected: (_) {
                    final nextTag = _homeTagFilter == tag ? null : tag;
                    setState(() => _homeTagFilter = nextTag);
                    if (_crossSourceMode) {
                      unawaited(_loadCrossSourceLatest());
                    } else if (nextTag != null) {
                      final matched =
                          widget.sourceRepository.sourcesWithTag(nextTag);
                      if (matched.isNotEmpty) {
                        widget.settingsController
                            .setActiveSourceId(matched.first.id);
                      }
                    }
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildHeroShowcase(
    BuildContext context,
    VideoSource active,
    VodSummary featured,
    bool allowLan,
    bool isWide,
  ) {
    final theme = Theme.of(context);
    final isFav =
        widget.favoritesRepository.isFavorite(active.id, featured.id);

    return Container(
      height: isWide ? 248 : 204,
      margin: const EdgeInsets.only(bottom: 18),
      decoration: BoxDecoration(
        color: const Color(0xFF0A111D),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: theme.brightness == Brightness.dark
              ? AppTheme.darkBorder
              : const Color(0xFF233044),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (featured.pic.isNotEmpty)
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              width: isWide ? 420 : 220,
              child: SafeCoverImage(
                url: featured.pic,
                allowLan: allowLan,
                allowLanProvider: () =>
                    widget.settingsController.allowLanSources,
                fit: BoxFit.cover,
                decodeWidth: 640,
                fallback: const SizedBox.shrink(),
              ),
            ),
          // 左侧深色梯度遮罩：不依赖 BackdropFilter，零显存开销且保证文字高对比度。
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                stops: [0.0, 0.56, 0.85, 1.0],
                colors: [
                  Color(0xFF050A14),
                  Color(0xF008101E),
                  Color(0x990A1324),
                  Color(0x330A1324),
                ],
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.all(isWide ? 26 : 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.primeCyan.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: AppTheme.primeCyan.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Text(
                        active.name,
                        style: const TextStyle(
                          color: Color(0xFF9DEAFF),
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (featured.typeName.isNotEmpty)
                      Text(
                        featured.typeName,
                        style: const TextStyle(
                          color: Color(0xFFB3C0D4),
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    if (featured.remarks.isNotEmpty)
                      Text(
                        '· ${featured.remarks}',
                        style: const TextStyle(
                          color: Color(0xFFB3C0D4),
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: isWide ? 560 : 280),
                  child: Text(
                    featured.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: (isWide
                            ? theme.textTheme.headlineSmall
                            : theme.textTheme.titleLarge)
                        ?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                      height: 1.2,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: const Color(0xFF00050D),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 11,
                        ),
                      ),
                      onPressed: () => _openDetail(active, featured),
                      icon: const Icon(Icons.play_arrow_rounded, size: 22),
                      label: const Text('立即观看'),
                    ),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        backgroundColor: Colors.white.withValues(alpha: 0.08),
                        side: BorderSide(
                          color: Colors.white.withValues(alpha: 0.28),
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 11,
                        ),
                      ),
                      onPressed: () =>
                          _toggleFeaturedFavorite(active, featured),
                      icon: Icon(
                        isFav ? Icons.check_rounded : Icons.add_rounded,
                        size: 18,
                      ),
                      label: Text(isFav ? '已收藏' : '加入收藏'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildContinueWatchingStrip(
    ThemeData theme,
    ColorScheme colorScheme,
    bool allowLan,
  ) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.historyRepository,
        widget.sourceRepository,
      ]),
      builder: (context, _) {
        final recent = widget.historyRepository.items
            .where((entry) =>
                widget.sourceRepository.findById(entry.sourceId) != null)
            .take(8)
            .toList();
        if (recent.isEmpty) {
          return const SizedBox.shrink();
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  '继续观看',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: widget.onOpenHistory,
                  child: const Text('全部历史'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            SizedBox(
              height: 84,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: recent.length,
                separatorBuilder: (_, _) => const SizedBox(width: 12),
                itemBuilder: (context, index) {
                  final entry = recent[index];
                  return _ContinueCard(
                    entry: entry,
                    allowLan: allowLan,
                    allowLanProvider: () =>
                        widget.settingsController.allowLanSources,
                    onTap: () => _resumeFromHistory(entry),
                  );
                },
              ),
            ),
            const SizedBox(height: 18),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final active = _activeSource;
    final allowLan = widget.settingsController.allowLanSources;

    if (active == null) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final minHeight =
              (constraints.maxHeight - 48).clamp(0.0, double.infinity);
          return SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: minHeight),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 540),
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(30),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 60,
                            height: 60,
                            decoration: BoxDecoration(
                              color:
                                  colorScheme.primary.withValues(alpha: 0.14),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              Icons.video_library_outlined,
                              size: 32,
                              color: colorScheme.primary,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Text(
                            '还没有配置视频源',
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '${widget.settingsController.displayAppName} 不内置任何视频源或媒体内容。'
                            '你可以直接添加单个标准 JSON 接口，或一键批量导入 MoonTV / TVBox 标准订阅清单。',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                              height: 1.6,
                            ),
                          ),
                          const SizedBox(height: 22),
                          Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 12,
                            runSpacing: 10,
                            children: [
                              FilledButton.icon(
                                onPressed: widget.onOpenBatchImport,
                                icon: const Icon(Icons.playlist_add_rounded),
                                label: const Text('批量导入订阅清单'),
                              ),
                              OutlinedButton.icon(
                                onPressed: widget.onOpenSources,
                                icon: const Icon(Icons.add_link_rounded),
                                label: const Text('添加单个 JSON 源'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 720;
        final hPad = isWide ? 24.0 : 14.0;
        final showHero = !_crossSourceMode &&
            !_loading &&
            _errorMessage == null &&
            _selectedTypeId == null &&
            _items.isNotEmpty;

        return CustomScrollView(
          primary: false,
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(hPad, 16, hPad, 0),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (showHero)
                      ListenableBuilder(
                        listenable: widget.favoritesRepository,
                        builder: (context, _) => _buildHeroShowcase(
                          context,
                          active,
                          _items.first,
                          allowLan,
                          isWide,
                        ),
                      ),
                    _buildContinueWatchingStrip(theme, colorScheme, allowLan),
                    _buildHomeExploreBar(theme, colorScheme),
                    if (_crossSourceMode)
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              _homeTagFilter == null
                                  ? '跨源最新'
                                  : '跨源最新 · $_homeTagFilter',
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: '刷新跨源最新',
                            onPressed: _crossSourceLoading
                                ? null
                                : () => unawaited(
                                      _loadCrossSourceLatest(
                                        forceRefresh: true,
                                      ),
                                    ),
                            icon: const Icon(Icons.refresh_rounded),
                          ),
                        ],
                      )
                    else
                      Row(
                        children: [
                          Expanded(
                            child: _categories.isNotEmpty
                                ? SizedBox(
                                    height: 38,
                                    child: ListView(
                                      scrollDirection: Axis.horizontal,
                                      children: [
                                        ChoiceChip(
                                          label: const Text('全部'),
                                          selected: _selectedTypeId == null,
                                          onSelected: (_) {
                                            setState(
                                              () => _selectedTypeId = null,
                                            );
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
                                              setState(
                                                () => _selectedTypeId = cat.id,
                                              );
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
                                  )
                                : Text(
                                    active.name,
                                    style:
                                        theme.textTheme.titleMedium?.copyWith(
                                      fontWeight: FontWeight.w800,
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
                    const SizedBox(height: 14),
                  ],
                ),
              ),
            ),
            if (_crossSourceMode)
              _crossSourceLoading
                  ? const SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(child: CircularProgressIndicator()),
                    )
                  : _crossSourceError != null && _crossSourceItems.isEmpty
                      ? SliverFillRemaining(
                          hasScrollBody: false,
                          child: Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _crossSourceError!,
                                  style: TextStyle(color: colorScheme.error),
                                  textAlign: TextAlign.center,
                                ),
                                const SizedBox(height: 10),
                                OutlinedButton(
                                  onPressed: () => unawaited(
                                    _loadCrossSourceLatest(forceRefresh: true),
                                  ),
                                  child: const Text('重试'),
                                ),
                              ],
                            ),
                          ),
                        )
                      : _crossSourceItems.isEmpty
                          ? const SliverFillRemaining(
                              hasScrollBody: false,
                              child: Center(child: Text('跨源暂无最新内容')),
                            )
                      : SliverPadding(
                          padding: EdgeInsets.symmetric(horizontal: hPad),
                          sliver: SliverGrid(
                            gridDelegate:
                                const SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: 190,
                              childAspectRatio: 0.67,
                              crossAxisSpacing: 14,
                              mainAxisSpacing: 14,
                            ),
                            delegate: SliverChildBuilderDelegate(
                              (context, index) {
                                final hit = _crossSourceItems[index];
                                return VodPosterCard(
                                  item: hit.toSummary(),
                                  allowLan: allowLan,
                                  allowLanProvider: () =>
                                      widget.settingsController.allowLanSources,
                                  onTap: () => _openDetail(
                                    hit.primary.source,
                                    hit.primary.summary,
                                  ),
                                );
                              },
                              childCount: _crossSourceItems.length,
                            ),
                          ),
                        )
            else if (_loading)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_errorMessage != null)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 460),
                    child: Padding(
                      padding: const EdgeInsets.all(24),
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
                          const SizedBox(height: 14),
                          FilledButton.icon(
                            onPressed: () => _loadPage(
                              source: active,
                              page: 1,
                              append: false,
                              forceRefresh: true,
                            ),
                            icon: const Icon(Icons.refresh_rounded),
                            label: const Text('重试加载'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              )
            else if (_items.isEmpty)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: Text('当前分类暂无内容')),
              )
            else ...[
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: hPad),
                sliver: SliverGrid(
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 190,
                    childAspectRatio: 0.67,
                    crossAxisSpacing: 14,
                    mainAxisSpacing: 14,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final item = _items[index];
                      return VodPosterCard(
                        item: item,
                        allowLan: allowLan,
                        allowLanProvider: () =>
                            widget.settingsController.allowLanSources,
                        onTap: () => _openDetail(active, item),
                      );
                    },
                    childCount: _items.length,
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 22),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        '第 $_page / $_pageCount 页',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                      if (_page < _pageCount) ...[
                        const SizedBox(width: 14),
                        OutlinedButton(
                          onPressed: _loadingMore
                              ? null
                              : () => _loadPage(
                                    source: active,
                                    page: _page + 1,
                                    append: true,
                                    forceRefresh: false,
                                  ),
                          child: Text(_loadingMore ? '加载中…' : '加载更多'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

class _ContinueCard extends StatelessWidget {
  const _ContinueCard({
    required this.entry,
    required this.allowLan,
    required this.onTap,
    this.allowLanProvider,
  });

  final WatchHistoryEntry entry;
  final bool allowLan;
  final bool Function()? allowLanProvider;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final sub = entry.positionMs > 0
        ? '${entry.episodeTitle} · ${formatPlaybackDuration(entry.position)}'
        : entry.episodeTitle;

    return SizedBox(
      width: 248,
      child: Card(
        clipBehavior: Clip.antiAlias,
        margin: EdgeInsets.zero,
        child: InkWell(
          onTap: onTap,
          child: Row(
            children: [
              SizedBox(
                width: 62,
                height: 84,
                child: SafeCoverImage(
                  url: entry.pic,
                  allowLan: allowLan,
                  allowLanProvider: allowLanProvider,
                  fit: BoxFit.cover,
                  fallback: ColoredBox(
                    color: colorScheme.surfaceContainerHigh,
                    child: Icon(
                      Icons.play_arrow_rounded,
                      color: colorScheme.primary,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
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
