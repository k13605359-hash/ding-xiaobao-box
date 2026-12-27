import 'dart:convert';
import 'dart:io';

import 'package:ding_xiaobao_box/core/constants/app_meta.dart';
import 'package:ding_xiaobao_box/data/models/library_models.dart';
import 'package:ding_xiaobao_box/data/models/video_source.dart';
import 'package:ding_xiaobao_box/data/models/vod_models.dart';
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
    test('观看历史按最新在前去重持久化，含 episodeId 且正确判定可续播与已看完', () async {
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
        episodeId: 'ep_abc123',
        positionMs: 120000,
        durationMs: 1800000,
        updatedAt: DateTime.utc(2026, 12, 27, 10, 0),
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
        updatedAt: DateTime.utc(2026, 12, 27, 11, 0),
      );

      expect(unfinished.canResume, isTrue);
      expect(unfinished.isFinished, isFalse);
      expect(finished.isFinished, isTrue);
      expect(finished.canResume, isFalse);

      await repo.upsert(unfinished);
      await repo.upsert(finished);
      expect(repo.items.first.vodId, 'v2');

      final reloaded = WatchHistoryRepository();
      await reloaded.load();
      expect(reloaded.items, hasLength(2));
      expect(reloaded.findFor('s1', 'v1')?.positionMs, 120000);
      expect(reloaded.findFor('s1', 'v1')?.episodeId, 'ep_abc123');
    });

    test('收藏夹 toggle 切换并正确持久化', () async {
      final favs = FavoritesRepository();
      await favs.load();

      final entry = FavoriteEntry(
        sourceId: 's1',
        sourceName: '测试源',
        vodId: 'v1',
        vodName: '收藏测试',
        addedAt: DateTime.utc(2026, 12, 27),
      );

      expect(await favs.toggle(entry), isTrue);
      expect(favs.isFavorite('s1', 'v1'), isTrue);

      final reloaded = FavoritesRepository();
      await reloaded.load();
      expect(reloaded.isFavorite('s1', 'v1'), isTrue);

      expect(await favs.toggle(entry), isFalse);
      expect(favs.isFavorite('s1', 'v1'), isFalse);
    });
  });

  group('AppSettingsController · 默认跟随系统、倍速与自定义名称/图标', () {
    test('默认 ThemeMode.system，主题/倍速/自定义软件名称与图标持久化与一键恢复', () async {
      final tempDir = await Directory.systemTemp.createTemp('dxb_brand_test_');
      addTearDown(() => tempDir.delete(recursive: true));

      final settings = AppSettingsController(iconStorageDirOverride: tempDir);
      await settings.load();

      expect(settings.themeMode, ThemeMode.system);
      expect(settings.displayAppName, AppMeta.appName);
      expect(settings.autoPlayNext, isTrue);
      expect(settings.resumePlayback, isTrue);
      expect(settings.playbackSpeed, 1.0);

      await settings.setThemeMode(ThemeMode.light);
      await settings.setAutoPlayNext(false);
      await settings.setResumePlayback(false);
      await settings.setPlaybackSpeed(1.5);
      await settings.setCustomAppName('我的私人影院');

      // 拒绝非图片魔数。
      final badIconErr = await settings.setCustomAppIconFromBytes(
        Uint8List.fromList([0x4D, 0x5A, 0x90, 0x00, 0x01, 0x02]),
      );
      expect(badIconErr, isNotNull);
      expect(settings.customAppIconBytes, isNull);

      // 写入合法 PNG 魔数图标。
      final validPng = Uint8List.fromList([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
      ]);
      final okErr = await settings.setCustomAppIconFromBytes(validPng);
      expect(okErr, isNull);
      expect(settings.customAppIconBytes, isNotNull);
      expect(settings.hasCustomBranding, isTrue);

      // 重新加载验证持久化。
      final reloaded = AppSettingsController(iconStorageDirOverride: tempDir);
      await reloaded.load();
      expect(reloaded.themeMode, ThemeMode.light);
      expect(reloaded.autoPlayNext, isFalse);
      expect(reloaded.resumePlayback, isFalse);
      expect(reloaded.playbackSpeed, 1.5);
      expect(reloaded.displayAppName, '我的私人影院');
      expect(reloaded.customAppIconBytes, isNotNull);

      // 一键恢复默认。
      await reloaded.resetBranding();
      expect(reloaded.displayAppName, AppMeta.appName);
      expect(reloaded.customAppIconBytes, isNull);
      expect(reloaded.hasCustomBranding, isFalse);
    });
  });

  group('SourceRepository & BackupService · 老版 M3U 平滑升级、UNC 拦截与防覆盖', () {
    test('SourceRepository.load 自动平滑跳过旧版 m3uPlaylist，仅保留标准 JSON 源', () async {
      SharedPreferences.setMockInitialValues({
        AppMeta.sourcesPrefsKey: jsonEncode([
          {
            'id': 'legacy_m3u',
            'name': '旧直播列表',
            'type': 'm3uPlaylist',
            'm3uInputMode': 'url',
            'url': 'https://example.com/old.m3u8',
            'createdAt': '2026-12-24T00:00:00.000Z',
          },
          {
            'id': 'std_json',
            'name': '标准点播源',
            'type': 'standardJson',
            'url': 'https://example.com/api.php/provide/vod',
            'createdAt': '2026-12-24T00:00:00.000Z',
          },
        ]),
      });

      final repo = SourceRepository();
      await repo.load();
      expect(repo.sources, hasLength(1));
      expect(repo.sources.single.id, 'std_json');
    });

    test('备份导出导入回环：跳过旧版 M3U / 危险源，不导出安全开关，保留自定义软件名', () async {
      final srcA = SourceRepository();
      final favA = FavoritesRepository();
      final histA = WatchHistoryRepository();
      final setA = AppSettingsController();
      await Future.wait([srcA.load(), favA.load(), histA.load(), setA.load()]);

      await srcA.addSource(
        VideoSource(
          id: 'src_1',
          name: '公网测试源',
          url: 'https://example.com/api.php/provide/vod',
          createdAt: DateTime.utc(2026, 12, 27),
        ),
      );
      await favA.upsert(
        FavoriteEntry(
          sourceId: 'src_1',
          sourceName: '公网测试源',
          vodId: '100',
          vodName: '示例剧',
          addedAt: DateTime.utc(2026, 12, 27),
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
          updatedAt: DateTime.utc(2026, 12, 27, 12, 0),
        ),
      );
      await setA.setAllowLanSources(true);
      await setA.setThemeMode(ThemeMode.light);
      await setA.setPlaybackSpeed(1.25);
      await setA.setCustomAppName('专属盒子');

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

      // 注入恶意源、旧版 M3U 源和试图篡改 allowLanSources。
      (decoded['sources'] as List).addAll([
        {
          'id': 'evil_1',
          'name': '恶意源',
          'type': 'standardJson',
          'url': 'file:///etc/passwd',
          'createdAt': '2026-12-27T00:00:00.000Z',
        },
        {
          'id': 'legacy_m3u',
          'name': '旧版 M3U',
          'type': 'm3uPlaylist',
          'm3uInputMode': 'localFile',
          'localFilePath': r'\\attacker\share\evil.m3u',
          'createdAt': '2026-12-27T00:00:00.000Z',
        },
      ]);
      (decoded['settings'] as Map)['allowLanSources'] = true;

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
      expect(report.sourcesSkipped, 2);
      expect(report.favoritesMerged, 1);
      expect(report.historyMerged, 1);
      expect(srcB.sources.single.id, 'src_1');
      expect(setB.allowLanSources, isFalse);
      expect(setB.themeMode, ThemeMode.light);
      expect(setB.playbackSpeed, 1.25);
      expect(setB.displayAppName, '专属盒子');
    });

    test('本地文件导出拦截 UNC 路径与同名覆盖，并支持毫秒文件名与字节导入', () async {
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

      final name = BackupService.defaultFileName(
        DateTime.utc(2026, 12, 27, 8, 9, 10, 42),
      );
      expect(name, 'dingxiaobao_backup_20261227_080910_042.json');

      await expectLater(
        () => service.exportToFile(r'\\attacker\share\out.json'),
        throwsA(isA<BackupFormatException>()),
      );
      await expectLater(
        () => service.importFromFile(r'\\attacker\share\in.json'),
        throwsA(isA<BackupFormatException>()),
      );

      final tempDir = await Directory.systemTemp.createTemp('dxb_backup_test_');
      addTearDown(() => tempDir.delete(recursive: true));
      final path = '${tempDir.path}${Platform.pathSeparator}test.json';

      await service.exportToFile(path);
      expect(await File(path).exists(), isTrue);

      // 再次导出同名文件必须拒绝覆盖。
      await expectLater(
        () => service.exportToFile(path),
        throwsA(
          predicate<BackupFormatException>(
            (e) => e.message.contains('同名文件已存在'),
          ),
        ),
      );

      final report = await service.importFromFile(path);
      expect(report.settingsApplied, isTrue);
    });
  });

  group('VodDetailPage · 自动播放、4 列紧凑选集倒序、resumeId 精准续播与 leavePage 停播', () {
    testWidgets('进页自动播放首集、自动连播下一集、支持倒序切换与退出安全停播', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final source = VideoSource(
        id: 'src_demo',
        name: '测试源',
        url: 'https://example.com/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 27),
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
                resumeId: 'ep_01',
              ),
              PlayEpisode(
                title: '第02集',
                url: 'https://example.com/ep2.m3u8',
                isDirectStream: true,
                resumeId: 'ep_02',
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

      // 进详情自动开播第01集。
      expect(player.currentTitle, contains('第01集'));
      expect(player.currentUrlSanitized, contains('ep1.m3u8'));

      // 一键倒序按钮切换正常。
      expect(find.text('正序'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('episode_reverse_toggle')));
      await tester.pumpAndSettle();
      expect(find.text('倒序'), findsOneWidget);

      // 收藏并回报进度，触发自然播完自动连播第02集。
      await tester.tap(find.byTooltip('加入收藏'));
      await tester.pumpAndSettle();
      expect(favorites.isFavorite('src_demo', 'v1'), isTrue);

      player.debugEmitProgress(
        const Duration(minutes: 2),
        const Duration(minutes: 20),
      );
      await tester.pump();
      expect(history.findFor('src_demo', 'v1')?.positionMs, 120000);

      player.debugEmitCompleted();
      await tester.pumpAndSettle();
      expect(player.currentTitle, contains('第02集'));

      // 记录第02集进度并重开详情页，验证自动精准续播到 03:30。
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
      expect(player.currentTitle, contains('第02集'));
      expect(player.position, const Duration(minutes: 3, seconds: 30));

      // 离开详情页后刷盘进度并调用 leavePage 清空状态。
      player.debugEmitProgress(
        const Duration(minutes: 4, seconds: 15),
        const Duration(minutes: 20),
      );
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pumpAndSettle();
      expect(history.findFor('src_demo', 'v1')?.positionMs, 255000);
      expect(player.hasActiveMedia, isFalse);
    });
  });

  group('封面协议清洗与快捷键修饰键过滤', () {
    test('WatchHistoryEntry 与 FavoriteEntry 均剥离非 http(s) 封面', () {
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

    testWidgets('PlayerKeyboardScope 过滤 Ctrl / Alt / Meta 组合键',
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

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyP);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyP);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(prevCalls, 0);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyN);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyN);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      expect(nextCalls, 0);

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
