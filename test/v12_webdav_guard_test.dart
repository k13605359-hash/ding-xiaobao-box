import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ding_xiaobao_box/core/network/friendly_error.dart';
import 'package:ding_xiaobao_box/core/network/proxy_config.dart';
import 'package:ding_xiaobao_box/core/security/security_guard.dart';
import 'package:ding_xiaobao_box/data/models/webdav_models.dart';
import 'package:ding_xiaobao_box/services/app_player_controller.dart';
import 'package:ding_xiaobao_box/services/backup_service.dart';
import 'package:ding_xiaobao_box/services/webdav_service.dart';
import 'package:flutter_test/flutter_test.dart';

const _nas = WebDavConnection(
  id: 'a',
  name: 'NAS',
  url: 'http://nas.example.org/dav',
  username: 'name',
  password: 'private-password',
);

const _movie = WebDavEntry(
  path: '/movie.mp4',
  rawHref: '/dav/movie.mp4',
  name: 'movie.mp4',
  isDirectory: false,
);

Future<List<InternetAddress>> _public(String host) async => [
  InternetAddress('93.184.216.34'),
];

WebDavTransportResponse _reply(
  int code, {
  String body = '',
  Map<String, String> headers = const {},
}) => WebDavTransportResponse(
  statusCode: code,
  headers: headers,
  contentLength: utf8.encode(body).length,
  bodyStream: Stream.value(utf8.encode(body)),
);

class _LargeBackup extends Fake implements BackupService {
  @override
  Map<String, dynamic> buildBackup({DateTime? now}) => {'s': '大' * 1800000};
}

class _OpenClient extends Fake implements HttpClient {
  final opened = Completer<void>();
  final ready = Completer<HttpClientRequest>();
  bool closed = false;
  @override
  set connectionTimeout(Duration? value) {}
  @override
  set findProxy(String Function(Uri)? f) {}
  @override
  set connectionFactory(
    Future<ConnectionTask<Socket>> Function(Uri, String?, int?)? f,
  ) {}
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    opened.complete();
    return ready.future;
  }

  @override
  void close({bool force = false}) {
    closed = force;
  }
}

class _Request extends Fake implements HttpClientRequest {
  int headerAccesses = 0;
  int writes = 0;
  final sent = Completer<void>();
  final pending = Completer<HttpClientResponse>();
  @override
  set followRedirects(bool value) {}
  @override
  set contentLength(int value) {}
  @override
  HttpHeaders get headers {
    headerAccesses++;
    return _Headers();
  }

  @override
  void add(List<int> data) {
    writes++;
  }

  @override
  Future<HttpClientResponse> close() {
    sent.complete();
    return pending.future;
  }
}

class _Headers extends Fake implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
}

class _FakeSocket extends Fake implements Socket {
  bool destroyed = false;
  @override
  void destroy() {
    destroyed = true;
  }
}

// 使用 Dart 原生客户端。真实 TCP 只访问用例内绑定的回环端口。
class _NativeIo extends HttpOverrides {}

final _timeout = throwsA(
  isA<WebDavException>().having((e) => e.message, '超时', contains('超时')),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    final previous = NetworkProxyRuntime.current;
    NetworkProxyRuntime.apply(
      const NetworkProxySettings(mode: NetworkProxyMode.off),
    );
    addTearDown(() => NetworkProxyRuntime.apply(previous));
  });

  test('P0-02 实际拨号只使用本跳已验证 IP，失败不回退域名', () async {
    final dialed = <String>[];
    var lookups = 0;
    final service = WebDavService(
      dnsLookup: (host) async {
        lookups++;
        return [InternetAddress('93.184.216.34'), InternetAddress('8.8.8.8')];
      },
      httpClientFactory: () => _NativeIo().createHttpClient(null),
      connect: (address, port) async {
        dialed.add('${address.address}:$port');
        throw const SocketException('模拟连接拒绝');
      },
    );
    await expectLater(
      service.getText(_nas, '/file'),
      throwsA(isA<WebDavException>()),
    );
    expect(lookups, 1);
    expect(dialed, ['93.184.216.34:80', '8.8.8.8:80']);
  });

  test('P0-02 等待 openUrl 时撤销 LAN，禁止写认证头和 PUT 正文', () async {
    var allowed = true;
    final client = _OpenClient();
    final request = _Request();
    final service = WebDavService(
      dnsLookup: (_) async => [InternetAddress('192.168.1.8')],
      httpClientFactory: () => client,
    );
    final result = service.putText(
      _nas,
      '/data',
      '正文',
      allowLanProvider: () => allowed,
    );
    await client.opened.future;
    allowed = false;
    client.ready.complete(request);
    await expectLater(
      result,
      throwsA(
        isA<WebDavException>().having(
          (e) => e.blockReason,
          '撤权',
          SecurityBlockReason.lanAddressBlocked,
        ),
      ),
    );
    expect([request.headerAccesses, request.writes], [0, 0]);
    expect(request.sent.isCompleted, isFalse);
    expect(client.closed, isTrue);
  });

  test('P0-02 跳转重新查 DNS，内网结果阻断第二次请求', () async {
    final hosts = <String>[];
    var sent = 0;
    final service = WebDavService(
      dnsLookup: (host) async {
        hosts.add(host);
        return [InternetAddress(hosts.length == 1 ? '8.8.8.8' : '10.0.0.1')];
      },
      transport: (req) async {
        sent++;
        return _reply(302, headers: {'location': '/next'});
      },
    );
    await expectLater(
      service.getText(_nas, '/data'),
      throwsA(
        isA<WebDavException>().having(
          (e) => e.blockReason,
          '逐跳检查',
          SecurityBlockReason.lanAddressBlocked,
        ),
      ),
    );
    expect(hosts, ['nas.example.org', 'nas.example.org']);
    expect(sent, 1);
  });

  testWidgets('P1-04 建连和等待响应共享 15 秒预算', (tester) async {
    var now = DateTime.utc(2026);
    final client = _OpenClient();
    final request = _Request();
    final service = WebDavService(
      now: () => now,
      dnsLookup: _public,
      httpClientFactory: () => client,
    );
    final checked = expectLater(service.getText(_nas, '/file'), _timeout);
    await tester.pump();
    expect(client.opened.isCompleted, isTrue);
    now = now.add(const Duration(seconds: 10));
    client.ready.complete(request);
    await tester.pump();
    expect(request.sent.isCompleted, isTrue);
    await tester.pump(const Duration(seconds: 5));
    expect(client.closed, isTrue);
    await checked;
  });

  test('P1-04 重定向和探测不读正文，HEAD 降级只用剩余时间', () async {
    var now = DateTime.utc(2026);
    final budgets = <int>[];
    var listened = false;
    var closed = 0;
    final service = WebDavService(
      now: () => now,
      dnsLookup: _public,
      transport: (req) async {
        budgets.add(req.timeout.inSeconds);
        now = now.add(const Duration(seconds: 5));
        return WebDavTransportResponse(
          statusCode: [302, 405, 206][budgets.length - 1],
          headers: const {'location': '/next'},
          bodyStream: StreamController<List<int>>(
            onListen: () {
              listened = true;
            },
          ).stream,
          contentLength: WebDavService.maxResponseBytes + 1,
          onClose: () {
            closed++;
          },
        );
      },
    );
    await expectLater(service.resolvePlaybackTarget(_nas, _movie), _timeout);
    expect(budgets, [15, 10, 5]);
    expect(listened, isFalse);
    expect(closed, 3);
  });

  testWidgets('P1-04 小块滴灌不能续期，超时取消订阅', (tester) async {
    var cancelled = false;
    final input = StreamController<List<int>>.broadcast(
      onCancel: () {
        cancelled = true;
      },
    );
    final service = WebDavService(
      dnsLookup: _public,
      transport: (_) async => WebDavTransportResponse(
        statusCode: 200,
        headers: const {},
        bodyStream: input.stream,
      ),
    );
    final check = expectLater(service.getText(_nas, '/data'), _timeout);
    await tester.pump();
    expect(input.hasListener, isTrue);
    for (var i = 0; i < 3; i++) {
      input.add([1]);
      await tester.pump(const Duration(seconds: 5));
    }
    expect(cancelled, isTrue);
    await check;
    unawaited(input.close());
  });

  test('P1-04 同步与 PUT 按 UTF-8 字节拒绝超限，连目录也不创建', () async {
    final calls = <String>[];
    final service = WebDavService(
      dnsLookup: _public,
      transport: (r) async {
        calls.add(r.method);
        return _reply(201);
      },
    );
    final tooLarge = throwsA(
      isA<WebDavException>().having((e) => e.message, '上限', contains('5 MB')),
    );
    await expectLater(
      service.uploadSync(connection: _nas, backupService: _LargeBackup()),
      tooLarge,
    );
    await expectLater(
      service.putText(
        _nas,
        '/data',
        'x' * (WebDavService.maxResponseBytes + 1),
      ),
      tooLarge,
    );
    expect(calls, isEmpty);
  });

  test('P2-05 登录页 200 不能冒充目录，只返回成功属性组', () async {
    final service = WebDavService(
      dnsLookup: _public,
      transport: (_) async => _reply(200, body: '<html><body>登录</body></html>'),
    );
    await expectLater(
      service.testConnection(_nas),
      throwsA(isA<WebDavException>()),
    );
    await expectLater(
      service.listDirectory(_nas, '/'),
      throwsA(isA<WebDavException>()),
    );
    final list = WebDavService.parseMultiStatusXml(
      '''
      <d:multistatus xmlns:d="DAV:">
        <d:response><d:href>/dav/bad.mp4</d:href><d:propstat><d:prop/>
        <d:status>HTTP/1.1 404 Not Found</d:status></d:propstat></d:response>
        <d:response><d:href>/dav/good.mp4</d:href><d:propstat><d:prop/>
        <d:status>HTTP/1.1 200</d:status></d:propstat></d:response>
      </d:multistatus>
    ''',
      baseUri: Uri.parse(_nas.url),
      requestedLogicalPath: '/',
    );
    expect(list.map((e) => e.name), ['good.mp4']);
  });

  test('铁律 B 跨源写入只发送一次，敏感头大小写均剥离', () async {
    final requests = <String>[];
    final service = WebDavService(
      dnsLookup: _public,
      transport: (req) async {
        requests.add(req.method);
        return _reply(
          307,
          headers: {'location': 'https://cdn.example.org/other'},
        );
      },
    );
    final blocked = throwsA(
      isA<WebDavException>().having((e) => e.statusCode, '禁止跟随', 307),
    );
    await expectLater(service.putText(_nas, '/data', 'json'), blocked);
    await expectLater(service.ensureDirectory(_nas, '/dir'), blocked);
    expect(requests, ['PUT', 'MKCOL']);
    expect(
      WebDavService.stripSensitiveHeaders({
        'COokie': 'token',
        'AuThORIZATION': 'abc',
        'Range': 'bytes=0-1',
      }),
      {'Range': 'bytes=0-1'},
    );
  });

  test('P1-03 HEAD 同源但 GET 跨源再回源，重连不泄密，停播关闭端口', () async {
    final calls = <WebDavTransportRequest>[];
    final service = WebDavService(
      dnsLookup: _public,
      transport: (req) async {
        calls.add(req);
        if (req.method == 'HEAD') return _reply(200);
        if (req.uri.path == '/dav/movie.mp4') {
          return _reply(
            302,
            headers: {'location': 'https://cdn.example.org/clip?play=1'},
          );
        }
        if (req.uri.host == 'cdn.example.org') {
          return _reply(
            302,
            headers: {'location': 'http://nas.example.org/final'},
          );
        }
        return _reply(
          206,
          body: 'video',
          headers: {'content-range': 'bytes 2-6/10'},
        );
      },
    );
    final target = await service.resolvePlaybackTarget(_nas, _movie);
    final relay = await service.startPlaybackRelay(
      _nas,
      target,
      allowLanProvider: () => false,
    );
    addTearDown(relay.close);
    final modes = <bool>[];
    var checks = 0;
    final player = AppPlayerController(
      enableNativePlayer: false,
      hostLookup: (host) {
        checks++;
        return _public(host);
      },
      nativeProxyWriteHookForTest: (res, uri) async {
        modes.add(res.isProxied);
        return true;
      },
    );
    addTearDown(player.disposeOnce);
    final ok = await player.openRemoteStream(
      target.uri.toString(),
      webDavRelay: relay,
      httpHeaders: target.httpHeaders,
      allowLan: false,
    );
    expect(ok, isTrue, reason: player.statusText);
    expect(target.httpHeaders, contains('Authorization'));
    expect(player.nativePlaybackHeadersForTest, isEmpty);
    expect(player.nativePlaybackUrlForTest, relay.uri.toString());
    expect(relay.uri.host, '127.0.0.1');
    expect(relay.uri.toString(), isNot(contains(_nas.password)));
    expect(
      SecurityGuard.checkUrl(relay.uri.toString(), allowLan: true).allowed,
      isFalse,
    );
    final client = _NativeIo().createHttpClient(null)
      ..findProxy = (_) => 'DIRECT';
    addTearDown(() => client.close(force: true));

    final unknown = await (await client.getUrl(
      relay.uri.replace(path: '/wrong'),
    )).close();
    expect(unknown.statusCode, 404);
    await unknown.drain<void>();
    expect(calls, hasLength(1));
    var served = 0;
    Future<void> play() async {
      final req = await client.getUrl(
        Uri.parse(player.nativePlaybackUrlForTest!),
      );
      req.headers.set('Cookie', 'DO-NOT-SEND');
      req.headers.set('Range', 'bytes=2-6');
      final response = await req.close();
      expect(response.statusCode, 206);
      expect(response.headers.value('content-range'), 'bytes 2-6/10');
      expect(await utf8.decoder.bind(response).join(), 'video');
      served++;
    }

    await play();
    final checkedBeforeProxy = checks;
    expect(checkedBeforeProxy, greaterThan(0));
    NetworkProxyRuntime.apply(
      const NetworkProxySettings(
        mode: NetworkProxyMode.custom,
        host: 'proxy.example.org',
        port: 8080,
      ),
    );
    expect(await player.applyNetworkProxy(), isTrue);
    await player.debugTriggerReconnect('network', onOpen: play);
    expect(served, 2);
    expect(player.nativePlaybackHeadersForTest, isEmpty);
    expect(checks, checkedBeforeProxy);
    expect(calls.last.proxyResolution.isProxied, isTrue);
    expect(modes, isNotEmpty);
    expect(modes, everyElement(isFalse));
    expect(calls.map((e) => e.method), [
      'HEAD',
      'GET',
      'GET',
      'GET',
      'GET',
      'GET',
      'GET',
    ]);
    for (final start in [1, 4]) {
      expect(calls[start].headers['Authorization'], startsWith('Basic '));
      expect(calls[start + 1].uri.query, 'play=1');
      for (final req in calls.skip(start).take(3)) {
        expect(req.headers['Range'], 'bytes=2-6');
        expect(
          req.headers.keys.map((k) => k.toLowerCase()),
          isNot(contains('cookie')),
        );
      }
      expect(calls[start + 1].headers, isNot(contains('Authorization')));
      expect(calls[start + 2].headers, isNot(contains('Authorization')));
    }
    await player.stop();
    expect(relay.isClosed, isTrue);
    await expectLater(
      client.getUrl(relay.uri).then((q) => q.close()),
      throwsA(isA<IOException>()),
    );
  });

  test('P1-03 跨源 HEAD 降级及无后缀清单回源仍无认证', () async {
    final calls = <WebDavTransportRequest>[];
    final service = WebDavService(
      dnsLookup: _public,
      transport: (req) async {
        calls.add(req);
        return switch (calls.length) {
          1 => _reply(
            302,
            headers: {'location': 'https://cdn.example.org/opaque?id=1'},
          ),
          2 => _reply(405),
          3 => _reply(206),
          4 => _reply(
            200,
            body: '#EXTM3U\nhttp://nas.example.org/dav/seg.ts\n',
          ),
          _ => _reply(200, body: 'payload'),
        };
      },
    );
    const entry = WebDavEntry(
      path: '/index.m3u8',
      rawHref: '/dav/index.m3u8',
      name: 'index.m3u8',
      isDirectory: false,
    );
    final target = await service.resolvePlaybackTarget(_nas, entry);
    expect(target.httpHeaders, isEmpty);
    final relay = await service.startPlaybackRelay(
      _nas,
      target,
      allowLanProvider: () => false,
    );
    addTearDown(relay.close);
    final client = _NativeIo().createHttpClient(null)
      ..findProxy = (_) => 'DIRECT';
    addTearDown(() => client.close(force: true));
    Future<String> read(Uri uri) async {
      expect(uri.origin, relay.uri.origin);
      final response = await (await client.getUrl(uri)).close();
      expect(response.statusCode, 200);
      return utf8.decoder.bind(response).join();
    }

    final text = await read(relay.uri);
    final segment = Uri.parse(const LineSplitter().convert(text).last);
    expect(await read(segment), 'payload');
    expect(calls.map((r) => r.method), ['HEAD', 'HEAD', 'GET', 'GET', 'GET']);
    expect(calls[2].headers['Range'], 'bytes=0-0');
    expect(calls.last.uri.host, 'nas.example.org');
    expect(calls.map((r) => r.headers.containsKey('Authorization')), [
      true,
      false,
      false,
      false,
      false,
    ]);
  });

  test('P1-03 HLS 分片与密钥按来源认证，离页释放', () async {
    final calls = <WebDavTransportRequest>[];
    final service = WebDavService(
      dnsLookup: _public,
      transport: (req) async {
        calls.add(req);
        if (req.method == 'HEAD') return _reply(200);
        if (req.uri.path.endsWith('.m3u8')) {
          return _reply(
            200,
            body:
                '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\nhttps://cdn.example.org/seg.ts\nseg2.ts\n',
          );
        }
        return _reply(200, body: 'bytes');
      },
    );
    const entry = WebDavEntry(
      path: '/index.m3u8',
      rawHref: '/dav/index.m3u8',
      name: 'index.m3u8',
      isDirectory: false,
    );
    final target = await service.resolvePlaybackTarget(_nas, entry);
    final relay = await service.startPlaybackRelay(
      _nas,
      target,
      allowLanProvider: () => false,
    );
    addTearDown(relay.close);
    final owner = Object();
    final player = AppPlayerController(
      enableNativePlayer: false,
      hostLookup: _public,
    );
    addTearDown(player.disposeOnce);
    expect(
      await player.openRemoteStream(
        target.uri.toString(),
        allowLan: false,
        webDavRelay: relay,
        callbackOwner: owner,
      ),
      isTrue,
    );
    final client = _NativeIo().createHttpClient(null)
      ..findProxy = (_) => 'DIRECT';
    addTearDown(() => client.close(force: true));
    Future<String> get(Uri uri) async {
      expect(uri.origin, relay.uri.origin);
      final response = await (await client.getUrl(uri)).close();
      expect(response.statusCode, 200);
      return utf8.decoder.bind(response).join();
    }

    final manifest = await get(relay.uri);
    final urls = RegExp(
      r'http://[^"\s]+',
    ).allMatches(manifest).map((e) => Uri.parse(e[0]!)).toList();
    expect(urls, hasLength(3));
    expect(urls.last.path, endsWith('.ts'));
    expect(manifest, isNot(contains('example.org')));
    for (final url in urls) {
      expect(await get(url), 'bytes');
    }
    expect(calls.map((e) => e.uri.path), [
      '/dav/index.m3u8',
      '/dav/index.m3u8',
      '/dav/key.bin',
      '/seg.ts',
      '/dav/seg2.ts',
    ]);
    expect(calls.map((e) => e.headers.containsKey('Authorization')), [
      true,
      true,
      true,
      false,
      true,
    ]);
    await player.leavePage(owner);
    expect(relay.isClosed, isTrue);
  });

  test('P1-2 WebDAV 第 3 次异步重连不提前关转发器，耗尽后关闭；P2-3 未就绪完播释放转发器', () async {
    final service = WebDavService(
      dnsLookup: _public,
      transport: (req) async {
        if (req.method == 'HEAD') return _reply(200);
        return _reply(200, body: 'chunk');
      },
    );
    final target = await service.resolvePlaybackTarget(_nas, _movie);
    final relay = await service.startPlaybackRelay(
      _nas,
      target,
      allowLanProvider: () => false,
    );
    addTearDown(relay.close);
    final player = AppPlayerController(
      enableNativePlayer: false,
      hostLookup: _public,
    );
    addTearDown(player.disposeOnce);
    expect(
      await player.openRemoteStream(
        target.uri.toString(),
        allowLan: false,
        webDavRelay: relay,
      ),
      isTrue,
    );

    final client = _NativeIo().createHttpClient(null)
      ..findProxy = (_) => 'DIRECT';
    addTearDown(() => client.close(force: true));

    for (var attempt = 1; attempt <= 3; attempt++) {
      // 模拟真机 player.open() 刚派发完尚未收到 playing=true 的异步窗口。
      await player.debugTriggerReconnect('lost-$attempt', onOpen: () async {});
      expect(player.retryCountForTest, attempt);
      expect(relay.isClosed, isFalse, reason: '第 $attempt 次重连期间不得提前关闭转发器');
      final res = await (await client.getUrl(relay.uri)).close();
      expect(res.statusCode, 200);
      expect(await utf8.decoder.bind(res).join(), 'chunk');
    }

    // 第 3 次重连真正失败并再次触发错误（重试耗尽）后，转发器必须释放。
    await player.debugTriggerReconnect('exhausted', onOpen: () async {});
    expect(relay.isClosed, isTrue);

    // P2-3: 未就绪 END_FILE 报错也应立即释放本机转发器。
    final relay2 = await service.startPlaybackRelay(
      _nas,
      target,
      allowLanProvider: () => false,
    );
    addTearDown(relay2.close);
    player.strictUnreadyCompletedForTest = true;
    expect(
      await player.openRemoteStream(
        target.uri.toString(),
        allowLan: false,
        webDavRelay: relay2,
      ),
      isTrue,
    );
    player.debugEmitCompleted();
    expect(player.hasPlaybackError, isTrue);
    expect(relay2.isClosed, isTrue);
  });

  test('P1-3 / P2-2 主清单无后缀子清单带 Range 返回 200 且宽容解码非 UTF-8 注释', () async {
    final calls = <WebDavTransportRequest>[];
    final service = WebDavService(
      dnsLookup: _public,
      transport: (req) async {
        calls.add(req);
        if (req.method == 'HEAD') return _reply(200);
        if (req.uri.path == '/dav/master.m3u8') {
          return _reply(
            200,
            body:
                '#EXTM3U\n'
                '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="zh",URI="https://cdn.example.org/audio?sig=1"\n'
                '#EXT-X-STREAM-INF:BANDWIDTH=800000\n'
                'https://cdn.example.org/variant?token=xyz\n',
          );
        }
        if (req.uri.path == '/variant') {
          // 含非 UTF-8 字节（模拟 GBK 注释）检验 allowMalformed 宽容解码。
          final raw = <int>[
            ...utf8.encode('#EXTM3U\n#EXTINF:5,'),
            0xB2,
            0xE2,
            0xCA,
            0xD4,
            ...utf8.encode('\nseg0.ts\n'),
          ];
          return WebDavTransportResponse(
            statusCode: 200,
            headers: const {'content-type': 'application/vnd.apple.mpegurl'},
            contentLength: raw.length,
            bodyStream: Stream.value(raw),
          );
        }
        if (req.uri.path == '/audio') {
          return _reply(
            200,
            body: '#EXTM3U\n#EXTINF:5,\na0.aac\n',
            headers: const {'content-type': 'application/vnd.apple.mpegurl'},
          );
        }
        return _reply(200, body: 'media-bytes');
      },
    );
    const entry = WebDavEntry(
      path: '/master.m3u8',
      rawHref: '/dav/master.m3u8',
      name: 'master.m3u8',
      isDirectory: false,
    );
    final target = await service.resolvePlaybackTarget(_nas, entry);
    final relay = await service.startPlaybackRelay(
      _nas,
      target,
      allowLanProvider: () => false,
    );
    addTearDown(relay.close);

    final client = _NativeIo().createHttpClient(null)
      ..findProxy = (_) => 'DIRECT';
    addTearDown(() => client.close(force: true));

    final masterRes = await (await client.getUrl(relay.uri)).close();
    expect(masterRes.statusCode, 200);
    final masterText = await utf8.decoder.bind(masterRes).join();
    final uris = RegExp(
      r'http://127\.0\.0\.1:\d+/[^\s"]+',
    ).allMatches(masterText).map((m) => Uri.parse(m[0]!)).toList();
    expect(uris, hasLength(2));
    expect(uris[0].path, endsWith('.m3u8'));
    expect(uris[1].path, endsWith('.m3u8'));

    // 模拟 libmpv 对无后缀子清单发送 Range: bytes=0-，验证不向上游透传 Range 且返回 200。
    final variantReq = await client.getUrl(uris[1]);
    variantReq.headers.set('Range', 'bytes=0-');
    final variantRes = await variantReq.close();
    expect(variantRes.statusCode, 200);
    final variantText = await utf8.decoder.bind(variantRes).join();
    final segUri = Uri.parse(const LineSplitter().convert(variantText).last);
    expect(segUri.origin, relay.uri.origin);
    expect(segUri.path, endsWith('.ts'));

    final variantUpstream = calls.firstWhere((r) => r.uri.path == '/variant');
    expect(variantUpstream.headers, isNot(contains('Range')));
    expect(variantUpstream.headers, isNot(contains('Authorization')));

    final segRes = await (await client.getUrl(segUri)).close();
    expect(segRes.statusCode, 200);
    expect(await utf8.decoder.bind(segRes).join(), 'media-bytes');
  });

  test('P1-3 非 .m3u8 入口收到半截 206 清单拒绝重写，返回 502', () async {
    final service = WebDavService(
      dnsLookup: _public,
      transport: (req) async {
        if (req.method == 'HEAD') return _reply(200);
        return _reply(
          206,
          body: '#EXTM3U\n#EXT',
          headers: const {
            'content-type': 'application/vnd.apple.mpegurl',
            'content-range': 'bytes 0-11/100',
          },
        );
      },
    );
    final target = await service.resolvePlaybackTarget(_nas, _movie);
    final relay = await service.startPlaybackRelay(
      _nas,
      target,
      allowLanProvider: () => false,
    );
    addTearDown(relay.close);

    final client = _NativeIo().createHttpClient(null)
      ..findProxy = (_) => 'DIRECT';
    addTearDown(() => client.close(force: true));

    final req = await client.getUrl(relay.uri);
    req.headers.set('Range', 'bytes=0-11');
    final res = await req.close();
    await res.drain<void>();
    expect(res.statusCode, HttpStatus.badGateway);
  });

  testWidgets('P1-B 双栈 IPv6 黑洞在 3 秒单地址超时后立即切往 IPv4 优先尝试', (tester) async {
    final dialed = <String>[];
    var ipv6Cancelled = false;
    final ipv6Pending = <Completer<Socket>>[];
    final service = WebDavService(
      dnsLookup: (_) async => [
        InternetAddress('2001:db8::1'),
        InternetAddress('2001:db8::2'),
        InternetAddress('93.184.216.34'),
      ],
      httpClientFactory: () => _NativeIo().createHttpClient(null),
      connect: (address, port) async {
        dialed.add('${address.address}:$port');
        if (address.type == InternetAddressType.IPv6) {
          final c = Completer<Socket>();
          ipv6Pending.add(c);
          return ConnectionTask.fromSocket(c.future, () {
            ipv6Cancelled = true;
            if (!c.isCompleted) {
              c.completeError(const SocketException('cancelled'));
            }
          });
        }
        throw const SocketException('ipv4 reached');
      },
    );

    final checked = expectLater(
      service.getText(_nas, '/file'),
      throwsA(isA<WebDavException>()),
    );
    await tester.pump();
    expect(dialed, ['2001:db8::1:80']);
    // 推进 3 秒单地址超时后应取消首条黑洞 IPv6，并按地址族交替优先直奔 IPv4，而非先卡在第二条 IPv6。
    await tester.pump(const Duration(seconds: 3));
    expect(ipv6Cancelled, isTrue);
    expect(dialed, ['2001:db8::1:80', '93.184.216.34:80', '2001:db8::2:80']);
    // 推进剩余时间使末条 IPv6 超时收尾，确认无悬空定时器。
    await tester.pump(const Duration(seconds: 12));
    await checked;
  });

  test('P2-E HTTPS 证书异常返回明确中文证书提示且不被错误归类为普通断网', () async {
    final service = WebDavService(
      dnsLookup: _public,
      transport: (_) async =>
          throw const HandshakeException('CERTIFICATE_VERIFY_FAILED'),
    );
    try {
      await service.testConnection(_nas);
      fail('expected WebDavException');
    } on WebDavException catch (e) {
      expect(e.message, contains('证书'));
      final friendly = FriendlyErrorFormatter.format(e, isWebDav: true);
      expect(friendly, contains('证书'));
      expect(friendly, isNot(contains('网络连接失败')));
    }
  });

  test('P1-C / P1-D 伪装 octet-stream 清单嗅探、无 Range 截断 206 拒收、bytes=0- 未知总长 206 自动回退无 Range', () async {
    final calls = <WebDavTransportRequest>[];
    var mode = 'disguised';
    final service = WebDavService(
      dnsLookup: _public,
      transport: (req) async {
        calls.add(req);
        if (req.method == 'HEAD') return _reply(200);
        if (mode == 'disguised') {
          if (req.uri.path == '/dav/movie.mp4') {
            // 无 .m3u8 且 Content-Type 为 application/octet-stream，分两小块返回 #EXTM3U 检验嗅探与重写。
            return WebDavTransportResponse(
              statusCode: 200,
              headers: const {'content-type': 'application/octet-stream'},
              contentLength: -1,
              bodyStream: Stream.fromIterable([
                utf8.encode('#EXT'),
                utf8.encode('M3U\nhttps://cdn.example.org/ext.ts\nrel.ts\n'),
              ]),
            );
          }
          return _reply(200, body: 'seg-ok');
        }
        if (mode == 'no_range_truncated_206') {
          return _reply(
            206,
            body: '#EXTM3U\nseg0.ts\n',
            headers: const {
              'content-type': 'application/vnd.apple.mpegurl',
              'content-range': 'bytes 0-14/100',
            },
          );
        }
        if (mode == 'star_total_206') {
          if (req.headers.containsKey('Range')) {
            return _reply(
              206,
              body: '#EXTM3U\nseg0.ts\n',
              headers: const {
                'content-type': 'application/vnd.apple.mpegurl',
                'content-range': 'bytes 0-14/*',
              },
            );
          }
          return _reply(
            200,
            body: '#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="g",NAME="内置"\n#EXT-X-STREAM-INF:BANDWIDTH=500000\n\n# comment\nhttps://cdn.example.org/sub?id=1\n',
            headers: const {'content-type': 'application/vnd.apple.mpegurl'},
          );
        }
        return _reply(200, body: 'sub-ok');
      },
    );

    final target = await service.resolvePlaybackTarget(_nas, _movie);
    final relay = await service.startPlaybackRelay(
      _nas,
      target,
      allowLanProvider: () => false,
    );
    addTearDown(relay.close);
    final client = _NativeIo().createHttpClient(null)
      ..findProxy = (_) => 'DIRECT';
    addTearDown(() => client.close(force: true));

    // 1) P1-C：伪装成 octet-stream 的 #EXTM3U 被自动嗅探并重写，跨源不带认证、同源带认证。
    final r1 = await (await client.getUrl(relay.uri)).close();
    expect(r1.statusCode, 200);
    expect(r1.headers.value('content-type'), contains('mpegurl'));
    final m1 = await utf8.decoder.bind(r1).join();
    expect(m1, isNot(contains('cdn.example.org')));
    final urls1 = RegExp(r'http://127\.0\.0\.1:\d+/[^\s]+')
        .allMatches(m1)
        .map((m) => Uri.parse(m[0]!))
        .toList();
    expect(urls1, hasLength(2));
    for (final u in urls1) {
      final s = await (await client.getUrl(u)).close();
      expect(s.statusCode, 200);
      expect(await utf8.decoder.bind(s).join(), 'seg-ok');
    }
    expect(
      calls.where((c) => c.uri.host == 'cdn.example.org').single.headers,
      isNot(contains('Authorization')),
    );
    expect(
      calls.where((c) => c.uri.path == '/dav/rel.ts').single.headers,
      contains('Authorization'),
    );

    // 2) P1-D：无 Range 请求却收到截断 206 必须拒收返回 502 且零重试。
    mode = 'no_range_truncated_206';
    calls.clear();
    final r2 = await (await client.getUrl(relay.uri)).close();
    await r2.drain<void>();
    expect(r2.statusCode, HttpStatus.badGateway);
    expect(calls, hasLength(1));

    // 3) P2-01：带 Range: bytes=0- 收到明确已知总长的半截 206（bytes 0-14/100）必须直接 502，不得回退重试。
    mode = 'no_range_truncated_206';
    calls.clear();
    final q2b = await client.getUrl(relay.uri);
    q2b.headers.set('Range', 'bytes=0-');
    final r2b = await q2b.close();
    await r2b.drain<void>();
    expect(r2b.statusCode, HttpStatus.badGateway);
    expect(calls, hasLength(1));

    // 4) P1-D / P2-01：带 Range: bytes=0- 收到未知总长 bytes 0-14/* 后自动回退一次无 Range 的 GET 并返回 200，且空行/注释后子清单仍带 .m3u8。
    mode = 'star_total_206';
    calls.clear();
    final q3 = await client.getUrl(relay.uri);
    q3.headers.set('Range', 'bytes=0-');
    final r3 = await q3.close();
    expect(r3.statusCode, 200);
    final m3 = await utf8.decoder.bind(r3).join();
    expect(calls, hasLength(2));
    expect(calls[0].headers['Range'], 'bytes=0-');
    expect(calls[1].headers, isNot(contains('Range')));
    final subUrl = Uri.parse(
      RegExp(r'http://127\.0\.0\.1:\d+/[^\s]+').firstMatch(m3)![0]!,
    );
    expect(subUrl.path, endsWith('.m3u8'));
  });

  test('P1-E / P2-02 下游提前断开立即触发上游 onClose 回收且全生命周期仅关闭 1 次', () async {
    final upstreamClosed = Completer<void>();
    var closeCalls = 0;
    final streamCtrl = StreamController<List<int>>();
    addTearDown(() => streamCtrl.close());
    final service = WebDavService(
      dnsLookup: _public,
      transport: (req) async {
        if (req.method == 'HEAD') return _reply(200);
        return WebDavTransportResponse(
          statusCode: 200,
          headers: const {'content-type': 'video/mp4'},
          contentLength: 1024 * 1024,
          bodyStream: streamCtrl.stream,
          onClose: () {
            closeCalls++;
            if (!upstreamClosed.isCompleted) upstreamClosed.complete();
            if (!streamCtrl.isClosed) unawaited(streamCtrl.close());
          },
        );
      },
    );
    final target = await service.resolvePlaybackTarget(_nas, _movie);
    final relay = await service.startPlaybackRelay(
      _nas,
      target,
      allowLanProvider: () => false,
    );
    addTearDown(relay.close);

    final socket = await Socket.connect('127.0.0.1', relay.uri.port);
    socket.write(
      'GET ${relay.uri.path} HTTP/1.1\r\nHost: 127.0.0.1:${relay.uri.port}\r\n\r\n',
    );
    await socket.flush();
    final receivedChunk = Completer<void>();
    final sub = socket.listen((_) {
      if (!receivedChunk.isCompleted) receivedChunk.complete();
    });
    streamCtrl.add(List<int>.filled(1024, 65));
    await receivedChunk.future.timeout(const Duration(seconds: 3));
    await sub.cancel();
    socket.destroy();
    // 模拟上游视频流持续输出后续数据块，在 bufferOutput=false 下应立刻感知本机断开并触发 onClose，
    // 绝不拖满 15 秒超时。
    final feeder = Timer.periodic(const Duration(milliseconds: 20), (_) {
      if (!streamCtrl.isClosed) {
        streamCtrl.add(List<int>.filled(4096, 66));
      }
    });
    addTearDown(feeder.cancel);

    await upstreamClosed.future.timeout(const Duration(seconds: 3));
    feeder.cancel();
    // 确定性等待 _serve 与 _sendWithRedirects finally 全部收尾后，验证 onClose 严格只被调用 1 次。
    await relay.waitUntilIdleForTest().timeout(const Duration(seconds: 3));
    expect(closeCalls, 1);
  });

  test('P2-A / P1-01 第 3 次重连 open() 报错与短暂 playing=true 后报错均交接释放转发器', () async {
    final service = WebDavService(
      dnsLookup: _public,
      transport: (req) async => _reply(200),
    );
    final target = await service.resolvePlaybackTarget(_nas, _movie);
    final relay = await service.startPlaybackRelay(
      _nas,
      target,
      allowLanProvider: () => false,
    );
    addTearDown(relay.close);
    final player = AppPlayerController(
      enableNativePlayer: false,
      hostLookup: _public,
    );
    addTearDown(player.disposeOnce);
    expect(
      await player.openRemoteStream(
        target.uri.toString(),
        allowLan: false,
        webDavRelay: relay,
      ),
      isTrue,
    );
    await player.debugTriggerReconnect('drop-1', onOpen: () async {});
    await player.debugTriggerReconnect('drop-2', onOpen: () async {});
    expect(relay.isClosed, isFalse);

    // 第 3 次重连 open() 进行中收到内核致命错误：不再吞错，finally 立即关闭转发器。
    await player.debugTriggerReconnect(
      'drop-3',
      onOpen: () async {
        player.debugEmitError('tcp reset during attempt 3');
      },
    );
    expect(player.retryCountForTest, 3);
    expect(player.hasPlaybackError, isTrue);
    expect(player.statusText, contains('tcp reset during attempt 3'));
    expect(relay.isClosed, isTrue);

    // P1-01：第 3 次重连期间先 playing=true 再报错，finally 交接给 _pendingPlayingError，随后 playing=false 立刻释放转发器。
    final relay2 = await service.startPlaybackRelay(
      _nas,
      target,
      allowLanProvider: () => false,
    );
    addTearDown(relay2.close);
    expect(
      await player.openRemoteStream(
        target.uri.toString(),
        allowLan: false,
        webDavRelay: relay2,
      ),
      isTrue,
    );
    await player.debugTriggerReconnect('drop-a', onOpen: () async {});
    await player.debugTriggerReconnect('drop-b', onOpen: () async {});
    await player.debugTriggerReconnect(
      'drop-c',
      onOpen: () async {
        player.debugEmitPlaying(true);
        player.debugEmitError('transient error while playing');
      },
    );
    expect(player.isPlaying, isTrue);
    expect(relay2.isClosed, isFalse);
    player.debugEmitPlaying(false);
    await Future<void>.delayed(Duration.zero);
    expect(player.hasPlaybackError, isTrue);
    expect(player.statusText, contains('transient error while playing'));
    expect(relay2.isClosed, isTrue);

    // P1-05：第 3 次重连期间先 playing=true 再由 open() 自身抛异常，finally 同样交接，随后 playing=false 立刻释放转发器。
    final relay3 = await service.startPlaybackRelay(
      _nas,
      target,
      allowLanProvider: () => false,
    );
    addTearDown(relay3.close);
    expect(
      await player.openRemoteStream(
        target.uri.toString(),
        allowLan: false,
        webDavRelay: relay3,
      ),
      isTrue,
    );
    await player.debugTriggerReconnect('drop-x', onOpen: () async {});
    await player.debugTriggerReconnect('drop-y', onOpen: () async {});
    await player.debugTriggerReconnect(
      'drop-z',
      onOpen: () async {
        player.debugEmitPlaying(true);
        throw StateError('attempt 3 open failed');
      },
    );
    expect(player.isPlaying, isTrue);
    expect(relay3.isClosed, isFalse);
    player.debugEmitPlaying(false);
    await Future<void>.delayed(Duration.zero);
    expect(player.hasPlaybackError, isTrue);
    expect(player.statusText, contains('attempt 3 open failed'));
    expect(relay3.isClosed, isTrue);
  });

  testWidgets('P1-02 / P2-B HTTPS 双栈 IPv6 TLS 握手卡死 3 秒后切 IPv4 并销毁迟到 SecureSocket', (tester) async {
    const httpsNas = WebDavConnection(
      id: 'tls',
      name: 'TLS NAS',
      url: 'https://nas.example.org/dav',
      username: 'name',
      password: 'private-password',
    );
    var now = DateTime.utc(2026);
    final dialed = <String>[];
    final tlsHosts = <String>[];
    final ipv6Tcp = _FakeSocket();
    final lateTlsSocket = _FakeSocket();
    final tlsCompleter = Completer<Socket>();
    final service = WebDavService(
      now: () => now,
      dnsLookup: (_) async => [
        InternetAddress('2001:db8::1'),
        InternetAddress('93.184.216.34'),
      ],
      httpClientFactory: () => _NativeIo().createHttpClient(null),
      connect: (address, port) async {
        dialed.add('${address.address}:$port');
        if (address.type == InternetAddressType.IPv6) {
          return ConnectionTask.fromSocket(Future.value(ipv6Tcp), () {});
        }
        throw const SocketException('ipv4 tls fallback reached');
      },
      secureSocket: (socket, host) {
        tlsHosts.add(host);
        return tlsCompleter.future;
      },
    );

    final checked = expectLater(
      service.getText(httpsNas, '/file'),
      throwsA(
        isA<WebDavException>()
            .having((e) => e.message, '切到IPv4', contains('ipv4 tls fallback reached')),
      ),
    );
    await tester.pump();
    expect(dialed, ['2001:db8::1:443']);
    expect(tlsHosts, ['nas.example.org']);
    // TCP 立即成功但 TLS 卡住：3 秒单地址预算到期后应销毁原 TCP、切换到 IPv4，且迟到 SecureSocket 也被销毁。
    now = now.add(const Duration(seconds: 3));
    await tester.pump(const Duration(seconds: 3));
    expect(ipv6Tcp.destroyed, isTrue);
    expect(dialed, ['2001:db8::1:443', '93.184.216.34:443']);
    tlsCompleter.complete(lateTlsSocket);
    await tester.pump();
    expect(lateTlsSocket.destroyed, isTrue);
    await checked;

    // 明确的证书校验失败必须立即终止、销毁底层 TCP 且不得回退尝试下一个候选地址。
    final certDialed = <String>[];
    final certTcp = _FakeSocket();
    final certService = WebDavService(
      dnsLookup: (_) async => [
        InternetAddress('2001:db8::1'),
        InternetAddress('93.184.216.34'),
      ],
      httpClientFactory: () => _NativeIo().createHttpClient(null),
      connect: (address, port) async {
        certDialed.add('${address.address}:$port');
        return ConnectionTask.fromSocket(Future.value(certTcp), () {});
      },
      secureSocket: (socket, host) async =>
          throw const HandshakeException('CERTIFICATE_VERIFY_FAILED'),
    );
    await expectLater(
      certService.getText(httpsNas, '/file'),
      throwsA(
        isA<WebDavException>().having((e) => e.message, '证书失败', contains('证书')),
      ),
    );
    expect(certDialed, ['2001:db8::1:443']);
    expect(certTcp.destroyed, isTrue);

    // R3-P2-01：TCP 恰好在 3 秒截止点完成时，在启动 _secureSocket 前就同步超时切 IPv4，零悬空 TLS 句柄；
    // 且 TLS 握手途中撤销局域网权限后立即销毁 SecureSocket 并阻断请求。
    var clock2 = DateTime.utc(2026);
    var tlsCalled = false;
    final syncBudgetDialed = <String>[];
    final syncTcp = _FakeSocket();
    final syncBudgetService = WebDavService(
      now: () => clock2,
      dnsLookup: (_) async => [
        InternetAddress('2001:db8::1'),
        InternetAddress('93.184.216.34'),
      ],
      httpClientFactory: () => _NativeIo().createHttpClient(null),
      connect: (address, port) async {
        syncBudgetDialed.add('${address.address}:$port');
        if (address.type == InternetAddressType.IPv6) {
          clock2 = clock2.add(const Duration(seconds: 3));
          return ConnectionTask.fromSocket(Future.value(syncTcp), () {});
        }
        throw const SocketException('ipv4 reached after sync budget');
      },
      secureSocket: (socket, host) async {
        tlsCalled = true;
        return _FakeSocket();
      },
    );
    await expectLater(
      syncBudgetService.getText(httpsNas, '/file'),
      throwsA(
        isA<WebDavException>().having(
          (e) => e.message,
          '同步预算切IPv4',
          contains('ipv4 reached after sync budget'),
        ),
      ),
    );
    expect(tlsCalled, isFalse);
    expect(syncTcp.destroyed, isTrue);
    expect(syncBudgetDialed, ['2001:db8::1:443', '93.184.216.34:443']);

    var allowLan = true;
    final revokedSecure = _FakeSocket();
    final lanRevokeService = WebDavService(
      dnsLookup: (_) async => [InternetAddress('192.168.1.10')],
      httpClientFactory: () => _NativeIo().createHttpClient(null),
      connect: (address, port) async =>
          ConnectionTask.fromSocket(Future.value(_FakeSocket()), () {}),
      secureSocket: (socket, host) async {
        allowLan = false;
        return revokedSecure;
      },
    );
    await expectLater(
      lanRevokeService.getText(
        httpsNas,
        '/file',
        allowLan: true,
        allowLanProvider: () => allowLan,
      ),
      throwsA(isA<WebDavException>()),
    );
    expect(revokedSecure.destroyed, isTrue);
  });

  test('P1-E 并发请求超过 16 路上限返回 503，释放后恢复 200', () async {
    final gates = <Completer<void>>[];
    var holdRequests = true;
    final service = WebDavService(
      dnsLookup: _public,
      transport: (req) async {
        if (req.method == 'HEAD') return _reply(200);
        if (holdRequests) {
          final gate = Completer<void>();
          gates.add(gate);
          await gate.future;
        }
        return _reply(200, body: 'ok');
      },
    );
    final target = await service.resolvePlaybackTarget(_nas, _movie);
    final relay = await service.startPlaybackRelay(
      _nas,
      target,
      allowLanProvider: () => false,
    );
    addTearDown(relay.close);

    final client = _NativeIo().createHttpClient(null)
      ..maxConnectionsPerHost = 32
      ..findProxy = (_) => 'DIRECT';
    addTearDown(() => client.close(force: true));

    final inflight = <Future<HttpClientResponse>>[];
    for (var i = 0; i < WebDavPlaybackRelay.maxConcurrentRequests; i++) {
      inflight.add(client.getUrl(relay.uri).then((q) => q.close()));
    }
    while (gates.length < WebDavPlaybackRelay.maxConcurrentRequests) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }

    // 第 17 个并发请求应立即被限流返回 503。
    final overflow = await (await client.getUrl(relay.uri)).close();
    await overflow.drain<void>();
    expect(overflow.statusCode, HttpStatus.serviceUnavailable);

    // 释放所有占槽请求后恢复正常 200。
    holdRequests = false;
    for (final g in gates) {
      g.complete();
    }
    for (final f in inflight) {
      final res = await f;
      expect(res.statusCode, 200);
      await res.drain<void>();
    }
    final recovered = await (await client.getUrl(relay.uri)).close();
    expect(recovered.statusCode, 200);
    expect(await utf8.decoder.bind(recovered).join(), 'ok');
  });
}
