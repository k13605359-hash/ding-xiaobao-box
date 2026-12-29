import '../data/models/search_models.dart';
import '../data/models/video_source.dart';
import '../data/models/vod_models.dart';
import '../data/parsers/title_normalizer.dart';
import '../data/repositories/association_repository.dart';
import 'aggregate_search_service.dart';

/// 详情页换源：跨已添加源检索同名候选，并按集数/标题对齐当前剧集。
class SourceSwitchService {
  SourceSwitchService({
    required this.aggregateSearch,
    this.associations,
  });

  final AggregateSearchService aggregateSearch;
  final AssociationRepository? associations;

  static const int minMatchScore = 70;

  Future<List<SourceSwitchCandidate>> findCandidates({
    required List<VideoSource> sources,
    required VideoSource currentSource,
    required String title,
    required bool allowLan,
  }) async {
    final keyword = title.trim();
    if (keyword.isEmpty) return const [];

    final others = sources
        .where((s) => s.id != currentSource.id)
        .toList(growable: false);
    final result = await aggregateSearch.search(
      sources: others,
      keyword: keyword,
      allowLan: allowLan,
    );

    final candidates = <SourceSwitchCandidate>[];
    final seen = <String>{};

    void addCandidate(VideoSource source, VodSummary summary, int score) {
      if (score < minMatchScore) return;
      final key = '${source.id}|${summary.id}';
      if (!seen.add(key)) return;
      candidates.add(
        SourceSwitchCandidate(
          source: source,
          summary: summary,
          score: score,
          episodeHint: summary.remarks,
        ),
      );
    }

    for (final hit in result.hits) {
      for (final sourceHit in hit.hits) {
        addCandidate(
          sourceHit.source,
          sourceHit.summary,
          TitleNormalizer.matchScore(keyword, sourceHit.summary.name),
        );
      }
    }

    final remembered = associations?.findByTitle(keyword);
    if (remembered != null) {
      for (final link in remembered.links) {
        if (link.sourceId == currentSource.id) continue;
        VideoSource? source;
        for (final item in sources) {
          if (item.id == link.sourceId) {
            source = item;
            break;
          }
        }
        if (source == null) continue;
        addCandidate(
          source,
          VodSummary(
            id: link.vodId,
            name: link.vodName.isEmpty ? keyword : link.vodName,
            typeId: '',
          ),
          96,
        );
      }
    }

    candidates.sort((a, b) => b.score.compareTo(a.score));
    return candidates;
  }

  /// 在新线路中对齐当前剧集：优先标题，其次集数，再次相同下标。
  static int resolveAlignedEpisodeIndex({
    required PlaySource line,
    required String currentTitle,
    required int currentIndex,
  }) {
    if (line.episodes.isEmpty) return 0;
    final title = currentTitle.trim();
    if (title.isNotEmpty) {
      final exact = line.episodes.indexWhere(
        (ep) => ep.isDirectStream && ep.title.trim() == title,
      );
      if (exact >= 0) return exact;
    }
    final number = TitleNormalizer.extractEpisodeNumber(title);
    if (number != null) {
      final byNumber = line.episodes.indexWhere((ep) {
        if (!ep.isDirectStream) return false;
        return TitleNormalizer.extractEpisodeNumber(ep.title) == number;
      });
      if (byNumber >= 0) return byNumber;
    }
    if (currentIndex >= 0 &&
        currentIndex < line.episodes.length &&
        line.episodes[currentIndex].isDirectStream) {
      return currentIndex;
    }
    final first = line.episodes.indexWhere((ep) => ep.isDirectStream);
    return first >= 0 ? first : 0;
  }
}
