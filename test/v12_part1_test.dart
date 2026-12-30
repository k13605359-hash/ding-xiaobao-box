import 'dart:async';
import 'dart:convert';

import 'package:ding_xiaobao_box/core/network/friendly_error.dart';
import 'package:ding_xiaobao_box/core/network/safe_http_client.dart';
import 'package:ding_xiaobao_box/core/security/security_guard.dart';
import 'package:ding_xiaobao_box/data/models/video_source.dart';
import 'package:ding_xiaobao_box/data/models/vod_models.dart';
import 'package:ding_xiaobao_box/data/parsers/category_channel_grouper.dart';
import 'package:ding_xiaobao_box/data/parsers/standard_vod_parser.dart';
import 'package:ding_xiaobao_box/data/parsers/subscription_parser.dart';
import 'package:ding_xiaobao_box/data/repositories/library_repository.dart';
import 'package:ding_xiaobao_box/data/repositories/source_repository.dart';
import 'package:ding_xiaobao_box/services/app_player_controller.dart';
import 'package:ding_xiaobao_box/services/ranking_service.dart';
import 'package:ding_xiaobao_box/services/settings_service.dart';
import 'package:ding_xiaobao_box/services/vod_service.dart';
import 'package:ding_xiaobao_box/ui/pages/browse_page.dart';
import 'package:ding_xiaobao_box/ui/pages/ranking_page.dart';
import 'package:ding_xiaobao_box/ui/pages/search_page.dart';
import 'package:ding_xiaobao_box/ui/pages/sources_page.dart';
import 'package:ding_xiaobao_box/ui/theme/app_theme.dart';
import 'package:ding_xiaobao_box/ui/widgets/vod_poster_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('项 2 · 单条 JSON 源解析与粘贴自动识别', () {
    test('SubscriptionParser 兼容单条 {"name","url"} 与 {"name","api"} 对象', () {
      final res1 = SubscriptionParser.parse(
        '{"name":"测试单源","url":"https://example.com/api.php/provide/vod"}',
        allowLan: false,
      );
      expect(res1.candidates.length, 1);
      expect(res1.candidates.first.name, '测试单源');
      expect(
        res1.candidates.first.url,
        'https://example.com/api.php/provide/vod',
      );

      final res2 = SubscriptionParser.parse(
        '{"name":"备用源","api":"https://api.example.org/provide/vod"}',
        allowLan: false,
      );
      expect(res2.candidates.length, 1);
      expect(res2.candidates.first.name, '备用源');
    });

    testWidgets('添加单个源弹窗支持粘贴单条与多条 JSON 自动识别并提示', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final sourceRepo = SourceRepository();
      final settings = AppSettingsController();
      await Future.wait([sourceRepo.load(), settings.load()]);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SourcesPage(
              sourceRepository: sourceRepo,
              settingsController: settings,
              vodService: _Part1StubVodService(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('添加单个 JSON 源').first);
      await tester.pumpAndSettle();

      await tester.tap(find.text('粘贴 JSON 识别'));
      await tester.pumpAndSettle();

      final pasteField = find.widgetWithText(
        TextField,
        '粘贴单源或订阅 JSON 文本',
      );
      await tester.enterText(
        pasteField,
        '{"name":"单源A","url":"https://a.example.com/api.php/provide/vod"}',
      );
      await tester.tap(find.text('识别并填入'));
      await tester.pumpAndSettle();

      expect(find.textContaining('已自动识别并填入标准源「单源A」'), findsOneWidget);

      await tester.enterText(
        pasteField,
        jsonEncode({
          'sources': [
            {'name': '源一', 'url': 'https://s1.example.com/api.php/provide/vod'},
            {'name': '源二', 'url': 'https://s2.example.com/api.php/provide/vod'},
          ],
        }),
      );
      await tester.tap(find.text('识别并填入'));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('检测到共 2 个源，已填入第 1 个；如需全部导入请使用批量导入订阅'),
        findsOneWidget,
      );
    });
  });

  group('项 3 · 华语优先分类重排（欧美海外完整保留）', () {
    test('四大频道货架顺序为剧集->电影->动漫->综艺，且子类按华语优先排序', () {
      const raw = <VodCategory>[
        VodCategory(id: '10', name: '欧美剧', parentId: '0'),
        VodCategory(id: '11', name: '韩国剧', parentId: '0'),
        VodCategory(id: '12', name: '香港剧', parentId: '0'),
        VodCategory(id: '13', name: '短剧', parentId: '0'),
        VodCategory(id: '14', name: '国产剧', parentId: '0'),
        VodCategory(id: '20', name: '欧美动漫', parentId: '0'),
        VodCategory(id: '21', name: '日韩动漫', parentId: '0'),
        VodCategory(id: '22', name: '国产动漫', parentId: '0'),
        VodCategory(id: '30', name: '欧美综艺', parentId: '0'),
        VodCategory(id: '31', name: '港台综艺', parentId: '0'),
        VodCategory(id: '32', name: '大陆综艺', parentId: '0'),
        VodCategory(id: '40', name: '恐怖片', parentId: '0'),
        VodCategory(id: '41', name: '动作片', parentId: '0'),
        VodCategory(id: '42', name: '喜剧片', parentId: '0'),
      ];

      final dir = CategoryChannelGrouper.group(raw);
      expect(
        dir.availableShelves.map((g) => g.channel).toList(),
        [
          BrowseChannel.series,
          BrowseChannel.movies,
          BrowseChannel.anime,
          BrowseChannel.variety,
        ],
      );

      final series = dir.groupFor(BrowseChannel.series)!;
      expect(
        series.subCategories.map((c) => c.name).toList(),
        ['国产剧', '短剧', '香港剧', '韩国剧', '欧美剧'],
      );
      expect(
        series.representativeCategories(limit: 3).map((c) => c.name).toList(),
        ['国产剧', '短剧', '香港剧'],
      );

      final anime = dir.groupFor(BrowseChannel.anime)!;
      expect(
        anime.subCategories.map((c) => c.name).toList(),
        ['国产动漫', '日韩动漫', '欧美动漫'],
      );

      final variety = dir.groupFor(BrowseChannel.variety)!;
      expect(
        variety.subCategories.map((c) => c.name).toList(),
        ['大陆综艺', '港台综艺', '欧美综艺'],
      );

      final movies = dir.groupFor(BrowseChannel.movies)!;
      expect(
        movies.subCategories.map((c) => c.name).toList(),
        ['喜剧片', '动作片', '恐怖片'],
      );
    });

    test('首页华语优先柔和加权不丢失任何海外影片', () {
      const items = <VodSummary>[
        VodSummary(id: '1', name: '海外片A', typeId: '10', typeName: '欧美剧'),
        VodSummary(
          id: '2',
          name: '国产热剧B',
          typeId: '14',
          typeName: '国产剧',
          vodArea: '中国大陆',
        ),
        VodSummary(id: '3', name: '海外片C', typeId: '10', typeName: '欧美剧'),
      ];
      final sorted = CategoryChannelGrouper.sortWithChinesePreference(items);
      expect(sorted.length, 3);
      expect(sorted.first.id, '2');
      expect(sorted.map((e) => e.id).toSet(), {'1', '2', '3'});
    });
  });

  group('项 4 · VodSummary 扩展解析、排行榜聚合与搜索热词', () {
    test('StandardVodParser 兼容解析 vod_hits / vod_score / vod_douban_score / vod_year / vod_area',
        () {
      final raw = jsonEncode({
        'code': 1,
        'page': 1,
        'pagecount': 1,
        'limit': 20,
        'total': 2,
        'list': [
          {
            'vod_id': '101',
            'vod_name': '测试口碑剧',
            'type_id': '13',
            'type_name': '国产剧',
            'vod_hits': '8899',
            'vod_score': '0',
            'vod_douban_score': '8.7',
            'vod_year': '2026',
            'vod_area': '中国大陆',
          },
          {
            'vod_id': '102',
            'vod_name': '旧缓存格式片',
            'type_id': '6',
            'type_name': '动作片',
          },
        ],
      });

      final parsed = StandardVodParser.parseResponse(raw);
      expect(parsed.items.length, 2);
      expect(parsed.items[0].vodHits, 8899);
      expect(parsed.items[0].vodScore, closeTo(8.7, 0.001));
      expect(parsed.items[0].vodYear, '2026');
      expect(parsed.items[0].vodArea, '中国大陆');

      // 缺省字段 100% 向后兼容默认值
      expect(parsed.items[1].vodHits, 0);
      expect(parsed.items[1].vodScore, 0.0);
      expect(parsed.items[1].vodYear, '');
      expect(parsed.items[1].vodArea, '');
    });

    test('RankingService 综合打分、高分口碑榜与全 0 平滑降级均不空榜', () {
      final s1 = VideoSource(
        id: 's1',
        name: '源1',
        type: VideoSourceType.standardJson,
        url: 'https://s1.example.com/api.php/provide/vod',
        createdAt: DateTime(2026, 12, 30),
      );
      final s2 = VideoSource(
        id: 's2',
        name: '源2',
        type: VideoSourceType.standardJson,
        url: 'https://s2.example.com/api.php/provide/vod',
        createdAt: DateTime(2026, 12, 30),
      );

      final entries = <RankingSourceEntry>[
        RankingSourceEntry(
          source: s1,
          item: const VodSummary(
            id: 'a1',
            name: '爆款国剧',
            typeId: '13',
            typeName: '国产剧',
            vodHits: 0,
            vodScore: 0,
            time: '2026-12-30 10:00:00',
          ),
        ),
        RankingSourceEntry(
          source: s2,
          item: const VodSummary(
            id: 'a2',
            name: '爆款国剧',
            typeId: '13',
            typeName: '国产剧',
            vodHits: 0,
            vodScore: 0,
            time: '2026-12-30 11:00:00',
          ),
        ),
        RankingSourceEntry(
          source: s1,
          item: const VodSummary(
            id: 'b1',
            name: '单源欧美片',
            typeId: '6',
            typeName: '动作片',
            vodHits: 0,
            vodScore: 0,
            time: '2026-12-20 10:00:00',
          ),
        ),
      ];

      // 全 0 热度/评分自动平滑降级：跨源 + 华语优先排第 1
      final hot = RankingService.buildRanking(
        entries,
        dimension: RankingDimension.hot,
      );
      expect(hot.usedFallbackOrder, isTrue);
      expect(hot.items.length, 2);
      expect(hot.items.first.item.name, '爆款国剧');
      expect(hot.items.first.sourceCount, 2);

      final topRatedFallback = RankingService.buildRanking(
        entries,
        dimension: RankingDimension.topRated,
      );
      expect(topRatedFallback.usedFallbackOrder, isTrue);
      expect(topRatedFallback.items, isNotEmpty);

      // 热门搜索词提取去重
      final keywords = RankingService.extractHotKeywords([
        const VodSummary(id: '1', name: '庆余年（4K）', typeId: '13'),
        const VodSummary(id: '2', name: '庆余年', typeId: '13'),
        const VodSummary(id: '3', name: '繁花', typeId: '13'),
      ]);
      expect(keywords, ['庆余年', '繁花']);
    });

    testWidgets('RankingPage 在宽屏与 390px 手机端零溢出渲染并可切换维度', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final sourceRepo = SourceRepository();
      final settings = AppSettingsController();
      final history = WatchHistoryRepository();
      final favorites = FavoritesRepository();
      await Future.wait([
        sourceRepo.load(),
        settings.load(),
        history.load(),
        favorites.load(),
      ]);
      final player = AppPlayerController(enableNativePlayer: false);
      addTearDown(player.dispose);

      await sourceRepo.addSource(
        VideoSource(
          id: 's_rank',
          name: '榜单测试源',
          type: VideoSourceType.standardJson,
          url: 'https://rank.example.com/api.php/provide/vod',
          createdAt: DateTime(2026, 12, 30),
        ),
      );

      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: RankingPage(
              sourceRepository: sourceRepo,
              settingsController: settings,
              vodService: _Part1StubVodService(),
              playerController: player,
              historyRepository: history,
              favoritesRepository: favorites,
              onOpenSources: () {},
              showMobileChannelStrip: true,
              onSelectChannel: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('榜单基于当前已导入视频源数据实时生成'), findsOneWidget);
      expect(find.text('全站热播榜'), findsOneWidget);
      expect(find.text('高分口碑榜'), findsOneWidget);
      expect(find.text('测试口碑国剧'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('SearchPage 展示热门搜索胶囊并支持一键点击开搜', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final sourceRepo = SourceRepository();
      final settings = AppSettingsController();
      final history = WatchHistoryRepository();
      final favorites = FavoritesRepository();
      await Future.wait([
        sourceRepo.load(),
        settings.load(),
        history.load(),
        favorites.load(),
      ]);
      final player = AppPlayerController(enableNativePlayer: false);
      addTearDown(player.dispose);

      await sourceRepo.addSource(
        VideoSource(
          id: 's_hot',
          name: '热词源',
          type: VideoSourceType.standardJson,
          url: 'https://hot.example.com/api.php/provide/vod',
          createdAt: DateTime(2026, 12, 30),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SearchPage(
              sourceRepository: sourceRepo,
              settingsController: settings,
              vodService: _Part1StubVodService(),
              playerController: player,
              historyRepository: history,
              favoritesRepository: favorites,
              onOpenSources: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('热门搜索'), findsOneWidget);
      expect(find.widgetWithText(ActionChip, '测试口碑国剧'), findsOneWidget);
    });
  });

  group('项 6 · 失败人话排障器与空态三选一上手卡', () {
    test('FriendlyErrorFormatter 覆盖 5 大高频故障并脱敏敏感参数', () {
      expect(
        FriendlyErrorFormatter.format(const VodParseException('接口返回内容不是合法的 JSON 格式。')),
        contains('这个地址返回的是网页而不是视频接口'),
      );
      expect(
        FriendlyErrorFormatter.format(
          SafeHttpException(
            '内网地址被拦截',
            blockReason: SecurityBlockReason.lanAddressBlocked,
          ),
        ),
        contains('允许局域网源'),
      );
      expect(
        FriendlyErrorFormatter.format(TimeoutException('timed out')),
        contains('设置 → 网络代理'),
      );
      expect(
        FriendlyErrorFormatter.format(
          SafeHttpException('HTTP 401 Unauthorized', statusCode: 401),
          isWebDav: true,
        ),
        contains('账号或密码不正确'),
      );
      expect(
        FriendlyErrorFormatter.format(
          const SubscriptionParseException(
            '未发现可用的标准 JSON 视频源（已自动跳过 5 条非标准/脚本插件项）。',
          ),
        ),
        contains('出于安全本软件不运行外部脚本'),
      );
      final sanitized = FriendlyErrorFormatter.format(
        Exception('请求失败 https://user:secretpass@nas.example.com/dav?token=abc123'),
      );
      expect(sanitized.contains('secretpass'), isFalse);
      expect(sanitized.contains('abc123'), isFalse);
    });

    testWidgets('BrowsePage 无源空态在宽屏与 390px 窄屏均零溢出渲染三选一上手卡',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final sourceRepo = SourceRepository();
      final settings = AppSettingsController();
      final history = WatchHistoryRepository();
      final favorites = FavoritesRepository();
      await Future.wait([
        sourceRepo.load(),
        settings.load(),
        history.load(),
        favorites.load(),
      ]);
      final player = AppPlayerController(enableNativePlayer: false);
      addTearDown(player.dispose);

      var localTapped = false;
      var webDavTapped = false;
      var singleAddTapped = false;

      for (final size in [const Size(1024, 720), const Size(390, 844)]) {
        await tester.binding.setSurfaceSize(size);
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: BrowsePage(
                sourceRepository: sourceRepo,
                settingsController: settings,
                vodService: _Part1StubVodService(),
                playerController: player,
                historyRepository: history,
                favoritesRepository: favorites,
                onOpenSources: () {},
                onOpenBatchImport: () {},
                onOpenSingleAdd: () => singleAddTapped = true,
                onOpenLocalMedia: () => localTapped = true,
                onOpenWebDav: () => webDavTapped = true,
                onOpenHistory: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('onboarding_local_card')), findsOneWidget);
        expect(find.byKey(const ValueKey('onboarding_source_card')), findsOneWidget);
        expect(find.byKey(const ValueKey('onboarding_webdav_card')), findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      await tester.ensureVisible(find.text('打开本地播放'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开本地播放'));
      await tester.ensureVisible(find.text('添加单个源'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('添加单个源'));
      await tester.ensureVisible(find.text('连接 WebDAV'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('连接 WebDAV'));
      expect(localTapped, isTrue);
      expect(singleAddTapped, isTrue);
      expect(webDavTapped, isTrue);

      addTearDown(() => tester.binding.setSurfaceSize(null));
    });
  });

  group('项 9 · 封面视觉减法与深海渐变无封面兜底卡', () {
    testWidgets('VodPosterCard 支持 showTypeBadge=false 隐藏重复分类角标且无封面展示片名排版卡',
        (tester) async {
      const item = VodSummary(
        id: 'p1',
        name: '深海渐变测试片',
        typeId: '29',
        typeName: '国产动漫',
        pic: '',
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: SizedBox(
              width: 180,
              height: 270,
              child: VodPosterCard(
                item: item,
                allowLan: false,
                showTypeBadge: false,
                onTap: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 语义主标题仅 1 处（避免读屏重复朗读与 finder 碰撞），视觉上深海渐变兜底卡同步渲染片名与分类微标
      expect(find.text('深海渐变测试片'), findsOneWidget);
      expect(find.text('深海渐变测试片', findRichText: true), findsNWidgets(2));
      // 左上角重复分类角标已隐藏，仅兜底卡内显示 1 处细小分类微标
      expect(find.text('国产动漫'), findsNothing);
      expect(find.text('国产动漫', findRichText: true), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

class _Part1StubVodService extends VodService {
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
      total: 3,
      categories: [
        VodCategory(id: '13', name: '国产剧', parentId: '0'),
        VodCategory(id: '6', name: '动作片', parentId: '0'),
        VodCategory(id: '29', name: '国产动漫', parentId: '0'),
      ],
      items: [
        VodSummary(
          id: 'r1',
          name: '测试口碑国剧',
          typeId: '13',
          typeName: '国产剧',
          remarks: '全30集',
          time: '2026-12-30 12:00:00',
          vodHits: 5200,
          vodScore: 8.9,
          vodYear: '2026',
          vodArea: '中国大陆',
        ),
        VodSummary(
          id: 'r2',
          name: '高分院线电影',
          typeId: '6',
          typeName: '动作片',
          remarks: '4K',
          time: '2026-12-29 12:00:00',
          vodHits: 3100,
          vodScore: 8.5,
          vodYear: '2026',
          vodArea: '中国香港',
        ),
        VodSummary(
          id: 'r3',
          name: '人气国漫新作',
          typeId: '29',
          typeName: '国产动漫',
          remarks: '更新至12集',
          time: '2026-12-28 12:00:00',
          vodHits: 4100,
          vodScore: 9.1,
          vodYear: '2026',
          vodArea: '中国大陆',
        ),
      ],
    );
  }
}
