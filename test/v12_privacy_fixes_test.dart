import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ding_xiaobao_box/core/network/friendly_error.dart';
import 'package:ding_xiaobao_box/core/network/safe_http_client.dart';
import 'package:ding_xiaobao_box/core/security/security_guard.dart';
import 'package:ding_xiaobao_box/data/models/library_models.dart';
import 'package:ding_xiaobao_box/data/models/video_source.dart';
import 'package:ding_xiaobao_box/data/models/webdav_models.dart';
import 'package:ding_xiaobao_box/data/parsers/subscription_parser.dart';
import 'package:ding_xiaobao_box/data/repositories/association_repository.dart';
import 'package:ding_xiaobao_box/data/repositories/library_repository.dart';
import 'package:ding_xiaobao_box/data/repositories/search_history_repository.dart';
import 'package:ding_xiaobao_box/data/repositories/source_repository.dart';
import 'package:ding_xiaobao_box/services/backup_service.dart';
import 'package:ding_xiaobao_box/services/settings_service.dart';
import 'package:ding_xiaobao_box/services/webdav_service.dart';
import 'package:ding_xiaobao_box/ui/widgets/picked_file.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _PickedFile extends Fake implements XFile {
  _PickedFile(this.path);

  @override
  final String path;

  final calls = <String>[];

  @override
  Future<int> length() async {
    calls.add('length');
    return 2;
  }

  @override
  Future<Uint8List> readAsBytes() async {
    calls.add('read');
    return Uint8List.fromList(utf8.encode('{}'));
  }
}

BackupService _backup() => BackupService(
  sourceRepository: SourceRepository(),
  favorites: FavoritesRepository(),
  history: WatchHistoryRepository(),
  settings: AppSettingsController(),
  associations: AssociationRepository(),
  searchHistory: SearchHistoryRepository(),
  follows: FollowRepository(),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  const conn = WebDavConnection(
    id: 'test',
    name: '网盘',
    url: 'https://nas.example.org/dav',
    username: 'sample',
    password: 'private-dav-password',
  );
  const win = r'D:\movies\private-win.mp4';
  const mobile = '/storage/emulated/0/Movies/private-mobile.mp4';
  const normalUrl = 'https://example.org/a?next=/Movies/abc.mp4';
  const regularWords = [normalUrl, 'CON', '剧场版: 第二季'];
  SourceAssociationLink link(String id, [String source = 'remote']) =>
      SourceAssociationLink(
        sourceId: source,
        sourceName: '站点',
        vodId: id,
        vodName: '影片',
      );

  Future<void> seed(BackupService backup) async {
    await backup.associations!.rememberPair(
      title: '混合关联',
      a: link('123'),
      b: link(win),
    );
    await backup.associations!.rememberPair(
      title: '全本地',
      a: link('private-id', 'local_media'),
      b: link(mobile),
    );
    for (final keyword in [
      win,
      mobile,
      'file:///private.mp4',
      ...regularWords,
    ]) {
      await backup.searchHistory!.add(keyword);
    }
  }

  test('P0-03 备份与 WebDAV PUT 仅保留远程关联及正常搜索词', () async {
    final backup = _backup();
    await seed(backup);
    final uploads = <String>[];
    final dav = WebDavService(
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
      transport: (request) async {
        expect(request.method, 'PUT');
        uploads.add(utf8.decode(request.bodyBytes!));
        return const WebDavTransportResponse(
          statusCode: 201,
          headers: {},
          bodyStream: Stream<List<int>>.empty(),
        );
      },
    );
    await dav.uploadSync(connection: conn, backupService: backup);
    for (final text in [backup.exportJson(), uploads.single]) {
      expect(text, isNot(contains('private')));
      final json = jsonDecode(text) as Map;
      final assoc = (json['associations'] as List).single;
      expect(assoc['displayName'], '混合关联');
      expect(assoc['links'], [link('123').toJson()]);
      expect(json['searchHistory'], regularWords.reversed.toList());
    }
    expect(backup.associations!.items, hasLength(2));
    expect(backup.searchHistory!.items, contains(win));
  });

  test('P0-03 下载旧备份过滤本地关联及路径搜索词，内存和持久化均生效', () async {
    final legacy = _backup();
    await seed(legacy);
    final bytes = utf8.encode(
      jsonEncode({
        'format': BackupService.formatId,
        'schemaVersion': BackupService.schemaVersion,
        'associations': legacy.associations!.toJsonList(),
        'searchHistory': legacy.searchHistory!.toJsonList(),
      }),
    );
    SharedPreferences.setMockInitialValues({});
    final receiver = _backup();
    final dav = WebDavService(
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
      transport: (request) async {
        expect(request.method, 'GET');
        return WebDavTransportResponse(
          statusCode: 200,
          headers: const {},
          bodyStream: Stream.value(bytes),
        );
      },
    );
    await dav.downloadAndMergeSync(connection: conn, backupService: receiver);
    final reloaded = _backup();
    await reloaded.associations!.load();
    await reloaded.searchHistory!.load();
    for (final target in [receiver, reloaded]) {
      final assoc = target.associations!.items.single;
      expect(assoc.links.single.vodId, '123');
      expect(target.searchHistory!.items, regularWords.reversed.toList());
      expect(target.exportJson(), isNot(contains('private')));
    }
  });

  test('P1-01 根相对 ADS、上标设备名、混合编码 UNC 在文件读取前拦截', () async {
    for (final path in [
      if (!Platform.isAndroid) '/Movies/video.mp4:track.mp4',
      r'\Movies\file.json:secret.json',
      r'C:\Movies\COM¹.mp4',
      r'C:\Movies\lpt².mkv',
      r'D:\COM³\abc.json',
      r'C:\CONOUT$.json',
      '%2F%5Cserver/share/site.json',
      r'\\server\share\site.json',
      r'D:\movies\.. \site.json',
    ]) {
      expect(SecurityGuard.isSafeLocalMediaPath(path), isFalse, reason: path);
      final file = _PickedFile(path);
      await expectLater(readPickedFile(file, maxBytes: 10), throwsException);
      expect(file.calls, isEmpty, reason: path);
    }
    for (final path in [
      r'D:\Movies\COM10.json',
      '/storage/emulated/0/Movies/单源.json',
      if (Platform.isAndroid) '/storage/emulated/0/Movies/剧: 第一季.json',
    ]) {
      final file = _PickedFile(path);
      expect(await readPickedFile(file, maxBytes: 10), utf8.encode('{}'));
      expect(file.calls, ['length', 'read']);
    }
  });

  test('P2-01 单源顶层 url 或 api 优先于 meta.url，保留站点映射', () {
    const api = 'https://example.org/api.php/provide/vod';
    for (final key in ['url', 'api']) {
      final parsed = SubscriptionParser.parse(
        jsonEncode({
          'name': '主源',
          key: api,
          'meta': {'url': 'https://example.org/info'},
        }),
        allowLan: false,
      );
      expect(parsed.candidates.single.url, api);
      expect(parsed.candidates.single.name, '主源');
    }
    final sites = SubscriptionParser.parse(
      jsonEncode({
        '站点': {'url': api},
      }),
      allowLan: false,
    );
    expect(sites.candidates.single.name, '站点');
  });

  test('P2-03 仅普通内网拦截建议开启局域网，永久拦截建议更换地址', () {
    for (final ip in ['127.0.0.1', '169.254.0.1', '224.0.0.1', '10.0.0.2']) {
      final check = SecurityGuard.checkIpAddress(
        InternetAddress(ip),
        allowLan: false,
      );
      final error = SafeHttpException(check.message, blockReason: check.reason);
      final message = FriendlyErrorFormatter.format(error);
      if (ip == '10.0.0.2') {
        expect(message, contains('允许局域网源'));
      } else {
        expect(message, isNot(contains('允许局域网源')));
        expect(message, contains('不能放行'));
      }
    }
  });

  test('P2-07 同一追更按检查时间合并，已读基线不被旧红点覆盖', () async {
    final backup = _backup();
    final follows = backup.follows!;
    final original = FollowEntry(
      sourceId: 'remote',
      sourceName: '站点',
      vodId: '123',
      vodName: '影片',
      knownEpisodeCount: 1,
      addedAt: DateTime(2020),
    );
    await follows.upsert(original);
    final updated = original.copyWith(
      hasUpdate: true,
      lastCheckedAt: DateTime(2021),
    );
    final text = jsonEncode({
      'format': BackupService.formatId,
      'schemaVersion': BackupService.schemaVersion,
      'follows': [updated.toJson()],
    });
    expect((await backup.importJson(text)).followsMerged, 1);
    expect(follows.items.single.hasUpdate, isTrue);
    await follows.markSeen(original.key);
    expect(follows.items.single.lastCheckedAt!.isAfter(DateTime(2021)), isTrue);
    await follows.upsert(updated);
    await follows.syncSeenSnapshot(updated.copyWith(knownEpisodeCount: 2));
    expect(follows.items.single.lastCheckedAt!.isAfter(DateTime(2021)), isTrue);
    expect((await backup.importJson(text)).followsMerged, 0);
    expect(follows.items.single.hasUpdate, isFalse);
    expect(follows.items.single.knownEpisodeCount, 2);
  });

  test('P2-1 远程 http(s) 网址与冒号型 vodId 在导入导出和 WebDAV 同步中保留，本地路径继续拦截', () async {
    final backup = _backup();
    const urlVodId = 'https://site.example.org/detail/1001';
    const colonVodId = 'tmdb:550';
    const wordVodId = 'con';
    final now = DateTime.utc(2026, 12, 30);

    await backup.favorites.upsert(
      FavoriteEntry(
        sourceId: 'remote',
        sourceName: '站点',
        vodId: urlVodId,
        vodName: '网址ID影片',
        addedAt: now,
      ),
    );
    await backup.favorites.upsert(
      FavoriteEntry(
        sourceId: 'remote',
        sourceName: '站点',
        vodId: r'\\server\share\private.mp4',
        vodName: '非法UNC',
        addedAt: now,
      ),
    );
    // P1-A：百分号编码、二次编码、首尾控制字符、带反斜杠伪造 http:// 与相对穿越必须全部拦截。
    final bypassSamples = [
      'file%3a///C:/Users/me/secret1.mp4',
      'c%3a/Users/me/secret2.mp4',
      'c%3a%5cUsers%5cme%5csecret3.mp4',
      'smb%3a//192.168.1.2/secret4',
      'content%3a//media/secret5',
      '%2e%2e/secret6.mp4',
      '%252e%252e%252fsecret7.mp4',
      './secret8/a.mp4',
      'a/../secret9.mp4',
      '\nhttp://example.com/secret10',
      'tmdb:secret11\r\n',
      r'http://\server\share\secret12.mp4',
      r'http://C:\Users\me\secret13.mp4',
      'http://',
    ];
    for (var i = 0; i < bypassSamples.length; i++) {
      await backup.favorites.upsert(
        FavoriteEntry(
          sourceId: 'remote',
          sourceName: '站点',
          vodId: bypassSamples[i],
          vodName: '绕过样本$i',
          addedAt: now,
        ),
      );
    }
    await backup.history.upsert(
      WatchHistoryEntry(
        sourceId: 'remote',
        sourceName: '站点',
        vodId: colonVodId,
        vodName: '冒号ID影片',
        lineIndex: 0,
        episodeIndex: 0,
        updatedAt: now,
      ),
    );
    await backup.follows!.upsert(
      FollowEntry(
        sourceId: 'remote',
        sourceName: '站点',
        vodId: wordVodId,
        vodName: '短词ID剧集',
        addedAt: now,
      ),
    );
    await backup.associations!.rememberPair(
      title: '跨源网址ID',
      a: link(urlVodId),
      b: link(colonVodId, 'remote2'),
    );

    final uploads = <String>[];
    final dav = WebDavService(
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
      transport: (request) async {
        if (request.method == 'PUT') {
          uploads.add(utf8.decode(request.bodyBytes!));
          return const WebDavTransportResponse(
            statusCode: 201,
            headers: {},
            bodyStream: Stream<List<int>>.empty(),
          );
        }
        return WebDavTransportResponse(
          statusCode: 200,
          headers: const {},
          bodyStream: Stream.value(utf8.encode(uploads.single)),
        );
      },
    );
    await dav.uploadSync(connection: conn, backupService: backup);

    final exported = backup.exportJson(now: now);
    for (final text in [exported, uploads.single]) {
      expect(text, contains(urlVodId));
      expect(text, contains(colonVodId));
      expect(text, contains(wordVodId));
      expect(text, isNot(contains('private.mp4')));
      expect(text, isNot(contains('secret')));
      expect(text, isNot(contains('绕过样本')));
    }

    // 同步测试旧备份直接含全部 14 条绕过样本（含首尾控制字符）在导入阶段都会在 trim 前被拦截。
    final legacyWithBypass = jsonEncode({
      'format': BackupService.formatId,
      'schemaVersion': BackupService.schemaVersion,
      'favorites': [
        ...backup.favorites.toJsonList(),
        FavoriteEntry(
          sourceId: 'remote',
          sourceName: '站点',
          vodId: '\nC:/Users/me/secret14.mp4',
          vodName: '换行本地路径',
          addedAt: now,
        ).toJson(),
        FavoriteEntry(
          sourceId: 'remote',
          sourceName: '站点',
          vodId: 'http://example.com/\x00secret15',
          vodName: '中段控制字符',
          addedAt: now,
        ).toJson(),
      ],
      'history': backup.history.toJsonList(),
      'follows': backup.follows!.toJsonList(),
      'associations': backup.associations!.toJsonList(),
    });
    SharedPreferences.setMockInitialValues({});
    final receiver = _backup();
    final report = await receiver.importJson(legacyWithBypass);
    expect(report.favoritesMerged, 1);
    expect(report.historyMerged, 1);
    expect(report.followsMerged, 1);
    expect(report.associationsMerged, 1);
    expect(receiver.favorites.items.single.vodId, urlVodId);
    expect(receiver.history.items.single.vodId, colonVodId);
    expect(receiver.follows!.items.single.vodId, wordVodId);
    expect(
      receiver.associations!.items.single.links.map((e) => e.vodId),
      containsAll([urlVodId, colonVodId]),
    );
  });

  test('P0-02 合法远程源但 sources[].id 为本机路径时，导入、导出与 WebDAV PUT 全部阻断', () async {
    const validApi = 'https://api.example.org/api.php/provide/vod';
    const validApi2 = 'https://api2.example.org/api.php/provide/vod';
    final now = DateTime.utc(2026, 12, 30);

    // 1) 即使本地仓库已有带本机路径 ID 的脏源，导出与 WebDAV 上传也绝不带出。
    final dirty = _backup();
    await dirty.sourceRepository.addSource(
      VideoSource(
        id: r'D:\Movies\private-source-id.mp4',
        name: '脏ID远程源',
        url: validApi,
        createdAt: now,
      ),
    );
    await dirty.sourceRepository.addSource(
      VideoSource(
        id: 'clean_src',
        name: '正常远程源',
        url: validApi2,
        createdAt: now,
      ),
    );
    final uploads = <String>[];
    final dav = WebDavService(
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
      transport: (request) async {
        expect(request.method, 'PUT');
        uploads.add(utf8.decode(request.bodyBytes!));
        return const WebDavTransportResponse(
          statusCode: 201,
          headers: {},
          bodyStream: Stream<List<int>>.empty(),
        );
      },
    );
    await dav.uploadSync(connection: conn, backupService: dirty);
    for (final text in [dirty.exportJson(now: now), uploads.single]) {
      expect(text, contains('clean_src'));
      expect(text, isNot(contains('private-source-id')));
    }

    // 2) 导入旧备份含本机路径/编码路径/local_media ID 的远程源时必须跳过，且不得将收藏重映射到脏源 ID。
    final legacy = jsonEncode({
      'format': BackupService.formatId,
      'schemaVersion': BackupService.schemaVersion,
      'sources': [
        {'id': r'D:\Movies\leak1.mp4', 'name': '源1', 'url': validApi},
        {'id': 'file%3a///C:/leak2.mp4', 'name': '源2', 'url': 'https://s2.example.org/vod'},
        {'id': 'local_media', 'name': '源3', 'url': 'https://s3.example.org/vod'},
        {'id': '\nremote_ctrl', 'name': '源4', 'url': 'https://s4.example.org/vod'},
        {'id': 'ok_src', 'name': '好源', 'url': validApi2},
      ],
      'favorites': [
        FavoriteEntry(
          sourceId: r'D:\Movies\leak1.mp4',
          sourceName: '源1',
          vodId: '100',
          vodName: '关联脏源',
          addedAt: now,
        ).toJson(),
      ],
    });
    SharedPreferences.setMockInitialValues({});
    final cleanReceiver = _backup();
    final report = await cleanReceiver.importJson(legacy);
    expect(report.sourcesAdded, 1);
    expect(report.sourcesSkipped, 4);
    expect(report.favoritesMerged, 0);
    expect(cleanReceiver.sourceRepository.sources.single.id, 'ok_src');
    expect(cleanReceiver.exportJson(now: now), isNot(contains('leak')));
    expect(cleanReceiver.exportJson(now: now), isNot(contains('remote_ctrl')));

    // 3) R3-P2-02 + P2-03：JSON 字符串集合混入合法/脏记录、非 List 的 links、
    //    接收端已有同 URL 脏源 ID 拒绝重映射，以及数组/Map 畸形 ID 拦截且保留合法字符串与数字 ID。
    final stringEncodedPayload = jsonEncode({
      'format': BackupService.formatId,
      'schemaVersion': BackupService.schemaVersion,
      'sources': [
        {'id': 'clean_import', 'name': '正常导入源', 'url': validApi},
        {'id': ['/storage/emulated/0/private.mp4'], 'name': '数组ID源', 'url': 'https://arr.example.org/vod'},
        {'id': {'path': '/etc/passwd'}, 'name': '对象ID源', 'url': 'https://map.example.org/vod'},
        {'id': 202601, 'name': '数字ID合法源', 'url': 'https://num.example.org/vod'},
      ],
      'favorites': jsonEncode([
        {
          'sourceId': 'ok_src',
          'sourceName': '好源',
          'vodId': '\n12345',
          'vodName': '控制字符绕过',
          'addedAt': now.toIso8601String(),
        },
        {
          'sourceId': 'clean_import',
          'sourceName': '正常导入源',
          'vodId': '54321',
          'vodName': '同URL脏源重映射测试',
          'addedAt': now.toIso8601String(),
        },
        {
          'sourceId': '202601',
          'sourceName': '数字ID合法源',
          'vodId': ['/storage/emulated/0/secret.mp4'],
          'vodName': '数组vodId绕过',
          'addedAt': now.toIso8601String(),
        },
        {
          'sourceId': 202601,
          'sourceName': '数字ID合法源',
          'vodId': 9001,
          'vodName': '合法标量数字ID',
          'addedAt': now.toIso8601String(),
        },
      ]),
      'associations': jsonEncode([
        {
          'titleKey': 'nonlist',
          'displayName': '非数组links',
          'updatedAt': now.toIso8601String(),
          'links': 'not-a-list',
        },
        {
          'titleKey': 'mixed',
          'displayName': '混合标量与畸形关联',
          'updatedAt': now.toIso8601String(),
          'links': [
            {
              'sourceId': [r'C:\Users\me\secret.mp4'],
              'sourceName': '坏链接',
              'vodId': '88',
              'vodName': '坏链接',
            },
            {
              'sourceId': '202601',
              'sourceName': '数字ID合法源',
              'vodId': '9001',
              'vodName': '合法链接',
            },
          ],
        },
      ]),
    });
    SharedPreferences.setMockInitialValues({});
    final dirtyHost = _backup();
    await dirtyHost.sourceRepository.addSource(
      VideoSource(
        id: r'D:\Movies\existing-dirty-id.mp4',
        name: '本地已有脏ID源',
        url: validApi,
        createdAt: now,
      ),
    );
    final r3Report = await dirtyHost.importJson(stringEncodedPayload);
    expect(r3Report.sourcesAdded, 1);
    expect(r3Report.sourcesSkipped, 3);
    expect(r3Report.favoritesMerged, 1);
    expect(dirtyHost.favorites.items.single.vodId, '9001');
    expect(dirtyHost.favorites.items.single.sourceId, '202601');
    expect(dirtyHost.associations!.items, hasLength(1));
    expect(dirtyHost.associations!.items.single.links.single.vodId, '9001');
    final exportedMixed = dirtyHost.exportJson(now: now);
    expect(exportedMixed, contains('202601'));
    expect(exportedMixed, contains('9001'));
    expect(exportedMixed, isNot(contains('private.mp4')));
    expect(exportedMixed, isNot(contains('passwd')));
    expect(exportedMixed, isNot(contains('secret.mp4')));
    expect(exportedMixed, isNot(contains('existing-dirty-id')));
  });
}
