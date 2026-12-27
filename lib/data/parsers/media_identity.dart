import 'dart:convert';

import '../../core/security/log_sanitizer.dart';

/// 常见动态 CDN 过期时间戳/临时鉴权参数名（不作为剧集稳定身份的一部分）。
const Set<String> _volatileMediaQueryKeys = {
  'txtime',
  'wstime',
  'expires',
  'expire',
  'exp',
  'ts',
  'timestamp',
  'deadline',
  'wssecret',
  'txsecret',
  'sign_time',
  'validtime',
};

/// 为剧集生成可复现的稳定本地标识，避免续播记录里保存播放地址或受动态签名参数干扰。
String mediaIdentity(String kind, List<String> fields, {Uri? uri}) {
  final values = [...fields, if (uri != null) _mediaKey(uri)];
  // 固定的 64 位 FNV-1a，仅用作本地稳定标识。
  var hash = 0xcbf29ce484222325;
  for (final byte in utf8.encode(jsonEncode(values))) {
    hash = (hash ^ byte) * 0x100000001b3;
  }
  return '${kind}_${hash.toRadixString(16)}';
}

/// 保留能区分内容的普通查询参数，忽略凭据、动态 CDN 签名/过期时间戳与 fragment。
String _mediaKey(Uri uri) {
  final base = uri.replace(userInfo: '', query: '', fragment: '');
  try {
    final params = uri.queryParametersAll;
    final keys = params.keys
        .where((k) {
          final lower = k.trim().toLowerCase();
          return !LogSanitizer.isSensitiveKey(lower) &&
              !_volatileMediaQueryKeys.contains(lower);
        })
        .toList()
      ..sort();
    return base
        .replace(queryParameters: {for (final key in keys) key: params[key]!})
        .toString();
  } on FormatException {
    return LogSanitizer.sanitizeUrl(base.toString());
  }
}
