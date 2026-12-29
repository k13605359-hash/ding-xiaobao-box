import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import '../security/security_guard.dart';
import 'safe_http_client.dart';

/// 封面图安全加载器（M2 二审 P1 + M3 二审 P2 加固：彻底替代 Image.network）：
/// - 全部请求经 SafeHttpClient（逐跳 302 校验 + DNS IP 校验 + 超时）
/// - 单张封面硬上限 3 MB，拒绝 text/* 响应，且入缓存前强制校验常见光栅图片魔数（JPEG/PNG/WEBP/GIF/BMP/ICO）
/// - LRU 内存缓存（总量 48 MB）+ 同 URL 并发请求合并 + 90 秒 TTL 失败负缓存
class CoverImageLoader {
  CoverImageLoader({
    SafeHttpClient? httpClient,
    this.maxCacheBytes = 48 * 1024 * 1024,
    this.maxFailedEntries = 300,
    this.failedTtl = defaultFailedTtl,
    DateTime Function()? clock,
  })  : _httpClient = httpClient ?? SafeHttpClient(),
        _clock = clock ?? DateTime.now;

  /// 应用级共享实例（测试可替换）。
  static CoverImageLoader instance = CoverImageLoader();

  static const int maxCoverBytes = 3 * 1024 * 1024;
  static const Duration coverTimeout = Duration(seconds: 10);
  static const Duration defaultFailedTtl = Duration(seconds: 90);

  final SafeHttpClient _httpClient;
  final int maxCacheBytes;
  final int maxFailedEntries;
  final Duration failedTtl;
  final DateTime Function() _clock;

  final LinkedHashMap<String, Uint8List> _cache = LinkedHashMap();
  final Map<String, Future<Uint8List?>> _inflight = {};
  final LinkedHashMap<String, DateTime> _failedAt = LinkedHashMap();
  int _cachedBytes = 0;

  int get cachedBytes => _cachedBytes;
  int get cachedCount => _cache.length;

  /// 校验常见光栅图片魔数（JPEG / PNG / GIF / WEBP / BMP / ICO），拒绝伪装 Content-Type 的非图片载荷进入 48 MB LRU。
  static bool hasValidImageMagicBytes(Uint8List bytes) {
    final len = bytes.length;
    if (len < 4) {
      return false;
    }
    // JPEG: FF D8 FF
    if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
      return true;
    }
    // PNG: 89 50 4E 47 0D 0A 1A 0A
    if (len >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return true;
    }
    // GIF87a / GIF89a
    if (len >= 6 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38 &&
        (bytes[4] == 0x37 || bytes[4] == 0x39) &&
        bytes[5] == 0x61) {
      return true;
    }
    // WEBP: RIFF....WEBP
    if (len >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true;
    }
    // BMP: BM (至少 14 字节文件头)
    if (len >= 14 && bytes[0] == 0x42 && bytes[1] == 0x4D) {
      return true;
    }
    // ICO: 00 00 01 00 且至少含 1 张图
    if (len >= 6 &&
        bytes[0] == 0x00 &&
        bytes[1] == 0x00 &&
        bytes[2] == 0x01 &&
        bytes[3] == 0x00 &&
        (bytes[4] != 0 || bytes[5] != 0)) {
      return true;
    }
    return false;
  }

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

  bool _isCurrentlyFailed(String key) {
    final at = _failedAt[key];
    if (at == null) {
      return false;
    }
    if (_clock().difference(at) >= failedTtl) {
      _failedAt.remove(key);
      return false;
    }
    return true;
  }

  bool hasFailed(String url, {required bool allowLan}) =>
      _isCurrentlyFailed(_key(url, allowLan));

  /// 加载封面字节；不安全、超限或失败时返回 null（绝不抛出到 UI）。
  /// 传入 [allowLanProvider] 后，重定向与 DNS 解析阶段实时核验最新局域网权限（P0-B）。
  Future<Uint8List?> load(
    String url, {
    required bool allowLan,
    bool Function()? allowLanProvider,
  }) {
    final liveAllowLan = allowLanProvider?.call() ?? allowLan;
    final trimmed = url.trim();
    if (trimmed.isEmpty ||
        !SecurityGuard.checkUrl(trimmed, allowLan: liveAllowLan).allowed) {
      return Future.value(null);
    }
    final key = _key(trimmed, liveAllowLan);
    final cached = peek(trimmed, allowLan: liveAllowLan);
    if (cached != null) {
      return Future.value(cached);
    }
    if (_isCurrentlyFailed(key)) {
      return Future.value(null);
    }
    return _inflight.putIfAbsent(
      key,
      () => _fetch(key, trimmed, liveAllowLan, allowLanProvider),
    );
  }

  Future<Uint8List?> _fetch(
    String key,
    String url,
    bool allowLan,
    bool Function()? allowLanProvider,
  ) async {
    try {
      final res = await _httpClient.getBytes(
        url,
        allowLan: allowLan,
        allowLanProvider: allowLanProvider,
        timeout: coverTimeout,
        maxBytes: maxCoverBytes,
        accept: 'image/*',
      );
      if (allowLanProvider != null && !allowLanProvider()) {
        final recheck =
            SecurityGuard.checkUrl(res.finalUri.toString(), allowLan: false);
        if (!recheck.allowed) {
          return null;
        }
      }
      final contentType = (res.headers['content-type'] ?? '').toLowerCase();
      if (res.bytes.isEmpty ||
          contentType.startsWith('text/') ||
          !hasValidImageMagicBytes(res.bytes)) {
        _markFailed(key);
        return null;
      }
      _store(key, res.bytes);
      return res.bytes;
    } on SafeHttpException catch (e) {
      if (e.blockReason != SecurityBlockReason.lanAddressBlocked) {
        _markFailed(key);
      }
      return null;
    } catch (_) {
      _markFailed(key);
      return null;
    } finally {
      unawaited(Future<void>.microtask(() => _inflight.remove(key)));
    }
  }

  void _store(String key, Uint8List bytes) {
    _failedAt.remove(key);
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
    final now = _clock();
    _failedAt.remove(key);
    while (_failedAt.isNotEmpty &&
        now.difference(_failedAt.values.first) >= failedTtl) {
      _failedAt.remove(_failedAt.keys.first);
    }
    while (_failedAt.length >= maxFailedEntries && _failedAt.isNotEmpty) {
      _failedAt.remove(_failedAt.keys.first);
    }
    _failedAt[key] = now;
  }

  void clear() {
    _cache.clear();
    _failedAt.clear();
    _cachedBytes = 0;
  }
}
