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
      };

  static WatchHistoryEntry? tryFromJson(Map<String, dynamic> json) {
    final sourceId = _str(json['sourceId'], maxLength: 128);
    final vodId = _str(json['vodId'], maxLength: 256);
    if (sourceId.isEmpty || vodId.isEmpty) return null;
    final name = _str(json['vodName'], maxLength: 300);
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
