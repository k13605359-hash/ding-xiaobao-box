import '../../core/security/log_sanitizer.dart';

/// 支持的标准视频源类型。
enum VideoSourceType {
  standardJson,
  m3uPlaylist,
}

/// M3U / M3U8 源的输入方式。
enum M3uInputMode {
  url,
  inlineText,
  localFile,
}

/// 用户本地配置的单个视频源。
class VideoSource {
  const VideoSource({
    required this.id,
    required this.name,
    required this.type,
    this.m3uInputMode = M3uInputMode.url,
    this.url = '',
    this.inlineContent,
    this.localFilePath,
    required this.createdAt,
  });

  final String id;
  final String name;
  final VideoSourceType type;
  final M3uInputMode m3uInputMode;
  final String url;
  final String? inlineContent;
  final String? localFilePath;
  final DateTime createdAt;

  /// 是否为绑定本机磁盘路径的 M3U 本地文件源（不可跨设备备份导出/导入）。
  bool get isLocalFileSource =>
      type == VideoSourceType.m3uPlaylist &&
      m3uInputMode == M3uInputMode.localFile;

  String get displayLocation {
    if (type == VideoSourceType.standardJson) {
      return LogSanitizer.sanitize(url);
    }
    switch (m3uInputMode) {
      case M3uInputMode.url:
        return LogSanitizer.sanitize(url);
      case M3uInputMode.localFile:
        return '本地文件：${localFilePath ?? ''}';
      case M3uInputMode.inlineText:
        final len = inlineContent?.length ?? 0;
        return '粘贴文本（$len 字符）';
    }
  }

  VideoSource copyWith({
    String? id,
    String? name,
    VideoSourceType? type,
    M3uInputMode? m3uInputMode,
    String? url,
    String? inlineContent,
    String? localFilePath,
    DateTime? createdAt,
  }) {
    return VideoSource(
      id: id ?? this.id,
      name: name ?? this.name,
      type: type ?? this.type,
      m3uInputMode: m3uInputMode ?? this.m3uInputMode,
      url: url ?? this.url,
      inlineContent: inlineContent ?? this.inlineContent,
      localFilePath: localFilePath ?? this.localFilePath,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'type': type.name,
      'm3uInputMode': m3uInputMode.name,
      'url': url,
      if (inlineContent != null) 'inlineContent': inlineContent,
      if (localFilePath != null) 'localFilePath': localFilePath,
      'createdAt': createdAt.toIso8601String(),
    };
  }

  /// 导出备份专用序列化：强制剥离 `localFilePath`，防止泄漏本机用户名/目录结构。
  Map<String, dynamic> toBackupJson() {
    return {
      'id': id,
      'name': name,
      'type': type.name,
      'm3uInputMode': m3uInputMode.name,
      'url': url,
      if (inlineContent != null) 'inlineContent': inlineContent,
      'createdAt': createdAt.toIso8601String(),
    };
  }

  factory VideoSource.fromJson(Map<String, dynamic> json) {
    final typeName = json['type']?.toString() ?? '';
    final type = VideoSourceType.values.firstWhere(
      (e) => e.name == typeName,
      orElse: () => VideoSourceType.standardJson,
    );
    final modeName = json['m3uInputMode']?.toString() ?? '';
    final mode = M3uInputMode.values.firstWhere(
      (e) => e.name == modeName,
      orElse: () => M3uInputMode.url,
    );
    return VideoSource(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '未命名源',
      type: type,
      m3uInputMode: mode,
      url: json['url']?.toString() ?? '',
      inlineContent: json['inlineContent']?.toString(),
      localFilePath: json['localFilePath']?.toString(),
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
          DateTime.now(),
    );
  }
}
