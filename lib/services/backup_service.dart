import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../core/constants/app_meta.dart';
import '../core/security/security_guard.dart';
import '../data/models/library_models.dart';
import '../data/models/video_source.dart';
import '../data/repositories/association_repository.dart';
import '../data/repositories/library_repository.dart';
import '../data/repositories/search_history_repository.dart';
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
    this.followsMerged = 0,
    this.associationsMerged = 0,
    this.searchHistoryMerged = 0,
  });

  final int sourcesAdded;
  final int sourcesSkipped;
  final int favoritesMerged;
  final int historyMerged;
  final bool settingsApplied;
  final int followsMerged;
  final int associationsMerged;
  final int searchHistoryMerged;

  String get summary {
    final parts = <String>[
      '新增视频源 $sourcesAdded 个',
      if (sourcesSkipped > 0) '跳过 $sourcesSkipped 个（已存在、旧格式或不安全）',
      '收藏合并 $favoritesMerged 条',
      '历史合并 $historyMerged 条',
      if (followsMerged > 0) '追更合并 $followsMerged 条',
      if (associationsMerged > 0) '来源关联 $associationsMerged 条',
      if (searchHistoryMerged > 0) '搜索历史 $searchHistoryMerged 条',
      if (settingsApplied) '已恢复偏好设置',
    ];
    return '导入完成：${parts.join('，')}。';
  }
}

/// 单文件 JSON 备份导入导出（标准 JSON 视频源 + 收藏 + 观看历史 + 偏好）。
///
/// 安全约束：
/// - 导入体积上限 12 MB；格式标识与 schema 版本强校验；
/// - 读写路径严格拦截 Windows UNC / 设备路径，导出使用 `exclusive: true` 防止覆盖已有文件；
/// - 仅接受标准 JSON 源，旧版 `m3uPlaylist` 或 `file:`/`javascript:` 等直接跳过；
/// - 合并策略：同 ID 本地视频源绝不被覆盖；局域网安全开关不导出也不导入。
class BackupService {
  BackupService({
    required this.sourceRepository,
    required this.favorites,
    required this.history,
    required this.settings,
    this.follows,
    this.associations,
    this.searchHistory,
  });

  static const String formatId = 'dingxiaobao-box-backup';
  static const int schemaVersion = 1;
  static const int maxImportChars = 12 * 1024 * 1024;
  static const int maxSourcesPerImport = 1000;

  final SourceRepository sourceRepository;
  final FavoritesRepository favorites;
  final WatchHistoryRepository history;
  final AppSettingsController settings;
  final FollowRepository? follows;
  final AssociationRepository? associations;
  final SearchHistoryRepository? searchHistory;

  Map<String, dynamic> buildBackup({DateTime? now}) => {
        'format': formatId,
        'schemaVersion': schemaVersion,
        'appVersion': AppMeta.appVersion,
        'exportedAt': (now ?? DateTime.now()).toIso8601String(),
        'sources': sourceRepository.sources
            .where((s) => !_isUnsafeSourceId(s.id))
            .map((s) => s.toBackupJson())
            .toList(),
        'favorites': favorites.items
            .where((f) => !_isLocalEntry(f.sourceId, f.vodId))
            .map((f) => f.toJson())
            .toList(),
        'history': history.items
            .where((h) => !_isLocalEntry(h.sourceId, h.vodId))
            .map((h) => h.toJson())
            .toList(),
        if (follows != null)
          'follows': follows!.items
              .where((f) => !_isLocalEntry(f.sourceId, f.vodId))
              .map((f) => f.toJson())
              .toList(),
        if (associations != null)
          'associations': _portableAssociations(associations!.items)
              .map((item) => item.toJson())
              .toList(),
        if (searchHistory != null)
          'searchHistory': searchHistory!.items.where(_portableText).toList(),
        'settings': settings.toBackupJson(),
      };

  String exportJson({DateTime? now}) =>
      const JsonEncoder.withIndent('  ').convert(buildBackup(now: now));

  static String defaultFileName(DateTime now) {
    String two(int v) => v.toString().padLeft(2, '0');
    return 'dingxiaobao_backup_${now.year}${two(now.month)}${two(now.day)}_'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}_'
        '${now.millisecond.toString().padLeft(3, '0')}.json';
  }

  /// 桌面端默认导出目录（Windows：%USERPROFILE%\Downloads）；拦截 UNC/设备路径环境变量。
  static String? defaultExportDirectory() {
    if (kIsWeb) return null;
    if (Platform.isWindows) {
      final home = Platform.environment['USERPROFILE'];
      if (home == null ||
          home.isEmpty ||
          SecurityGuard.isUncOrDevicePath(home)) {
        return null;
      }
      final downloads = '$home\\Downloads';
      return Directory(downloads).existsSync() ? downloads : home;
    }
    if (Platform.isLinux || Platform.isMacOS) {
      final home = Platform.environment['HOME'];
      if (home == null ||
          home.isEmpty ||
          SecurityGuard.isUncOrDevicePath(home)) {
        return null;
      }
      final downloads = '$home/Downloads';
      return Directory(downloads).existsSync() ? downloads : home;
    }
    return null;
  }

  static bool get supportsFileIo =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  static String _checkedFilePath(String path) {
    final cleanPath = path.trim();
    if (SecurityGuard.isUncOrDevicePath(cleanPath)) {
      throw const BackupFormatException(
        '备份仅支持本机文件，不支持网络共享（UNC）、设备路径或网址。',
      );
    }
    return cleanPath;
  }

  Future<String> exportToFile(String path) async {
    final cleanPath = _checkedFilePath(path);
    if (cleanPath.isEmpty) {
      throw const BackupFormatException('请填写导出文件路径。');
    }
    if (!cleanPath.toLowerCase().endsWith('.json')) {
      throw const BackupFormatException('备份文件需以 .json 结尾。');
    }
    final file = File(cleanPath);
    await file.parent.create(recursive: true);
    final contents = exportJson();
    try {
      await file.create(exclusive: true);
    } on FileSystemException {
      if (await file.exists()) {
        throw const BackupFormatException('同名文件已存在，请更换文件名后再导出。');
      }
      rethrow;
    }
    await file.writeAsString(contents, flush: true);
    return file.path;
  }

  Future<BackupImportReport> importFromFile(String path) async {
    final cleanPath = _checkedFilePath(path);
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
    return importFromBytes(bytes);
  }

  Future<BackupImportReport> importFromBytes(Uint8List bytes) {
    if (bytes.length > maxImportChars) {
      throw const BackupFormatException('备份文件超过 12 MB 安全上限。');
    }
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

    // 1) 标准 JSON 视频源：逐条安全校验、按 URL 去重并映射跨设备源 ID，隔离同 ID 异址冲突及已淘汰旧 M3U 源。
    final toInsert = <VideoSource>[];
    final sourceIdRemap = <String, String>{};
    final excludedSourceIds = <String>{};
    final batchUrlToId = <String, String>{};
    var skipped = 0;

    final rawSources = json['sources'];
    if (rawSources is List) {
      for (final item in rawSources) {
        final source = _validateSource(item);
        if (source == null) {
          if (item is Map) {
            final rejectedRaw = _rawScalarId(item['id']);
            final rejectedId = rejectedRaw?.trim() ?? '';
            if (rejectedRaw != null &&
                rejectedId.isNotEmpty &&
                (item['type'] == 'm3uPlaylist' ||
                    _isUnsafeSourceId(rejectedRaw))) {
              excludedSourceIds.add(rejectedId);
            }
          }
          skipped += 1;
          continue;
        }
        final urlKey = VideoSource.normalizedUrlKey(source.url);

        // 若本地已有相同规范化地址的源，则复用本地源并重映射该源的历史/收藏，避免跨设备重复导入。
        final existingByUrl = sourceRepository.findByNormalizedUrl(source.url);
        if (existingByUrl != null) {
          if (_isUnsafeSourceId(existingByUrl.id)) {
            excludedSourceIds.add(source.id);
            skipped += 1;
            continue;
          }
          if (existingByUrl.id != source.id) {
            sourceIdRemap[source.id] = existingByUrl.id;
          }
          await sourceRepository.mergeSourceTags(existingByUrl.id, source.tags);
          skipped += 1;
          continue;
        }

        // 若同批内已有相同地址，合并双方标签并重映射 ID。
        final batchId = batchUrlToId[urlKey];
        if (batchId != null) {
          if (batchId != source.id) {
            sourceIdRemap[source.id] = batchId;
          }
          if (source.tags.isNotEmpty) {
            final idx = toInsert.indexWhere((s) => s.id == batchId);
            if (idx != -1) {
              toInsert[idx] = toInsert[idx].copyWith(
                tags: VideoSource.normalizeTags([
                  ...toInsert[idx].tags,
                  ...source.tags,
                ]),
              );
            }
          }
          skipped += 1;
          continue;
        }

        // 同 ID 但指向完全不同的站点 URL：不覆盖本地源，且隔离其历史/收藏防串片。
        final existingById = sourceRepository.findById(source.id);
        if (existingById != null) {
          excludedSourceIds.add(source.id);
          skipped += 1;
          continue;
        }

        if (toInsert.length >= maxSourcesPerImport) {
          skipped += 1;
          continue;
        }

        batchUrlToId[urlKey] = source.id;
        toInsert.add(source);
      }
    }
    final added = await sourceRepository.mergeSources(toInsert);
    skipped += toInsert.length - added;

    // 修正失效的激活源 ID（例如旧激活源为已删除源或旧 M3U）。
    if (sourceRepository.sources.isNotEmpty &&
        sourceRepository.findById(settings.activeSourceId) == null) {
      await settings.setActiveSourceId(sourceRepository.sources.first.id);
    }

    // 2) 收藏 / 历史：隔离冲突源与淘汰旧源，并在模型 trim 前先过滤原始控制字符与本机路径，再应用源 ID 重映射合并。
    final rawFavs = favorites.decodeList(_stripUnsafeRawEntries(json['favorites']));
    final mappedFavs = <FavoriteEntry>[];
    for (final fav in rawFavs) {
      if (_isLocalEntry(fav.sourceId, fav.vodId)) continue;
      if (excludedSourceIds.contains(fav.sourceId)) continue;
      final mappedId = sourceIdRemap[fav.sourceId] ?? fav.sourceId;
      if (_isLocalEntry(mappedId, fav.vodId)) continue;
      if (mappedId == fav.sourceId) {
        mappedFavs.add(fav);
      } else {
        mappedFavs.add(
          FavoriteEntry(
            sourceId: mappedId,
            sourceName: sourceRepository.findById(mappedId)?.name ??
                fav.sourceName,
            vodId: fav.vodId,
            vodName: fav.vodName,
            pic: fav.pic,
            typeId: fav.typeId,
            typeName: fav.typeName,
            remarks: fav.remarks,
            addedAt: fav.addedAt,
          ),
        );
      }
    }
    final favoritesMerged = await favorites.mergeImported(mappedFavs);

    final rawHist = history.decodeList(_stripUnsafeRawEntries(json['history']));
    final mappedHist = <WatchHistoryEntry>[];
    for (final h in rawHist) {
      if (_isLocalEntry(h.sourceId, h.vodId)) continue;
      if (excludedSourceIds.contains(h.sourceId)) continue;
      final mappedId = sourceIdRemap[h.sourceId] ?? h.sourceId;
      if (_isLocalEntry(mappedId, h.vodId)) continue;
      if (mappedId == h.sourceId) {
        mappedHist.add(h);
      } else {
        mappedHist.add(
          WatchHistoryEntry(
            sourceId: mappedId,
            sourceName:
                sourceRepository.findById(mappedId)?.name ?? h.sourceName,
            vodId: h.vodId,
            vodName: h.vodName,
            pic: h.pic,
            typeId: h.typeId,
            typeName: h.typeName,
            lineIndex: h.lineIndex,
            lineName: h.lineName,
            episodeIndex: h.episodeIndex,
            episodeTitle: h.episodeTitle,
            episodeId: h.episodeId,
            positionMs: h.positionMs,
            durationMs: h.durationMs,
            updatedAt: h.updatedAt,
            watchedEpisodeIds: h.watchedEpisodeIds,
            completedCurrentEpisode: h.completedCurrentEpisode,
            nextEpisodeTitle: h.nextEpisodeTitle,
            nextEpisodeId: h.nextEpisodeId,
            nextEpisodeIndex: h.nextEpisodeIndex,
          ),
        );
      }
    }
    final historyMerged = await history.mergeImported(mappedHist);

    var followsMerged = 0;
    final followRepo = follows;
    if (followRepo != null) {
      final rawFollows = followRepo.decodeList(_stripUnsafeRawEntries(json['follows']));
      final mappedFollows = <FollowEntry>[];
      for (final item in rawFollows) {
        if (_isLocalEntry(item.sourceId, item.vodId)) continue;
        if (excludedSourceIds.contains(item.sourceId)) continue;
        final mappedId = sourceIdRemap[item.sourceId] ?? item.sourceId;
        if (_isLocalEntry(mappedId, item.vodId)) continue;
        if (mappedId == item.sourceId) {
          mappedFollows.add(item);
        } else {
          mappedFollows.add(
            FollowEntry(
              sourceId: mappedId,
              sourceName:
                  sourceRepository.findById(mappedId)?.name ?? item.sourceName,
              vodId: item.vodId,
              vodName: item.vodName,
              pic: item.pic,
              typeId: item.typeId,
              typeName: item.typeName,
              remarks: item.remarks,
              knownEpisodeCount: item.knownEpisodeCount,
              latestEpisodeTitle: item.latestEpisodeTitle,
              latestEpisodeId: item.latestEpisodeId,
              hasUpdate: item.hasUpdate,
              lastCheckedAt: item.lastCheckedAt,
              addedAt: item.addedAt,
            ),
          );
        }
      }
      followsMerged = await followRepo.mergeImported(mappedFollows);
    }

    var associationsMerged = 0;
    final assocRepo = associations;
    if (assocRepo != null) {
      final rawAssoc = assocRepo.decodeList(_stripUnsafeRawAssociations(json['associations']));
      final mappedAssoc = <SourceAssociation>[];
      for (final assoc in _portableAssociations(rawAssoc)) {
        final links = <SourceAssociationLink>[];
        for (final link in assoc.links) {
          if (excludedSourceIds.contains(link.sourceId)) continue;
          final mappedId = sourceIdRemap[link.sourceId] ?? link.sourceId;
          if (_isLocalEntry(mappedId, link.vodId)) continue;
          links.add(
            SourceAssociationLink(
              sourceId: mappedId,
              sourceName:
                  sourceRepository.findById(mappedId)?.name ?? link.sourceName,
              vodId: link.vodId,
              vodName: link.vodName,
            ),
          );
        }
        if (links.isEmpty) continue;
        mappedAssoc.add(
          SourceAssociation(
            titleKey: assoc.titleKey,
            displayName: assoc.displayName,
            links: links,
            updatedAt: assoc.updatedAt,
          ),
        );
      }
      associationsMerged = await assocRepo.mergeImported(mappedAssoc);
    }

    var searchHistoryMerged = 0;
    final historyRepo = searchHistory;
    if (historyRepo != null) {
      final rawSearch = json['searchHistory'];
      final keywords = <String>[];
      if (rawSearch is List) {
        for (final item in rawSearch) {
          if (item is String && _portableText(item)) keywords.add(item);
        }
      }
      searchHistoryMerged = await historyRepo.mergeImported(keywords);
    }

    // 3) 偏好设置（不含安全开关与代理）。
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
      followsMerged: followsMerged,
      associationsMerged: associationsMerged,
      searchHistoryMerged: searchHistoryMerged,
    );
  }

  // 搜索词和片名不是文件名，不能以保留设备名或冒号为由误删正常文本、网址。
  static final _localPathPrefix = RegExp(
    r'^(?:[a-z]:[\\/]|[\\/]|file:|content://|%5c|%2f)',
    caseSensitive: false,
  );

  static bool _portableText(String value) =>
      !_localPathPrefix.hasMatch(value.trimLeft());

  // 备份和 WebDAV 双向共用：混合关联只保留远程链接，过滤后为空则整条跳过。
  static Iterable<SourceAssociation> _portableAssociations(
    Iterable<SourceAssociation> items,
  ) sync* {
    for (final item in items) {
      if (!_portableText(item.titleKey) || !_portableText(item.displayName)) {
        continue;
      }
      final links = item.links
          .where((link) =>
              !_isLocalEntry(link.sourceId, link.vodId) &&
              _portableText(link.sourceName) &&
              _portableText(link.vodName))
          .toList();
      if (links.isEmpty) continue;
      yield SourceAssociation(
        titleKey: item.titleKey,
        displayName: item.displayName,
        links: links,
        updatedAt: item.updatedAt,
      );
    }
  }

  static bool _isUnsafeSourceId(String raw) {
    final sid = raw.trim().toLowerCase();
    return sid == 'local' ||
        sid == 'local_media' ||
        sid.startsWith('local:') ||
        !_portableText(sid) ||
        _looksLikeLocalPathId(raw);
  }

  /// 铁律 C：本地播放路径与本地媒体记录绝不导出进 JSON 备份，导入时一律拒绝。
  static bool _isLocalEntry(String sourceId, String vodId) {
    if (_isUnsafeSourceId(sourceId)) {
      return true;
    }
    return _looksLikeLocalPathId(vodId);
  }

  static final _localIdPattern = RegExp(
    r'^(?:[a-z]:|[\\/]|file:|content:|smb:|%5c|%2f)',
    caseSensitive: false,
  );
  static final _relativeTraversalPattern = RegExp(r'(?:^|/)\.\.(?:/|$)');

  /// 仅拦截本机文件路径/UNC/设备路径/本地 URI、相对路径穿越与控制字符（含百分号变形）；
  /// 不以普通冒号、保留设备名或合法 http(s):// 网址误伤远程 vodId。
  static bool _looksLikeLocalPathId(String raw) {
    if (RegExp(r'[\x00-\x1F\x7F]').hasMatch(raw)) return true;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return false;

    bool matchesLocal(String candidate) {
      final lower = candidate.toLowerCase();
      return _localIdPattern.hasMatch(candidate) ||
          lower.contains('file:%2f%2f') ||
          candidate.contains(r'\') ||
          candidate == '.' ||
          candidate.startsWith('./') ||
          _relativeTraversalPattern.hasMatch(candidate) ||
          SecurityGuard.isSafeLocalMediaPath(candidate);
    }

    final lower = trimmed.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      if (trimmed.contains(r'\')) return true;
      final uri = Uri.tryParse(trimmed);
      if (uri == null ||
          (uri.scheme != 'http' && uri.scheme != 'https') ||
          uri.host.isEmpty) {
        return true;
      }
      return false;
    }

    if (matchesLocal(trimmed)) return true;
    // 最多解码两轮百分号编码，拦住 file%3a///、c%3a/、%2e%2e/ 与二次编码绕过。
    var decoded = trimmed;
    for (var i = 0; i < 2; i++) {
      String next;
      try {
        next = Uri.decodeComponent(decoded);
      } catch (_) {
        try {
          next = Uri.decodeFull(decoded);
        } catch (_) {
          break;
        }
      }
      if (next == decoded) break;
      decoded = next;
      if (RegExp(r'[\x00-\x1F\x7F]').hasMatch(decoded)) return true;
      if (matchesLocal(decoded.trim())) return true;
    }
    return false;
  }

  static List<Object?> _decodeRawList(Object? raw) {
    Object? decoded = raw;
    if (raw is String) {
      if (raw.trim().isEmpty) return const [];
      try {
        decoded = jsonDecode(raw);
      } catch (_) {
        return const [];
      }
    }
    return decoded is List ? decoded : const [];
  }

  /// P2-03：仅接受字符串或数字形态的标量 ID，在 toString() 前直接拒绝 List / Map / bool 等非标量类型，
  /// 防止 `["/storage/emulated/0/private.mp4"]` 变成 `[/storage/...]` 绕过路径前缀过滤。
  static String? _rawScalarId(Object? value) {
    if (value is String) return value;
    if (value is num) return value.toString();
    return null;
  }

  static bool _isOptionalString(Object? value) =>
      value == null || value is String;

  static bool _isSafeRawEntryIds(Object? rawSourceId, Object? rawVodId) {
    final sid = _rawScalarId(rawSourceId);
    final vid = _rawScalarId(rawVodId);
    if (sid == null || vid == null) return false;
    return !_isUnsafeSourceId(sid) && !_looksLikeLocalPathId(vid);
  }

  static List<Object?> _stripUnsafeRawEntries(Object? raw) {
    final list = _decodeRawList(raw);
    return [
      for (final item in list)
        if (item is Map &&
            _isSafeRawEntryIds(item['sourceId'], item['vodId']) &&
            _isOptionalString(item['sourceName']) &&
            _isOptionalString(item['vodName']))
          item,
    ];
  }

  static List<Object?> _stripUnsafeRawAssociations(Object? raw) {
    final list = _decodeRawList(raw);
    final cleaned = <Map<String, dynamic>>[];
    for (final item in list) {
      if (item is! Map) continue;
      if (!_isOptionalString(item['titleKey']) ||
          !_isOptionalString(item['displayName'])) {
        continue;
      }
      final copy = Map<String, dynamic>.from(item);
      final rawLinks = copy['links'];
      copy['links'] = [
        if (rawLinks is List)
          for (final link in rawLinks)
            if (link is Map &&
                _isSafeRawEntryIds(link['sourceId'], link['vodId']) &&
                _isOptionalString(link['sourceName']) &&
                _isOptionalString(link['vodName']))
              link,
      ];
      cleaned.add(copy);
    }
    return cleaned;
  }

  static VideoSource? _validateSource(Object? item) {
    if (item is! Map) return null;
    final map = Map<String, dynamic>.from(item);
    final rawId = _rawScalarId(map['id']);
    if (rawId == null || _isUnsafeSourceId(rawId)) return null;
    if (map['url'] is! String || !_isOptionalString(map['name'])) return null;
    final source = VideoSource.tryFromJson(map);
    if (source == null) return null;
    if (source.id.trim().isEmpty ||
        source.id.length > 128 ||
        _isUnsafeSourceId(source.id)) {
      return null;
    }
    var name = source.name.trim();
    if (name.isEmpty) return null;
    if (name.characters.length > 100) {
      name = name.characters.take(100).toString();
    }

    final url = source.url.trim();
    // 仅做协议/格式白名单校验；局域网放行与否在实际请求时按当前开关再判。
    if (!SecurityGuard.checkUrl(url, allowLan: true).allowed) return null;

    return VideoSource(
      id: source.id.trim(),
      name: name,
      type: VideoSourceType.standardJson,
      url: url,
      createdAt: source.createdAt,
      tags: source.tags,
    );
  }
}
