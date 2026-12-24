import 'dart:convert';
import 'dart:io';

import 'package:ding_xiaobao_box/data/models/library_models.dart';
import 'package:ding_xiaobao_box/data/models/video_source.dart';
import 'package:ding_xiaobao_box/data/models/vod_models.dart';
import 'package:ding_xiaobao_box/data/parsers/standard_vod_parser.dart';
import 'package:ding_xiaobao_box/data/repositories/library_repository.dart';
import 'package:ding_xiaobao_box/data/repositories/source_repository.dart';
import 'package:ding_xiaobao_box/services/app_player_controller.dart';
import 'package:ding_xiaobao_box/services/backup_service.dart';
import 'package:ding_xiaobao_box/services/settings_service.dart';
import 'package:ding_xiaobao_box/services/vod_service.dart';
import 'package:ding_xiaobao_box/ui/pages/vod_detail_page.dart';
import 'package:ding_xiaobao_box/ui/widgets/player_viewport.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('WatchHistoryRepository & FavoritesRepository · 持久化与边界', () {
    test('观看历史按最新在前去重持久化，并正确判定可续播与已看完', () async {
      final repo = WatchHistoryRepository();
      await repo.load();

      final unfinished = WatchHistoryEntry(
        sourceId: 's1',
        sourceName: '测试源',
        vodId: 'v1',
        vodName: '测试剧集',
        lineIndex: 0,
        lineName: '线路A',
        episodeIndex: 1,
        episodeTitle: '第02集',
        positionMs: 120000,
        durationMs: 1800000,
        updatedAt: DateTime.utc(2026, 12, 24, 10, 0),
      );
      final finished = WatchHistoryEntry(
        sourceId: 's1',
        sourceName: '测试源',
        vodId: 'v2',
        vodName: '已看完电影',
        lineIndex: 0,
        episodeIndex: 0,
        episodeTitle: '正片',
        positionMs: 1790000,
        durationMs: 1800000,
        updatedAt: DateTime.utc(2026, 12, 24, 11, 0),
      );

      expect(unfinished.canResume, isTrue);
      expect(unfinished.isFinished, isFalse);
      expect(finished.isFinished, isTrue);
      expect(finished.canResume, isFalse);

      await repo.upsert(unfinished);
      await repo.upsert(finished);
      expect(repo.items.first.vodId, 'v2');

      // 重新加载验证 SharedPreferences 持久化。
      final reloaded = WatchHistoryRepository();
      await reloaded.load();
      expect(reloaded.items, hasLength(2));
      expect(reloaded.findFor('s1', 'v1')?.positionMs, 120000);
    });

    test('收藏夹 toggle 切换并正确持久化', () async {
      final favs = FavoritesRepository();
      await favs.load();

      final entry = FavoriteEntry(
        sourceId: 's1',
        sourceName: '测试源',
        vodId: 'v1',
        vodName: '收藏测试',
        addedAt: DateTime.utc(2026, 12, 24),
      );

      expect(await favs.toggle(entry), isTrue);
      expect(favs.isFavorite('s1', 'v1'), isTrue);

      final reloaded = FavoritesRepository();
      await reloaded.load();
      expect(reloaded.isFavorite('s1', 'v1'), isTrue);

      expect(await reloaded.toggle(entry), isFalse);
      expect(reloaded.isFavorite('s1', 'v1'), isFalse);
    });
  });

  group('AppSettingsController · 主题与倍速偏好', () {
    test('主题模式、断点续播、自动连播与倍速档位持久化', () async {
      final settings = AppSettingsController();
      await settings.load();

      expect(settings.themeMode, ThemeMode.dark);
      expect(settings.autoPlayNext, isTrue);
      expect(settings.resumePlayback, isTrue);
      expect(settings.playbackSpeed, 1.0);

      await settings.setThemeMode(ThemeMode.light);
      await settings.setAutoPlayNext(false);
      await settings.setResumePlayback(false);
      await settings.setPlaybackSpeed(1.5);

      expect(AppSettingsController.stepSpeed(1.5, 1), 2.0);
      expect(AppSettingsController.stepSpeed(2.0, 1), 2.0);
      expect(AppSettingsController.stepSpeed(0.5, -1), 0.5);

      final reloaded = AppSettingsController();
      await reloaded.load();
      expect(reloaded.themeMode, ThemeMode.light);
      expect(reloaded.autoPlayNext, isFalse);
      expect(reloaded.resumePlayback, isFalse);
      expect(reloaded.playbackSpeed, 1.5);
    });
  });

  group('BackupService · 单文件 JSON 备份导出、安全校验与合并恢复', () {
    test('完整导出导入回环，且绝不导出/导入局域网安全开关、绝不覆盖本地同 ID 源', () async {
      final srcA = SourceRepository();
      final favA = FavoritesRepository();
      final histA = WatchHistoryRepository();
      final setA = AppSettingsController();
      await Future.wait([srcA.load(), favA.load(), histA.load(), setA.load()]);

      await srcA.addSource(
        VideoSource(
          id: 'src_1',
          name: '公网测试源',
          type: VideoSourceType.standardJson,
          url: 'https://example.com/api.php/provide/vod',
          createdAt: DateTime.utc(2026, 12, 24),
        ),
      );
      await favA.upsert(
        FavoriteEntry(
          sourceId: 'src_1',
          sourceName: '公网测试源',
          vodId: '100',
          vodName: '示例剧',
          addedAt: DateTime.utc(2026, 12, 24),
        ),
      );
      await histA.upsert(
        WatchHistoryEntry(
          sourceId: 'src_1',
          sourceName: '公网测试源',
          vodId: '100',
          vodName: '示例剧',
          lineIndex: 0,
          episodeIndex: 2,
          episodeTitle: '第03集',
          positionMs: 90000,
          durationMs: 2400000,
          updatedAt: DateTime.utc(2026, 12, 24, 12, 0),
        ),
      );
      await setA.setAllowLanSources(true);
      await setA.setThemeMode(ThemeMode.light);
      await setA.setPlaybackSpeed(1.25);

      final backupA = BackupService(
        sourceRepository: srcA,
        favorites: favA,
        history: histA,
        settings: setA,
      );
      final exported = backupA.exportJson();
      final decoded = jsonDecode(exported) as Map<String, dynamic>;
      expect(decoded['format'], BackupService.formatId);
      expect(
        (decoded['settings'] as Map).containsKey('allowLanSources'),
        isFalse,
      );

      // 注入恶意源 + 试图篡改 allowLanSources，验证导入端严格拦截。
      (decoded['sources'] as List).add({
        'id': 'evil_1',
        'name': '恶意源',
        'type': 'standardJson',
        'url': 'file:///etc/passwd',
        'createdAt': '2026-12-24T00:00:00.000Z',
      });
      (decoded['settings'] as Map)['allowLanSources'] = true;

      // 在全新空白环境导入，并预先放入一个同 ID 本地源验证不覆盖。
      SharedPreferences.setMockInitialValues({});
      final srcB = SourceRepository();
      final favB = FavoritesRepository();
      final histB = WatchHistoryRepository();
      final setB = AppSettingsController();
      await Future.wait([srcB.load(), favB.load(), histB.load(), setB.load()]);

      final backupB = BackupService(
        sourceRepository: srcB,
        favorites: favB,
        history: histB,
        settings: setB,
      );

      final report = await backupB.importJson(jsonEncode(decoded));
      expect(report.sourcesAdded, 1);
      expect(report.sourcesSkipped, 1);
      expect(report.favoritesMerged, 1);
      expect(report.historyMerged, 1);
      expect(srcB.sources.single.id, 'src_1');
      expect(setB.allowLanSources, isFalse);
      expect(setB.themeMode, ThemeMode.light);
      expect(setB.playbackSpeed, 1.25);

      // 再次导入同份备份，同 ID 源应跳过且不重复。
      final secondReport = await backupB.importJson(exported);
      expect(secondReport.sourcesAdded, 0);
      expect(srcB.sources, hasLength(1));
    });

    test('本地文件导出与导入闭环，及非法格式报错', () async {
      final src = SourceRepository();
      final fav = FavoritesRepository();
      final hist = WatchHistoryRepository();
      final set = AppSettingsController();
      await Future.wait([src.load(), fav.load(), hist.load(), set.load()]);

      final service = BackupService(
        sourceRepository: src,
        favorites: fav,
        history: hist,
        settings: set,
      );

      await expectLater(
        () => service.importJson('{"format":"other"}'),
        throwsA(isA<BackupFormatException>()),
      );

      final tempDir = await Directory.systemTemp.createTemp('dxb_backup_test_');
      addTearDown(() => tempDir.delete(recursive: true));
      final path = '${tempDir.path}${Platform.pathSeparator}test.json';

      await service.exportToFile(path);
      expect(await File(path).exists(), isTrue);

      final report = await service.importFromFile(path);
      expect(report.settingsApplied, isTrue);
    });
  });

  group('VodDetailPage · 断点续播、自动连播下一集与收藏闭环', () {
    testWidgets('记录进度、播完自动连播下一集，重进页面显示续播横条', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final source = VideoSource(
        id: 'src_demo',
        name: '测试源',
        type: VideoSourceType.standardJson,
        url: 'https://example.com/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 24),
      );
      const summary = VodSummary(id: 'v1', name: '连播测试剧', typeId: '1');
      const detail = VodDetail(
        id: 'v1',
        name: '连播测试剧',
        typeId: '1',
        playSources: [
          PlaySource(
            name: '极速线路',
            episodes: [
              PlayEpisode(
                title: '第01集',
                url: 'https://example.com/ep1.m3u8',
                isDirectStream: true,
              ),
              PlayEpisode(
                title: '第02集',
                url: 'https://example.com/ep2.m3u8',
                isDirectStream: true,
              ),
            ],
          ),
        ],
      );

      final vodService = _FakeVodService(detail);
      final player = AppPlayerController(enableNativePlayer: false);
      final settings = AppSettingsController();
      final history = WatchHistoryRepository();
      final favorites = FavoritesRepository();
      addTearDown(() async {
        await player.disposeOnce();
        settings.dispose();
        history.dispose();
        favorites.dispose();
      });
      await Future.wait([settings.load(), history.load(), favorites.load()]);

      await tester.pumpWidget(
        MaterialApp(
          home: VodDetailPage(
            source: source,
            summary: summary,
            vodService: vodService,
            playerController: player,
            settingsController: settings,
            historyRepository: history,
            favoritesRepository: favorites,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 点击收藏图标。
      await tester.tap(find.byTooltip('加入收藏'));
      await tester.pumpAndSettle();
      expect(favorites.isFavorite('src_demo', 'v1'), isTrue);

      // 播放第01集并回报进度 02:00 / 20:00。
      await tester.tap(find.widgetWithText(OutlinedButton, '第01集'));
      await tester.pumpAndSettle();
      player.debugEmitProgress(
        const Duration(minutes: 2),
        const Duration(minutes: 20),
      );
      await tester.pump();
      expect(history.findFor('src_demo', 'v1')?.positionMs, 120000);

      // 触发自然播完 -> 自动连播第02集。
      player.debugEmitCompleted();
      await tester.pumpAndSettle();
      expect(player.currentTitle, contains('第02集'));
      expect(player.currentUrlSanitized, contains('ep2.m3u8'));

      // 为第02集记录中间进度 03:30 / 20:00，重建详情页验证续播横条。
      player.debugEmitProgress(
        const Duration(minutes: 3, seconds: 30),
        const Duration(minutes: 20),
      );
      await tester.pump();

      await tester.pumpWidget(
        MaterialApp(
          home: VodDetailPage(
            key: const ValueKey('reopened'),
            source: source,
            summary: summary,
            vodService: vodService,
            playerController: player,
            settingsController: settings,
            historyRepository: history,
            favoritesRepository: favorites,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('上次看到：第02集 · 03:30'), findsOneWidget);
      await tester.tap(find.text('继续播放'));
      await tester.pumpAndSettle();
      expect(player.position, const Duration(minutes: 3, seconds: 30));

      // M4 P2：销毁详情页时同步刷入最新进度并解绑回调，后续 completed 事件不会触发已销毁页面连播。
      player.debugEmitProgress(
        const Duration(minutes: 4, seconds: 15),
        const Duration(minutes: 20),
      );
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pumpAndSettle();
      expect(history.findFor('src_demo', 'v1')?.positionMs, 255000);

      final titleBefore = player.currentTitle;
      player.debugEmitCompleted();
      await tester.pump();
      expect(player.currentTitle, titleBefore);
    });
  });

  group('M4 专项回归 · UNC/localFile 阻断、封面协议清洗与快捷键修饰键过滤', () {
    test('备份导出剔除 localFile 源与路径，导入严禁接受 localFile / Windows UNC 源', () async {
      final srcA = SourceRepository();
      final favA = FavoritesRepository();
      final histA = WatchHistoryRepository();
      final setA = AppSettingsController();
      await Future.wait([srcA.load(), favA.load(), histA.load(), setA.load()]);

      await srcA.addSource(
        VideoSource(
          id: 'online_m3u',
          name: '在线列表',
          type: VideoSourceType.m3uPlaylist,
          m3uInputMode: M3uInputMode.url,
          url: 'https://example.com/list.m3u8',
          localFilePath: r'C:\Users\secret_user\leak.m3u',
          createdAt: DateTime.utc(2026, 12, 24),
        ),
      );
      await srcA.addSource(
        VideoSource(
          id: 'local_only',
          name: '本地文件源',
          type: VideoSourceType.m3uPlaylist,
          m3uInputMode: M3uInputMode.localFile,
          localFilePath: r'D:\movies\local.m3u',
          createdAt: DateTime.utc(2026, 12, 24),
        ),
      );

      final backupA = BackupService(
        sourceRepository: srcA,
        favorites: favA,
        history: histA,
        settings: setA,
      );
      final exportedText = backupA.exportJson();
      expect(exportedText, isNot(contains('secret_user')));
      expect(exportedText, isNot(contains('local.m3u')));
      expect(exportedText, isNot(contains('localFilePath')));

      final payload = jsonDecode(exportedText) as Map<String, dynamic>;
      (payload['sources'] as List).addAll([
        {
          'id': 'unc_attack',
          'name': 'SMB哈希窃取源',
          'type': 'm3uPlaylist',
          'm3uInputMode': 'localFile',
          'localFilePath': r'\\attacker.example.com\share\evil.m3u',
          'createdAt': '2026-12-24T00:00:00.000Z',
        },
        {
          'id': 'local_inject',
          'name': '伪造本地源',
          'type': 'm3uPlaylist',
          'm3uInputMode': 'localFile',
          'localFilePath': r'D:\videos\a.m3u8',
          'createdAt': '2026-12-24T00:00:00.000Z',
        },
      ]);

      SharedPreferences.setMockInitialValues({});
      final srcB = SourceRepository();
      final favB = FavoritesRepository();
      final histB = WatchHistoryRepository();
      final setB = AppSettingsController();
      await Future.wait([srcB.load(), favB.load(), histB.load(), setB.load()]);

      final backupB = BackupService(
        sourceRepository: srcB,
        favorites: favB,
        history: histB,
        settings: setB,
      );
      final report = await backupB.importJson(jsonEncode(payload));
      expect(report.sourcesAdded, 1);
      expect(report.sourcesSkipped, 2);
      expect(srcB.sources.single.id, 'online_m3u');
      expect(srcB.sources.single.localFilePath, isNull);
    });

    test('VodService 直接拦截 Windows UNC 本地 M3U 路径，绝不触发 SMB 读取', () async {
      final service = VodService();
      final uncSource = VideoSource(
        id: 'unc_1',
        name: 'UNC 路径测试',
        type: VideoSourceType.m3uPlaylist,
        m3uInputMode: M3uInputMode.localFile,
        localFilePath: r'\\192.0.2.99\share\steal.m3u',
        createdAt: DateTime.utc(2026, 12, 24),
      );

      await expectLater(
        () => service.fetchPage(uncSource, allowLan: true),
        throwsA(
          predicate<VodParseException>((e) => e.message.contains('UNC')),
        ),
      );
    });

    test('WatchHistoryEntry 与 FavoriteEntry 反序列化与落盘均剥离非 http(s) 封面', () {
      final hist = WatchHistoryEntry.tryFromJson({
        'sourceId': 's1',
        'vodId': 'v1',
        'vodName': '测试',
        'pic': r'\\attacker\share\cover.png',
        'lineIndex': 0,
        'episodeIndex': 0,
      });
      final fav = FavoriteEntry.tryFromJson({
        'sourceId': 's1',
        'vodId': 'v1',
        'vodName': '测试',
        'pic': 'file:///etc/passwd',
      });
      final validFav = FavoriteEntry.tryFromJson({
        'sourceId': 's1',
        'vodId': 'v2',
        'vodName': '合法封面',
        'pic': 'https://example.com/poster.jpg',
      });

      expect(hist?.pic, isEmpty);
      expect(fav?.pic, isEmpty);
      expect(validFav?.pic, 'https://example.com/poster.jpg');
    });

    testWidgets('PlayerKeyboardScope 过滤 Ctrl / Alt / Meta 组合键，防 Ctrl+P / Alt+N 误触',
        (tester) async {
      final player = AppPlayerController(enableNativePlayer: false);
      final settings = AppSettingsController();
      await settings.load();
      addTearDown(() async {
        await player.disposeOnce();
        settings.dispose();
      });

      var prevCalls = 0;
      var nextCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerKeyboardScope(
            videoKey: GlobalKey<VideoState>(),
            playerController: player,
            settingsController: settings,
            onPreviousEpisode: () => prevCalls += 1,
            onNextEpisode: () => nextCalls += 1,
            child: const Scaffold(body: SizedBox.expand()),
          ),
        ),
      );
      await tester.pump();

      // Ctrl + P 不应触发上一集。
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyP);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyP);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(prevCalls, 0);

      // Alt + N 不应触发下一集。
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyN);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyN);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      expect(nextCalls, 0);

      // 无修饰键单按 P / N 正常触发。
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyP);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyP);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyN);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyN);
      expect(prevCalls, 1);
      expect(nextCalls, 1);
    });
  });
}

class _FakeVodService extends VodService {
  _FakeVodService(this._detail);
  final VodDetail _detail;

  @override
  Future<VodDetail> fetchDetail(
    VideoSource source,
    VodSummary summary, {
    required bool allowLan,
  }) async =>
      _detail;
}
