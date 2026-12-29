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
    this.autoCheckCooldown = const Duration(minutes: 10),
  });

  final VodService vodService;
  final FollowRepository follows;
  final SourceRepository sources;
  final int concurrency;
  final Duration autoCheckCooldown;

  DateTime? _lastAutoCheckAt;

  bool shouldAutoCheck({DateTime? now}) {
    final current = now ?? DateTime.now();
    final last = _lastAutoCheckAt;
    if (last == null) return true;
    return current.difference(last) >= autoCheckCooldown;
  }

  void markAutoChecked([DateTime? now]) {
    _lastAutoCheckAt = now ?? DateTime.now();
  }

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
    var playableCount = 0;
    var latestTitle = '';
    var latestId = '';
    for (final line in detail.playSources) {
      if (line.episodes.length > playableCount) {
        playableCount = line.episodes.length;
        final last = line.episodes.isEmpty ? null : line.episodes.last;
        latestTitle = last?.title ?? '';
        latestId = last?.resumeId ?? '';
      }
    }
    // 只有真正存在可播剧集时才参考备注集数；无任何剧集（0 集预告）时严格保持 0，
    // 防止备注写「全12集」导致首集上线 0→1 时漏报更新（P1-I）。
    var count = playableCount;
    if (playableCount > 0) {
      final fromRemarks = TitleNormalizer.extractKnownEpisodeCount(
        detail.remarks,
        fallback: playableCount,
      );
      if (fromRemarks > count) {
        count = fromRemarks;
      }
    }
    return (
      episodeCount: count,
      latestTitle: latestTitle,
      latestId: latestId,
    );
  }

  /// 比较本地基线与最新详情，判断是否有新集：
  /// - 0 → 1（首集上线）：判定为有更新；
  /// - 3 → 2（源站删集/线路收缩）：绝不误报；
  /// - 同集数时仅在最新一集标识变化且未回退集号时判定更新。
  static bool detectUpdate(FollowEntry baseline, VodDetail detail) {
    final stats = inspectDetail(detail);
    if (stats.episodeCount < baseline.knownEpisodeCount) {
      return false;
    }
    if (baseline.knownEpisodeCount == 0 && stats.episodeCount > 0) {
      return true;
    }
    if (stats.episodeCount > baseline.knownEpisodeCount) {
      return true;
    }
    if (stats.episodeCount == 0) {
      return false;
    }
    final prevNum =
        TitleNormalizer.extractEpisodeNumber(baseline.latestEpisodeTitle);
    final nextNum = TitleNormalizer.extractEpisodeNumber(stats.latestTitle);
    if (prevNum != null && nextNum != null && nextNum < prevNum) {
      return false;
    }
    if (baseline.latestEpisodeId.isNotEmpty &&
        stats.latestId.isNotEmpty &&
        stats.latestId != baseline.latestEpisodeId) {
      return true;
    }
    if (baseline.latestEpisodeTitle.isNotEmpty &&
        stats.latestTitle.isNotEmpty &&
        stats.latestTitle != baseline.latestEpisodeTitle) {
      return true;
    }
    return false;
  }

  Future<FollowCheckReport> checkAll({
    required bool allowLan,
    bool Function()? allowLanProvider,
  }) async {
    final items = follows.items;
    if (items.isEmpty) {
      return const FollowCheckReport(checked: 0, updated: 0, failed: 0);
    }

    final startSnapshots = <String,
        ({
          int count,
          String latestId,
          String latestTitle,
          bool hasUpdate,
        })>{
      for (final e in items)
        e.key: (
          count: e.knownEpisodeCount,
          latestId: e.latestEpisodeId,
          latestTitle: e.latestEpisodeTitle,
          hasUpdate: e.hasUpdate,
        ),
    };

    var checked = 0;
    var failed = 0;
    var cursor = 0;
    final workers = concurrency.clamp(1, 6);
    final fetched =
        <String, ({VodDetail detail, DateTime checkedAt})>{};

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
        final effectiveAllowLan = allowLanProvider?.call() ?? allowLan;
        try {
          final detail = await vodService.fetchDetail(
            source,
            entry.toSummary(),
            allowLan: effectiveAllowLan,
            allowLanProvider: allowLanProvider,
          );
          fetched[entry.key] = (detail: detail, checkedAt: DateTime.now());
        } catch (_) {
          failed += 1;
        }
        checked += 1;
      }
    }

    await Future.wait([
      for (var i = 0; i < workers && i < items.length; i++) worker(),
    ]);

    var updated = 0;
    if (fetched.isNotEmpty) {
      await follows.applyCheckUpdates((current) {
        final hit = fetched[current.key];
        if (hit == null) return null;
        final detail = hit.detail;
        final stats = inspectDetail(detail);
        final start = startSnapshots[current.key];
        // 检查期间若详情页已经把当前条目的已读基线推进（或已读清空红点），绝不允许较旧检查倒退覆盖（P1-I）。
        final advancedDuringCheck = start != null &&
            (current.knownEpisodeCount > start.count ||
                current.latestEpisodeId != start.latestId ||
                current.latestEpisodeTitle != start.latestTitle ||
                (start.hasUpdate && !current.hasUpdate));
        final hasNewUpdate = detectUpdate(current, detail);
        if (advancedDuringCheck && !hasNewUpdate) {
          return current.copyWith(lastCheckedAt: hit.checkedAt);
        }
        if (hasNewUpdate) {
          updated += 1;
        }
        // 已读基线绝不倒退（防止旧缓存结果把 3 集盖回 2 集导致下次误亮红点）。
        final keepBaseline = hasNewUpdate ||
            stats.episodeCount < current.knownEpisodeCount;
        return current.copyWith(
          vodName: detail.name,
          pic: detail.pic.isNotEmpty ? detail.pic : current.pic,
          remarks: keepBaseline ? current.remarks : detail.remarks,
          knownEpisodeCount:
              keepBaseline ? current.knownEpisodeCount : stats.episodeCount,
          latestEpisodeTitle:
              keepBaseline ? current.latestEpisodeTitle : stats.latestTitle,
          latestEpisodeId:
              keepBaseline ? current.latestEpisodeId : stats.latestId,
          hasUpdate: hasNewUpdate || current.hasUpdate,
          lastCheckedAt: hit.checkedAt,
        );
      });
    }

    return FollowCheckReport(
      checked: checked,
      updated: updated,
      failed: failed,
    );
  }
}
