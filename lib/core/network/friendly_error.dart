import 'dart:async';
import 'dart:io';

import '../../data/parsers/standard_vod_parser.dart';
import '../../data/parsers/subscription_parser.dart';
import '../security/log_sanitizer.dart';
import '../security/security_guard.dart';
import 'safe_http_client.dart';

/// 面向普通用户的大白话错误诊断结果（已脱敏，绝不泄漏敏感凭据）。
class FriendlyErrorDiagnosis {
  const FriendlyErrorDiagnosis({
    required this.title,
    required this.detail,
    this.nextStep,
  });

  final String title;
  final String detail;
  final String? nextStep;

  String get fullMessage {
    final parts = <String>[detail];
    if (nextStep != null && nextStep!.trim().isNotEmpty) {
      parts.add(nextStep!.trim());
    }
    return LogSanitizer.sanitize(parts.join(' '));
  }
}

/// 统一失败人话排障器：把底层 HTTP / 解析 / 安全拦截异常翻译为大白话原因与下一步操作。
abstract final class FriendlyErrorFormatter {
  static String format(Object error, {bool isWebDav = false}) {
    return diagnose(error, isWebDav: isWebDav).fullMessage;
  }

  static FriendlyErrorDiagnosis diagnose(
    Object error, {
    bool isWebDav = false,
  }) {
    final raw = LogSanitizer.sanitize(_stripExceptionPrefix(error.toString()));
    final lower = raw.toLowerCase();

    // 1. WebDAV 401/403 鉴权或写入权限问题
    if (error is SafeHttpException) {
      final code = error.statusCode;
      if (isWebDav && (code == 401 || code == 403)) {
        if (lower.contains('digest') || raw.contains('仅支持 Basic')) {
          return FriendlyErrorDiagnosis(
            title: '服务端认证方式不兼容',
            detail: raw,
            nextStep: '请在服务端开启 Basic Auth 或使用应用专用密码后重试。',
          );
        }
        return const FriendlyErrorDiagnosis(
          title: '账号或权限未通过',
          detail: '账号或密码不正确，或服务器未开启 WebDAV 写入权限。',
          nextStep: '请核对用户名、应用专用密码与目录读写权限后重试。',
        );
      }

      // 2. 只有普通内网地址可以通过局域网开关放行。
      if (error.blockReason == SecurityBlockReason.lanAddressBlocked) {
        return const FriendlyErrorDiagnosis(
          title: '局域网/内网地址已被拦截',
          detail: '检测到这是局域网/内网地址，如需连接家里的 NAS 或本地源，请先在视频源页打开「允许局域网源」。',
        );
      }
    }

    if (isWebDav &&
        (lower.contains('401') ||
            lower.contains('403') ||
            lower.contains('unauthorized') ||
            lower.contains('forbidden'))) {
      return const FriendlyErrorDiagnosis(
        title: '账号或权限未通过',
        detail: '账号或密码不正确，或服务器未开启 WebDAV 写入权限。',
        nextStep: '请核对用户名、应用专用密码与目录读写权限后重试。',
      );
    }

    final reason = error is SafeHttpException ? error.blockReason : null;
    if (reason == SecurityBlockReason.loopbackAddress ||
        reason == SecurityBlockReason.linkLocalAddress ||
        reason == SecurityBlockReason.reservedAddress ||
        raw.contains('回环地址') ||
        raw.contains('链路本地地址') ||
        raw.contains('保留地址') ||
        lower.contains('loopback')) {
      return const FriendlyErrorDiagnosis(
        title: '地址受安全策略限制',
        detail: '回环、链路本地或保留地址不能放行，请改用服务器的实际地址。',
      );
    }

    // 3. 文本匹配的局域网/内网拦截
    if (raw.contains('局域网') ||
        raw.contains('内网') ||
        lower.contains('private ip')) {
      return const FriendlyErrorDiagnosis(
        title: '局域网/内网地址已被拦截',
        detail: '检测到这是局域网/内网地址，如需连接家里的 NAS 或本地源，请先在视频源页打开「允许局域网源」。',
      );
    }

    // 4. 全 JS / 非标准脚本插件清单
    if (error is SubscriptionParseException &&
        (raw.contains('非标准') || raw.contains('脚本插件'))) {
      return const FriendlyErrorDiagnosis(
        title: '不支持脚本插件源',
        detail: '该清单里都是网页脚本插件，出于安全本软件不运行外部脚本，请换用标准 JSON 视频源。',
      );
    }
    if (raw.contains('非标准') && raw.contains('脚本')) {
      return const FriendlyErrorDiagnosis(
        title: '不支持脚本插件源',
        detail: '该清单里都是网页脚本插件，出于安全本软件不运行外部脚本，请换用标准 JSON 视频源。',
      );
    }

    // 5. 返回 HTML 网页 / 非 JSON 格式
    if (error is VodParseException ||
        error is FormatException ||
        lower.contains('<!doctype') ||
        lower.contains('<html') ||
        raw.contains('不是合法的 JSON') ||
        raw.contains('不是有效的 JSON') ||
        raw.contains('Unexpected character')) {
      if (raw.contains('业务异常') || raw.contains('业务失败')) {
        return FriendlyErrorDiagnosis(
          title: '视频源接口返回异常',
          detail: raw,
          nextStep: '请稍后重试，或切换其它可用视频源。',
        );
      }
      return const FriendlyErrorDiagnosis(
        title: '接口返回的不是标准 JSON',
        detail:
            '这个地址返回的是网页而不是视频接口，请检查是不是填成了网站主页（标准接口通常以 /api.php/provide/vod 结尾）。',
      );
    }

    // 6. 超时 / DNS 失败 / 网络不可达
    if (error is TimeoutException ||
        error is SocketException ||
        error is HandshakeException ||
        raw.contains('超时') ||
        lower.contains('timed out') ||
        lower.contains('failed host lookup') ||
        lower.contains('socketexception') ||
        lower.contains('connection refused') ||
        lower.contains('connection reset') ||
        lower.contains('handshake') ||
        lower.contains('dns')) {
      return const FriendlyErrorDiagnosis(
        title: '网络连接失败',
        detail: '当前网络连不上该地址，请检查网络连通性，或前往「设置 → 网络代理」检查代理配置。',
      );
    }

    // 7. 兜底返回脱敏后的可读提示
    return FriendlyErrorDiagnosis(
      title: '请求未能完成',
      detail: raw.isEmpty ? '发生未知错误，请稍后重试。' : raw,
    );
  }

  static String _stripExceptionPrefix(String raw) {
    var text = raw.trim();
    const prefixes = [
      'SafeHttpException: ',
      'VodParseException: ',
      'SubscriptionParseException: ',
      'FormatException: ',
      'Exception: ',
    ];
    for (final p in prefixes) {
      if (text.startsWith(p)) {
        text = text.substring(p.length).trim();
      }
    }
    return text;
  }
}
