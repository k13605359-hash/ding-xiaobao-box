import 'dart:math' as math;

import '../data/models/video_source.dart';
import '../data/models/vod_models.dart';
import '../data/parsers/category_channel_grouper.dart';
import '../data/parsers/title_normalizer.dart';
import 'vod_service.dart';

/// 排行榜五大维度。
enum RankingDimension {
  hot,
  topRated,
  chineseDrama,
  movie,
  anime,
}

extension RankingDimensionMeta on RankingDimension {
  String get label => switch (this) {
        RankingDimension.hot => '全站热播榜',
        RankingDimension.topRated => '高分口碑榜',
        RankingDimension.chineseDrama => '国剧热榜',
        RankingDimension.movie => '电影热榜',
        RankingDimension.anime => '动漫热榜',
      };
}

/// 排行榜单条聚合条目（100% 由用户已导入视频源真实接口数据实时计算）。
class RankedVodItem {
  const RankedVodItem({
    required this.rank,
    required this.item,
    required this.source,
    required this.sourceCount,
    required this.compositeScore,
    required this.maxHits,
    required this.bestScore,
    required this.isChinesePreferred,
  });

  final int rank;
  final VodSummary item;
  final VideoSource source;
  final int sourceCount;
  final double compositeScore;
  final int maxHits;
  final double bestScore;
  final bool isChinesePreferred;
}

/// 单条源拉取样本（供纯算法聚合与测试复用）。
class RankingSourceEntry {
  const RankingSourceEntry({
    required this.source,
    required this.item,
  });

  final VideoSource source;
  final VodSummary item;
}

/// 排行榜拉取与计算结果。
class RankingBoardResult {
  const RankingBoardResult({
    required this.dimension,
    required this.items,
    required this.queriedSources,
    required this.succeededSources,
    required this.usedFallbackOrder,
  });

  final RankingDimension dimension;
  final List<RankedVodItem> items;
  final int queriedSources;
  final int succeededSources;

  /// 当源接口未提供有效热度/评分（全 0）时，自动平滑降级为「多源高频 + 华语优先 + 最新更新」。
  final bool usedFallbackOrder;
}

/// 热搜榜 / 排行榜与热门搜索词服务（纯壳合规：零假数据、零第三方网页抓取）。
class RankingService {
  RankingService({required VodService vodService}) : _vodService = vodService;

  final VodService _vodService;

  static const int maxRankingItems = 30;
  static const int _maxSourcesToQuery = 6;
  static const int _maxConcurrency = 3;

  /// 从已导入源实时拉取并生成指定维度排行榜（前 30 名）。
  Future<RankingBoardResult> fetchRanking({
    required List<VideoSource> sources,
    VideoSource? activeSource,
    required RankingDimension dimension,
    required bool allowLan,
    bool Function()? allowLanProvider,
    bool forceRefresh = false,
  }) async {
    final targets = _selectTargetSources(sources, activeSource);
    if (targets.isEmpty) {
      return RankingBoardResult(
        dimension: dimension,
        items: const [],
        queriedSources: 0,
        succeededSources: 0,
        usedFallbackOrder: false,
      );
    }

    final collected = <RankingSourceEntry>[];
    var succeeded = 0;
    Object? firstError;
    var cursor = 0;

    Future<void> worker() async {
      while (true) {
        final idx = cursor;
        if (idx >= targets.length) return;
        cursor += 1;
        final source = targets[idx];
        try {
          final currentAllowLan = allowLanProvider?.call() ?? allowLan;
          final page = await _vodService.fetchPage(
            source,
            page: 1,
            allowLan: currentAllowLan,
            allowLanProvider: allowLanProvider,
            forceRefresh: forceRefresh,
            timeout: const Duration(seconds: 8),
          );
          succeeded += 1;
          for (final item in page.items) {
            collected.add(RankingSourceEntry(source: source, item: item));
          }
        } catch (e) {
          firstError ??= e;
        }
      }
    }

    final workerCount = math.min(_maxConcurrency, targets.length);
    await Future.wait([
      for (var i = 0; i < workerCount; i++) worker(),
    ]);

    if (succeeded == 0 && firstError != null) {
      throw firstError!;
    }

    final built = buildRanking(
      collected,
      dimension: dimension,
      limit: maxRankingItems,
    );
    return RankingBoardResult(
      dimension: dimension,
      items: built.items,
      queriedSources: targets.length,
      succeededSources: succeeded,
      usedFallbackOrder: built.usedFallbackOrder,
    );
  }

  /// 从已导入源实时提炼 8～12 个热门搜索词（去重、洁净片名，严守动态 allowLanProvider）。
  Future<List<String>> fetchHotKeywords({
    required List<VideoSource> sources,
    VideoSource? activeSource,
    required bool allowLan,
    bool Function()? allowLanProvider,
    int limit = 10,
  }) async {
    final targets = _selectTargetSources(sources, activeSource, maxCount: 3);
    if (targets.isEmpty) return const [];

    final collected = <RankingSourceEntry>[];
    await Future.wait([
      for (final source in targets)
        () async {
          try {
            final currentAllowLan = allowLanProvider?.call() ?? allowLan;
            final page = await _vodService.fetchPage(
              source,
              page: 1,
              allowLan: currentAllowLan,
              allowLanProvider: allowLanProvider,
              timeout: const Duration(seconds: 6),
            );
            for (final item in page.items) {
              collected.add(RankingSourceEntry(source: source, item: item));
            }
          } catch (_) {
            // 热门词静默容错，不阻断搜索主流程。
          }
        }(),
    ]);

    if (collected.isEmpty) return const [];
    final ranked = buildRanking(
      collected,
      dimension: RankingDimension.hot,
      limit: 24,
    );
    return extractHotKeywords(
      ranked.items.map((e) => e.item),
      limit: limit,
    );
  }

  /// 纯函数聚合与打分算法（支持单元测试直接校验全 0 降级、多源加权、华语轻加权与高分排序）。
  static ({List<RankedVodItem> items, bool usedFallbackOrder}) buildRanking(
    List<RankingSourceEntry> entries, {
    required RankingDimension dimension,
    int limit = maxRankingItems,
  }) {
    if (entries.isEmpty || limit <= 0) {
      return (items: const [], usedFallbackOrder: false);
    }

    // 1. 按维度过滤（若国剧热榜过少则放宽至剧集，绝不无故空榜）
    var filtered =
        entries.where((e) => _matchesDimension(e.item, dimension)).toList();
    if (filtered.isEmpty && dimension == RankingDimension.chineseDrama) {
      filtered = entries
          .where((e) =>
              CategoryChannelGrouper.inferChannel(e.item.typeName) ==
              BrowseChannel.series)
          .toList();
    }
    if (filtered.isEmpty &&
        (dimension == RankingDimension.hot ||
            dimension == RankingDimension.topRated)) {
      filtered = List<RankingSourceEntry>.of(entries);
    }
    if (filtered.isEmpty) {
      return (items: const [], usedFallbackOrder: false);
    }

    // 2. 跨源合并时区分年份和频道，避免同名翻拍或电影、剧集混用评分。
    final buckets = <(String, String, BrowseChannel?), _RankBucket>{};
    for (final entry in filtered) {
      final norm = TitleNormalizer.normalize(entry.item.name);
      final key = (
        norm.isNotEmpty ? norm : '${entry.source.id}:${entry.item.id}',
        entry.item.vodYear.trim(),
        CategoryChannelGrouper.inferChannel(entry.item.typeName),
      );
      final bucket = buckets.putIfAbsent(key, () => _RankBucket(entry));
      bucket.add(entry);
    }

    final bucketList = buckets.values.toList();
    final hasAnyHits = bucketList.any((b) => b.maxHits > 0);
    final hasAnyScore = bucketList.any((b) => b.bestScore > 0);
    final usedFallback = switch (dimension) {
      RankingDimension.topRated => !hasAnyScore,
      _ => !hasAnyHits,
    };

    // 3. 计算综合热度分：有效 vodHits 加权 + 跨源次数 + 华语轻加权 + 最新更新时间
    final scored = <({
      _RankBucket bucket,
      double compositeScore,
    })>[];
    for (final b in bucketList) {
      final hitsPart =
          b.maxHits > 0 ? math.log(1 + b.maxHits) * 14.0 : 0.0;
      final crossSourcePart = (b.sourceIds.length - 1) * 35.0;
      final chinesePart = b.isChinesePreferred ? 18.0 : 0.0;
      final scorePart = b.bestScore > 0 ? b.bestScore * 4.0 : 0.0;
      final recencyPart = _recencyScore(b.bestTime);
      final composite =
          hitsPart + crossSourcePart + chinesePart + scorePart + recencyPart;
      scored.add((bucket: b, compositeScore: composite));
    }

    scored.sort((a, b) {
      if (dimension == RankingDimension.topRated && hasAnyScore) {
        final aHas = a.bucket.bestScore > 0;
        final bHas = b.bucket.bestScore > 0;
        if (aHas != bHas) return bHas ? 1 : -1;
        final sc = b.bucket.bestScore.compareTo(a.bucket.bestScore);
        if (sc != 0) return sc;
      }
      final comp = b.compositeScore.compareTo(a.compositeScore);
      if (comp != 0) return comp;
      final timeCmp = b.bucket.bestTime.compareTo(a.bucket.bestTime);
      if (timeCmp != 0) return timeCmp;
      return a.bucket.primary.item.name.compareTo(b.bucket.primary.item.name);
    });

    final top = scored.take(limit).toList();
    final ranked = <RankedVodItem>[
      for (var i = 0; i < top.length; i++)
        RankedVodItem(
          rank: i + 1,
          item: top[i].bucket.primary.item,
          source: top[i].bucket.primary.source,
          sourceCount: top[i].bucket.sourceIds.length,
          compositeScore: top[i].compositeScore,
          maxHits: top[i].bucket.maxHits,
          bestScore: top[i].bucket.bestScore,
          isChinesePreferred: top[i].bucket.isChinesePreferred,
        ),
    ];

    return (items: ranked, usedFallbackOrder: usedFallback);
  }

  /// 从片名集合中提炼去重后的干净热门搜索词（8～12 个）。
  static List<String> extractHotKeywords(
    Iterable<VodSummary> items, {
    int limit = 10,
  }) {
    final result = <String>[];
    final seen = <String>{};
    for (final item in items) {
      if (result.length >= limit) break;
      var title = item.name.trim();
      if (title.isEmpty) continue;
      title = title
          .replaceFirst(
            RegExp(
              r'\s*[（(\[【](?:高清|超清|蓝光|国语|粤语|中字|4K|1080P|TC|TS|抢先版|完结).*?[）)\]】]\s*$',
              caseSensitive: false,
            ),
            '',
          )
          .trim();
      if (title.length < 2 || title.length > 18) continue;
      final norm = TitleNormalizer.normalize(title);
      if (norm.isEmpty || !seen.add(norm)) continue;
      result.add(title);
    }
    return List<String>.unmodifiable(result);
  }

  static bool _matchesDimension(VodSummary item, RankingDimension dimension) {
    return switch (dimension) {
      RankingDimension.hot || RankingDimension.topRated => true,
      RankingDimension.chineseDrama => _isChineseDrama(item),
      RankingDimension.movie =>
        CategoryChannelGrouper.inferChannel(item.typeName) ==
            BrowseChannel.movies,
      RankingDimension.anime =>
        CategoryChannelGrouper.inferChannel(item.typeName) ==
            BrowseChannel.anime,
    };
  }

  static bool _isChineseDrama(VodSummary item) {
    final ch = CategoryChannelGrouper.inferChannel(item.typeName);
    if (ch != BrowseChannel.series) return false;
    return CategoryChannelGrouper.isChinesePreferredItem(item);
  }

  static double _recencyScore(String timeText) {
    final trimmed = timeText.trim();
    if (trimmed.isEmpty) return 0.0;
    final parsed = DateTime.tryParse(trimmed.replaceFirst(' ', 'T'));
    if (parsed == null) return 4.0;
    final days = DateTime.now().difference(parsed).inDays.abs();
    if (days <= 3) return 22.0;
    if (days <= 14) return 16.0;
    if (days <= 45) return 10.0;
    if (days <= 180) return 5.0;
    return 1.0;
  }

  static List<VideoSource> _selectTargetSources(
    List<VideoSource> sources,
    VideoSource? activeSource, {
    int maxCount = _maxSourcesToQuery,
  }) {
    if (sources.isEmpty) return const [];
    final ordered = <VideoSource>[];
    final seen = <String>{};
    if (activeSource != null &&
        sources.any((s) => s.id == activeSource.id) &&
        seen.add(activeSource.id)) {
      ordered.add(activeSource);
    }
    for (final s in sources) {
      if (ordered.length >= maxCount) break;
      if (seen.add(s.id)) ordered.add(s);
    }
    return ordered;
  }
}

class _RankBucket {
  _RankBucket(RankingSourceEntry first)
      : primary = first,
        maxHits = first.item.vodHits,
        bestScore = first.item.vodScore,
        bestTime = first.item.time,
        isChinesePreferred =
            CategoryChannelGrouper.isChinesePreferredItem(first.item) {
    sourceIds.add(first.source.id);
  }

  RankingSourceEntry primary;
  final Set<String> sourceIds = <String>{};
  int maxHits;
  double bestScore;
  String bestTime;
  bool isChinesePreferred;

  void add(RankingSourceEntry entry) {
    sourceIds.add(entry.source.id);
    if (entry.item.vodHits > maxHits) maxHits = entry.item.vodHits;
    if (entry.item.vodScore > bestScore) bestScore = entry.item.vodScore;
    if (entry.item.time.compareTo(bestTime) > 0) bestTime = entry.item.time;
    if (!isChinesePreferred &&
        CategoryChannelGrouper.isChinesePreferredItem(entry.item)) {
      isChinesePreferred = true;
    }

    final curHasPic = primary.item.pic.trim().isNotEmpty;
    final nextHasPic = entry.item.pic.trim().isNotEmpty;
    if (!curHasPic && nextHasPic) {
      primary = entry;
    } else if (curHasPic == nextHasPic &&
        entry.item.vodScore > primary.item.vodScore) {
      primary = entry;
    }
  }
}
