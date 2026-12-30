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
import 'package:ding_xiaobao_box/ui/pages/sources_page.dart';
import 'package:ding_xiaobao_box/ui/pages/vod_detail_page.dart';
import 'package:ding_xiaobao_box/ui/widgets/player_viewport.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  // 合法 1×1 像素 PNG（可通过 Flutter 图片解码器完整解码首帧）。
  final valid1x1Png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
  );

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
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

      // 写入合法可解码的 1×1 PNG 图标。
      final okErr = await settings.setCustomAppIconFromBytes(valid1x1Png);
      expect(okErr, isNull);
      expect(settings.customAppIconBytes, isNotNull);
      expect(settings.hasCustomBranding, isTrue);

      // P2-9：仅伪造 PNG 文件头的损坏图片必须拦截，且保留此前正常图标不覆盖。
      final corruptPng = Uint8List.fromList([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
      ]);
      final corruptErr = await settings.setCustomAppIconFromBytes(corruptPng);
      expect(corruptErr, isNotNull);
      expect(settings.customAppIconBytes, orderedEquals(valid1x1Png));

      // P2-10：23 个汉字加 1 个 Emoji（共 24 个可见字符）不得截断代理项半个表情。
      await settings.setCustomAppName('${'影' * 23}🎬多余字');
      expect(settings.displayAppName, '${'影' * 23}🎬');
      await settings.setCustomAppName('我的私人影院');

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

    test('P1-4/P1-6/P2-6/P2-7/P2-8：超 200 源完整回读、同址去重重映射、同 ID 异址隔离、旧 M3U 历史过滤与失效激活源修正',
        () async {
      // 1) 超过 200 个有效源 + 超长名称完整导出并回读到空白设备。
      final srcMany = SourceRepository();
      final favMany = FavoritesRepository();
      final histMany = WatchHistoryRepository();
      final setMany = AppSettingsController();
      await Future.wait([
        srcMany.load(),
        favMany.load(),
        histMany.load(),
        setMany.load(),
      ]);
      final bulkSources = List.generate(
        205,
        (i) => VideoSource(
          id: 'bulk_$i',
          name: i == 0 ? '超长名称${'片' * 120}' : '站点 $i',
          url: 'https://s$i.example.com/api.php/provide/vod',
          createdAt: DateTime.utc(2026, 12, 27),
        ),
      );
      await srcMany.addSources(bulkSources);
      final manyBackup = BackupService(
        sourceRepository: srcMany,
        favorites: favMany,
        history: histMany,
        settings: setMany,
      ).exportJson();

      SharedPreferences.setMockInitialValues({});
      final srcClean = SourceRepository();
      final favClean = FavoritesRepository();
      final histClean = WatchHistoryRepository();
      final setClean = AppSettingsController();
      await Future.wait([
        srcClean.load(),
        favClean.load(),
        histClean.load(),
        setClean.load(),
      ]);
      final manyReport = await BackupService(
        sourceRepository: srcClean,
        favorites: favClean,
        history: histClean,
        settings: setClean,
      ).importJson(manyBackup);
      expect(manyReport.sourcesAdded, 205);
      expect(srcClean.sources, hasLength(205));
      expect(setClean.activeSourceId, 'bulk_0');

      // 2) 跨设备同 URL 不同 ID 合并重映射；同 ID 不同 URL 隔离防串片；旧 M3U 历史收藏一并忽略。
      SharedPreferences.setMockInitialValues({
        AppMeta.activeSourcePrefsKey: 'dead_old_m3u',
      });
      final localSrc = SourceRepository();
      final localFav = FavoritesRepository();
      final localHist = WatchHistoryRepository();
      final localSet = AppSettingsController();
      await Future.wait([
        localSrc.load(),
        localFav.load(),
        localHist.load(),
        localSet.load(),
      ]);
      await localSrc.addSources([
        VideoSource(
          id: 'local_same_url',
          name: '本机站A',
          url: 'https://same.example.com/api.php/provide/vod',
          createdAt: DateTime.utc(2026, 12, 27),
        ),
        VideoSource(
          id: 'conflict_id',
          name: '本机甲站',
          url: 'https://site-a.example.com/api.php/provide/vod',
          createdAt: DateTime.utc(2026, 12, 27),
        ),
      ]);

      final incomingJson = jsonEncode({
        'format': BackupService.formatId,
        'schemaVersion': 1,
        'sources': [
          {
            'id': 'remote_same_url',
            'name': '他机站A',
            'type': 'standardJson',
            'url': 'https://SAME.example.com/api.php/provide/vod/',
            'createdAt': '2026-12-27T00:00:00.000Z',
          },
          {
            'id': 'conflict_id',
            'name': '他机乙站',
            'type': 'standardJson',
            'url': 'https://site-b.example.com/api.php/provide/vod',
            'createdAt': '2026-12-27T00:00:00.000Z',
          },
          {
            'id': 'obsolete_m3u',
            'name': '已淘汰M3U',
            'type': 'm3uPlaylist',
            'url': 'https://old.example.com/list.m3u8',
            'createdAt': '2026-12-27T00:00:00.000Z',
          },
        ],
        'favorites': [
          {
            'sourceId': 'remote_same_url',
            'sourceName': '他机站A',
            'vodId': 'v1',
            'vodName': '应重映射收藏',
          },
          {
            'sourceId': 'conflict_id',
            'sourceName': '他机乙站',
            'vodId': 'v2',
            'vodName': '同ID异址应隔离',
          },
          {
            'sourceId': 'obsolete_m3u',
            'sourceName': '已淘汰M3U',
            'vodId': 'v3',
            'vodName': '旧M3U应过滤',
          },
        ],
        'history': [
          {
            'sourceId': 'remote_same_url',
            'sourceName': '他机站A',
            'vodId': 'v1',
            'vodName': '应重映射历史',
            'lineIndex': 0,
            'episodeIndex': 0,
            'episodeTitle': '第1集',
          },
          {
            'sourceId': 'conflict_id',
            'sourceName': '他机乙站',
            'vodId': 'v2',
            'vodName': '同ID异址历史应隔离',
            'lineIndex': 0,
            'episodeIndex': 0,
            'episodeTitle': '第1集',
          },
          {
            'sourceId': 'obsolete_m3u',
            'sourceName': '已淘汰M3U',
            'vodId': 'v3',
            'vodName': '旧M3U历史应过滤',
            'lineIndex': 0,
            'episodeIndex': 0,
            'episodeTitle': '第1集',
          },
        ],
      });

      final report = await BackupService(
        sourceRepository: localSrc,
        favorites: localFav,
        history: localHist,
        settings: localSet,
      ).importJson(incomingJson);

      expect(report.sourcesAdded, 0);
      expect(localSrc.sources, hasLength(2));
      expect(
        localSrc.findById('conflict_id')?.url,
        'https://site-a.example.com/api.php/provide/vod',
      );
      expect(localFav.isFavorite('local_same_url', 'v1'), isTrue);
      expect(localFav.isFavorite('conflict_id', 'v2'), isFalse);
      expect(localFav.isFavorite('obsolete_m3u', 'v3'), isFalse);
      expect(localHist.findFor('local_same_url', 'v1'), isNotNull);
      expect(localHist.findFor('conflict_id', 'v2'), isNull);
      expect(localHist.findFor('obsolete_m3u', 'v3'), isNull);
      expect(localSet.activeSourceId, 'local_same_url');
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

    testWidgets('P1-2：切集失败后保留原播放选中态，原剧集播完仍可正确自动连播', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final source = VideoSource(
        id: 'src_p12',
        name: '测试源',
        url: 'https://example.com/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 27),
      );
      const summary = VodSummary(id: 'v_p12', name: '切集容错剧', typeId: '1');
      const detail = VodDetail(
        id: 'v_p12',
        name: '切集容错剧',
        typeId: '1',
        playSources: [
          PlaySource(
            name: '线路A',
            episodes: [
              PlayEpisode(
                title: '第01集',
                url: 'https://ok.example.com/ep1.m3u8',
                isDirectStream: true,
                resumeId: 'ep_p12_1',
              ),
              PlayEpisode(
                title: '第02集',
                url: 'https://bad.example.com/ep2.m3u8',
                isDirectStream: true,
                resumeId: 'ep_p12_2',
              ),
              PlayEpisode(
                title: '第03集',
                url: 'https://ok.example.com/ep3.m3u8',
                isDirectStream: true,
                resumeId: 'ep_p12_3',
              ),
            ],
          ),
        ],
      );

      final vodService = _FakeVodService(detail);
      var blockBadHost = true;
      final player = AppPlayerController(
        enableNativePlayer: false,
        hostLookup: (host) async {
          if (host == 'bad.example.com' && blockBadHost) {
            return [InternetAddress('127.0.0.1')];
          }
          return [InternetAddress('93.184.216.34')];
        },
      );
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
      expect(player.currentTitle, contains('第01集'));

      // 点击 DNS 被拦截的第02集：第01集继续生效，不被误改成第02集高亮。
      await tester.tap(find.text('第02集'));
      await tester.pumpAndSettle();
      expect(player.currentTitle, contains('第01集'));

      // 放行 bad 域名后触发第01集自然播完，应自动连播第02集（而非被忽略或跳到第03集）。
      blockBadHost = false;
      player.debugEmitProgress(
        const Duration(minutes: 5),
        const Duration(minutes: 5),
      );
      player.debugEmitCompleted();
      await tester.pumpAndSettle();
      expect(player.currentTitle, contains('第02集'));
    });

    testWidgets('P1-3：剧集被删后携带 episodeId 的旧历史不回退旧下标串进度', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final source = VideoSource(
        id: 'src_p13',
        name: '测试源',
        url: 'https://example.com/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 27),
      );
      const summary = VodSummary(id: 'v_p13', name: '重排防串剧', typeId: '1');
      // 原第2集已被删除，原第3集顶到了下标 1。
      const detail = VodDetail(
        id: 'v_p13',
        name: '重排防串剧',
        typeId: '1',
        playSources: [
          PlaySource(
            name: '线路A',
            episodes: [
              PlayEpisode(
                title: '第01集',
                url: 'https://example.com/ep1.m3u8',
                isDirectStream: true,
                resumeId: 'ep_01',
              ),
              PlayEpisode(
                title: '第03集',
                url: 'https://example.com/ep3.m3u8',
                isDirectStream: true,
                resumeId: 'ep_03',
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
      await history.upsert(
        WatchHistoryEntry(
          sourceId: 'src_p13',
          sourceName: '测试源',
          vodId: 'v_p13',
          vodName: '重排防串剧',
          lineIndex: 0,
          lineName: '线路A',
          episodeIndex: 1,
          episodeTitle: '第02集',
          episodeId: 'ep_02_deleted',
          positionMs: 1200000,
          durationMs: 2400000,
          updatedAt: DateTime.utc(2026, 12, 27),
        ),
      );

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

      // 找不到 ep_02_deleted 时，不能套用 20 分钟进度到顶替下标 1 的第03集。
      expect(player.currentTitle, contains('第01集'));
      expect(player.position, Duration.zero);
    });

    testWidgets('P2-5：上百集长剧使用限高懒加载选集网格，切倒序正常且零异常', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final source = VideoSource(
        id: 'src_long',
        name: '长剧源',
        url: 'https://example.com/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 27),
      );
      const summary = VodSummary(id: 'v_long', name: '百集长剧', typeId: '1');
      final detail = VodDetail(
        id: 'v_long',
        name: '百集长剧',
        typeId: '1',
        playSources: [
          PlaySource(
            name: '主线',
            episodes: List.generate(
              120,
              (i) => PlayEpisode(
                title: '第${i + 1}集',
                url: 'https://example.com/ep${i + 1}.m3u8',
                isDirectStream: true,
                resumeId: 'ep_long_${i + 1}',
              ),
            ),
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

      final grid = tester.widget<GridView>(find.byType(GridView));
      expect(grid.shrinkWrap, isFalse);
      await tester.tap(find.byKey(const ValueKey('episode_reverse_toggle')));
      await tester.pumpAndSettle();
      expect(find.text('第120集'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('P1-4：SourcesPage 单纯改名保留源 ID，真实更换站点地址时分配新源 ID 隔离旧历史收藏',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final srcRepo = SourceRepository();
      final settings = AppSettingsController();
      addTearDown(() {
        srcRepo.dispose();
        settings.dispose();
      });
      await Future.wait([srcRepo.load(), settings.load()]);
      await srcRepo.addSource(
        VideoSource(
          id: 'src_origin',
          name: '甲站',
          url: 'https://site-a.example.com/api.php/provide/vod',
          createdAt: DateTime.utc(2026, 12, 27),
        ),
      );
      await settings.setActiveSourceId('src_origin');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SourcesPage(
              sourceRepository: srcRepo,
              settingsController: settings,
              vodService: VodService(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) 单纯改名：ID 保持 src_origin。
      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, '源名称'),
        '甲站重命名',
      );
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(srcRepo.sources.single.id, 'src_origin');
      expect(srcRepo.sources.single.name, '甲站重命名');

      // 2) 真实更换站点地址：生成新源 ID 并同步更新 activeSourceId，避免串片。
      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, '标准 JSON 接口地址'),
        'https://site-b.example.com/api.php/provide/vod',
      );
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(srcRepo.sources.single.id, isNot('src_origin'));
      expect(settings.activeSourceId, srcRepo.sources.single.id);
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
    bool Function()? allowLanProvider,
  }) async =>
      _detail;
}
