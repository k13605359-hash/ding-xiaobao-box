import 'dart:async';

import 'package:ding_xiaobao_box/data/models/video_source.dart';
import 'package:ding_xiaobao_box/data/models/vod_models.dart';
import 'package:ding_xiaobao_box/data/repositories/library_repository.dart';
import 'package:ding_xiaobao_box/data/repositories/source_repository.dart';
import 'package:ding_xiaobao_box/services/app_player_controller.dart';
import 'package:ding_xiaobao_box/services/ranking_service.dart';
import 'package:ding_xiaobao_box/services/settings_service.dart';
import 'package:ding_xiaobao_box/services/vod_service.dart';
import 'package:ding_xiaobao_box/ui/pages/ranking_page.dart';
import 'package:ding_xiaobao_box/ui/pages/search_page.dart';
import 'package:ding_xiaobao_box/ui/pages/vod_detail_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

VideoSource _source(String id) => VideoSource(
  id: id,
  name: '片源$id',
  url: 'https://$id.example.com/api.php/provide/vod',
  createdAt: DateTime.utc(2026),
);

VodPageResult _page(String name) => VodPageResult(
  page: 1,
  pageCount: 1,
  limit: 20,
  total: 1,
  categories: const [],
  items: [VodSummary(id: 'v1', name: name, typeId: '1')],
);

class _VodService extends VodService {
  late Future<VodPageResult> Function(VideoSource, bool) loadPage;
  final searches = <String>[];

  @override
  Future<VodPageResult> fetchPage(
    VideoSource source, {
    String? typeId,
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    bool forceRefresh = false,
    Duration? timeout,
  }) => loadPage(source, allowLan);

  @override
  Future<VodPageResult> search(
    VideoSource source,
    String keyword, {
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    Duration? timeout,
  }) async {
    searches.add(keyword);
    return _page('搜索结果');
  }

  @override
  Future<VodDetail> fetchDetail(
    VideoSource source,
    VodSummary summary, {
    required bool allowLan,
    bool Function()? allowLanProvider,
  }) async => VodDetail(
    id: summary.id,
    name: summary.name,
    typeId: summary.typeId,
    playSources: [
      PlaySource(
        name: '测试线路',
        episodes: [
          for (final i in [1, 2])
            PlayEpisode(
              title: '第$i集',
              url: 'https://example.com/$i.m3u8',
              isDirectStream: true,
              resumeId: 'ep$i',
            ),
        ],
      ),
    ],
  );
}

void main() {
  final a = _source('a');
  final b = _source('b');
  late AppPlayerController player;
  late AppSettingsController settings;
  late WatchHistoryRepository history;
  late FavoritesRepository favorites;
  late SourceRepository sources;
  late _VodService vod;

  Future<void> prepare(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(1280, 860));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    player = AppPlayerController(enableNativePlayer: false);
    settings = AppSettingsController();
    history = WatchHistoryRepository();
    favorites = FavoritesRepository();
    sources = SourceRepository();
    vod = _VodService();
    addTearDown(() async {
      await player.disposeOnce();
      settings.dispose();
      history.dispose();
      favorites.dispose();
      sources.dispose();
    });
    await Future.wait([
      settings.load(),
      history.load(),
      favorites.load(),
      sources.load(),
    ]);
    await sources.addSource(a);
  }

  Future<void> openDetail(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: VodDetailPage(
          source: a,
          summary: const VodSummary(id: 'v1', name: '测试剧', typeId: '1'),
          vodService: vod,
          playerController: player,
          settingsController: settings,
          historyRepository: history,
          favoritesRepository: favorites,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  const nearEnd = Duration(seconds: 590);
  const duration = Duration(minutes: 10);

  for (final cancel in [false, true]) {
    final action = cancel ? '取消' : '关闭';
    testWidgets('P1-06 $action连播后播完退出，重进从下一集开始', (tester) async {
      await prepare(tester);
      await settings.setAutoPlayNext(cancel);
      await openDetail(tester);
      expect(player.currentTitle, contains('第1集'));
      player.debugEmitProgress(nearEnd, duration);
      await tester.pump();
      if (cancel) {
        await tester.tap(find.byKey(const ValueKey('next_episode_cancel')));
        await tester.pump();
      }
      player.debugEmitCompleted();
      await tester.pumpAndSettle();
      expect(player.currentTitle, contains('第1集'));
      expect(history.findFor(a.id, 'v1')?.episodeId, 'ep2');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(player.hasActiveMedia, isFalse);
      final saved = history.findFor(a.id, 'v1')!;
      expect(saved.episodeId, 'ep2');
      expect(saved.positionMs, 0);
      expect(saved.watchedEpisodeIds, contains('ep1'));
      await openDetail(tester);
      expect(player.currentTitle, contains('第2集'));
      player.debugEmitProgress(nearEnd, duration);
      player.debugEmitCompleted();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      final last = history.findFor(a.id, 'v1')!;
      expect(last.completedCurrentEpisode, isTrue);
      expect(last.watchedEpisodeIds, containsAll(['ep1', 'ep2']));
    });
  }

  testWidgets('P1-07 片尾暂停冻结倒计时，继续后递减，停止立即清除', (tester) async {
    await prepare(tester);
    await openDetail(tester);
    player.debugEmitProgress(nearEnd, duration);
    await tester.pump();
    expect(find.textContaining('（10s）'), findsOneWidget);
    player.debugEmitPlaying(false);
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('（10s）'), findsOneWidget);
    player.debugEmitPlaying(true);
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('（9s）'), findsOneWidget);
    await tester.tap(find.byTooltip('停止'));
    await tester.pumpAndSettle();
    expect(player.hasActiveMedia, isFalse);
    final card = find.byKey(const ValueKey('next_episode_countdown_card'));
    expect(card, findsNothing);
    expect(history.findFor(a.id, 'v1')?.position, nearEnd);
  });

  testWidgets('P1-07 倒计时期间退出只保存进度，不重建计时器', (tester) async {
    await prepare(tester);
    await openDetail(tester);
    player.debugEmitProgress(nearEnd, duration);
    await tester.pump();
    expect(find.textContaining('（10s）'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(history.findFor(a.id, 'v1')?.position, nearEnd);
    expect(player.hasActiveMedia, isFalse);
  });

  testWidgets('P1-08 删源后旧榜单不可点，剩余源刷新失败显示重试', (tester) async {
    await prepare(tester);
    await sources.addSource(b);
    vod.loadPage = (source, _) async => _page('影片${source.id}');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RankingPage(
            sourceRepository: sources,
            settingsController: settings,
            vodService: vod,
            playerController: player,
            historyRepository: history,
            favoritesRepository: favorites,
            onOpenSources: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final card = find.ancestor(
      of: find.text('影片a'),
      matching: find.byType(InkWell),
    );
    final oldTap = tester.widget<InkWell>(card.first).onTap!;
    final pending = Completer<VodPageResult>();
    vod.loadPage = (_, _) => pending.future;
    await sources.deleteSource(a.id);
    oldTap();
    await tester.pump();
    expect(find.byType(VodDetailPage), findsNothing);
    expect(find.text('影片a'), findsNothing);
    pending.completeError(StateError('源暂不可用'));
    await tester.pumpAndSettle();
    expect(find.text('影片a'), findsNothing);
    expect(find.text('重试'), findsOneWidget);
    vod.loadPage = (source, _) async => _page('影片${source.id}');
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('影片b'), findsOneWidget);
    expect(find.text('影片a'), findsNothing);
  });

  testWidgets('P2-02 恢复局域网权限后热词刷新，旧响应不覆盖且可点击搜索', (tester) async {
    await prepare(tester);
    await settings.setAllowLanSources(true);
    final pending = Completer<VodPageResult>();
    final requests = <bool>[];
    vod.loadPage = (_, allowLan) async {
      requests.add(allowLan);
      if (!allowLan) return pending.future;
      return _page(requests.length == 1 ? '初始热词' : '最新热词');
    };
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
            onOpenSources: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ActionChip, '初始热词'), findsOneWidget);
    await settings.setAllowLanSources(false);
    await tester.pump();
    expect(find.text('初始热词'), findsNothing);
    await settings.setAllowLanSources(true);
    await tester.pumpAndSettle();
    expect(requests, [true, false, true]);
    pending.complete(_page('过期热词'));
    await tester.pumpAndSettle();
    expect(find.text('过期热词'), findsNothing);
    await tester.tap(find.widgetWithText(ActionChip, '最新热词'));
    await tester.pumpAndSettle();
    expect(vod.searches, ['最新热词']);
    expect(find.text('搜索结果'), findsOneWidget);
  });

  test('P2-04 同名跨年或跨频道分榜，同年同频道仍跨源合并', () {
    RankingSourceEntry entry(
      VideoSource source,
      String year,
      String type,
      double score, {
      String pic = '',
    }) => RankingSourceEntry(
      source: source,
      item: VodSummary(
        id: '$year$type',
        name: '同名作品',
        typeId: '1',
        typeName: type,
        vodYear: year,
        vodScore: score,
        pic: pic,
      ),
    );

    final result = RankingService.buildRanking([
      entry(a, '2025', '电影', 6, pic: 'https://example.com/film.jpg'),
      entry(b, '2025', '动作片', 7),
      entry(a, '2026', '电影', 8),
      entry(b, '2025', '国产剧', 9),
    ], dimension: RankingDimension.topRated);
    expect(
      result.items.map(
        (item) => (
          item.item.vodYear,
          item.item.typeName,
          item.bestScore,
          item.sourceCount,
        ),
      ),
      [('2025', '国产剧', 9.0, 1), ('2026', '电影', 8.0, 1), ('2025', '电影', 7.0, 2)],
    );
  });
}
