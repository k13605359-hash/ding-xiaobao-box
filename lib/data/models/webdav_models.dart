import '../../core/security/log_sanitizer.dart';

/// 支持在 WebDAV 目录中直接播放的常见视频文件扩展名。
const Set<String> webDavSupportedVideoExtensions = {
  'mp4',
  'mkv',
  'webm',
  'mov',
  'avi',
  'flv',
  'ts',
  'm4v',
  'm3u8',
};

/// 单组标准 WebDAV 连接配置（密码仅存本机存储，绝不导出进 JSON 备份或同步文件）。
class WebDavConnection {
  const WebDavConnection({
    required this.id,
    required this.name,
    required this.url,
    this.username = '',
    this.password = '',
    this.rootPath = '/',
    this.lastSyncAt,
  });

  final String id;
  final String name;
  final String url;
  final String username;
  final String password;
  final String rootPath;
  final DateTime? lastSyncAt;

  bool get hasCredentials => username.isNotEmpty || password.isNotEmpty;

  /// 用于 UI 与日志展示的脱敏地址（绝不含明文凭据）。
  String get sanitizedUrl => LogSanitizer.sanitizeUrl(stripUserInfoFromUrl(url));

  /// 双端同步文件在 WebDAV 上的逻辑路径（如 `/ding_xiaobao_sync.json`）。
  String get syncFilePath {
    final normalizedRoot = normalizeLogicalPath(rootPath);
    if (normalizedRoot == '/') {
      return '/ding_xiaobao_sync.json';
    }
    return '$normalizedRoot/ding_xiaobao_sync.json';
  }

  WebDavConnection copyWith({
    String? id,
    String? name,
    String? url,
    String? username,
    String? password,
    String? rootPath,
    DateTime? lastSyncAt,
    bool clearLastSyncAt = false,
  }) {
    return WebDavConnection(
      id: id ?? this.id,
      name: name ?? this.name,
      url: url ?? this.url,
      username: username ?? this.username,
      password: password ?? this.password,
      rootPath: rootPath ?? this.rootPath,
      lastSyncAt: clearLastSyncAt ? null : (lastSyncAt ?? this.lastSyncAt),
    );
  }

  /// 仅用于本机 SharedPreferences 持久化；严禁被 BackupService 或同步 JSON 调用。
  Map<String, dynamic> toLocalJson() => {
        'id': id,
        'name': name,
        'url': stripUserInfoFromUrl(url),
        'username': username,
        'password': password,
        'rootPath': normalizeLogicalPath(rootPath),
        if (lastSyncAt != null) 'lastSyncAt': lastSyncAt!.toIso8601String(),
      };

  static WebDavConnection? tryFromJson(Map<String, dynamic> json) {
    final id = json['id']?.toString().trim() ?? '';
    final name = json['name']?.toString().trim() ?? '';
    final rawUrl = json['url']?.toString().trim() ?? '';
    if (id.isEmpty || rawUrl.isEmpty) {
      return null;
    }
    final cleanUrl = stripUserInfoFromUrl(rawUrl);
    final rawRoot = json['rootPath']?.toString() ?? '/';
    String normalizedRoot;
    try {
      normalizedRoot = normalizeLogicalPath(rawRoot);
    } catch (_) {
      normalizedRoot = '/';
    }
    final rawSync = json['lastSyncAt']?.toString();
    return WebDavConnection(
      id: id,
      name: name.isEmpty ? '未命名 WebDAV' : name,
      url: cleanUrl,
      username: json['username']?.toString() ?? '',
      password: json['password']?.toString() ?? '',
      rootPath: normalizedRoot,
      lastSyncAt: rawSync == null ? null : DateTime.tryParse(rawSync),
    );
  }

  /// 剥离 URL 内嵌 `user:pass@`，确保明文凭据绝不留在地址栏、播放器或日志中。
  static String stripUserInfoFromUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return '';
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null || parsed.userInfo.isEmpty) {
      return trimmed;
    }
    return parsed.replace(userInfo: '').toString();
  }

  /// 归一化已解码的 WebDAV 逻辑路径：
  /// - 以 `/` 开头，合并连续 `//`，拒绝 `..` 路径穿越；
  /// - [ensureTrailingSlash] 为 true 时目录以 `/` 结尾（根目录始终为 `/`）。
  static String normalizeLogicalPath(
    String raw, {
    bool ensureTrailingSlash = false,
  }) {
    final trimmed = raw.trim().replaceAll('\\', '/');
    if (trimmed.isEmpty || trimmed == '/') {
      return '/';
    }
    final segments = <String>[];
    for (final seg in trimmed.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        throw const FormatException('WebDAV 路径不允许包含上级穿越（..）。');
      }
      segments.add(seg);
    }
    if (segments.isEmpty) {
      return '/';
    }
    final joined = '/${segments.join('/')}';
    return ensureTrailingSlash ? '$joined/' : joined;
  }
}

/// WebDAV 目录项（文件夹或文件）。
class WebDavEntry {
  const WebDavEntry({
    required this.path,
    required this.name,
    required this.isDirectory,
    this.size,
    this.lastModified,
    required this.rawHref,
  });

  /// 已解码的逻辑路径（`/` 开头，目录以 `/` 结尾）。
  final String path;
  final String name;
  final bool isDirectory;
  final int? size;
  final DateTime? lastModified;
  final String rawHref;

  /// 文件扩展名（小写，不含点）。
  String get extension {
    if (isDirectory) return '';
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) return '';
    return name.substring(dot + 1).toLowerCase();
  }

  /// 是否为支持的直播视频文件。
  bool get isVideoFile =>
      !isDirectory && webDavSupportedVideoExtensions.contains(extension);

  /// 人类可读文件大小。
  String get formattedSize {
    final bytes = size;
    if (bytes == null || bytes < 0) return '';
    const kb = 1024;
    const mb = 1024 * 1024;
    const gb = 1024 * 1024 * 1024;
    if (bytes >= gb) {
      return '${(bytes / gb).toStringAsFixed(2)} GB';
    }
    if (bytes >= mb) {
      return '${(bytes / mb).toStringAsFixed(1)} MB';
    }
    if (bytes >= kb) {
      return '${(bytes / kb).toStringAsFixed(0)} KB';
    }
    return '$bytes B';
  }
}

/// 预解重定向后的 WebDAV 安全播放目标。
class WebDavPlaybackTarget {
  const WebDavPlaybackTarget({
    required this.uri,
    required this.httpHeaders,
    required this.redirectedCrossOrigin,
    this.isPlaylist = false,
  });

  final Uri uri;

  /// 仅当最终地址与 WebDAV 源严格同源时携带 `Authorization`；跨源 3xx 重定向后强制为空。
  final Map<String, String> httpHeaders;
  final bool redirectedCrossOrigin;

  /// 预解跳转到不含后缀的签名地址时，仍要按 HLS 清单处理。
  final bool isPlaylist;
}

/// WebDAV 双端手动同步报告。
class WebDavSyncReport {
  const WebDavSyncReport({
    required this.isUpload,
    required this.remotePath,
    required this.syncedAt,
    required this.sourcesCount,
    this.sourcesSkipped = 0,
    required this.historyCount,
    required this.favoritesCount,
    required this.followsCount,
    this.settingsApplied = false,
  });

  final bool isUpload;
  final String remotePath;
  final DateTime syncedAt;
  final int sourcesCount;
  final int sourcesSkipped;
  final int historyCount;
  final int favoritesCount;
  final int followsCount;
  final bool settingsApplied;

  String get summary {
    if (isUpload) {
      return '已上传至 $remotePath：视频源 $sourcesCount 个、观看历史 $historyCount 条、'
          '收藏 $favoritesCount 条、追更 $followsCount 条（不含密码与本地路径）。';
    }
    final parts = <String>[
      '新增视频源 $sourcesCount 个',
      if (sourcesSkipped > 0) '跳过 $sourcesSkipped 个',
      '合并历史 $historyCount 条',
      '合并收藏 $favoritesCount 条',
      if (followsCount > 0) '合并追更 $followsCount 条',
      if (settingsApplied) '已同步外观与字幕偏好',
    ];
    return '已从 $remotePath 下载并智能合并：${parts.join('，')}（已即时生效）。';
  }
}
