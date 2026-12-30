import 'dart:convert';

import 'package:ding_xiaobao_box/app.dart';
import 'package:ding_xiaobao_box/core/constants/app_meta.dart';
import 'package:ding_xiaobao_box/core/security/security_guard.dart';
import 'package:ding_xiaobao_box/data/models/video_source.dart';
import 'package:ding_xiaobao_box/data/models/vod_models.dart';
import 'package:ding_xiaobao_box/data/parsers/category_channel_grouper.dart';
import 'package:ding_xiaobao_box/data/parsers/standard_vod_parser.dart';
import 'package:ding_xiaobao_box/data/repositories/library_repository.dart';
import 'package:ding_xiaobao_box/services/app_player_controller.dart';
import 'package:ding_xiaobao_box/services/settings_service.dart';
import 'package:ding_xiaobao_box/services/vod_service.dart';
import 'package:ding_xiaobao_box/ui/pages/vod_detail_page.dart';
import 'package:ding_xiaobao_box/ui/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('真机实测修复 · 网页分享线识别、m3u8 优先与零时长错误提示', () {
    test('SecurityGuard 拦截 /share/、/embed/、/player/、/vodplay/ 无后缀网页线，保留真实流与 /live/', () {
      expect(
        SecurityGuard.isDirectPlayableStreamUrl(
          'https://super.ffzy-online6.com/share/b7e21bd47130fce0c917dda4c3e6e30f',
        ),
        isFalse,
      );
      expect(
        SecurityGuard.isDirectPlayableStreamUrl(
          'https://cdn.example.com/embed/12345',
        ),
        isFalse,
      );
      expect(
        SecurityGuard.isDirectPlayableStreamUrl(
          'https://cdn.example.com/player/abc',
        ),
        isFalse,
      );
      expect(
        SecurityGuard.isDirectPlayableStreamUrl(
          'https://cdn.example.com/vodplay/100-1-1',
        ),
        isFalse,
      );
      // 带明确媒体扩展名的流即使路径含 share 也必须正常放行。
      expect(
        SecurityGuard.isDirectPlayableStreamUrl(
          'https://cdn.example.com/share/video/index.m3u8',
        ),
        isTrue,
      );
      expect(
        SecurityGuard.isDirectPlayableStreamUrl(
          'https://cdn.example.com/live/ch1',
        ),
        isTrue,
      );
      expect(
        SecurityGuard.directStreamPriorityScore(
          'https://cdn.example.com/index.m3u8',
          lineName: 'ffm3u8',
        ),
        greaterThan(
          SecurityGuard.directStreamPriorityScore(
            'https://cdn.example.com/movie.mp4',
            lineName: 'mp4',
          ),
        ),
      );
    });

    test('网页分享线零时长完播时明确报错且不触发自动连播下一集', () async {
      final controller = AppPlayerController(enableNativePlayer: false)
        ..strictUnreadyCompletedForTest = true;
      addTearDown(controller.disposeOnce);

      var completedCount = 0;
      await controller.openRemoteStream(
        'https://example.com/broken-stream',
        allowLan: false,
        onCompleted: () => completedCount += 1,
      );

      controller.debugEmitCompleted();
      await Future<void>.delayed(Duration.zero);

      expect(completedCount, 0);
      expect(controller.hasPlaybackError, isTrue);
      expect(controller.statusText, contains('无法解析视频流'));
    });

    testWidgets('详情页自动跳过 feifan 网页线直选 ffm3u8，且切换线路立刻自动起播对应剧集', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final settings = AppSettingsController();
      final history = WatchHistoryRepository();
      final favorites = FavoritesRepository();
      final player = AppPlayerController(enableNativePlayer: false);
      addTearDown(() async {
        await player.disposeOnce();
        settings.dispose();
        history.dispose();
        favorites.dispose();
      });
      await Future.wait([settings.load(), history.load(), favorites.load()]);

      final parsedSources = StandardVodParser.parsePlaySources(
        playFromRaw: r'feifan$$$ffm3u8$$$backupm3u8',
        playUrlRaw:
            r'第01集$https://super.ffzy-online6.com/share/b7e21bd47130fce0c917dda4c3e6e30f#第02集$https://super.ffzy-online6.com/share/abc123'
            r'$$$'
            r'第01集$https://cdn.example.com/ff/ep1.m3u8#第02集$https://cdn.example.com/ff/ep2.m3u8'
            r'$$$'
            r'第01集$https://cdn.example.com/bk/ep1.m3u8#第02集$https://cdn.example.com/bk/ep2.m3u8',
      );
      expect(parsedSources[0].isNonDirectLine, isTrue);
      expect(parsedSources[1].hasPlayableEpisodes, isTrue);

      final detail = VodDetail(
        id: 'hm2',
        name: '坏猴子第二季',
        typeId: '16',
        typeName: '欧美剧',
        playSources: parsedSources,
      );
      final source = VideoSource(
        id: 'ffzy',
        name: '非凡资源',
        type: VideoSourceType.standardJson,
        url: 'https://api.ffzyapi.com/api.php/provide/vod/',
        createdAt: DateTime.utc(2026, 12, 30),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: VodDetailPage(
            source: source,
            summary: const VodSummary(
              id: 'hm2',
              name: '坏猴子第二季',
              typeId: '16',
              typeName: '欧美剧',
            ),
            vodService: _DetailStubVodService(detail),
            playerController: player,
            settingsController: settings,
            historyRepository: history,
            favoritesRepository: favorites,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 自动跳过 feifan（非直链），直接开播 ffm3u8 第01集！
      expect(player.currentUrlSanitized, contains('/ff/ep1.m3u8'));
      expect(find.text('feifan（非直链）'), findsOneWidget);

      // 模拟看到第02集 01:30，然后点击切换至 backupm3u8 线路：无需再手动点集数，应直接续播第02集 01:30！
      await tester.tap(find.text('第02集'));
      await tester.pumpAndSettle();
      expect(player.currentUrlSanitized, contains('/ff/ep2.m3u8'));

      player.debugEmitProgress(
        const Duration(minutes: 1, seconds: 30),
        const Duration(minutes: 45),
      );
      await tester.pump();

      await tester.tap(find.text('backupm3u8'));
      await tester.pumpAndSettle();
      expect(player.currentUrlSanitized, contains('/bk/ep2.m3u8'));
      expect(player.position, const Duration(minutes: 1, seconds: 30));
    });

    testWidgets('白天与夜晚主题 ChoiceChip / FilterChip 选中与未选中均满足 WCAG >= 4.5 对比度',
        (tester) async {
      double contrastRatio(Color fg, Color bg) {
        final l1 = fg.computeLuminance();
        final l2 = bg.computeLuminance();
        final lighter = l1 > l2 ? l1 : l2;
        final darker = l1 > l2 ? l2 : l1;
        return (lighter + 0.05) / (darker + 0.05);
      }

      for (final theme in [AppTheme.light(), AppTheme.dark()]) {
        expect(theme.chipTheme.labelStyle is WidgetStateTextStyle, isFalse);

        final captured = <String, Color?>{};
        Widget labelProbe(String key) {
          return Builder(
            builder: (ctx) {
              captured[key] = DefaultTextStyle.of(ctx).style.color;
              return Text(key);
            },
          );
        }

        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(
                    label: labelProbe('choice_unselected'),
                    selected: false,
                    onSelected: (_) {},
                  ),
                  ChoiceChip(
                    label: labelProbe('choice_selected'),
                    selected: true,
                    onSelected: (_) {},
                  ),
                  FilterChip(
                    label: labelProbe('filter_unselected'),
                    selected: false,
                    onSelected: (_) {},
                  ),
                  FilterChip(
                    label: labelProbe('filter_selected'),
                    selected: true,
                    onSelected: (_) {},
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final unselectedBg = theme.chipTheme.backgroundColor!;
        final selectedBg = theme.chipTheme.selectedColor!;

        for (final key in ['choice_unselected', 'filter_unselected']) {
          final fg = captured[key];
          expect(fg, isNotNull, reason: '${theme.brightness} $key 缺少渲染文字色');
          expect(
            contrastRatio(fg!, unselectedBg),
            greaterThanOrEqualTo(4.5),
            reason: '${theme.brightness} $key 对比度不足',
          );
        }
        for (final key in ['choice_selected', 'filter_selected']) {
          final fg = captured[key];
          expect(fg, isNotNull, reason: '${theme.brightness} $key 缺少渲染文字色');
          expect(
            contrastRatio(fg!, selectedBg),
            greaterThanOrEqualTo(4.5),
            reason: '${theme.brightness} $key 对比度不足',
          );
        }
      }
    });
  });

  group('一级/二级分类智能分组引擎', () {
    test('精准归组非凡资源真实分类树：跳过空父节点与伦理杂类，划分电影/剧集/综艺/动漫', () {
      const raw = <VodCategory>[
        VodCategory(id: '1', name: '电影片', parentId: '0'),
        VodCategory(id: '2', name: '连续剧', parentId: '0'),
        VodCategory(id: '3', name: '综艺片', parentId: '0'),
        VodCategory(id: '4', name: '动漫片', parentId: '0'),
        VodCategory(id: '6', name: '动作片', parentId: '1'),
        VodCategory(id: '7', name: '喜剧片', parentId: '1'),
        VodCategory(id: '9', name: '科幻片', parentId: '1'),
        VodCategory(id: '20', name: '记录片', parentId: '1'),
        VodCategory(id: '34', name: '伦理片', parentId: '1'),
        VodCategory(id: '13', name: '国产剧', parentId: '2'),
        VodCategory(id: '16', name: '欧美剧', parentId: '2'),
        VodCategory(id: '36', name: '短剧', parentId: '2'),
        VodCategory(id: '25', name: '大陆综艺', parentId: '3'),
        VodCategory(id: '29', name: '国产动漫', parentId: '4'),
        VodCategory(id: '30', name: '日韩动漫', parentId: '4'),
      ];

      final dir = CategoryChannelGrouper.group(raw);
      expect(dir.hasStructuredChannels, isTrue);

      final movies = dir.groupFor(BrowseChannel.movies)!;
      expect(movies.subCategories.map((e) => e.name), [
        '喜剧片',
        '动作片',
        '科幻片',
        '记录片',
      ]);
      // 不包含空父节点「电影片」和「伦理片」。
      expect(movies.subCategories.any((e) => e.id == '1' || e.id == '34'), isFalse);

      final series = dir.groupFor(BrowseChannel.series)!;
      expect(series.subCategories.map((e) => e.name), ['国产剧', '短剧', '欧美剧']);

      final variety = dir.groupFor(BrowseChannel.variety)!;
      expect(variety.subCategories.map((e) => e.name), ['大陆综艺']);

      final anime = dir.groupFor(BrowseChannel.anime)!;
      expect(anime.subCategories.map((e) => e.name), ['国产动漫', '日韩动漫']);
    });
  });

  group('新 UI 全链路 · 左侧导航栏、首页分频道货架、二级分类与触底无限滚动', () {
    testWidgets('桌面端左侧栏切电影/剧集/片库、首页货架与滚动触底自动无缝加载第 2 页', (tester) async {
      SharedPreferences.setMockInitialValues({
        AppMeta.sourcesPrefsKey: jsonEncode([
          {
            'id': 's_rich',
            'name': '非凡测试源',
            'type': 'standardJson',
            'url': 'https://ff.example.com/api.php/provide/vod/',
            'createdAt': '2026-12-30T00:00:00.000Z',
          },
        ]),
        AppMeta.activeSourcePrefsKey: 's_rich',
      });

      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final vod = _RichChannelStubVodService();
      await tester.pumpWidget(
        DingXiaoBaoApp(
          initialDisclaimerAccepted: true,
          enableNativePlayer: false,
          vodService: vod,
        ),
      );
      await tester.pumpAndSettle();

      // 左侧常驻侧边栏包含全部核心入口。
      expect(find.byKey(const ValueKey('desktop_sidebar')), findsOneWidget);
      expect(find.text('首页'), findsOneWidget);
      expect(find.text('电影'), findsOneWidget);
      expect(find.text('剧集'), findsOneWidget);
      expect(find.text('综艺'), findsOneWidget);
      expect(find.text('动漫'), findsOneWidget);
      expect(find.text('片库追更'), findsOneWidget);
      expect(find.text('视频源'), findsOneWidget);

      // 首页展示分频道货架（电影精选 / 热播剧集 / 精选动漫）与最新更新无限片库。
      expect(find.text('电影精选'), findsOneWidget);
      expect(find.text('热播剧集'), findsOneWidget);
      expect(find.text('精选动漫'), findsOneWidget);
      expect(find.text('最新更新 · 无限片库'), findsOneWidget);

      // 向下滚动触底自动触发第 2 页无缝加载（无需手动点击下一页）。
      final scrollView = find.byType(CustomScrollView).first;
      final scrollable = find
          .descendant(of: scrollView, matching: find.byType(Scrollable))
          .first;
      await tester.scrollUntilVisible(
        find.text('第2页新片_1'),
        400,
        scrollable: scrollable,
      );
      await tester.pumpAndSettle();

      expect(vod.fetchedHomePages.contains(2), isTrue);
      expect(find.text('第2页新片_1'), findsOneWidget);

      // 点击左侧「电影」频道：展示电影专属二级分类（动作片 / 喜剧片）并可切换子类。
      await tester.tap(find.text('电影'));
      await tester.pumpAndSettle();
      expect(find.text('电影频道'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, '全部电影'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, '动作片'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, '喜剧片'), findsOneWidget);

      await tester.tap(find.widgetWithText(ChoiceChip, '喜剧片'));
      await tester.pumpAndSettle();
      expect(find.text('喜剧电影_1'), findsOneWidget);

      // 点击左侧「片库追更」直接显示内嵌个人片库页。
      await tester.tap(find.text('片库追更'));
      await tester.pumpAndSettle();
      expect(find.text('追更 (0)'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 切到 390px 手机端验证横向频道条与底部 4 导航零溢出。
      await tester.binding.setSurfaceSize(const Size(390, 844));
      await tester.pumpAndSettle();
      await tester.tap(find.text('首页'));
      await tester.pumpAndSettle();
      expect(find.text('推荐'), findsOneWidget);
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

class _DetailStubVodService extends VodService {
  _DetailStubVodService(this.detail);

  final VodDetail detail;

  @override
  Future<VodDetail> fetchDetail(
    VideoSource source,
    VodSummary summary, {
    required bool allowLan,
    bool Function()? allowLanProvider,
  }) async =>
      detail;
}

class _RichChannelStubVodService extends VodService {
  final Set<int> fetchedHomePages = <int>{};

  static const _categories = <VodCategory>[
    VodCategory(id: '1', name: '电影片', parentId: '0'),
    VodCategory(id: '2', name: '连续剧', parentId: '0'),
    VodCategory(id: '4', name: '动漫片', parentId: '0'),
    VodCategory(id: '6', name: '动作片', parentId: '1'),
    VodCategory(id: '7', name: '喜剧片', parentId: '1'),
    VodCategory(id: '13', name: '国产剧', parentId: '2'),
    VodCategory(id: '29', name: '国产动漫', parentId: '4'),
  ];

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
    if (typeId == null) {
      fetchedHomePages.add(page);
      final items = List.generate(
        20,
        (i) => VodSummary(
          id: 'home_${page}_$i',
          name: page == 1 ? '最新首屏片_${i + 1}' : '第2页新片_${i + 1}',
          typeId: '6',
          typeName: '动作片',
          remarks: 'HD',
          time: '2026-12-30 12:${(59 - i).toString().padLeft(2, '0')}:00',
        ),
      );
      return VodPageResult(
        page: page,
        pageCount: 2,
        limit: 20,
        total: 40,
        categories: _categories,
        items: items,
      );
    }

    if (typeId == '6') {
      return VodPageResult(
        page: page,
        pageCount: 2,
        limit: 20,
        total: 20,
        categories: _categories,
        items: List.generate(
          6,
          (i) => VodSummary(
            id: 'act_${page}_$i',
            name: '动作大片_${i + 1}',
            typeId: '6',
            typeName: '动作片',
            remarks: '4K',
            time: '2026-12-30 11:00:00',
          ),
        ),
      );
    }
    if (typeId == '7') {
      return VodPageResult(
        page: page,
        pageCount: 1,
        limit: 20,
        total: 4,
        categories: _categories,
        items: List.generate(
          4,
          (i) => VodSummary(
            id: 'com_${page}_$i',
            name: '喜剧电影_${i + 1}',
            typeId: '7',
            typeName: '喜剧片',
            remarks: 'HD',
            time: '2026-12-30 10:00:00',
          ),
        ),
      );
    }
    if (typeId == '13') {
      return VodPageResult(
        page: page,
        pageCount: 1,
        limit: 20,
        total: 4,
        categories: _categories,
        items: List.generate(
          4,
          (i) => VodSummary(
            id: 'ser_${page}_$i',
            name: '热播国产剧_${i + 1}',
            typeId: '13',
            typeName: '国产剧',
            remarks: '更新至12集',
            time: '2026-12-30 09:00:00',
          ),
        ),
      );
    }
    return VodPageResult(
      page: page,
      pageCount: 1,
      limit: 20,
      total: 4,
      categories: _categories,
      items: List.generate(
        4,
        (i) => VodSummary(
          id: 'ani_${page}_$i',
          name: '新番动漫_${i + 1}',
          typeId: '29',
          typeName: '国产动漫',
          remarks: '更新至8集',
          time: '2026-12-30 08:00:00',
        ),
      ),
    );
  }
}
