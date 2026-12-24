import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/constants/app_meta.dart';
import '../core/network/safe_http_client.dart';
import '../core/security/security_guard.dart';
import '../data/models/video_source.dart';
import '../data/repositories/library_repository.dart';
import '../data/repositories/source_repository.dart';
import 'settings_service.dart';

/// 备份文件格式错误（消息为白话中文）。
class BackupFormatException implements Exception {
  const BackupFormatException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// 导入结果摘要。
class BackupImportReport {
  const BackupImportReport({
    required this.sourcesAdded,
    required this.sourcesSkipped,
    required this.favoritesMerged,
    required this.historyMerged,
    required this.settingsApplied,
  });

  final int sourcesAdded;
  final int sourcesSkipped;
  final int favoritesMerged;
  final int historyMerged;
  final bool settingsApplied;

  String get summary {
    final parts = <String>[
      '新增视频源 $sourcesAdded 个',
      if (sourcesSkipped > 0) '跳过 $sourcesSkipped 个（已存在或不安全）',
      '收藏合并 $favoritesMerged 条',
      '历史合并 $historyMerged 条',
      if (settingsApplied) '已恢复播放偏好',
    ];
    return '导入完成：${parts.join('，')}。';
  }
}

/// 单文件 JSON 备份导入导出（视频源 + 收藏 + 观看历史 + 播放偏好）。
///
/// 安全约束：
/// - 导入体积上限 12 MB；格式标识与 schema 版本强校验；
/// - 每个视频源 URL 重新过 http/https 协议白名单，`file:`/`javascript:` 等直接跳过；
/// - 采用「合并」策略：同 ID 本地视频源绝不被覆盖；局域网安全开关不导出也不导入。
class BackupService {
  BackupService({
    required this.sourceRepository,
    required this.favorites,
    required this.history,
    required this.settings,
  });

  static const String formatId = 'dingxiaobao-box-backup';
  static const int schemaVersion = 1;
  static const int maxImportChars = 12 * 1024 * 1024;
  static const int maxSourcesPerImport = 200;

  final SourceRepository sourceRepository;
  final FavoritesRepository favorites;
  final WatchHistoryRepository history;
  final AppSettingsController settings;

  Map<String, dynamic> buildBackup({DateTime? now}) => {
        'format': formatId,
        'schemaVersion': schemaVersion,
        'appVersion': AppMeta.appVersion,
        'exportedAt': (now ?? DateTime.now()).toIso8601String(),
        'sources': sourceRepository.sources
            .where((s) => !s.isLocalFileSource)
            .map((s) => s.toBackupJson())
            .toList(),
        'favorites': favorites.toJsonList(),
        'history': history.toJsonList(),
        'settings': settings.toBackupJson(),
      };

  String exportJson({DateTime? now}) =>
      const JsonEncoder.withIndent('  ').convert(buildBackup(now: now));

  static String defaultFileName(DateTime now) {
    String two(int v) => v.toString().padLeft(2, '0');
    return 'dingxiaobao_backup_${now.year}${two(now.month)}${two(now.day)}_'
        '${two(now.hour)}${two(now.minute)}.json';
  }

  /// 桌面端默认导出目录（Windows：%USERPROFILE%\Downloads）；移动端返回 null（仅剪贴板）。
  static String? defaultExportDirectory() {
    if (kIsWeb) return null;
    if (Platform.isWindows) {
      final home = Platform.environment['USERPROFILE'];
      if (home == null || home.isEmpty) return null;
      final downloads = '$home\\Downloads';
      return Directory(downloads).existsSync() ? downloads : home;
    }
    if (Platform.isLinux || Platform.isMacOS) {
      final home = Platform.environment['HOME'];
      if (home == null || home.isEmpty) return null;
      final downloads = '$home/Downloads';
      return Directory(downloads).existsSync() ? downloads : home;
    }
    return null;
  }

  static bool get supportsFileIo =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  Future<String> exportToFile(String path) async {
    final cleanPath = path.trim();
    if (cleanPath.isEmpty) {
      throw const BackupFormatException('请填写导出文件路径。');
    }
    if (!cleanPath.toLowerCase().endsWith('.json')) {
      throw const BackupFormatException('备份文件需以 .json 结尾。');
    }
    final file = File(cleanPath);
    await file.parent.create(recursive: true);
    await file.writeAsString(exportJson(), flush: true);
    return file.path;
  }

  Future<BackupImportReport> importFromFile(String path) async {
    final cleanPath = path.trim();
    if (!cleanPath.toLowerCase().endsWith('.json')) {
      throw const BackupFormatException('仅支持导入 .json 备份文件。');
    }
    final file = File(cleanPath);
    if (!await file.exists()) {
      throw const BackupFormatException('找不到备份文件，请检查路径。');
    }
    if (await file.length() > maxImportChars) {
      throw const BackupFormatException('备份文件超过 12 MB 安全上限。');
    }
    final bytes = await file.readAsBytes();
    return importJson(utf8.decode(bytes, allowMalformed: true));
  }

  Future<BackupImportReport> importJson(String raw) async {
    var text = raw.trim();
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }
    if (text.isEmpty) {
      throw const BackupFormatException('备份内容为空。');
    }
    if (text.length > maxImportChars) {
      throw const BackupFormatException('备份内容超过 12 MB 安全上限。');
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      throw const BackupFormatException('备份内容不是有效的 JSON。');
    }
    if (decoded is! Map) {
      throw const BackupFormatException('备份格式无效：顶层必须是 JSON 对象。');
    }
    final json = Map<String, dynamic>.from(decoded);
    if (json['format'] != formatId) {
      throw const BackupFormatException('这不是丁小宝盒子的备份文件。');
    }
    final version = json['schemaVersion'];
    if (version is! int || version < 1 || version > schemaVersion) {
      throw const BackupFormatException('备份版本不受支持，请升级软件后再导入。');
    }

    // 1) 视频源：逐条安全校验后合并。
    final validSources = <VideoSource>[];
    var skipped = 0;
    final rawSources = json['sources'];
    if (rawSources is List) {
      for (final item in rawSources.take(maxSourcesPerImport)) {
        final source = _validateSource(item);
        if (source == null) {
          skipped += 1;
        } else {
          validSources.add(source);
        }
      }
      if (rawSources.length > maxSourcesPerImport) {
        skipped += rawSources.length - maxSourcesPerImport;
      }
    }
    final added = await sourceRepository.mergeSources(validSources);
    skipped += validSources.length - added;

    // 2) 收藏 / 历史：宽松解析 + 合并。
    final favoritesMerged = await favorites.mergeImported(
      favorites.decodeList(json['favorites']),
    );
    final historyMerged = await history.mergeImported(
      history.decodeList(json['history']),
    );

    // 3) 播放偏好（不含安全开关）。
    var settingsApplied = false;
    final rawSettings = json['settings'];
    if (rawSettings is Map) {
      await settings.applyBackupJson(Map<String, dynamic>.from(rawSettings));
      settingsApplied = true;
    }

    return BackupImportReport(
      sourcesAdded: added,
      sourcesSkipped: skipped,
      favoritesMerged: favoritesMerged,
      historyMerged: historyMerged,
      settingsApplied: settingsApplied,
    );
  }

  static VideoSource? _validateSource(Object? item) {
    if (item is! Map) return null;
    final VideoSource source;
    try {
      source = VideoSource.fromJson(Map<String, dynamic>.from(item));
    } catch (_) {
      return null;
    }
    if (source.id.trim().isEmpty || source.id.length > 128) return null;
    final name = source.name.trim();
    if (name.isEmpty || name.length > 100) return null;

    final url = source.url.trim();
    final needsUrl = source.type == VideoSourceType.standardJson ||
        source.m3uInputMode == M3uInputMode.url;
    if (needsUrl || url.isNotEmpty) {
      // 仅做协议/格式白名单校验；局域网放行与否在实际请求时按当前开关再判。
      if (!SecurityGuard.checkUrl(url, allowLan: true).allowed) return null;
    }
    if (source.type == VideoSourceType.m3uPlaylist) {
      switch (source.m3uInputMode) {
        case M3uInputMode.inlineText:
          final content = source.inlineContent ?? '';
          if (content.trim().isEmpty ||
              content.length > SafeHttpClient.maxResponseBytes) {
            return null;
          }
        case M3uInputMode.localFile:
          // 安全红线：备份导入严禁接受 localFile 源，阻断恶意备份注入 Windows UNC 路径触发 SMB 外连泄漏哈希。
          return null;
        case M3uInputMode.url:
          if (url.isEmpty) return null;
      }
    }
    return VideoSource(
      id: source.id.trim(),
      name: name,
      type: source.type,
      m3uInputMode: source.type == VideoSourceType.standardJson
          ? M3uInputMode.url
          : source.m3uInputMode,
      url: url,
      inlineContent: source.m3uInputMode == M3uInputMode.inlineText
          ? source.inlineContent
          : null,
      createdAt: source.createdAt,
    );
  }
}
