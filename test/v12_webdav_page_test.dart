import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ding_xiaobao_box/data/models/webdav_models.dart';
import 'package:ding_xiaobao_box/data/repositories/library_repository.dart';
import 'package:ding_xiaobao_box/data/repositories/source_repository.dart';
import 'package:ding_xiaobao_box/data/repositories/webdav_repository.dart';
import 'package:ding_xiaobao_box/services/app_player_controller.dart';
import 'package:ding_xiaobao_box/services/backup_service.dart';
import 'package:ding_xiaobao_box/services/settings_service.dart';
import 'package:ding_xiaobao_box/services/webdav_service.dart';
import 'package:ding_xiaobao_box/ui/pages/local_media_page.dart';
import 'package:ding_xiaobao_box/ui/pages/webdav_page.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _first = WebDavConnection(
  id: 'a',
  name: 'NAS A',
  url: 'https://a.example.com/dav',
);
const _second = WebDavConnection(
  id: 'b',
  name: 'NAS B',
  url: 'https://b.example.com/dav',
);
const _ok = WebDavTransportResponse(
  statusCode: 200,
  headers: {},
  bodyStream: Stream<List<int>>.empty(),
);

Future<List<InternetAddress>> _lookup(String _) async => [
  InternetAddress('93.184.216.34'),
];

WebDavTransportResponse _listing(String video, {bool folder = false}) {
  String entry(String path, String type) =>
      '''
<D:response>
  <D:href>/dav/$path</D:href>
  <D:propstat>
    <D:prop><D:resourcetype>$type</D:resourcetype></D:prop>
    <D:status>HTTP/1.1 200 OK</D:status>
  </D:propstat>
</D:response>''';
  final bytes = utf8.encode('''
<D:multistatus xmlns:D="DAV:">
  ${folder ? entry('Movies/', '<D:collection/>') : ''}
  ${entry(video, '')}
</D:multistatus>''');
  return WebDavTransportResponse(
    statusCode: 207,
    headers: const {},
    bodyStream: Stream<List<int>>.value(bytes),
    contentLength: bytes.length,
  );
}

// 仅替代绑定回环套接字的一步。目录解析、HEAD 预解和页面的代次判断均走生产逻辑。
class _PageService extends WebDavService {
  _PageService({required super.transport}) : super(dnsLookup: _lookup);

  final relayRequests = <Uri>[];

  @override
  Future<WebDavPlaybackRelay> startPlaybackRelay(
    WebDavConnection connection,
    WebDavPlaybackTarget target, {
    required bool Function() allowLanProvider,
  }) async {
    relayRequests.add(target.uri);
    throw WebDavException('组件测试在创建本地转发器前终止');
  }
}

class _LocalFile extends Fake implements XFile {
  // 禁用原生播放后只检查文件存在性，复用本测试文件，不落盘新文件。
  @override
  String get path => File('test/v12_webdav_page_test.dart').absolute.path;

  @override
  String get name => '本地测试.mp4';

  @override
  Future<int> length() async => 1;
}

void main() {
  late WebDavRepository repository;
  late AppSettingsController settings;
  late AppPlayerController player;
  late _PageService service;
  late BackupService backup;
  late Completer<WebDavTransportResponse> head;
  late Completer<WebDavTransportResponse> folder;
  late List<Uri> heads;
  late List<Uri> directories;

  Future<void> prepare(WidgetTester tester, {bool delayFolder = false}) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(1280, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    player = AppPlayerController(
      enableNativePlayer: false,
      hostLookup: _lookup,
    );
    repository = WebDavRepository();
    settings = AppSettingsController();
    final sources = SourceRepository();
    final favorites = FavoritesRepository();
    final history = WatchHistoryRepository();
    addTearDown(() async {
      await player.disposeOnce();
      repository.dispose();
      settings.dispose();
      sources.dispose();
      favorites.dispose();
      history.dispose();
    });
    await Future.wait([
      repository.load(),
      settings.load(),
      sources.load(),
      favorites.load(),
      history.load(),
    ]);
    await repository.saveConnection(_first);
    backup = BackupService(
      sourceRepository: sources,
      favorites: favorites,
      history: history,
      settings: settings,
    );
    heads = [];
    directories = [];
    head = Completer<WebDavTransportResponse>();
    folder = Completer<WebDavTransportResponse>();
    service = _PageService(
      transport: (request) async {
        final uri = request.uri;
        if (request.method == 'HEAD') {
          heads.add(uri);
          return head.future;
        }
        if (request.method != 'PROPFIND') throw StateError(request.method);
        directories.add(uri);
        if (uri.host == 'b.example.com') return _listing('second.mp4');
        if (uri.path.contains('/Movies')) {
          if (delayFolder) return folder.future;
          return _listing('Movies/child.mp4');
        }
        return _listing('first.mp4', folder: true);
      },
    );
  }

  Widget page({bool active = true}) => MaterialApp(
    home: Scaffold(
      body: WebDavPage(
        isActive: active,
        webDavRepository: repository,
        webDavService: service,
        backupService: backup,
        settingsController: settings,
        playerController: player,
      ),
    ),
  );

  Future<void> startHead(WidgetTester tester) async {
    await prepare(tester);
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    await tester.tap(find.text('first.mp4'));
    await tester.pump();
    expect(heads.single.toString(), 'https://a.example.com/dav/first.mp4');
    expect(player.hasActiveMedia, isFalse);
  }

  Future<void> takeOver() async {
    final ok = await player.openRemoteStream(
      'https://other.example.com/new.mp4',
      allowLan: false,
      callbackOwner: Object(),
      title: '其他页面',
    );
    expect(ok, isTrue);
    expect(player.currentTitle, '其他页面');
  }

  testWidgets('P1-05 当前目录的 HEAD 成功后进入播放转发步骤', (tester) async {
    await startHead(tester);
    head.complete(_ok);
    await tester.pumpAndSettle();
    expect(service.relayRequests, [heads.single]);
  });

  for (final action in [
    '切目录',
    '换连接',
    '同 ID 改地址',
    '删除连接',
    '切页签',
    '其他页面接管',
    '停止',
  ]) {
    testWidgets('P1-05 $action后迟到的 HEAD 不得重新起播', (tester) async {
      await startHead(tester);
      switch (action) {
        case '切目录':
          await tester.tap(find.text('Movies'));
          await tester.pumpAndSettle();
          expect(find.text('child.mp4'), findsOneWidget);
        case '换连接':
          await repository.saveConnection(_second);
          await repository.setActiveConnection(_second.id);
          await tester.pumpAndSettle();
          expect(find.text('second.mp4'), findsOneWidget);
        case '同 ID 改地址':
          await repository.saveConnection(_first.copyWith(url: _second.url));
          await tester.pumpAndSettle();
          expect(find.text('second.mp4'), findsOneWidget);
        case '删除连接':
          await repository.deleteConnection(_first.id);
          await tester.pumpAndSettle();
          expect(repository.activeConnection, isNull);
        case '切页签':
          final state = tester.state(find.byType(WebDavPage));
          await tester.pumpWidget(page(active: false));
          expect(tester.state(find.byType(WebDavPage)), same(state));
        case '其他页面接管':
          await takeOver();
        case '停止':
          await player.stop();
      }
      final epoch = player.playbackRequestEpoch;
      head.complete(_ok);
      await tester.pumpAndSettle();
      expect(service.relayRequests, isEmpty);
      expect(find.textContaining('正在安全解析播放地址'), findsNothing);
      expect(player.playbackRequestEpoch, epoch);
      if (action == '其他页面接管') {
        expect(player.currentTitle, '其他页面');
        expect(player.hasActiveMedia, isTrue);
      } else {
        expect(player.hasActiveMedia, isFalse);
      }
    });
  }

  testWidgets('P1-05 切换连接再切回，旧的子目录响应不能覆盖新根目录', (tester) async {
    await prepare(tester, delayFolder: true);
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Movies'));
    await tester.pump();
    expect(directories.last.path, contains('/Movies'));
    await repository.saveConnection(_second);
    await repository.setActiveConnection(_second.id);
    await tester.pumpAndSettle();
    expect(find.text('second.mp4'), findsOneWidget);
    await repository.setActiveConnection(_first.id);
    await tester.pumpAndSettle();
    expect(find.text('first.mp4'), findsOneWidget);
    folder.complete(_listing('Movies/stale.mp4'));
    await tester.pumpAndSettle();
    expect(find.text('first.mp4'), findsOneWidget);
    expect(find.text('stale.mp4'), findsNothing);
  });

  testWidgets('P1-05 清空本地列表不停止已接管播放的其他页面', (tester) async {
    await prepare(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalMediaPage(
            playerController: player,
            settingsController: settings,
            pickFiles: () async => [_LocalFile()],
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('local_pick_files_btn')));
    await tester.pumpAndSettle();
    expect(player.isLocalPlayback, isTrue);
    await takeOver();
    await tester.pumpAndSettle();
    final epoch = player.playbackRequestEpoch;
    await tester.tap(find.text('清空列表'));
    await tester.pumpAndSettle();
    expect(find.text('清空列表'), findsNothing);
    expect(player.playbackRequestEpoch, epoch);
    expect(player.currentTitle, '其他页面');
    expect(player.hasActiveMedia, isTrue);
  });
}
