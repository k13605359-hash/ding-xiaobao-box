import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../security/log_sanitizer.dart';
import '../security/security_guard.dart';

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

/// 带严格防线的轻量 HTTP GET 客户端：
/// - 10 秒总超时（跨重定向共享截止时间）
/// - 最多 3 次重定向，且**每一跳**都重过 SecurityGuard + DNS 解析 IP 校验（防 302 SSRF 绕过）
/// - 响应体硬上限 5 MB（流式计数中止）
/// - 宽松按 UTF-8 解码并剥离 BOM（不死卡 Content-Type）
/// - 全部异常信息经 LogSanitizer 脱敏
class SafeHttpClient {
  SafeHttpClient({
    Future<List<InternetAddress>> Function(String host)? dnsLookup,
    HttpClient Function()? httpClientFactory,
  })  : _dnsLookup = dnsLookup ?? InternetAddress.lookup,
        _httpClientFactory = httpClientFactory ?? HttpClient.new;

  static const Duration defaultTimeout = Duration(seconds: 10);
  static const int maxRedirects = 3;
  static const int maxResponseBytes = 5 * 1024 * 1024;

  final Future<List<InternetAddress>> Function(String host) _dnsLookup;
  final HttpClient Function() _httpClientFactory;

  Future<SafeHttpResponse> getText(
    String rawUrl, {
    bool allowLan = false,
    Map<String, String> headers = const {},
    Duration timeout = defaultTimeout,
  }) async {
    final deadline = DateTime.now().add(timeout);
    var currentUrl = rawUrl.trim();

    for (var hop = 0; hop <= maxRedirects; hop++) {
      final urlCheck = SecurityGuard.checkUrl(currentUrl, allowLan: allowLan);
      if (!urlCheck.allowed || urlCheck.normalizedUri == null) {
        throw SafeHttpException(
          urlCheck.message,
          blockReason: urlCheck.reason,
        );
      }
      final uri = urlCheck.normalizedUri!;

      // 对非 IP 字面量的域名先做 DNS 解析校验，防域名解析到内网/回环地址（SSRF）。
      if (!SecurityGuard.isIpLiteral(uri.host)) {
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
        for (final addr in addresses) {
          final ipCheck =
              SecurityGuard.checkIpAddress(addr, allowLan: allowLan);
          if (!ipCheck.allowed) {
            throw SafeHttpException(
              ipCheck.message,
              blockReason: ipCheck.reason,
            );
          }
        }
      }

      final client = _httpClientFactory();
      try {
        final remainingForConn = _remainingTime(deadline);
        client.connectionTimeout = remainingForConn;

        final request = await client.getUrl(uri).timeout(remainingForConn);
        request.followRedirects = false;
        request.headers.set(HttpHeaders.userAgentHeader, 'DingXiaoBaoBox/0.2');
        request.headers.set(
          HttpHeaders.acceptHeader,
          'application/json, text/plain, */*',
        );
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

        if (response.contentLength > maxResponseBytes) {
          throw SafeHttpException('响应体超过 5 MB 安全上限，已中止读取。');
        }

        final builder = BytesBuilder(copy: false);
        var totalBytes = 0;
        await for (final chunk in response.timeout(_remainingTime(deadline))) {
          totalBytes += chunk.length;
          if (totalBytes > maxResponseBytes) {
            throw SafeHttpException('响应体超过 5 MB 安全上限，已中止读取。');
          }
          builder.add(chunk);
        }

        var body = utf8.decode(builder.takeBytes(), allowMalformed: true);
        if (body.startsWith('\uFEFF')) {
          body = body.substring(1);
        }

        final responseHeaders = <String, String>{};
        response.headers.forEach((name, values) {
          if (values.isNotEmpty) {
            responseHeaders[name.toLowerCase()] = values.join(', ');
          }
        });

        return SafeHttpResponse(
          statusCode: statusCode,
          finalUri: uri,
          body: body,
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
