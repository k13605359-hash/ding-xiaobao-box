import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ding_xiaobao_box/core/constants/app_meta.dart';
import 'package:ding_xiaobao_box/core/network/cover_image_loader.dart';
import 'package:ding_xiaobao_box/core/network/proxy_config.dart';
import 'package:ding_xiaobao_box/core/network/safe_http_client.dart';
import 'package:ding_xiaobao_box/core/security/security_guard.dart';
import 'package:ding_xiaobao_box/data/models/video_source.dart';
import 'package:ding_xiaobao_box/data/models/vod_models.dart';
import 'package:ding_xiaobao_box/services/vod_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final publicIp = [InternetAddress('93.184.216.34')];

  group('SafeHttpClient · 重定向 SSRF 防护与资源限制', () {
    setUp(() {
      NetworkProxyRuntime.apply(
        const NetworkProxySettings(mode: NetworkProxyMode.off),
      );
    });
    tearDown(() {
      NetworkProxyRuntime.apply(NetworkProxySettings.defaults);
    });

    test('走自定义代理时域名跳过本机 DNS 预检，但回环/内网 IP 字面量仍强制拦截', () async {
      NetworkProxyRuntime.apply(
        const NetworkProxySettings(
          mode: NetworkProxyMode.custom,
          host: '127.0.0.1',
          port: 7890,
        ),
      );
      var dnsCalled = false;
      final client = SafeHttpClient(
        dnsLookup: (_) async {
          dnsCalled = true;
          throw const SocketException('dns unreachable');
        },
        httpClientFactory: () => _FakeHttpClient((_) {
          return _FakeHttpResponse(
            statusCode: 200,
            headers: const {},
            bodyBytes: utf8.encode('{"ok":true}'),
          );
        }),
      );

      final res = await client.getText('https://proxied.example.com/api');
      expect(res.body, '{"ok":true}');
      expect(dnsCalled, isFalse);

      await expectLater(
        () => client.getText('http://127.0.0.1:8080/api', allowLan: true),
        throwsA(isA<SafeHttpException>()),
      );
      await expectLater(
        () => client.getText('http://192.168.1.10/api', allowLan: false),
        throwsA(isA<SafeHttpException>()),
      );
    });

    test('302 重定向到 127.0.0.1 必须被拦截', () async {
      final client = SafeHttpClient(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _FakeHttpClient((uri) {
          return _FakeHttpResponse(
            statusCode: 302,
            headers: {
              HttpHeaders.locationHeader: ['http://127.0.0.1:8080/x'],
            },
          );
        }),
      );

      await expectLater(
        () => client.getText('https://example.com/a', allowLan: true),
        throwsA(isA<SafeHttpException>()),
      );
    });

    test('302 重定向到云元数据地址 169.254.169.254 必须被拦截', () async {
      final client = SafeHttpClient(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _FakeHttpClient((uri) {
          return _FakeHttpResponse(
            statusCode: 302,
            headers: {
              HttpHeaders.locationHeader: [
                'http://169.254.169.254/latest/meta-data',
              ],
            },
          );
        }),
      );

      await expectLater(
        () => client.getText('https://example.com/a', allowLan: true),
        throwsA(isA<SafeHttpException>()),
      );
    });

    test('302 重定向到 192.168.1.1：默认拦截，开启局域网开关后放行', () async {
      SafeHttpClient buildClient() => SafeHttpClient(
            dnsLookup: (_) async => publicIp,
            httpClientFactory: () => _FakeHttpClient((uri) {
              if (uri.host == 'example.com') {
                return _FakeHttpResponse(
                  statusCode: 302,
                  headers: {
                    HttpHeaders.locationHeader: ['http://192.168.1.1/api'],
                  },
                );
              }
              return _FakeHttpResponse(
                statusCode: 200,
                bodyBytes: utf8.encode('{"code":1,"list":[]}'),
              );
            }),
          );

      await expectLater(
        () => buildClient().getText('https://example.com/a', allowLan: false),
        throwsA(isA<SafeHttpException>()),
      );

      final allowed = await buildClient().getText(
        'https://example.com/a',
        allowLan: true,
      );
      expect(allowed.statusCode, 200);
      expect(allowed.body, '{"code":1,"list":[]}');
    });

    test('超过 3 次重定向时拒绝', () async {
      var counter = 0;
      final client = SafeHttpClient(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _FakeHttpClient((uri) {
          counter += 1;
          return _FakeHttpResponse(
            statusCode: 302,
            headers: {
              HttpHeaders.locationHeader: ['https://example.com/hop$counter'],
            },
          );
        }),
      );

      await expectLater(
        () => client.getText('https://example.com/start'),
        throwsA(
          predicate<SafeHttpException>(
            (e) => e.message.contains('重定向次数超过上限'),
          ),
        ),
      );
    });

    test('响应体超过 5 MB 时流式中止并报错', () async {
      final oversized = List<int>.filled(
        SafeHttpClient.maxResponseBytes + 1024,
        0x41,
      );
      final client = SafeHttpClient(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _FakeHttpClient((_) {
          return _FakeHttpResponse(
            statusCode: 200,
            bodyBytes: oversized,
            declareContentLength: false,
          );
        }),
      );

      await expectLater(
        () => client.getText('https://example.com/huge.json'),
        throwsA(
          predicate<SafeHttpException>(
            (e) => e.message.contains('5 MB'),
          ),
        ),
      );
    });

    test('请求超时触发 SafeHttpException', () async {
      final client = SafeHttpClient(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _FakeHttpClient((_) {
          return _FakeHttpResponse(
            statusCode: 200,
            delay: const Duration(milliseconds: 200),
          );
        }),
      );

      await expectLater(
        () => client.getText(
          'https://example.com/slow',
          timeout: const Duration(milliseconds: 40),
        ),
        throwsA(
          predicate<SafeHttpException>((e) => e.message.contains('超时')),
        ),
      );
    });

    test('DNS 解析返回 127.0.0.1 时拦截（防 DNS Rebinding）', () async {
      final client = SafeHttpClient(
        dnsLookup: (_) async => [InternetAddress('127.0.0.1')],
        httpClientFactory: () => throw StateError('不应发起实际网络连接'),
      );

      await expectLater(
        () => client.getText('https://rebind.example.com/api', allowLan: true),
        throwsA(isA<SafeHttpException>()),
      );
    });

    test('宽松解码 UTF-8 BOM 且不死卡 Content-Type: text/html', () async {
      final client = SafeHttpClient(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _FakeHttpClient((_) {
          return _FakeHttpResponse(
            statusCode: 200,
            headers: {
              HttpHeaders.contentTypeHeader: ['text/html; charset=utf-8'],
            },
            bodyBytes: utf8.encode('\uFEFF{"code":"1","list":[]}'),
          );
        }),
      );

      final res = await client.getText('https://example.com/api');
      expect(res.body, '{"code":"1","list":[]}');
    });

    test('HTTP 报错文本中的 token 必须脱敏', () async {
      final client = SafeHttpClient(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _FakeHttpClient((_) {
          return _FakeHttpResponse(statusCode: 500);
        }),
      );

      await expectLater(
        () => client.getText(
          'https://example.com/api?token=SECRET123&ac=list',
        ),
        throwsA(
          predicate<SafeHttpException>(
            (e) =>
                !e.message.contains('SECRET123') &&
                e.message.contains('token=***'),
          ),
        ),
      );
    });
  });

  group('CoverImageLoader · 封面经 SafeHttpClient 安全拉取与 LRU 缓存', () {
    List<int> fakePngBytes(int size, int fillByte) {
      const header = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
      return <int>[
        ...header,
        ...List<int>.filled(size - header.length, fillByte & 0xFF),
      ];
    }

    test('成功拉取合法魔数图片字节并命中 LRU 缓存、超出上限自动淘汰最旧条目', () async {
      var requests = 0;
      final client = SafeHttpClient(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _FakeHttpClient((uri) {
          requests += 1;
          return _FakeHttpResponse(
            statusCode: 200,
            headers: {HttpHeaders.contentTypeHeader: ['image/png']},
            bodyBytes: fakePngBytes(64, uri.path.hashCode),
          );
        }),
      );
      final loader = CoverImageLoader(httpClient: client, maxCacheBytes: 100);

      final first = await loader.load(
        'https://example.com/a.png',
        allowLan: false,
      );
      final cached = await loader.load(
        'https://example.com/a.png',
        allowLan: false,
      );
      expect(first, isNotNull);
      expect(cached, isNotNull);
      expect(requests, 1);

      await loader.load('https://example.com/b.png', allowLan: false);
      expect(loader.cachedCount, 1);
      expect(loader.peek('https://example.com/a.png', allowLan: false), isNull);
      expect(
        loader.peek('https://example.com/b.png', allowLan: false),
        isNotNull,
      );
    });

    test('伪装 image/png 但魔数非法（如 EXE/随机二进制）被拦截，合法 JPEG/WEBP/GIF/BMP 放行', () async {
      final client = SafeHttpClient(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _FakeHttpClient((uri) {
          if (uri.path == '/fake.png') {
            return _FakeHttpResponse(
              statusCode: 200,
              headers: {HttpHeaders.contentTypeHeader: ['image/png']},
              bodyBytes: const <int>[0x4D, 0x5A, 0x90, 0x00, 0x03, 0x00, 0x00, 0x00],
            );
          }
          return _FakeHttpResponse(
            statusCode: 200,
            headers: {HttpHeaders.contentTypeHeader: ['image/jpeg']},
            bodyBytes: const <int>[0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46],
          );
        }),
      );
      final loader = CoverImageLoader(httpClient: client);

      expect(
        await loader.load('https://example.com/fake.png', allowLan: false),
        isNull,
      );
      expect(loader.cachedCount, 0);

      expect(
        await loader.load('https://example.com/real.jpg', allowLan: false),
        isNotNull,
      );
      expect(loader.cachedCount, 1);
    });

    test('失败负缓存 90 秒内免重复请求，超过 90 秒 TTL 后自动允许重试恢复', () async {
      var now = DateTime.utc(2026, 12, 24, 12, 0, 0);
      var attempts = 0;
      var shouldFail = true;

      final client = SafeHttpClient(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _FakeHttpClient((_) {
          attempts += 1;
          if (shouldFail) {
            return _FakeHttpResponse(statusCode: 503);
          }
          return _FakeHttpResponse(
            statusCode: 200,
            headers: {HttpHeaders.contentTypeHeader: ['image/png']},
            bodyBytes: fakePngBytes(48, 0x77),
          );
        }),
      );
      final loader = CoverImageLoader(
        httpClient: client,
        clock: () => now,
      );

      expect(
        await loader.load('https://example.com/retry.png', allowLan: false),
        isNull,
      );
      expect(attempts, 1);
      expect(
        loader.hasFailed('https://example.com/retry.png', allowLan: false),
        isTrue,
      );

      // 30 秒后仍在 90s TTL 内，直接短路返回 null 不发起网络请求。
      shouldFail = false;
      now = now.add(const Duration(seconds: 30));
      expect(
        await loader.load('https://example.com/retry.png', allowLan: false),
        isNull,
      );
      expect(attempts, 1);

      // 推进至 91 秒后负缓存过期，自动重拉并成功缓存。
      now = now.add(const Duration(seconds: 61));
      final recovered = await loader.load(
        'https://example.com/retry.png',
        allowLan: false,
      );
      expect(recovered, isNotNull);
      expect(attempts, 2);
      expect(
        loader.hasFailed('https://example.com/retry.png', allowLan: false),
        isFalse,
      );
    });

    test('封面 302 跳转内网、返回 text/html 或超 3 MB 均被安全拦截返回 null', () async {
      final client = SafeHttpClient(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _FakeHttpClient((uri) {
          if (uri.path == '/ssrf') {
            return _FakeHttpResponse(
              statusCode: 302,
              headers: {
                HttpHeaders.locationHeader: ['http://127.0.0.1/secret.png'],
              },
            );
          }
          if (uri.path == '/html') {
            return _FakeHttpResponse(
              statusCode: 200,
              headers: {HttpHeaders.contentTypeHeader: ['text/html']},
              bodyBytes: utf8.encode('<html>not an image</html>'),
            );
          }
          return _FakeHttpResponse(
            statusCode: 200,
            headers: {HttpHeaders.contentTypeHeader: ['image/jpeg']},
            bodyBytes: List<int>.filled(
              CoverImageLoader.maxCoverBytes + 100,
              0xFF,
            ),
            declareContentLength: false,
          );
        }),
      );
      final loader = CoverImageLoader(httpClient: client);

      expect(
        await loader.load('https://example.com/ssrf', allowLan: true),
        isNull,
      );
      expect(
        await loader.load('https://example.com/html', allowLan: false),
        isNull,
      );
      expect(
        await loader.load('https://example.com/huge', allowLan: false),
        isNull,
      );
    });
  });

  group('v1.1 兼容加固 · 浏览器 UA 与 VodService 详情降级/隔离探活', () {
    test('SafeHttpClient 默认携带标准浏览器 User-Agent', () async {
      String? seenUa;
      final client = SafeHttpClient(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _FakeHttpClient((_) {
          return _FakeHttpResponse(
            statusCode: 200,
            bodyBytes: utf8.encode('{"code":1,"list":[]}'),
          );
        }, onRequestHeaders: (h) {
          seenUa = h.value(HttpHeaders.userAgentHeader);
        }),
      );
      await client.getText('https://example.com/api');
      expect(seenUa, AppMeta.defaultBrowserUserAgent);
    });

    test('VodService.fetchDetail 在 ac=detail 失败时自动降级 ac=videolist，且不返回错片', () async {
      final client = SafeHttpClient(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _FakeHttpClient((uri) {
          final ac = uri.queryParameters['ac'];
          if (ac == 'detail') {
            // 模拟返回错误影片 ID（9999 而非请求的 1001）。
            return _FakeHttpResponse(
              statusCode: 200,
              bodyBytes: utf8.encode(
                '{"code":1,"list":[{"vod_id":"9999","vod_name":"错片","vod_play_from":"l1","vod_play_url":"正片\$https://example.com/wrong.m3u8"}]}',
              ),
            );
          }
          // 降级 ac=videolist 返回正确影片。
          return _FakeHttpResponse(
            statusCode: 200,
            bodyBytes: utf8.encode(
              '{"code":1,"list":[{"vod_id":"1001","vod_name":"正确影片","vod_pic":"/img/1001.jpg","vod_play_from":"l1","vod_play_url":"第1集\$https://example.com/ok.m3u8"}]}',
            ),
          );
        }),
      );
      final service = VodService(httpClient: client);
      final source = VideoSource(
        id: 's1',
        name: '兼容测试站',
        url: 'https://api.example.com/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 27),
      );

      final detail = await service.fetchDetail(
        source,
        const VodSummary(id: '1001', name: '正确影片', typeId: '1'),
        allowLan: false,
      );
      expect(detail.id, '1001');
      expect(detail.name, '正确影片');
      expect(detail.pic, 'https://api.example.com/img/1001.jpg');
      expect(detail.playSources.single.episodes.single.url,
          'https://example.com/ok.m3u8');

      // 独立探活测速不报错且返回毫秒延迟。
      final probe = await service.probeSourceLatency(
        source.url,
        allowLan: false,
      );
      expect(probe.ok, isTrue);
      expect(probe.latencyMs, isNotNull);
    });

    test('fetchDetail 在 ac=detail 仅有简介无直链时降级 videolist，且改源 URL 后隔离缓存',
        () async {
      final client = SafeHttpClient(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _FakeHttpClient((uri) {
          final ac = uri.queryParameters['ac'];
          if (uri.host == 'old.example.com') {
            return _FakeHttpResponse(
              statusCode: 200,
              bodyBytes: utf8.encode(
                '{"code":1,"list":[{"vod_id":"1001","vod_name":"旧站片","vod_play_from":"l1","vod_play_url":"正片\$https://old.example.com/1.m3u8"}]}',
              ),
            );
          }
          if (ac == 'detail') {
            return _FakeHttpResponse(
              statusCode: 200,
              bodyBytes: utf8.encode(
                '{"code":1,"list":[{"vod_id":"1001","vod_name":"新站片","vod_content":"只有简介没有播放串"}]}',
              ),
            );
          }
          return _FakeHttpResponse(
            statusCode: 200,
            bodyBytes: utf8.encode(
              '{"code":1,"list":[{"vod_id":"1001","vod_name":"新站片","vod_play_from":"l1","vod_play_url":"正片\$https://new.example.com/1.m3u8"}]}',
            ),
          );
        }),
      );
      final service = VodService(httpClient: client);
      final oldSource = VideoSource(
        id: 'same_id',
        name: '同ID源',
        url: 'https://old.example.com/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 27),
      );
      final newSource = oldSource.copyWith(
        url: 'https://new.example.com/api.php/provide/vod',
      );

      final oldDetail = await service.fetchDetail(
        oldSource,
        const VodSummary(id: '1001', name: '旧站片', typeId: '1'),
        allowLan: false,
      );
      expect(oldDetail.playSources.single.episodes.single.url,
          'https://old.example.com/1.m3u8');

      final newDetail = await service.fetchDetail(
        newSource,
        const VodSummary(id: '1001', name: '新站片', typeId: '1'),
        allowLan: false,
      );
      expect(newDetail.playSources.single.episodes.single.url,
          'https://new.example.com/1.m3u8');
    });

    test('P0-B: 302 重定向中途撤销局域网权限，下一跳内网立即拦截', () async {
      var liveAllowLan = true;
      var lanReached = false;
      final client = SafeHttpClient(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _FakeHttpClient((uri) {
          if (uri.host == 'pub.example.com') {
            liveAllowLan = false; // 模拟用户在首跳返回期间去设置页关了局域网开关
            return _FakeHttpResponse(
              statusCode: 302,
              headers: {
                HttpHeaders.locationHeader: ['http://192.168.1.10/secret.json'],
              },
            );
          }
          lanReached = true;
          return _FakeHttpResponse(statusCode: 200, bodyBytes: utf8.encode('{}'));
        }),
      );

      await expectLater(
        client.getText(
          'https://pub.example.com/start',
          allowLan: true,
          allowLanProvider: () => liveAllowLan,
        ),
        throwsA(
          isA<SafeHttpException>().having(
            (e) => e.blockReason,
            'blockReason',
            SecurityBlockReason.lanAddressBlocked,
          ),
        ),
      );
      expect(lanReached, isFalse);
    });

    test('P0-B: VodService.search 降级备用请求前撤销局域网权限立即拦截', () async {
      var liveAllowLan = true;
      var fallbackCalled = false;
      final client = SafeHttpClient(
        dnsLookup: (_) async => [InternetAddress('192.168.1.20')],
        httpClientFactory: () => _FakeHttpClient((uri) {
          if (uri.queryParameters['ac'] == 'videolist') {
            liveAllowLan = false;
            return _FakeHttpResponse(
              statusCode: 200,
              bodyBytes: utf8.encode('not-valid-json'),
            );
          }
          fallbackCalled = true;
          return _FakeHttpResponse(
            statusCode: 200,
            bodyBytes: utf8.encode('{"code":1,"list":[]}'),
          );
        }),
      );
      final service = VodService(httpClient: client);
      final lanSource = VideoSource(
        id: 'lan1',
        name: '内网源',
        url: 'http://192.168.1.20/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 29),
      );

      await expectLater(
        service.search(
          lanSource,
          '三体',
          allowLan: true,
          allowLanProvider: () => liveAllowLan,
        ),
        throwsA(
          isA<SafeHttpException>().having(
            (e) => e.blockReason,
            'blockReason',
            SecurityBlockReason.lanAddressBlocked,
          ),
        ),
      );
      expect(fallbackCalled, isFalse);
    });

    test('P0-A: HttpClient.findProxy 写入异常时 Fail-Closed 立即中止且绝不调用 getUrl', () async {
      NetworkProxyRuntime.apply(
        const NetworkProxySettings(
          mode: NetworkProxyMode.custom,
          host: '127.0.0.1',
          port: 7890,
        ),
      );
      var getUrlCalled = false;
      final client = SafeHttpClient(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _ThrowingProxyHttpClient(() {
          getUrlCalled = true;
        }),
      );

      await expectLater(
        client.getText('https://pub.example.com/api', allowLan: false),
        throwsA(isA<SafeHttpException>()),
      );
      expect(getUrlCalled, isFalse);
    });

    test('P0-B: VodService.testSource / probeSourceLatency 与 CoverImageLoader 中途撤权均立即拦截内网重定向',
        () async {
      // 1) testSource 中途撤权
      var liveAllowLan1 = true;
      var lanHit1 = false;
      final client1 = SafeHttpClient(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _FakeHttpClient((uri) {
          if (uri.host == 'pub.example.com') {
            liveAllowLan1 = false;
            return _FakeHttpResponse(
              statusCode: 302,
              headers: {
                HttpHeaders.locationHeader: ['http://192.168.1.30/api.json'],
              },
            );
          }
          lanHit1 = true;
          return _FakeHttpResponse(statusCode: 200, bodyBytes: utf8.encode('{}'));
        }),
      );
      final vod1 = VodService(httpClient: client1);
      final pubSource = VideoSource(
        id: 'pub1',
        name: '公网源',
        url: 'https://pub.example.com/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 29),
      );
      await expectLater(
        vod1.testSource(
          pubSource,
          allowLan: true,
          allowLanProvider: () => liveAllowLan1,
        ),
        throwsA(
          isA<SafeHttpException>().having(
            (e) => e.blockReason,
            'blockReason',
            SecurityBlockReason.lanAddressBlocked,
          ),
        ),
      );
      expect(lanHit1, isFalse);

      // 2) probeSourceLatency 中途撤权
      var liveAllowLan2 = true;
      var lanHit2 = false;
      final client2 = SafeHttpClient(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _FakeHttpClient((uri) {
          if (uri.host == 'pub.example.com') {
            liveAllowLan2 = false;
            return _FakeHttpResponse(
              statusCode: 302,
              headers: {
                HttpHeaders.locationHeader: ['http://192.168.1.31/api.json'],
              },
            );
          }
          lanHit2 = true;
          return _FakeHttpResponse(statusCode: 200, bodyBytes: utf8.encode('{}'));
        }),
      );
      final vod2 = VodService(httpClient: client2);
      final probeRes = await vod2.probeSourceLatency(
        'https://pub.example.com/api.php/provide/vod',
        allowLan: true,
        allowLanProvider: () => liveAllowLan2,
      );
      expect(probeRes.ok, isFalse);
      expect(lanHit2, isFalse);

      // 3) CoverImageLoader 中途撤权
      var liveAllowLan3 = true;
      var lanHit3 = false;
      final client3 = SafeHttpClient(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _FakeHttpClient((uri) {
          if (uri.host == 'img.example.com') {
            liveAllowLan3 = false;
            return _FakeHttpResponse(
              statusCode: 302,
              headers: {
                HttpHeaders.locationHeader: ['http://192.168.1.32/pic.png'],
              },
            );
          }
          lanHit3 = true;
          return _FakeHttpResponse(
            statusCode: 200,
            headers: {
              HttpHeaders.contentTypeHeader: ['image/png'],
            },
            bodyBytes: const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
          );
        }),
      );
      final coverLoader = CoverImageLoader(httpClient: client3);
      final coverBytes = await coverLoader.load(
        'https://img.example.com/cover.png',
        allowLan: true,
        allowLanProvider: () => liveAllowLan3,
      );
      expect(coverBytes, isNull);
      expect(lanHit3, isFalse);
    });
  });
}

class _FakeHttpClient implements HttpClient {
  _FakeHttpClient(this._handler, {this.onRequestHeaders});

  final _FakeHttpResponse Function(Uri uri) _handler;
  final void Function(HttpHeaders headers)? onRequestHeaders;

  @override
  Duration? connectionTimeout;

  @override
  set findProxy(String Function(Uri url)? f) {}

  @override
  Future<HttpClientRequest> getUrl(Uri url) async =>
      _FakeHttpRequest(url, _handler(url), onRequestHeaders: onRequestHeaders);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ThrowingProxyHttpClient implements HttpClient {
  _ThrowingProxyHttpClient(this.onGetUrl);

  final void Function() onGetUrl;

  @override
  Duration? connectionTimeout;

  @override
  set findProxy(String Function(Uri url)? f) {
    throw StateError('mock findProxy failure');
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    onGetUrl();
    throw StateError('must not reach getUrl');
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpRequest implements HttpClientRequest {
  _FakeHttpRequest(this.uri, this._response, {this.onRequestHeaders});

  @override
  final Uri uri;
  final _FakeHttpResponse _response;
  final void Function(HttpHeaders headers)? onRequestHeaders;

  @override
  bool followRedirects = true;

  @override
  final HttpHeaders headers = _FakeHttpHeaders();

  @override
  Future<HttpClientResponse> close() async {
    onRequestHeaders?.call(headers);
    if (_response.delay != null) {
      await Future<void>.delayed(_response.delay!);
    }
    return _response;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _FakeHttpResponse({
    required this.statusCode,
    Map<String, List<String>> headers = const {},
    List<int> bodyBytes = const [],
    bool declareContentLength = true,
    this.delay,
  })  : _headers = _FakeHttpHeaders(headers),
        _bodyBytes = bodyBytes,
        _contentLength = declareContentLength ? bodyBytes.length : -1;

  @override
  final int statusCode;
  final _FakeHttpHeaders _headers;
  final List<int> _bodyBytes;
  final int _contentLength;
  final Duration? delay;

  @override
  HttpHeaders get headers => _headers;

  @override
  int get contentLength => _contentLength;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    if (_bodyBytes.isEmpty) {
      return const Stream<List<int>>.empty().listen(
        onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      );
    }
    return Stream<List<int>>.fromIterable([_bodyBytes]).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  Future<E> drain<E>([E? futureValue]) async => futureValue as E;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpHeaders implements HttpHeaders {
  _FakeHttpHeaders([Map<String, List<String>> initial = const {}]) {
    initial.forEach((key, values) {
      _map[key.toLowerCase()] = List<String>.from(values);
    });
  }

  final Map<String, List<String>> _map = {};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _map[name.toLowerCase()] = [value.toString()];
  }

  @override
  String? value(String name) {
    final values = _map[name.toLowerCase()];
    if (values == null || values.isEmpty) return null;
    return values.first;
  }

  @override
  void forEach(void Function(String name, List<String> values) action) {
    _map.forEach(action);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
