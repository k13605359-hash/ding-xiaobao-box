import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../constants/app_meta.dart';
import '../security/log_sanitizer.dart';
import '../security/security_guard.dart';
import 'proxy_config.dart';

/// DNS 解析函数签名（便于测试注入）。
typedef HostLookup = Future<List<InternetAddress>> Function(String host);

/// 安全 HTTP 请求异常（消息已脱敏）。
class SafeHttpException implements Exception {
  SafeHttpException(
    String message, {
    this.statusCode,
    this.blockReason,
  }) : message = LogSanitizer.sanitize(message);

  final String message;
  final int? statusCode;
  final SecurityBlockReason? blockReason;

  @override
  String toString() => message;
}

/// 安全 HTTP 文本响应。
class SafeHttpResponse {
  const SafeHttpResponse({
    required this.statusCode,
    required this.finalUri,
    required this.body,
    required this.headers,
  });

  final int statusCode;
  final Uri finalUri;
  final String body;
  final Map<String, String> headers;
}

/// 安全 HTTP 字节响应（封面图等二进制资源）。
class SafeHttpBytesResponse {
  const SafeHttpBytesResponse({
    required this.statusCode,
    required this.finalUri,
    required this.bytes,
    required this.headers,
  });

  final int statusCode;
  final Uri finalUri;
  final Uint8List bytes;
  final Map<String, String> headers;
}

/// 带严格防线的轻量 HTTP GET 客户端：
/// - 10 秒总超时（跨重定向共享截止时间）
/// - 最多 3 次重定向，且**每一跳**都重过 SecurityGuard + DNS 解析 IP 校验（防 302 SSRF 绕过）
/// - 响应体硬上限（文本默认 5 MB，封面图由调用方收紧到 3 MB），流式计数中止
/// - 宽松按 UTF-8 解码并剥离 BOM（不死卡 Content-Type）
/// - 全部异常信息经 LogSanitizer 脱敏
class SafeHttpClient {
  SafeHttpClient({
    HostLookup? dnsLookup,
    HttpClient Function()? httpClientFactory,
  })  : _dnsLookup = dnsLookup ?? InternetAddress.lookup,
        _httpClientFactory = httpClientFactory ?? HttpClient.new;

  static const Duration defaultTimeout = Duration(seconds: 10);
  static const int maxRedirects = 3;
  static const int maxResponseBytes = 5 * 1024 * 1024;

  final HostLookup _dnsLookup;
  final HttpClient Function() _httpClientFactory;

  /// 将字节上限格式化为白话（如 5 MB / 512 KB）。
  static String formatLimit(int bytes) {
    const mb = 1024 * 1024;
    if (bytes % mb == 0) {
      return '${bytes ~/ mb} MB';
    }
    return '${(bytes / 1024).ceil()} KB';
  }

  /// 校验一组已解析 IP：空列表或任意一个落入回环/链路本地/保留（或未授权的局域网）即拦截（Fail-Closed）。
  static SecurityCheckResult checkResolvedAddresses(
    List<InternetAddress> addresses, {
    required bool allowLan,
  }) {
    if (addresses.isEmpty) {
      return SecurityCheckResult.block(
        SecurityBlockReason.invalidUrl,
        '域名未返回任何有效 IP 地址，已中止连接。',
      );
    }
    for (final addr in addresses) {
      final ipCheck = SecurityGuard.checkIpAddress(addr, allowLan: allowLan);
      if (!ipCheck.allowed) {
        return ipCheck;
      }
    }
    return SecurityCheckResult.allowIp();
  }

  Future<SafeHttpResponse> getText(
    String rawUrl, {
    bool allowLan = false,
    bool Function()? allowLanProvider,
    Map<String, String> headers = const {},
    Duration timeout = defaultTimeout,
  }) async {
    final raw = await getBytes(
      rawUrl,
      allowLan: allowLan,
      allowLanProvider: allowLanProvider,
      headers: headers,
      timeout: timeout,
      maxBytes: maxResponseBytes,
      accept: 'application/json, text/plain, */*',
    );
    var body = utf8.decode(raw.bytes, allowMalformed: true);
    if (body.startsWith('\uFEFF')) {
      body = body.substring(1);
    }
    return SafeHttpResponse(
      statusCode: raw.statusCode,
      finalUri: raw.finalUri,
      body: body,
      headers: raw.headers,
    );
  }

  Future<SafeHttpBytesResponse> getBytes(
    String rawUrl, {
    bool allowLan = false,
    bool Function()? allowLanProvider,
    Map<String, String> headers = const {},
    Duration timeout = defaultTimeout,
    int maxBytes = maxResponseBytes,
    String accept = '*/*',
  }) async {
    final deadline = DateTime.now().add(timeout);
    final limitText = formatLimit(maxBytes);
    var currentUrl = rawUrl.trim();

    for (var hop = 0; hop <= maxRedirects; hop++) {
      // 每一跳建连前实时重读局域网开关，防止请求中途撤销权限后 3xx 重定向继续打内网。
      final hopAllowLan = allowLanProvider?.call() ?? allowLan;
      final urlCheck = SecurityGuard.checkUrl(
        currentUrl,
        allowLan: hopAllowLan,
      );
      if (!urlCheck.allowed || urlCheck.normalizedUri == null) {
        throw SafeHttpException(
          urlCheck.message,
          blockReason: urlCheck.reason,
        );
      }
      final uri = urlCheck.normalizedUri!;

      // 每一跳只生成一份唯一代理裁决，同时供 DNS 预检与本跳 HttpClient 使用。
      final proxyResolution = NetworkProxyRuntime.resolveFor(uri);
      if (!proxyResolution.isProxied && !SecurityGuard.isIpLiteral(uri.host)) {
        final remainingForDns = _remainingTime(deadline);
        List<InternetAddress> addresses;
        try {
          addresses = await _dnsLookup(uri.host).timeout(remainingForDns);
        } on TimeoutException {
          throw SafeHttpException('请求超时（超过 ${timeout.inSeconds} 秒）。');
        } catch (e) {
          throw SafeHttpException(
            '域名解析失败：${LogSanitizer.sanitize(uri.host)}（${e.toString()}）',
          );
        }
        // DNS 返回后再次确认实时局域网开关，避免等待 DNS 期间已撤销权限。
        final liveAllowLan = allowLanProvider?.call() ?? allowLan;
        final ipCheck = checkResolvedAddresses(
          addresses,
          allowLan: liveAllowLan,
        );
        if (!ipCheck.allowed) {
          throw SafeHttpException(
            ipCheck.message,
            blockReason: ipCheck.reason,
          );
        }
      }

      // 真正建连前再次核验实时局域网权限。
      final preConnAllowLan = allowLanProvider?.call() ?? allowLan;
      if (preConnAllowLan != hopAllowLan) {
        final recheck = SecurityGuard.checkUrl(
          currentUrl,
          allowLan: preConnAllowLan,
        );
        if (!recheck.allowed) {
          throw SafeHttpException(
            recheck.message,
            blockReason: recheck.reason,
          );
        }
      }

      final client = _httpClientFactory();
      try {
        _applyProxy(client, proxyResolution);
        final remainingForConn = _remainingTime(deadline);
        client.connectionTimeout = remainingForConn;

        final request = await client.getUrl(uri).timeout(remainingForConn);
        request.followRedirects = false;
        request.headers.set(
          HttpHeaders.userAgentHeader,
          AppMeta.defaultBrowserUserAgent,
        );
        request.headers.set(HttpHeaders.acceptHeader, accept);
        headers.forEach((key, value) {
          if (key.trim().isNotEmpty && value.isNotEmpty) {
            request.headers.set(key.trim(), value);
          }
        });

        final response = await request.close().timeout(_remainingTime(deadline));
        final statusCode = response.statusCode;

        // 逐跳手动处理 3xx 重定向，确保每一跳 Location 均重新经过安全校验。
        if (_isRedirectStatus(statusCode)) {
          await response.drain<void>().timeout(_remainingTime(deadline));
          if (hop >= maxRedirects) {
            throw SafeHttpException('重定向次数超过上限（最多 $maxRedirects 次）。');
          }
          final location = response.headers.value(HttpHeaders.locationHeader);
          if (location == null || location.trim().isEmpty) {
            throw SafeHttpException('服务端返回重定向（HTTP $statusCode），但缺少目标地址。');
          }
          final nextUri = uri.resolve(location.trim());
          currentUrl = nextUri.toString();
          continue;
        }

        if (statusCode < 200 || statusCode >= 300) {
          await response.drain<void>().timeout(_remainingTime(deadline));
          throw SafeHttpException(
            '接口请求失败（HTTP $statusCode）：${LogSanitizer.sanitize(currentUrl)}',
            statusCode: statusCode,
          );
        }

        if (response.contentLength > maxBytes) {
          throw SafeHttpException('响应体超过 $limitText 安全上限，已中止读取。');
        }

        final builder = BytesBuilder(copy: false);
        var totalBytes = 0;
        await for (final chunk in response.timeout(_remainingTime(deadline))) {
          totalBytes += chunk.length;
          if (totalBytes > maxBytes) {
            throw SafeHttpException('响应体超过 $limitText 安全上限，已中止读取。');
          }
          builder.add(chunk);
        }

        final responseHeaders = <String, String>{};
        response.headers.forEach((name, values) {
          if (values.isNotEmpty) {
            responseHeaders[name.toLowerCase()] = values.join(', ');
          }
        });

        return SafeHttpBytesResponse(
          statusCode: statusCode,
          finalUri: uri,
          bytes: builder.takeBytes(),
          headers: Map<String, String>.unmodifiable(responseHeaders),
        );
      } on SafeHttpException {
        rethrow;
      } on TimeoutException {
        throw SafeHttpException('请求超时（超过 ${timeout.inSeconds} 秒）。');
      } on SocketException catch (e) {
        throw SafeHttpException(
          '网络连接失败：${LogSanitizer.sanitize(e.message)}（${LogSanitizer.sanitize(currentUrl)}）',
        );
      } on HttpException catch (e) {
        throw SafeHttpException(
          'HTTP 协议异常：${LogSanitizer.sanitize(e.message)}',
        );
      } catch (e) {
        throw SafeHttpException(
          '请求异常：${LogSanitizer.sanitize(e.toString())}',
        );
      } finally {
        client.close(force: true);
      }
    }

    throw SafeHttpException('重定向次数超过上限（最多 $maxRedirects 次）。');
  }

  /// 将本跳已裁决的代理指令写入 HttpClient（Fail-Closed：写入失败一律中止建连，
  /// 绝不跳过 DNS 预检后静默直连或绕过 DIRECT 覆盖系统代理）。
  static void _applyProxy(HttpClient client, ProxyResolution resolution) {
    try {
      client.findProxy = (_) => resolution.findProxyDirective;
    } catch (e) {
      throw SafeHttpException(
        '网络代理规则写入失败，已中止请求：${LogSanitizer.sanitize(e.toString())}',
      );
    }
  }

  static bool _isRedirectStatus(int code) {
    return code == 301 ||
        code == 302 ||
        code == 303 ||
        code == 307 ||
        code == 308;
  }

  static Duration _remainingTime(DateTime deadline) {
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      throw TimeoutException('request deadline exceeded');
    }
    return remaining;
  }
}
