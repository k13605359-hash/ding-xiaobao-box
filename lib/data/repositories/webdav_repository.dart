import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/constants/app_meta.dart';
import '../models/webdav_models.dart';

/// 本机多组 WebDAV 连接仓库（仅保存在本机 SharedPreferences，绝不接入 JSON 备份导出）。
class WebDavRepository extends ChangeNotifier {
  final List<WebDavConnection> _connections = <WebDavConnection>[];
  String? _activeConnectionId;
  bool _loaded = false;

  bool get loaded => _loaded;
  List<WebDavConnection> get connections =>
      List<WebDavConnection>.unmodifiable(_connections);
  String? get activeConnectionId => _activeConnectionId;

  WebDavConnection? get activeConnection {
    final current = findById(_activeConnectionId);
    if (current != null) return current;
    return _connections.isEmpty ? null : _connections.first;
  }

  WebDavConnection? findById(String? id) {
    if (id == null || id.isEmpty) return null;
    for (final conn in _connections) {
      if (conn.id == id) return conn;
    }
    return null;
  }

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(AppMeta.webDavConnectionsPrefsKey);
    _connections.clear();
    if (raw != null && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map) {
              final conn = WebDavConnection.tryFromJson(
                Map<String, dynamic>.from(item),
              );
              if (conn != null) {
                _connections.add(conn);
              }
            }
          }
        }
      } catch (_) {
        // 忽略损坏的本机配置，保持空列表。
      }
    }
    final savedActive = prefs.getString(AppMeta.activeWebDavConnectionPrefsKey);
    if (savedActive != null && findById(savedActive) != null) {
      _activeConnectionId = savedActive;
    } else {
      _activeConnectionId =
          _connections.isEmpty ? null : _connections.first.id;
    }
    _loaded = true;
    notifyListeners();
  }

  Future<void> saveConnection(WebDavConnection connection) async {
    final sanitized = connection.copyWith(
      name: connection.name.trim().isEmpty
          ? '未命名 WebDAV'
          : connection.name.trim(),
      url: WebDavConnection.stripUserInfoFromUrl(connection.url),
      rootPath: WebDavConnection.normalizeLogicalPath(connection.rootPath),
    );
    final idx = _connections.indexWhere((c) => c.id == sanitized.id);
    if (idx == -1) {
      _connections.add(sanitized);
    } else {
      _connections[idx] = sanitized;
    }
    _activeConnectionId ??= sanitized.id;
    notifyListeners();
    await _persist();
  }

  Future<void> setActiveConnection(String? id) async {
    if (id != null && findById(id) == null) {
      return;
    }
    if (_activeConnectionId == id) return;
    _activeConnectionId = id;
    notifyListeners();
    await _persist();
  }

  Future<void> deleteConnection(String id) async {
    final before = _connections.length;
    _connections.removeWhere((c) => c.id == id);
    if (_connections.length == before) return;
    if (_activeConnectionId == id) {
      _activeConnectionId =
          _connections.isEmpty ? null : _connections.first.id;
    }
    notifyListeners();
    await _persist();
  }

  Future<void> markSynced(String id, DateTime syncedAt) async {
    final idx = _connections.indexWhere((c) => c.id == id);
    if (idx == -1) return;
    _connections[idx] = _connections[idx].copyWith(lastSyncAt: syncedAt);
    notifyListeners();
    await _persist();
  }

  Future<void> clear() async {
    _connections.clear();
    _activeConnectionId = null;
    notifyListeners();
    await _persist();
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      AppMeta.webDavConnectionsPrefsKey,
      jsonEncode(_connections.map((c) => c.toLocalJson()).toList()),
    );
    if (_activeConnectionId == null) {
      await prefs.remove(AppMeta.activeWebDavConnectionPrefsKey);
    } else {
      await prefs.setString(
        AppMeta.activeWebDavConnectionPrefsKey,
        _activeConnectionId!,
      );
    }
  }
}
