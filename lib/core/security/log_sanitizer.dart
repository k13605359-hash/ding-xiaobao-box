/// 日志、报错与界面展示用的 URL / 请求头脱敏工具。
abstract final class LogSanitizer {
  static final RegExp _embeddedUrlRegex = RegExp(
    r'''https?://[^\s"'<>]+''',
    caseSensitive: false,
  );
  static final RegExp _authHeaderRegex = RegExp(
    r'''(authorization\s*[:=]\s*)(basic|bearer|digest)\s+[^\s,;"'<>]+''',
    caseSensitive: false,
  );
  static final RegExp _standaloneBasicAuthRegex = RegExp(
    r'\bBasic\s+[A-Za-z0-9+/=]{8,}',
  );
  static final RegExp _inlineSecretPairRegex = RegExp(
    r'''\b(password|passwd|pwd|secret|token)\s*[:=]\s*[^\s,;"'<>&#|]+''',
    caseSensitive: false,
  );

  static const Set<String> _exactSensitiveKeys = {
    'token',
    'auth',
    'key',
    'pwd',
    'pass',
    'password',
    'secret',
    'sign',
    'signature',
    'cookie',
    'session',
    'sid',
  };

  static const List<String> _sensitiveKeyFragments = [
    'token',
    'secret',
    'password',
    'passwd',
    'apikey',
    'api_key',
    'auth',
    'pwd',
  ];

  /// 判断参数名或请求头名是否属于敏感字段。
  static bool isSensitiveKey(String key) {
    final normalized = key.trim().toLowerCase();
    if (normalized.isEmpty) {
      return false;
    }
    if (_exactSensitiveKeys.contains(normalized)) {
      return true;
    }
    for (final fragment in _sensitiveKeyFragments) {
      if (normalized.contains(fragment)) {
        return true;
      }
    }
    return false;
  }

  /// 对任意文本（报错信息、日志或单独 URL）执行脱敏。
  static String sanitize(String input) {
    if (input.isEmpty) {
      return input;
    }
    var text = input.replaceAllMapped(
      _embeddedUrlRegex,
      (match) => sanitizeUrl(match.group(0)!),
    );
    text = text.replaceAllMapped(
      _authHeaderRegex,
      (match) => '${match.group(1)}${match.group(2)} ***',
    );
    text = text.replaceAll(_standaloneBasicAuthRegex, 'Basic ***');
    text = text.replaceAllMapped(
      _inlineSecretPairRegex,
      (match) => '${match.group(1)}=***',
    );
    return _sanitizePipeSegments(text);
  }

  /// 对文本执行常规脱敏，并额外抹除指定的敏感明文（如 WebDAV 密码或 Base64 令牌）。
  static String sanitizeWithSecrets(
    String input,
    Iterable<String> secrets,
  ) {
    if (input.isEmpty) {
      return input;
    }
    var text = input;
    for (final secret in secrets) {
      if (secret.isNotEmpty) {
        text = text.replaceAll(secret, '***');
      }
    }
    return sanitize(text);
  }

  /// 对单个 URL 执行脱敏：隐藏 userinfo 与敏感查询参数值，保留明文 `***`。
  static String sanitizeUrl(String rawUrl) {
    if (rawUrl.isEmpty) {
      return rawUrl;
    }

    // 保留 M3U 风格 `url|Key=Value&...` 后缀并单独脱敏。
    String urlPart = rawUrl;
    String? pipeSuffix;
    final pipeIdx = rawUrl.indexOf('|');
    if (pipeIdx > 0) {
      urlPart = rawUrl.substring(0, pipeIdx);
      pipeSuffix = rawUrl.substring(pipeIdx + 1);
    }

    // 分离 fragment，避免手动改写时丢失 `#...`。
    String? fragment;
    final hashIdx = urlPart.indexOf('#');
    if (hashIdx != -1) {
      fragment = urlPart.substring(hashIdx + 1);
      urlPart = urlPart.substring(0, hashIdx);
    }

    // 分离 query string，手动逐段替换，避免 Uri.replace 将 `*` 编码为 `%2A`。
    String? query;
    final queryIdx = urlPart.indexOf('?');
    if (queryIdx != -1) {
      query = urlPart.substring(queryIdx + 1);
      urlPart = urlPart.substring(0, queryIdx);
    }

    // 脱敏 scheme://userinfo@host。
    final schemeIdx = urlPart.indexOf('://');
    if (schemeIdx != -1) {
      final authorityStart = schemeIdx + 3;
      final pathStart = urlPart.indexOf('/', authorityStart);
      final authorityEnd = pathStart == -1 ? urlPart.length : pathStart;
      final authority = urlPart.substring(authorityStart, authorityEnd);
      final atIdx = authority.lastIndexOf('@');
      if (atIdx != -1) {
        final hostPort = authority.substring(atIdx + 1);
        urlPart =
            '${urlPart.substring(0, authorityStart)}***@$hostPort${urlPart.substring(authorityEnd)}';
      }
    }

    final buffer = StringBuffer(urlPart);
    if (query != null) {
      buffer.write('?');
      buffer.write(_sanitizeQueryPairs(query));
    }
    if (fragment != null) {
      buffer.write('#');
      buffer.write(fragment);
    }
    if (pipeSuffix != null) {
      buffer.write('|');
      buffer.write(_sanitizeQueryPairs(pipeSuffix));
    }
    return buffer.toString();
  }

  static String _sanitizePipeSegments(String text) {
    final pipeIdx = text.indexOf('|');
    if (pipeIdx == -1) {
      return text;
    }
    // 仅处理形如 `|Authorization=...` 或 `|Cookie=...` 的键值对后缀。
    final before = text.substring(0, pipeIdx);
    final after = text.substring(pipeIdx + 1);
    if (!after.contains('=')) {
      return text;
    }
    return '$before|${_sanitizeQueryPairs(after)}';
  }

  static String _sanitizeQueryPairs(String rawPairs) {
    if (rawPairs.isEmpty) {
      return rawPairs;
    }
    final parts = rawPairs.split('&');
    final masked = <String>[];
    for (final part in parts) {
      if (part.isEmpty) {
        masked.add(part);
        continue;
      }
      final eqIdx = part.indexOf('=');
      if (eqIdx == -1) {
        masked.add(part);
        continue;
      }
      final key = part.substring(0, eqIdx);
      final decodedKey = _safeDecode(key);
      if (isSensitiveKey(key) || isSensitiveKey(decodedKey)) {
        masked.add('$key=***');
      } else {
        masked.add(part);
      }
    }
    return masked.join('&');
  }

  static String _safeDecode(String value) {
    try {
      return Uri.decodeQueryComponent(value);
    } catch (_) {
      return value;
    }
  }
}
