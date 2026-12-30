import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/constants/app_meta.dart';
import '../models/library_models.dart';

/// 通用「最新在前」本地 JSON 列表仓库（观看历史 / 收藏夹共用）。
abstract class _JsonListStore<T> extends ChangeNotifier {
  _JsonListStore({required this.prefsKey, required this.maxEntries});

  final String prefsKey;
  final int maxEntries;
  final List<T> _items = [];
  bool _loaded = false;

  List<T> get items => List<T>.unmodifiable(_items);
  bool get loaded => _loaded;
  bool get isEmpty => _items.isEmpty;

  String keyOf(T item);
  T? decode(Map<String, dynamic> json);
  Map<String, dynamic> encode(T item);

  T? find(String key) {
    for (final item in _items) {
      if (keyOf(item) == key) return item;
    }
    return null;
  }

  bool contains(String key) => find(key) != null;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(prefsKey);
    _items
      ..clear()
      ..addAll(decodeList(raw));
    _trim();
    _loaded = true;
    notifyListeners();
  }

  /// 宽松解析 JSON 数组（损坏数据安全回退为空，单条坏数据跳过）。
  List<T> decodeList(Object? raw) {
    Object? decoded = raw;
    if (raw is String) {
      if (raw.trim().isEmpty) return const [];
      try {
        decoded = jsonDecode(raw);
      } catch (_) {
        return const [];
      }
    }
    if (decoded is! List) return const [];
    final result = <T>[];
    final seen = <String>{};
    for (final entry in decoded) {
      if (entry is! Map) continue;
      final item = decode(Map<String, dynamic>.from(entry));
      if (item != null && seen.add(keyOf(item))) {
        result.add(item);
      }
    }
    return result;
  }

  List<Map<String, dynamic>> toJsonList() =>
      _items.map(encode).toList(growable: false);

  Future<void> upsert(T item) async {
    final key = keyOf(item);
    _items.removeWhere((e) => keyOf(e) == key);
    _items.insert(0, item);
    _trim();
    notifyListeners();
    await _persist();
  }

  Future<void> remove(String key) async {
    final before = _items.length;
    _items.removeWhere((e) => keyOf(e) == key);
    if (_items.length == before) return;
    notifyListeners();
    await _persist();
  }

  /// 批量删除指定 key；返回实际删除条数。
  Future<int> removeMany(Iterable<String> keys) async {
    final target = keys.where((k) => k.trim().isNotEmpty).toSet();
    if (target.isEmpty) return 0;
    final before = _items.length;
    _items.removeWhere((e) => target.contains(keyOf(e)));
    final removed = before - _items.length;
    if (removed == 0) return 0;
    notifyListeners();
    await _persist();
    return removed;
  }

  Future<void> clear() async {
    if (_items.isEmpty) return;
    _items.clear();
    notifyListeners();
    await _persist();
  }

  /// 合并导入：[preferIncoming] 返回 true 时以导入条目覆盖本地同 key 条目。
  /// 返回新增或更新的条目数。
  Future<int> mergeAll(
    List<T> incoming, {
    required bool Function(T existing, T incoming) preferIncoming,
    required int Function(T a, T b) sortNewestFirst,
  }) async {
    var changed = 0;
    for (final item in incoming) {
      final key = keyOf(item);
      final idx = _items.indexWhere((e) => keyOf(e) == key);
      if (idx == -1) {
        _items.add(item);
        changed += 1;
      } else if (preferIncoming(_items[idx], item)) {
        _items[idx] = item;
        changed += 1;
      }
    }
    if (changed == 0) return 0;
    _items.sort(sortNewestFirst);
    _trim();
    notifyListeners();
    await _persist();
    return changed;
  }

  void _trim() {
    if (_items.length > maxEntries) {
      _items.removeRange(maxEntries, _items.length);
    }
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(prefsKey, jsonEncode(toJsonList()));
  }
}

/// 观看历史与断点续播仓库（最多 200 条，最近观看在前）。
class WatchHistoryRepository extends _JsonListStore<WatchHistoryEntry> {
  WatchHistoryRepository()
      : super(prefsKey: AppMeta.watchHistoryPrefsKey, maxEntries: 200);

  @override
  String keyOf(WatchHistoryEntry item) => item.key;

  @override
  WatchHistoryEntry? decode(Map<String, dynamic> json) =>
      WatchHistoryEntry.tryFromJson(json);

  @override
  Map<String, dynamic> encode(WatchHistoryEntry item) => item.toJson();

  WatchHistoryEntry? findFor(String sourceId, String vodId) =>
      find(LibraryKeys.of(sourceId, vodId));

  Future<int> mergeImported(List<WatchHistoryEntry> incoming) => mergeAll(
        incoming,
        preferIncoming: (a, b) => b.updatedAt.isAfter(a.updatedAt),
        sortNewestFirst: (a, b) => b.updatedAt.compareTo(a.updatedAt),
      );
}

/// 收藏夹仓库（最多 500 条，最近收藏在前）。
class FavoritesRepository extends _JsonListStore<FavoriteEntry> {
  FavoritesRepository()
      : super(prefsKey: AppMeta.favoritesPrefsKey, maxEntries: 500);

  @override
  String keyOf(FavoriteEntry item) => item.key;

  @override
  FavoriteEntry? decode(Map<String, dynamic> json) =>
      FavoriteEntry.tryFromJson(json);

  @override
  Map<String, dynamic> encode(FavoriteEntry item) => item.toJson();

  bool isFavorite(String sourceId, String vodId) =>
      contains(LibraryKeys.of(sourceId, vodId));

  /// 切换收藏状态，返回切换后是否已收藏。
  Future<bool> toggle(FavoriteEntry entry) async {
    if (contains(entry.key)) {
      await remove(entry.key);
      return false;
    }
    await upsert(entry);
    return true;
  }

  Future<int> mergeImported(List<FavoriteEntry> incoming) => mergeAll(
        incoming,
        preferIncoming: (a, b) => b.addedAt.isAfter(a.addedAt),
        sortNewestFirst: (a, b) => b.addedAt.compareTo(a.addedAt),
      );
}

/// 追更仓库（最多 300 条，最近加入在前）。
class FollowRepository extends _JsonListStore<FollowEntry> {
  FollowRepository()
      : super(prefsKey: AppMeta.followsPrefsKey, maxEntries: 300);

  @override
  String keyOf(FollowEntry item) => item.key;

  @override
  FollowEntry? decode(Map<String, dynamic> json) => FollowEntry.tryFromJson(json);

  @override
  Map<String, dynamic> encode(FollowEntry item) => item.toJson();

  bool isFollowed(String sourceId, String vodId) =>
      contains(LibraryKeys.of(sourceId, vodId));

  FollowEntry? findFor(String sourceId, String vodId) =>
      find(LibraryKeys.of(sourceId, vodId));

  int get updateCount => items.where((e) => e.hasUpdate).length;

  Future<bool> toggle(FollowEntry entry) async {
    if (contains(entry.key)) {
      await remove(entry.key);
      return false;
    }
    await upsert(entry);
    return true;
  }

  Future<void> markSeen(String key) async {
    final idx = _items.indexWhere((e) => keyOf(e) == key);
    if (idx == -1 || !_items[idx].hasUpdate) return;
    _items[idx] = _items[idx].copyWith(
      hasUpdate: false,
      lastCheckedAt: DateTime.now(),
    );
    notifyListeners();
    await _persist();
  }

  /// 详情加载成功后原地同步已读基线与红点（不打乱列表顺序）。
  Future<void> syncSeenSnapshot(FollowEntry latest) async {
    final idx = _items.indexWhere((e) => keyOf(e) == latest.key);
    if (idx == -1) return;
    final existing = _items[idx];
    _items[idx] = existing.copyWith(
      vodName: latest.vodName.isNotEmpty ? latest.vodName : existing.vodName,
      pic: latest.pic.isNotEmpty ? latest.pic : existing.pic,
      remarks: latest.remarks,
      knownEpisodeCount: latest.knownEpisodeCount,
      latestEpisodeTitle: latest.latestEpisodeTitle,
      latestEpisodeId: latest.latestEpisodeId,
      hasUpdate: false,
      lastCheckedAt: DateTime.now(),
    );
    notifyListeners();
    await _persist();
  }

  /// 追更批量检查一次性原子写回：原地更新保留顺序，仅落盘 1 次。
  Future<int> applyCheckUpdates(
    FollowEntry? Function(FollowEntry current) transform,
  ) async {
    var changed = 0;
    for (var i = 0; i < _items.length; i++) {
      final updated = transform(_items[i]);
      if (updated != null) {
        _items[i] = updated;
        changed += 1;
      }
    }
    if (changed > 0) {
      notifyListeners();
      await _persist();
    }
    return changed;
  }

  Future<int> mergeImported(List<FollowEntry> incoming) => mergeAll(
        incoming,
        // 同一次追更的已读基线、红点都会变化，旧版无检查时间才回退到加入时间。
        preferIncoming: (a, b) =>
            (b.lastCheckedAt ?? b.addedAt).isAfter(a.lastCheckedAt ?? a.addedAt),
        sortNewestFirst: (a, b) => b.addedAt.compareTo(a.addedAt),
      );
}
