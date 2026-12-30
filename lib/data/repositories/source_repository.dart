import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/constants/app_meta.dart';
import '../models/video_source.dart';

/// 本地视频源持久化仓库（默认空列表，绝不内置任何视频源）。
class SourceRepository extends ChangeNotifier {
  final List<VideoSource> _sources = [];
  bool _loaded = false;

  List<VideoSource> get sources => List<VideoSource>.unmodifiable(_sources);
  bool get loaded => _loaded;

  VideoSource? findById(String? id) {
    if (id == null || id.isEmpty) {
      return null;
    }
    for (final source in _sources) {
      if (source.id == id) {
        return source;
      }
    }
    return null;
  }

  /// 按规范化 URL 查找已有源（用于跨设备备份去重与源 ID 重映射）。
  VideoSource? findByNormalizedUrl(String rawUrl) {
    final targetKey = VideoSource.normalizedUrlKey(rawUrl);
    for (final source in _sources) {
      if (VideoSource.normalizedUrlKey(source.url) == targetKey) {
        return source;
      }
    }
    return null;
  }

  /// 当前已存在的所有规范化 URL 键集合（批量订阅去重用）。
  Set<String> get existingUrlKeys =>
      _sources.map((s) => VideoSource.normalizedUrlKey(s.url)).toSet();

  /// 全部已用标签（按出现顺序去重）。
  List<String> get allTags {
    final seen = <String>{};
    final result = <String>[];
    for (final source in _sources) {
      for (final tag in source.tags) {
        if (seen.add(tag.toLowerCase())) {
          result.add(tag);
        }
      }
    }
    return List<String>.unmodifiable(result);
  }

  List<VideoSource> sourcesWithTag(String? tag) {
    final needle = tag?.trim() ?? '';
    if (needle.isEmpty) return sources;
    return _sources
        .where(
          (s) => s.tags.any((t) => t.toLowerCase() == needle.toLowerCase()),
        )
        .toList(growable: false);
  }

  Future<void> setSourceTags(String sourceId, Iterable<String> tags) async {
    final idx = _sources.indexWhere((s) => s.id == sourceId);
    if (idx == -1) return;
    _sources[idx] = _sources[idx].copyWith(
      tags: VideoSource.normalizeTags(tags),
    );
    notifyListeners();
    await _persist();
  }

  /// 将备份中的标签合并进已有同源（去重并遵守上限），不覆盖源身份。
  Future<void> mergeSourceTags(String sourceId, Iterable<String> tags) async {
    final idx = _sources.indexWhere((s) => s.id == sourceId);
    if (idx == -1) return;
    final merged = VideoSource.normalizeTags([
      ..._sources[idx].tags,
      ...tags,
    ]);
    if (merged.length == _sources[idx].tags.length &&
        merged.every(_sources[idx].tags.contains)) {
      return;
    }
    _sources[idx] = _sources[idx].copyWith(tags: merged);
    notifyListeners();
    await _persist();
  }

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(AppMeta.sourcesPrefsKey);
    _sources.clear();
    var droppedLegacy = false;
    if (raw != null && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map) {
              final parsed =
                  VideoSource.tryFromJson(Map<String, dynamic>.from(item));
              if (parsed != null) {
                _sources.add(parsed);
              } else {
                droppedLegacy = true;
              }
            }
          }
        }
      } catch (_) {
        // 本地存储损坏时安全回退为空列表。
        _sources.clear();
      }
    }
    _loaded = true;
    notifyListeners();
    if (droppedLegacy) {
      await _persist();
    }
  }

  Future<void> addSource(VideoSource source) async {
    _sources.add(source);
    notifyListeners();
    await _persist();
  }

  /// 批量新增源（按 ID 与规范化 URL 去重，绝不覆盖已有源），返回实际新增数量。
  Future<int> addSources(List<VideoSource> incoming) async {
    final urlKeys = existingUrlKeys;
    var added = 0;
    for (final source in incoming) {
      if (source.id.isEmpty || findById(source.id) != null) {
        continue;
      }
      final urlKey = VideoSource.normalizedUrlKey(source.url);
      if (!urlKeys.add(urlKey)) {
        continue;
      }
      _sources.add(source);
      added += 1;
    }
    if (added > 0) {
      notifyListeners();
      await _persist();
    }
    return added;
  }

  Future<void> updateSource(VideoSource updated) async {
    final idx = _sources.indexWhere((s) => s.id == updated.id);
    if (idx == -1) {
      return;
    }
    _sources[idx] = updated;
    notifyListeners();
    await _persist();
  }

  /// 原地替换为新源（用户更改站点地址时分配新 ID 隔离旧历史/收藏，同时保留列表顺序）。
  Future<void> replaceSource(String oldId, VideoSource replacement) async {
    final idx = _sources.indexWhere((s) => s.id == oldId);
    if (idx == -1) {
      _sources.add(replacement);
    } else {
      _sources[idx] = replacement;
    }
    notifyListeners();
    await _persist();
  }

  Future<void> deleteSource(String id) async {
    _sources.removeWhere((s) => s.id == id);
    notifyListeners();
    await _persist();
  }

  /// 备份合并导入：同 ID 的本地源保持不变（绝不静默覆盖），返回新增数量。
  Future<int> mergeSources(List<VideoSource> incoming) async {
    var added = 0;
    for (final source in incoming) {
      if (source.id.isEmpty || findById(source.id) != null) {
        continue;
      }
      _sources.add(source);
      added += 1;
    }
    if (added > 0) {
      notifyListeners();
      await _persist();
    }
    return added;
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode(_sources.map((s) => s.toJson()).toList());
    await prefs.setString(AppMeta.sourcesPrefsKey, encoded);
  }
}
