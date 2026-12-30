part of 'webdav_service.dart';

typedef _MediaRoute = ({Uri url, bool credentials, bool manifest});

final class WebDavPlaybackRelay {
  WebDavPlaybackRelay._(
    this._service,
    this._server,
    this._connection,
    WebDavPlaybackTarget target,
    this._allowLan,
  ) : targetUri = target.uri {
    final random = Random.secure();
    _prefix = base64Url.encode(List.generate(24, (_) => random.nextInt(256)));
    uri = _register(
      targetUri,
      !target.redirectedCrossOrigin,
      manifest: target.isPlaylist,
    );
    _server.listen(_serve, onError: (Object _) => close());
  }

  static const int maxConcurrentRequests = 16;

  final WebDavService _service;
  final HttpServer _server;
  final WebDavConnection _connection;
  final bool Function() _allowLan;
  final Uri targetUri;
  late final Uri uri;
  late final String _prefix;
  final _routes = <String, _MediaRoute>{};
  final _registered = <_MediaRoute, Uri>{};
  final _clients = <HttpClient>{};
  final _idleWaiters = <Completer<void>>[];
  int _activeRequests = 0;
  bool _closed = false;
  bool get isClosed => _closed;

  /// 测试辅助：等待当前所有在途转发请求（含 `_sendWithRedirects` finally）彻底收尾。
  Future<void> waitUntilIdleForTest() {
    if (_activeRequests == 0) return Future<void>.value();
    final waiter = Completer<void>();
    _idleWaiters.add(waiter);
    return waiter.future;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _routes.clear();
    _registered.clear();
    for (final client in _clients.toList()) {
      client.close(force: true);
    }
    _clients.clear();
    unawaited(_server.close(force: true));
  }

  Uri _register(Uri url, bool credentials, {bool manifest = false}) {
    final route = (
      url: url.replace(userInfo: ''),
      credentials: credentials,
      manifest: manifest,
    );
    return _registered.putIfAbsent(route, () {
      if (_closed || _routes.length >= 50000) {
        throw WebDavException('播放会话已结束或分片过多。');
      }
      // 保留媒体后缀供内核辨认 HLS 分片，不暴露真实文件名或签名参数。
      final suffix = manifest
          ? '.m3u8'
          : RegExp(r'\.[a-zA-Z0-9]{1,5}$').firstMatch(url.path)?[0] ?? '';
      final path = '/$_prefix/${_routes.length}$suffix';
      _routes[path] = route;
      return Uri.http('127.0.0.1:${_server.port}', path);
    });
  }

  static bool _isManifest(Uri url) => url.path.toLowerCase().endsWith('.m3u8');

  static bool _looksLikeM3u8Bytes(List<int> bytes) {
    var i = 0;
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      i = 3;
    }
    while (i < bytes.length &&
        (bytes[i] == 0x20 ||
            bytes[i] == 0x09 ||
            bytes[i] == 0x0D ||
            bytes[i] == 0x0A)) {
      i++;
    }
    const magic = [0x23, 0x45, 0x58, 0x54, 0x4D, 0x33, 0x55]; // #EXTM3U
    if (bytes.length - i < magic.length) return false;
    for (var j = 0; j < magic.length; j++) {
      if (bytes[i + j] != magic[j]) return false;
    }
    return true;
  }

  static bool _isFullContentRange(String contentRange) {
    final match = RegExp(
      r'^bytes\s+0-(\d+)/(\d+)$',
      caseSensitive: false,
    ).firstMatch(contentRange.trim());
    if (match == null) return false;
    final end = int.tryParse(match.group(1)!) ?? -1;
    final total = int.tryParse(match.group(2)!) ?? -2;
    return end >= 0 && end + 1 == total;
  }

  static bool _isUnknownTotalZeroRange(String contentRange) => RegExp(
    r'^bytes\s+0-\d+/\*$',
    caseSensitive: false,
  ).hasMatch(contentRange.trim());

  static bool _isOpenEndedZeroRange(String range) =>
      RegExp(r'^bytes\s*=\s*0-\s*$', caseSensitive: false).hasMatch(range.trim());

  // 仅注册播放列表实际引用的资源。跨源后的子列表、分片、密钥均不可取回凭据。
  String _rewrite(String playlist, Uri base, bool credentials) {
    String child(String ref, {bool manifest = false}) {
      final url = base.resolve(ref);
      if (!['https', 'http'].contains(url.scheme) || url.host.isEmpty) {
        throw WebDavException('播放列表包含不支持的资源。');
      }
      return _register(
        url,
        credentials && WebDavService.isSameOrigin(base, url),
        manifest: manifest,
      ).toString();
    }

    final attribute = RegExp(r'URI="([^"]+)"');
    var nextLineIsVariantManifest = false;
    return const LineSplitter()
        .convert(playlist)
        .map((line) {
          final text = line.trim();
          if (text.isEmpty) return '';
          if (!text.startsWith('#')) {
            final isVariant = nextLineIsVariantManifest;
            nextLineIsVariantManifest = false;
            return child(text, manifest: isVariant);
          }
          if (text.startsWith('#EXT-X-STREAM-INF:')) {
            nextLineIsVariantManifest = true;
          }
          final tagIsPlaylistAttr =
              text.startsWith('#EXT-X-I-FRAME-STREAM-INF:') ||
              text.startsWith('#EXT-X-MEDIA:');
          return text.replaceAllMapped(
            attribute,
            (m) => 'URI="${child(m[1]!, manifest: tagIsPlaylistAttr)}"',
          );
        })
        .join('\n');
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    var counted = false;
    try {
      final route = _routes[request.uri.path];
      final head = request.method == 'HEAD';
      if (_closed ||
          route == null ||
          request.uri.hasQuery ||
          request.headers.host != '127.0.0.1' ||
          request.headers.port != _server.port ||
          (!head && request.method != 'GET')) {
        response.statusCode = HttpStatus.notFound;
        return;
      }
      if (_activeRequests >= maxConcurrentRequests) {
        response.statusCode = HttpStatus.serviceUnavailable;
        return;
      }
      _activeRequests += 1;
      counted = true;

      final playlist = _isManifest(request.uri);
      final range = request.headers.value(HttpHeaders.rangeHeader);
      var retryWithoutRange = false;

      void writeRewrittenPlaylist(
        Uint8List bytes,
        Uri finalUri,
        bool credentials,
      ) {
        response.statusCode = HttpStatus.ok;
        response.headers.set(
          'content-type',
          'application/vnd.apple.mpegurl',
        );
        final body = utf8.encode(
          _rewrite(
            utf8.decode(bytes, allowMalformed: true),
            finalUri,
            credentials,
          ),
        );
        response.contentLength = body.length;
        response.add(body);
      }

      bool acceptOrRetryPartialPlaylist(
        WebDavTransportResponse upstream, {
        required bool sentRange,
      }) {
        if (upstream.statusCode != HttpStatus.partialContent) return true;
        final contentRange = upstream.headers['content-range'] ?? '';
        if (_isFullContentRange(contentRange)) return true;
        // 仅在实际向远端透传了 Range: bytes=0- 且上游返回合法未知总长 bytes 0-N/* 时回退一次无 Range GET；
        // 明确已知总长的半截清单（如 bytes 0-14/100）或未发 Range 收到非全量 206 一律直接拒收报 502。
        if (sentRange &&
            range != null &&
            !head &&
            _isOpenEndedZeroRange(range) &&
            _isUnknownTotalZeroRange(contentRange)) {
          retryWithoutRange = true;
          return false;
        }
        throw WebDavException('播放列表不支持分段读取。');
      }

      void copyMediaHeaders(WebDavTransportResponse upstream) {
        response.statusCode = upstream.statusCode;
        for (final key in [
          'content-type',
          'content-range',
          'accept-ranges',
        ]) {
          final value = upstream.headers[key];
          if (value != null) response.headers.set(key, value);
        }
        if (upstream.contentLength >= 0) {
          response.contentLength = upstream.contentLength;
        }
      }

      void bindDownstreamAbort(
        WebDavTransportResponse upstream,
        bool Function() isFinished,
      ) {
        final close = upstream.onClose;
        if (close == null) return;
        unawaited(
          response.done
              .then(
                (_) {
                  if (!isFinished()) return Future<void>.sync(close);
                },
                onError: (_) {
                  if (!isFinished()) return Future<void>.sync(close);
                },
              )
              .catchError((_) {}),
        );
      }

      Future<void> dispatch({required bool forwardRange}) {
        final sentRange = forwardRange && range != null && !playlist;
        return _service._sendWithRedirects(
          connection: _connection,
          method: request.method,
          initialUri: route.url,
          headers: {
            'Accept-Encoding': 'identity',
            if (sentRange) 'Range': range,
          },
          allowLan: false,
          allowLanProvider: _allowLan,
          allowCredentials: route.credentials,
          timeout: WebDavService.defaultTimeout,
          readBody: false,
          relay: this,
          onMedia: (upstream, finalUri, credentials, remaining) async {
            final code = upstream.statusCode;
            if (code < 200 || code >= 300) {
              response.statusCode = code;
              return;
            }
            final type = upstream.headers['content-type'] ?? '';
            final lowerType = type.toLowerCase();
            if (playlist ||
                _isManifest(finalUri) ||
                lowerType.contains('mpegurl')) {
              if (!acceptOrRetryPartialPlaylist(
                upstream,
                sentRange: sentRange,
              )) {
                return;
              }
                if (head) {
                  response.statusCode = HttpStatus.ok;
                  response.headers.set(
                    'content-type',
                    'application/vnd.apple.mpegurl',
                  );
                  return;
                }
                if (upstream.contentLength > WebDavService.maxResponseBytes) {
                  throw WebDavException('播放列表超过 5 MB。');
                }
                final bytes = await WebDavService._readStreamBounded(
                  upstream.bodyStream,
                  maxBytes: WebDavService.maxResponseBytes,
                  timeout: remaining,
                  totalTimeout: WebDavService.defaultTimeout,
                  secrets: WebDavService._secretsOf(_connection),
                );
                writeRewrittenPlaylist(bytes, finalUri, credentials);
                return;
              }

              // 防御无后缀且 Content-Type 为 octet-stream/text/plain 的伪装 HLS 清单绕过重写：
              // 仅在非 video/audio 且体积不超 5 MB 时嗅探前 16 字节，大体积视频零缓冲直接流式转发。
              final mayBeDisguisedManifest =
                  !head &&
                  upstream.contentLength <= WebDavService.maxResponseBytes &&
                  !lowerType.startsWith('video/') &&
                  !lowerType.startsWith('audio/');
              if (mayBeDisguisedManifest) {
                final sniffDeadline = _service._now().add(remaining);
                final iterator = StreamIterator<List<int>>(
                  upstream.bodyStream.timeout(WebDavService.defaultTimeout),
                );
                var handoffToStream = false;
                try {
                  final prefix = BytesBuilder(copy: false);
                  while (prefix.length < 16) {
                    final left = sniffDeadline.difference(_service._now());
                    if (left <= Duration.zero) {
                      throw TimeoutException('WebDAV manifest');
                    }
                    if (!await iterator.moveNext().timeout(left)) break;
                    final chunk = iterator.current;
                    if (chunk.isEmpty) continue;
                    if (prefix.length + chunk.length >
                        WebDavService.maxResponseBytes) {
                      prefix.add(chunk);
                      break;
                    }
                    prefix.add(chunk);
                  }
                  final initialBytes = prefix.takeBytes();
                  if (initialBytes.isEmpty) {
                    copyMediaHeaders(upstream);
                    return;
                  }
                  if (_looksLikeM3u8Bytes(initialBytes)) {
                    if (!acceptOrRetryPartialPlaylist(
                      upstream,
                      sentRange: sentRange,
                    )) {
                      return;
                    }
                    final all = BytesBuilder(copy: false)..add(initialBytes);
                    if (all.length > WebDavService.maxResponseBytes) {
                      throw WebDavException('播放列表超过 5 MB。');
                    }
                    while (true) {
                      final left = sniffDeadline.difference(_service._now());
                      if (left <= Duration.zero) {
                        throw TimeoutException('WebDAV manifest');
                      }
                      final hasNext = await iterator.moveNext().timeout(left);
                      if (!hasNext) break;
                      final chunk = iterator.current;
                      if (all.length + chunk.length >
                          WebDavService.maxResponseBytes) {
                        throw WebDavException('播放列表超过 5 MB。');
                      }
                      all.add(chunk);
                    }
                    writeRewrittenPlaylist(
                      all.takeBytes(),
                      finalUri,
                      credentials,
                    );
                    return;
                  }
                  copyMediaHeaders(upstream);
                  response.bufferOutput = false;
                  var streamFinished = false;
                  bindDownstreamAbort(upstream, () => streamFinished);
                  handoffToStream = true;
                  Stream<List<int>> remainder() async* {
                    yield initialBytes;
                    try {
                      while (await iterator.moveNext()) {
                        yield iterator.current;
                      }
                    } finally {
                      await iterator.cancel();
                    }
                  }

                  try {
                    await response.addStream(remainder());
                  } finally {
                    streamFinished = true;
                  }
                  return;
                } finally {
                  if (!handoffToStream) {
                    await iterator.cancel();
                  }
                }
              }

              copyMediaHeaders(upstream);
              if (head) return;
              response.bufferOutput = false;
              var streamFinished = false;
              bindDownstreamAbort(upstream, () => streamFinished);
              // 视频本身按下游背压转发，不进元数据缓冲区。
            try {
              await response.addStream(
                upstream.bodyStream.timeout(WebDavService.defaultTimeout),
              );
            } finally {
              streamFinished = true;
            }
          },
        );
      }

      await dispatch(forwardRange: true);
      if (retryWithoutRange && !_closed) {
        retryWithoutRange = false;
        await dispatch(forwardRange: false);
      }
    } catch (_) {
      try {
        response.statusCode = HttpStatus.badGateway;
      } catch (_) {
        // 已发出部分媒体数据，由播放器处理流中断。
      }
    } finally {
      if (counted) {
        _activeRequests -= 1;
        if (_activeRequests == 0 && _idleWaiters.isNotEmpty) {
          final waiters = List<Completer<void>>.of(_idleWaiters);
          _idleWaiters.clear();
          for (final w in waiters) {
            if (!w.isCompleted) w.complete();
          }
        }
      }
      try {
        await response.close();
      } catch (_) {
        // 拖动进度条或停播可能先关闭本机连接。
      }
    }
  }
}
