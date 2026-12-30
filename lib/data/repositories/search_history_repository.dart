import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/constants/app_meta.dart';

/// 搜索历史（最多 20 条，最近搜索在前，支持单删与清空）。
class SearchHistoryRepository extends ChangeNotifier {
  static const int maxEntries = 20;
  static const int maxKeywordLength = 80;

  final List<String> _items = [];
  bool _loaded = false;

  List<String> get items => List<String>.unmodifiable(_items);
  bool get loaded => _loaded;
  bool get isEmpty => _items.isEmpty;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _items
      ..clear()
      ..addAll(_decode(prefs.getString(AppMeta.searchHistoryPrefsKey)));
    _loaded = true;
    notifyListeners();
  }

  Future<void> add(String raw) async {
    final keyword = _sanitize(raw);
    if (keyword.isEmpty) return;
    _items.removeWhere((e) => e.toLowerCase() == keyword.toLowerCase());
    _items.insert(0, keyword);
    if (_items.length > maxEntries) {
      _items.removeRange(maxEntries, _items.length);
    }
    notifyListeners();
    await _persist();
  }

  Future<void> remove(String raw) async {
    final keyword = raw.trim();
    final before = _items.length;
    _items.removeWhere((e) => e == keyword);
    if (_items.length == before) return;
    notifyListeners();
    await _persist();
  }

  Future<void> clear() async {
    if (_items.isEmpty) return;
    _items.clear();
    notifyListeners();
    await _persist();
  }

  Future<int> mergeImported(List<String> incoming) async {
    if (_items.length >= maxEntries || incoming.isEmpty) return 0;
    final seen = _items.map((e) => e.toLowerCase()).toSet();
    var changed = 0;
    for (final item in incoming) {
      if (_items.length >= maxEntries) break;
      final keyword = _sanitize(item);
      if (keyword.isEmpty) continue;
      if (!seen.add(keyword.toLowerCase())) continue;
      _items.add(keyword);
      changed += 1;
    }
    if (changed == 0) return 0;
    notifyListeners();
    await _persist();
    return changed;
  }

  List<String> toJsonList() => List<String>.from(_items);

  static String _sanitize(String raw) {
    var text = raw.replaceAll(RegExp(r'[\r\n\0]'), ' ').trim();
    if (text.length > maxKeywordLength) {
      text = text.substring(0, maxKeywordLength);
    }
    return text;
  }

  static List<String> _decode(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final result = <String>[];
      final seen = <String>{};
      for (final item in decoded) {
        final keyword = _sanitize(item?.toString() ?? '');
        if (keyword.isEmpty) continue;
        if (!seen.add(keyword.toLowerCase())) continue;
        result.add(keyword);
        if (result.length >= maxEntries) break;
      }
      return result;
    } catch (_) {
      return const [];
    }
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      AppMeta.searchHistoryPrefsKey,
      jsonEncode(_items),
    );
  }
}
