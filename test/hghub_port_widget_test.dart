import 'dart:async';

import 'package:ding_xiaobao_box/core/network/proxy_config.dart';
import 'package:ding_xiaobao_box/data/models/library_models.dart';
import 'package:ding_xiaobao_box/data/models/video_source.dart';
import 'package:ding_xiaobao_box/data/models/vod_models.dart';
import 'package:ding_xiaobao_box/data/repositories/library_repository.dart';
import 'package:ding_xiaobao_box/data/repositories/search_history_repository.dart';
import 'package:ding_xiaobao_box/data/repositories/source_repository.dart';
import 'package:ding_xiaobao_box/services/app_player_controller.dart';
import 'package:ding_xiaobao_box/services/backup_service.dart';
import 'package:ding_xiaobao_box/services/settings_service.dart';
import 'package:ding_xiaobao_box/services/update_service.dart';
import 'package:ding_xiaobao_box/services/vod_service.dart';
import 'package:ding_xiaobao_box/ui/pages/browse_page.dart';
import 'package:ding_xiaobao_box/ui/pages/library_page.dart';
import 'package:ding_xiaobao_box/ui/pages/search_page.dart';
import 'package:ding_xiaobao_box/ui/pages/settings_page.dart';
import 'package:ding_xiaobao_box/ui/pages/sources_page.dart';
import 'package:ding_xiaobao_box/ui/pages/vod_detail_page.dart';
import 'package:ding_xiaobao_box/ui/widgets/player_viewport.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('搜索页展示范围切换、搜索历史，点击历史可回填', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final sources = SourceRepository();
    final settings = AppSettingsController();
    final history = WatchHistoryRepository();
    final favorites = FavoritesRepository();
    final searchHistory = SearchHistoryRepository();
    final player = AppPlayerController(enableNativePlayer: false);
    addTearDown(() async {
      await player.disposeOnce();
      sources.dispose();
      settings.dispose();
      history.dispose();
      favorites.dispose();
      searchHistory.dispose();
    });
    await Future.wait([
      sources.load(),
      settings.load(),
      history.load(),
      favorites.load(),
      searchHistory.load(),
    ]);
    await sources.addSource(
      VideoSource(
        id: 's1',
        name: '测试源',
        url: 'https://example.com/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 27),
        tags: const ['主力'],
      ),
    );
    await searchHistory.add('星际穿越');

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SearchPage(
            sourceRepository: sources,
            settingsController: settings,
            vodService: _SilentVodService(),
            playerController: player,
            historyRepository: history,
            favoritesRepository: favorites,
            searchHistoryRepository: searchHistory,
            onOpenSources: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('search_scope_all')), findsOneWidget);
    expect(find.byKey(const ValueKey('search_scope_current')), findsOneWidget);
    expect(find.byKey(const ValueKey('search_scope_selected')), findsOneWidget);
    expect(find.text('星际穿越'), findsOneWidget);
    // 当前源模式下隐藏不适用的标签筛选，切到全部源后可见。
    expect(find.text('主力'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('search_scope_all')));
    await tester.pumpAndSettle();
    expect(find.text('主力'), findsOneWidget);

    await tester.tap(find.text('星际穿越'));
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byType(TextField).first).controller?.text,
      '星际穿越',
    );
  });

  testWidgets('片库历史支持多选批量删除，追更页签可见', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final sources = SourceRepository();
    final settings = AppSettingsController();
    final history = WatchHistoryRepository();
    final favorites = FavoritesRepository();
    final follows = FollowRepository();
    final player = AppPlayerController(enableNativePlayer: false);
    addTearDown(() async {
      await player.disposeOnce();
      sources.dispose();
      settings.dispose();
      history.dispose();
      favorites.dispose();
      follows.dispose();
    });
    await Future.wait([
      sources.load(),
      settings.load(),
      history.load(),
      favorites.load(),
      follows.load(),
    ]);
    await sources.addSource(
      VideoSource(
        id: 's1',
        name: '测试源',
        url: 'https://example.com/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 27),
      ),
    );
    await history.upsert(
      WatchHistoryEntry(
        sourceId: 's1',
        sourceName: '测试源',
        vodId: 'v1',
        vodName: '历史片甲',
        lineIndex: 0,
        episodeIndex: 0,
        updatedAt: DateTime.utc(2026, 12, 27, 10),
      ),
    );
    await history.upsert(
      WatchHistoryEntry(
        sourceId: 's1',
        sourceName: '测试源',
        vodId: 'v2',
        vodName: '历史片乙',
        lineIndex: 0,
        episodeIndex: 0,
        updatedAt: DateTime.utc(2026, 12, 27, 11),
      ),
    );
    await follows.upsert(
      FollowEntry(
        sourceId: 's1',
        sourceName: '测试源',
        vodId: 'v9',
        vodName: '追更片',
        remarks: '更新至3集',
        knownEpisodeCount: 2,
        hasUpdate: true,
        addedAt: DateTime.utc(2026, 12, 27),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: LibraryPage(
          sourceRepository: sources,
          settingsController: settings,
          vodService: VodService(),
          playerController: player,
          historyRepository: history,
          favoritesRepository: favorites,
          followRepository: follows,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('追更 (1)'), findsOneWidget);
    await tester.tap(find.text('多选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('历史片甲'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('删除所选'));
    await tester.pumpAndSettle();
    expect(find.text('历史片甲'), findsNothing);
    expect(find.text('历史片乙'), findsOneWidget);

    await tester.tap(find.text('追更 (1)'));
    await tester.pumpAndSettle();
    expect(find.text('追更片'), findsOneWidget);
    expect(find.textContaining('有新集'), findsOneWidget);
  });

  testWidgets('设置页展示网络代理三态，视频源页可按标签筛选', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final sources = SourceRepository();
    final settings = AppSettingsController();
    final history = WatchHistoryRepository();
    final favorites = FavoritesRepository();
    final player = AppPlayerController(enableNativePlayer: false);
    final update = UpdateService();
    addTearDown(() async {
      await player.disposeOnce();
      sources.dispose();
      settings.dispose();
      history.dispose();
      favorites.dispose();
      update.dispose();
    });
    await Future.wait([
      sources.load(),
      settings.load(),
      history.load(),
      favorites.load(),
    ]);
    await sources.addSource(
      VideoSource(
        id: 's1',
        name: '主力源',
        url: 'https://a.example.com/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 27),
        tags: const ['主力'],
      ),
    );
    await sources.addSource(
      VideoSource(
        id: 's2',
        name: '动漫源',
        url: 'https://b.example.com/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 27),
        tags: const ['动漫'],
      ),
    );

    final backup = BackupService(
      sourceRepository: sources,
      favorites: favorites,
      history: history,
      settings: settings,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          settingsController: settings,
          sourceRepository: sources,
          favoritesRepository: favorites,
          historyRepository: history,
          backupService: backup,
          playerController: player,
          updateService: update,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('网络代理'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('网络代理'), findsOneWidget);
    expect(find.text('跟随系统'), findsWidgets);
    expect(find.text('自定义 HTTP(S)'), findsOneWidget);
    expect(find.text('关闭代理'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SourcesPage(
            sourceRepository: sources,
            settingsController: settings,
            vodService: VodService(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('主力源'), findsOneWidget);
    expect(find.text('动漫源'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilterChip, '动漫'));
    await tester.pumpAndSettle();
    expect(find.text('动漫源'), findsOneWidget);
    expect(find.text('主力源'), findsNothing);
  });

  testWidgets('P1-1：目标源已有旧历史时换源仍对齐当前集数与进度', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final source = VideoSource(
      id: 'src_b',
      name: '源B',
      url: 'https://b.example.com/api.php/provide/vod',
      createdAt: DateTime.utc(2026, 12, 27),
    );
    const summary = VodSummary(id: 'vb', name: '换源对齐剧', typeId: '1');
    final detail = VodDetail(
      id: 'vb',
      name: '换源对齐剧',
      typeId: '1',
      playSources: [
        PlaySource(
          name: '主线',
          episodes: [
            for (var i = 1; i <= 8; i++)
              PlayEpisode(
                title: '第0$i集',
                url: 'https://example.com/b$i.m3u8',
                isDirectStream: true,
                resumeId: 'ep_b$i',
              ),
          ],
        ),
      ],
    );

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
        sourceId: 'src_b',
        sourceName: '源B',
        vodId: 'vb',
        vodName: '换源对齐剧',
        lineIndex: 0,
        lineName: '主线',
        episodeIndex: 2,
        episodeTitle: '第03集',
        episodeId: 'ep_b3',
        positionMs: 45000,
        durationMs: 1200000,
        updatedAt: DateTime.utc(2026, 12, 20),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: VodDetailPage(
          source: source,
          summary: summary,
          vodService: _DetailOnlyVodService(detail),
          playerController: player,
          settingsController: settings,
          historyRepository: history,
          favoritesRepository: favorites,
          autoPlayOnOpen: true,
          alignEpisodeTitle: '第08集',
          alignEpisodeIndex: 7,
          inheritPosition: const Duration(minutes: 12),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(player.currentTitle, contains('第08集'));
    expect(player.currentUrlSanitized, contains('b8.m3u8'));
    expect(player.position, const Duration(minutes: 12));
    expect(player.currentTitle, isNot(contains('第03集')));
  });

  testWidgets('FIX-01: 设置页实际点击自定义 HTTP(S) 展开输入框并保存生效', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final sources = SourceRepository();
    final settings = AppSettingsController();
    final favorites = FavoritesRepository();
    final history = WatchHistoryRepository();
    final player = AppPlayerController(enableNativePlayer: false);
    final updateService = UpdateService();
    addTearDown(() async {
      await player.disposeOnce();
      sources.dispose();
      settings.dispose();
      favorites.dispose();
      history.dispose();
      updateService.dispose();
    });
    await Future.wait([
      sources.load(),
      settings.load(),
      favorites.load(),
      history.load(),
    ]);
    final backup = BackupService(
      sourceRepository: sources,
      favorites: favorites,
      history: history,
      settings: settings,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          settingsController: settings,
          sourceRepository: sources,
          favoritesRepository: favorites,
          historyRepository: history,
          backupService: backup,
          playerController: player,
          updateService: updateService,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final customChip = find.text('自定义 HTTP(S)');
    await tester.ensureVisible(customChip);
    await tester.tap(customChip);
    await tester.pumpAndSettle();

    expect(find.widgetWithText(TextField, '代理主机'), findsOneWidget);
    expect(find.widgetWithText(TextField, '端口'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, '代理主机'), '127.0.0.1');
    await tester.enterText(find.widgetWithText(TextField, '端口'), '7890');
    final saveBtn = find.text('保存自定义代理');
    await tester.ensureVisible(saveBtn);
    await tester.tap(saveBtn);
    await tester.pumpAndSettle();

    expect(settings.proxy.mode, NetworkProxyMode.custom);
    expect(settings.proxy.host, '127.0.0.1');
    expect(settings.proxy.port, 7890);
  });

  testWidgets('FIX-07: 360px 窄屏 PlayerViewport 无溢出且字幕弹窗点大立即选中', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final settings = AppSettingsController();
    final player = AppPlayerController(enableNativePlayer: false);
    addTearDown(() async {
      await player.disposeOnce();
      settings.dispose();
    });
    await settings.load();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlayerViewport(
            videoKey: GlobalKey<VideoState>(),
            playerController: player,
            settingsController: settings,
            onPreviousEpisode: () {},
            onNextEpisode: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('字幕'));
    await tester.pumpAndSettle();

    final largeFinder = find.widgetWithText(ChoiceChip, '大');
    await tester.ensureVisible(largeFinder);
    await tester.tap(largeFinder);
    await tester.pumpAndSettle();

    final largeChip = tester.widget<ChoiceChip>(largeFinder);
    expect(largeChip.selected, isTrue);
  });

  testWidgets('FIX-13/14/15/16: 删源不崩、切范围清转圈、改词翻页不串片、切排序零重搜、390px 30源无溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final sources = SourceRepository();
    final settings = AppSettingsController();
    final history = WatchHistoryRepository();
    final favorites = FavoritesRepository();
    final searchHistory = SearchHistoryRepository();
    final player = AppPlayerController(enableNativePlayer: false);
    final spyVod = _ControllableSearchVodService();
    addTearDown(() async {
      await player.disposeOnce();
      sources.dispose();
      settings.dispose();
      history.dispose();
      favorites.dispose();
      searchHistory.dispose();
    });
    await Future.wait([
      sources.load(),
      settings.load(),
      history.load(),
      favorites.load(),
      searchHistory.load(),
    ]);
    for (var i = 1; i <= 30; i++) {
      await sources.addSource(
        VideoSource(
          id: 's$i',
          name: '测试源$i',
          url: 'https://s$i.example.com/api.php/provide/vod',
          createdAt: DateTime.utc(2026, 12, 29),
        ),
      );
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SearchPage(
            sourceRepository: sources,
            settingsController: settings,
            vodService: spyVod,
            playerController: player,
            historyRepository: history,
            favoritesRepository: favorites,
            searchHistoryRepository: searchHistory,
            onOpenSources: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 390px + 30 sources in selectedSources: search box visible & zero overflow
    await tester.tap(find.byKey(const ValueKey('search_scope_selected')));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Switch back to currentSource and test slow search + scope switch clears spinner (FIX-14)
    await tester.tap(find.byKey(const ValueKey('search_scope_current')));
    await tester.pumpAndSettle();
    spyVod.holdNext = Completer<void>();
    await tester.enterText(find.byType(TextField), '星际');
    await tester.tap(find.byKey(const ValueKey('search_submit_button')));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('search_scope_all')));
    await tester.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    spyVod.holdNext?.complete();
    spyVod.holdNext = null;

    // FIX-15: search A -> edit query to B -> load more still pages A; sort triggers 0 network requests
    await tester.tap(find.byKey(const ValueKey('search_scope_current')));
    await tester.pumpAndSettle();
    spyVod.calls.clear();
    await tester.enterText(find.byType(TextField), '三体');
    await tester.tap(find.byKey(const ValueKey('search_submit_button')));
    await tester.pumpAndSettle();
    expect(spyVod.calls, ['三体:1']);

    await tester.tap(find.widgetWithText(ChoiceChip, '标题'));
    await tester.pumpAndSettle();
    expect(spyVod.calls.length, 1);

    await tester.enterText(find.byType(TextField), '流浪地球');
    await tester.pump();
    final loadMore = find.textContaining('加载更多');
    await tester.ensureVisible(loadMore);
    await tester.tap(loadMore);
    await tester.pumpAndSettle();
    expect(spyVod.calls, ['三体:1', '三体:2']);

    // FIX-13: deleting source does not crash SearchPage
    await sources.deleteSource('s1');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('FIX-18: SourcesPage 删除唯一带标签源后立即显示其余无标签源', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final sources = SourceRepository();
    final settings = AppSettingsController();
    addTearDown(() {
      sources.dispose();
      settings.dispose();
    });
    await Future.wait([sources.load(), settings.load()]);
    await sources.addSource(
      VideoSource(
        id: 'tagged',
        name: '标签源',
        url: 'https://tagged.example.com/api.php/provide/vod',
        tags: const ['国漫'],
        createdAt: DateTime.utc(2026, 12, 29),
      ),
    );
    await sources.addSource(
      VideoSource(
        id: 'plain',
        name: '无标签源',
        url: 'https://plain.example.com/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 29),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SourcesPage(
            sourceRepository: sources,
            settingsController: settings,
            vodService: _SilentVodService(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilterChip, '国漫'));
    await tester.pumpAndSettle();
    expect(find.text('无标签源'), findsNothing);

    await sources.deleteSource('tagged');
    await tester.pumpAndSettle();
    expect(find.text('无标签源'), findsOneWidget);
  });

  testWidgets('FIX-19 & FIX-20: 换源缺集不继承旧进度不污染历史，瞬间返回无卡死遮罩', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final sources = SourceRepository();
    final settings = AppSettingsController();
    final history = WatchHistoryRepository();
    final favorites = FavoritesRepository();
    final player = AppPlayerController(enableNativePlayer: false);
    addTearDown(() async {
      await player.disposeOnce();
      sources.dispose();
      settings.dispose();
      history.dispose();
      favorites.dispose();
    });
    await Future.wait([
      sources.load(),
      settings.load(),
      history.load(),
      favorites.load(),
    ]);

    final sourceB = VideoSource(
      id: 'b',
      name: '源B',
      url: 'https://b.example.com/api.php/provide/vod',
      createdAt: DateTime.utc(2026, 12, 29),
    );
    final sourceC = VideoSource(
      id: 'c',
      name: '源C',
      url: 'https://c.example.com/api.php/provide/vod',
      createdAt: DateTime.utc(2026, 12, 29),
    );
    await sources.addSource(sourceB);
    await sources.addSource(sourceC);

    const summary = VodSummary(id: 'v2', name: '测试剧', typeId: '1');
    const shortDetail = VodDetail(
      id: 'v2',
      name: '测试剧',
      typeId: '1',
      playSources: [
        PlaySource(
          name: '主线',
          episodes: [
            PlayEpisode(
              title: '第01集',
              url: 'https://b.example.com/1.m3u8',
              isDirectStream: true,
            ),
            PlayEpisode(
              title: '第02集',
              url: 'https://b.example.com/2.m3u8',
              isDirectStream: true,
            ),
          ],
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: VodDetailPage(
          source: sourceB,
          summary: summary,
          vodService: _DetailOnlyVodService(shortDetail),
          playerController: player,
          settingsController: settings,
          historyRepository: history,
          favoritesRepository: favorites,
          sourceRepository: sources,
          autoPlayOnOpen: true,
          alignEpisodeTitle: '第08集',
          alignEpisodeIndex: 7,
          inheritPosition: const Duration(minutes: 12),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(player.currentTitle, contains('第01集'));
    expect(player.position, Duration.zero);

    // Tap source switch -> instant empty result must NOT leave stuck dialog
    await tester.tap(find.byTooltip('换源'));
    await tester.pumpAndSettle();
    expect(find.text('未在其他源找到匹配作品'), findsOneWidget);
  });

  testWidgets('P1-D/P1-E/P1-F/P2-D: 取消新搜索不串片、第2页超时翻第3页仍可补回第2页、删源拦截迟到结果、60字长源名无溢出',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final sources = SourceRepository();
    final settings = AppSettingsController();
    final history = WatchHistoryRepository();
    final favorites = FavoritesRepository();
    final searchHistory = SearchHistoryRepository();
    final player = AppPlayerController(enableNativePlayer: false);
    final spyVod = _AdvancedSearchVodService();
    addTearDown(() async {
      await player.disposeOnce();
      sources.dispose();
      settings.dispose();
      history.dispose();
      favorites.dispose();
      searchHistory.dispose();
    });
    await Future.wait([
      sources.load(),
      settings.load(),
      history.load(),
      favorites.load(),
      searchHistory.load(),
    ]);
    await sources.addSource(
      VideoSource(
        id: 'a',
        name: '甲' * 55,
        url: 'https://a.example.com/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 29),
      ),
    );
    await sources.addSource(
      VideoSource(
        id: 'b',
        name: '备用源B',
        url: 'https://b.example.com/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 29),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SearchPage(
            sourceRepository: sources,
            settingsController: settings,
            vodService: spyVod,
            playerController: player,
            historyRepository: history,
            favoritesRepository: favorites,
            searchHistoryRepository: searchHistory,
            onOpenSources: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 切到全部源并搜索 A（第1页成功，含 3 页），验证 55 字长源名在 390px 下拉框零溢出（P2-D）
    await tester.tap(find.byKey(const ValueKey('search_scope_all')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '片A');
    await tester.tap(find.byKey(const ValueKey('search_submit_button')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // P1-D: 输片B点击搜索，挂起时切换范围取消，再点加载更多应仍按 片A 翻页！
    spyVod.holdNext = Completer<void>();
    await tester.enterText(find.byType(TextField), '片B');
    await tester.tap(find.byKey(const ValueKey('search_submit_button')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('search_scope_current')));
    await tester.pumpAndSettle();
    spyVod.holdNext?.complete();
    spyVod.holdNext = null;

    spyVod.calls.clear();
    spyVod.failPage2ForA = true;
    final loadMore1 = find.textContaining('加载更多');
    await tester.ensureVisible(loadMore1);
    await tester.tap(loadMore1);
    await tester.pumpAndSettle();
    expect(spyVod.calls.every((c) => c.startsWith('片A:')), isTrue);
    expect(find.text('重试失败源'), findsOneWidget);

    // P1-E: 第2页源A失败后直接翻第3页成功，再点“重试失败源”仍能精准补回第2页！
    spyVod.calls.clear();
    spyVod.failPage2ForA = false;
    final loadMore2 = find.textContaining('加载更多');
    await tester.ensureVisible(loadMore2);
    await tester.tap(loadMore2);
    await tester.pumpAndSettle();
    expect(spyVod.calls, contains('片A:a:3'));
    expect(find.text('重试失败源'), findsOneWidget);

    spyVod.calls.clear();
    await tester.tap(find.text('重试失败源'));
    await tester.pumpAndSettle();
    expect(spyVod.calls, ['片A:a:2']);
    expect(find.text('重试失败源'), findsNothing);

    // P1-F: 搜索在途期间删除源 b，随后 b 的迟到结果不得写入列表
    await tester.tap(find.byKey(const ValueKey('search_scope_all')));
    await tester.pumpAndSettle();
    spyVod.holdNext = Completer<void>();
    await tester.enterText(find.byType(TextField), '片C');
    await tester.tap(find.byKey(const ValueKey('search_submit_button')));
    await tester.pump();
    await sources.deleteSource('b');
    spyVod.holdNext?.complete();
    spyVod.holdNext = null;
    await tester.pumpAndSettle();
    expect(find.textContaining('片C a'), findsOneWidget);
    expect(find.textContaining('片C b'), findsNothing);
  });

  testWidgets('P1-E: 首次全部源搜索失败后重试成功，清空旧错误状态并展示结果', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final sources = SourceRepository();
    final settings = AppSettingsController();
    final history = WatchHistoryRepository();
    final favorites = FavoritesRepository();
    final searchHistory = SearchHistoryRepository();
    final player = AppPlayerController(enableNativePlayer: false);
    final vod = _AllFailThenRecoverVodService();
    addTearDown(() async {
      await player.disposeOnce();
      sources.dispose();
      settings.dispose();
      history.dispose();
      favorites.dispose();
      searchHistory.dispose();
    });
    await Future.wait([
      sources.load(),
      settings.load(),
      history.load(),
      favorites.load(),
      searchHistory.load(),
    ]);
    await sources.addSource(
      VideoSource(
        id: 'a',
        name: '源A',
        url: 'https://a.example.com/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 29),
      ),
    );
    await sources.addSource(
      VideoSource(
        id: 'b',
        name: '源B',
        url: 'https://b.example.com/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 29),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SearchPage(
            sourceRepository: sources,
            settingsController: settings,
            vodService: vod,
            playerController: player,
            historyRepository: history,
            favoritesRepository: favorites,
            searchHistoryRepository: searchHistory,
            onOpenSources: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('search_scope_all')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '恢复测试');
    await tester.tap(find.byKey(const ValueKey('search_submit_button')));
    await tester.pumpAndSettle();
    expect(find.text('全部目标源搜索失败，请检查网络或更换视频源。'), findsOneWidget);
    expect(find.text('重试失败源'), findsOneWidget);

    // 重试返回空结果但仍有第 2 页：旧“全部目标源搜索失败”必须清空，加载更多可见
    vod.shouldFail = false;
    await tester.tap(find.text('重试失败源'));
    await tester.pumpAndSettle();
    expect(find.text('全部目标源搜索失败，请检查网络或更换视频源。'), findsNothing);
    expect(find.textContaining('加载更多'), findsOneWidget);
  });

  testWidgets('P1-F 首页跨源合并海报删首源后自动切至第二源且可点击打开', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final sources = SourceRepository();
    final settings = AppSettingsController();
    final history = WatchHistoryRepository();
    final favorites = FavoritesRepository();
    final player = AppPlayerController(enableNativePlayer: false);
    addTearDown(() async {
      await player.disposeOnce();
      sources.dispose();
      settings.dispose();
      history.dispose();
      favorites.dispose();
    });
    await Future.wait([
      sources.load(),
      settings.load(),
      history.load(),
      favorites.load(),
    ]);
    await sources.addSource(
      VideoSource(
        id: 'a',
        name: '源A',
        url: 'https://a.example.com/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 29),
      ),
    );
    await sources.addSource(
      VideoSource(
        id: 'b',
        name: '源B',
        url: 'https://b.example.com/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 29),
      ),
    );
    await settings.setActiveSourceId('a');

    final vod = _CrossSourceMergeVodService();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BrowsePage(
            sourceRepository: sources,
            settingsController: settings,
            vodService: vod,
            playerController: player,
            historyRepository: history,
            favoritesRepository: favorites,
            onOpenSources: () {},
            onOpenBatchImport: () {},
            onOpenHistory: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('跨源最新'));
    await tester.pumpAndSettle();
    expect(find.text('同名合集片'), findsOneWidget);

    // 删掉合并海报的首选源 A：海报数量仍为 1，但必须已重算 primary 为源 B，点击能正常打开详情。
    await sources.deleteSource('a');
    await tester.pumpAndSettle();
    expect(find.text('同名合集片'), findsOneWidget);

    await tester.tap(find.text('同名合集片'));
    await tester.pumpAndSettle();
    expect(vod.openedDetailSourceIds, contains('b'));
    expect(find.textContaining('已删除或已变更'), findsNothing);
  });

  testWidgets('P1-G: 换源等待期间进入顶层覆盖页（模拟全屏）时绝不误替换顶层页', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final sources = SourceRepository();
    final settings = AppSettingsController();
    final history = WatchHistoryRepository();
    final favorites = FavoritesRepository();
    final player = AppPlayerController(enableNativePlayer: false);
    addTearDown(() async {
      await player.disposeOnce();
      sources.dispose();
      settings.dispose();
      history.dispose();
      favorites.dispose();
    });
    await Future.wait([
      sources.load(),
      settings.load(),
      history.load(),
      favorites.load(),
    ]);
    final srcA = VideoSource(
      id: 'a',
      name: '源A',
      url: 'https://a.example.com/api.php/provide/vod',
      createdAt: DateTime.utc(2026, 12, 29),
    );
    final srcB = VideoSource(
      id: 'b',
      name: '源B',
      url: 'https://b.example.com/api.php/provide/vod',
      createdAt: DateTime.utc(2026, 12, 29),
    );
    await sources.addSource(srcA);
    await sources.addSource(srcB);

    final hold = Completer<void>();
    final vod = _HoldSwitchVodService(hold);
    final navKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navKey,
        home: VodDetailPage(
          source: srcA,
          summary: const VodSummary(id: 'va', name: '全屏测试剧', typeId: '1'),
          vodService: vod,
          playerController: player,
          settingsController: settings,
          historyRepository: history,
          favoritesRepository: favorites,
          sourceRepository: sources,
          autoPlayOnOpen: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('换源'));
    await tester.pump();

    // 换源检索挂起期间推入一个新顶层路由（模拟全屏页）
    navKey.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Center(child: Text('模拟全屏层'))),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('模拟全屏层'), findsOneWidget);

    hold.complete();
    await tester.pumpAndSettle();

    // 顶层“模拟全屏层”必须完好保留，绝不能弹出换源面板覆盖或替换它。
    expect(find.text('模拟全屏层'), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.textContaining('匹配度'), findsNothing);
    expect(find.text('未在其他源找到匹配作品'), findsNothing);
  });

  testWidgets('P1-F 并发汇总过滤已删源 + P2-E 跨源模式撤销局域网权限自动重载公网源', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final sources = SourceRepository();
    final settings = AppSettingsController();
    final history = WatchHistoryRepository();
    final favorites = FavoritesRepository();
    final player = AppPlayerController(enableNativePlayer: false);
    addTearDown(() async {
      await player.disposeOnce();
      sources.dispose();
      settings.dispose();
      history.dispose();
      favorites.dispose();
    });
    await Future.wait([
      sources.load(),
      settings.load(),
      history.load(),
      favorites.load(),
    ]);
    await settings.setAllowLanSources(true);
    await sources.addSource(
      VideoSource(
        id: 'a',
        name: '源A',
        url: 'https://a.example.com/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 29),
      ),
    );
    await sources.addSource(
      VideoSource(
        id: 'b',
        name: '源B',
        url: 'https://b.example.com/api.php/provide/vod',
        createdAt: DateTime.utc(2026, 12, 29),
      ),
    );
    await settings.setActiveSourceId('b');

    final holdB = Completer<void>();
    final vod = _ConcurrentCrossSourceVodService(holdB);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BrowsePage(
            sourceRepository: sources,
            settingsController: settings,
            vodService: vod,
            playerController: player,
            historyRepository: history,
            favoritesRepository: favorites,
            onOpenSources: () {},
            onOpenBatchImport: () {},
            onOpenHistory: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1) 真实制造并发跨源时序：开启 B 挂起开关 → 点击“跨源最新” → 确认 A 已返回进入 hits 且 B 仍在挂起 → 删除 A → 放行 B → 汇总不得恢复 A（P1-F）
    vod.armHoldForB = true;
    await tester.tap(find.text('跨源最新'));
    await tester.pump();
    await tester.pump();
    expect(vod.aReturned, isTrue);
    expect(vod.bWaiting, isTrue);
    await sources.deleteSource('a');
    holdB.complete();
    await tester.pumpAndSettle();
    expect(find.text('独属于A的影片'), findsNothing);
    expect(find.text('公网源B影片'), findsOneWidget);

    // 2) 跨源模式下撤销局域网权限：自动重载允许访问的公网源而非停在空屏（P2-E）
    vod.crossFetchCountForB = 0;
    await settings.setAllowLanSources(false);
    await tester.pumpAndSettle();
    expect(vod.crossFetchCountForB, greaterThan(0));
    expect(find.text('公网源B影片'), findsOneWidget);
  });

  testWidgets('P1-A 设置页 A(慢)→B→A(快) 序号守卫不误弹第一次 A 的失败提示', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final slowA = Completer<bool>();
    var callIdx = 0;
    final sources = SourceRepository();
    final settings = AppSettingsController();
    final favorites = FavoritesRepository();
    final history = WatchHistoryRepository();
    final player = AppPlayerController(
      enableNativePlayer: false,
      proxyApplyOverrideForTest: (_) {
        callIdx += 1;
        if (callIdx == 1) return slowA.future;
        return Future<bool>.value(true);
      },
    );
    final updateService = UpdateService();
    addTearDown(() async {
      if (!slowA.isCompleted) slowA.complete(false);
      await player.disposeOnce();
      sources.dispose();
      settings.dispose();
      favorites.dispose();
      history.dispose();
      updateService.dispose();
    });
    await Future.wait([
      sources.load(),
      settings.load(),
      favorites.load(),
      history.load(),
    ]);
    final backup = BackupService(
      sourceRepository: sources,
      favorites: favorites,
      history: history,
      settings: settings,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          settingsController: settings,
          sourceRepository: sources,
          favoritesRepository: favorites,
          historyRepository: history,
          backupService: backup,
          playerController: player,
          updateService: updateService,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final offChip = find.widgetWithText(ChoiceChip, '关闭代理');
    final sysChip = find.widgetWithText(ChoiceChip, '跟随系统');
    await tester.ensureVisible(offChip);

    // 1) A(慢) 开始
    await tester.tap(offChip);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(callIdx, 1);

    // 2) 切 B(快)
    await tester.tap(sysChip);
    await tester.pumpAndSettle();

    // 3) 切回 A(快)
    ScaffoldMessenger.of(tester.element(find.byType(SettingsPage)))
        .clearSnackBars();
    await tester.pump();
    await tester.tap(offChip);
    await tester.pumpAndSettle();
    expect(
      find.text('代理设置已保存，将在新请求与下次起播时生效。'),
      findsOneWidget,
    );

    // 4) 清掉当前提示后让第一次 A(慢) 迟到返回 false，绝不能误弹失败 SnackBar
    ScaffoldMessenger.of(tester.element(find.byType(SettingsPage)))
        .clearSnackBars();
    await tester.pump();
    slowA.complete(false);
    await tester.pumpAndSettle();
    expect(
      find.text('代理设置已保存，但播放内核应用或回读失败，下次起播前将强制复核并拦截。'),
      findsNothing,
    );
  });

  testWidgets('P1-A 设置页自定义代理带空格/http:// 规范化保存后正常弹出成功提示', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final sources = SourceRepository();
    final settings = AppSettingsController();
    final favorites = FavoritesRepository();
    final history = WatchHistoryRepository();
    final player = AppPlayerController(enableNativePlayer: false);
    final updateService = UpdateService();
    addTearDown(() async {
      await player.disposeOnce();
      sources.dispose();
      settings.dispose();
      favorites.dispose();
      history.dispose();
      updateService.dispose();
    });
    await Future.wait([
      sources.load(),
      settings.load(),
      favorites.load(),
      history.load(),
    ]);
    final backup = BackupService(
      sourceRepository: sources,
      favorites: favorites,
      history: history,
      settings: settings,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          settingsController: settings,
          sourceRepository: sources,
          favoritesRepository: favorites,
          historyRepository: history,
          backupService: backup,
          playerController: player,
          updateService: updateService,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final customChip = find.text('自定义 HTTP(S)');
    await tester.ensureVisible(customChip);
    await tester.tap(customChip);
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextField, '代理主机'),
      '  http://127.0.0.1/  ',
    );
    await tester.enterText(find.widgetWithText(TextField, '端口'), ' 7890 ');
    final saveBtn = find.text('保存自定义代理');
    await tester.ensureVisible(saveBtn);
    await tester.tap(saveBtn);
    await tester.pumpAndSettle();

    expect(settings.proxy.mode, NetworkProxyMode.custom);
    expect(settings.proxy.host, '127.0.0.1');
    expect(settings.proxy.port, 7890);
    expect(
      find.text('代理设置已保存，将在新请求与下次起播时生效。'),
      findsOneWidget,
    );
  });
}


class _DetailOnlyVodService extends VodService {
  _DetailOnlyVodService(this.detail);
  final VodDetail detail;

  @override
  Future<VodDetail> fetchDetail(
    VideoSource source,
    VodSummary summary, {
    required bool allowLan,
    bool Function()? allowLanProvider,
  }) async =>
      detail;

  @override
  Future<VodPageResult> search(
    VideoSource source,
    String keyword, {
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    Duration? timeout,
  }) async {
    return const VodPageResult(
      page: 1,
      pageCount: 1,
      limit: 20,
      total: 0,
      categories: [],
      items: [],
    );
  }
}

class _SilentVodService extends VodService {
  @override
  Future<VodPageResult> fetchPage(
    VideoSource source, {
    String? typeId,
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    bool forceRefresh = false,
    Duration? timeout,
  }) async {
    return const VodPageResult(
      page: 1,
      pageCount: 1,
      limit: 20,
      total: 0,
      categories: [],
      items: [],
    );
  }

  @override
  Future<VodPageResult> search(
    VideoSource source,
    String keyword, {
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    Duration? timeout,
  }) async {
    return const VodPageResult(
      page: 1,
      pageCount: 1,
      limit: 20,
      total: 0,
      categories: [],
      items: [],
    );
  }
}

class _ControllableSearchVodService extends VodService {
  Completer<void>? holdNext;
  final List<String> calls = [];

  @override
  Future<VodPageResult> fetchPage(
    VideoSource source, {
    String? typeId,
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    bool forceRefresh = false,
    Duration? timeout,
  }) async {
    return const VodPageResult(
      page: 1,
      pageCount: 1,
      limit: 20,
      total: 0,
      categories: [],
      items: [],
    );
  }

  @override
  Future<VodPageResult> search(
    VideoSource source,
    String keyword, {
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    Duration? timeout,
  }) async {
    calls.add('$keyword:$page');
    if (holdNext != null) {
      await holdNext!.future;
    }
    return VodPageResult(
      page: page,
      pageCount: 2,
      limit: 20,
      total: 40,
      categories: const [],
      items: [
        VodSummary(
          id: '${keyword}_p$page',
          name: '$keyword 第$page页',
          typeId: '1',
        ),
      ],
    );
  }
}

class _AdvancedSearchVodService extends VodService {
  Completer<void>? holdNext;
  bool failPage2ForA = false;
  final List<String> calls = [];

  @override
  Future<VodPageResult> fetchPage(
    VideoSource source, {
    String? typeId,
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    bool forceRefresh = false,
    Duration? timeout,
  }) async {
    return const VodPageResult(
      page: 1,
      pageCount: 1,
      limit: 20,
      total: 0,
      categories: [],
      items: [],
    );
  }

  @override
  Future<VodPageResult> search(
    VideoSource source,
    String keyword, {
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    Duration? timeout,
  }) async {
    calls.add('$keyword:${source.id}:$page');
    if (holdNext != null) {
      await holdNext!.future;
    }
    if (source.id == 'a' && page == 2 && failPage2ForA) {
      throw TimeoutException('page 2 timeout');
    }
    return VodPageResult(
      page: page,
      pageCount: source.id == 'a' ? 3 : 1,
      limit: 20,
      total: source.id == 'a' ? 60 : 10,
      categories: const [],
      items: [
        VodSummary(
          id: '${source.id}_${keyword}_$page',
          name: '$keyword ${source.id} 第$page页',
          typeId: '1',
        ),
      ],
    );
  }
}

class _CrossSourceMergeVodService extends VodService {
  final List<String> openedDetailSourceIds = [];

  @override
  Future<VodPageResult> fetchPage(
    VideoSource source, {
    String? typeId,
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    bool forceRefresh = false,
    Duration? timeout,
  }) async {
    return VodPageResult(
      page: 1,
      pageCount: 1,
      limit: 20,
      total: 1,
      categories: const [],
      items: [
        VodSummary(
          id: '${source.id}_merge1',
          name: '同名合集片',
          typeId: '1',
          playFrom: '主线',
        ),
      ],
    );
  }

  @override
  Future<VodDetail> fetchDetail(
    VideoSource source,
    VodSummary summary, {
    required bool allowLan,
    bool Function()? allowLanProvider,
  }) async {
    openedDetailSourceIds.add(source.id);
    return VodDetail(
      id: summary.id,
      name: summary.name,
      typeId: '1',
      playSources: const [],
    );
  }
}

class _HoldSwitchVodService extends VodService {
  _HoldSwitchVodService(this.hold);
  final Completer<void> hold;

  @override
  Future<VodDetail> fetchDetail(
    VideoSource source,
    VodSummary summary, {
    required bool allowLan,
    bool Function()? allowLanProvider,
  }) async {
    return VodDetail(
      id: summary.id,
      name: summary.name,
      typeId: '1',
      playSources: const [],
    );
  }

  @override
  Future<VodPageResult> search(
    VideoSource source,
    String keyword, {
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    Duration? timeout,
  }) async {
    await hold.future;
    return const VodPageResult(
      page: 1,
      pageCount: 1,
      limit: 20,
      total: 1,
      categories: [],
      items: [
        VodSummary(id: 'vb', name: '全屏测试剧', typeId: '1'),
      ],
    );
  }
}

class _AllFailThenRecoverVodService extends VodService {
  bool shouldFail = true;

  @override
  Future<VodPageResult> fetchPage(
    VideoSource source, {
    String? typeId,
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    bool forceRefresh = false,
    Duration? timeout,
  }) async {
    return const VodPageResult(
      page: 1,
      pageCount: 1,
      limit: 20,
      total: 0,
      categories: [],
      items: [],
    );
  }

  @override
  Future<VodPageResult> search(
    VideoSource source,
    String keyword, {
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    Duration? timeout,
  }) async {
    if (shouldFail) {
      throw TimeoutException('mock all failed');
    }
    return VodPageResult(
      page: page,
      pageCount: 2,
      limit: 20,
      total: 20,
      categories: const [],
      items: const [],
    );
  }
}

class _ConcurrentCrossSourceVodService extends VodService {
  _ConcurrentCrossSourceVodService(this.holdB);

  final Completer<void> holdB;
  bool armHoldForB = false;
  bool aReturned = false;
  bool bWaiting = false;
  int crossFetchCountForB = 0;

  @override
  Future<VodPageResult> fetchPage(
    VideoSource source, {
    String? typeId,
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    bool forceRefresh = false,
    Duration? timeout,
  }) async {
    if (source.id == 'b' && armHoldForB && !holdB.isCompleted) {
      bWaiting = true;
      await holdB.future;
      bWaiting = false;
    }
    if (source.id == 'a') {
      aReturned = true;
    }
    if (source.id == 'b' && forceRefresh) {
      crossFetchCountForB += 1;
    }
    return VodPageResult(
      page: 1,
      pageCount: 1,
      limit: 20,
      total: 1,
      categories: const [],
      items: [
        VodSummary(
          id: '${source.id}_v1',
          name: source.id == 'a' ? '独属于A的影片' : '公网源B影片',
          typeId: '1',
          playFrom: '主线',
        ),
      ],
    );
  }
}
