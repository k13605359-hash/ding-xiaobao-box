import 'dart:async';

import 'package:flutter/material.dart';

import '../../data/models/search_models.dart';
import '../../data/models/video_source.dart';
import '../../data/models/vod_models.dart';
import '../../data/repositories/association_repository.dart';
import '../../data/repositories/library_repository.dart';
import '../../data/repositories/search_history_repository.dart';
import '../../data/repositories/source_repository.dart';
import '../../core/network/friendly_error.dart';
import '../../services/aggregate_search_service.dart';
import '../../services/ranking_service.dart';
import '../../services/app_player_controller.dart';
import '../../services/settings_service.dart';
import '../../services/subtitle_service.dart';
import '../../services/vod_service.dart';
import '../widgets/cinema_widgets.dart';
import '../widgets/vod_poster_card.dart';
import 'vod_detail_page.dart';

/// 搜索页：支持全部源聚合 / 当前源 / 按标签或手动多选，失败隔离与搜索历史。
class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.sourceRepository,
    required this.settingsController,
    required this.vodService,
    required this.playerController,
    required this.historyRepository,
    required this.favoritesRepository,
    required this.onOpenSources,
    this.searchHistoryRepository,
    this.followRepository,
    this.associationRepository,
    this.aggregateSearchService,
    this.subtitleService,
  });

  final SourceRepository sourceRepository;
  final AppSettingsController settingsController;
  final VodService vodService;
  final AppPlayerController playerController;
  final WatchHistoryRepository historyRepository;
  final FavoritesRepository favoritesRepository;
  final VoidCallback onOpenSources;
  final SearchHistoryRepository? searchHistoryRepository;
  final FollowRepository? followRepository;
  final AssociationRepository? associationRepository;
  final AggregateSearchService? aggregateSearchService;
  final SubtitleService? subtitleService;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final TextEditingController _queryController = TextEditingController();

  SearchScopeKind _scope = SearchScopeKind.currentSource;
  SearchSortKind _sort = SearchSortKind.relevance;
  String? _tagFilter;
  final Set<String> _manualSourceIds = {};
  String? _resultSourceFilter;

  List<AggregatedSearchHit> _rawHits = const [];
  List<AggregatedSearchHit> _hits = const [];
  List<SourceSearchFailure> _failures = const [];
  final Map<String, ({int page, SourceSearchFailure failure})> _failedPages =
      {};
  String _submittedKeyword = '';
  SearchScopeKind _submittedScope = SearchScopeKind.currentSource;
  List<VideoSource> _submittedTargets = const [];
  final Map<String, int> _sourcePageCounts = {};
  late bool _lastAllowLan;
  int _requestSeq = 0;
  int _page = 1;
  int _pageCount = 1;
  bool _searched = false;
  bool _loading = false;
  bool _loadingMore = false;
  String? _errorMessage;
  List<String> _hotKeywords = const [];
  int _hotKeywordsSeq = 0;
  String _lastHotSourceSignature = '';

  AggregateSearchService get _aggregate =>
      widget.aggregateSearchService ??
      AggregateSearchService(vodService: widget.vodService);

  @override
  void initState() {
    super.initState();
    _lastAllowLan = widget.settingsController.allowLanSources;
    _lastHotSourceSignature = _computeHotSourceSignature();
    widget.sourceRepository.addListener(_onSourceChanged);
    widget.settingsController.addListener(_onSourceChanged);
    if (widget.sourceRepository.sources.isNotEmpty) {
      unawaited(_loadHotKeywords());
    }
  }

  VideoSource? get _hotActiveSource {
    final sources = widget.sourceRepository.sources;
    if (sources.isEmpty) return null;
    return widget.sourceRepository.findById(
          widget.settingsController.activeSourceId,
        ) ??
        sources.first;
  }

  String _computeHotSourceSignature() {
    final activeId = _hotActiveSource?.id ?? '';
    final ids = widget.sourceRepository.sources
        .map((s) => '${s.id}:${s.url}')
        .join('|');
    return '$activeId::$ids';
  }

  Future<void> _loadHotKeywords() async {
    final sources = widget.sourceRepository.sources;
    if (sources.isEmpty) {
      _hotKeywordsSeq += 1;
      if (mounted && _hotKeywords.isNotEmpty) {
        setState(() => _hotKeywords = const []);
      }
      return;
    }
    final seq = ++_hotKeywordsSeq;
    final keywords = await RankingService(vodService: widget.vodService)
        .fetchHotKeywords(
          sources: sources,
          activeSource: _hotActiveSource,
          allowLan: widget.settingsController.allowLanSources,
          allowLanProvider: () => widget.settingsController.allowLanSources,
          limit: 10,
        );
    if (!mounted || seq != _hotKeywordsSeq) return;
    if (widget.sourceRepository.sources.isEmpty) {
      setState(() => _hotKeywords = const []);
      return;
    }
    setState(() => _hotKeywords = keywords);
  }

  @override
  void dispose() {
    widget.sourceRepository.removeListener(_onSourceChanged);
    widget.settingsController.removeListener(_onSourceChanged);
    _queryController.dispose();
    super.dispose();
  }

  List<AggregatedSearchHit> _computeVisibleHits(List<AggregatedSearchHit> raw) {
    var list = raw;
    if (_scope != SearchScopeKind.currentSource &&
        _resultSourceFilter != null &&
        _resultSourceFilter!.isNotEmpty) {
      list = list
          .where(
            (hit) => hit.hits.any((h) => h.source.id == _resultSourceFilter),
          )
          .toList();
    }
    return AggregateSearchService.sortHits(list, _sort);
  }

  void _onSourceChanged() {
    if (!mounted) return;
    final allowLan = widget.settingsController.allowLanSources;
    final lanChanged = _lastAllowLan != allowLan;
    final lanRevoked = lanChanged && !allowLan;
    _lastAllowLan = allowLan;

    final validSources = <String, VideoSource>{
      for (final s in widget.sourceRepository.sources) s.id: s,
    };
    final validTags = widget.sourceRepository.allTags.toSet();

    setState(() {
      if (lanRevoked) {
        _invalidateSearch();
        _rawHits = const [];
        _hits = const [];
        _failures = const [];
        _failedPages.clear();
        _submittedTargets = const [];
        _sourcePageCounts.clear();
        _hotKeywordsSeq += 1;
        _hotKeywords = const [];
      }
      if (_resultSourceFilter != null &&
          !validSources.containsKey(_resultSourceFilter)) {
        _resultSourceFilter = null;
      }
      _manualSourceIds.removeWhere((id) => !validSources.containsKey(id));
      if (_tagFilter != null && !validTags.contains(_tagFilter)) {
        _tagFilter = null;
      }
      _submittedTargets = _submittedTargets
          .where((s) => validSources[s.id]?.url == s.url)
          .toList();
      _sourcePageCounts.removeWhere((id, _) => !validSources.containsKey(id));
      _failedPages.removeWhere(
        (_, entry) => !validSources.containsKey(entry.failure.sourceId),
      );
      _failures = _failedPages.values.map((e) => e.failure).toList();
      if (_rawHits.isNotEmpty) {
        final cleaned = _filterValidHits(_rawHits, validSources);
        _rawHits = cleaned;
        _hits = _computeVisibleHits(_rawHits);
      }
      if (validSources.isEmpty) {
        _hotKeywordsSeq += 1;
        _hotKeywords = const [];
      }
    });

    final nextHotSig = _computeHotSourceSignature();
    if (nextHotSig != _lastHotSourceSignature || lanChanged) {
      _lastHotSourceSignature = nextHotSig;
      if (validSources.isNotEmpty) {
        unawaited(_loadHotKeywords());
      }
    }
  }

  List<AggregatedSearchHit> _filterValidHits(
    List<AggregatedSearchHit> groups,
    Map<String, VideoSource> validSources,
  ) {
    final cleaned = <AggregatedSearchHit>[];
    for (final group in groups) {
      final kept = group.hits
          .where((h) => validSources[h.source.id]?.url == h.source.url)
          .toList();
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
    return cleaned;
  }

  void _invalidateSearch() {
    _requestSeq += 1;
    _loading = false;
    _loadingMore = false;
  }

  List<AggregatedSearchHit> _mergeHits(
    List<AggregatedSearchHit> existing,
    List<AggregatedSearchHit> incoming,
  ) {
    final merged = <String, AggregatedSearchHit>{
      for (final hit in existing) hit.titleKey: hit,
    };
    for (final hit in incoming) {
      final prev = merged[hit.titleKey];
      if (prev == null) {
        merged[hit.titleKey] = hit;
        continue;
      }
      final hits = [...prev.hits];
      final seen = {
        for (final item in prev.hits) '${item.source.id}|${item.summary.id}',
      };
      for (final item in hit.hits) {
        if (seen.add('${item.source.id}|${item.summary.id}')) {
          hits.add(item);
        }
      }
      merged[hit.titleKey] = AggregatedSearchHit(
        titleKey: prev.titleKey,
        displayName: prev.displayName,
        pic: prev.pic.isNotEmpty ? prev.pic : hit.pic,
        remarks: prev.remarks.isNotEmpty ? prev.remarks : hit.remarks,
        typeName: prev.typeName.isNotEmpty ? prev.typeName : hit.typeName,
        hits: hits,
        score: prev.score > hit.score ? prev.score : hit.score,
      );
    }
    return AggregateSearchService.sortHits(merged.values.toList(), _sort);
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

  List<VideoSource> _resolveTargets() {
    final all = widget.sourceRepository.sources;
    switch (_scope) {
      case SearchScopeKind.currentSource:
        final active = _activeSource;
        return active == null ? const [] : [active];
      case SearchScopeKind.selectedSources:
        var list = all.where((s) => _manualSourceIds.contains(s.id)).toList();
        if (_tagFilter != null && _tagFilter!.isNotEmpty) {
          list = list
              .where(
                (s) => s.tags.any(
                  (t) => t.toLowerCase() == _tagFilter!.toLowerCase(),
                ),
              )
              .toList();
        }
        return list;
      case SearchScopeKind.allSources:
        if (_tagFilter != null && _tagFilter!.isNotEmpty) {
          return widget.sourceRepository.sourcesWithTag(_tagFilter);
        }
        return all;
    }
  }

  Future<void> _runSearch({
    required int page,
    required bool append,
    List<VideoSource>? retryTargets,
  }) async {
    final isRetry = retryTargets != null;
    final keyword = (append || isRetry)
        ? _submittedKeyword
        : _queryController.text.trim();
    final scope = (append || isRetry) ? _submittedScope : _scope;
    final targets = isRetry
        ? retryTargets
        : (append ? _submittedTargets : _resolveTargets());
    if (targets.isEmpty || keyword.isEmpty) {
      return;
    }

    // 新搜索在请求成功后才提交 _submittedKeyword / _submittedTargets，避免中途取消后翻页串片（P1-D）。
    final requestSeq = ++_requestSeq;
    setState(() {
      _searched = true;
      if (append || isRetry) {
        _loadingMore = true;
      } else {
        _loading = true;
        _errorMessage = null;
      }
    });

    try {
      final AggregateSearchResult result;
      if (scope == SearchScopeKind.currentSource && targets.length == 1) {
        final pageResult = await widget.vodService.search(
          targets.first,
          keyword,
          page: page,
          allowLan: widget.settingsController.allowLanSources,
          allowLanProvider: () => widget.settingsController.allowLanSources,
        );
        result = AggregateSearchService.fromSingleSource(
          source: targets.first,
          page: pageResult,
          keyword: keyword,
          sort: _sort,
        );
      } else {
        result = await _aggregate.search(
          sources: targets,
          keyword: keyword,
          allowLan: widget.settingsController.allowLanSources,
          allowLanProvider: () => widget.settingsController.allowLanSources,
          page: page,
          sort: _sort,
          knownSourcePageCounts: append ? _sourcePageCounts : null,
        );
      }
      if (!mounted || requestSeq != _requestSeq) {
        return;
      }
      if (!append && !isRetry) {
        await widget.searchHistoryRepository?.add(keyword);
        if (!mounted || requestSeq != _requestSeq) return;
      }

      // 写入结果前再次核验来源 ID 与 URL，防止搜索在途删源后旧结果重新出现（P1-F）。
      final validSources = <String, VideoSource>{
        for (final s in widget.sourceRepository.sources) s.id: s,
      };
      final validTargets = targets
          .where((s) => validSources[s.id]?.url == s.url)
          .toList(growable: false);
      final validHits = _filterValidHits(result.hits, validSources);
      final validFailures = result.failures
          .where((f) => validSources.containsKey(f.sourceId))
          .toList();

      setState(() {
        if (!append && !isRetry) {
          _submittedKeyword = keyword;
          _submittedScope = scope;
          _submittedTargets = List<VideoSource>.unmodifiable(validTargets);
          _sourcePageCounts.clear();
          _failedPages.clear();
        }
        result.sourcePageCounts.forEach((id, count) {
          if (validSources.containsKey(id)) {
            _sourcePageCounts[id] = count;
          }
        });
        _rawHits = (append || isRetry)
            ? _mergeHits(_rawHits, validHits)
            : validHits;
        _hits = _computeVisibleHits(_rawHits);

        if (isRetry) {
          final retriedIds = {for (final s in targets) s.id};
          _failedPages.removeWhere(
            (_, entry) =>
                entry.page == page &&
                retriedIds.contains(entry.failure.sourceId),
          );
        }
        for (final f in validFailures) {
          _failedPages['${f.sourceId}|$page'] = (page: page, failure: f);
        }
        _failures = _failedPages.values.map((e) => e.failure).toList();

        if (!append && !isRetry) {
          _page = result.page;
        } else if (result.page > _page) {
          _page = result.page;
        }
        var nextPageCount = (append || isRetry) ? _pageCount : 1;
        if (result.pageCount > nextPageCount) {
          nextPageCount = result.pageCount;
        }
        for (final count in _sourcePageCounts.values) {
          if (count > nextPageCount) {
            nextPageCount = count;
          }
        }
        _pageCount = nextPageCount;
        _loading = false;
        _loadingMore = false;
        if (isRetry &&
            (_rawHits.isNotEmpty || validFailures.length < targets.length)) {
          // 重试至少有源成功时清空先前“全部失败”错误提示，防错误分支遮挡结果或加载更多（P1-E）。
          _errorMessage = null;
        } else if (!append &&
            !isRetry &&
            _rawHits.isEmpty &&
            result.searchedSourceCount > 0 &&
            result.failures.length == result.searchedSourceCount) {
          _errorMessage = '全部目标源搜索失败，请检查网络或更换视频源。';
        }
      });
    } catch (e) {
      if (!mounted || requestSeq != _requestSeq) {
        return;
      }
      setState(() {
        if (!append && !isRetry) {
          _submittedKeyword = keyword;
          _submittedScope = scope;
          _submittedTargets = List<VideoSource>.unmodifiable(targets);
          _sourcePageCounts.clear();
          _failedPages.clear();
          _failures = const [];
          _rawHits = const [];
          _hits = const [];
          _page = 1;
          _pageCount = 1;
        }
        _loading = false;
        _loadingMore = false;
        _errorMessage = FriendlyErrorFormatter.format(e);
      });
    }
  }

  void _retryFailedSources() {
    if (_failedPages.isEmpty || _loading || _loadingMore) return;
    // 优先补回最早失败页（P1-E），翻到第 3 页后仍可补回第 2 页失败源。
    final earliestPage = _failedPages.values
        .map((e) => e.page)
        .reduce((a, b) => a < b ? a : b);
    final failedIds = {
      for (final entry in _failedPages.values)
        if (entry.page == earliestPage) entry.failure.sourceId,
    };
    final retryTargets = widget.sourceRepository.sources
        .where((s) => failedIds.contains(s.id))
        .toList();
    if (retryTargets.isEmpty) {
      setState(() {
        _failedPages.removeWhere((_, entry) => entry.page == earliestPage);
        _failures = _failedPages.values.map((e) => e.failure).toList();
      });
      return;
    }
    unawaited(
      _runSearch(page: earliestPage, append: false, retryTargets: retryTargets),
    );
  }

  void _openDetail(VideoSource source, VodSummary summary) {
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
        ),
      ),
    );
  }

  Future<void> _openHit(AggregatedSearchHit hit) async {
    if (hit.hits.length == 1) {
      _openDetail(hit.primary.source, hit.primary.summary);
      return;
    }
    final chosen = await showModalBottomSheet<SearchSourceHit>(
      context: context,
      showDragHandle: true,
      builder: (context) {
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              const ListTile(title: Text('选择播放来源')),
              for (final item in hit.hits)
                ListTile(
                  title: Text(item.source.name),
                  subtitle: Text(
                    item.lineCount > 0
                        ? '${item.summary.remarks} · ${item.lineCount} 线路'
                        : item.summary.remarks,
                  ),
                  onTap: () => Navigator.of(context).pop(item),
                ),
            ],
          ),
        );
      },
    );
    if (chosen != null) {
      _openDetail(chosen.source, chosen.summary);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.sourceRepository,
        widget.settingsController,
        _queryController,
        if (widget.searchHistoryRepository != null)
          widget.searchHistoryRepository!,
      ]),
      builder: (context, _) {
        final sources = widget.sourceRepository.sources;
        final tags = widget.sourceRepository.allTags;
        final history =
            widget.searchHistoryRepository?.items ?? const <String>[];
        final validSourceIds = {for (final s in sources) s.id};
        final safeResultSourceFilter =
            (_resultSourceFilter != null &&
                validSourceIds.contains(_resultSourceFilter))
            ? _resultSourceFilter
            : null;

        return LayoutBuilder(
          builder: (context, size) {
            final short = size.maxHeight < 300;
            return Padding(
              padding: EdgeInsets.symmetric(
                horizontal: size.maxWidth < 500 ? 14 : 22,
                vertical: short ? 6 : 18,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1920),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!short) ...[
                        Text(
                          '搜索影片',
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _queryController,
                              enabled: sources.isNotEmpty,
                              textInputAction: TextInputAction.search,
                              onSubmitted: (_) =>
                                  _runSearch(page: 1, append: false),
                              decoration: InputDecoration(
                                labelText: '输入片名关键词',
                                hintText: '支持跨源聚合搜索，单源失败不影响其他结果',
                                prefixIcon: const Icon(Icons.search_rounded),
                                suffixIcon: _queryController.text.isEmpty
                                    ? null
                                    : IconButton(
                                        tooltip: '清空',
                                        onPressed: () {
                                          _queryController.clear();
                                          setState(() {
                                            _invalidateSearch();
                                            _rawHits = const [];
                                            _hits = const [];
                                            _submittedKeyword = '';
                                            _submittedTargets = const [];
                                            _sourcePageCounts.clear();
                                            _failedPages.clear();
                                            _searched = false;
                                            _errorMessage = null;
                                            _failures = const [];
                                          });
                                        },
                                        icon: const Icon(Icons.close_rounded),
                                      ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          FilledButton.icon(
                            key: const ValueKey('search_submit_button'),
                            onPressed: sources.isEmpty || _loading
                                ? null
                                : () => _runSearch(page: 1, append: false),
                            icon: _loading
                                ? const SizedBox.square(
                                    dimension: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      semanticsLabel: '正在搜索',
                                    ),
                                  )
                                : const Icon(Icons.search_rounded),
                            label: const Text('搜索'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Expanded(
                        child: CustomScrollView(
                          primary: false,
                          slivers: [
                            SliverToBoxAdapter(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      ChoiceChip(
                                        key: const ValueKey('search_scope_all'),
                                        label: const Text('全部源'),
                                        selected:
                                            _scope ==
                                            SearchScopeKind.allSources,
                                        onSelected: (_) => setState(() {
                                          _invalidateSearch();
                                          _scope = SearchScopeKind.allSources;
                                          _hits = _computeVisibleHits(_rawHits);
                                        }),
                                      ),
                                      ChoiceChip(
                                        key: const ValueKey(
                                          'search_scope_current',
                                        ),
                                        label: const Text('当前源'),
                                        selected:
                                            _scope ==
                                            SearchScopeKind.currentSource,
                                        onSelected: (_) => setState(() {
                                          _invalidateSearch();
                                          _scope =
                                              SearchScopeKind.currentSource;
                                          _resultSourceFilter = null;
                                          _hits = _computeVisibleHits(_rawHits);
                                        }),
                                      ),
                                      ChoiceChip(
                                        key: const ValueKey(
                                          'search_scope_selected',
                                        ),
                                        label: const Text('多选源'),
                                        selected:
                                            _scope ==
                                            SearchScopeKind.selectedSources,
                                        onSelected: (_) => setState(() {
                                          _invalidateSearch();
                                          _scope =
                                              SearchScopeKind.selectedSources;
                                          if (_manualSourceIds.isEmpty) {
                                            _manualSourceIds.addAll(
                                              sources.map((s) => s.id),
                                            );
                                          }
                                          _hits = _computeVisibleHits(_rawHits);
                                        }),
                                      ),
                                    ],
                                  ),
                                  if (_scope != SearchScopeKind.currentSource &&
                                      tags.isNotEmpty) ...[
                                    const SizedBox(height: 8),
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 6,
                                      children: [
                                        FilterChip(
                                          label: const Text('全部标签'),
                                          selected: _tagFilter == null,
                                          onSelected: (_) => setState(() {
                                            _invalidateSearch();
                                            _tagFilter = null;
                                          }),
                                        ),
                                        for (final tag in tags)
                                          FilterChip(
                                            label: Text(tag),
                                            selected: _tagFilter == tag,
                                            onSelected: (_) => setState(() {
                                              _invalidateSearch();
                                              _tagFilter = tag;
                                            }),
                                          ),
                                      ],
                                    ),
                                  ],
                                  if (_scope ==
                                      SearchScopeKind.selectedSources) ...[
                                    const SizedBox(height: 8),
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 6,
                                      children: [
                                        for (final source in sources)
                                          FilterChip(
                                            label: Text(source.name),
                                            selected: _manualSourceIds.contains(
                                              source.id,
                                            ),
                                            onSelected: (v) => setState(() {
                                              _invalidateSearch();
                                              if (v) {
                                                _manualSourceIds.add(source.id);
                                              } else {
                                                _manualSourceIds.remove(
                                                  source.id,
                                                );
                                              }
                                            }),
                                          ),
                                      ],
                                    ),
                                  ],
                                  if (!_searched && history.isNotEmpty) ...[
                                    const SizedBox(height: 12),
                                    Row(
                                      children: [
                                        Text(
                                          '搜索历史',
                                          style: theme.textTheme.titleSmall
                                              ?.copyWith(
                                                fontWeight: FontWeight.w600,
                                              ),
                                        ),
                                        const Spacer(),
                                        TextButton(
                                          onPressed: () => widget
                                              .searchHistoryRepository
                                              ?.clear(),
                                          child: const Text('清空'),
                                        ),
                                      ],
                                    ),
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 6,
                                      children: [
                                        for (final item in history)
                                          InputChip(
                                            label: Text(item),
                                            onPressed: () {
                                              _queryController.text = item;
                                              unawaited(
                                                _runSearch(
                                                  page: 1,
                                                  append: false,
                                                ),
                                              );
                                            },
                                            onDeleted: () => widget
                                                .searchHistoryRepository
                                                ?.remove(item),
                                          ),
                                      ],
                                    ),
                                  ],
                                  if ((!_searched ||
                                          (_hits.isEmpty &&
                                              !_loading &&
                                              _errorMessage == null)) &&
                                      _hotKeywords.isNotEmpty) ...[
                                    const SizedBox(height: 12),
                                    Row(
                                      children: [
                                        Icon(
                                          Icons.local_fire_department_rounded,
                                          size: 16,
                                          color: theme.colorScheme.primary,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          '热门搜索',
                                          style: theme.textTheme.titleSmall
                                              ?.copyWith(
                                                fontWeight: FontWeight.w600,
                                              ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 6),
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 6,
                                      children: [
                                        for (final kw in _hotKeywords)
                                          ActionChip(
                                            label: Text(kw),
                                            onPressed: () {
                                              _queryController.text = kw;
                                              unawaited(
                                                _runSearch(
                                                  page: 1,
                                                  append: false,
                                                ),
                                              );
                                            },
                                          ),
                                      ],
                                    ),
                                  ],
                                  if (_searched) ...[
                                    const SizedBox(height: 10),
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 6,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        const Text('排序'),
                                        ChoiceChip(
                                          label: const Text('匹配度'),
                                          selected:
                                              _sort == SearchSortKind.relevance,
                                          onSelected: (_) {
                                            setState(() {
                                              _sort = SearchSortKind.relevance;
                                              _hits = _computeVisibleHits(
                                                _rawHits,
                                              );
                                            });
                                          },
                                        ),
                                        ChoiceChip(
                                          label: const Text('来源数'),
                                          selected:
                                              _sort ==
                                              SearchSortKind.sourceCount,
                                          onSelected: (_) {
                                            setState(() {
                                              _sort =
                                                  SearchSortKind.sourceCount;
                                              _hits = _computeVisibleHits(
                                                _rawHits,
                                              );
                                            });
                                          },
                                        ),
                                        ChoiceChip(
                                          label: const Text('标题'),
                                          selected:
                                              _sort == SearchSortKind.title,
                                          onSelected: (_) {
                                            setState(() {
                                              _sort = SearchSortKind.title;
                                              _hits = _computeVisibleHits(
                                                _rawHits,
                                              );
                                            });
                                          },
                                        ),
                                        if (_scope !=
                                                SearchScopeKind.currentSource &&
                                            sources.length > 1)
                                          ConstrainedBox(
                                            constraints: const BoxConstraints(
                                              maxWidth: 200,
                                            ),
                                            child: DropdownButton<String?>(
                                              isExpanded: true,
                                              value: safeResultSourceFilter,
                                              hint: const Text(
                                                '筛选来源',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                              items: [
                                                const DropdownMenuItem<String?>(
                                                  value: null,
                                                  child: Text(
                                                    '全部来源',
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                  ),
                                                ),
                                                for (final source in sources)
                                                  DropdownMenuItem<String?>(
                                                    value: source.id,
                                                    child: Text(
                                                      source.name,
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                    ),
                                                  ),
                                              ],
                                              onChanged: (v) {
                                                setState(() {
                                                  _resultSourceFilter = v;
                                                  _hits = _computeVisibleHits(
                                                    _rawHits,
                                                  );
                                                });
                                              },
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                  if (_failures.isNotEmpty) ...[
                                    const SizedBox(height: 8),
                                    Card(
                                      color: colorScheme.errorContainer
                                          .withValues(alpha: 0.45),
                                      child: Padding(
                                        padding: const EdgeInsets.all(10),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                '部分源搜索失败：${_failures.map((f) => '${f.sourceName}（${f.message}）').join('；')}',
                                                style:
                                                    theme.textTheme.bodySmall,
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            TextButton(
                                              onPressed:
                                                  (_loading || _loadingMore)
                                                  ? null
                                                  : _retryFailedSources,
                                              child: const Text('重试失败源'),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 12),
                                ],
                              ),
                            ),
                            if (sources.isEmpty)
                              SliverFillRemaining(
                                hasScrollBody: false,
                                child: Center(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        '请先添加视频源后再搜索',
                                        style: theme.textTheme.bodyMedium
                                            ?.copyWith(
                                              color:
                                                  colorScheme.onSurfaceVariant,
                                            ),
                                      ),
                                      const SizedBox(height: 12),
                                      FilledButton.icon(
                                        onPressed: widget.onOpenSources,
                                        icon: const Icon(
                                          Icons.add_link_rounded,
                                        ),
                                        label: const Text('前往视频源'),
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            else if (_loading)
                              const SliverToBoxAdapter(
                                child: LoadingPreview(posters: true),
                              )
                            else if (_errorMessage != null && _hits.isEmpty)
                              SliverFillRemaining(
                                hasScrollBody: false,
                                child: Center(
                                  child: Text(
                                    _errorMessage!,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(color: colorScheme.error),
                                  ),
                                ),
                              )
                            else if (!_searched)
                              SliverFillRemaining(
                                hasScrollBody: false,
                                child: Center(
                                  child: Text(
                                    '输入关键词开始搜索，可切换全部源 / 当前源 / 多选源',
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              )
                            else if (_hits.isEmpty) ...[
                              const SliverToBoxAdapter(
                                child: Padding(
                                  padding: EdgeInsets.symmetric(vertical: 48),
                                  child: Center(child: Text('未找到匹配结果')),
                                ),
                              ),
                              if (_page < _pageCount)
                                SliverToBoxAdapter(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 12,
                                    ),
                                    child: Center(
                                      child: OutlinedButton(
                                        onPressed: _loadingMore
                                            ? null
                                            : () => _runSearch(
                                                page: _page + 1,
                                                append: true,
                                              ),
                                        child: Text(
                                          _loadingMore
                                              ? '加载中…'
                                              : '加载更多（$_page / $_pageCount）',
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ] else ...[
                              SliverLayoutBuilder(
                                builder: (context, constraints) => SliverGrid(
                                  gridDelegate: posterGrid(
                                    constraints.crossAxisExtent,
                                    caption: 56,
                                  ),
                                  delegate: SliverChildBuilderDelegate((
                                    context,
                                    index,
                                  ) {
                                    final hit = _hits[index];
                                    return VodPosterCard(
                                      item: hit.toSummary(),
                                      sourceLabel: hit.sourceLabel,
                                      showTypeBadge: false,
                                      allowLan: widget
                                          .settingsController
                                          .allowLanSources,
                                      allowLanProvider: () => widget
                                          .settingsController
                                          .allowLanSources,
                                      onTap: () => unawaited(_openHit(hit)),
                                    );
                                  }, childCount: _hits.length),
                                ),
                              ),
                              if (_page < _pageCount)
                                SliverToBoxAdapter(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 18,
                                    ),
                                    child: Center(
                                      child: OutlinedButton(
                                        onPressed: _loadingMore
                                            ? null
                                            : () => _runSearch(
                                                page: _page + 1,
                                                append: true,
                                              ),
                                        child: Text(
                                          _loadingMore
                                              ? '加载中…'
                                              : '加载更多（$_page / $_pageCount）',
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
