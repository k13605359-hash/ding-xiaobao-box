import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import '../security/security_guard.dart';
import 'safe_http_client.dart';

/// 封面图安全加载器（M2 二审 P1 修复：彻底替代 Image.network）：
/// - 全部请求经 SafeHttpClient（逐跳 302 校验 + DNS IP 校验 + 超时）
/// - 单张封面硬上限 3 MB，拒绝 text/* 响应（HTML 错误页）
/// - LRU 内存缓存（总量 48 MB）+ 同 URL 并发请求合并 + 失败短期负缓存
class CoverImageLoader {
  CoverImageLoader({
    SafeHttpClient? httpClient,
    this.maxCacheBytes = 48 * 1024 * 1024,
    this.maxFailedEntries = 300,
  }) : _httpClient = httpClient ?? SafeHttpClient();

  /// 应用级共享实例（测试可替换）。
  static CoverImageLoader instance = CoverImageLoader();

  static const int maxCoverBytes = 3 * 1024 * 1024;
  static const Duration coverTimeout = Duration(seconds: 10);

  final SafeHttpClient _httpClient;
  final int maxCacheBytes;
  final int maxFailedEntries;

  final LinkedHashMap<String, Uint8List> _cache = LinkedHashMap();
  final Map<String, Future<Uint8List?>> _inflight = {};
  final Set<String> _failed = {};
  int _cachedBytes = 0;

  int get cachedBytes => _cachedBytes;
  int get cachedCount => _cache.length;

  static String _key(String url, bool allowLan) =>
      '${allowLan ? 1 : 0}|${url.trim()}';

  /// 同步读取缓存（命中时刷新 LRU 顺序）。
  Uint8List? peek(String url, {required bool allowLan}) {
    final key = _key(url, allowLan);
    final hit = _cache.remove(key);
    if (hit != null) {
      _cache[key] = hit;
    }
    return hit;
  }

  bool hasFailed(String url, {required bool allowLan}) =>
      _failed.contains(_key(url, allowLan));

  /// 加载封面字节；不安全、超限或失败时返回 null（绝不抛出到 UI）。
  Future<Uint8List?> load(String url, {required bool allowLan}) {
    final trimmed = url.trim();
    if (trimmed.isEmpty ||
        !SecurityGuard.checkUrl(trimmed, allowLan: allowLan).allowed) {
      return Future.value(null);
    }
    final key = _key(trimmed, allowLan);
    final cached = peek(trimmed, allowLan: allowLan);
    if (cached != null) {
      return Future.value(cached);
    }
    if (_failed.contains(key)) {
      return Future.value(null);
    }
    return _inflight.putIfAbsent(key, () => _fetch(key, trimmed, allowLan));
  }

  Future<Uint8List?> _fetch(String key, String url, bool allowLan) async {
    try {
      final res = await _httpClient.getBytes(
        url,
        allowLan: allowLan,
        timeout: coverTimeout,
        maxBytes: maxCoverBytes,
        accept: 'image/*',
      );
      final contentType = (res.headers['content-type'] ?? '').toLowerCase();
      if (res.bytes.isEmpty || contentType.startsWith('text/')) {
        _markFailed(key);
        return null;
      }
      _store(key, res.bytes);
      return res.bytes;
    } catch (_) {
      _markFailed(key);
      return null;
    } finally {
      unawaited(Future<void>.microtask(() => _inflight.remove(key)));
    }
  }

  void _store(String key, Uint8List bytes) {
    final old = _cache.remove(key);
    if (old != null) {
      _cachedBytes -= old.length;
    }
    _cache[key] = bytes;
    _cachedBytes += bytes.length;
    while (_cachedBytes > maxCacheBytes && _cache.isNotEmpty) {
      final oldestKey = _cache.keys.first;
      final removed = _cache.remove(oldestKey)!;
      _cachedBytes -= removed.length;
    }
  }

  void _markFailed(String key) {
    if (_failed.length >= maxFailedEntries) {
      _failed.clear();
    }
    _failed.add(key);
  }

  void clear() {
    _cache.clear();
    _failed.clear();
    _cachedBytes = 0;
  }
}
