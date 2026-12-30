import '../../core/security/security_guard.dart';
import 'vod_models.dart';

/// 历史/收藏条目的统一主键（源 ID + 影片 ID）。
abstract final class LibraryKeys {
  static String of(String sourceId, String vodId) => '$sourceId|$vodId';
}

String _str(Object? v, {int maxLength = 2048}) {
  final s = v?.toString().trim() ?? '';
  return s.length > maxLength ? s.substring(0, maxLength) : s;
}

int _int(Object? v) {
  if (v is int) return v < 0 ? 0 : v;
  if (v is num) return v < 0 ? 0 : v.toInt();
  final parsed = int.tryParse(v?.toString() ?? '');
  return (parsed == null || parsed < 0) ? 0 : parsed;
}

DateTime _date(Object? v) =>
    DateTime.tryParse(v?.toString() ?? '') ??
    DateTime.fromMillisecondsSinceEpoch(0);

/// 单部影片的观看进度（断点续播）。
class WatchHistoryEntry {
  static const int maxWatchedEpisodeIds = 300;

  const WatchHistoryEntry({
    required this.sourceId,
    required this.sourceName,
    required this.vodId,
    required this.vodName,
    this.pic = '',
    this.typeId = '',
    this.typeName = '',
    required this.lineIndex,
    this.lineName = '',
    required this.episodeIndex,
    this.episodeTitle = '',
    this.episodeId = '',
    this.positionMs = 0,
    this.durationMs = 0,
    required this.updatedAt,
    this.watchedEpisodeIds = const [],
    this.completedCurrentEpisode = false,
    this.nextEpisodeTitle = '',
    this.nextEpisodeId = '',
    this.nextEpisodeIndex,
  });

  final String sourceId;
  final String sourceName;
  final String vodId;
  final String vodName;
  final String pic;
  final String typeId;
  final String typeName;
  final int lineIndex;
  final String lineName;
  final int episodeIndex;
  final String episodeTitle;
  final String episodeId;
  final int positionMs;
  final int durationMs;
  final DateTime updatedAt;
  final List<String> watchedEpisodeIds;
  final bool completedCurrentEpisode;
  final String nextEpisodeTitle;
  final String nextEpisodeId;
  final int? nextEpisodeIndex;

  bool isEpisodeWatched(String resumeId) =>
      resumeId.isNotEmpty && watchedEpisodeIds.contains(resumeId);

  bool get hasNextEpisode =>
      nextEpisodeTitle.isNotEmpty || nextEpisodeIndex != null;

  /// 规范化已看剧集 ID 列表：去重保序，仅保留最近 300 条防持久化膨胀。
  static List<String> normalizeWatchedEpisodeIds(Iterable<String> raw) {
    final ordered = <String>[];
    final seen = <String>{};
    for (final item in raw) {
      final clean = _str(item, maxLength: 64);
      if (clean.isEmpty) continue;
      if (seen.add(clean)) {
        ordered.add(clean);
      } else {
        ordered.remove(clean);
        ordered.add(clean);
      }
    }
    if (ordered.length > maxWatchedEpisodeIds) {
      return List<String>.unmodifiable(
        ordered.sublist(ordered.length - maxWatchedEpisodeIds),
      );
    }
    return List<String>.unmodifiable(ordered);
  }

  String get key => LibraryKeys.of(sourceId, vodId);
  Duration get position => Duration(milliseconds: positionMs);
  Duration get duration => Duration(milliseconds: durationMs);

  double get progress {
    if (durationMs <= 0) return 0;
    return (positionMs / durationMs).clamp(0.0, 1.0);
  }

  /// 已基本看完（剩余不足 15 秒或进度 ≥ 97%），不再续播。
  bool get isFinished =>
      durationMs > 0 &&
      (positionMs >= durationMs - 15000 || progress >= 0.97);

  /// 是否值得续播（已看超过 5 秒且未看完）。
  bool get canResume => positionMs > 5000 && !isFinished;

  VodSummary toSummary() => VodSummary(
        id: vodId,
        name: vodName,
        typeId: typeId,
        typeName: typeName,
        pic: pic,
      );

  WatchHistoryEntry copyWith({
    int? lineIndex,
    String? lineName,
    int? episodeIndex,
    String? episodeTitle,
    String? episodeId,
    int? positionMs,
    int? durationMs,
    DateTime? updatedAt,
    List<String>? watchedEpisodeIds,
    bool? completedCurrentEpisode,
    String? nextEpisodeTitle,
    String? nextEpisodeId,
    int? nextEpisodeIndex,
    bool clearNextEpisodeIndex = false,
  }) {
    return WatchHistoryEntry(
      sourceId: sourceId,
      sourceName: sourceName,
      vodId: vodId,
      vodName: vodName,
      pic: pic,
      typeId: typeId,
      typeName: typeName,
      lineIndex: lineIndex ?? this.lineIndex,
      lineName: lineName ?? this.lineName,
      episodeIndex: episodeIndex ?? this.episodeIndex,
      episodeTitle: episodeTitle ?? this.episodeTitle,
      episodeId: episodeId ?? this.episodeId,
      positionMs: positionMs ?? this.positionMs,
      durationMs: durationMs ?? this.durationMs,
      updatedAt: updatedAt ?? this.updatedAt,
      watchedEpisodeIds: watchedEpisodeIds ?? this.watchedEpisodeIds,
      completedCurrentEpisode:
          completedCurrentEpisode ?? this.completedCurrentEpisode,
      nextEpisodeTitle: nextEpisodeTitle ?? this.nextEpisodeTitle,
      nextEpisodeId: nextEpisodeId ?? this.nextEpisodeId,
      nextEpisodeIndex: clearNextEpisodeIndex
          ? null
          : (nextEpisodeIndex ?? this.nextEpisodeIndex),
    );
  }

  Map<String, dynamic> toJson() => {
        'sourceId': sourceId,
        'sourceName': sourceName,
        'vodId': vodId,
        'vodName': vodName,
        'pic': SecurityGuard.sanitizeHttpImageUrl(pic),
        'typeId': typeId,
        'typeName': typeName,
        'lineIndex': lineIndex,
        'lineName': lineName,
        'episodeIndex': episodeIndex,
        'episodeTitle': episodeTitle,
        if (episodeId.isNotEmpty) 'episodeId': episodeId,
        'positionMs': positionMs,
        'durationMs': durationMs,
        'updatedAt': updatedAt.toIso8601String(),
        if (watchedEpisodeIds.isNotEmpty)
          'watchedEpisodeIds': watchedEpisodeIds,
        if (completedCurrentEpisode) 'completedCurrentEpisode': true,
        if (nextEpisodeTitle.isNotEmpty) 'nextEpisodeTitle': nextEpisodeTitle,
        if (nextEpisodeId.isNotEmpty) 'nextEpisodeId': nextEpisodeId,
        if (nextEpisodeIndex != null) 'nextEpisodeIndex': nextEpisodeIndex,
      };

  static WatchHistoryEntry? tryFromJson(Map<String, dynamic> json) {
    final sourceId = _str(json['sourceId'], maxLength: 128);
    final vodId = _str(json['vodId'], maxLength: 256);
    if (sourceId.isEmpty || vodId.isEmpty) return null;
    final name = _str(json['vodName'], maxLength: 300);
    final rawWatched = json['watchedEpisodeIds'];
    final watchedList = rawWatched is List
        ? normalizeWatchedEpisodeIds(rawWatched.map((e) => e?.toString() ?? ''))
        : const <String>[];
    final rawNextIdx = json['nextEpisodeIndex'];
    final nextIdx = rawNextIdx is int
        ? (rawNextIdx >= 0 ? rawNextIdx : null)
        : (rawNextIdx is num && rawNextIdx >= 0 ? rawNextIdx.toInt() : null);
    return WatchHistoryEntry(
      sourceId: sourceId,
      sourceName: _str(json['sourceName'], maxLength: 200),
      vodId: vodId,
      vodName: name.isEmpty ? '未命名影片' : name,
      pic: SecurityGuard.sanitizeHttpImageUrl(_str(json['pic'])),
      typeId: _str(json['typeId'], maxLength: 128),
      typeName: _str(json['typeName'], maxLength: 200),
      lineIndex: _int(json['lineIndex']),
      lineName: _str(json['lineName'], maxLength: 200),
      episodeIndex: _int(json['episodeIndex']),
      episodeTitle: _str(json['episodeTitle'], maxLength: 300),
      episodeId: _str(json['episodeId'], maxLength: 64),
      positionMs: _int(json['positionMs']),
      durationMs: _int(json['durationMs']),
      updatedAt: _date(json['updatedAt']),
      watchedEpisodeIds: watchedList,
      completedCurrentEpisode: json['completedCurrentEpisode'] == true,
      nextEpisodeTitle: _str(json['nextEpisodeTitle'], maxLength: 300),
      nextEpisodeId: _str(json['nextEpisodeId'], maxLength: 64),
      nextEpisodeIndex: nextIdx,
    );
  }
}

/// 收藏夹条目。
class FavoriteEntry {
  const FavoriteEntry({
    required this.sourceId,
    required this.sourceName,
    required this.vodId,
    required this.vodName,
    this.pic = '',
    this.typeId = '',
    this.typeName = '',
    this.remarks = '',
    required this.addedAt,
  });

  final String sourceId;
  final String sourceName;
  final String vodId;
  final String vodName;
  final String pic;
  final String typeId;
  final String typeName;
  final String remarks;
  final DateTime addedAt;

  String get key => LibraryKeys.of(sourceId, vodId);

  VodSummary toSummary() => VodSummary(
        id: vodId,
        name: vodName,
        typeId: typeId,
        typeName: typeName,
        pic: pic,
        remarks: remarks,
      );

  Map<String, dynamic> toJson() => {
        'sourceId': sourceId,
        'sourceName': sourceName,
        'vodId': vodId,
        'vodName': vodName,
        'pic': SecurityGuard.sanitizeHttpImageUrl(pic),
        'typeId': typeId,
        'typeName': typeName,
        'remarks': remarks,
        'addedAt': addedAt.toIso8601String(),
      };

  static FavoriteEntry? tryFromJson(Map<String, dynamic> json) {
    final sourceId = _str(json['sourceId'], maxLength: 128);
    final vodId = _str(json['vodId'], maxLength: 256);
    if (sourceId.isEmpty || vodId.isEmpty) return null;
    final name = _str(json['vodName'], maxLength: 300);
    return FavoriteEntry(
      sourceId: sourceId,
      sourceName: _str(json['sourceName'], maxLength: 200),
      vodId: vodId,
      vodName: name.isEmpty ? '未命名影片' : name,
      pic: SecurityGuard.sanitizeHttpImageUrl(_str(json['pic'])),
      typeId: _str(json['typeId'], maxLength: 128),
      typeName: _str(json['typeName'], maxLength: 200),
      remarks: _str(json['remarks'], maxLength: 200),
      addedAt: _date(json['addedAt']),
    );
  }
}

/// 追更条目：记录已知总集数 / 最新剧集标识，便于检测更新。
class FollowEntry {
  const FollowEntry({
    required this.sourceId,
    required this.sourceName,
    required this.vodId,
    required this.vodName,
    this.pic = '',
    this.typeId = '',
    this.typeName = '',
    this.remarks = '',
    this.knownEpisodeCount = 0,
    this.latestEpisodeTitle = '',
    this.latestEpisodeId = '',
    this.hasUpdate = false,
    this.lastCheckedAt,
    required this.addedAt,
  });

  final String sourceId;
  final String sourceName;
  final String vodId;
  final String vodName;
  final String pic;
  final String typeId;
  final String typeName;
  final String remarks;
  final int knownEpisodeCount;
  final String latestEpisodeTitle;
  final String latestEpisodeId;
  final bool hasUpdate;
  final DateTime? lastCheckedAt;
  final DateTime addedAt;

  String get key => LibraryKeys.of(sourceId, vodId);

  VodSummary toSummary() => VodSummary(
        id: vodId,
        name: vodName,
        typeId: typeId,
        typeName: typeName,
        pic: pic,
        remarks: remarks,
      );

  FollowEntry copyWith({
    String? sourceName,
    String? vodName,
    String? pic,
    String? remarks,
    int? knownEpisodeCount,
    String? latestEpisodeTitle,
    String? latestEpisodeId,
    bool? hasUpdate,
    DateTime? lastCheckedAt,
  }) {
    return FollowEntry(
      sourceId: sourceId,
      sourceName: sourceName ?? this.sourceName,
      vodId: vodId,
      vodName: vodName ?? this.vodName,
      pic: pic ?? this.pic,
      typeId: typeId,
      typeName: typeName,
      remarks: remarks ?? this.remarks,
      knownEpisodeCount: knownEpisodeCount ?? this.knownEpisodeCount,
      latestEpisodeTitle: latestEpisodeTitle ?? this.latestEpisodeTitle,
      latestEpisodeId: latestEpisodeId ?? this.latestEpisodeId,
      hasUpdate: hasUpdate ?? this.hasUpdate,
      lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
      addedAt: addedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'sourceId': sourceId,
        'sourceName': sourceName,
        'vodId': vodId,
        'vodName': vodName,
        'pic': SecurityGuard.sanitizeHttpImageUrl(pic),
        'typeId': typeId,
        'typeName': typeName,
        'remarks': remarks,
        'knownEpisodeCount': knownEpisodeCount,
        'latestEpisodeTitle': latestEpisodeTitle,
        if (latestEpisodeId.isNotEmpty) 'latestEpisodeId': latestEpisodeId,
        'hasUpdate': hasUpdate,
        if (lastCheckedAt != null)
          'lastCheckedAt': lastCheckedAt!.toIso8601String(),
        'addedAt': addedAt.toIso8601String(),
      };

  static FollowEntry? tryFromJson(Map<String, dynamic> json) {
    final sourceId = _str(json['sourceId'], maxLength: 128);
    final vodId = _str(json['vodId'], maxLength: 256);
    if (sourceId.isEmpty || vodId.isEmpty) return null;
    final name = _str(json['vodName'], maxLength: 300);
    final checkedRaw = json['lastCheckedAt']?.toString() ?? '';
    return FollowEntry(
      sourceId: sourceId,
      sourceName: _str(json['sourceName'], maxLength: 200),
      vodId: vodId,
      vodName: name.isEmpty ? '未命名影片' : name,
      pic: SecurityGuard.sanitizeHttpImageUrl(_str(json['pic'])),
      typeId: _str(json['typeId'], maxLength: 128),
      typeName: _str(json['typeName'], maxLength: 200),
      remarks: _str(json['remarks'], maxLength: 200),
      knownEpisodeCount: _int(json['knownEpisodeCount']),
      latestEpisodeTitle: _str(json['latestEpisodeTitle'], maxLength: 300),
      latestEpisodeId: _str(json['latestEpisodeId'], maxLength: 64),
      hasUpdate: json['hasUpdate'] == true,
      lastCheckedAt:
          checkedRaw.isEmpty ? null : DateTime.tryParse(checkedRaw),
      addedAt: _date(json['addedAt']),
    );
  }
}

/// 换源后的来源关联（同一作品在多个源上的映射）。
class SourceAssociation {
  const SourceAssociation({
    required this.titleKey,
    required this.displayName,
    required this.links,
    required this.updatedAt,
  });

  final String titleKey;
  final String displayName;
  final List<SourceAssociationLink> links;
  final DateTime updatedAt;

  Map<String, dynamic> toJson() => {
        'titleKey': titleKey,
        'displayName': displayName,
        'updatedAt': updatedAt.toIso8601String(),
        'links': links.map((e) => e.toJson()).toList(),
      };

  static SourceAssociation? tryFromJson(Map<String, dynamic> json) {
    final titleKey = _str(json['titleKey'], maxLength: 300);
    if (titleKey.isEmpty) return null;
    final rawLinks = json['links'];
    final links = <SourceAssociationLink>[];
    final seen = <String>{};
    if (rawLinks is List) {
      for (final item in rawLinks) {
        if (item is! Map) continue;
        final link = SourceAssociationLink.tryFromJson(
          Map<String, dynamic>.from(item),
        );
        if (link != null && seen.add(link.key)) {
          links.add(link);
        }
      }
    }
    if (links.isEmpty) return null;
    return SourceAssociation(
      titleKey: titleKey,
      displayName: _str(json['displayName'], maxLength: 300).isEmpty
          ? titleKey
          : _str(json['displayName'], maxLength: 300),
      links: List<SourceAssociationLink>.unmodifiable(links),
      updatedAt: _date(json['updatedAt']),
    );
  }
}

class SourceAssociationLink {
  const SourceAssociationLink({
    required this.sourceId,
    required this.sourceName,
    required this.vodId,
    required this.vodName,
  });

  final String sourceId;
  final String sourceName;
  final String vodId;
  final String vodName;

  String get key => LibraryKeys.of(sourceId, vodId);

  Map<String, dynamic> toJson() => {
        'sourceId': sourceId,
        'sourceName': sourceName,
        'vodId': vodId,
        'vodName': vodName,
      };

  static SourceAssociationLink? tryFromJson(Map<String, dynamic> json) {
    final sourceId = _str(json['sourceId'], maxLength: 128);
    final vodId = _str(json['vodId'], maxLength: 256);
    if (sourceId.isEmpty || vodId.isEmpty) return null;
    return SourceAssociationLink(
      sourceId: sourceId,
      sourceName: _str(json['sourceName'], maxLength: 200),
      vodId: vodId,
      vodName: _str(json['vodName'], maxLength: 300),
    );
  }
}
