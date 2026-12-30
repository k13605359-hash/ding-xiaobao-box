import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../core/constants/app_meta.dart';
import '../core/network/proxy_config.dart';
import '../core/network/safe_http_client.dart';
import '../core/security/log_sanitizer.dart';
import '../core/security/security_guard.dart';
import '../data/models/webdav_models.dart';
import 'backup_service.dart';

part 'webdav_playback_relay.dart';

/// 单跳 WebDAV 底层请求模型（供测试注入确定性传输层）。
class WebDavTransportRequest {
  const WebDavTransportRequest({
    required this.method,
    required this.uri,
    required this.headers,
    this.bodyBytes,
    required this.proxyResolution,
    required this.timeout,
  });

  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final Uint8List? bodyBytes;
  final ProxyResolution proxyResolution;
  final Duration timeout;
}

/// 单跳 WebDAV 底层响应模型（支持流式读取与 5 MB 硬上限测试）。
class WebDavTransportResponse {
  const WebDavTransportResponse({
    required this.statusCode,
    required this.headers,
    required this.bodyStream,
    this.contentLength = -1,
    this.onClose,
  });

  final int statusCode;
  final Map<String, String> headers;
  final Stream<List<int>> bodyStream;
  final int contentLength;
  final FutureOr<void> Function()? onClose;
}

/// 可注入的底层单跳传输回调（在全部安全与重定向策略校验之后执行）。
typedef WebDavTransport = Future<WebDavTransportResponse> Function(
  WebDavTransportRequest request,
);

/// WebDAV 协议与安全异常（继承 SafeHttpException，自动接入 FriendlyErrorFormatter；消息已彻底脱敏）。
class WebDavException extends SafeHttpException {
  WebDavException(
    String message, {
    super.statusCode,
    super.blockReason,
    this.requiresDigestAuth = false,
    Iterable<String> secrets = const [],
  }) : super(LogSanitizer.sanitizeWithSecrets(message, secrets));

  final bool requiresDigestAuth;
}

class _WebDavHopResult {
  const _WebDavHopResult({
    required this.statusCode,
    required this.finalUri,
    required this.headers,
    required this.bytes,
    required this.redirectedCrossOrigin,
  });

  final int statusCode;
  final Uri finalUri;
  final Map<String, String> headers;
  final Uint8List bytes;
  final bool redirectedCrossOrigin;
}

/// 纯 Dart 标准 WebDAV 客户端与双端同步服务（零新增依赖）：
/// - 复用 SecurityGuard、NetworkProxyRuntime、LogSanitizer、SafeHttpClient DNS 校验；
/// - 强制 followRedirects = false、上限 5 跳、每跳复检安全策略与实时 allowLanProvider；
/// - 跨源 3xx（scheme/host/effectivePort 任一变化）永久剥离 Authorization 与 Cookie；
/// - PUT / MKCOL 遇跨源 3xx 直接拒绝跟随；
/// - 流式 5 MB 响应体硬上限防 OOM；
/// - 命名空间无关 207 Multi-Status XML 解析器；
/// - 播放前预解 302 重定向链（铁律 B 防把 NAS/网盘密码透传给第三方 CDN）。
class WebDavService {
  WebDavService({
    HostLookup? dnsLookup,
    HttpClient Function()? httpClientFactory,
    WebDavTransport? transport,
    DateTime Function()? now,
    Future<ConnectionTask<Socket>> Function(InternetAddress, int)? connect,
    Future<Socket> Function(Socket, String)? secureSocket,
  })  : _dnsLookup = dnsLookup ?? InternetAddress.lookup,
        _httpClientFactory = httpClientFactory ?? HttpClient.new,
        _now = now ?? DateTime.now,
        _connect = connect ?? Socket.startConnect,
        _secureSocket = secureSocket ?? _defaultSecureSocket,
        _transport = transport;

  static Future<Socket> _defaultSecureSocket(Socket socket, String host) =>
      SecureSocket.secure(socket, host: host);

  static const Duration defaultTimeout = Duration(seconds: 15);
  static const int maxRedirects = 5;
  static const int maxResponseBytes = 5 * 1024 * 1024;
  static const String _propfindAllPropBody =
      '<?xml version="1.0" encoding="utf-8"?>'
      '<d:propfind xmlns:d="DAV:"><d:allprop/></d:propfind>';

  final HostLookup _dnsLookup;
  final HttpClient Function() _httpClientFactory;
  final WebDavTransport? _transport;
  final DateTime Function() _now;
  final Future<ConnectionTask<Socket>> Function(InternetAddress, int) _connect;
  final Future<Socket> Function(Socket, String) _secureSocket;

  /// 计算标准规范化有效端口（http → 80，https → 443）。
  static int effectivePort(Uri uri) {
    if (uri.hasPort && uri.port > 0) {
      return uri.port;
    }
    return uri.scheme.toLowerCase() == 'https' ? 443 : 80;
  }

  /// 严格同源判定：scheme（小写）、host（小写）、有效端口三元组完全一致。
  static bool isSameOrigin(Uri a, Uri b) {
    return a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
        a.host.toLowerCase() == b.host.toLowerCase() &&
        effectivePort(a) == effectivePort(b);
  }

  /// 构造 Basic Auth 请求头值（仅在账号或密码非空时返回）。
  static String? buildBasicAuthHeader(String username, String password) {
    if (username.isEmpty && password.isEmpty) {
      return null;
    }
    final token = base64Encode(utf8.encode('$username:$password'));
    return 'Basic $token';
  }

  /// 大小写不敏感剥离 Authorization 与 Cookie 请求头（铁律 B）。
  static Map<String, String> stripSensitiveHeaders(
    Map<String, String> headers,
  ) {
    final cleaned = <String, String>{};
    headers.forEach((key, value) {
      final lower = key.trim().toLowerCase();
      if (lower == 'authorization' || lower == 'cookie') {
        return;
      }
      cleaned[key] = value;
    });
    return cleaned;
  }

  /// 校验拟传给 libmpv `http-header-fields` 的请求头不含换行与逗号（防注入）。
  static bool isSafeMpvHeaderValue(String value) {
    return !value.contains('\r') &&
        !value.contains('\n') &&
        !value.contains(',');
  }

  /// 解析并清洗 WebDAV 基础地址（剥离内嵌 user:pass@）。
  static Uri parseBaseUri(WebDavConnection connection) {
    final cleanUrl = WebDavConnection.stripUserInfoFromUrl(connection.url);
    final uri = Uri.tryParse(cleanUrl);
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme.toLowerCase() != 'http' &&
            uri.scheme.toLowerCase() != 'https') ||
        uri.host.isEmpty) {
      throw WebDavException(
        'WebDAV 服务器地址无效，请填写完整的 http:// 或 https:// 地址。',
        secrets: _secretsOf(connection),
      );
    }
    return uri.replace(userInfo: '');
  }

  /// 将 WebDAV 基础地址与已解码逻辑路径安全拼接为标准百分号编码请求 URI（严禁二次编码）。
  static Uri buildRequestUri(
    WebDavConnection connection,
    String logicalPath, {
    bool isDirectory = false,
  }) {
    final baseUri = parseBaseUri(connection);
    final normalizedLogical = WebDavConnection.normalizeLogicalPath(
      logicalPath,
      ensureTrailingSlash: isDirectory,
    );

    final baseDecodedSegments = _decodePathSegments(baseUri.path);
    final logicalSegments = normalizedLogical
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);

    final allSegments = <String>[
      ...baseDecodedSegments,
      ...logicalSegments,
    ];
    final encodedPath = allSegments.isEmpty
        ? '/'
        : '/${allSegments.map(Uri.encodeComponent).join('/')}${isDirectory ? '/' : ''}';

    return baseUri.replace(
      userInfo: '',
      path: encodedPath,
      query: null,
      fragment: null,
    );
  }

  /// 连通性测试：发送 PROPFIND（Depth: 0）并校验 207/200（不只用 OPTIONS，防服务端跳过鉴权）。
  Future<void> testConnection(
    WebDavConnection connection, {
    bool allowLan = false,
    bool Function()? allowLanProvider,
    Duration timeout = defaultTimeout,
  }) async {
    final uri = buildRequestUri(
      connection,
      connection.rootPath,
      isDirectory: true,
    );
    final res = await _sendWithRedirects(
      connection: connection,
      method: 'PROPFIND',
      initialUri: uri,
      headers: const {
        'Depth': '0',
        'Content-Type': 'application/xml; charset=utf-8',
      },
      bodyBytes: Uint8List.fromList(utf8.encode(_propfindAllPropBody)),
      allowLan: allowLan,
      allowLanProvider: allowLanProvider,
      timeout: timeout,
    );

    if (_isDavResponse(res)) {
      return;
    }
    throw _buildStatusError(
      connection: connection,
      statusCode: res.statusCode,
      headers: res.headers,
      url: res.finalUri.toString(),
      action: '连通性测试',
    );
  }

  /// 列出 WebDAV 指定逻辑目录（PROPFIND Depth: 1），自动过滤当前目录自身并按文件夹优先排序。
  Future<List<WebDavEntry>> listDirectory(
    WebDavConnection connection,
    String logicalPath, {
    bool allowLan = false,
    bool Function()? allowLanProvider,
    Duration timeout = defaultTimeout,
  }) async {
    final normalizedPath = WebDavConnection.normalizeLogicalPath(
      logicalPath,
      ensureTrailingSlash: true,
    );
    final baseUri = parseBaseUri(connection);
    final uri = buildRequestUri(
      connection,
      normalizedPath,
      isDirectory: true,
    );
    final res = await _sendWithRedirects(
      connection: connection,
      method: 'PROPFIND',
      initialUri: uri,
      headers: const {
        'Depth': '1',
        'Content-Type': 'application/xml; charset=utf-8',
      },
      bodyBytes: Uint8List.fromList(utf8.encode(_propfindAllPropBody)),
      allowLan: allowLan,
      allowLanProvider: allowLanProvider,
      timeout: timeout,
    );

    if (!_isDavResponse(res)) {
      throw _buildStatusError(
        connection: connection,
        statusCode: res.statusCode,
        headers: res.headers,
        url: res.finalUri.toString(),
        action: '读取目录',
      );
    }

    final xmlText = utf8.decode(res.bytes, allowMalformed: true);
    return parseMultiStatusXml(
      xmlText,
      baseUri: baseUri,
      requestedLogicalPath: normalizedPath,
    );
  }

  /// 逐级确保 WebDAV 目录存在（MKCOL 不带请求体防 OpenList 415；遇 405/409/400/423 再 PROPFIND 确认）。
  Future<void> ensureDirectory(
    WebDavConnection connection,
    String logicalDirPath, {
    bool allowLan = false,
    bool Function()? allowLanProvider,
    Duration timeout = defaultTimeout,
  }) async {
    final deadline = _now().add(timeout);
    final normalized = WebDavConnection.normalizeLogicalPath(logicalDirPath);
    if (normalized == '/') {
      return;
    }
    final segments =
        normalized.split('/').where((s) => s.isNotEmpty).toList(growable: false);
    final current = StringBuffer();
    for (final seg in segments) {
      current.write('/$seg');
      final dirPath = '${current.toString()}/';
      final uri = buildRequestUri(connection, dirPath, isDirectory: true);
      final res = await _sendWithRedirects(
        connection: connection,
        method: 'MKCOL',
        initialUri: uri,
        headers: const {},
        allowLan: allowLan,
        allowLanProvider: allowLanProvider,
        timeout: _remainingTime(deadline, timeout, _secretsOf(connection)),
      );

      if (res.statusCode == 201 ||
          res.statusCode == 200 ||
          res.statusCode == 204) {
        continue;
      }

      if (res.statusCode == 405 ||
          res.statusCode == 409 ||
          res.statusCode == 400 ||
          res.statusCode == 423) {
        final verify = await _sendWithRedirects(
          connection: connection,
          method: 'PROPFIND',
          initialUri: uri,
          headers: const {
            'Depth': '0',
            'Content-Type': 'application/xml; charset=utf-8',
          },
          bodyBytes: Uint8List.fromList(utf8.encode(_propfindAllPropBody)),
          allowLan: allowLan,
          allowLanProvider: allowLanProvider,
          timeout: _remainingTime(deadline, timeout, _secretsOf(connection)),
        );
        if (_isDavResponse(verify)) {
          continue;
        }
      }

      throw _buildStatusError(
        connection: connection,
        statusCode: res.statusCode,
        headers: res.headers,
        url: res.finalUri.toString(),
        action: '创建目录',
      );
    }
  }

  static Uint8List _uploadBytes(String content) {
    if (content.length <= maxResponseBytes) {
      final bytes = utf8.encode(content);
      if (bytes.length <= maxResponseBytes) return bytes;
    }
    throw WebDavException('WebDAV 上传文件超过 5 MB 安全上限。');
  }

  /// 通过 PUT 上传 UTF-8 文本文件（显式带 Content-Length，兼容 200/201/204；遇跨源 3xx 拒绝跟随）。
  Future<void> putText(
    WebDavConnection connection,
    String logicalPath,
    String content, {
    String contentType = 'application/json; charset=utf-8',
    bool allowLan = false,
    bool Function()? allowLanProvider,
    Duration timeout = defaultTimeout,
  }) async {
    final bytes = _uploadBytes(content);
    final uri = buildRequestUri(connection, logicalPath, isDirectory: false);
    final res = await _sendWithRedirects(
      connection: connection,
      method: 'PUT',
      initialUri: uri,
      headers: {
        'Content-Type': contentType,
        'Content-Length': bytes.length.toString(),
      },
      bodyBytes: bytes,
      allowLan: allowLan,
      allowLanProvider: allowLanProvider,
      timeout: timeout,
    );

    if (res.statusCode == 200 ||
        res.statusCode == 201 ||
        res.statusCode == 204) {
      return;
    }

    throw _buildStatusError(
      connection: connection,
      statusCode: res.statusCode,
      headers: res.headers,
      url: res.finalUri.toString(),
      action: '上传文件',
    );
  }

  /// 通过 GET 下载 UTF-8 文本文件（受 5 MB 流式上限与逐跳安全校验保护）。
  Future<String> getText(
    WebDavConnection connection,
    String logicalPath, {
    bool allowLan = false,
    bool Function()? allowLanProvider,
    Duration timeout = defaultTimeout,
  }) async {
    final uri = buildRequestUri(connection, logicalPath, isDirectory: false);
    final res = await _sendWithRedirects(
      connection: connection,
      method: 'GET',
      initialUri: uri,
      headers: const {'Accept': 'application/json, text/plain, */*'},
      allowLan: allowLan,
      allowLanProvider: allowLanProvider,
      timeout: timeout,
    );

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw _buildStatusError(
        connection: connection,
        statusCode: res.statusCode,
        headers: res.headers,
        url: res.finalUri.toString(),
        action: '下载文件',
      );
    }

    var text = utf8.decode(res.bytes, allowMalformed: true);
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }
    return text;
  }

  /// 播放前预解重定向链（防 Alist/网盘 302 跳转第三方签名 CDN 时把 Authorization 泄漏给第三方或触发 400/403）：
  /// - 优先发 HEAD；遇 405/501 自动降级 GET + Range: bytes=0-0（不拉正文）；
  /// - 仅当最终地址与 WebDAV 源严格同源时才返回 Authorization 请求头；
  /// - 认证仅限服务内使用，实际播放必须经过会话转发，不能把凭据交给播放器。
  Future<WebDavPlaybackTarget> resolvePlaybackTarget(
    WebDavConnection connection,
    WebDavEntry entry, {
    bool allowLan = false,
    bool Function()? allowLanProvider,
    Duration timeout = defaultTimeout,
  }) async {
    final deadline = _now().add(timeout);
    final originUri = buildRequestUri(
      connection,
      entry.path,
      isDirectory: false,
    );

    var res = await _sendWithRedirects(
      connection: connection,
      method: 'HEAD',
      initialUri: originUri,
      headers: const {},
      allowLan: allowLan,
      allowLanProvider: allowLanProvider,
      timeout: timeout,
      readBody: false,
    );

    if (res.statusCode == 405 || res.statusCode == 501) {
      res = await _sendWithRedirects(
        connection: connection,
        method: 'GET',
        initialUri: res.finalUri,
        allowCredentials: !res.redirectedCrossOrigin,
        headers: const {'Range': 'bytes=0-0'},
        allowLan: allowLan,
        allowLanProvider: allowLanProvider,
        timeout: _remainingTime(deadline, timeout, _secretsOf(connection)),
        readBody: false,
      );
    }

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw _buildStatusError(
        connection: connection,
        statusCode: res.statusCode,
        headers: res.headers,
        url: res.finalUri.toString(),
        action: '解析视频播放地址',
      );
    }

    final sameOrigin =
        !res.redirectedCrossOrigin && isSameOrigin(originUri, res.finalUri);
    final playbackHeaders = <String, String>{};
    if (sameOrigin) {
      final auth = buildBasicAuthHeader(
        connection.username,
        connection.password,
      );
      if (auth != null && isSafeMpvHeaderValue(auth)) {
        playbackHeaders['Authorization'] = auth;
      }
    }

    return WebDavPlaybackTarget(
      uri: res.finalUri,
      httpHeaders: Map<String, String>.unmodifiable(playbackHeaders),
      redirectedCrossOrigin: !sameOrigin,
      isPlaylist: entry.extension == 'm3u8',
    );
  }

  /// 每个会话只绑定一个本机随机端口。远端密码不会出现在原生播放器中。
  Future<WebDavPlaybackRelay> startPlaybackRelay(
    WebDavConnection connection,
    WebDavPlaybackTarget target, {
    required bool Function() allowLanProvider,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return WebDavPlaybackRelay._(
      this, server, connection, target, allowLanProvider,
    );
  }

  /// 显式手动上传同步：复用 BackupService 载荷（严格零 WebDAV 密码、零本地路径）写入 WebDAV。
  Future<WebDavSyncReport> uploadSync({
    required WebDavConnection connection,
    required BackupService backupService,
    bool allowLan = false,
    bool Function()? allowLanProvider,
    DateTime? now,
  }) async {
    final deadline = _now().add(defaultTimeout);
    Duration remaining() =>
        _remainingTime(deadline, defaultTimeout, _secretsOf(connection));
    final syncedAt = now ?? DateTime.now();
    final payload = backupService.buildBackup(now: syncedAt);
    final jsonText = const JsonEncoder.withIndent('  ').convert(payload);
    _uploadBytes(jsonText); // 超限时连 MKCOL 也不发送。
    final remotePath = connection.syncFilePath;

    final lastSlash = remotePath.lastIndexOf('/');
    if (lastSlash > 0) {
      final parentDir = remotePath.substring(0, lastSlash);
      await ensureDirectory(
        connection,
        parentDir,
        allowLan: allowLan,
        allowLanProvider: allowLanProvider,
        timeout: remaining(),
      );
    }

    await putText(
      connection,
      remotePath,
      jsonText,
      allowLan: allowLan,
      allowLanProvider: allowLanProvider,
      timeout: remaining(),
    );

    final sources = payload['sources'] as List? ?? const [];
    final history = payload['history'] as List? ?? const [];
    final favorites = payload['favorites'] as List? ?? const [];
    final follows = payload['follows'] as List? ?? const [];

    return WebDavSyncReport(
      isUpload: true,
      remotePath: remotePath,
      syncedAt: syncedAt,
      sourcesCount: sources.length,
      historyCount: history.length,
      favoritesCount: favorites.length,
      followsCount: follows.length,
      settingsApplied: true,
    );
  }

  /// 显式手动下载合并：按更新时间保留更新记录并立即刷新内存仓库（无需重启 App）。
  Future<WebDavSyncReport> downloadAndMergeSync({
    required WebDavConnection connection,
    required BackupService backupService,
    bool allowLan = false,
    bool Function()? allowLanProvider,
    DateTime? now,
  }) async {
    final syncedAt = now ?? DateTime.now();
    final remotePath = connection.syncFilePath;
    final String rawJson;
    try {
      rawJson = await getText(
        connection,
        remotePath,
        allowLan: allowLan,
        allowLanProvider: allowLanProvider,
      );
    } on WebDavException catch (e) {
      if (e.statusCode == 404) {
        throw WebDavException(
          'WebDAV 上还没有同步文件（$remotePath），请先在一台设备点击「上传本地记录到 WebDAV」。',
          statusCode: 404,
          secrets: _secretsOf(connection),
        );
      }
      rethrow;
    }

    final report = await backupService.importJson(rawJson);
    return WebDavSyncReport(
      isUpload: false,
      remotePath: remotePath,
      syncedAt: syncedAt,
      sourcesCount: report.sourcesAdded,
      sourcesSkipped: report.sourcesSkipped,
      historyCount: report.historyMerged,
      favoritesCount: report.favoritesMerged,
      followsCount: report.followsMerged,
      settingsApplied: report.settingsApplied,
    );
  }

  /// 纯 Dart 命名空间无关 207 Multi-Status XML 解析器：
  /// - 兼容 D: / d: / DAV: / x1: / 默认无前缀与任意大小写；
  /// - 优先采信 `<status>` 含 ` 200 ` 的 `<propstat>`（自动跳过 404 propstat）；
  /// - 反转义标准 XML 实体与数字实体；
  /// - `<href>` 经 baseUri.resolve 归一化后逐段 Uri.decodeComponent（绝不用 decodeQueryComponent 防 + 变空格）；
  /// - 过滤当前目录自身时双方均解码并去尾 `/` 精确比对（不盲删第 1 条）。
  static List<WebDavEntry> parseMultiStatusXml(
    String xmlText, {
    required Uri baseUri,
    required String requestedLogicalPath,
  }) {
    final root = _SimpleXmlParser(xmlText).parse();
    final responses = <_XmlElement>[];
    _collectByLocalName(root, 'response', responses);

    final basePathSegments = _decodePathSegments(baseUri.path);
    final normalizedRequested = _stripTrailingSlash(
      WebDavConnection.normalizeLogicalPath(requestedLogicalPath),
    );

    final entries = <WebDavEntry>[];
    final seenPaths = <String>{};

    for (final resp in responses) {
      final hrefElem = _findFirstChild(resp, 'href');
      final rawHref = hrefElem == null ? '' : _unescapeXml(hrefElem.text).trim();
      if (rawHref.isEmpty) continue;

      Uri resolved;
      try {
        resolved = baseUri.resolve(rawHref);
      } catch (_) {
        continue;
      }

      final decodedSegments = _decodePathSegments(resolved.path);
      final relativeSegments = _stripBasePrefix(
        decodedSegments,
        basePathSegments,
      );

      final propstat = _pickBestPropstat(resp);
      if (propstat == null && _findFirstChild(resp, 'propstat') != null) {
        continue;
      }
      final prop = propstat == null ? null : _findFirstChild(propstat, 'prop');
      final resourceType =
          prop == null ? null : _findFirstChild(prop, 'resourcetype');
      final hasCollectionTag =
          resourceType != null && _findFirstChild(resourceType, 'collection') != null;
      final isDirectory = hasCollectionTag || rawHref.endsWith('/');

      final logicalPath = relativeSegments.isEmpty
          ? '/'
          : '/${relativeSegments.join('/')}${isDirectory ? '/' : ''}';

      final comparePath = _stripTrailingSlash(logicalPath);
      if (comparePath == normalizedRequested) {
        continue;
      }
      if (!seenPaths.add(comparePath)) {
        continue;
      }

      final displayNameElem =
          prop == null ? null : _findFirstChild(prop, 'displayname');
      final rawDisplayName = displayNameElem == null
          ? ''
          : _unescapeXml(displayNameElem.text).trim();
      final nameFromPath =
          relativeSegments.isEmpty ? '' : relativeSegments.last;
      final name = nameFromPath.isNotEmpty
          ? nameFromPath
          : (rawDisplayName.isNotEmpty ? rawDisplayName : comparePath);

      final lengthElem =
          prop == null ? null : _findFirstChild(prop, 'getcontentlength');
      final size = lengthElem == null
          ? null
          : int.tryParse(_unescapeXml(lengthElem.text).trim());

      final modElem =
          prop == null ? null : _findFirstChild(prop, 'getlastmodified');
      final lastModified = modElem == null
          ? null
          : _parseHttpDate(_unescapeXml(modElem.text).trim());

      entries.add(
        WebDavEntry(
          path: logicalPath,
          name: name,
          isDirectory: isDirectory,
          size: size,
          lastModified: lastModified,
          rawHref: rawHref,
        ),
      );
    }

    entries.sort((a, b) {
      if (a.isDirectory != b.isDirectory) {
        return a.isDirectory ? -1 : 1;
      }
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return entries;
  }

  Future<_WebDavHopResult> _sendWithRedirects({
    required WebDavConnection connection,
    required String method,
    required Uri initialUri,
    required Map<String, String> headers,
    Uint8List? bodyBytes,
    required bool allowLan,
    bool Function()? allowLanProvider,
    required Duration timeout,
    bool readBody = true,
    bool allowCredentials = true,
    WebDavPlaybackRelay? relay,
    Future<void> Function(WebDavTransportResponse, Uri, bool, Duration)?
        onMedia,
  }) async {
    final secrets = _secretsOf(connection);
    final deadline = _now().add(timeout);
    Duration remaining() => _remainingTime(deadline, timeout, secrets);
    final originUri = initialUri.replace(userInfo: '');
    var currentUri = originUri;
    var currentMethod = method.toUpperCase();
    var currentBody = bodyBytes;
    var authStripped = !allowCredentials ||
        !isSameOrigin(parseBaseUri(connection), originUri);
    var redirectedCrossOrigin = authStripped;

    var currentHeaders = <String, String>{
      'User-Agent': AppMeta.defaultBrowserUserAgent,
      ...headers,
    };
    final authHeader = buildBasicAuthHeader(
      connection.username,
      connection.password,
    );
    if (!authStripped && authHeader != null) {
      currentHeaders['Authorization'] = authHeader;
    }

    for (var hop = 0; hop <= maxRedirects; hop++) {
      // 1) 实时局域网权限 + URL 安全策略校验
      final hopAllowLan = allowLanProvider?.call() ?? allowLan;
      final urlCheck = SecurityGuard.checkUrl(
        currentUri.toString(),
        allowLan: hopAllowLan,
      );
      if (!urlCheck.allowed || urlCheck.normalizedUri == null) {
        throw WebDavException(
          urlCheck.message,
          blockReason: urlCheck.reason,
          secrets: secrets,
        );
      }
      currentUri = urlCheck.normalizedUri!.replace(userInfo: '');

      // 2) 统一代理裁决 + 直连时新鲜 DNS Fail-Closed 校验
      final proxyResolution = NetworkProxyRuntime.resolveFor(currentUri);
      var resolvedAddresses = const <InternetAddress>[];
      if (!proxyResolution.isProxied &&
          !SecurityGuard.isIpLiteral(currentUri.host)) {
        final remainingForDns = _remainingTime(deadline, timeout, secrets);
        List<InternetAddress> addresses;
        try {
          addresses = await _dnsLookup(currentUri.host).timeout(remainingForDns);
        } on TimeoutException {
          throw WebDavException(
            'WebDAV 请求超时（超过 ${timeout.inSeconds} 秒）。',
            secrets: secrets,
          );
        } catch (e) {
          throw WebDavException(
            'WebDAV 域名解析失败：${LogSanitizer.sanitize(currentUri.host)}',
            secrets: secrets,
          );
        }
        resolvedAddresses = List.unmodifiable(addresses);
        final liveAllowLan = allowLanProvider?.call() ?? allowLan;
        final ipCheck = SafeHttpClient.checkResolvedAddresses(
          addresses,
          allowLan: liveAllowLan,
        );
        if (!ipCheck.allowed) {
          throw WebDavException(
            ipCheck.message,
            blockReason: ipCheck.reason,
            secrets: secrets,
          );
        }
      }

      // 在拨号及发送前分别复核。openUrl 等待期间也可能撤销权限或离页。
      final hopUri = currentUri;
      void verifyLiveAccess() {
        remaining();
        if (relay?.isClosed == true) {
          throw WebDavException('播放会话已关闭。');
        }
        final liveLan = allowLanProvider?.call() ?? allowLan;
        final check = SecurityGuard.checkUrl(
          hopUri.toString(),
          allowLan: liveLan,
        );
        if (!check.allowed) {
          throw WebDavException(check.message, blockReason: check.reason,
              secrets: secrets);
        }
        if (resolvedAddresses.isNotEmpty) {
          final ip = SafeHttpClient.checkResolvedAddresses(
            resolvedAddresses,
            allowLan: liveLan,
          );
          if (!ip.allowed) {
            throw WebDavException(ip.message, blockReason: ip.reason,
                secrets: secrets);
          }
        }
      }
      verifyLiveAccess();

      // 跨源剥离后永久禁止再次补回凭据头
      final hopHeaders = authStripped
          ? stripSensitiveHeaders(currentHeaders)
          : Map<String, String>.from(currentHeaders);

      final requestModel = WebDavTransportRequest(
        method: currentMethod,
        uri: currentUri,
        headers: Map<String, String>.unmodifiable(hopHeaders),
        bodyBytes: currentBody,
        proxyResolution: proxyResolution,
        timeout: _remainingTime(deadline, timeout, secrets),
      );

      WebDavTransportResponse? transportRes;
      FutureOr<void> Function()? closeOnce;
      try {
        if (_transport != null) {
          var expired = false;
          transportRes = await _transport(requestModel).then((res) async {
            if (expired) await res.onClose?.call();
            return res;
          }).timeout(requestModel.timeout, onTimeout: () {
            expired = true;
            throw TimeoutException('WebDAV');
          });
        } else {
          transportRes = await _sendViaDartHttpClient(
            requestModel, resolvedAddresses, verifyLiveAccess, remaining, relay,
          );
        }
        final rawClose = transportRes.onClose;
        if (rawClose != null) {
          var closed = false;
          closeOnce = () {
            if (closed) return null;
            closed = true;
            return rawClose();
          };
          transportRes = WebDavTransportResponse(
            statusCode: transportRes.statusCode,
            headers: transportRes.headers,
            bodyStream: transportRes.bodyStream,
            contentLength: transportRes.contentLength,
            onClose: closeOnce,
          );
        }
        verifyLiveAccess();

        final statusCode = transportRes.statusCode;

        if (_isRedirectStatus(statusCode)) {
          // 每跳独立客户端，finally 强制关闭，禁止 drain 未受限的正文。
          if (hop >= maxRedirects) {
            throw WebDavException(
              'WebDAV 重定向次数超过上限（最多 $maxRedirects 次）。',
              secrets: secrets,
            );
          }
          final location = transportRes.headers['location']?.trim() ?? '';
          if (location.isEmpty) {
            throw WebDavException(
              'WebDAV 服务端返回重定向（HTTP $statusCode），但缺少目标地址。',
              statusCode: statusCode,
              secrets: secrets,
            );
          }
          final nextUri = currentUri.resolve(location).replace(userInfo: '');
          final sameOriginWithOrigin = isSameOrigin(originUri, nextUri);
          final sameOriginWithHop = isSameOrigin(currentUri, nextUri);
          final isCrossOrigin = !sameOriginWithOrigin || !sameOriginWithHop;

          if (isCrossOrigin) {
            // PUT / MKCOL 遇跨源 3xx 直接拒绝跟随，防止把用户数据发送到第三方域名。
            if (method == 'PUT' || method == 'MKCOL') {
              throw WebDavException(
                'WebDAV 写入请求（$currentMethod）遇到跨主机重定向，出于安全已拒绝跟随。',
                statusCode: statusCode,
                secrets: secrets,
              );
            }
            authStripped = true;
            redirectedCrossOrigin = true;
            currentHeaders = stripSensitiveHeaders(currentHeaders);
          }

          if (statusCode == 303 &&
              currentMethod != 'GET' &&
              currentMethod != 'HEAD') {
            currentMethod = 'GET';
            currentBody = null;
            currentHeaders.remove('Content-Length');
            currentHeaders.remove('Content-Type');
          }

          currentUri = nextUri;
          continue;
        }

        if (!readBody) {
          await onMedia?.call(
            transportRes, currentUri, !authStripped, remaining(),
          );
          return _WebDavHopResult(
            statusCode: statusCode,
            finalUri: currentUri,
            headers: transportRes.headers,
            bytes: Uint8List(0),
            redirectedCrossOrigin: redirectedCrossOrigin,
          );
        }

        // 5 MB 响应体硬上限：先判 Content-Length 快拒，再流式逐块计数防 OOM。
        if (transportRes.contentLength > maxResponseBytes) {
          throw WebDavException(
            'WebDAV 响应体超过 5 MB 安全上限，已中止读取。',
            secrets: secrets,
          );
        }

        final bytes = await _readStreamBounded(
          transportRes.bodyStream,
          maxBytes: maxResponseBytes,
          timeout: _remainingTime(deadline, timeout, secrets),
          totalTimeout: timeout,
          secrets: secrets,
        );

        return _WebDavHopResult(
          statusCode: statusCode,
          finalUri: currentUri,
          headers: transportRes.headers,
          bytes: bytes,
          redirectedCrossOrigin: redirectedCrossOrigin,
        );
      } on WebDavException {
        rethrow;
      } on TimeoutException {
        throw WebDavException(
          'WebDAV 请求超时（超过 ${timeout.inSeconds} 秒）。',
          secrets: secrets,
        );
      } on HandshakeException {
        throw WebDavException(
          'WebDAV 服务端 HTTPS 证书不受信任或 TLS 校验失败，请检查服务器证书配置。',
          secrets: secrets,
        );
      } on TlsException {
        throw WebDavException(
          'WebDAV 服务端 HTTPS 证书不受信任或 TLS 校验失败，请检查服务器证书配置。',
          secrets: secrets,
        );
      } on SocketException catch (e) {
        throw WebDavException(
          'WebDAV 网络连接失败：${e.message}',
          secrets: secrets,
        );
      } on HttpException catch (e) {
        throw WebDavException(
          'WebDAV 协议异常：${e.message}',
          secrets: secrets,
        );
      } catch (e) {
        throw WebDavException(
          'WebDAV 请求失败：${e.toString()}',
          secrets: secrets,
        );
      } finally {
        if (closeOnce != null) {
          try {
            await closeOnce();
          } catch (_) {}
        }
      }
    }

    throw WebDavException(
      'WebDAV 重定向次数超过上限（最多 $maxRedirects 次）。',
      secrets: secrets,
    );
  }

  Future<WebDavTransportResponse> _sendViaDartHttpClient(
    WebDavTransportRequest req,
    List<InternetAddress> addresses,
    void Function() verifyLiveAccess,
    Duration Function() remaining,
    WebDavPlaybackRelay? relay,
  ) async {
    final client = _httpClientFactory();
    void close() {
      relay?._clients.remove(client);
      client.close(force: true);
    }
    relay?._clients.add(client);
    try {
      if (addresses.isNotEmpty) {
        client.connectionFactory = (uri, proxyHost, proxyPort) async {
          if (proxyHost != null || !isSameOrigin(uri, req.uri)) {
            throw WebDavException('WebDAV 直连目标已变化。');
          }
          return _pinnedConnection(uri, addresses, verifyLiveAccess, remaining);
        };
      }
      if (relay != null) client.autoUncompress = false;
      client.findProxy = (_) => req.proxyResolution.findProxyDirective;
      client.connectionTimeout = req.timeout;
      final httpReq = await client
          .openUrl(req.method, req.uri)
          .timeout(remaining());
      verifyLiveAccess();
      httpReq.followRedirects = false;
      req.headers.forEach((key, value) {
        if (key.trim().isNotEmpty && value.isNotEmpty) {
          httpReq.headers.set(key.trim(), value);
        }
      });
      if (req.bodyBytes != null && req.bodyBytes!.isNotEmpty) {
        httpReq.contentLength = req.bodyBytes!.length;
        httpReq.add(req.bodyBytes!);
      }
      final httpRes = await httpReq.close().timeout(remaining());
      final normalizedHeaders = <String, String>{};
      httpRes.headers.forEach((name, values) {
        if (values.isNotEmpty) {
          normalizedHeaders[name.toLowerCase()] = values.join(', ');
        }
      });
      return WebDavTransportResponse(
        statusCode: httpRes.statusCode,
        headers: Map<String, String>.unmodifiable(normalizedHeaders),
        bodyStream: httpRes,
        contentLength: httpRes.contentLength,
        onClose: close,
      );
    } catch (_) {
      close();
      rethrow;
    }
  }

  /// 流式读取响应体并同时强制总超时（防 Slowloris 慢速滴灌）与 5 MB 硬上限（防 OOM）。
  static Future<Uint8List> _readStreamBounded(
    Stream<List<int>> stream, {
    required int maxBytes,
    required Duration timeout,
    required Duration totalTimeout,
    required List<String> secrets,
  }) {
    final completer = Completer<Uint8List>();
    final builder = BytesBuilder(copy: false);
    var totalBytes = 0;
    StreamSubscription<List<int>>? sub;
    var cancelRequested = false;
    Timer? timer;

    void finishError(Object error, [StackTrace? stackTrace]) {
      if (completer.isCompleted) return;
      timer?.cancel();
      cancelRequested = true;
      if (sub != null) {
        unawaited(sub.cancel());
      }
      completer.completeError(error, stackTrace);
    }

    timer = Timer(timeout, () {
      finishError(
        WebDavException(
          'WebDAV 请求超时（超过 ${totalTimeout.inSeconds} 秒）。',
          secrets: secrets,
        ),
      );
    });

    sub = stream.listen(
      (chunk) {
        if (completer.isCompleted) return;
        totalBytes += chunk.length;
        if (totalBytes > maxBytes) {
          finishError(
            WebDavException(
              'WebDAV 响应体超过 5 MB 安全上限，已中止读取。',
              secrets: secrets,
            ),
          );
          return;
        }
        builder.add(chunk);
      },
      onError: (Object error, StackTrace stackTrace) {
        finishError(error, stackTrace);
      },
      onDone: () {
        if (completer.isCompleted) return;
        timer?.cancel();
        completer.complete(builder.takeBytes());
      },
      cancelOnError: true,
    );
    if (cancelRequested) {
      unawaited(sub.cancel());
    }

    return completer.future;
  }

  static const Duration _pinnedSingleAttemptTimeout = Duration(seconds: 3);

  /// 交替排列 IPv6 / IPv4 地址族（保留 OS 返回的首选地址族在前），防止多条黑洞 IPv6 挤占全部建连预算。
  static List<InternetAddress> _interleaveAddressFamilies(
    List<InternetAddress> addresses,
  ) {
    if (addresses.length <= 2) return addresses;
    final firstType = addresses.first.type;
    final primary = <InternetAddress>[];
    final secondary = <InternetAddress>[];
    for (final addr in addresses) {
      if (addr.type == firstType) {
        primary.add(addr);
      } else {
        secondary.add(addr);
      }
    }
    if (secondary.isEmpty) return addresses;
    final ordered = <InternetAddress>[];
    final maxLen = primary.length > secondary.length
        ? primary.length
        : secondary.length;
    for (var i = 0; i < maxLen; i++) {
      if (i < primary.length) ordered.add(primary[i]);
      if (i < secondary.length) ordered.add(secondary[i]);
    }
    return ordered;
  }

  // TCP 只拨已通过本跳 DNS 检查的地址，TLS 仍按原域名进行 SNI 和证书校验。
  ConnectionTask<Socket> _pinnedConnection(
    Uri uri,
    List<InternetAddress> addresses,
    void Function() verifyLiveAccess,
    Duration Function() remaining,
  ) {
    final candidates = _interleaveAddressFamilies(addresses);
    ConnectionTask<Socket>? task;
    Socket? connected;
    var cancelled = false;
    Future<Socket> connect() async {
      for (var i = 0; i < candidates.length; i++) {
        final address = candidates[i];
        final isLast = i == candidates.length - 1;
        verifyLiveAccess();
        final budget = remaining();
        final attemptTimeout = isLast || budget <= _pinnedSingleAttemptTimeout
            ? budget
            : _pinnedSingleAttemptTimeout;
        final attemptDeadline = _now().add(attemptTimeout);
        Duration attemptLeft() {
          final left = attemptDeadline.difference(_now());
          if (left <= Duration.zero) {
            throw TimeoutException('WebDAV single-address connect');
          }
          return left;
        }

        ConnectionTask<Socket>? attemptTask;
        Socket? attemptSocket;
        var attemptAborted = false;
        try {
          final startLeft = attemptLeft();
          final startFuture = _connect(address, effectivePort(uri));
          unawaited(
            startFuture.then(
              (t) {
                if (cancelled || attemptAborted) {
                  t.cancel();
                  unawaited(
                    t.socket.then((s) => s.destroy(), onError: (_) {}),
                  );
                }
              },
              onError: (_) {},
            ),
          );
          attemptTask = await startFuture.timeout(
            startLeft,
            onTimeout: () {
              attemptAborted = true;
              throw TimeoutException('WebDAV single-address startConnect');
            },
          );
          task = attemptTask;
          final activeTask = attemptTask;
          unawaited(
            activeTask.socket.then(
              (s) {
                if (cancelled || attemptAborted) s.destroy();
              },
              onError: (_) {},
            ),
          );
          if (cancelled) {
            activeTask.cancel();
            throw const SocketException('cancelled');
          }
          final tcpLeft = attemptLeft();
          attemptSocket = await activeTask.socket.timeout(
            tcpLeft,
            onTimeout: () {
              attemptAborted = true;
              activeTask.cancel();
              throw TimeoutException('WebDAV single-address connect');
            },
          );
          connected = attemptSocket;
          if (cancelled) throw const SocketException('cancelled');
          verifyLiveAccess();
          if (uri.scheme == 'https') {
            final tlsLeft = attemptLeft();
            final tlsFuture = _secureSocket(attemptSocket, uri.host);
            unawaited(
              tlsFuture.then(
                (s) {
                  if (cancelled || attemptAborted) s.destroy();
                },
                onError: (_) {},
              ),
            );
            final secure = await tlsFuture.timeout(
              tlsLeft,
              onTimeout: () {
                attemptAborted = true;
                attemptSocket?.destroy();
                throw TimeoutException('WebDAV single-address TLS handshake');
              },
            );
            connected = secure;
            if (cancelled) {
              secure.destroy();
              if (identical(connected, secure)) connected = null;
              throw const SocketException('cancelled');
            }
            try {
              verifyLiveAccess();
            } catch (_) {
              secure.destroy();
              if (identical(connected, secure)) connected = null;
              rethrow;
            }
            return secure;
          }
          return attemptSocket;
        } catch (error) {
          attemptAborted = true;
          attemptTask?.cancel();
          attemptSocket?.destroy();
          if (identical(connected, attemptSocket)) {
            connected = null;
          }
          final retryable =
              error is SocketException || error is TimeoutException;
          if (cancelled || !retryable || isLast) {
            rethrow;
          }
        }
      }
      throw WebDavException('WebDAV 域名没有可用地址。');
    }

    return ConnectionTask.fromSocket(connect(), () {
      cancelled = true;
      task?.cancel();
      connected?.destroy();
    });
  }

  static bool _isDavResponse(_WebDavHopResult result) {
    if (result.statusCode == 207) return true;
    if (result.statusCode != 200) return false;
    final xml = utf8.decode(result.bytes, allowMalformed: true);
    final root = _SimpleXmlParser(xml).parse();
    if (root.children.length != 1 ||
        root.children.single.localName != 'multistatus') {
      throw WebDavException('服务器没有返回 WebDAV 目录，请检查地址和登录状态。');
    }
    return true;
  }

  static WebDavException _buildStatusError({
    required WebDavConnection connection,
    required int statusCode,
    required Map<String, String> headers,
    required String url,
    required String action,
  }) {
    final secrets = _secretsOf(connection);
    if (statusCode == 401) {
      final wwwAuth = headers['www-authenticate']?.toLowerCase() ?? '';
      if (wwwAuth.contains('digest') && !wwwAuth.contains('basic')) {
        return WebDavException(
          '服务端要求 Digest 认证，当前仅支持 Basic Auth。',
          statusCode: 401,
          requiresDigestAuth: true,
          secrets: secrets,
        );
      }
      return WebDavException(
        'WebDAV $action失败（HTTP 401）：账号或密码不正确。',
        statusCode: 401,
        secrets: secrets,
      );
    }
    if (statusCode == 403) {
      return WebDavException(
        'WebDAV $action失败（HTTP 403）：没有访问或写入该目录的权限。',
        statusCode: 403,
        secrets: secrets,
      );
    }
    return WebDavException(
      'WebDAV $action失败（HTTP $statusCode）：${LogSanitizer.sanitizeUrl(url)}',
      statusCode: statusCode,
      secrets: secrets,
    );
  }

  static List<String> _secretsOf(WebDavConnection connection) {
    final list = <String>[];
    if (connection.password.isNotEmpty) {
      list.add(connection.password);
    }
    final auth = buildBasicAuthHeader(connection.username, connection.password);
    if (auth != null) {
      list.add(auth);
      if (auth.startsWith('Basic ')) {
        list.add(auth.substring(6));
      }
    }
    return list;
  }

  static bool _isRedirectStatus(int code) {
    return code == 301 ||
        code == 302 ||
        code == 303 ||
        code == 307 ||
        code == 308;
  }

  Duration _remainingTime(
    DateTime deadline,
    Duration totalTimeout,
    List<String> secrets,
  ) {
    final remaining = deadline.difference(_now());
    if (remaining <= Duration.zero) {
      throw WebDavException(
        'WebDAV 请求超时（超过 ${totalTimeout.inSeconds} 秒）。',
        secrets: secrets,
      );
    }
    return remaining;
  }

  static List<String> _decodePathSegments(String rawPath) {
    final segments = <String>[];
    for (final rawSeg in rawPath.split('/')) {
      if (rawSeg.isEmpty) continue;
      String decoded;
      try {
        // 严禁使用 Uri.decodeQueryComponent，防止文件名中的 '+' 被错误转成空格。
        decoded = Uri.decodeComponent(rawSeg);
      } catch (_) {
        decoded = rawSeg;
      }
      if (decoded.isEmpty || decoded == '.' || decoded == '..') {
        continue;
      }
      segments.add(decoded);
    }
    return segments;
  }

  static List<String> _stripBasePrefix(
    List<String> fullSegments,
    List<String> baseSegments,
  ) {
    if (baseSegments.isEmpty || fullSegments.length < baseSegments.length) {
      return fullSegments;
    }
    for (var i = 0; i < baseSegments.length; i++) {
      if (fullSegments[i] != baseSegments[i]) {
        return fullSegments;
      }
    }
    return fullSegments.sublist(baseSegments.length);
  }

  static String _stripTrailingSlash(String path) {
    if (path.length > 1 && path.endsWith('/')) {
      return path.substring(0, path.length - 1);
    }
    return path;
  }

  static DateTime? _parseHttpDate(String raw) {
    if (raw.isEmpty) return null;
    try {
      return HttpDate.parse(raw);
    } catch (_) {
      return DateTime.tryParse(raw);
    }
  }

  static void _collectByLocalName(
    _XmlElement node,
    String localName,
    List<_XmlElement> out,
  ) {
    if (node.localName == localName) {
      out.add(node);
    }
    for (final child in node.children) {
      _collectByLocalName(child, localName, out);
    }
  }

  static _XmlElement? _findFirstChild(_XmlElement parent, String localName) {
    for (final child in parent.children) {
      if (child.localName == localName) {
        return child;
      }
    }
    return null;
  }

  static _XmlElement? _pickBestPropstat(_XmlElement response) {
    _XmlElement? fallback;
    for (final child in response.children) {
      if (child.localName != 'propstat') continue;
      final statusElem = _findFirstChild(child, 'status');
      final statusText = statusElem?.text ?? '';
      if (statusText.trim().isEmpty) fallback ??= child;
      if (RegExp(r'(^|\s)200(\s|$)').hasMatch(statusText)) {
        return child;
      }
    }
    return fallback;
  }

  static String _unescapeXml(String input) {
    if (!input.contains('&')) return input;
    return input.replaceAllMapped(
      RegExp(r'&(#x[0-9a-fA-F]+|#[0-9]+|amp|lt|gt|quot|apos);'),
      (match) {
        final token = match.group(1)!;
        switch (token) {
          case 'amp':
            return '&';
          case 'lt':
            return '<';
          case 'gt':
            return '>';
          case 'quot':
            return '"';
          case 'apos':
            return "'";
        }
        if (token.startsWith('#x') || token.startsWith('#X')) {
          final code = int.tryParse(token.substring(2), radix: 16);
          if (code != null && code > 0 && code <= 0x10FFFF) {
            return String.fromCharCode(code);
          }
        } else if (token.startsWith('#')) {
          final code = int.tryParse(token.substring(1));
          if (code != null && code > 0 && code <= 0x10FFFF) {
            return String.fromCharCode(code);
          }
        }
        return match.group(0)!;
      },
    );
  }
}

/// 轻量纯 Dart 命名空间无关 XML 元素节点。
class _XmlElement {
  _XmlElement(this.localName);

  final String localName;
  final List<_XmlElement> children = <_XmlElement>[];
  final StringBuffer _text = StringBuffer();

  String get text => _text.toString();
}

/// 轻量纯 Dart XML 解析器（仅依赖 dart:core，按 localName 忽略任意命名空间前缀与大小写）。
class _SimpleXmlParser {
  _SimpleXmlParser(this.source);

  final String source;
  int _pos = 0;

  _XmlElement parse() {
    final root = _XmlElement('#document');
    final stack = <_XmlElement>[root];
    final len = source.length;

    while (_pos < len) {
      final lt = source.indexOf('<', _pos);
      if (lt == -1) {
        stack.last._text.write(source.substring(_pos));
        break;
      }
      if (lt > _pos) {
        stack.last._text.write(source.substring(_pos, lt));
      }
      _pos = lt;

      // 注释 <!-- ... -->
      if (source.startsWith('<!--', _pos)) {
        final end = source.indexOf('-->', _pos + 4);
        _pos = end == -1 ? len : end + 3;
        continue;
      }
      // CDATA <![CDATA[ ... ]]>
      if (source.startsWith('<![CDATA[', _pos)) {
        final end = source.indexOf(']]>', _pos + 9);
        if (end == -1) {
          stack.last._text.write(source.substring(_pos + 9));
          _pos = len;
        } else {
          stack.last._text.write(source.substring(_pos + 9, end));
          _pos = end + 3;
        }
        continue;
      }
      // 处理指令 <?xml ...?> 或声明 <!DOCTYPE ...>
      if (source.startsWith('<?', _pos)) {
        final end = source.indexOf('?>', _pos + 2);
        _pos = end == -1 ? len : end + 2;
        continue;
      }
      if (source.startsWith('<!', _pos)) {
        final end = _findTagEnd(_pos + 2);
        _pos = end == -1 ? len : end + 1;
        continue;
      }

      final gt = _findTagEnd(_pos + 1);
      if (gt == -1) {
        break;
      }
      final rawTag = source.substring(_pos + 1, gt).trim();
      _pos = gt + 1;
      if (rawTag.isEmpty) continue;

      if (rawTag.startsWith('/')) {
        final closeLocal = _extractLocalName(rawTag.substring(1).trim());
        for (var i = stack.length - 1; i >= 1; i--) {
          if (stack[i].localName == closeLocal) {
            stack.removeRange(i, stack.length);
            break;
          }
        }
        continue;
      }

      final selfClosing = rawTag.endsWith('/');
      final body =
          selfClosing ? rawTag.substring(0, rawTag.length - 1).trim() : rawTag;
      final spaceIdx = _firstWhitespaceIndex(body);
      final rawName = spaceIdx == -1 ? body : body.substring(0, spaceIdx);
      final localName = _extractLocalName(rawName);
      if (localName.isEmpty) continue;

      final element = _XmlElement(localName);
      stack.last.children.add(element);
      if (!selfClosing) {
        stack.add(element);
      }
    }

    return root;
  }

  int _findTagEnd(int start) {
    String? quote;
    for (var i = start; i < source.length; i++) {
      final ch = source[i];
      if (quote != null) {
        if (ch == quote) quote = null;
        continue;
      }
      if (ch == '"' || ch == "'") {
        quote = ch;
      } else if (ch == '>') {
        return i;
      }
    }
    return -1;
  }

  static int _firstWhitespaceIndex(String s) {
    for (var i = 0; i < s.length; i++) {
      final code = s.codeUnitAt(i);
      if (code == 32 || code == 9 || code == 10 || code == 13) {
        return i;
      }
    }
    return -1;
  }

  static String _extractLocalName(String rawName) {
    final colon = rawName.lastIndexOf(':');
    final local = colon == -1 ? rawName : rawName.substring(colon + 1);
    return local.trim().toLowerCase();
  }
}
