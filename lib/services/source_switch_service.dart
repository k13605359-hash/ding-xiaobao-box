import '../core/security/security_guard.dart';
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

  static int? _parseSeasonNumber(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final arabic = int.tryParse(trimmed);
    if (arabic != null) return arabic;
    const digits = <String, int>{
      '零': 0,
      '〇': 0,
      '一': 1,
      '二': 2,
      '两': 2,
      '三': 3,
      '四': 4,
      '五': 5,
      '六': 6,
      '七': 7,
      '八': 8,
      '九': 9,
    };
    var total = 0;
    var current = 0;
    for (final rune in trimmed.runes) {
      final ch = String.fromCharCode(rune);
      if (digits.containsKey(ch)) {
        current = digits[ch]!;
      } else if (ch == '十') {
        total += (current == 0 ? 1 : current) * 10;
        current = 0;
      } else if (ch == '百') {
        total += (current == 0 ? 1 : current) * 100;
        current = 0;
      } else {
        return null;
      }
    }
    final result = total + current;
    return result > 0 ? result : null;
  }

  /// 提取剧集标题中的分篇/上下/季次/特典限定词（如 上/下/前/后/第2季/第二季/S02E05/S02EP05/番外/SP），
  /// 季次、特典与上下篇三类限定词彼此独立提取并组合，
  /// 防止将「S02EP05」「SP01 第01集（上）」「第08集（下）」误匹配而错误继承进度（P1-H）。
  static String _extractEpisodeQualifier(String raw) {
    final lower = raw.trim().toLowerCase();
    if (lower.isEmpty) return '';
    final tokens = <String>[];

    // 1) 季次限定词：支持 第2季 / 第二季 / Season 2 / S02E05 / S02EP05
    final seasonCn =
        RegExp(r'第\s*([一二三四五六七八九十百零〇两\d]+)\s*季').firstMatch(lower);
    if (seasonCn != null) {
      final n = _parseSeasonNumber(seasonCn.group(1)!);
      tokens.add('s${n ?? seasonCn.group(1)}');
    } else {
      final seasonCompact = RegExp(
        r'(?:^|[^a-z])(?:season\s*|s)0*(\d{1,2})(?=ep?\d|[^a-z0-9]|$)',
      ).firstMatch(lower);
      if (seasonCompact != null) {
        tokens.add(
          's${int.tryParse(seasonCompact.group(1)!) ?? seasonCompact.group(1)}',
        );
      }
    }

    // 2) 特典/番外限定词（独立检查，绝不被末尾「（上）/（下）」掩盖）
    final specialMatch = RegExp(
      r'(?:^|[^a-z])(ova|oad|sp)(?=\d|[^a-z]|$)|(番外|特别篇|剧场版|彩蛋|预告)',
    ).firstMatch(lower);
    if (specialMatch != null) {
      tokens.add(specialMatch.group(1) ?? specialMatch.group(2)!);
    }

    // 3) 分篇/上下限定词
    final partBracket = RegExp(
      r'[（(\[【\s\-_]*(上|中|下|前篇|后篇|上篇|下篇|前|后|part\s*\d+|pt\.?\s*\d+)[）)\]】]*$',
    ).firstMatch(lower);
    if (partBracket != null) {
      var p = partBracket.group(1)!.replaceAll(RegExp(r'\s+'), '');
      if (p == '上篇' || p == '前篇' || p == '前') p = '上';
      if (p == '下篇' || p == '后篇' || p == '后') p = '下';
      tokens.add(p);
    }

    return tokens.join('|');
  }

  static bool _qualifiersCompatible(String a, String b) {
    final qa = _extractEpisodeQualifier(a);
    final qb = _extractEpisodeQualifier(b);
    return qa == qb;
  }

  /// 跨全部可播线路对齐当前剧集：
  /// 1. 先跨所有线路查找精确标题匹配（exactMatched = true）；
  /// 2. 其次跨所有线路查找集数匹配（要求分篇/季次限定词一致，防上下篇误配）；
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
          if (TitleNormalizer.extractEpisodeNumber(ep.title) != number) {
            return false;
          }
          return _qualifiersCompatible(title, ep.title);
        });
        if (byNumber >= 0) {
          return (lineIndex: i, episodeIndex: byNumber, exactMatched: true);
        }
      }
    }
    var fallbackLineIdx = -1;
    var bestScore = -1;
    for (var i = 0; i < detail.playSources.length; i++) {
      final line = detail.playSources[i];
      if (!line.hasPlayableEpisodes) continue;
      var score = -1;
      for (final ep in line.episodes) {
        if (!ep.isDirectStream) continue;
        final s = SecurityGuard.directStreamPriorityScore(
          ep.url,
          lineName: line.name,
        );
        if (s > score) score = s;
        if (score >= 120) break;
      }
      if (score > bestScore) {
        bestScore = score;
        fallbackLineIdx = i;
      }
    }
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

  /// 在单条目标线路中对齐剧集并区分是否精确命中（供同片切线无缝续播使用）。
  static ({int episodeIndex, bool exactMatched})? alignEpisodeInLine(
    PlaySource line, {
    required String currentTitle,
    required int currentIndex,
  }) {
    if (!line.hasPlayableEpisodes) return null;
    final title = currentTitle.trim();
    if (title.isNotEmpty) {
      final exact = line.episodes.indexWhere(
        (ep) => ep.isDirectStream && ep.title.trim() == title,
      );
      if (exact >= 0) {
        return (episodeIndex: exact, exactMatched: true);
      }
    }
    final number = TitleNormalizer.extractEpisodeNumber(title);
    if (number != null) {
      final byNumber = line.episodes.indexWhere((ep) {
        if (!ep.isDirectStream) return false;
        if (TitleNormalizer.extractEpisodeNumber(ep.title) != number) {
          return false;
        }
        return _qualifiersCompatible(title, ep.title);
      });
      if (byNumber >= 0) {
        return (episodeIndex: byNumber, exactMatched: true);
      }
    }
    if (currentIndex >= 0 &&
        currentIndex < line.episodes.length &&
        line.episodes[currentIndex].isDirectStream) {
      return (episodeIndex: currentIndex, exactMatched: false);
    }
    final first = line.episodes.indexWhere((ep) => ep.isDirectStream);
    return first >= 0 ? (episodeIndex: first, exactMatched: false) : null;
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
