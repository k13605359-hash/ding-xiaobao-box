import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/constants/app_meta.dart';
import '../models/library_models.dart';
import '../parsers/title_normalizer.dart';

/// 换源关联仓库：按规范化标题保存跨源映射，下次打开可快速切换。
class AssociationRepository extends ChangeNotifier {
  static const int maxEntries = 200;

  final List<SourceAssociation> _items = [];
  bool _loaded = false;

  List<SourceAssociation> get items =>
      List<SourceAssociation>.unmodifiable(_items);
  bool get loaded => _loaded;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _items
      ..clear()
      ..addAll(decodeList(prefs.getString(AppMeta.associationsPrefsKey)));
    _loaded = true;
    notifyListeners();
  }

  SourceAssociation? findByTitle(String title) {
    final key = TitleNormalizer.normalize(title);
    if (key.isEmpty) return null;
    for (final item in _items) {
      if (item.titleKey == key) return item;
    }
    return null;
  }

  List<SourceAssociationLink> linksFor({
    required String title,
    String? excludeSourceId,
    String? excludeVodId,
  }) {
    final assoc = findByTitle(title);
    if (assoc == null) return const [];
    return assoc.links
        .where(
          (link) =>
              excludeSourceId == null ||
              excludeVodId == null ||
              link.sourceId != excludeSourceId ||
              link.vodId != excludeVodId,
        )
        .toList(growable: false);
  }

  Future<void> rememberPair({
    required String title,
    required SourceAssociationLink a,
    required SourceAssociationLink b,
  }) async {
    final key = TitleNormalizer.normalize(title);
    if (key.isEmpty) return;
    final existing = findByTitle(title);
    final merged = <String, SourceAssociationLink>{};
    if (existing != null) {
      for (final link in existing.links) {
        merged[link.key] = link;
      }
    }
    merged[a.key] = a;
    merged[b.key] = b;
    final next = SourceAssociation(
      titleKey: key,
      displayName: title.trim().isEmpty ? key : title.trim(),
      links: List<SourceAssociationLink>.unmodifiable(merged.values),
      updatedAt: DateTime.now(),
    );
    _items.removeWhere((e) => e.titleKey == key);
    _items.insert(0, next);
    if (_items.length > maxEntries) {
      _items.removeRange(maxEntries, _items.length);
    }
    notifyListeners();
    await _persist();
  }

  List<SourceAssociation> decodeList(Object? raw) {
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
    final result = <SourceAssociation>[];
    final seen = <String>{};
    for (final entry in decoded) {
      if (entry is! Map) continue;
      final item = SourceAssociation.tryFromJson(
        Map<String, dynamic>.from(entry),
      );
      if (item != null && seen.add(item.titleKey)) {
        result.add(item);
      }
    }
    return result;
  }

  List<Map<String, dynamic>> toJsonList() =>
      _items.map((e) => e.toJson()).toList(growable: false);

  Future<int> mergeImported(List<SourceAssociation> incoming) async {
    var changed = 0;
    for (final item in incoming) {
      final idx = _items.indexWhere((e) => e.titleKey == item.titleKey);
      if (idx == -1) {
        _items.add(item);
        changed += 1;
      } else {
        final merged = <String, SourceAssociationLink>{
          for (final link in _items[idx].links) link.key: link,
          for (final link in item.links) link.key: link,
        };
        _items[idx] = SourceAssociation(
          titleKey: item.titleKey,
          displayName: item.displayName,
          links: List<SourceAssociationLink>.unmodifiable(merged.values),
          updatedAt: item.updatedAt.isAfter(_items[idx].updatedAt)
              ? item.updatedAt
              : _items[idx].updatedAt,
        );
        changed += 1;
      }
    }
    if (changed == 0) return 0;
    _items.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    if (_items.length > maxEntries) {
      _items.removeRange(maxEntries, _items.length);
    }
    notifyListeners();
    await _persist();
    return changed;
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      AppMeta.associationsPrefsKey,
      jsonEncode(toJsonList()),
    );
  }
}
