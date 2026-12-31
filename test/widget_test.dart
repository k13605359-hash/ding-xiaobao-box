import 'dart:convert';

import 'package:ding_xiaobao_box/app.dart';
import 'package:ding_xiaobao_box/core/constants/app_meta.dart';
import 'package:ding_xiaobao_box/data/models/library_models.dart';
import 'package:ding_xiaobao_box/data/models/video_source.dart';
import 'package:ding_xiaobao_box/data/models/vod_models.dart';
import 'package:ding_xiaobao_box/data/repositories/library_repository.dart';
import 'package:ding_xiaobao_box/data/repositories/source_repository.dart';
import 'package:ding_xiaobao_box/services/app_player_controller.dart';
import 'package:ding_xiaobao_box/services/settings_service.dart';
import 'package:ding_xiaobao_box/services/update_service.dart';
import 'package:ding_xiaobao_box/services/vod_service.dart';
import 'package:ding_xiaobao_box/ui/pages/library_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('首次启动展示合规免责声明，点击同意后进入亚马逊风格空态首页', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      const DingXiaoBaoApp(
        initialDisclaimerAccepted: false,
        enableNativePlayer: false,
      ),
    );

    expect(find.text('开源合规免责声明'), findsOneWidget);
    expect(find.text('我已阅读并同意'), findsOneWidget);

    await tester.tap(find.text('我已阅读并同意'));
    await tester.pumpAndSettle();

    expect(find.text('还没有配置视频源'), findsOneWidget);
    expect(find.text('批量导入订阅清单'), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
  });

  testWidgets('桌面顶栏零废键交互：搜索 / 切源 / 我（主题切换+改名+设置）与窄屏跨断点保活',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      const DingXiaoBaoApp(
        initialDisclaimerAccepted: true,
        enableNativePlayer: false,
      ),
    );
    await tester.pumpAndSettle();

    // 默认主题跟随系统。
    var appWidget = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(appWidget.themeMode, ThemeMode.system);

    // 桌面端无左侧栏，右上角 3 个实键齐全。
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.byKey(const ValueKey('top_search_button')), findsOneWidget);
    expect(find.byKey(const ValueKey('top_source_switcher')), findsOneWidget);
    expect(find.byKey(const ValueKey('top_profile_button')), findsOneWidget);

    // 点右上角「我」→ 切浅色主题 → 打开「修改播放器名称与图标」并改名。
    await tester.tap(find.byKey(const ValueKey('top_profile_button')));
    await tester.pumpAndSettle();
    expect(find.text('修改播放器名称与图标'), findsOneWidget);

    await tester.tap(find.text('浅色'));
    await tester.pumpAndSettle();
    appWidget = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(appWidget.themeMode, ThemeMode.light);

    await tester.tap(find.text('修改播放器名称与图标'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, '自定义播放器名称'),
      '小宝影院',
    );
    await tester.tap(find.text('保存名称'));
    await tester.pumpAndSettle();
    expect(find.text('小宝影院'), findsOneWidget);

    // 点右上角「搜索」按钮进入搜索页，再切窄屏验证底部 NavigationBar 出现且状态不重置。
    await tester.tap(find.byKey(const ValueKey('top_search_button')));
    await tester.pumpAndSettle();
    expect(find.text('请先添加视频源后再搜索'), findsOneWidget);

    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text('请先添加视频源后再搜索'), findsOneWidget);

    // 窄屏点击顶部「我」打开 BottomSheet。
    await tester.tap(find.byKey(const ValueKey('mobile_profile_button')));
    await tester.pumpAndSettle();
    expect(find.text('播放设置与备份'), findsOneWidget);
    await tester.tap(find.text('播放设置与备份'));
    await tester.pumpAndSettle();
    expect(find.text('单文件 JSON 备份与恢复'), findsOneWidget);
  });

  testWidgets('v1.1 全闭环：批量导入 MoonTV JSON → 首页 Hero 与网格 → 顶栏切源 → 搜索 → 详情自动播/收藏 → 历史/收藏可见',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final fakeVod = _StubVodService();
    await tester.pumpWidget(
      DingXiaoBaoApp(
        initialDisclaimerAccepted: true,
        enableNativePlayer: false,
        vodService: fakeVod,
      ),
    );
    await tester.pumpAndSettle();

    // 点击「视频源」并执行批量导入 MoonTV 订阅清单。
    await tester.tap(find.text('视频源'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('批量导入订阅清单'));
    await tester.pumpAndSettle();

    const moonSub = '''
{
  "api_site": {
    "s1": {"name": "极速测试站", "api": "https://s1.example.com/api.php/provide/vod"},
    "s2": {"name": "备用测试站", "api": "https://s2.example.com/api.php/provide/vod"}
  }
}
''';
    await tester.enterText(
      find.widgetWithText(TextField, '方式二：直接粘贴 JSON / Base64 / Base58 订阅文本'),
      moonSub,
    );
    await tester.tap(find.text('解析清单'));
    await tester.pumpAndSettle();
    expect(find.text('导入已选 (2)'), findsOneWidget);

    await tester.tap(find.text('导入已选 (2)'));
    await tester.pumpAndSettle();
    expect(find.text('极速测试站'), findsWidgets);

    // 切回首页，验证宽屏 Hero「立即观看」和分类影片卡片出现。
    await tester.tap(find.text('首页'));
    await tester.pumpAndSettle();
    expect(find.text('立即观看'), findsOneWidget);
    expect(find.text('星际测试片'), findsWidgets);

    // 通过右上角快速切源菜单切换到「备用测试站」。
    await tester.tap(find.byKey(const ValueKey('top_source_switcher')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('备用测试站').last);
    await tester.pumpAndSettle();

    // 进入搜索并打开详情页。
    await tester.tap(find.byKey(const ValueKey('top_search_button')));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, '输入片名关键词'), '星际');
    await tester.tap(find.byKey(const ValueKey('search_submit_button')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('星际测试片').first);
    await tester.pumpAndSettle();
    expect(find.text('线路与选集'), findsOneWidget);
    expect(find.textContaining('当前为测试模式，已校验并接收直链'), findsOneWidget);

    // 收藏影片后返回，通过右上角「我」打开观看历史和收藏夹核对记录。
    await tester.tap(find.byTooltip('加入收藏'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('top_profile_button')));
    await tester.pumpAndSettle();
    expect(find.text('观看历史 (1)'), findsOneWidget);
    expect(find.text('我的收藏 (1)'), findsOneWidget);
    await tester.tap(find.text('观看历史 (1)'));
    await tester.pumpAndSettle();
    expect(find.text('星际测试片'), findsOneWidget);
  });

  testWidgets('启动检测到新版本时弹出 UpdateDialog，并在顶栏「我」显示更新徽章',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final fakeUpdate = _StubUpdateService();
    addTearDown(fakeUpdate.dispose);

    await tester.pumpWidget(
      DingXiaoBaoApp(
        initialDisclaimerAccepted: true,
        enableNativePlayer: false,
        updateService: fakeUpdate,
        enableAutoUpdateCheck: true,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('发现新版本'), findsOneWidget);
    expect(find.text('最新 v1.2.0'), findsOneWidget);
    expect(find.text('优化画质与批量订阅测速。'), findsOneWidget);

    await tester.tap(find.text('稍后提醒'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('update_badge_dot')), findsOneWidget);
  });

  testWidgets('P1-1：640×320 横屏小窗免责声明页可正常滚动并点击同意进入主界面', (tester) async {
    await tester.binding.setSurfaceSize(const Size(640, 320));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      const DingXiaoBaoApp(
        initialDisclaimerAccepted: false,
        enableNativePlayer: false,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final agreeButton = find.text('我已阅读并同意');
    await tester.ensureVisible(agreeButton);
    await tester.pumpAndSettle();
    await tester.tap(agreeButton);
    await tester.pumpAndSettle();

    expect(find.text('还没有配置视频源'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('P2-1/P2-2/P2-6/P2-7：720px 桌面顶栏与 640×320 切源面板零溢出，且首页继续观看过滤失效源',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      AppMeta.customAppNamePrefsKey: '这是一个超长的自定义播放器名称测试长度共二十四字',
      AppMeta.activeSourcePrefsKey: 'obsolete_m3u_id',
      AppMeta.sourcesPrefsKey: jsonEncode(
        List.generate(
          6,
          (i) => {
            'id': 's_$i',
            'name': '超长视频源站点名称展示测试编号_$i',
            'type': 'standardJson',
            'url': 'https://s$i.example.com/api.php/provide/vod',
            'createdAt': '2026-12-27T00:00:00.000Z',
          },
        ),
      ),
      AppMeta.watchHistoryPrefsKey: jsonEncode([
        for (var i = 0; i < 8; i++)
          {
            'sourceId': 'obsolete_m3u_id',
            'sourceName': '已淘汰M3U',
            'vodId': 'dead_$i',
            'vodName': '失效旧片_$i',
            'lineIndex': 0,
            'episodeIndex': 0,
            'episodeTitle': '第1集',
          },
        {
          'sourceId': 's_0',
          'sourceName': '有效站',
          'vodId': 'alive_1',
          'vodName': '有效续播影片',
          'lineIndex': 0,
          'episodeIndex': 0,
          'episodeTitle': '第1集',
        },
      ]),
    });

    await tester.binding.setSurfaceSize(const Size(720, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final fakeVod = _StubVodService();
    final fakeUpdate = _StubUpdateService();
    addTearDown(fakeUpdate.dispose);

    await tester.pumpWidget(
      DingXiaoBaoApp(
        initialDisclaimerAccepted: true,
        enableNativePlayer: false,
        vodService: fakeVod,
        updateService: fakeUpdate,
        enableAutoUpdateCheck: true,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('稍后提醒'));
    await tester.pumpAndSettle();

    // 720px 宽带 24 字软件名 + 长源名 + 更新红点零溢出，且首页继续观看跳过 8 条失效 M3U 露出有效续播卡片。
    expect(find.byKey(const ValueKey('update_badge_dot')), findsOneWidget);
    expect(find.text('有效续播影片'), findsOneWidget);
    expect(find.text('失效旧片_0'), findsNothing);
    expect(tester.takeException(), isNull);

    // 640×320 横屏打开移动切源面板零溢出。
    await tester.binding.setSurfaceSize(const Size(640, 320));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile_source_switcher')));
    await tester.pumpAndSettle();
    expect(find.text('快速切换视频源'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('P2-3：390px 手机端收藏页与历史页顶部提示栏自动换行零溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final srcRepo = SourceRepository();
    final settings = AppSettingsController();
    final histRepo = WatchHistoryRepository();
    final favRepo = FavoritesRepository();
    final player = AppPlayerController(enableNativePlayer: false);
    addTearDown(() async {
      await player.disposeOnce();
      srcRepo.dispose();
      settings.dispose();
      histRepo.dispose();
      favRepo.dispose();
    });
    await Future.wait([
      srcRepo.load(),
      settings.load(),
      histRepo.load(),
      favRepo.load(),
    ]);
    await favRepo.upsert(
      FavoriteEntry(
        sourceId: 's1',
        sourceName: '测试源',
        vodId: 'v1',
        vodName: '窄屏收藏片',
        addedAt: DateTime.utc(2026, 12, 27),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: LibraryPage(
          sourceRepository: srcRepo,
          settingsController: settings,
          vodService: _StubVodService(),
          playerController: player,
          historyRepository: histRepo,
          favoritesRepository: favRepo,
          initialTab: LibraryTab.favorites,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('窄屏收藏片'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _StubUpdateService extends UpdateService {
  UpdateReleaseInfo? _found;

  @override
  UpdateReleaseInfo? get availableUpdate => _found;

  @override
  Future<UpdateCheckResult> checkForUpdates({
    required bool manual,
    AppSettingsController? settings,
  }) async {
    const release = UpdateReleaseInfo(
      version: '1.2.0',
      tagName: 'v1.2.0',
      title: 'v1.2.0',
      notes: '优化画质与批量订阅测速。',
      releasePageUrl:
          'https://github.com/k13605359-hash/ding-xiaobao-box/releases/tag/v1.2.0',
      recommendedAssetName: 'DingXiaoBaoBox-v1.2.0-windows-x64-setup.exe',
    );
    _found = release;
    notifyListeners();
    return const UpdateCheckResult(
      status: UpdateCheckStatus.updateAvailable,
      currentVersion: '1.1.0',
      message: '发现新版本 v1.2.0',
      release: release,
      shouldPrompt: true,
    );
  }
}

class _StubVodService extends VodService {
  static const _item = VodSummary(
    id: '1001',
    name: '星际测试片',
    typeId: '1',
    typeName: '科幻',
    remarks: '更新至2集',
  );

  static const _detail = VodDetail(
    id: '1001',
    name: '星际测试片',
    typeId: '1',
    typeName: '科幻',
    remarks: '更新至2集',
    playSources: [
      PlaySource(
        name: '极速线路',
        episodes: [
          PlayEpisode(
            title: '第01集',
            url: 'https://example.com/ep01.m3u8',
            isDirectStream: true,
            resumeId: 'ep_01',
          ),
          PlayEpisode(
            title: '第02集',
            url: 'https://example.com/ep02.m3u8',
            isDirectStream: true,
            resumeId: 'ep_02',
          ),
        ],
      ),
    ],
  );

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
      total: 1,
      categories: [VodCategory(id: '1', name: '科幻')],
      items: [_item],
      detailsById: {'1001': _detail},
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
      total: 1,
      categories: [],
      items: [_item],
      detailsById: {'1001': _detail},
    );
  }

  @override
  Future<VodDetail> fetchDetail(
    VideoSource source,
    VodSummary summary, {
    required bool allowLan,
    bool Function()? allowLanProvider,
  }) async =>
      _detail;
}
