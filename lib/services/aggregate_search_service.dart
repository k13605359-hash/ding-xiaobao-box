import 'dart:async';

import '../data/models/search_models.dart';
import '../data/models/video_source.dart';
import '../data/models/vod_models.dart';
import '../data/parsers/title_normalizer.dart';
import 'vod_service.dart';

/// 跨源聚合搜索：控制并发度与单源超时，单源失败隔离，按标题去重。
class AggregateSearchService {
  AggregateSearchService({
    required this.vodService,
    this.concurrency = 4,
    this.perSourceTimeout = const Duration(seconds: 10),
  });

  final VodService vodService;
  final int concurrency;
  final Duration perSourceTimeout;

  Future<AggregateSearchResult> search({
    required List<VideoSource> sources,
    required String keyword,
    required bool allowLan,
    bool Function()? allowLanProvider,
    int page = 1,
    SearchSortKind sort = SearchSortKind.relevance,
    String? filterSourceId,
    Map<String, int>? knownSourcePageCounts,
  }) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty || sources.isEmpty) {
      return const AggregateSearchResult(
        hits: [],
        failures: [],
        searchedSourceCount: 0,
        page: 1,
        pageCount: 1,
      );
    }

    final unique = <String, VideoSource>{};
    for (final source in sources) {
      unique.putIfAbsent(source.id, () => source);
    }
    final targets = <VideoSource>[];
    for (final source in unique.values) {
      if (page > 1 && knownSourcePageCounts != null) {
        final knownPages = knownSourcePageCounts[source.id];
        if (knownPages != null && page > knownPages) {
          continue;
        }
      }
      targets.add(source);
    }

    final sourcePageCounts = <String, int>{
      if (knownSourcePageCounts != null) ...knownSourcePageCounts,
    };
    var maxPageCount = 1;
    for (final source in unique.values) {
      final known = sourcePageCounts[source.id];
      if (known != null && known > maxPageCount) {
        maxPageCount = known;
      }
    }

    if (targets.isEmpty) {
      return AggregateSearchResult(
        hits: const [],
        failures: const [],
        searchedSourceCount: 0,
        page: page,
        pageCount: maxPageCount,
        sourcePageCounts: Map<String, int>.unmodifiable(sourcePageCounts),
      );
    }

    final rawHits = <SearchSourceHit>[];
    final failures = <SourceSearchFailure>[];
    var cursor = 0;
    final workers = concurrency.clamp(1, 8);

    Future<void> worker() async {
      while (true) {
        final idx = cursor;
        if (idx >= targets.length) return;
        cursor += 1;
        final source = targets[idx];
        final effectiveAllowLan = allowLanProvider?.call() ?? allowLan;
        try {
          final result = await vodService
              .search(
                source,
                trimmed,
                page: page,
                allowLan: effectiveAllowLan,
                allowLanProvider: allowLanProvider,
                timeout: perSourceTimeout,
              )
              .timeout(perSourceTimeout);
          sourcePageCounts[source.id] = result.pageCount;
          if (result.pageCount > maxPageCount) {
            maxPageCount = result.pageCount;
          }
          for (final item in result.items) {
            rawHits.add(
              SearchSourceHit(
                source: source,
                summary: item,
                lineCount: countPlayLines(item.playFrom),
              ),
            );
          }
        } on TimeoutException {
          failures.add(
            SourceSearchFailure(
              sourceId: source.id,
              sourceName: source.name,
              message: '搜索超时（超过 ${perSourceTimeout.inSeconds} 秒）',
            ),
          );
        } catch (e) {
          failures.add(
            SourceSearchFailure(
              sourceId: source.id,
              sourceName: source.name,
              message: e.toString(),
            ),
          );
        }
      }
    }

    await Future.wait([
      for (var i = 0; i < workers && i < targets.length; i++) worker(),
    ]);

    var aggregated = aggregateHits(rawHits, keyword: trimmed);
    if (filterSourceId != null && filterSourceId.isNotEmpty) {
      aggregated = aggregated
          .where((hit) => hit.hits.any((h) => h.source.id == filterSourceId))
          .toList();
    }
    aggregated = sortHits(aggregated, sort);

    return AggregateSearchResult(
      hits: aggregated,
      failures: failures,
      searchedSourceCount: targets.length,
      page: page,
      pageCount: maxPageCount,
      sourcePageCounts: Map<String, int>.unmodifiable(sourcePageCounts),
    );
  }

  /// 按规范化标题聚合去重，保留各源命中。
  static List<AggregatedSearchHit> aggregateHits(
    List<SearchSourceHit> rawHits, {
    required String keyword,
  }) {
    final groups = <String, List<SearchSourceHit>>{};
    for (final hit in rawHits) {
      final key = TitleNormalizer.normalize(hit.summary.name);
      final bucket = key.isEmpty ? hit.summary.name.trim().toLowerCase() : key;
      groups.putIfAbsent(bucket, () => []).add(hit);
    }

    final result = <AggregatedSearchHit>[];
    groups.forEach((key, hits) {
      hits.sort((a, b) {
        final scoreCmp = TitleNormalizer.matchScore(keyword, b.summary.name)
            .compareTo(TitleNormalizer.matchScore(keyword, a.summary.name));
        if (scoreCmp != 0) return scoreCmp;
        return b.lineCount.compareTo(a.lineCount);
      });
      final primary = hits.first;
      final pic = hits
          .map((h) => h.summary.pic)
          .firstWhere((p) => p.trim().isNotEmpty, orElse: () => '');
      final remarks = hits
          .map((h) => h.summary.remarks)
          .firstWhere((r) => r.trim().isNotEmpty, orElse: () => '');
      result.add(
        AggregatedSearchHit(
          titleKey: key,
          displayName: primary.summary.name,
          pic: pic,
          remarks: remarks,
          typeName: primary.summary.typeName,
          hits: List<SearchSourceHit>.unmodifiable(hits),
          score: TitleNormalizer.matchScore(keyword, primary.summary.name),
        ),
      );
    });
    return result;
  }

  static List<AggregatedSearchHit> sortHits(
    List<AggregatedSearchHit> hits,
    SearchSortKind sort,
  ) {
    final copy = [...hits];
    switch (sort) {
      case SearchSortKind.relevance:
        copy.sort((a, b) {
          final byScore = b.score.compareTo(a.score);
          if (byScore != 0) return byScore;
          return b.sourceCount.compareTo(a.sourceCount);
        });
      case SearchSortKind.sourceCount:
        copy.sort((a, b) {
          final byCount = b.sourceCount.compareTo(a.sourceCount);
          if (byCount != 0) return byCount;
          return b.score.compareTo(a.score);
        });
      case SearchSortKind.title:
        copy.sort(
          (a, b) => a.displayName.toLowerCase().compareTo(
                b.displayName.toLowerCase(),
              ),
        );
    }
    return copy;
  }

  static int countPlayLines(String playFrom) {
    final trimmed = playFrom.trim();
    if (trimmed.isEmpty) return 0;
    return trimmed
        .split(r'$$$')
        .where((part) => part.trim().isNotEmpty)
        .length;
  }

  /// 将单源结果包装为聚合结构，便于当前源搜索复用同一套 UI。
  static AggregateSearchResult fromSingleSource({
    required VideoSource source,
    required VodPageResult page,
    required String keyword,
    SearchSortKind sort = SearchSortKind.relevance,
  }) {
    final hits = [
      for (final item in page.items)
        SearchSourceHit(
          source: source,
          summary: item,
          lineCount: countPlayLines(item.playFrom),
        ),
    ];
    return AggregateSearchResult(
      hits: sortHits(aggregateHits(hits, keyword: keyword), sort),
      failures: const [],
      searchedSourceCount: 1,
      page: page.page,
      pageCount: page.pageCount,
      sourcePageCounts: {source.id: page.pageCount},
    );
  }
}
