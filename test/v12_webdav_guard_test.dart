import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
}
