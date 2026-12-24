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

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(AppMeta.sourcesPrefsKey);
    _sources.clear();
    if (raw != null && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map) {
              _sources.add(
                VideoSource.fromJson(Map<String, dynamic>.from(item)),
              );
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
  }

  Future<void> addSource(VideoSource source) async {
    _sources.add(source);
    notifyListeners();
    await _persist();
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
