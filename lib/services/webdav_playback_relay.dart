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
  bool _closed = false;
  bool get isClosed => _closed;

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
      final playlist = _isManifest(request.uri);
      final range = request.headers.value(HttpHeaders.rangeHeader);
      await _service._sendWithRedirects(
        connection: _connection,
        method: request.method,
        initialUri: route.url,
        headers: {
          'Accept-Encoding': 'identity',
          if (range != null && !playlist) 'Range': range,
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
          if (playlist ||
              _isManifest(finalUri) ||
              type.toLowerCase().contains('mpegurl')) {
            // 清单正文需要完整重写，禁止返回无 Content-Range 的 206 或截断清单。
            if (code == HttpStatus.partialContent) {
              final contentRange = upstream.headers['content-range'] ?? '';
              final fullRangeMatch = RegExp(
                r'^bytes\s+0-(\d+)/(\d+)$',
                caseSensitive: false,
              ).firstMatch(contentRange.trim());
              final isFullContent = fullRangeMatch != null &&
                  (int.tryParse(fullRangeMatch.group(1)!) ?? -1) + 1 ==
                      (int.tryParse(fullRangeMatch.group(2)!) ?? -2);
              if (!isFullContent && range != null) {
                throw WebDavException('播放列表不支持分段读取。');
              }
            }
            response.statusCode = HttpStatus.ok;
            response.headers.set(
              'content-type',
              'application/vnd.apple.mpegurl',
            );
            if (head) return;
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
            final body = utf8.encode(
              _rewrite(
                utf8.decode(bytes, allowMalformed: true),
                finalUri,
                credentials,
              ),
            );
            response.contentLength = body.length;
            response.add(body);
            return;
          }
          response.statusCode = code;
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
          if (head) return;
          // 视频本身按下游背压转发，不进元数据缓冲区。
          await response.addStream(
            upstream.bodyStream.timeout(WebDavService.defaultTimeout),
          );
        },
      );
    } catch (_) {
      try {
        response.statusCode = HttpStatus.badGateway;
      } catch (_) {
        // 已发出部分媒体数据，由播放器处理流中断。
      }
    } finally {
      try {
        await response.close();
      } catch (_) {
        // 拖动进度条或停播可能先关闭本机连接。
      }
    }
  }
}
