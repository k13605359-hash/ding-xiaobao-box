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
}


class _DetailOnlyVodService extends VodService {
  _DetailOnlyVodService(this.detail);
  final VodDetail detail;

  @override
  Future<VodDetail> fetchDetail(
    VideoSource source,
    VodSummary summary, {
    required bool allowLan,
  }) async =>
      detail;

  @override
  Future<VodPageResult> search(
    VideoSource source,
    String keyword, {
    int page = 1,
    required bool allowLan,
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
  Future<VodPageResult> search(
    VideoSource source,
    String keyword, {
    int page = 1,
    required bool allowLan,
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
  Future<VodPageResult> search(
    VideoSource source,
    String keyword, {
    int page = 1,
    required bool allowLan,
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
