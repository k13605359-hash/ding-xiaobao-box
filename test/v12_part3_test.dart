import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ding_xiaobao_box/core/network/friendly_error.dart';
import 'package:ding_xiaobao_box/core/security/log_sanitizer.dart';
import 'package:ding_xiaobao_box/core/security/security_guard.dart';
import 'package:ding_xiaobao_box/data/models/library_models.dart';
import 'package:ding_xiaobao_box/data/models/video_source.dart';
import 'package:ding_xiaobao_box/data/models/webdav_models.dart';
import 'package:ding_xiaobao_box/data/repositories/library_repository.dart';
import 'package:ding_xiaobao_box/data/repositories/source_repository.dart';
import 'package:ding_xiaobao_box/data/repositories/webdav_repository.dart';
import 'package:ding_xiaobao_box/services/app_player_controller.dart';
import 'package:ding_xiaobao_box/services/backup_service.dart';
import 'package:ding_xiaobao_box/services/settings_service.dart';
import 'package:ding_xiaobao_box/services/webdav_service.dart';
import 'package:ding_xiaobao_box/ui/pages/webdav_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<List<InternetAddress>> _fakePublicDns(String host) async {
  return <InternetAddress>[InternetAddress('93.184.216.34')];
}

WebDavTransportResponse _textResponse(
  int statusCode,
  String body, {
  Map<String, String> headers = const {},
}) {
  final bytes = Uint8List.fromList(utf8.encode(body));
  return WebDavTransportResponse(
    statusCode: statusCode,
    headers: headers,
    bodyStream: Stream<List<int>>.value(bytes),
    contentLength: bytes.length,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('项 11 · WebDAV 多命名空间 207 XML 解析与中文/+ 路径编码', () {
    test('兼容 D:/d:/无前缀/x1:、跳过 404 propstat、保留 + 号且准确过滤自身目录', () {
      const xml = '''<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:" xmlns:x1="DAV:">
  <d:response>
    <d:href>/dav/Movies/%E4%B8%AD%E6%96%87+4K%E7%94%B5%E5%BD%B1.mp4</d:href>
    <d:propstat>
      <d:prop>
        <d:displayname>fallback.mp4</d:displayname>
        <d:getcontentlength>1073741824</d:getcontentlength>
        <d:resourcetype/>
      </d:prop>
      <d:status>HTTP/1.1 200 OK</d:status>
    </d:propstat>
    <d:propstat>
      <d:prop><d:getetag/></d:prop>
      <d:status>HTTP/1.1 404 Not Found</d:status>
    </d:propstat>
  </d:response>
  <response xmlns="DAV:">
    <href>/dav/Movies</href>
    <propstat>
      <prop>
        <resourcetype><collection/></resourcetype>
      </prop>
      <status>HTTP/1.1 200 OK</status>
    </propstat>
  </response>
  <x1:response>
    <x1:href>/dav/Movies/%E5%8A%A8%E6%BC%AB%20&amp;%20%E5%89%A7%E9%9B%86/</x1:href>
    <x1:propstat>
      <x1:prop><x1:getcontentlength/></x1:prop>
      <x1:status>HTTP/1.1 404 Not Found</x1:status>
    </x1:propstat>
    <x1:propstat>
      <x1:prop>
        <x1:resourcetype><x1:collection></x1:collection></x1:resourcetype>
      </x1:prop>
      <x1:status>HTTP/1.1 200 OK</x1:status>
    </x1:propstat>
  </x1:response>
  <D:response>
    <D:href>/dav/Movies/A%2BB%20%26%20C.mkv</D:href>
    <D:propstat>
      <D:prop>
        <D:getcontentlength>2048</D:getcontentlength>
        <D:resourcetype/>
      </D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
</D:multistatus>''';

      final entries = WebDavService.parseMultiStatusXml(
        xml,
        baseUri: Uri.parse('https://nas.example.com/dav'),
        requestedLogicalPath: '/Movies/',
      );

      // 当前目录 /Movies 在第 2 条，应被精准过滤而非盲删第 1 条
      expect(entries.length, 3);
      expect(entries.first.isDirectory, isTrue);
      expect(entries.first.path, '/Movies/动漫 & 剧集/');

      final mp4 = entries.firstWhere((e) => e.name.endsWith('.mp4'));
      expect(mp4.name, '中文+4K电影.mp4');
      expect(mp4.path, '/Movies/中文+4K电影.mp4');
      expect(mp4.isVideoFile, isTrue);
      expect(mp4.size, 1073741824);

      final mkv = entries.firstWhere((e) => e.name.endsWith('.mkv'));
      expect(mkv.name, 'A+B & C.mkv');
      expect(mkv.isVideoFile, isTrue);
    });
  });

  group('项 11 & 铁律 B · 跨源 3xx 剥离 Authorization 与 PUT/MKCOL 拒跟', () {
    const conn = WebDavConnection(
      id: 'c1',
      name: '测试网盘',
      url: 'https://nas.example.com/dav',
      username: 'alice',
      password: 'SuperSecretPassword!99',
    );

    test('不同 host / 不同 port / https→http 降级均永久剥离 Authorization 与 Cookie', () async {
      final cases = <String>[
        'https://cdn.thirdparty.com/sync.json',
        'https://nas.example.com:8443/sync.json',
        'http://nas.example.com/dav/sync.json',
      ];

      for (final redirectTarget in cases) {
        final observedHeaders = <Map<String, String>>[];
        final service = WebDavService(
          dnsLookup: _fakePublicDns,
          transport: (req) async {
            observedHeaders.add(req.headers);
            if (observedHeaders.length == 1) {
              return _textResponse(
                302,
                '',
                headers: {'location': redirectTarget},
              );
            }
            return _textResponse(200, '{"ok":true}');
          },
        );

        final body = await service.getText(conn, '/sync.json');
        expect(body, '{"ok":true}');
        expect(observedHeaders.length, 2);
        expect(observedHeaders[0]['Authorization'], startsWith('Basic '));
        expect(
          observedHeaders[1].keys.map((k) => k.toLowerCase()),
          isNot(contains('authorization')),
          reason: '跨源重定向至 $redirectTarget 时必须剥离 Authorization',
        );
        expect(
          observedHeaders[1].keys.map((k) => k.toLowerCase()),
          isNot(contains('cookie')),
        );
      }
    });

    test('PUT 与 MKCOL 遇跨源 3xx 直接拒绝跟随', () async {
      final service = WebDavService(
        dnsLookup: _fakePublicDns,
        transport: (req) async {
          return _textResponse(
            307,
            '',
            headers: {'location': 'https://evil.example.org/upload'},
          );
        },
      );

      await expectLater(
        () => service.putText(conn, '/ding_xiaobao_sync.json', '{}'),
        throwsA(isA<WebDavException>()),
      );
      await expectLater(
        () => service.ensureDirectory(conn, '/backup'),
        throwsA(isA<WebDavException>()),
      );
    });
  });

  group('项 11 · MKCOL 兼容、5MB 上限、局域网人话排障与零密码泄漏', () {
    const conn = WebDavConnection(
      id: 'c2',
      name: 'NAS',
      url: 'https://nas.example.com/dav',
      username: 'admin',
      password: 'MyNasPassword#2026',
    );

    test('MKCOL 不带 body，遇 405/409 后 PROPFIND Depth:0 确认已存在视为成功', () async {
      final calls = <String>[];
      final service = WebDavService(
        dnsLookup: _fakePublicDns,
        transport: (req) async {
          calls.add('${req.method}:${req.uri.path}');
          if (req.method == 'MKCOL') {
            expect(req.bodyBytes, isNull);
            return _textResponse(
              req.uri.path.endsWith('/a/') ? 405 : 409,
              '',
            );
          }
          if (req.method == 'PROPFIND' && req.headers['Depth'] == '0') {
            return _textResponse(207, '<multistatus/>');
          }
          return _textResponse(500, '');
        },
      );

      await service.ensureDirectory(conn, '/a/b');
      expect(calls, [
        'MKCOL:/dav/a/',
        'PROPFIND:/dav/a/',
        'MKCOL:/dav/a/b/',
        'PROPFIND:/dav/a/b/',
      ]);
    });

    test('5 MB 响应体上限：contentLength 快拒与流式 chunk 超限均立刻中止防 OOM', () async {
      final fastRejectSvc = WebDavService(
        dnsLookup: _fakePublicDns,
        transport: (_) async => WebDavTransportResponse(
          statusCode: 200,
          headers: const {},
          bodyStream: const Stream<List<int>>.empty(),
          contentLength: WebDavService.maxResponseBytes + 1,
        ),
      );
      await expectLater(
        () => fastRejectSvc.getText(conn, '/huge.xml'),
        throwsA(
          isA<WebDavException>().having(
            (e) => e.message,
            'message',
            contains('5 MB'),
          ),
        ),
      );

      var chunksEmitted = 0;
      final chunkedSvc = WebDavService(
        dnsLookup: _fakePublicDns,
        transport: (_) async => WebDavTransportResponse(
          statusCode: 200,
          headers: const {},
          contentLength: -1,
          bodyStream: Stream<List<int>>.periodic(
            const Duration(milliseconds: 1),
            (_) {
              chunksEmitted += 1;
              return Uint8List(1024 * 1024);
            },
          ).take(10),
        ),
      );
      await expectLater(
        () => chunkedSvc.getText(conn, '/chunked.xml'),
        throwsA(
          isA<WebDavException>().having(
            (e) => e.message,
            'message',
            contains('5 MB'),
          ),
        ),
      );
      expect(chunksEmitted, lessThanOrEqualTo(6));
    });

    test('allowLanProvider == false 拦内网 NAS 并输出大白话提示且零密码泄漏', () async {
      const lanConn = WebDavConnection(
        id: 'lan1',
        name: '家里 NAS',
        url: 'http://admin:HomeSecret888@192.168.1.10:5244/dav',
        username: 'admin',
        password: 'HomeSecret888',
      );
      final service = WebDavService(
        transport: (_) async => _textResponse(207, '<multistatus/>'),
      );

      Object? caught;
      try {
        await service.listDirectory(
          lanConn,
          '/',
          allowLan: false,
          allowLanProvider: () => false,
        );
      } catch (e) {
        caught = e;
      }

      expect(caught, isA<WebDavException>());
      final ex = caught as WebDavException;
      expect(ex.blockReason, SecurityBlockReason.lanAddressBlocked);
      final friendly = FriendlyErrorFormatter.format(ex, isWebDav: true);
      expect(friendly, contains('局域网'));
      expect(friendly, contains('允许局域网源'));
      expect(friendly, isNot(contains('HomeSecret888')));
      expect(ex.message, isNot(contains('HomeSecret888')));

      final sanitized = LogSanitizer.sanitize(
        'Authorization: Basic YWRtaW46SG9tZVNlY3JldDg4OA== password=HomeSecret888',
      );
      expect(sanitized, isNot(contains('YWRtaW46SG9tZVNlY3JldDg4OA==')));
      expect(sanitized, isNot(contains('HomeSecret888')));
      // 确保行内密钥脱敏不会吞掉 URL 后续正常查询参数
      expect(
        LogSanitizer.sanitize('https://example.com/api?token=secret99&ac=list'),
        'https://example.com/api?token=***&ac=list',
      );
    });

    test('testConnection 401 WWW-Authenticate: Digest 明确提示仅支持 Basic Auth', () async {
      final service = WebDavService(
        dnsLookup: _fakePublicDns,
        transport: (_) async => _textResponse(
          401,
          '',
          headers: {'www-authenticate': 'Digest realm="WebDAV", nonce="abc"'},
        ),
      );

      Object? caught;
      try {
        await service.testConnection(conn);
      } catch (e) {
        caught = e;
      }

      expect(caught, isA<WebDavException>());
      final ex = caught as WebDavException;
      expect(ex.requiresDigestAuth, isTrue);
      final friendly = FriendlyErrorFormatter.format(ex, isWebDav: true);
      expect(friendly, contains('Basic Auth'));
      expect(friendly, isNot(contains('MyNasPassword#2026')));
    });
  });

  group('项 11 · resolvePlaybackTarget 跨源剥离与同源保留', () {
    const conn = WebDavConnection(
      id: 'p1',
      name: 'Alist',
      url: 'https://alist.example.com/dav',
      username: 'bob',
      password: 'AlistPassword42',
    );
    const videoEntry = WebDavEntry(
      path: '/Movies/ep1.mp4',
      name: 'ep1.mp4',
      isDirectory: false,
      rawHref: '/dav/Movies/ep1.mp4',
    );

    test('Alist 302 跳转第三方签名 CDN 时剥离 Authorization', () async {
      final service = WebDavService(
        dnsLookup: _fakePublicDns,
        transport: (req) async {
          if (req.uri.host == 'alist.example.com') {
            return _textResponse(
              302,
              '',
              headers: {
                'location': 'https://oss-cdn.example.net/signed/ep1.mp4?sign=ok',
              },
            );
          }
          expect(
            req.headers.keys.map((k) => k.toLowerCase()),
            isNot(contains('authorization')),
          );
          return _textResponse(200, '');
        },
      );

      final target = await service.resolvePlaybackTarget(conn, videoEntry);
      expect(target.redirectedCrossOrigin, isTrue);
      expect(target.uri.host, 'oss-cdn.example.net');
      expect(target.httpHeaders, isEmpty);
    });

    test('同源播放（含 HEAD 405 自动降级 GET Range:0-0）保留 Authorization', () async {
      final methods = <String>[];
      final service = WebDavService(
        dnsLookup: _fakePublicDns,
        transport: (req) async {
          methods.add(req.method);
          if (req.method == 'HEAD') {
            return _textResponse(405, '');
          }
          expect(req.headers['Range'], 'bytes=0-0');
          return _textResponse(206, 'x');
        },
      );

      final target = await service.resolvePlaybackTarget(conn, videoEntry);
      expect(methods, ['HEAD', 'GET']);
      expect(target.redirectedCrossOrigin, isFalse);
      expect(target.httpHeaders['Authorization'], startsWith('Basic '));
    });
  });

  group('项 11 & 铁律 C · 双端智能合并、即时刷新内存仓库与零密码/零本地路径隔离', () {
    test('uploadSync 与 BackupService 零密码零本地路径，downloadAndMergeSync 保留更新记录', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});

      final webDavRepo = WebDavRepository();
      await webDavRepo.load();
      const conn = WebDavConnection(
        id: 'sync1',
        name: '同步盘',
        url: 'https://dav.example.com/dav',
        username: 'syncuser',
        password: 'TopSecretWebDavPass!77',
      );
      await webDavRepo.saveConnection(conn);

      // 设备 A 数据
      final srcA = SourceRepository();
      final favA = FavoritesRepository();
      final histA = WatchHistoryRepository();
      final followA = FollowRepository();
      final settingsA = AppSettingsController();
      await Future.wait([
        srcA.load(),
        favA.load(),
        histA.load(),
        followA.load(),
        settingsA.load(),
      ]);

      await srcA.addSource(
        VideoSource(
          id: 's1',
          name: '标准源A',
          type: VideoSourceType.standardJson,
          url: 'https://api.example.com/api.php/provide/vod',
          createdAt: DateTime(2026, 12, 1),
        ),
      );
      await histA.upsert(
        WatchHistoryEntry(
          sourceId: 's1',
          sourceName: '标准源A',
          vodId: '101',
          vodName: '剧集A',
          lineIndex: 0,
          episodeIndex: 4,
          episodeTitle: '第5集',
          positionMs: 120000,
          durationMs: 2400000,
          updatedAt: DateTime(2026, 12, 30, 12, 0),
        ),
      );
      // 本地视频记录绝不可进入同步/备份
      await histA.upsert(
        WatchHistoryEntry(
          sourceId: 'local_media',
          sourceName: '本地视频',
          vodId: r'D:\Private\secret_local.mp4',
          vodName: '本地私密片',
          lineIndex: 0,
          episodeIndex: 0,
          episodeTitle: 'secret_local.mp4',
          positionMs: 1000,
          durationMs: 2000,
          updatedAt: DateTime(2026, 12, 30, 13, 0),
        ),
      );
      await favA.upsert(
        FavoriteEntry(
          sourceId: 's1',
          sourceName: '标准源A',
          vodId: '202',
          vodName: '收藏新标题',
          addedAt: DateTime(2026, 12, 30, 14, 0),
        ),
      );

      final backupA = BackupService(
        sourceRepository: srcA,
        favorites: favA,
        history: histA,
        settings: settingsA,
        follows: followA,
      );

      // 校验 BackupService 自身导出也不含 WebDAV 密码与本地路径
      final rawBackupJson = backupA.exportJson();
      expect(rawBackupJson, isNot(contains('TopSecretWebDavPass!77')));
      expect(rawBackupJson, isNot(contains('secret_local.mp4')));

      String? uploadedJson;
      final service = WebDavService(
        dnsLookup: _fakePublicDns,
        transport: (req) async {
          if (req.method == 'PUT') {
            uploadedJson = utf8.decode(req.bodyBytes ?? Uint8List(0));
            return _textResponse(201, '');
          }
          if (req.method == 'GET') {
            return _textResponse(200, uploadedJson ?? '');
          }
          return _textResponse(200, '');
        },
      );

      final uploadReport = await service.uploadSync(
        connection: conn,
        backupService: backupA,
      );
      expect(uploadReport.isUpload, isTrue);
      expect(uploadedJson, isNotNull);
      expect(uploadedJson, isNot(contains('TopSecretWebDavPass!77')));
      expect(uploadedJson, isNot(contains('secret_local.mp4')));

      // 设备 B：已有更旧的 101 历史与更旧的 202 收藏，以及一条更新的 303 历史
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final srcB = SourceRepository();
      final favB = FavoritesRepository();
      final histB = WatchHistoryRepository();
      final followB = FollowRepository();
      final settingsB = AppSettingsController();
      await Future.wait([
        srcB.load(),
        favB.load(),
        histB.load(),
        followB.load(),
        settingsB.load(),
      ]);

      await histB.upsert(
        WatchHistoryEntry(
          sourceId: 's1',
          sourceName: '标准源A',
          vodId: '101',
          vodName: '剧集A',
          lineIndex: 0,
          episodeIndex: 1,
          episodeTitle: '第2集',
          positionMs: 30000,
          durationMs: 2400000,
          updatedAt: DateTime(2026, 12, 29, 10, 0),
        ),
      );
      await histB.upsert(
        WatchHistoryEntry(
          sourceId: 's1',
          sourceName: '标准源A',
          vodId: '303',
          vodName: '本机更新剧集',
          lineIndex: 0,
          episodeIndex: 8,
          episodeTitle: '第9集',
          positionMs: 60000,
          durationMs: 2400000,
          updatedAt: DateTime(2026, 12, 30, 15, 0),
        ),
      );
      await favB.upsert(
        FavoriteEntry(
          sourceId: 's1',
          sourceName: '标准源A',
          vodId: '202',
          vodName: '收藏旧标题',
          addedAt: DateTime(2026, 12, 28, 8, 0),
        ),
      );

      final backupB = BackupService(
        sourceRepository: srcB,
        favorites: favB,
        history: histB,
        settings: settingsB,
        follows: followB,
      );

      final downloadReport = await service.downloadAndMergeSync(
        connection: conn,
        backupService: backupB,
      );
      expect(downloadReport.isUpload, isFalse);

      // 内存仓库已立即刷新：101 升级为第 5 集、303 本机新记录未被覆盖、202 收藏更新为新标题、无本地路径
      expect(srcB.sources.length, 1);
      expect(histB.findFor('s1', '101')?.episodeTitle, '第5集');
      expect(histB.findFor('s1', '303')?.episodeTitle, '第9集');
      expect(histB.findFor('local_media', r'D:\Private\secret_local.mp4'), isNull);
      expect(favB.find(LibraryKeys.of('s1', '202'))?.vodName, '收藏新标题');
    });
  });

  group('项 11 · WebDavPage 390px 与 1280px 组件渲染测试', () {
    Future<void> pumpWebDavPage(WidgetTester tester, Size size) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final webDavRepo = WebDavRepository();
      await webDavRepo.load();
      await webDavRepo.saveConnection(
        const WebDavConnection(
          id: 'ui1',
          name: '家里 NAS',
          url: 'https://nas.example.com/dav',
          username: 'user',
          password: 'pw',
        ),
      );

      final srcRepo = SourceRepository();
      final favRepo = FavoritesRepository();
      final histRepo = WatchHistoryRepository();
      final settings = AppSettingsController();
      await Future.wait([
        srcRepo.load(),
        favRepo.load(),
        histRepo.load(),
        settings.load(),
      ]);
      final backupService = BackupService(
        sourceRepository: srcRepo,
        favorites: favRepo,
        history: histRepo,
        settings: settings,
      );
      final playerController = AppPlayerController(enableNativePlayer: false);
      addTearDown(playerController.disposeOnce);

      final webDavService = WebDavService(
        dnsLookup: _fakePublicDns,
        transport: (req) async {
          return _textResponse(
            207,
            '''<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response>
    <D:href>/dav/</D:href>
    <D:propstat>
      <D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
  <D:response>
    <D:href>/dav/Movies/</D:href>
    <D:propstat>
      <D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
  <D:response>
    <D:href>/dav/%E7%94%B5%E5%BD%B101.mp4</D:href>
    <D:propstat>
      <D:prop>
        <D:getcontentlength>52428800</D:getcontentlength>
        <D:resourcetype/>
      </D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
</D:multistatus>''',
          );
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WebDavPage(
              webDavRepository: webDavRepo,
              webDavService: webDavService,
              backupService: backupService,
              settingsController: settings,
              playerController: playerController,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('webdav_upload_sync_btn')), findsOneWidget);
      expect(find.byKey(const ValueKey('webdav_download_sync_btn')), findsOneWidget);
      expect(find.text('上传本地记录到 WebDAV'), findsOneWidget);
      expect(find.text('从 WebDAV 下载合并'), findsOneWidget);
      expect(find.text('Movies'), findsOneWidget);
      expect(find.text('电影01.mp4'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }

    testWidgets('390px 移动窄屏正常渲染无溢出', (tester) async {
      await pumpWebDavPage(tester, const Size(390, 844));
    });

    testWidgets('1280px 桌面宽屏正常渲染无溢出', (tester) async {
      await pumpWebDavPage(tester, const Size(1280, 800));
    });
  });
}
