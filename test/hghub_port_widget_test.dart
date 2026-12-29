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
}

class _SilentVodService extends VodService {
  @override
  Future<VodPageResult> search(
    VideoSource source,
    String keyword, {
    int page = 1,
    required bool allowLan,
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
