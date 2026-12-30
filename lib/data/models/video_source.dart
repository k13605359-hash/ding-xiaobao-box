import '../../core/security/log_sanitizer.dart';

/// 支持的视频源类型（v1.1 聚焦标准 JSON 目录协议）。
enum VideoSourceType {
  standardJson,
}

/// 用户本地配置的单个标准 JSON 视频源。
class VideoSource {
  static const int maxNameLength = 60;
  static const int maxTagLength = 16;
  static const int maxTagsPerSource = 8;

  const VideoSource({
    required this.id,
    required this.name,
    this.type = VideoSourceType.standardJson,
    required this.url,
    required this.createdAt,
    this.tags = const [],
  });

  final String id;
  final String name;
  final VideoSourceType type;
  final String url;
  final DateTime createdAt;
  final List<String> tags;

  /// 供界面安全展示的脱敏地址。
  String get displayLocation => LogSanitizer.sanitize(url);

  /// 规范化 URL 键（用于批量导入去重）。
  static String normalizedUrlKey(String rawUrl) {
    final trimmed = rawUrl.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return trimmed.toLowerCase();
    final normalizedPath = uri.path.endsWith('/') && uri.path.length > 1
        ? uri.path.substring(0, uri.path.length - 1)
        : uri.path;
    final clean = uri.replace(
      scheme: uri.scheme.toLowerCase(),
      host: uri.host.toLowerCase(),
      path: normalizedPath,
      fragment: '',
    );
    return clean.toString();
  }

  VideoSource copyWith({
    String? id,
    String? name,
    VideoSourceType? type,
    String? url,
    DateTime? createdAt,
    List<String>? tags,
  }) {
    return VideoSource(
      id: id ?? this.id,
      name: name ?? this.name,
      type: type ?? this.type,
      url: url ?? this.url,
      createdAt: createdAt ?? this.createdAt,
      tags: tags ?? this.tags,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'type': type.name,
      'url': url,
      'createdAt': createdAt.toIso8601String(),
      if (tags.isNotEmpty) 'tags': tags,
    };
  }

  /// 规范化自定义标签：去空白、截断长度、大小写不敏感去重，最多 [maxTagsPerSource] 个。
  static List<String> normalizeTags(Iterable<Object?> raw) {
    final seen = <String>{};
    final result = <String>[];
    for (final item in raw) {
      var tag = item?.toString().replaceAll(RegExp(r'[\r\n\0,]'), ' ').trim() ??
          '';
      if (tag.isEmpty) continue;
      if (tag.length > maxTagLength) {
        tag = tag.substring(0, maxTagLength);
      }
      final key = tag.toLowerCase();
      if (!seen.add(key)) continue;
      result.add(tag);
      if (result.length >= maxTagsPerSource) break;
    }
    return List<String>.unmodifiable(result);
  }

  static List<String> parseTags(Object? raw) {
    if (raw is List) {
      return normalizeTags(raw);
    }
    if (raw is String && raw.trim().isNotEmpty) {
      return normalizeTags(raw.split(RegExp(r'[,，|/]')));
    }
    return const [];
  }

  /// 备份导出专用序列化（仅含标准 JSON 源字段，不含任何本机文件路径）。
  Map<String, dynamic> toBackupJson() => toJson();

  /// 安全反序列化：平滑跳过旧版本残留的 `m3uPlaylist` 或无有效地址条目，升级不闪退。
  static VideoSource? tryFromJson(Map<String, dynamic> json) {
    final rawType = json['type']?.toString().trim() ?? '';
    if (rawType.isNotEmpty && rawType != VideoSourceType.standardJson.name) {
      return null;
    }
    final id = json['id']?.toString().trim() ?? '';
    final url = json['url']?.toString().trim() ?? '';
    if (id.isEmpty || url.isEmpty) {
      return null;
    }
    final rawName = json['name']?.toString().trim() ?? '';
    return VideoSource(
      id: id,
      name: rawName.isEmpty ? '未命名源' : rawName,
      type: VideoSourceType.standardJson,
      url: url,
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
          DateTime.now(),
      tags: parseTags(json['tags']),
    );
  }

  factory VideoSource.fromJson(Map<String, dynamic> json) {
    final rawName = json['name']?.toString().trim() ?? '';
    return VideoSource(
      id: json['id']?.toString().trim() ?? '',
      name: rawName.isEmpty ? '未命名源' : rawName,
      type: VideoSourceType.standardJson,
      url: json['url']?.toString().trim() ?? '',
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
          DateTime.now(),
      tags: parseTags(json['tags']),
    );
  }
}
