import 'video_source.dart';
import 'vod_models.dart';

/// 搜索范围：全部源聚合 / 仅当前源 / 按标签或多选手动源。
enum SearchScopeKind { allSources, currentSource, selectedSources }

/// 聚合搜索排序。
enum SearchSortKind { relevance, sourceCount, title }

/// 单条来源命中（同一作品在某个源上的摘要）。
class SearchSourceHit {
  const SearchSourceHit({
    required this.source,
    required this.summary,
    required this.lineCount,
  });

  final VideoSource source;
  final VodSummary summary;
  final int lineCount;
}

/// 按规范化标题聚合后的搜索结果。
class AggregatedSearchHit {
  const AggregatedSearchHit({
    required this.titleKey,
    required this.displayName,
    required this.pic,
    required this.remarks,
    required this.typeName,
    required this.hits,
    required this.score,
  });

  final String titleKey;
  final String displayName;
  final String pic;
  final String remarks;
  final String typeName;
  final List<SearchSourceHit> hits;
  final int score;

  int get sourceCount => hits.map((h) => h.source.id).toSet().length;
  int get totalLineCount =>
      hits.fold<int>(0, (sum, hit) => sum + hit.lineCount);

  SearchSourceHit get primary => hits.first;

  VodSummary toSummary() => VodSummary(
        id: primary.summary.id,
        name: displayName,
        typeId: primary.summary.typeId,
        typeName: typeName.isNotEmpty ? typeName : primary.summary.typeName,
        pic: pic,
        remarks: remarks,
        time: primary.summary.time,
        playFrom: primary.summary.playFrom,
        vodEn: primary.summary.vodEn,
      );

  String get sourceLabel {
    if (hits.isEmpty) return '';
    final uniqueSources = sourceCount;
    if (uniqueSources == 1) {
      final hit = hits.first;
      if (hits.length == 1) {
        final lines = hit.lineCount > 0 ? ' · ${hit.lineCount} 线路' : '';
        return '${hit.source.name}$lines';
      }
      return '${hit.source.name} · ${hits.length} 条匹配';
    }
    return '$uniqueSources 个来源 · $totalLineCount 线路';
  }
}

/// 单源搜索失败记录（失败隔离，不影响其他源）。
class SourceSearchFailure {
  const SourceSearchFailure({
    required this.sourceId,
    required this.sourceName,
    required this.message,
  });

  final String sourceId;
  final String sourceName;
  final String message;
}

/// 一次聚合搜索的完整结果。
class AggregateSearchResult {
  const AggregateSearchResult({
    required this.hits,
    required this.failures,
    required this.searchedSourceCount,
    required this.page,
    required this.pageCount,
    this.sourcePageCounts = const {},
  });

  final List<AggregatedSearchHit> hits;
  final List<SourceSearchFailure> failures;
  final int searchedSourceCount;
  final int page;
  final int pageCount;
  final Map<String, int> sourcePageCounts;

  bool get hasFailures => failures.isNotEmpty;
}

/// 换源候选。
class SourceSwitchCandidate {
  const SourceSwitchCandidate({
    required this.source,
    required this.summary,
    required this.score,
    this.episodeHint = '',
    this.isAssociated = false,
  });

  final VideoSource source;
  final VodSummary summary;
  final int score;
  final String episodeHint;
  final bool isAssociated;
}
