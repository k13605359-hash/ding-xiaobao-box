import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/network/friendly_error.dart';
import '../../data/models/library_models.dart';
import '../../data/models/search_models.dart';
import '../../data/models/video_source.dart';
import '../../data/models/vod_models.dart';
import '../../data/parsers/category_channel_grouper.dart';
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
import '../widgets/cinema_widgets.dart';
import '../widgets/safe_cover_image.dart';
import '../widgets/vod_poster_card.dart';
import 'vod_detail_page.dart';

/// 影院级首页与分频道浏览页：
/// - 首页（BrowseChannel.home）：继续观看 + 多图轮播大图 Hero（最多 5 部）+ 跨源探索 +
///   「电影 / 剧集 / 综艺 / 动漫」分频道横滑货架 + 最新更新无限滚动大海报墙；
/// - 频道页（电影 / 剧集 / 综艺 / 动漫）：智能一级/二级分类胶囊栏 + 自动触底无限滚动大海报墙；
/// - 封面统一走 SafeCoverImage，避免使用背景模糊滤镜。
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
    this.onOpenSingleAdd,
    this.onOpenRanking,
    this.onOpenLocalMedia,
    this.onOpenWebDav,
    this.refreshSignal,
    this.activeChannel = BrowseChannel.home,
    this.onSelectChannel,
    this.showMobileChannelStrip = false,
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
  final VoidCallback? onOpenSingleAdd;
  final VoidCallback? onOpenRanking;
  final VoidCallback? onOpenLocalMedia;
  final VoidCallback? onOpenWebDav;
  final ValueNotifier<int>? refreshSignal;
  final BrowseChannel activeChannel;
  final ValueChanged<BrowseChannel>? onSelectChannel;
  final bool showMobileChannelStrip;

  @override
  State<BrowsePage> createState() => _BrowsePageState();
}

class _BrowsePageState extends State<BrowsePage> {
  final ScrollController _scrollController = ScrollController();
  final _historyScroll = ScrollController();

  void _moveHistory(double direction) {
    if (!_historyScroll.hasClients) return;
    final position = _historyScroll.position;
    final target = (position.pixels + direction * 298).clamp(
      0.0,
      position.maxScrollExtent,
    );
    _historyScroll.animateTo(
      target,
      duration: AppTheme.transition,
      curve: AppTheme.curve,
    );
  }

  VideoSource? _loadedSource;
  bool? _loadedAllowLan;
  Set<String> _loadedHiddenShelves = const {};
  String? _selectedTypeId;
  int _requestSeq = 0;

  List<VodCategory> _categories = const [];
  CategoryChannelDirectory _directory = CategoryChannelDirectory.empty;
  List<VodSummary> _items = const [];
  int _page = 1;
  int _pageCount = 1;
  bool _loading = false;
  bool _loadingMore = false;
  String? _errorMessage;
  String? _loadMoreError;

  // 首页分频道横滑货架状态（与主列表独立刷新，受 _shelfSeq 严格防并发串台）。
  Map<BrowseChannel, List<VodSummary>> _channelShelves = const {};
  bool _shelvesLoading = false;
  bool _shelvesForceRefreshing = false;
  // 强制刷新在途期间若货架可见性发生变化（如重新开启隐藏货架），须在刷新收尾后补载一次。
  bool _shelvesPendingVisibilitySync = false;
  int _shelfSeq = 0;
  String? _shelvesLoadedSourceKey;

  // 跨源最新模式状态（严格保留 P1-F / P2-E 删源与撤权安全闭环）。
  String? _homeTagFilter;
  bool _crossSourceMode = false;
  List<AggregatedSearchHit> _crossSourceItems = const [];
  bool _crossSourceLoading = false;
  String? _crossSourceError;
  int _crossSourceSeq = 0;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    widget.sourceRepository.addListener(_onDependencyChanged);
    widget.settingsController.addListener(_onDependencyChanged);
    widget.refreshSignal?.addListener(_onExternalRefresh);
    _syncWithActiveSource();
  }

  @override
  void didUpdateWidget(covariant BrowsePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeChannel != widget.activeChannel) {
      _handleChannelChanged();
    }
  }

  @override
  void dispose() {
    _shelfSeq += 1;
    _shelvesForceRefreshing = false;
    _shelvesPendingVisibilitySync = false;
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _historyScroll.dispose();
    widget.sourceRepository.removeListener(_onDependencyChanged);
    widget.settingsController.removeListener(_onDependencyChanged);
    widget.refreshSignal?.removeListener(_onExternalRefresh);
    super.dispose();
  }

  void _handleChannelChanged() {
    final active = _activeSource;
    _crossSourceSeq += 1;
    setState(() {
      _crossSourceMode = false;
      _crossSourceItems = const [];
      _crossSourceLoading = false;
      _crossSourceError = null;
      _selectedTypeId = null;
      _loadMoreError = null;
    });
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    if (active == null) return;
    _loadCurrentChannel(
      source: active,
      page: 1,
      append: false,
      forceRefresh: false,
    );
  }

  void _onScroll() {
    if (_crossSourceMode || _loading || _loadingMore || _errorMessage != null) {
      return;
    }
    if (_page >= _pageCount || _loadMoreError != null) {
      return;
    }
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.maxScrollExtent <= 0) return;
    if (pos.extentAfter <= 680) {
      final active = _activeSource;
      if (active != null) {
        unawaited(
          _loadCurrentChannel(
            source: active,
            page: _page + 1,
            append: true,
            forceRefresh: false,
          ),
        );
      }
    }
  }

  void _scheduleViewportFillCheck() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _crossSourceMode ||
          _loading ||
          _loadingMore ||
          _errorMessage != null ||
          _loadMoreError != null) {
        return;
      }
      if (_page >= _pageCount || !_scrollController.hasClients) return;
      // 桌面宽屏首屏（尤其每页仅 20 部时）若一屏尚未滚满，自动无缝补拉下一页，减少手动翻页。
      if (_page == 1 &&
          _items.length <= 24 &&
          _scrollController.position.extentAfter <= 320) {
        final active = _activeSource;
        if (active != null) {
          unawaited(
            _loadCurrentChannel(
              source: active,
              page: _page + 1,
              append: true,
              forceRefresh: false,
            ),
          );
        }
      }
    });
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
    _shelvesLoadedSourceKey = null;
    _loadCurrentChannel(
      source: active,
      page: 1,
      append: false,
      forceRefresh: true,
    );
  }

  VideoSource? get _activeSource {
    final sources = widget.sourceRepository.sources;
    if (sources.isEmpty) {
      return null;
    }
    return widget.sourceRepository.findById(
          widget.settingsController.activeSourceId,
        ) ??
        sources.first;
  }

  String _sourceCacheKey(VideoSource source, bool allowLan) =>
      '${source.id}|${source.url}|$allowLan';

  void _syncWithActiveSource() {
    final active = _activeSource;
    final allowLan = widget.settingsController.allowLanSources;
    final hiddenShelves = widget.settingsController.hiddenHomeShelves;
    final shelvesVisibilityChanged =
        hiddenShelves.length != _loadedHiddenShelves.length ||
        !hiddenShelves.every(_loadedHiddenShelves.contains);
    if (shelvesVisibilityChanged) {
      _loadedHiddenShelves = Set<String>.unmodifiable(hiddenShelves);
    }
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
          _channelShelves.isNotEmpty ||
          _homeTagFilter != null ||
          _loading ||
          _loadingMore ||
          _shelvesLoading ||
          crossDirty) {
        _requestSeq += 1;
        _shelfSeq += 1;
        _crossSourceSeq += 1;
        setState(() {
          _loadedSource = null;
          _loadedAllowLan = allowLan;
          _selectedTypeId = null;
          _categories = const [];
          _directory = CategoryChannelDirectory.empty;
          _items = const [];
          _page = 1;
          _pageCount = 1;
          _errorMessage = null;
          _loadMoreError = null;
          _loading = false;
          _loadingMore = false;
          _channelShelves = const {};
          _shelvesLoading = false;
          _shelvesForceRefreshing = false;
          _shelvesPendingVisibilitySync = false;
          _shelvesLoadedSourceKey = null;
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
      _directory = CategoryChannelDirectory.empty;
      _items = const [];
      _channelShelves = const {};
      _shelvesLoadedSourceKey = null;
      _loadMoreError = null;
      _shelfSeq += 1;
      _shelvesLoading = false;
      _shelvesForceRefreshing = false;
      _shelvesPendingVisibilitySync = false;
      _loadCurrentChannel(
        source: active,
        page: 1,
        append: false,
        forceRefresh: false,
      );
      if (reloadCrossAfterLanRevoked) {
        unawaited(_loadCrossSourceLatest(forceRefresh: true));
      }
    } else if (reloadCrossAfterLanRevoked) {
      unawaited(_loadCrossSourceLatest(forceRefresh: true));
    } else if ((crossDirty || shelvesVisibilityChanged) && mounted) {
      setState(() {});
      if (shelvesVisibilityChanged &&
          widget.activeChannel == BrowseChannel.home &&
          _directory.hasStructuredChannels) {
        _maybeLoadHomeShelves(active, _directory, forceRefresh: false);
      }
    }
  }

  List<VodSummary> _mergeUniqueItems(
    List<VodSummary> base,
    List<VodSummary> incoming,
  ) {
    final seen = <String>{for (final item in base) item.id};
    final out = <VodSummary>[...base];
    for (final item in incoming) {
      if (seen.add(item.id)) {
        out.add(item);
      }
    }
    return out;
  }

  Future<void> _loadCurrentChannel({
    required VideoSource source,
    required int page,
    required bool append,
    required bool forceRefresh,
  }) async {
    final requestSeq = ++_requestSeq;
    final requestChannel = widget.activeChannel;
    final requestTypeId = _selectedTypeId;

    setState(() {
      if (append) {
        _loadingMore = true;
        _loadMoreError = null;
      } else {
        _loading = true;
        _loadingMore = false;
        _errorMessage = null;
        _loadMoreError = null;
      }
    });

    try {
      // 若在频道页切入时分类目录尚未拉取（例如冷启动后用户立刻点电影），先拉一次首页获取完整分类树。
      if (requestChannel != BrowseChannel.home && _categories.isEmpty) {
        final bootstrap = await widget.vodService.fetchPage(
          source,
          page: 1,
          allowLan: widget.settingsController.allowLanSources,
          allowLanProvider: () => widget.settingsController.allowLanSources,
          forceRefresh: forceRefresh,
        );
        if (!mounted ||
            requestSeq != _requestSeq ||
            _activeSource?.id != source.id ||
            _activeSource?.url != source.url ||
            widget.activeChannel != requestChannel) {
          return;
        }
        if (bootstrap.categories.isNotEmpty) {
          _categories = bootstrap.categories;
          _directory = CategoryChannelGrouper.group(_categories);
        }
      }

      // 情况 A：首页或已明确选中某个具体二级分类 -> 单接口直接分页（带无限滚动）。
      final group = requestChannel == BrowseChannel.home
          ? null
          : _directory.groupFor(requestChannel);

      if (requestChannel == BrowseChannel.home || requestTypeId != null) {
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
            widget.activeChannel != requestChannel ||
            _selectedTypeId != requestTypeId) {
          return;
        }

        final nextCategories = result.categories.isNotEmpty
            ? result.categories
            : _categories;
        final nextDirectory = result.categories.isNotEmpty
            ? CategoryChannelGrouper.group(nextCategories)
            : _directory;

        setState(() {
          _categories = nextCategories;
          _directory = nextDirectory;
          final incoming =
              (requestChannel == BrowseChannel.home &&
                  requestTypeId == null &&
                  !append)
              ? CategoryChannelGrouper.sortWithChinesePreference(result.items)
              : result.items;
          _items = append ? _mergeUniqueItems(_items, incoming) : incoming;
          _page = result.page;
          _pageCount = result.pageCount;
          _loading = false;
          _loadingMore = false;
          _errorMessage = null;
          _loadMoreError = null;
        });

        if (requestChannel == BrowseChannel.home &&
            requestTypeId == null &&
            nextDirectory.hasStructuredChannels) {
          _maybeLoadHomeShelves(
            source,
            nextDirectory,
            forceRefresh: forceRefresh,
          );
        }
        _scheduleViewportFillCheck();
        return;
      }

      // 情况 B：频道页「全部<频道>」视图 -> 并行拉取该频道代表子分类（最多 3 个）汇总去重按时间排序。
      if (group == null || group.isEmpty) {
        setState(() {
          _items = const [];
          _page = 1;
          _pageCount = 1;
          _loading = false;
          _loadingMore = false;
          _errorMessage = null;
          _loadMoreError = null;
        });
        return;
      }

      final targets = group.representativeCategories(limit: 3);
      final results = <VodPageResult>[];
      Object? firstError;

      await Future.wait([
        for (final cat in targets)
          () async {
            try {
              final r = await widget.vodService.fetchPage(
                source,
                typeId: cat.id,
                page: page,
                allowLan: widget.settingsController.allowLanSources,
                allowLanProvider: () =>
                    widget.settingsController.allowLanSources,
                forceRefresh: forceRefresh,
              );
              results.add(r);
            } catch (e) {
              firstError ??= e;
            }
          }(),
      ]);

      if (!mounted ||
          requestSeq != _requestSeq ||
          _activeSource?.id != source.id ||
          _activeSource?.url != source.url ||
          widget.activeChannel != requestChannel ||
          _selectedTypeId != requestTypeId) {
        return;
      }

      if (results.isEmpty && firstError != null) {
        throw firstError!;
      }

      final mergedBatch = <VodSummary>[];
      final seenBatch = <String>{};
      var maxPageCount = 1;
      for (final r in results) {
        if (r.pageCount > maxPageCount) maxPageCount = r.pageCount;
        for (final item in r.items) {
          if (seenBatch.add(item.id)) {
            mergedBatch.add(item);
          }
        }
      }
      mergedBatch.sort((a, b) => b.time.compareTo(a.time));

      setState(() {
        _items = append ? _mergeUniqueItems(_items, mergedBatch) : mergedBatch;
        _page = page;
        _pageCount = maxPageCount;
        _loading = false;
        _loadingMore = false;
        _errorMessage = null;
        _loadMoreError = null;
      });
      _scheduleViewportFillCheck();
    } catch (e) {
      if (!mounted ||
          requestSeq != _requestSeq ||
          _activeSource?.id != source.id ||
          _activeSource?.url != source.url ||
          widget.activeChannel != requestChannel ||
          _selectedTypeId != requestTypeId) {
        return;
      }
      setState(() {
        _loading = false;
        _loadingMore = false;
        if (append) {
          _loadMoreError = FriendlyErrorFormatter.format(e);
        } else {
          _errorMessage = FriendlyErrorFormatter.format(e);
        }
      });
    }
  }

  void _maybeLoadHomeShelves(
    VideoSource source,
    CategoryChannelDirectory directory, {
    required bool forceRefresh,
  }) {
    // 已完整缓存不代表进行中的强制刷新已完成；关闭底栏等普通调用不得误杀该代次，
    // 但必须记住「刷新期间货架可见性发生了变化」，由刷新收尾后补载一次。
    if (!forceRefresh && _shelvesForceRefreshing) {
      _shelvesPendingVisibilitySync = true;
      return;
    }
    final visibleShelves = directory.availableShelves
        .where(
          (g) => !widget.settingsController.isHomeShelfHidden(g.channel.name),
        )
        .toList();
    if (visibleShelves.isEmpty) {
      if (_shelvesLoading) {
        _shelfSeq += 1;
        setState(() => _shelvesLoading = false);
      }
      _shelvesForceRefreshing = false;
      _shelvesPendingVisibilitySync = false;
      return;
    }

    final cacheKey = _sourceCacheKey(
      source,
      widget.settingsController.allowLanSources,
    );
    final allVisibleLoaded =
        _shelvesLoadedSourceKey == cacheKey &&
        visibleShelves.every((g) => _channelShelves.containsKey(g.channel));
    if (!forceRefresh && allVisibleLoaded) {
      if (_shelvesLoading) {
        _shelfSeq += 1;
        setState(() => _shelvesLoading = false);
      }
      _shelvesForceRefreshing = false;
      _shelvesPendingVisibilitySync = false;
      return;
    }

    final toFetch = forceRefresh || _shelvesLoadedSourceKey != cacheKey
        ? visibleShelves
        : visibleShelves
              .where((g) => !_channelShelves.containsKey(g.channel))
              .toList();
    if (toFetch.isEmpty) {
      if (_shelvesLoading) {
        _shelfSeq += 1;
        setState(() => _shelvesLoading = false);
      }
      _shelvesForceRefreshing = false;
      _shelvesPendingVisibilitySync = false;
      return;
    }

    final shelfSeq = ++_shelfSeq;
    if (forceRefresh) _shelvesForceRefreshing = true;
    final prevShelves = _shelvesLoadedSourceKey == cacheKey && !forceRefresh
        ? Map<BrowseChannel, List<VodSummary>>.from(_channelShelves)
        : <BrowseChannel, List<VodSummary>>{};
    _shelvesLoadedSourceKey = cacheKey;
    setState(() => _shelvesLoading = true);

    unawaited(() async {
      try {
        final fetched = <BrowseChannel, List<VodSummary>>{...prevShelves};
        await Future.wait([
          for (final group in toFetch)
            () async {
              final primaryCat = group.subCategories.first;
              try {
                final res = await widget.vodService
                    .fetchPage(
                      source,
                      typeId: primaryCat.id,
                      page: 1,
                      allowLan: widget.settingsController.allowLanSources,
                      allowLanProvider: () =>
                          widget.settingsController.allowLanSources,
                      forceRefresh: forceRefresh,
                      timeout: const Duration(seconds: 10),
                    )
                    .timeout(const Duration(seconds: 10));
                if (shelfSeq != _shelfSeq) return;
                final live = widget.sourceRepository.findById(source.id);
                if (live == null || live.url != source.url) return;
                if (res.items.isNotEmpty) {
                  fetched[group.channel] = res.items.take(14).toList();
                }
              } catch (_) {
                // 单个频道货架失败静默跳过，绝不阻断首页主列表与其它货架。
              }
            }(),
        ]);

        if (!mounted || shelfSeq != _shelfSeq) return;
        final live = widget.sourceRepository.findById(source.id);
        if (live == null || live.url != source.url) {
          if (_shelvesLoading) {
            setState(() => _shelvesLoading = false);
          }
          return;
        }
        setState(() {
          _channelShelves = Map<BrowseChannel, List<VodSummary>>.unmodifiable(
            fetched,
          );
          _shelvesLoading = false;
        });
      } finally {
        if (mounted && forceRefresh && shelfSeq == _shelfSeq) {
          _shelvesForceRefreshing = false;
          // 强制刷新在途期间货架可见性发生过变化：补载一次新开启的货架。
          if (_shelvesPendingVisibilitySync) {
            _shelvesPendingVisibilitySync = false;
            final latestActive = _activeSource;
            if (mounted &&
                latestActive != null &&
                _directory.hasStructuredChannels) {
              _maybeLoadHomeShelves(
                latestActive,
                _directory,
                forceRefresh: false,
              );
            }
          }
        }
      }
    }());
  }

  Future<void> _openShelfVisibilitySheet(VideoSource active) async {
    final shelves = _directory.availableShelves;
    if (shelves.isEmpty) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetCtx) => SafeArea(
        child: ListenableBuilder(
          listenable: widget.settingsController,
          builder: (context, _) {
            final hiddenCount = shelves
                .where(
                  (g) => widget.settingsController.isHomeShelfHidden(
                    g.channel.name,
                  ),
                )
                .length;
            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: SectionHeading(
                          Icons.view_agenda_outlined,
                          '首页频道货架',
                        ),
                      ),
                      if (hiddenCount > 0)
                        TextButton(
                          onPressed: () => unawaited(
                            widget.settingsController.setHiddenHomeShelves(
                              const [],
                            ),
                          ),
                          child: const Text('全部显示'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '关闭不常看的频道货架，可让首页更清爽（仍可从侧栏或顶栏进入对应频道）。',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final group in shelves)
                    SwitchListTile(
                      key: ValueKey('shelf_toggle_${group.channel.name}'),
                      secondary: Icon(_channelIcon(group.channel)),
                      title: Text(group.channel.shelfTitle),
                      value: !widget.settingsController.isHomeShelfHidden(
                        group.channel.name,
                      ),
                      onChanged: (shown) => unawaited(
                        widget.settingsController.setHomeShelfHidden(
                          group.channel.name,
                          !shown,
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
    if (!mounted) return;
    final latestActive = _activeSource;
    if (latestActive != null && _directory.hasStructuredChannels) {
      _maybeLoadHomeShelves(latestActive, _directory, forceRefresh: false);
    } else if (_shelvesLoading && !_shelvesForceRefreshing) {
      _shelfSeq += 1;
      _shelvesForceRefreshing = false;
      _shelvesPendingVisibilitySync = false;
      setState(() => _shelvesLoading = false);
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

  List<VodSummary> _buildHeroSlides() {
    if (_items.isEmpty) return const [];
    final withCovers = _items
        .where((e) => e.pic.trim().isNotEmpty)
        .take(5)
        .toList();
    if (withCovers.isNotEmpty) return withCovers;
    return _items.take(5).toList();
  }

  Widget _buildMobileChannelStrip(ThemeData theme, ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: SizedBox(
        height: 46,
        child: ListView(
          primary: false,
          scrollDirection: Axis.horizontal,
          children: [
            ChoiceChip(
              label: const Text('推荐'),
              selected: widget.activeChannel == BrowseChannel.home,
              showCheckmark: false,
              onSelected: (_) =>
                  widget.onSelectChannel?.call(BrowseChannel.home),
            ),
            const SizedBox(width: 8),
            if (widget.onOpenRanking != null) ...[
              ChoiceChip(
                label: const Text('排行榜'),
                selected: false,
                showCheckmark: false,
                onSelected: (_) => widget.onOpenRanking?.call(),
              ),
              const SizedBox(width: 8),
            ],
            for (final ch in BrowseChannel.values.where(
              (c) => c != BrowseChannel.home,
            )) ...[
              ChoiceChip(
                label: Text(ch.label),
                selected: widget.activeChannel == ch,
                showCheckmark: false,
                onSelected: (_) => widget.onSelectChannel?.call(ch),
              ),
              const SizedBox(width: 8),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildHomeExploreBar(
    ThemeData theme,
    ColorScheme colorScheme,
    VideoSource active,
  ) {
    final tags = widget.sourceRepository.allTags;
    final availableShelves = _directory.availableShelves;
    final hiddenCount = availableShelves
        .where(
          (g) => widget.settingsController.isHomeShelfHidden(g.channel.name),
        )
        .length;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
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
          if (!_crossSourceMode && availableShelves.isNotEmpty)
            ActionChip(
              key: const ValueKey('manage_home_shelves_chip'),
              avatar: const Icon(Icons.view_agenda_outlined, size: 16),
              label: Text(hiddenCount > 0 ? '频道货架（隐 $hiddenCount）' : '频道货架'),
              onPressed: () => unawaited(_openShelfVisibilitySheet(active)),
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
                  final matched = widget.sourceRepository.sourcesWithTag(
                    nextTag,
                  );
                  if (matched.isNotEmpty) {
                    widget.settingsController.setActiveSourceId(
                      matched.first.id,
                    );
                  }
                }
              },
            ),
        ],
      ),
    );
  }

  Widget _buildContinueWatchingStrip(
    ThemeData theme,
    ColorScheme colorScheme,
    bool allowLan, {
    required double width,
  }) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.historyRepository,
        widget.sourceRepository,
      ]),
      builder: (context, _) {
        final recent = widget.historyRepository.items
            .where(
              (entry) =>
                  widget.sourceRepository.findById(entry.sourceId) != null,
            )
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
                Icon(
                  Icons.history_rounded,
                  size: 19,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 7),
                Text('继续观看', style: theme.textTheme.titleMedium),
                const Spacer(),
                if (width > 460 && recent.length * 298 - 12 > width) ...[
                  IconButton(
                    tooltip: '上一条记录',
                    onPressed: () => _moveHistory(-1),
                    icon: const Icon(Icons.chevron_left_rounded),
                  ),
                  IconButton(
                    tooltip: '下一条记录',
                    onPressed: () => _moveHistory(1),
                    icon: const Icon(Icons.chevron_right_rounded),
                  ),
                ],
                TextButton(
                  onPressed: widget.onOpenHistory,
                  child: const Text('全部历史'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            SizedBox(
              height: 100,
              child: ListView.separated(
                primary: false,
                scrollDirection: Axis.horizontal,
                controller: _historyScroll,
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
            const SizedBox(height: 20),
          ],
        );
      },
    );
  }

  IconData _channelIcon(BrowseChannel channel) => switch (channel) {
    BrowseChannel.home => Icons.local_fire_department_rounded,
    BrowseChannel.movies => Icons.movie_filter_rounded,
    BrowseChannel.series => Icons.tv_rounded,
    BrowseChannel.variety => Icons.auto_awesome_rounded,
    BrowseChannel.anime => Icons.animation_rounded,
  };

  Widget _buildChannelHeaderBar(
    ThemeData theme,
    ColorScheme colorScheme,
    VideoSource active,
  ) {
    final channel = widget.activeChannel;
    final group = _directory.groupFor(channel);
    final subs = group?.subCategories ?? const <VodCategory>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: colorScheme.primary.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                _channelIcon(channel),
                size: 20,
                color: colorScheme.primary,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${channel.label}频道', style: theme.textTheme.titleLarge),
                  Text(
                    subs.isNotEmpty
                        ? '${active.name} · 共 ${subs.length} 个细分类型'
                        : active.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: '刷新频道',
              onPressed: _loading
                  ? null
                  : () => _loadCurrentChannel(
                      source: active,
                      page: 1,
                      append: false,
                      forceRefresh: true,
                    ),
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        if (subs.isNotEmpty) ...[
          const SizedBox(height: 12),
          SizedBox(
            height: 38,
            child: ListView(
              primary: false,
              scrollDirection: Axis.horizontal,
              children: [
                if (subs.length > 1) ...[
                  ChoiceChip(
                    label: Text(channel.allChipLabel),
                    selected: _selectedTypeId == null,
                    onSelected: (_) {
                      if (_selectedTypeId == null) return;
                      setState(() => _selectedTypeId = null);
                      _loadCurrentChannel(
                        source: active,
                        page: 1,
                        append: false,
                        forceRefresh: false,
                      );
                    },
                  ),
                  const SizedBox(width: 8),
                ],
                for (final cat in subs) ...[
                  ChoiceChip(
                    label: Text(cat.name),
                    selected:
                        _selectedTypeId == cat.id ||
                        (subs.length == 1 && _selectedTypeId == null),
                    onSelected: (_) {
                      setState(() => _selectedTypeId = cat.id);
                      _loadCurrentChannel(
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
      ],
    );
  }

  Widget _buildHomeLatestHeader(
    ThemeData theme,
    ColorScheme colorScheme,
    VideoSource active,
  ) {
    final quickCategories = _directory.hasStructuredChannels
        ? _directory.otherCategories
        : _categories;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.local_fire_department_rounded,
              size: 20,
              color: colorScheme.primary,
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                _selectedTypeId == null
                    ? '最新更新 · 无限片库'
                    : _categories
                          .firstWhere(
                            (c) => c.id == _selectedTypeId,
                            orElse: () =>
                                const VodCategory(id: '', name: '分类片库'),
                          )
                          .name,
                style: theme.textTheme.titleMedium,
              ),
            ),
            IconButton(
              tooltip: '刷新当前源',
              onPressed: _loading
                  ? null
                  : () {
                      _shelvesLoadedSourceKey = null;
                      _loadCurrentChannel(
                        source: active,
                        page: 1,
                        append: false,
                        forceRefresh: true,
                      );
                    },
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        if (quickCategories.isNotEmpty) ...[
          const SizedBox(height: 8),
          SizedBox(
            height: 38,
            child: ListView(
              primary: false,
              scrollDirection: Axis.horizontal,
              children: [
                ChoiceChip(
                  label: const Text('全部最新'),
                  selected: _selectedTypeId == null,
                  onSelected: (_) {
                    setState(() => _selectedTypeId = null);
                    _loadCurrentChannel(
                      source: active,
                      page: 1,
                      append: false,
                      forceRefresh: false,
                    );
                  },
                ),
                const SizedBox(width: 8),
                for (final cat in quickCategories) ...[
                  ChoiceChip(
                    label: Text(cat.name),
                    selected: _selectedTypeId == cat.id,
                    onSelected: (_) {
                      setState(() => _selectedTypeId = cat.id);
                      _loadCurrentChannel(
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
      ],
    );
  }

  Widget _buildPaginationFooter(
    ThemeData theme,
    ColorScheme colorScheme,
    VideoSource active,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Center(
        child: _loadingMore
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    '正在无缝加载更多影片…',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              )
            : _loadMoreError != null
            ? Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.center,
                children: [
                  Text(
                    '加载下一页失败',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.error,
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _loadCurrentChannel(
                      source: active,
                      page: _page + 1,
                      append: true,
                      forceRefresh: false,
                    ),
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('重试下一页'),
                  ),
                ],
              )
            : _page < _pageCount
            ? Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.center,
                children: [
                  Text(
                    '已加载 ${_items.length} 部（第 $_page / $_pageCount 页）· 往下滚自动加载',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  OutlinedButton(
                    onPressed: () => _loadCurrentChannel(
                      source: active,
                      page: _page + 1,
                      append: true,
                      forceRefresh: false,
                    ),
                    child: const Text('加载更多'),
                  ),
                ],
              )
            : Text(
                '— 已加载全部 ${_items.length} 部影片 —',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
      ),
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
          final isWideEmpty = constraints.maxWidth >= 760;
          final minHeight = (constraints.maxHeight - 40).clamp(
            0.0,
            double.infinity,
          );

          void notifyPendingEntry(String label) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text('$label 入口已就绪，请从对应功能模块进入。')));
          }

          final localCard = _OnboardingChoiceCard(
            key: const ValueKey('onboarding_local_card'),
            icon: Icons.folder_open_rounded,
            accentColor: colorScheme.primary,
            title: '打开本地视频',
            description: '电脑或手机里已有的电影剧集，零配置选完就能直接播放。',
            actions: [
              FilledButton.tonalIcon(
                onPressed:
                    widget.onOpenLocalMedia ?? () => notifyPendingEntry('本地播放'),
                icon: const Icon(Icons.play_circle_outline_rounded, size: 18),
                label: const Text('打开本地播放'),
              ),
            ],
          );

          final sourceCard = _OnboardingChoiceCard(
            key: const ValueKey('onboarding_source_card'),
            icon: Icons.playlist_add_rounded,
            accentColor: colorScheme.primary,
            title: '导入我的视频源',
            description: '支持粘贴或选择单个 .json 文件，或一键批量导入订阅清单。',
            actions: [
              FilledButton.icon(
                onPressed: widget.onOpenBatchImport,
                icon: const Icon(Icons.playlist_add_rounded, size: 18),
                label: const Text('批量导入订阅清单'),
              ),
              OutlinedButton.icon(
                onPressed: widget.onOpenSingleAdd ?? widget.onOpenSources,
                icon: const Icon(Icons.add_link_rounded, size: 18),
                label: const Text('添加单个源'),
              ),
            ],
          );

          final webDavCard = _OnboardingChoiceCard(
            key: const ValueKey('onboarding_webdav_card'),
            icon: Icons.cloud_outlined,
            accentColor: colorScheme.tertiary,
            title: '连接家里的 NAS / 网盘',
            description: '有家庭 NAS、Alist 或标准 WebDAV 网盘？连上就能看片和同步进度。',
            actions: [
              FilledButton.tonalIcon(
                onPressed:
                    widget.onOpenWebDav ?? () => notifyPendingEntry('WebDAV'),
                icon: const Icon(Icons.dns_outlined, size: 18),
                label: const Text('连接 WebDAV'),
              ),
            ],
          );

          return SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: minHeight),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 980),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        '还没有配置视频源',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '${widget.settingsController.displayAppName} 不内置任何片源。下面 3 种方式任选一种，马上就能开始看片：',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                          height: 1.5,
                        ),
                      ),
                      const SizedBox(height: 22),
                      if (isWideEmpty)
                        IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(child: localCard),
                              const SizedBox(width: 14),
                              Expanded(child: sourceCard),
                              const SizedBox(width: 14),
                              Expanded(child: webDavCard),
                            ],
                          ),
                        )
                      else ...[
                        localCard,
                        const SizedBox(height: 12),
                        sourceCard,
                        const SizedBox(height: 12),
                        webDavCard,
                      ],
                    ],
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
        final isWide = constraints.maxWidth >= 660;
        final hPad = isWide ? 24.0 : 14.0;
        final isHome = widget.activeChannel == BrowseChannel.home;
        final heroSlides =
            isHome &&
                !_crossSourceMode &&
                !_loading &&
                _errorMessage == null &&
                _selectedTypeId == null
            ? _buildHeroSlides()
            : const <VodSummary>[];
        final shelfGroups =
            isHome &&
                !_crossSourceMode &&
                !_loading &&
                _errorMessage == null &&
                _selectedTypeId == null
            ? _directory.availableShelves
                  .where(
                    (g) => !widget.settingsController.isHomeShelfHidden(
                      g.channel.name,
                    ),
                  )
                  .toList()
            : const <CategoryChannelGroup>[];

        return CustomScrollView(
          controller: _scrollController,
          primary: false,
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(hPad, 16, hPad, 0),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (widget.showMobileChannelStrip &&
                        widget.onSelectChannel != null)
                      _buildMobileChannelStrip(theme, colorScheme),
                    if (isHome)
                      _buildContinueWatchingStrip(
                        theme,
                        colorScheme,
                        allowLan,
                        width: constraints.maxWidth - hPad * 2,
                      ),
                    if (heroSlides.isNotEmpty)
                      ListenableBuilder(
                        listenable: widget.favoritesRepository,
                        builder: (context, _) => _HeroCarousel(
                          source: active,
                          slides: heroSlides,
                          allowLan: allowLan,
                          allowLanProvider: () =>
                              widget.settingsController.allowLanSources,
                          isWide: isWide,
                          isFavorite: (vodId) => widget.favoritesRepository
                              .isFavorite(active.id, vodId),
                          onWatch: (item) => _openDetail(active, item),
                          onToggleFavorite: (item) =>
                              _toggleFeaturedFavorite(active, item),
                        ),
                      ),
                    if (isHome)
                      _buildHomeExploreBar(theme, colorScheme, active),
                    if (isHome && !_crossSourceMode && shelfGroups.isNotEmpty)
                      for (final group in shelfGroups)
                        if ((_channelShelves[group.channel] ?? const [])
                            .isNotEmpty)
                          _ChannelShelfSection(
                            group: group,
                            icon: _channelIcon(group.channel),
                            items: _channelShelves[group.channel]!,
                            allowLan: allowLan,
                            allowLanProvider: () =>
                                widget.settingsController.allowLanSources,
                            onTapItem: (item) => _openDetail(active, item),
                            onOpenChannel: widget.onSelectChannel == null
                                ? null
                                : () => widget.onSelectChannel!(group.channel),
                          ),
                    if (isHome &&
                        !_crossSourceMode &&
                        _shelvesLoading &&
                        _channelShelves.isEmpty &&
                        shelfGroups.isNotEmpty)
                      const Padding(
                        padding: EdgeInsets.only(bottom: 18),
                        child: LoadingPreview(posters: true),
                      ),
                    if (_crossSourceMode)
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              _homeTagFilter == null
                                  ? '跨源最新'
                                  : '跨源最新 · $_homeTagFilter',
                              style: theme.textTheme.titleMedium,
                            ),
                          ),
                          IconButton(
                            tooltip: '刷新跨源最新',
                            onPressed: _crossSourceLoading
                                ? null
                                : () => unawaited(
                                    _loadCrossSourceLatest(forceRefresh: true),
                                  ),
                            icon: const Icon(Icons.refresh_rounded),
                          ),
                        ],
                      )
                    else if (isHome)
                      _buildHomeLatestHeader(theme, colorScheme, active)
                    else
                      _buildChannelHeaderBar(theme, colorScheme, active),
                    const SizedBox(height: 14),
                  ],
                ),
              ),
            ),
            if (_crossSourceMode)
              _crossSourceLoading
                  ? SliverPadding(
                      padding: EdgeInsets.symmetric(horizontal: hPad),
                      sliver: const SliverToBoxAdapter(
                        child: LoadingPreview(posters: true),
                      ),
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
                      padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 24),
                      sliver: SliverGrid(
                        gridDelegate: posterGrid(
                          constraints.maxWidth - 2 * hPad,
                        ),
                        delegate: SliverChildBuilderDelegate((context, index) {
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
                        }, childCount: _crossSourceItems.length),
                      ),
                    )
            else if (_loading)
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: hPad),
                sliver: const SliverToBoxAdapter(
                  child: LoadingPreview(posters: true),
                ),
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
                            onPressed: () => _loadCurrentChannel(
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
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.movie_creation_outlined,
                        size: 40,
                        color: colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(height: 10),
                      Text(
                        isHome
                            ? '当前分类暂无内容'
                            : '当前视频源暂无「${widget.activeChannel.label}」分类内容',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                      if (!isHome && widget.onSelectChannel != null) ...[
                        const SizedBox(height: 12),
                        OutlinedButton(
                          onPressed: () =>
                              widget.onSelectChannel!(BrowseChannel.home),
                          child: const Text('返回首页'),
                        ),
                      ],
                    ],
                  ),
                ),
              )
            else ...[
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: hPad),
                sliver: SliverGrid(
                  gridDelegate: posterGrid(constraints.maxWidth - 2 * hPad),
                  delegate: SliverChildBuilderDelegate((context, index) {
                    final item = _items[index];
                    return VodPosterCard(
                      item: item,
                      allowLan: allowLan,
                      allowLanProvider: () =>
                          widget.settingsController.allowLanSources,
                      showTypeBadge: _selectedTypeId == null,
                      onTap: () => _openDetail(active, item),
                    );
                  }, childCount: _items.length),
                ),
              ),
              SliverToBoxAdapter(
                child: _buildPaginationFooter(theme, colorScheme, active),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// 顶部多图影院轮播大图（支持左右翻页、悬停暂停、圆点指示器、零高斯模糊）。
class _HeroCarousel extends StatefulWidget {
  const _HeroCarousel({
    required this.source,
    required this.slides,
    required this.allowLan,
    required this.allowLanProvider,
    required this.isWide,
    required this.isFavorite,
    required this.onWatch,
    required this.onToggleFavorite,
  });

  final VideoSource source;
  final List<VodSummary> slides;
  final bool allowLan;
  final bool Function() allowLanProvider;
  final bool isWide;
  final bool Function(String vodId) isFavorite;
  final ValueChanged<VodSummary> onWatch;
  final ValueChanged<VodSummary> onToggleFavorite;

  @override
  State<_HeroCarousel> createState() => _HeroCarouselState();
}

class _HeroCarouselState extends State<_HeroCarousel> {
  // 60 是 1～5 的公倍数，从完整周期起步，首尾切换只滑过一页。
  static const _startPage = 6000;
  final PageController _pageController = PageController(
    initialPage: _startPage,
    keepPage: false,
  );
  Timer? _autoTimer;
  int _currentIndex = 0;
  bool _hovering = false;

  @override
  void initState() {
    super.initState();
    _restartTimer();
  }

  @override
  void didUpdateWidget(covariant _HeroCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.slides.length != widget.slides.length ||
        oldWidget.source.id != widget.source.id) {
      _currentIndex = 0;
      if (_pageController.hasClients) _pageController.jumpToPage(_startPage);
      _restartTimer();
    }
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  void _restartTimer() {
    _autoTimer?.cancel();
    if (widget.slides.length <= 1) return;
    _autoTimer = Timer.periodic(const Duration(seconds: 6), (_) {
      if (!mounted || _hovering || !_pageController.hasClients) return;
      if (!TickerMode.of(context) ||
          MediaQuery.disableAnimationsOf(context) ||
          _pageController.position.isScrollingNotifier.value) {
        return;
      }
      _jumpBy(1);
    });
  }

  void _jumpBy(int delta) {
    if (widget.slides.length <= 1 || !_pageController.hasClients) return;
    _showSlide((_pageController.page?.round() ?? _startPage) + delta);
  }

  void _showSlide(int next) {
    if (MediaQuery.disableAnimationsOf(context)) {
      _pageController.jumpToPage(next);
      return;
    }
    _pageController.animateToPage(
      next,
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeInOutCubic,
    );
  }

  Widget _actions(BuildContext context, VodSummary featured, bool isFav) {
    final theme = Theme.of(context);
    // 极窄窗口和大字体下只适配文案宽度，两个操作始终等宽、热区高度保持 48 dp。
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: widget.isWide ? 312 : 292),
      child: Row(
        children: [
          Expanded(
            child: FilledButton.icon(
              style: AppButtons.watch(theme, context: context),
              onPressed: () => widget.onWatch(featured),
              icon: const Icon(Icons.play_arrow_rounded, size: 24),
              label: const FittedBox(
                fit: BoxFit.scaleDown,
                child: Text('立即观看'),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: OutlinedButton.icon(
              style: AppButtons.favorite(
                theme,
                selected: isFav,
                context: context,
              ),
              onPressed: () => widget.onToggleFavorite(featured),
              icon: AnimatedSwitcher(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : AppTheme.quick,
                child: Icon(
                  isFav ? Icons.check_rounded : Icons.add_rounded,
                  key: ValueKey(isFav),
                  size: 21,
                ),
              ),
              label: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(isFav ? '已收藏' : '加入收藏'),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = AppThemeTokens.of(context);
    final multi = widget.slides.length > 1;

    return MouseRegion(
      onEnter: (_) => _hovering = true,
      onExit: (_) => _hovering = false,
      child: Container(
        height: widget.isWide ? 304 : 240,
        margin: const EdgeInsets.only(bottom: 20),
        decoration: BoxDecoration(
          color: tokens.bannerSurface,
          borderRadius: BorderRadius.circular(tokens.panelRadius),
          border: Border.all(color: tokens.bannerBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            PageView.builder(
              controller: _pageController,
              physics: multi ? null : const NeverScrollableScrollPhysics(),
              onPageChanged: (idx) =>
                  setState(() => _currentIndex = idx % widget.slides.length),
              itemBuilder: (context, index) {
                final featured = widget.slides[index % widget.slides.length];
                final isFav = widget.isFavorite(featured.id);
                return AnimatedBuilder(
                  animation: _pageController,
                  builder: (context, child) {
                    final page =
                        _pageController.hasClients &&
                            _pageController.position.hasContentDimensions
                        ? _pageController.page ?? index.toDouble()
                        : index.toDouble();
                    final distance = (page - index).abs().clamp(0.0, 1.0);
                    return Opacity(opacity: 1 - distance * .62, child: child);
                  },
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      CustomPaint(
                        painter: _MarqueeLights(
                          glowInner: tokens.marqueeGlowInner,
                          glowMid: tokens.marqueeGlowMid,
                          glowOuter: tokens.marqueeGlowOuter,
                          accent: tokens.bannerAccent,
                          aperture: tokens.marqueeAperture,
                        ),
                      ),
                      if (featured.pic.isNotEmpty)
                        FractionallySizedBox(
                          alignment: Alignment.centerRight,
                          widthFactor: widget.isWide ? 0.67 : 0.85,
                          child: SafeCoverImage(
                            url: featured.pic,
                            allowLan: widget.allowLan,
                            allowLanProvider: widget.allowLanProvider,
                            fit: BoxFit.cover,
                            decodeWidth: 720,
                            fallback: const SizedBox.shrink(),
                          ),
                        ),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.centerLeft,
                            end: Alignment.centerRight,
                            stops: const [0, .39, .77, 1],
                            colors: tokens.bannerGradientColors,
                          ),
                        ),
                      ),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: tokens.bannerBottomGradientColors,
                            stops: const [0, .4, 1],
                          ),
                        ),
                      ),
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          widget.isWide ? 30 : 18,
                          widget.isWide ? 24 : 16,
                          widget.isWide ? 30 : 18,
                          multi ? 34 : 20,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Row(
                              children: [
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: widget.isWide ? 224 : 98,
                                  ),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: tokens.bannerTagBackground,
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: tokens.bannerTagBorder,
                                      ),
                                    ),
                                    child: Text(
                                      widget.source.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: tokens.bannerTagText,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),
                                if (featured.typeName.isNotEmpty ||
                                    featured.remarks.isNotEmpty) ...[
                                  const SizedBox(width: 10),
                                  Flexible(
                                    child: Text(
                                      [featured.typeName, featured.remarks]
                                          .where((s) => s.isNotEmpty)
                                          .join('  ·  '),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Color(0xFFE4EEF8),
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        shadows: [Shadow(blurRadius: 5)],
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 12),
                            Flexible(
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: widget.isWide ? 660 : 280,
                                ),
                                child: Text(
                                  featured.name,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style:
                                      (widget.isWide
                                              ? theme.textTheme.headlineSmall
                                              : theme.textTheme.titleLarge)
                                          ?.copyWith(
                                            color: Colors.white,
                                            fontSize: widget.isWide ? 36 : 25,
                                            fontWeight: FontWeight.w700,
                                            letterSpacing: widget.isWide
                                                ? .9
                                                : .45,
                                            shadows: const [
                                              Shadow(
                                                blurRadius: 10,
                                                color: Colors.black54,
                                              ),
                                            ],
                                            height: 1.2,
                                          ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 16),
                            _actions(context, featured, isFav),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
            if (multi && widget.isWide) ...[
              Positioned(
                right: 54,
                bottom: 14,
                child: _CircleArrowButton(
                  tooltip: '上一部精选',
                  icon: Icons.chevron_left_rounded,
                  onTap: () => _jumpBy(-1),
                ),
              ),
              Positioned(
                right: 16,
                bottom: 14,
                child: _CircleArrowButton(
                  tooltip: '下一部精选',
                  icon: Icons.chevron_right_rounded,
                  onTap: () => _jumpBy(1),
                ),
              ),
            ],
            if (multi)
              Positioned(
                left: widget.isWide ? 30 : 18,
                bottom: 1,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < widget.slides.length; i++)
                      Semantics(
                        button: true,
                        selected: i == _currentIndex,
                        label: '第 ${i + 1} 部精选',
                        child: InkWell(
                          onTap: () => _jumpBy(i - _currentIndex),
                          child: SizedBox(
                            width: 32,
                            height: 36,
                            child: Center(
                              child: AnimatedContainer(
                                duration: AppTheme.quick,
                                width: i == _currentIndex ? 22 : 7,
                                height: 7,
                                decoration: BoxDecoration(
                                  color: i == _currentIndex
                                      ? tokens.bannerAccent
                                      : Colors.white.withValues(alpha: 0.35),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _CircleArrowButton extends StatelessWidget {
  const _CircleArrowButton({
    required this.tooltip,
    required this.icon,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: AppThemeTokens.of(context).bannerArrowBackground,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: 30,
            height: 30,
            child: Icon(icon, size: 20, color: Colors.white),
          ),
        ),
      ),
    );
  }
}

/// 首页分频道横向货架（带桌面端左右平滑滚动按钮与「进入频道 ›」快捷入口）。
class _ChannelShelfSection extends StatefulWidget {
  const _ChannelShelfSection({
    required this.group,
    required this.icon,
    required this.items,
    required this.allowLan,
    required this.allowLanProvider,
    required this.onTapItem,
    this.onOpenChannel,
  });

  final CategoryChannelGroup group;
  final IconData icon;
  final List<VodSummary> items;
  final bool allowLan;
  final bool Function() allowLanProvider;
  final ValueChanged<VodSummary> onTapItem;
  final VoidCallback? onOpenChannel;

  @override
  State<_ChannelShelfSection> createState() => _ChannelShelfSectionState();
}

class _ChannelShelfSectionState extends State<_ChannelShelfSection> {
  final ScrollController _rowController = ScrollController();

  @override
  void dispose() {
    _rowController.dispose();
    super.dispose();
  }

  void _scrollBy(double delta) {
    if (!_rowController.hasClients) return;
    final pos = _rowController.position;
    final target = (pos.pixels + delta).clamp(0.0, pos.maxScrollExtent);
    _rowController.animateTo(
      target,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final previewGenres = widget.group.subCategories
        .take(4)
        .map((e) => e.name)
        .join(' · ');

    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop = constraints.maxWidth >= 640;
        final tileWidth = isDesktop ? 156.0 : 132.0;
        return Padding(
          padding: const EdgeInsets.only(bottom: 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(widget.icon, size: 19, color: colorScheme.primary),
                  const SizedBox(width: 7),
                  Text(
                    widget.group.channel.shelfTitle,
                    style: theme.textTheme.titleMedium,
                  ),
                  if (previewGenres.isNotEmpty) ...[
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        previewGenres,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ] else
                    const Spacer(),
                  if (isDesktop) ...[
                    IconButton(
                      tooltip: '向左滑动',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => _scrollBy(-480),
                      icon: const Icon(Icons.chevron_left_rounded, size: 20),
                    ),
                    IconButton(
                      tooltip: '向右滑动',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => _scrollBy(480),
                      icon: const Icon(Icons.chevron_right_rounded, size: 20),
                    ),
                  ],
                  if (widget.onOpenChannel != null)
                    TextButton.icon(
                      onPressed: widget.onOpenChannel,
                      iconAlignment: IconAlignment.end,
                      icon: const Icon(Icons.chevron_right_rounded, size: 18),
                      label: Text('更多${widget.group.channel.label}'),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: tileWidth * 1.5 + 50,
                child: ListView.separated(
                  controller: _rowController,
                  primary: false,
                  scrollDirection: Axis.horizontal,
                  itemCount: widget.items.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 12),
                  itemBuilder: (context, index) {
                    final item = widget.items[index];
                    return SizedBox(
                      width: tileWidth,
                      child: VodPosterCard(
                        item: item,
                        allowLan: widget.allowLan,
                        allowLanProvider: widget.allowLanProvider,
                        onTap: () => widget.onTapItem(item),
                      ),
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
    // 完播时仓库已将 episodeTitle 前移；nextEpisodeTitle 可能是再下一集。
    final advanced =
        entry.completedCurrentEpisode &&
        entry.positionMs == 0 &&
        entry.hasNextEpisode;
    final sub = advanced
        ? '下一集：${entry.episodeTitle}'
        : [
            entry.episodeTitle,
            if (entry.isFinished)
              '已看完'
            else if (entry.positionMs > 0)
              formatPlaybackDuration(entry.position),
          ].where((s) => s.isNotEmpty).join(' · ');

    return SizedBox(
      width: 286,
      child: Card(
        clipBehavior: Clip.antiAlias,
        margin: EdgeInsets.zero,
        child: InkWell(
          onTap: onTap,
          child: Row(
            children: [
              SizedBox(
                width: 66,
                height: 100,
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
                      ),
                    ),
                    Center(
                      child: Container(
                        decoration: BoxDecoration(
                          color: AppThemeTokens.of(
                            context,
                          ).playerSurface.withValues(alpha: .68),
                          border: Border.all(color: Colors.white54),
                          shape: BoxShape.circle,
                        ),
                        padding: const EdgeInsets.all(5),
                        child: const Icon(
                          Icons.play_arrow_rounded,
                          color: Colors.white,
                          size: 21,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Flexible(
                        child: Text(
                          entry.vodName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Flexible(
                        child: Text(
                          sub.isNotEmpty ? sub : entry.sourceName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: advanced
                                ? colorScheme.primary
                                : colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      if (!advanced &&
                          entry.nextEpisodeTitle.isNotEmpty &&
                          !entry.isFinished)
                        Flexible(
                          child: Text(
                            '下一集：${entry.nextEpisodeTitle}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colorScheme.primary,
                            ),
                          ),
                        ),
                      const SizedBox(height: 6),
                      if (entry.durationMs > 0)
                        ClipRRect(
                          borderRadius: BorderRadius.circular(3),
                          child: LinearProgressIndicator(
                            value: entry.progress,
                            minHeight: 5,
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

class _OnboardingChoiceCard extends StatelessWidget {
  const _OnboardingChoiceCard({
    super.key,
    required this.icon,
    required this.accentColor,
    required this.title,
    required this.description,
    required this.actions,
  });

  final IconData icon;
  final Color accentColor;
  final String title;
  final String description;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                MediaGlyph(icon, color: accentColor, large: true),
                const SizedBox(height: 16),
                Text(title, style: theme.textTheme.titleMedium),
                const SizedBox(height: 6),
                Text(
                  description,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    height: 1.6,
                  ),
                ),
                const SizedBox(height: 20),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (index, action) in actions.indexed) ...[
                  if (index > 0) const SizedBox(height: 8),
                  action,
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 无封面时沿用放映光束和胶片盘的几何轮廓，无需网络素材。
class _MarqueeLights extends CustomPainter {
  const _MarqueeLights({
    required this.glowInner,
    required this.glowMid,
    required this.glowOuter,
    required this.accent,
    required this.aperture,
  });

  final Color glowInner;
  final Color glowMid;
  final Color glowOuter;
  final Color accent;
  final Color aperture;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width * .82, size.height * .42);
    final radius = size.height * .78;
    final bounds = Offset.zero & size;
    canvas.drawRect(
      bounds,
      Paint()
        ..shader = RadialGradient(
          colors: [glowInner, glowMid, glowOuter],
          stops: const [0, .55, 1],
        ).createShader(Rect.fromCircle(center: center, radius: radius * 1.45)),
    );
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    for (var i = 0; i < 8; i++) {
      stroke.color = accent.withValues(alpha: .30 - i * .03);
      canvas.drawCircle(center, radius * (.21 + i * .09), stroke);
    }
    final beam = Path()
      ..moveTo(center.dx, center.dy)
      ..lineTo(0, size.height)
      ..lineTo(0, 0)
      ..close();
    canvas.drawPath(
      beam,
      Paint()..color = accent.withValues(alpha: 0x20 / 255),
    );
    final unit = radius * .10;
    canvas.drawCircle(
      center,
      unit * 1.77,
      Paint()..color = accent.withValues(alpha: 0x33 / 255),
    );
    final aperturePath = Path()
      ..moveTo(center.dx - unit * .55, center.dy - unit)
      ..lineTo(center.dx + unit, center.dy)
      ..lineTo(center.dx - unit * .55, center.dy + unit)
      ..close();
    canvas.drawPath(
      aperturePath,
      Paint()..color = aperture.withValues(alpha: 0xAA / 255),
    );
  }

  @override
  bool shouldRepaint(_MarqueeLights oldDelegate) {
    return oldDelegate.glowInner != glowInner ||
        oldDelegate.glowMid != glowMid ||
        oldDelegate.glowOuter != glowOuter ||
        oldDelegate.accent != accent ||
        oldDelegate.aperture != aperture;
  }
}
