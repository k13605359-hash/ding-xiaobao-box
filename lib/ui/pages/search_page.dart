import 'dart:async';

import 'package:flutter/material.dart';

import '../../data/models/search_models.dart';
import '../../data/models/video_source.dart';
import '../../data/models/vod_models.dart';
import '../../data/repositories/association_repository.dart';
import '../../data/repositories/library_repository.dart';
import '../../data/repositories/search_history_repository.dart';
import '../../data/repositories/source_repository.dart';
import '../../services/aggregate_search_service.dart';
import '../../services/app_player_controller.dart';
import '../../services/settings_service.dart';
import '../../services/vod_service.dart';
import '../widgets/safe_cover_image.dart';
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

  List<AggregatedSearchHit> _hits = const [];
  List<SourceSearchFailure> _failures = const [];
  int _requestSeq = 0;
  int _page = 1;
  int _pageCount = 1;
  bool _searched = false;
  bool _loading = false;
  bool _loadingMore = false;
  String? _errorMessage;

  AggregateSearchService get _aggregate =>
      widget.aggregateSearchService ??
      AggregateSearchService(vodService: widget.vodService);

  @override
  void initState() {
    super.initState();
    widget.sourceRepository.addListener(_onSourceChanged);
    widget.settingsController.addListener(_onSourceChanged);
  }

  @override
  void dispose() {
    widget.sourceRepository.removeListener(_onSourceChanged);
    widget.settingsController.removeListener(_onSourceChanged);
    _queryController.dispose();
    super.dispose();
  }

  void _onSourceChanged() {
    if (mounted) setState(() {});
  }

  void _invalidateSearch() {
    _requestSeq += 1;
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
      final seen = {for (final item in prev.hits) '${item.source.id}|${item.summary.id}'};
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
    return widget.sourceRepository
            .findById(widget.settingsController.activeSourceId) ??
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

  Future<void> _runSearch({required int page, required bool append}) async {
    final keyword = _queryController.text.trim();
    final targets = _resolveTargets();
    if (targets.isEmpty || keyword.isEmpty) {
      return;
    }

    final requestSeq = ++_requestSeq;
    setState(() {
      _searched = true;
      if (append) {
        _loadingMore = true;
      } else {
        _loading = true;
        _errorMessage = null;
        _failures = const [];
      }
    });

    try {
      final AggregateSearchResult result;
      if (_scope == SearchScopeKind.currentSource && targets.length == 1) {
        final pageResult = await widget.vodService.search(
          targets.first,
          keyword,
          page: page,
          allowLan: widget.settingsController.allowLanSources,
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
          page: page,
          sort: _sort,
          filterSourceId: _resultSourceFilter,
        );
      }
      if (!mounted || requestSeq != _requestSeq) {
        return;
      }
      await widget.searchHistoryRepository?.add(keyword);
      if (!mounted || requestSeq != _requestSeq) return;
      setState(() {
        _hits = append ? _mergeHits(_hits, result.hits) : result.hits;
        _failures = result.failures;
        _page = result.page;
        _pageCount = result.pageCount;
        _loading = false;
        _loadingMore = false;
        if (_hits.isEmpty && result.failures.length == result.searchedSourceCount) {
          _errorMessage = '全部目标源搜索失败，请检查网络或更换视频源。';
        }
      });
    } catch (e) {
      if (!mounted || requestSeq != _requestSeq) {
        return;
      }
      setState(() {
        _loading = false;
        _loadingMore = false;
        _errorMessage = e.toString();
      });
    }
  }

  void _openDetail(VideoSource source, VodSummary summary) {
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
        final history = widget.searchHistoryRepository?.items ?? const <String>[];

        return Padding(
          padding: const EdgeInsets.all(20),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1200),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '搜索影片',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ChoiceChip(
                        key: const ValueKey('search_scope_all'),
                        label: const Text('全部源'),
                        selected: _scope == SearchScopeKind.allSources,
                        onSelected: (_) => setState(() {
                          _invalidateSearch();
                          _scope = SearchScopeKind.allSources;
                        }),
                      ),
                      ChoiceChip(
                        key: const ValueKey('search_scope_current'),
                        label: const Text('当前源'),
                        selected: _scope == SearchScopeKind.currentSource,
                        onSelected: (_) => setState(() {
                          _invalidateSearch();
                          _scope = SearchScopeKind.currentSource;
                        }),
                      ),
                      ChoiceChip(
                        key: const ValueKey('search_scope_selected'),
                        label: const Text('多选源'),
                        selected: _scope == SearchScopeKind.selectedSources,
                        onSelected: (_) => setState(() {
                          _invalidateSearch();
                          _scope = SearchScopeKind.selectedSources;
                          if (_manualSourceIds.isEmpty) {
                            _manualSourceIds.addAll(sources.map((s) => s.id));
                          }
                        }),
                      ),
                    ],
                  ),
                  if (tags.isNotEmpty) ...[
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
                  if (_scope == SearchScopeKind.selectedSources) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        for (final source in sources)
                          FilterChip(
                            label: Text(source.name),
                            selected: _manualSourceIds.contains(source.id),
                            onSelected: (v) => setState(() {
                              _invalidateSearch();
                              if (v) {
                                _manualSourceIds.add(source.id);
                              } else {
                                _manualSourceIds.remove(source.id);
                              }
                            }),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 12),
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
                                      _invalidateSearch();
                                      setState(() {
                                        _hits = const [];
                                        _searched = false;
                                        _loading = false;
                                        _loadingMore = false;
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
                        icon: const Icon(Icons.search_rounded),
                        label: const Text('搜索'),
                      ),
                    ],
                  ),
                  if (!_searched && history.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Text(
                          '搜索历史',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const Spacer(),
                        TextButton(
                          onPressed: () =>
                              widget.searchHistoryRepository?.clear(),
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
                              unawaited(_runSearch(page: 1, append: false));
                            },
                            onDeleted: () =>
                                widget.searchHistoryRepository?.remove(item),
                          ),
                      ],
                    ),
                  ],
                  if (_searched) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        const Text('排序'),
                        ChoiceChip(
                          label: const Text('匹配度'),
                          selected: _sort == SearchSortKind.relevance,
                          onSelected: (_) {
                            setState(() => _sort = SearchSortKind.relevance);
                            unawaited(_runSearch(page: 1, append: false));
                          },
                        ),
                        ChoiceChip(
                          label: const Text('来源数'),
                          selected: _sort == SearchSortKind.sourceCount,
                          onSelected: (_) {
                            setState(() => _sort = SearchSortKind.sourceCount);
                            unawaited(_runSearch(page: 1, append: false));
                          },
                        ),
                        ChoiceChip(
                          label: const Text('标题'),
                          selected: _sort == SearchSortKind.title,
                          onSelected: (_) {
                            setState(() => _sort = SearchSortKind.title);
                            unawaited(_runSearch(page: 1, append: false));
                          },
                        ),
                        if (sources.length > 1)
                          DropdownButton<String?>(
                            value: _resultSourceFilter,
                            hint: const Text('筛选来源'),
                            items: [
                              const DropdownMenuItem<String?>(
                                value: null,
                                child: Text('全部来源'),
                              ),
                              for (final source in sources)
                                DropdownMenuItem<String?>(
                                  value: source.id,
                                  child: Text(source.name),
                                ),
                            ],
                            onChanged: (v) {
                              setState(() => _resultSourceFilter = v);
                              unawaited(_runSearch(page: 1, append: false));
                            },
                          ),
                      ],
                    ),
                  ],
                  if (_failures.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Card(
                      color: colorScheme.errorContainer.withValues(alpha: 0.45),
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Text(
                          '部分源搜索失败：${_failures.map((f) => '${f.sourceName}（${f.message}）').join('；')}',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Expanded(
                    child: sources.isEmpty
                        ? Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '请先添加视频源后再搜索',
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                FilledButton.icon(
                                  onPressed: widget.onOpenSources,
                                  icon: const Icon(Icons.add_link_rounded),
                                  label: const Text('前往视频源'),
                                ),
                              ],
                            ),
                          )
                        : _loading
                            ? const Center(child: CircularProgressIndicator())
                            : _errorMessage != null && _hits.isEmpty
                                ? Center(
                                    child: Text(
                                      _errorMessage!,
                                      textAlign: TextAlign.center,
                                      style:
                                          TextStyle(color: colorScheme.error),
                                    ),
                                  )
                                : !_searched
                                    ? Center(
                                        child: Text(
                                          '输入关键词开始搜索，可切换全部源 / 当前源 / 多选源',
                                          style: theme.textTheme.bodyMedium
                                              ?.copyWith(
                                            color: colorScheme.onSurfaceVariant,
                                          ),
                                        ),
                                      )
                                    : _hits.isEmpty
                                        ? const Center(child: Text('未找到匹配结果'))
                                        : CustomScrollView(
                                            primary: false,
                                            slivers: [
                                              SliverGrid(
                                                gridDelegate:
                                                    const SliverGridDelegateWithMaxCrossAxisExtent(
                                                  maxCrossAxisExtent: 190,
                                                  childAspectRatio: 0.62,
                                                  crossAxisSpacing: 14,
                                                  mainAxisSpacing: 14,
                                                ),
                                                delegate:
                                                    SliverChildBuilderDelegate(
                                                  (context, index) {
                                                    final hit = _hits[index];
                                                    return _AggregatedPoster(
                                                      hit: hit,
                                                      allowLan: widget
                                                          .settingsController
                                                          .allowLanSources,
                                                      onTap: () =>
                                                          unawaited(_openHit(hit)),
                                                    );
                                                  },
                                                  childCount: _hits.length,
                                                ),
                                              ),
                                              if (_page < _pageCount)
                                                SliverToBoxAdapter(
                                                  child: Padding(
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                      vertical: 18,
                                                    ),
                                                    child: Center(
                                                      child: OutlinedButton(
                                                        onPressed: _loadingMore
                                                            ? null
                                                            : () => _runSearch(
                                                                  page:
                                                                      _page + 1,
                                                                  append: true,
                                                                ),
                                                        child: Text(
                                                          _loadingMore
                                                              ? '加载中…'
                                                              : '加载更多（$_page/$_pageCount）',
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
          ),
        );
      },
    );
  }
}

class _AggregatedPoster extends StatelessWidget {
  const _AggregatedPoster({
    required this.hit,
    required this.allowLan,
    required this.onTap,
  });

  final AggregatedSearchHit hit;
  final bool allowLan;
  final VoidCallback onTap;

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
                    url: hit.pic,
                    allowLan: allowLan,
                    fit: BoxFit.cover,
                    fallback: ColoredBox(
                      color: colorScheme.surfaceContainerHigh,
                      child: Icon(
                        Icons.movie_outlined,
                        color: colorScheme.onSurfaceVariant
                            .withValues(alpha: 0.55),
                      ),
                    ),
                  ),
                  if (hit.remarks.isNotEmpty)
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
                          hit.remarks,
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
                    hit.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    hit.sourceLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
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
