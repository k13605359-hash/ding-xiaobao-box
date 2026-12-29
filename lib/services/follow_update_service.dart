import '../data/models/library_models.dart';
import '../data/models/vod_models.dart';
import '../data/parsers/title_normalizer.dart';
import '../data/repositories/library_repository.dart';
import '../data/repositories/source_repository.dart';
import 'vod_service.dart';

/// 追更检查结果。
class FollowCheckReport {
  const FollowCheckReport({
    required this.checked,
    required this.updated,
    required this.failed,
  });

  final int checked;
  final int updated;
  final int failed;

  String get summary {
    if (checked == 0) return '当前没有追更作品。';
    return '已检查 $checked 部：发现更新 $updated 部'
        '${failed > 0 ? '，失败 $failed 部' : ''}。';
  }
}

/// 追更更新检测：拉取详情后比较总集数 / 最新剧集标识。
class FollowUpdateService {
  FollowUpdateService({
    required this.vodService,
    required this.follows,
    required this.sources,
    this.concurrency = 3,
  });

  final VodService vodService;
  final FollowRepository follows;
  final SourceRepository sources;
  final int concurrency;

  /// 根据详情快照生成追更基线。
  static FollowEntry snapshotFromDetail({
    required String sourceId,
    required String sourceName,
    required VodDetail detail,
    DateTime? addedAt,
  }) {
    final stats = inspectDetail(detail);
    return FollowEntry(
      sourceId: sourceId,
      sourceName: sourceName,
      vodId: detail.id,
      vodName: detail.name,
      pic: detail.pic,
      typeId: detail.typeId,
      typeName: detail.typeName,
      remarks: detail.remarks,
      knownEpisodeCount: stats.episodeCount,
      latestEpisodeTitle: stats.latestTitle,
      latestEpisodeId: stats.latestId,
      addedAt: addedAt ?? DateTime.now(),
    );
  }

  static ({int episodeCount, String latestTitle, String latestId}) inspectDetail(
    VodDetail detail,
  ) {
    var count = 0;
    var latestTitle = '';
    var latestId = '';
    for (final line in detail.playSources) {
      if (line.episodes.length > count) {
        count = line.episodes.length;
        final last = line.episodes.isEmpty ? null : line.episodes.last;
        latestTitle = last?.title ?? '';
        latestId = last?.resumeId ?? '';
      }
    }
    final fromRemarks = TitleNormalizer.extractKnownEpisodeCount(
      detail.remarks,
      fallback: count,
    );
    if (fromRemarks > count) {
      count = fromRemarks;
    }
    return (
      episodeCount: count,
      latestTitle: latestTitle,
      latestId: latestId,
    );
  }

  /// 比较本地基线与最新详情，判断是否有新集。
  static bool detectUpdate(FollowEntry baseline, VodDetail detail) {
    final stats = inspectDetail(detail);
    if (stats.episodeCount > baseline.knownEpisodeCount &&
        baseline.knownEpisodeCount > 0) {
      return true;
    }
    if (baseline.latestEpisodeId.isNotEmpty &&
        stats.latestId.isNotEmpty &&
        stats.latestId != baseline.latestEpisodeId) {
      return true;
    }
    if (baseline.latestEpisodeTitle.isNotEmpty &&
        stats.latestTitle.isNotEmpty &&
        stats.latestTitle != baseline.latestEpisodeTitle &&
        stats.episodeCount >= baseline.knownEpisodeCount) {
      return true;
    }
    final remarksCount = TitleNormalizer.extractKnownEpisodeCount(
      detail.remarks,
    );
    if (remarksCount > baseline.knownEpisodeCount &&
        baseline.knownEpisodeCount > 0) {
      return true;
    }
    return false;
  }

  Future<FollowCheckReport> checkAll({required bool allowLan}) async {
    final items = follows.items;
    if (items.isEmpty) {
      return const FollowCheckReport(checked: 0, updated: 0, failed: 0);
    }

    var checked = 0;
    var updated = 0;
    var failed = 0;
    var cursor = 0;
    final workers = concurrency.clamp(1, 6);

    Future<void> worker() async {
      while (true) {
        final idx = cursor;
        if (idx >= items.length) return;
        cursor += 1;
        final entry = items[idx];
        final source = sources.findById(entry.sourceId);
        if (source == null) {
          failed += 1;
          checked += 1;
          continue;
        }
        try {
          final detail = await vodService.fetchDetail(
            source,
            entry.toSummary(),
            allowLan: allowLan,
          );
          final stats = inspectDetail(detail);
          final hasUpdate = detectUpdate(entry, detail);
          if (!follows.contains(entry.key)) {
            checked += 1;
            continue;
          }
          await follows.upsert(
            entry.copyWith(
              vodName: detail.name,
              pic: detail.pic.isNotEmpty ? detail.pic : entry.pic,
              remarks: detail.remarks,
              knownEpisodeCount: hasUpdate
                  ? entry.knownEpisodeCount
                  : stats.episodeCount,
              latestEpisodeTitle: hasUpdate
                  ? entry.latestEpisodeTitle
                  : stats.latestTitle,
              latestEpisodeId:
                  hasUpdate ? entry.latestEpisodeId : stats.latestId,
              hasUpdate: hasUpdate || entry.hasUpdate,
              lastCheckedAt: DateTime.now(),
            ),
          );
          if (hasUpdate) updated += 1;
        } catch (_) {
          failed += 1;
        }
        checked += 1;
      }
    }

    await Future.wait([
      for (var i = 0; i < workers && i < items.length; i++) worker(),
    ]);

    return FollowCheckReport(
      checked: checked,
      updated: updated,
      failed: failed,
    );
  }
}
