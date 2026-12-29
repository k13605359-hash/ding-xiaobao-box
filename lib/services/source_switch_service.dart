import '../data/models/search_models.dart';
import '../data/models/video_source.dart';
import '../data/models/vod_models.dart';
import '../data/parsers/title_normalizer.dart';
import '../data/repositories/association_repository.dart';
import 'aggregate_search_service.dart';

/// 详情页换源：跨已添加源检索同名候选，并按集数/标题跨线路对齐当前剧集。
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
    bool Function()? allowLanProvider,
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
      allowLanProvider: allowLanProvider,
    );

    final remembered = associations?.findByTitle(keyword);
    final rememberedKeys = <String>{
      if (remembered != null)
        for (final link in remembered.links)
          if (link.sourceId != currentSource.id)
            '${link.sourceId}|${link.vodId}',
    };

    final candidates = <SourceSwitchCandidate>[];
    final seen = <String>{};

    void addCandidate(
      VideoSource source,
      VodSummary summary,
      int score, {
      bool isAssociated = false,
    }) {
      final key = '${source.id}|${summary.id}';
      final associated = isAssociated || rememberedKeys.contains(key);
      final effectiveScore = associated ? (score < 96 ? 96 : score) : score;
      if (effectiveScore < minMatchScore) return;
      if (!seen.add(key)) return;
      candidates.add(
        SourceSwitchCandidate(
          source: source,
          summary: summary,
          score: effectiveScore,
          episodeHint: summary.remarks,
          isAssociated: associated,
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
          isAssociated: true,
        );
      }
    }

    candidates.sort((a, b) {
      if (a.isAssociated != b.isAssociated) {
        return a.isAssociated ? -1 : 1;
      }
      return b.score.compareTo(a.score);
    });
    return candidates;
  }

  /// 跨全部可播线路对齐当前剧集：
  /// 1. 先跨所有线路查找精确标题匹配（exactMatched = true）；
  /// 2. 其次跨所有线路查找集数匹配（exactMatched = true）；
  /// 3. 均未命中时回退至默认线路下标或首集，且 exactMatched = false（不继承旧进度）。
  static ({int lineIndex, int episodeIndex, bool exactMatched})
      resolveAlignedTarget(
    VodDetail detail, {
    required String currentTitle,
    required int currentIndex,
  }) {
    if (detail.playSources.isEmpty) {
      return (lineIndex: 0, episodeIndex: 0, exactMatched: false);
    }
    final title = currentTitle.trim();
    if (title.isNotEmpty) {
      for (var i = 0; i < detail.playSources.length; i++) {
        final line = detail.playSources[i];
        final exact = line.episodes.indexWhere(
          (ep) => ep.isDirectStream && ep.title.trim() == title,
        );
        if (exact >= 0) {
          return (lineIndex: i, episodeIndex: exact, exactMatched: true);
        }
      }
    }
    final number = TitleNormalizer.extractEpisodeNumber(title);
    if (number != null) {
      for (var i = 0; i < detail.playSources.length; i++) {
        final line = detail.playSources[i];
        final byNumber = line.episodes.indexWhere((ep) {
          if (!ep.isDirectStream) return false;
          return TitleNormalizer.extractEpisodeNumber(ep.title) == number;
        });
        if (byNumber >= 0) {
          return (lineIndex: i, episodeIndex: byNumber, exactMatched: true);
        }
      }
    }
    final fallbackLineIdx =
        detail.playSources.indexWhere((line) => line.hasPlayableEpisodes);
    final lineIndex = fallbackLineIdx >= 0 ? fallbackLineIdx : 0;
    final line = detail.playSources[lineIndex];
    if (currentIndex >= 0 &&
        currentIndex < line.episodes.length &&
        line.episodes[currentIndex].isDirectStream) {
      return (
        lineIndex: lineIndex,
        episodeIndex: currentIndex,
        exactMatched: false,
      );
    }
    final first = line.episodes.indexWhere((ep) => ep.isDirectStream);
    return (
      lineIndex: lineIndex,
      episodeIndex: first >= 0 ? first : 0,
      exactMatched: false,
    );
  }

  /// 在单条线路中对齐当前剧集：优先标题，其次集数，再次相同下标。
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
