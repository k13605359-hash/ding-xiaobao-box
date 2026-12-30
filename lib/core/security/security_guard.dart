import 'dart:io';

/// URL 拦截原因分类。
enum SecurityBlockReason {
  invalidUrl,
  unsupportedScheme,
  loopbackAddress,
  linkLocalAddress,
  lanAddressBlocked,
  reservedAddress,
  nonDirectStream,
}

/// URL / IP 安全校验结果。
class SecurityCheckResult {
  const SecurityCheckResult._({
    required this.allowed,
    required this.message,
    this.reason,
    this.normalizedUri,
  });

  factory SecurityCheckResult.allow(Uri uri) => SecurityCheckResult._(
        allowed: true,
        message: 'ok',
        normalizedUri: uri,
      );

  factory SecurityCheckResult.allowIp() => const SecurityCheckResult._(
        allowed: true,
        message: 'ok',
      );

  factory SecurityCheckResult.block(
    SecurityBlockReason reason,
    String message,
  ) =>
      SecurityCheckResult._(
        allowed: false,
        reason: reason,
        message: message,
      );

  final bool allowed;
  final SecurityBlockReason? reason;
  final String message;
  final Uri? normalizedUri;
}

/// 拆分后的播放地址与可选 HTTP 请求头。
class ExtractedStreamUrl {
  const ExtractedStreamUrl({
    required this.url,
    required this.headers,
  });

  final String url;
  final Map<String, String> headers;
}

/// 解析 M3U/JSON 中常见的 `url|User-Agent=...&Referer=...` 附加请求头语法。
abstract final class StreamUrlExtractor {
  static ExtractedStreamUrl extract(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return const ExtractedStreamUrl(url: '', headers: {});
    }

    final schemeIdx = trimmed.indexOf('://');
    final searchStart = schemeIdx == -1 ? 0 : schemeIdx + 3;
    final pipeIdx = trimmed.indexOf('|', searchStart);
    if (pipeIdx == -1) {
      return ExtractedStreamUrl(url: trimmed, headers: const {});
    }

    final urlPart = trimmed.substring(0, pipeIdx).trim();
    final headerPart = trimmed.substring(pipeIdx + 1).trim();
    if (headerPart.isEmpty) {
      return ExtractedStreamUrl(url: urlPart, headers: const {});
    }

    final headers = <String, String>{};
    for (final segment in headerPart.split('&')) {
      final pair = segment.trim();
      if (pair.isEmpty) {
        continue;
      }
      final eqIdx = pair.indexOf('=');
      if (eqIdx <= 0) {
        continue;
      }
      final rawKey = pair.substring(0, eqIdx).trim();
      final rawValue = pair.substring(eqIdx + 1).trim();
      final key = _normalizeHeaderName(_safeDecode(rawKey));
      final value = _stripControlChars(_safeDecode(rawValue));
      if (key.isNotEmpty && value.isNotEmpty) {
        headers[key] = value;
      }
    }

    return ExtractedStreamUrl(
      url: urlPart,
      headers: Map<String, String>.unmodifiable(headers),
    );
  }

  static String _normalizeHeaderName(String rawName) {
    final clean = _stripControlChars(rawName).trim();
    final lower = clean.toLowerCase();
    if (lower == 'user-agent') {
      return 'User-Agent';
    }
    if (lower == 'referer' || lower == 'referrer') {
      return 'Referer';
    }
    return clean;
  }

  static String _stripControlChars(String value) {
    return value.replaceAll(RegExp(r'[\r\n\0]'), '');
  }

  static String _safeDecode(String value) {
    try {
      return Uri.decodeComponent(value);
    } catch (_) {
      return value;
    }
  }
}

/// 客户端 URL 协议白名单与内网/SSRF 防护核心。
abstract final class SecurityGuard {
  static final RegExp _controlCharsRegex = RegExp(r'[\r\n\0]');

  static const Set<String> _nonDirectExtensions = {
    '.html',
    '.htm',
    '.shtml',
    '.xhtml',
    '.asp',
    '.aspx',
    '.jsp',
    '.php',
    '.js',
    '.css',
    '.png',
    '.jpg',
    '.jpeg',
    '.gif',
    '.webp',
    '.svg',
    '.pdf',
    '.zip',
    '.rar',
    '.exe',
    '.apk',
  };

  static const Set<String> _knownMediaExtensions = {
    '.m3u8',
    '.m3u',
    '.mp4',
    '.m4v',
    '.mkv',
    '.webm',
    '.ts',
    '.flv',
    '.mov',
    '.mpd',
    '.mp3',
    '.aac',
    '.m4a',
  };

  /// 常见资源站无后缀网页播放器路径段（如非凡资源 `https://.../share/<hash>` 返回 HTML 页面）。
  /// 仅在 URL 路径本身不带已知媒体后缀时生效，绝不误伤真正指向 `.m3u8`/`.mp4` 的地址。
  static const Set<String> _nonDirectWebPathSegments = {
    'share',
    'embed',
    'player',
    'vodplay',
    'voddetail',
  };

  /// 校验 URL 是否符合协议白名单及默认内网隔离规则。
  static SecurityCheckResult checkUrl(
    String rawUrl, {
    bool allowLan = false,
  }) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) {
      return SecurityCheckResult.block(
        SecurityBlockReason.invalidUrl,
        '地址不能为空。',
      );
    }
    if (_controlCharsRegex.hasMatch(trimmed)) {
      return SecurityCheckResult.block(
        SecurityBlockReason.invalidUrl,
        '地址包含非法控制字符，已拦截。',
      );
    }

    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme) {
      return SecurityCheckResult.block(
        SecurityBlockReason.invalidUrl,
        '地址格式无效，请检查是否包含 http:// 或 https://。',
      );
    }

    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      return SecurityCheckResult.block(
        SecurityBlockReason.unsupportedScheme,
        '已拦截危险或不支持的协议（$scheme:），仅允许 http:// 与 https://。',
      );
    }

    if (uri.host.isEmpty) {
      return SecurityCheckResult.block(
        SecurityBlockReason.invalidUrl,
        '地址缺少有效的主机名。',
      );
    }

    final host = _normalizeHost(uri.host);
    if (host.isEmpty) {
      return SecurityCheckResult.block(
        SecurityBlockReason.invalidUrl,
        '地址主机名无效。',
      );
    }

    // 回环主机名永远拦截（即使开启局域网开关）。
    if (host == 'localhost' ||
        host.endsWith('.localhost') ||
        host == 'ip6-localhost' ||
        host == 'ip6-loopback') {
      return SecurityCheckResult.block(
        SecurityBlockReason.loopbackAddress,
        '已拦截本机回环地址（$host），出于安全考虑不可放行。',
      );
    }

    // 标准 IPv4 / IPv6 字面量检测。
    final parsedIp = InternetAddress.tryParse(host);
    if (parsedIp != null) {
      final ipCheck = checkIpAddress(parsedIp, allowLan: allowLan);
      if (!ipCheck.allowed) {
        return ipCheck;
      }
      return SecurityCheckResult.allow(uri);
    }

    // 混淆 IPv4（十进制整数 / 十六进制 / 八进制 / 省略点分如 127.1）检测。
    final obfuscatedBytes = _tryParseObfuscatedIpv4(host);
    if (obfuscatedBytes != null) {
      final ipCheck = _checkIpv4Bytes(obfuscatedBytes, allowLan: allowLan);
      if (!ipCheck.allowed) {
        return ipCheck;
      }
      return SecurityCheckResult.allow(uri);
    }

    // 常见内网域名或无点号短主机名。
    if (host.endsWith('.local') ||
        host.endsWith('.lan') ||
        !host.contains('.')) {
      if (!allowLan) {
        return SecurityCheckResult.block(
          SecurityBlockReason.lanAddressBlocked,
          '已拦截局域网主机（$host）。如需访问内网源，请在“源管理”中开启“允许局域网源”。',
        );
      }
    }

    return SecurityCheckResult.allow(uri);
  }

  /// 判断主机名是否为 IP 字面量（含混淆 IPv4 写法）。
  static bool isIpLiteral(String rawHost) {
    final host = _normalizeHost(rawHost);
    if (host.isEmpty) {
      return false;
    }
    return InternetAddress.tryParse(host) != null ||
        _tryParseObfuscatedIpv4(host) != null;
  }

  /// 校验已解析的 IP 地址。
  static SecurityCheckResult checkIpAddress(
    InternetAddress address, {
    bool allowLan = false,
  }) {
    final raw = address.rawAddress;
    if (address.type == InternetAddressType.IPv4 && raw.length == 4) {
      return _checkIpv4Bytes(raw, allowLan: allowLan);
    }

    if (address.type == InternetAddressType.IPv6 && raw.length == 16) {
      // 解包 IPv4-mapped IPv6（::ffff:x.x.x.x）。
      var isV4Mapped = true;
      for (var i = 0; i < 10; i++) {
        if (raw[i] != 0) {
          isV4Mapped = false;
          break;
        }
      }
      if (isV4Mapped && raw[10] == 0xFF && raw[11] == 0xFF) {
        return _checkIpv4Bytes(raw.sublist(12, 16), allowLan: allowLan);
      }

      // :: 与 ::1（未指定/回环）。
      final allZeroExceptLast =
          raw.sublist(0, 15).every((byte) => byte == 0);
      if (allZeroExceptLast && (raw[15] == 0 || raw[15] == 1)) {
        return SecurityCheckResult.block(
          SecurityBlockReason.loopbackAddress,
          '已拦截 IPv6 回环或未指定地址（${address.address}）。',
        );
      }

      // IPv4-compatible IPv6（::x.x.x.x，如 ::7f00:1 = ::127.0.0.1）：
      // 已废弃但部分系统仍按内嵌 IPv4 路由，统一还原后交给 IPv4 规则校验。
      if (raw.sublist(0, 12).every((byte) => byte == 0)) {
        return _checkIpv4Bytes(raw.sublist(12, 16), allowLan: allowLan);
      }

      // NAT64 知名前缀 64:ff9b::/96 内嵌 IPv4，同样还原校验。
      if (raw[0] == 0x00 &&
          raw[1] == 0x64 &&
          raw[2] == 0xFF &&
          raw[3] == 0x9B &&
          raw.sublist(4, 12).every((byte) => byte == 0)) {
        return _checkIpv4Bytes(raw.sublist(12, 16), allowLan: allowLan);
      }

      // fe80::/10 链路本地地址永远拦截。
      if (raw[0] == 0xFE && (raw[1] & 0xC0) == 0x80) {
        return SecurityCheckResult.block(
          SecurityBlockReason.linkLocalAddress,
          '已拦截 IPv6 链路本地地址（${address.address}）。',
        );
      }

      // ff00::/8 组播地址永远拦截。
      if (raw[0] == 0xFF) {
        return SecurityCheckResult.block(
          SecurityBlockReason.reservedAddress,
          '已拦截 IPv6 保留/组播地址（${address.address}）。',
        );
      }

      // 保留代理软件（Clash / Mihomo）常用 IPv6 Fake-IP 段 fc00::/18（不误拦）。
      final isProxyIpv6FakeIp =
          raw[0] == 0xFC && raw[1] == 0x00 && (raw[2] & 0xC0) == 0x00;

      // fc00::/7 其余唯一本地地址（ULA，含 fd00::/8）受局域网开关控制。
      if ((raw[0] & 0xFE) == 0xFC && !isProxyIpv6FakeIp) {
        if (!allowLan) {
          return SecurityCheckResult.block(
            SecurityBlockReason.lanAddressBlocked,
            '已拦截 IPv6 内网地址（${address.address}）。如需访问，请在“视频源”中开启“允许局域网源”。',
          );
        }
      }
    }

    return SecurityCheckResult.allowIp();
  }

  /// 判断本地文件路径是否为 Windows UNC 网络共享、Win32 设备命名空间或伪装 URI。
  ///
  /// Windows Win32 路径规范化会将任意两个前导斜杠（`\\`、`//`、`\/`、`/\`）识别为 UNC/设备路径
  /// （如 `\\attacker\share\a.m3u`、`\\?\UNC\...`、`\\.\...`），直接读取可触发 SMB 外连泄漏 Net-NTLMv2 哈希。
  static const Set<String> _windowsReservedDeviceNames = {
    'CON',
    'PRN',
    'AUX',
    'NUL',
    'COM1',
    'COM2',
    'COM3',
    'COM4',
    'COM5',
    'COM6',
    'COM7',
    'COM8',
    'COM9',
    'LPT1',
    'LPT2',
    'LPT3',
    'LPT4',
    'LPT5',
    'LPT6',
    'LPT7',
    'LPT8',
    'LPT9',
    'COM¹',
    'COM²',
    'COM³',
    'LPT¹',
    'LPT²',
    'LPT³',
    r'CONIN$',
    r'CONOUT$',
  };

  static bool isUncOrDevicePath(String rawPath) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) {
      return false;
    }
    // 拒绝 NUL 字节与任意 ASCII 控制字符。
    if (RegExp(r'[\x00-\x1F\x7F]').hasMatch(trimmed)) {
      return true;
    }
    // 拦截任意两个前导斜杠（\\、//、\/、/\）及反斜杠+空白伪装（\ server）。
    if (RegExp(r'^[\\/]{2}').hasMatch(trimmed) ||
        RegExp(r'^\\\s').hasMatch(trimmed)) {
      return true;
    }
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('file:') ||
        RegExp(r'^(?:%5c|%2f|[\\/]){2}').hasMatch(lower) ||
        lower.contains('file:%2f%2f')) {
      return true;
    }
    // 拦截形如 scheme:// 或 scheme: 的远程/设备协议伪装（单字母盘符如 C:\ 不受影响）。
    if (RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]+:').hasMatch(trimmed)) {
      return true;
    }
    // 拦截 Windows 盘符相对路径（如 C:foo.mp4、C:）。
    if (RegExp(r'^[a-zA-Z]:(?![\\/])').hasMatch(trimmed)) {
      return true;
    }
    // Windows 根相对路径也能指定 ADS。仅跳过盘符冒号，保留 Android 文件名中的冒号。
    final hasDrive = RegExp(r'^[a-zA-Z]:').hasMatch(trimmed);
    if (!(Platform.isAndroid && trimmed.startsWith('/')) &&
        trimmed.indexOf(':', hasDrive ? 2 : 0) != -1) {
      return true;
    }
    // 逐段校验：拦截未规范化 .. 路径穿越及 Windows 保留设备名（含带后缀如 NUL.mp4）。
    final segments = trimmed.split(RegExp(r'[\\/]'));
    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      if (seg.isEmpty) continue;
      if (i == 0 && RegExp(r'^[a-zA-Z]:$').hasMatch(seg)) continue;
      if (seg.trimRight() == '..') {
        return true;
      }
      final dotIdx = seg.indexOf('.');
      final base = (dotIdx >= 0 ? seg.substring(0, dotIdx) : seg)
          .trim()
          .toUpperCase();
      if (_windowsReservedDeviceNames.contains(base)) {
        return true;
      }
    }
    return false;
  }

  /// 判断是否为安全的本机绝对媒体路径：
  /// 严格拒绝 UNC/设备路径/伪装协议/ADS/保留设备名/..，仅放行 Windows 绝对盘符路径或 POSIX 单斜杠绝对路径。
  static bool isSafeLocalMediaPath(String rawPath) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) {
      return false;
    }
    if (isUncOrDevicePath(trimmed)) {
      return false;
    }
    final isWindowsAbsolute = RegExp(r'^[a-zA-Z]:[\\/].+').hasMatch(trimmed);
    final isPosixAbsolute =
        trimmed.startsWith('/') && !trimmed.startsWith('//') && trimmed.length > 1;
    return isWindowsAbsolute || isPosixAbsolute;
  }

  /// 清洗封面/台标地址：仅保留格式合法且含主机名的 `http://` 或 `https://` URL，其余一律置空。
  static String sanitizeHttpImageUrl(String? rawUrl) {
    final trimmed = (rawUrl ?? '').trim();
    if (trimmed.isEmpty || _controlCharsRegex.hasMatch(trimmed)) {
      return '';
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return '';
    }
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      return '';
    }
    return trimmed;
  }

  /// 补全并清洗真实源常见的相对封面路径、`//img...` 无协议地址与 `mac://` 伪协议封面。
  ///
  /// 严禁放行 `file:`、`javascript:`、`data:` 或 Windows UNC 路径；解析后统一复过 [sanitizeHttpImageUrl]。
  static String resolveHttpImageUrl(String? rawUrl, {Uri? baseUri}) {
    final trimmed = (rawUrl ?? '').trim();
    if (trimmed.isEmpty || _controlCharsRegex.hasMatch(trimmed)) {
      return '';
    }

    final preferredScheme =
        (baseUri != null && (baseUri.scheme == 'http' || baseUri.scheme == 'https'))
            ? baseUri.scheme
            : 'https';

    final lower = trimmed.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return sanitizeHttpImageUrl(trimmed);
    }
    if (lower.startsWith('mac://')) {
      return sanitizeHttpImageUrl('$preferredScheme://${trimmed.substring(6)}');
    }
    if (trimmed.startsWith('//')) {
      return sanitizeHttpImageUrl('$preferredScheme:$trimmed');
    }

    // 显式拦截含其它协议前缀（file:/javascript:/data:）或 Windows UNC/设备路径。
    if (trimmed.contains(':') || isUncOrDevicePath(trimmed)) {
      return '';
    }

    if (baseUri != null &&
        (baseUri.scheme == 'http' || baseUri.scheme == 'https') &&
        baseUri.host.isNotEmpty) {
      try {
        final resolved = baseUri.resolve(trimmed).toString();
        return sanitizeHttpImageUrl(resolved);
      } catch (_) {
        return '';
      }
    }
    return '';
  }

  /// 校验是否为可直接交给播放内核的媒体直链（剔除网页 `.html` 等非直链）。
  static bool isDirectPlayableStreamUrl(String rawUrl) {
    final extracted = StreamUrlExtractor.extract(rawUrl);
    final url = extracted.url;
    if (url.isEmpty || _controlCharsRegex.hasMatch(url)) {
      return false;
    }

    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) {
      return false;
    }
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      return false;
    }
    if (uri.host.isEmpty) {
      return false;
    }

    final path = uri.path.toLowerCase();
    if (path.isEmpty || path == '/') {
      final hasMediaQueryHint = uri.queryParameters.values.any((value) {
        final lower = value.toLowerCase();
        return _knownMediaExtensions.any(lower.endsWith);
      });
      return hasMediaQueryHint;
    }

    final dotIdx = path.lastIndexOf('.');
    final slashIdx = path.lastIndexOf('/');
    if (dotIdx > slashIdx) {
      final ext = path.substring(dotIdx);
      if (_nonDirectExtensions.contains(ext)) {
        return false;
      }
      if (_knownMediaExtensions.contains(ext)) {
        return true;
      }
    }

    // 拦截常见无后缀网页播放器分享页（如 `/share/<id>`、`/embed/<id>`、`/vodplay/<id>`），
    // 防止播放器误把 HTML 网页当视频流打开而黑屏转圈。
    for (final seg in uri.pathSegments) {
      if (_nonDirectWebPathSegments.contains(seg.trim().toLowerCase())) {
        return false;
      }
    }

    // 无扩展名或未知后缀的流接口路径（如 /live/ch1）按直链放行。
    return true;
  }

  /// 为可播放直链线路打分：优先自动选中明确的 HLS（.m3u8）/ DASH（.mpd）直链，
  /// 其次明确的视频文件后缀（.mp4/.mkv 等），最后才是无后缀兜底流，避免误选网页分享线。
  static int directStreamPriorityScore(
    String rawUrl, {
    String lineName = '',
  }) {
    if (!isDirectPlayableStreamUrl(rawUrl)) {
      return -1;
    }
    final extracted = StreamUrlExtractor.extract(rawUrl);
    final uri = Uri.tryParse(extracted.url);
    final path = uri?.path.toLowerCase() ?? '';
    final lowerLine = lineName.trim().toLowerCase();

    if (path.endsWith('.m3u8') || path.endsWith('.mpd')) {
      return lowerLine.contains('m3u8') ? 120 : 100;
    }
    if (lowerLine.contains('m3u8')) {
      return 90;
    }
    final dotIdx = path.lastIndexOf('.');
    final slashIdx = path.lastIndexOf('/');
    if (dotIdx > slashIdx) {
      final ext = path.substring(dotIdx);
      if (_knownMediaExtensions.contains(ext)) {
        return 60;
      }
    }
    return 10;
  }

  static SecurityCheckResult _checkIpv4Bytes(
    List<int> bytes, {
    required bool allowLan,
  }) {
    final a = bytes[0];
    final b = bytes[1];
    final c = bytes[2];
    final d = bytes[3];
    final ipText = '$a.$b.$c.$d';

    // 0.0.0.0/8 与 127.0.0.0/8：永远拦截。
    if (a == 0 || a == 127) {
      return SecurityCheckResult.block(
        SecurityBlockReason.loopbackAddress,
        '已拦截本机回环地址（$ipText），出于安全考虑不可放行。',
      );
    }

    // 169.254.0.0/16：链路本地 / 云元数据地址，永远拦截。
    if (a == 169 && b == 254) {
      return SecurityCheckResult.block(
        SecurityBlockReason.linkLocalAddress,
        '已拦截链路本地/元数据地址（$ipText），出于安全考虑不可放行。',
      );
    }

    // 224.0.0.0/4（组播）与 240.0.0.0/4（保留）：永远拦截。
    if (a >= 224) {
      return SecurityCheckResult.block(
        SecurityBlockReason.reservedAddress,
        '已拦截保留或组播地址（$ipText）。',
      );
    }

    // 局域网 / CGNAT：10.0.0.0/8、172.16.0.0/12、192.168.0.0/16、100.64.0.0/10。
    // 注意：保留 198.18.0.0/15，避免误拦代理软件（Clash/Mihomo）TUN Fake-IP。
    final isPrivateLan = a == 10 ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168) ||
        (a == 100 && b >= 64 && b <= 127);

    if (isPrivateLan && !allowLan) {
      return SecurityCheckResult.block(
        SecurityBlockReason.lanAddressBlocked,
        '已拦截局域网地址（$ipText）。如需访问内网源，请在“源管理”中开启“允许局域网源”。',
      );
    }

    return SecurityCheckResult.allowIp();
  }

  static String _normalizeHost(String rawHost) {
    var host = rawHost.trim().toLowerCase();
    if (host.startsWith('[') && host.endsWith(']')) {
      host = host.substring(1, host.length - 1);
    }
    while (host.endsWith('.')) {
      host = host.substring(0, host.length - 1);
    }
    return host;
  }

  /// 解析十进制整数、十六进制、八进制及省略点分形式的 IPv4。
  static List<int>? _tryParseObfuscatedIpv4(String host) {
    final parts = host.split('.');
    if (parts.isEmpty || parts.length > 4) {
      return null;
    }

    final values = <int>[];
    for (final part in parts) {
      final parsed = _parseIpv4Part(part);
      if (parsed == null) {
        return null;
      }
      values.add(parsed);
    }

    if (values.length == 1) {
      final v = values[0];
      if (v < 0 || v > 0xFFFFFFFF) return null;
      return [(v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF];
    }
    if (values.length == 2) {
      if (values[0] > 0xFF || values[1] > 0xFFFFFF) return null;
      return [
        values[0],
        (values[1] >> 16) & 0xFF,
        (values[1] >> 8) & 0xFF,
        values[1] & 0xFF,
      ];
    }
    if (values.length == 3) {
      if (values[0] > 0xFF || values[1] > 0xFF || values[2] > 0xFFFF) {
        return null;
      }
      return [
        values[0],
        values[1],
        (values[2] >> 8) & 0xFF,
        values[2] & 0xFF,
      ];
    }
    if (values.any((v) => v < 0 || v > 0xFF)) {
      return null;
    }
    return values;
  }

  static int? _parseIpv4Part(String part) {
    if (part.isEmpty) {
      return null;
    }
    if (part.startsWith('0x') || part.startsWith('0X')) {
      if (part.length <= 2) return null;
      return int.tryParse(part.substring(2), radix: 16);
    }
    if (part.length > 1 && part.startsWith('0')) {
      return int.tryParse(part, radix: 8);
    }
    return int.tryParse(part, radix: 10);
  }
}
