import '../../core/security/log_sanitizer.dart';

/// 支持的视频源类型（v1.1 聚焦标准 JSON 目录协议）。
enum VideoSourceType {
  standardJson,
}

/// 用户本地配置的单个标准 JSON 视频源。
class VideoSource {
  static const int maxNameLength = 60;

  const VideoSource({
    required this.id,
    required this.name,
    this.type = VideoSourceType.standardJson,
    required this.url,
    required this.createdAt,
  });

  final String id;
  final String name;
  final VideoSourceType type;
  final String url;
  final DateTime createdAt;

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
  }) {
    return VideoSource(
      id: id ?? this.id,
      name: name ?? this.name,
      type: type ?? this.type,
      url: url ?? this.url,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'type': type.name,
      'url': url,
      'createdAt': createdAt.toIso8601String(),
    };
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
    );
  }
}
