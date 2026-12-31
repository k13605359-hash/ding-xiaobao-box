import 'dart:async';
import 'dart:convert';

import 'package:ding_xiaobao_box/app.dart';
import 'package:ding_xiaobao_box/core/constants/app_meta.dart';
import 'package:ding_xiaobao_box/data/models/video_source.dart';
import 'package:ding_xiaobao_box/data/models/vod_models.dart';
import 'package:ding_xiaobao_box/data/repositories/library_repository.dart';
import 'package:ding_xiaobao_box/data/repositories/source_repository.dart';
import 'package:ding_xiaobao_box/services/app_player_controller.dart';
import 'package:ding_xiaobao_box/services/settings_service.dart';
import 'package:ding_xiaobao_box/services/vod_service.dart';
import 'package:ding_xiaobao_box/ui/pages/browse_page.dart';
import 'package:ding_xiaobao_box/ui/pages/vod_detail_page.dart';
import 'package:ding_xiaobao_box/ui/theme/app_theme.dart';
import 'package:ding_xiaobao_box/ui/widgets/cinema_widgets.dart';
import 'package:ding_xiaobao_box/ui/widgets/player_viewport.dart';
import 'package:ding_xiaobao_box/ui/widgets/vod_poster_card.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _sizes = [
  Size(360, 740),
  Size(390, 844),
  Size(600, 960),
  Size(640, 320),
  Size(720, 560),
  Size(1280, 800),
  Size(2560, 1440),
];

const _movie = VodSummary(
  id: 'demo',
  name: '山海之间 · 长片名与更新信息布局演示',
  typeId: '1',
  typeName: '华语剧集',
  remarks: '全 30 集 · 已更新至第 18 集',
);

class _Catalogue extends VodService {
  @override
  Future<VodPageResult> fetchPage(
    VideoSource source, {
    String? typeId,
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    bool forceRefresh = false,
    Duration? timeout,
  }) async => VodPageResult(
    page: 1,
    pageCount: 1,
    limit: 16,
    total: 16,
    categories: const [VodCategory(id: '1', name: '国产剧')],
    items: [
      _movie,
      for (var i = 1; i < 16; i++)
        VodSummary(id: 'film$i', name: '剧场 $i', typeId: '1'),
    ],
  );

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
    content: '一段穿越山海的旅程。',
    typeName: '华语剧集',
    year: '2026',
    area: '中国大陆',
    playSources: [
      PlaySource(
        name: '高清线路',
        episodes: [
          for (var i = 1; i <= 30; i++)
            PlayEpisode(
              title: '第$i集',
              url: 'https://example.com/demo/$i.m3u8',
              isDirectStream: true,
              resumeId: 'ep$i',
            ),
        ],
      ),
    ],
  );
}

class _MultiLineCatalogue extends _Catalogue {
  @override
  Future<VodPageResult> fetchPage(
    VideoSource source, {
    String? typeId,
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    bool forceRefresh = false,
    Duration? timeout,
  }) async => VodPageResult(
    page: 1,
    pageCount: 1,
    limit: 16,
    total: 16,
    categories: const [
      VodCategory(id: '1', name: '国产剧'),
      VodCategory(id: '2', name: '国产动漫'),
    ],
    items: [
      _movie,
      const VodSummary(id: 'ani1', name: '山海动画', typeId: '2', typeName: '国产动漫'),
    ],
  );

  @override
  Future<VodPageResult> search(
    VideoSource source,
    String keyword, {
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    Duration? timeout,
  }) async => const VodPageResult(
    page: 1,
    pageCount: 1,
    limit: 16,
    total: 1,
    categories: [],
    items: [_movie],
  );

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
    content: '多线路测试简介。',
    typeName: '华语剧集',
    playSources: const [
      PlaySource(
        name: '直链 m3u8',
        episodes: [
          PlayEpisode(
            title: '第1集',
            url: 'https://example.com/1.m3u8',
            isDirectStream: true,
            resumeId: 'ep1',
          ),
          PlayEpisode(
            title: '第2集',
            url: 'https://example.com/2.m3u8',
            isDirectStream: true,
            resumeId: 'ep2',
          ),
        ],
      ),
      PlaySource(
        name: '网页分享线',
        episodes: [
          PlayEpisode(
            title: '第1集',
            url: 'https://example.com/share/1.html',
            isDirectStream: false,
            blockReason: '网页分享页非标准直链',
            resumeId: 'share1',
          ),
        ],
      ),
    ],
  );
}

class _ShelfGateCatalogue extends _MultiLineCatalogue {
  _ShelfGateCatalogue({required this.shouldHang});

  final bool Function(VideoSource source, String typeId) shouldHang;
  final List<({Completer<VodPageResult> gate, VideoSource source})> _gates = [];

  int get pendingCount =>
      _gates.where((entry) => !entry.gate.isCompleted).length;

  VodPageResult _shelfResult(VideoSource source) {
    final isBackup = source.id == 's2';
    return VodPageResult(
      page: 1,
      pageCount: 1,
      limit: 16,
      total: 1,
      categories: const [VodCategory(id: '2', name: '国产动漫')],
      items: [
        VodSummary(
          id: isBackup ? 's2-new-anime' : 's1-old-anime',
          name: isBackup ? '备用源新动漫' : '主力源旧动漫',
          typeId: '2',
        ),
      ],
    );
  }

  @override
  Future<VodPageResult> fetchPage(
    VideoSource source, {
    String? typeId,
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    bool forceRefresh = false,
    Duration? timeout,
  }) {
    if (typeId != null && shouldHang(source, typeId)) {
      final completer = Completer<VodPageResult>();
      _gates.add((gate: completer, source: source));
      return completer.future;
    }
    if (typeId == '2') return Future.value(_shelfResult(source));
    return super.fetchPage(
      source,
      typeId: typeId,
      page: page,
      allowLan: allowLan,
      allowLanProvider: allowLanProvider,
      forceRefresh: forceRefresh,
      timeout: timeout,
    );
  }

  void completeAll() {
    for (final entry in _gates) {
      if (!entry.gate.isCompleted) {
        entry.gate.complete(_shelfResult(entry.source));
      }
    }
  }
}

class _ForcedShelfRefreshCatalogue extends _MultiLineCatalogue {
  final Completer<void> forcedShelfStarted = Completer<void>();
  Completer<VodPageResult>? _forcedShelfGate;

  bool get forceGatePending =>
      _forcedShelfGate != null && !_forcedShelfGate!.isCompleted;

  @override
  Future<VodPageResult> fetchPage(
    VideoSource source, {
    String? typeId,
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    bool forceRefresh = false,
    Duration? timeout,
  }) {
    if (typeId == '2') {
      if (forceRefresh) {
        final gate = Completer<VodPageResult>();
        _forcedShelfGate = gate;
        if (!forcedShelfStarted.isCompleted) forcedShelfStarted.complete();
        return gate.future;
      }
      return Future.value(
        const VodPageResult(
          page: 1,
          pageCount: 1,
          limit: 16,
          total: 1,
          categories: [VodCategory(id: '2', name: '国产动漫')],
          items: [VodSummary(id: 'initial', name: '初始动漫', typeId: '2')],
        ),
      );
    }
    return super.fetchPage(
      source,
      typeId: typeId,
      page: page,
      allowLan: allowLan,
      allowLanProvider: allowLanProvider,
      forceRefresh: forceRefresh,
      timeout: timeout,
    );
  }

  void completeForcedRefresh() {
    _forcedShelfGate?.complete(
      const VodPageResult(
        page: 1,
        pageCount: 1,
        limit: 16,
        total: 1,
        categories: [VodCategory(id: '2', name: '国产动漫')],
        items: [VodSummary(id: 'forced', name: '强制刷新新动漫', typeId: '2')],
      ),
    );
  }
}

// R2 P2-R2-04：强制刷新只在「仍可见」的国产剧货架上挂起，动漫货架补载走非强制路径。
class _PendingVisibilityShelfCatalogue extends _MultiLineCatalogue {
  final Completer<void> forcedShelfStarted = Completer<void>();
  Completer<VodPageResult>? _forcedShelfGate;

  bool get forceGatePending =>
      _forcedShelfGate != null && !_forcedShelfGate!.isCompleted;

  @override
  Future<VodPageResult> fetchPage(
    VideoSource source, {
    String? typeId,
    int page = 1,
    required bool allowLan,
    bool Function()? allowLanProvider,
    bool forceRefresh = false,
    Duration? timeout,
  }) {
    if (typeId == '1' && forceRefresh) {
      final gate = Completer<VodPageResult>();
      _forcedShelfGate = gate;
      if (!forcedShelfStarted.isCompleted) forcedShelfStarted.complete();
      return gate.future;
    }
    if (typeId == '1') {
      return Future.value(
        const VodPageResult(
          page: 1,
          pageCount: 1,
          limit: 16,
          total: 1,
          categories: [
            VodCategory(id: '1', name: '国产剧'),
            VodCategory(id: '2', name: '国产动漫'),
          ],
          items: [VodSummary(id: 'series-initial', name: '初始国产剧', typeId: '1')],
        ),
      );
    }
    if (typeId == '2') {
      return Future.value(
        const VodPageResult(
          page: 1,
          pageCount: 1,
          limit: 16,
          total: 1,
          categories: [
            VodCategory(id: '1', name: '国产剧'),
            VodCategory(id: '2', name: '国产动漫'),
          ],
          items: [VodSummary(id: 'anime-reloaded', name: '补载动漫', typeId: '2')],
        ),
      );
    }
    return super.fetchPage(
      source,
      typeId: typeId,
      page: page,
      allowLan: allowLan,
      allowLanProvider: allowLanProvider,
      forceRefresh: forceRefresh,
      timeout: timeout,
    );
  }

  void completeForcedRefresh() {
    _forcedShelfGate?.complete(
      const VodPageResult(
        page: 1,
        pageCount: 1,
        limit: 16,
        total: 1,
        categories: [
          VodCategory(id: '1', name: '国产剧'),
          VodCategory(id: '2', name: '国产动漫'),
        ],
        items: [VodSummary(id: 'series-forced', name: '强制刷新国产剧', typeId: '1')],
      ),
    );
  }
}

// 保留真实 Video、全屏路由和 Flutter 手势树，仅替代原生纹理、解码和时钟。
class _Streams extends Fake implements PlayerStream {
  @override
  Stream<int?> get width => const Stream.empty();
  @override
  Stream<int?> get height => const Stream.empty();
  @override
  Stream<bool> get playing => const Stream.empty();
  @override
  Stream<List<String>> get subtitle => const Stream.empty();
  @override
  Stream<Duration> get position => const Stream.empty();
}

class _Player extends Fake implements Player {
  @override
  final PlayerStream stream = _Streams();
  @override
  PlayerState get state => const PlayerState();
  @override
  PlatformPlayer? get platform => null;
}

class _Video extends Fake implements VideoController {
  @override
  final Player player = _Player();
  @override
  final notifier = ValueNotifier<PlatformVideoController?>(null);
}

class _Playback extends AppPlayerController {
  _Playback() : super(enableNativePlayer: false);
  @override
  final VideoController videoController = _Video();
  @override
  bool get hasActiveMedia => true;
  @override
  bool get isPlaying => true;
  @override
  Duration get position => const Duration(seconds: 94);
  @override
  Duration get duration => const Duration(minutes: 50);
  @override
  List<AudioTrack> get audioTracks => const [
    AudioTrack('1', '国语', 'zh'),
    AudioTrack('2', '粤语', 'yue'),
  ];
  @override
  AudioTrack selectedAudioTrack = const AudioTrack('1', '国语', 'zh');
  @override
  Future<bool> selectAudioTrack(
    AudioTrack track, {
    required int generation,
  }) async {
    if (generation != playbackGeneration) return false;
    selectedAudioTrack = track;
    notifyListeners();
    return true;
  }
}

Finder _key(String key) => find.byKey(ValueKey(key));
Future<void> _resize(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull, reason: '$size');
}

Future<_Playback> _viewport(WidgetTester tester, Size size) async {
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final player = _Playback();
  final settings = AppSettingsController();
  await settings.load();
  final messenger = tester.binding.defaultBinaryMessenger;
  const channel = MethodChannel('com.alexmercerind/media_kit_video');
  messenger.setMockMethodCallHandler(channel, (method) async => null);
  addTearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    player.videoController.notifier.dispose();
    await player.disposeOnce();
    settings.dispose();
  });
  tester.view.physicalSize = size;
  final videoKey = GlobalKey<VideoState>();
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: PlayerKeyboardScope(
          videoKey: videoKey,
          playerController: player,
          settingsController: settings,
          child: PlayerViewport(
            videoKey: videoKey,
            playerController: player,
            settingsController: settings,
            onOpenEpisodes: (_) async {},
            onNextEpisode: () {},
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return player;
}

Future<void> _home(
  WidgetTester tester,
  Size size, {
  bool filled = false,
}) async {
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  if (filled) {
    SharedPreferences.setMockInitialValues({
      AppMeta.sourcesPrefsKey: jsonEncode([
        {
          'id': 'sample',
          'name': '测试用超长名称视频源以检验折行和裁剪效果',
          'type': 'standardJson',
          'url': 'https://example.com/api.php/provide/vod',
          'createdAt': '2026-01-01T00:00:00Z',
        },
      ]),
      AppMeta.watchHistoryPrefsKey: jsonEncode([
        {
          'sourceId': 'sample',
          'sourceName': '测试源',
          'vodId': 'previous',
          'vodName': '昨日重现',
          'lineIndex': 0,
          'episodeIndex': 1,
          'episodeTitle': '第2集',
          'positionMs': 90000,
          'durationMs': 180000,
          'nextEpisodeTitle': '第3集',
        },
      ]),
    });
  }
  tester.view.physicalSize = size;
  await tester.pumpWidget(
    DingXiaoBaoApp(
      initialDisclaimerAccepted: true,
      enableNativePlayer: false,
      enableAutoUpdateCheck: false,
      vodService: _Catalogue(),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('侧栏折叠的中间帧无溢出，图标保留入口，跨断点保留搜索词', (tester) async {
    await _home(tester, const Size(720, 600), filled: true);
    await tester.tap(_key('top_search_button'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '海上');
    await tester.tap(_key('sidebar_toggle'));
    await tester.pump();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 32));
      expect(tester.takeException(), isNull);
    }
    expect(tester.getSize(_key('desktop_sidebar')).width, 72);
    expect(find.byTooltip('本地播放'), findsOneWidget);
    for (final size in _sizes) {
      await _resize(tester, size);
    }
    expect(find.text('海上'), findsOneWidget);
    await tester.tap(_key('sidebar_toggle'));
    await tester.pumpAndSettle();
    expect(tester.getSize(_key('desktop_sidebar')).width, greaterThan(150));
  });

  testWidgets('小窗与宽屏首页续播在精选上方，长剧选集弹层直接切集', (tester) async {
    await _home(tester, _sizes.first, filled: true);
    expect(find.text('下一集：第3集'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('继续观看')).dy,
      lessThan(tester.getTopLeft(find.text('立即观看').first).dy),
    );
    for (final size in _sizes) {
      await _resize(tester, size);
    }
    await tester.tap(find.text('立即观看').first);
    await tester.pumpAndSettle();
    for (final size in _sizes.reversed) {
      await _resize(tester, size);
      if (size.height == 320) {
        expect(find.byTooltip('选集').hitTestable(), findsOneWidget);
      }
    }
    await tester.tap(find.byTooltip('选集'));
    await tester.pumpAndSettle();
    expect(find.text('选集 · 高清线路（30）'), findsOneWidget);
    await tester.tap(find.text('第2集').last);
    await tester.pumpAndSettle();
    final viewport = tester.widget<PlayerViewport>(find.byType(PlayerViewport));
    expect(viewport.playerController.currentTitle, contains('第2集'));
  });

  testWidgets('360 宽大字模式下精选按钮保持热区，按下和收藏切换时不移位', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _home(tester, _sizes.first, filled: true);
    Finder action(String label) => find
        .ancestor(
          of: find.text(label).hitTestable(),
          matching: find.byWidgetPredicate(
            (widget) => widget is ButtonStyleButton,
          ),
        )
        .first;
    final watch = action('立即观看');
    final favorite = action('加入收藏');
    final bounds = tester.getRect(favorite);
    expect(bounds.height, greaterThanOrEqualTo(48));
    expect(tester.getSize(watch), bounds.size);
    final press = await tester.startGesture(bounds.center);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getRect(favorite), bounds);
    await press.up();
    await tester.pumpAndSettle();
    final selected = action('已收藏');
    expect(tester.getRect(selected), bounds);
    await tester.tap(selected);
    await tester.pumpAndSettle();
    expect(find.text('加入收藏').hitTestable(), findsOneWidget);
    expect(tester.getRect(favorite), bounds);
  });

  testWidgets('主按钮悬停抬升，禁用后不可点击，减少动画时按下不缩放', (tester) async {
    var taps = 0;
    Future<void> render({bool enabled = true, bool reduce = false}) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: reduce),
            child: Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: enabled ? () => taps++ : null,
                  child: const Text('确认'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await render();
    final button = find.byType(FilledButton);
    final surface = find.descendant(
      of: button,
      matching: find.byType(Material),
    );
    final content = find.descendant(
      of: button,
      matching: find.byType(AnimatedScale),
    );
    final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await pointer.addPointer(location: Offset.zero);
    addTearDown(pointer.removePointer);
    final rest = tester.widget<Material>(surface).elevation;
    await pointer.moveTo(tester.getCenter(button));
    await tester.pumpAndSettle();
    expect(tester.widget<Material>(surface).elevation, greaterThan(rest));
    await pointer.down(tester.getCenter(button));
    await tester.pump();
    expect(tester.widget<AnimatedScale>(content).scale, lessThan(1));
    await pointer.up();
    await render(enabled: false);
    await tester.tap(button);
    expect(taps, 1);
    expect(tester.widget<Material>(surface).elevation, 0);
    await render(reduce: true);
    final touch = await tester.startGesture(tester.getCenter(button));
    await tester.pump();
    expect(content, findsNothing);
    await touch.up();
    expect(taps, 2);
  });

  testWidgets('手机顶栏可触面积、四个底部入口、本地页与网盘横竖屏', (tester) async {
    await _home(tester, _sizes.first);
    for (final name in [
      'mobile_local_media_button',
      'mobile_webdav_button',
      'mobile_profile_button',
      'mobile_source_switcher',
    ]) {
      final size = tester.getSize(_key(name));
      expect(size.shortestSide, greaterThanOrEqualTo(44));
    }
    for (final size in [_sizes.first, _sizes[3]]) {
      await _resize(tester, size);
      for (final label in ['片库', '视频源', '搜索', '首页']) {
        await tester.tap(
          find
              .descendant(
                of: find.byType(NavigationBar),
                matching: find.text(label),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: label);
      }
      for (final name in [
        'mobile_local_media_button',
        'mobile_webdav_button',
      ]) {
        await tester.tap(_key(name));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('窄屏个人菜单、外观设置、单源与订阅弹窗横竖切换', (tester) async {
    await _home(tester, _sizes.first);
    await tester.tap(_key('mobile_profile_button'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('播放设置与备份'));
    await tester.tap(find.text('播放设置与备份'));
    await tester.pumpAndSettle();
    expect(find.text('外观主题'), findsOneWidget);
    for (final size in [_sizes[3], _sizes.first]) {
      await _resize(tester, size);
    }
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(
      find
          .descendant(
            of: find.byType(NavigationBar),
            matching: find.text('视频源'),
          )
          .first,
    );
    await tester.pumpAndSettle();
    for (final action in ['添加单个 JSON 源', '批量导入订阅清单']) {
      await tester.ensureVisible(find.text(action));
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      for (final size in [_sizes[3], _sizes.first]) {
        await _resize(tester, size);
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('鼠标悬停显示独立播放标记，移出后消失', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 140,
              height: 260,
              child: VodPosterCard(item: _movie, allowLan: false, onTap: () {}),
            ),
          ),
        ),
      ),
    );
    final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await pointer.addPointer(location: Offset.zero);
    addTearDown(pointer.removePointer);
    expect(_key('poster_hover_play'), findsNothing);
    await pointer.moveTo(tester.getCenter(find.byType(VodPosterCard)));
    await tester.pumpAndSettle();
    expect(_key('poster_hover_play'), findsOneWidget);
    await pointer.moveTo(Offset.zero);
    await tester.pumpAndSettle();
    expect(_key('poster_hover_play'), findsNothing);
  });

  testWidgets('已播与剩余时间双向切换，上一集禁用时保留占位', (tester) async {
    await _viewport(tester, _sizes.first);
    expect(find.text('01:34 / 50:00'), findsOneWidget);
    final prev = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, Icons.skip_previous_rounded),
    );
    expect(prev.onPressed, isNull);
    expect(
      tester
          .widget<IconButton>(
            find.widgetWithIcon(IconButton, Icons.skip_next_rounded),
          )
          .onPressed,
      isNotNull,
    );
    await tester.tap(_key('player_time_toggle'));
    await tester.pumpAndSettle();
    expect(find.text('-48:26 / 50:00'), findsOneWidget);
    await tester.tap(_key('player_time_toggle'));
    await tester.pumpAndSettle();
    expect(find.text('01:34 / 50:00'), findsOneWidget);
    for (final size in _sizes) {
      await _resize(tester, size);
    }
  });

  testWidgets('锁住后不响应拖动和长按，解锁后恢复（仅全屏生效）', (tester) async {
    final player = await _viewport(tester, _sizes[3]);
    // 非全屏不显示锁屏键，不破坏底部工具栏布局。
    expect(_key('player_lock'), findsNothing);
    await tester.tap(find.byTooltip('全屏'));
    await tester.pumpAndSettle();
    final area = tester.getRect(_key('player_touch_gesture_layer'));
    await tester.tap(_key('player_lock'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('字幕'), findsNothing);
    await tester.dragFrom(
      area.center + const Offset(60, 0),
      const Offset(0, 60),
    );
    final touch = await tester.startGesture(area.center);
    await tester.pump(const Duration(milliseconds: 650));
    expect(player.rate, 1);
    expect(player.volume, 100);
    await touch.up();
    // 锁屏提示 3.5 秒后自动淡出不遮挡画面，轻触画面重新浮现。
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(_key('player_unlock').hitTestable(), findsNothing);
    await tester.tap(_key('player_locked_shield'));
    await tester.pumpAndSettle();
    expect(_key('player_unlock').hitTestable(), findsOneWidget);
    await tester.tap(_key('player_unlock'));
    await tester.pumpAndSettle();
    await tester.dragFrom(
      area.center + const Offset(60, 0),
      const Offset(0, 60),
    );
    await tester.pumpAndSettle();
    expect(player.volume, lessThan(100));
    await tester.tap(find.byTooltip('退出全屏'));
    await tester.pumpAndSettle();
  });

  testWidgets('全屏路由切换音轨，打开面板时不超时，锁定后可解锁退出', (tester) async {
    final player = await _viewport(tester, _sizes[3]);
    await tester.tap(find.byTooltip('全屏'));
    await tester.pumpAndSettle();
    expect(find.byType(FullscreenInheritedWidget), findsOneWidget);
    await tester.tap(find.byTooltip('音轨'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 6));
    await tester.tap(_key('audio_track_2'));
    await tester.pumpAndSettle();
    expect(player.selectedAudioTrack.id, '2');
    expect(find.text('音轨 · 粤语'), findsOneWidget);
    expect(_key('player_lock').hitTestable(), findsOneWidget);
    await tester.tap(_key('player_lock'));
    await tester.pumpAndSettle();
    expect(_key('player_unlock'), findsOneWidget);
    expect(find.byTooltip('音轨'), findsNothing);
    await tester.tap(_key('player_unlock'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('退出全屏'));
    await tester.pumpAndSettle();
    expect(find.byType(FullscreenInheritedWidget), findsNothing);
  });

  testWidgets('桌面快捷键显示音量提示，全屏锁定时拦截音量并支持 Esc 解锁退出，宽屏滑杆可用', (tester) async {
    final player = await _viewport(tester, const Size(1280, 800));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(player.volume, 95);
    expect(find.text('音量 95%'), findsOneWidget);
    await tester.tap(_key('player_volume'));
    await tester.pumpAndSettle();
    expect(player.volume, closeTo(50, 3));
    final volBeforeLock = player.volume;
    await tester.tap(find.byTooltip('全屏'));
    await tester.pumpAndSettle();
    await tester.tap(_key('player_lock'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(player.volume, volBeforeLock);
    // 全屏锁定时按 Esc 自动解锁并退出全屏。
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(FullscreenInheritedWidget), findsNothing);
  });

  testWidgets('P2-09：560×320 全屏两行播控使用局部深色衬底且零溢出', (tester) async {
    await _viewport(tester, const Size(560, 320));
    await tester.tap(find.byTooltip('全屏'));
    await tester.pumpAndSettle();
    for (final key in [
      'player_fullscreen_top_scrim',
      'player_fullscreen_seek_scrim',
      'player_fullscreen_bottom_scrim',
    ]) {
      final finder = _key(key);
      expect(finder, findsOneWidget, reason: key);
      final container = tester.widget<Container>(finder);
      final decoration = container.decoration! as BoxDecoration;
      expect(decoration.color, isNotNull, reason: key);
      expect(decoration.color!.a, closeTo(.72, .001), reason: key);
      expect(decoration.borderRadius, isNotNull, reason: key);
    }
    expect(find.byTooltip('暂停/继续（Space）'), findsOneWidget);
    expect(find.byTooltip('退出全屏'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('全屏控件闲置淡出，轻触恢复，字幕选单保持可用', (tester) async {
    await _viewport(tester, const Size(640, 320));
    await tester.tap(find.byTooltip('全屏'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(_key('player_lock').hitTestable(), findsNothing);
    await tester.tap(_key('player_touch_gesture_layer'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('字幕'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 6));
    expect(find.text('显示字幕'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(_key('player_lock').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('退出全屏'));
    await tester.pumpAndSettle();
  });

  testWidgets('P1-1：多音轨刚开播为 auto 时默认高亮 isDefault 轨（无默认则第 1 轨）', (tester) async {
    final player = await _viewport(tester, _sizes[3]);
    player.selectedAudioTrack = AudioTrack.auto();
    player.notifyListeners();
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('音轨'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: _key('audio_track_1'),
        matching: find.byIcon(Icons.done_rounded),
      ),
      findsOneWidget,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });

  testWidgets('P1-3：系统返回退出全屏时自动解锁，再次进入全屏不残留锁定态', (tester) async {
    await _viewport(tester, _sizes[3]);
    await tester.tap(find.byTooltip('全屏'));
    await tester.pumpAndSettle();
    await tester.tap(_key('player_lock'));
    await tester.pumpAndSettle();
    expect(_key('player_unlock'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(FullscreenInheritedWidget), findsNothing);

    await tester.tap(find.byTooltip('全屏'));
    await tester.pumpAndSettle();
    expect(_key('player_lock'), findsOneWidget);
    expect(_key('player_unlock'), findsNothing);
    await tester.tap(find.byTooltip('退出全屏'));
    await tester.pumpAndSettle();
  });

  testWidgets('桌面侧栏折叠状态与首页隐藏货架配置跨重启持久化', (tester) async {
    await _home(tester, const Size(1280, 800), filled: true);
    expect(tester.getSize(_key('desktop_sidebar')).width, greaterThan(150));
    await tester.tap(_key('sidebar_toggle'));
    await tester.pumpAndSettle();
    expect(tester.getSize(_key('desktop_sidebar')).width, 72);

    // 模拟冷重启，确认侧栏折叠状态持久化生效。
    final reloaded = AppSettingsController();
    await reloaded.load();
    addTearDown(reloaded.dispose);
    expect(reloaded.sidebarCollapsed, isTrue);

    await reloaded.setHomeShelfHidden('anime', true);
    await reloaded.setHomeShelfHidden('invalid_channel', true);
    expect(reloaded.hiddenHomeShelves, {'anime'});

    final reloadedAgain = AppSettingsController();
    await reloadedAgain.load();
    addTearDown(reloadedAgain.dispose);
    expect(reloadedAgain.isHomeShelfHidden('anime'), isTrue);
    expect(reloadedAgain.isHomeShelfHidden('movies'), isFalse);
  });

  testWidgets('选集弹层支持多线路切换、非直链提示、正倒序切换与换源入口', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(720, 600);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // R2 P2-R2-07：直接 pump 详情页，不再经由整应用首页跳转，减少脆弱依赖。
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
        id: 's1',
        name: '主力源',
        url: 'https://example.com/api1',
        createdAt: DateTime.utc(2026, 1, 1),
      ),
    );
    await sources.addSource(
      VideoSource(
        id: 's2',
        name: '备用源',
        url: 'https://example.com/api2',
        createdAt: DateTime.utc(2026, 1, 2),
      ),
    );
    await settings.setActiveSourceId('s1');

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: VodDetailPage(
            source: sources.findById('s1')!,
            summary: _movie,
            vodService: _MultiLineCatalogue(),
            playerController: player,
            settingsController: settings,
            historyRepository: history,
            favoritesRepository: favorites,
            sourceRepository: sources,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('选集'));
    await tester.pumpAndSettle();

    // 多线路与非直链提示真实点击生效（消除假断言：点击前不得出现提示，点击后必须精确命中）。
    expect(_key('sheet_episode_reverse_toggle'), findsOneWidget);
    expect(_key('sheet_switch_source_btn'), findsOneWidget);
    expect(_key('sheet_line_chip_1'), findsOneWidget);
    const nonDirectHint = '该线路为网页分享线，暂不支持直链播放。';
    expect(find.text(nonDirectHint), findsNothing);
    expect(
      tester.widget<ChoiceChip>(_key('sheet_line_chip_0')).selected,
      isTrue,
      reason: '默认必须选中直链线路',
    );

    await tester.tap(_key('sheet_line_chip_1'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<ChoiceChip>(_key('sheet_line_chip_1')).selected,
      isTrue,
      reason: '点击后目标线路 ChoiceChip 必须真正选中',
    );
    expect(tester.widget<ChoiceChip>(_key('sheet_line_chip_0')).selected, isFalse);
    expect(find.text(nonDirectHint), findsOneWidget);
    expect(_key('episodes_1_false'), findsOneWidget);
    expect(
      find.descendant(
        of: _key('episodes_1_false'),
        matching: find.text('第1集'),
      ),
      findsOneWidget,
      reason: '非直链线路对应的选集项必须可见',
    );

    await tester.tap(_key('sheet_line_chip_0'));
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(_key('sheet_line_chip_0')).selected, isTrue);
    expect(find.text(nonDirectHint), findsNothing);

    // 实际点击倒序：第2集必须移动到第1集之前。
    expect(_key('episodes_0_false'), findsNWidgets(2));
    await tester.tap(_key('sheet_episode_reverse_toggle'));
    await tester.pumpAndSettle();
    expect(_key('episodes_0_true'), findsNWidgets(2));
    final reversedGrid = _key('episodes_0_true').last;
    final firstEp = find.descendant(
      of: reversedGrid,
      matching: find.text('第1集'),
    );
    final secondEp = find.descendant(
      of: reversedGrid,
      matching: find.text('第2集'),
    );
    expect(
      tester.getTopLeft(secondEp).dx,
      lessThan(tester.getTopLeft(firstEp).dx),
    );

    // 实际点击换源并选择备用源，验证详情页来源真正切换。
    await tester.tap(_key('sheet_switch_source_btn'));
    await tester.pumpAndSettle();
    expect(find.textContaining('备用源'), findsWidgets);
    await tester.tap(find.textContaining('备用源').first);
    await tester.pumpAndSettle();
    final switchedDetail = tester.widget<VodDetailPage>(
      find.byType(VodDetailPage),
    );
    expect(switchedDetail.source.id, 's2');
    expect(tester.takeException(), isNull);
  });

  testWidgets('P2-R2-07：真实全屏路由下换源，全屏路由不被破坏且选集与控制键可用', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(720, 600);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final sources = SourceRepository();
    final settings = AppSettingsController();
    final history = WatchHistoryRepository();
    final favorites = FavoritesRepository();
    // 真实 Video + 真实全屏路由：仅替代原生纹理、解码与时钟。
    final player = _Playback();
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('com.alexmercerind/media_kit_video');
    messenger.setMockMethodCallHandler(channel, (method) async => null);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      player.videoController.notifier.dispose();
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
        id: 's1',
        name: '主力源',
        url: 'https://example.com/api1',
        createdAt: DateTime.utc(2026, 1, 1),
      ),
    );
    await sources.addSource(
      VideoSource(
        id: 's2',
        name: '备用源',
        url: 'https://example.com/api2',
        createdAt: DateTime.utc(2026, 1, 2),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: VodDetailPage(
            source: sources.findById('s1')!,
            summary: _movie,
            vodService: _MultiLineCatalogue(),
            playerController: player,
            settingsController: settings,
            historyRepository: history,
            favoritesRepository: favorites,
            sourceRepository: sources,
            autoPlayOnOpen: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 进入真实全屏路由。
    await tester.tap(find.byTooltip('全屏'));
    await tester.pumpAndSettle();
    expect(find.byType(FullscreenInheritedWidget), findsOneWidget);
    expect(_key('player_fullscreen_bottom_scrim'), findsOneWidget);

    // 全屏内打开选集并发起换源：必须先安全退出全屏，再弹出换源候选。
    final genBeforeSwitch = player.playbackGeneration;
    await tester.tap(find.byTooltip('选集'));
    await tester.pumpAndSettle();
    expect(_key('sheet_switch_source_btn'), findsOneWidget);
    await tester.tap(_key('sheet_switch_source_btn'));
    await tester.pump();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    await tester.pumpAndSettle();
    expect(find.byType(FullscreenInheritedWidget), findsNothing);
    expect(find.textContaining('备用源'), findsWidgets);
    await tester.tap(find.textContaining('备用源').first);
    await tester.pumpAndSettle();
    final switchedDetail = tester.widget<VodDetailPage>(
      find.byType(VodDetailPage),
    );
    expect(switchedDetail.source.id, 's2');
    expect(find.byTooltip('选集'), findsOneWidget);
    expect(
      player.playbackGeneration,
      greaterThan(genBeforeSwitch),
      reason: '换源后必须在新来源上真正开播',
    );

    // 换源后真实全屏路由仍可重新进入，选集与控制键保持可用。
    await tester.tap(find.byTooltip('全屏'));
    await tester.pumpAndSettle();
    expect(find.byType(FullscreenInheritedWidget), findsOneWidget);
    expect(find.byTooltip('退出全屏'), findsOneWidget);
    expect(find.byTooltip('选集'), findsOneWidget);
    expect(_key('player_lock').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('选集'));
    await tester.pumpAndSettle();
    expect(_key('sheet_line_chip_1'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('退出全屏'));
    await tester.pumpAndSettle();
    expect(find.byType(FullscreenInheritedWidget), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('P2-06：选集弹层打开期间播放代次变化，旧选集提交被忽略', (tester) async {
    await _home(tester, const Size(720, 600), filled: true);
    await tester.tap(find.text('立即观看').first);
    await tester.pumpAndSettle();
    final browse = tester.widget<BrowsePage>(
      find.byType(BrowsePage, skipOffstage: false),
    );
    final player = browse.playerController;
    await tester.tap(find.byTooltip('选集'));
    await tester.pumpAndSettle();
    final openedGen = player.playbackGeneration;

    final opened = await player.openRemoteStream(
      'https://example.com/demo/new-session.m3u8',
      title: '自动连播后的新会话',
      allowLan: false,
    );
    expect(opened, isTrue);
    expect(player.playbackGeneration, greaterThan(openedGen));
    await tester.tap(find.text('第2集').last);
    await tester.pumpAndSettle();

    expect(player.currentTitle, '自动连播后的新会话');
    expect(player.currentTitle, isNot(contains('第2集')));
    expect(player.hasActiveMedia, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('P2-05：强制刷新中关闭货架底栏不取消请求，刷新新内容正常落位', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final sources = SourceRepository();
    final settings = AppSettingsController();
    final history = WatchHistoryRepository();
    final favorites = FavoritesRepository();
    final player = AppPlayerController(enableNativePlayer: false);
    final refreshSignal = ValueNotifier<int>(0);
    final service = _ForcedShelfRefreshCatalogue();
    addTearDown(() async {
      await player.disposeOnce();
      sources.dispose();
      settings.dispose();
      history.dispose();
      favorites.dispose();
      refreshSignal.dispose();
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
        url: 'https://example.com/api1',
        createdAt: DateTime.utc(2026, 1, 1),
      ),
    );
    await settings.setActiveSourceId('s1');

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: BrowsePage(
            sourceRepository: sources,
            settingsController: settings,
            vodService: service,
            playerController: player,
            historyRepository: history,
            favoritesRepository: favorites,
            refreshSignal: refreshSignal,
            onOpenSources: () {},
            onOpenBatchImport: () {},
            onOpenHistory: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('初始动漫'), findsOneWidget);

    refreshSignal.value += 1;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(service.forceGatePending, isTrue);

    // 旧货架已完整缓存，但强制刷新仍在途；开关底栏不得递增 shelfSeq 误杀请求。
    await tester.tap(_key('manage_home_shelves_chip'));
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 80));
    expect(service.forceGatePending, isTrue);

    service.completeForcedRefresh();
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('强制刷新新动漫'), findsOneWidget);
    expect(find.text('初始动漫'), findsNothing);
    expect(find.byType(LoadingPreview), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('P2-4：首页货架加载期间删除唯一源不会残留 LoadingPreview 骨架或异常', (tester) async {
    final cat = _ShelfGateCatalogue(
      shouldHang: (source, typeId) => typeId == '2',
    );
    addTearDown(cat.completeAll);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({
      AppMeta.sourcesPrefsKey: jsonEncode([
        {
          'id': 's1',
          'name': '主力源',
          'type': 'standardJson',
          'url': 'https://example.com/api1',
          'createdAt': '2026-01-01T00:00:00Z',
        },
      ]),
      AppMeta.activeSourcePrefsKey: 's1',
    });

    await tester.pumpWidget(
      DingXiaoBaoApp(
        initialDisclaimerAccepted: true,
        enableNativePlayer: false,
        enableAutoUpdateCheck: false,
        vodService: cat,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // 确认删除前货架请求确实挂起且首页确实展示了骨架 LoadingPreview（避免空断言）。
    for (
      var i = 0;
      i < 20 && find.byType(LoadingPreview).evaluate().isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 25));
    }
    await tester.pump(const Duration(milliseconds: 50));
    expect(cat.pendingCount, greaterThan(0), reason: '货架请求应处于挂起中');
    expect(
      find.byType(LoadingPreview),
      findsWidgets,
      reason: '删除唯一源前首页应正在展示 LoadingPreview 骨架',
    );

    // 货架请求仍在挂起时进入「视频源」删除唯一源。
    await tester.tap(find.text('视频源').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除').last);
    await tester.pumpAndSettle();

    // 不先完成挂起请求，直接回到首页验证骨架已随源删除复位。
    await tester.tap(find.text('首页').first);
    await tester.pump();
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(LoadingPreview), findsNothing);
    expect(tester.takeException(), isNull);

    // 再放行旧挂起请求，确认迟到的旧回调不会重新带出加载态。
    cat.completeAll();
    await tester.pump();
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.byType(LoadingPreview), findsNothing);
    expect(find.text('还没有配置视频源'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('R2-C：多源货架请求挂起时删除当前活跃源自动切到备用源，无 LoadingPreview 残留', (
    tester,
  ) async {
    // 仅 s1 的动漫货架挂起；备用源 s2 的请求正常快速返回。
    final cat = _ShelfGateCatalogue(
      shouldHang: (source, typeId) => source.id == 's1' && typeId == '2',
    );
    addTearDown(cat.completeAll);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({
      AppMeta.sourcesPrefsKey: jsonEncode([
        {
          'id': 's1',
          'name': '主力源',
          'type': 'standardJson',
          'url': 'https://example.com/api1',
          'createdAt': '2026-01-01T00:00:00Z',
        },
        {
          'id': 's2',
          'name': '备用源',
          'type': 'standardJson',
          'url': 'https://example.com/api2',
          'createdAt': '2026-01-02T00:00:00Z',
        },
      ]),
      AppMeta.activeSourcePrefsKey: 's1',
    });

    await tester.pumpWidget(
      DingXiaoBaoApp(
        initialDisclaimerAccepted: true,
        enableNativePlayer: false,
        enableAutoUpdateCheck: false,
        vodService: cat,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    for (
      var i = 0;
      i < 20 && find.byType(LoadingPreview).evaluate().isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 25));
    }
    expect(cat.pendingCount, greaterThan(0), reason: 's1 货架请求确实挂起');
    expect(find.byType(LoadingPreview), findsWidgets);

    // 货架挂起期间切到「视频源」删除当前活跃源 s1，自动切到备用源 s2。
    await tester.tap(find.text('视频源').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除').last);
    await tester.pumpAndSettle();

    // 回到首页，s1 的旧货架请求仍挂起未完成，验证不残留骨架。
    await tester.tap(find.text('首页').first);
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(cat.pendingCount, greaterThan(0), reason: 's1 旧货架请求尚未完成');
    expect(find.byType(LoadingPreview), findsNothing);
    expect(find.text('主力源'), findsNothing);
    expect(find.text('备用源'), findsWidgets);
    expect(find.byType(VodPosterCard), findsWidgets);
    expect(tester.takeException(), isNull);

    // 最后放行 s1 迟到的货架响应，确认不会串台污染当前 s2 或残留加载骨架。
    cat.completeAll();
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(LoadingPreview), findsNothing);
    expect(find.byType(VodPosterCard), findsWidgets);
    expect(find.text('备用源新动漫'), findsWidgets);
    expect(find.text('主力源旧动漫'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('R2-C：打开「首页频道货架」底栏期间切换/修改源并调整货架开关后关闭底栏，加载状态正确复位', (tester) async {
    var hangEnabled = true;
    final cat = _ShelfGateCatalogue(
      shouldHang: (source, typeId) => hangEnabled && typeId == '2',
    );
    addTearDown(cat.completeAll);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({
      AppMeta.sourcesPrefsKey: jsonEncode([
        {
          'id': 's1',
          'name': '主力源',
          'type': 'standardJson',
          'url': 'https://example.com/api1',
          'createdAt': '2026-01-01T00:00:00Z',
        },
        {
          'id': 's2',
          'name': '备用源',
          'type': 'standardJson',
          'url': 'https://example.com/api2',
          'createdAt': '2026-01-02T00:00:00Z',
        },
      ]),
      AppMeta.activeSourcePrefsKey: 's1',
    });

    await tester.pumpWidget(
      DingXiaoBaoApp(
        initialDisclaimerAccepted: true,
        enableNativePlayer: false,
        enableAutoUpdateCheck: false,
        vodService: cat,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    for (
      var i = 0;
      i < 20 && find.byType(LoadingPreview).evaluate().isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 25));
    }
    expect(cat.pendingCount, greaterThan(0));
    expect(find.byType(LoadingPreview), findsWidgets);

    // 货架仍挂起时打开「首页频道货架」底栏（不调用 pumpAndSettle 以免被骨架呼吸动画阻塞）。
    await tester.tap(_key('manage_home_shelves_chip'));
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(find.text('首页频道货架'), findsOneWidget);
    expect(_key('shelf_toggle_anime'), findsOneWidget);

    // 底栏打开期间：切换货架可见开关 -> 切换活跃源到 s2 -> 修改 s2 地址 -> 再切回货架开关。
    await tester.tap(_key('shelf_toggle_anime'));
    await tester.pump(const Duration(milliseconds: 80));

    final browse = tester.widget<BrowsePage>(
      find.byType(BrowsePage, skipOffstage: false),
    );
    await browse.settingsController.setActiveSourceId('s2');
    await tester.pump(const Duration(milliseconds: 80));

    final s2 = browse.sourceRepository.findById('s2')!;
    await browse.sourceRepository.updateSource(
      s2.copyWith(url: 'https://example.com/api2-updated'),
    );
    await tester.pump(const Duration(milliseconds: 80));

    if (_key('shelf_toggle_anime').evaluate().isNotEmpty) {
      await tester.tap(_key('shelf_toggle_anime').last);
      await tester.pump(const Duration(milliseconds: 80));
    }

    // 关闭底栏后，停止新的货架挂起并放行所有已挂起请求，确认加载态彻底复位。
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 350));
    hangEnabled = false;
    cat.completeAll();
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 60));
      cat.completeAll();
      expect(tester.takeException(), isNull);
    }

    expect(find.text('首页频道货架'), findsNothing, reason: '底栏应已关闭');
    expect(find.byType(LoadingPreview), findsNothing, reason: '不得残留货架骨架');
    expect(find.byType(VodPosterCard), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('P2-R2-04：强制刷新期间重新开启货架，刷新结束后按新可见性补载', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final sources = SourceRepository();
    final settings = AppSettingsController();
    final history = WatchHistoryRepository();
    final favorites = FavoritesRepository();
    final player = AppPlayerController(enableNativePlayer: false);
    final refreshSignal = ValueNotifier<int>(0);
    final service = _PendingVisibilityShelfCatalogue();
    addTearDown(() async {
      await player.disposeOnce();
      sources.dispose();
      settings.dispose();
      history.dispose();
      favorites.dispose();
      refreshSignal.dispose();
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
        url: 'https://example.com/api1',
        createdAt: DateTime.utc(2026, 1, 1),
      ),
    );
    await settings.setActiveSourceId('s1');
    // 先隐藏动漫货架：强制刷新期间只请求仍可见的国产剧货架。
    await settings.setHomeShelfHidden('anime', true);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: BrowsePage(
            sourceRepository: sources,
            settingsController: settings,
            vodService: service,
            playerController: player,
            historyRepository: history,
            favoritesRepository: favorites,
            refreshSignal: refreshSignal,
            onOpenSources: () {},
            onOpenBatchImport: () {},
            onOpenHistory: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('初始国产剧'), findsOneWidget);
    expect(find.text('补载动漫'), findsNothing);

    refreshSignal.value += 1;
    await tester.pump();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(
      service.forcedShelfStarted.isCompleted,
      isTrue,
      reason: '强制刷新必须真正挂起在仍可见的国产剧货架上',
    );
    expect(service.forceGatePending, isTrue);

    // 强制刷新在途期间重新开启动漫货架并关闭底栏：补载必须排队到刷新收尾。
    await tester.tap(_key('manage_home_shelves_chip'));
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(find.text('首页频道货架'), findsOneWidget);
    await tester.tap(_key('shelf_toggle_anime'));
    await tester.pump();
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(service.forceGatePending, isTrue, reason: '底栏开关不得误杀强制刷新');
    expect(find.text('补载动漫'), findsNothing, reason: '刷新未收尾前不得提前补载');
    await tester.binding.handlePopRoute();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('首页频道货架'), findsNothing);

    service.completeForcedRefresh();
    await tester.pump();
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }

    expect(find.text('强制刷新国产剧'), findsOneWidget);
    expect(find.text('补载动漫'), findsOneWidget, reason: '刷新收尾后必须按新可见性补载');
    expect(find.byType(LoadingPreview), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('P2-R3-03：强刷挂起且触发待补载后销毁 BrowsePage，放行挂起请求零异常', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final sources = SourceRepository();
    final settings = AppSettingsController();
    final history = WatchHistoryRepository();
    final favorites = FavoritesRepository();
    final player = AppPlayerController(enableNativePlayer: false);
    final refreshSignal = ValueNotifier<int>(0);
    final service = _PendingVisibilityShelfCatalogue();
    addTearDown(() async {
      await player.disposeOnce();
      sources.dispose();
      settings.dispose();
      history.dispose();
      favorites.dispose();
      refreshSignal.dispose();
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
        url: 'https://example.com/api1',
        createdAt: DateTime.utc(2026, 1, 1),
      ),
    );
    await settings.setActiveSourceId('s1');
    await settings.setHomeShelfHidden('anime', true);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: BrowsePage(
            sourceRepository: sources,
            settingsController: settings,
            vodService: service,
            playerController: player,
            historyRepository: history,
            favoritesRepository: favorites,
            refreshSignal: refreshSignal,
            onOpenSources: () {},
            onOpenBatchImport: () {},
            onOpenHistory: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('初始国产剧'), findsOneWidget);
    expect(find.text('补载动漫'), findsNothing);

    refreshSignal.value += 1;
    for (var i = 0; i < 20 && !service.forcedShelfStarted.isCompleted; i++) {
      await tester.pump();
    }
    expect(
      service.forcedShelfStarted.isCompleted,
      isTrue,
      reason: '强制刷新必须真正挂起在国产剧货架上',
    );
    expect(service.forceGatePending, isTrue);

    // 强刷在途期间重新开启动漫货架：非强刷请求被排队并置起待补载标志。
    await settings.setHomeShelfHidden('anime', false);
    await tester.pump();
    expect(service.forceGatePending, isTrue, reason: '设置待补载不得取消强刷');
    expect(find.text('补载动漫'), findsNothing, reason: '强刷放行前不得提前补载');

    // 直接销毁 BrowsePage，随后放行挂起的强刷请求。
    await tester.pumpWidget(const SizedBox.shrink());
    expect(find.byType(BrowsePage), findsNothing);
    expect(tester.takeException(), isNull);

    service.completeForcedRefresh();
    for (var i = 0; i < 12; i++) {
      await tester.pump();
    }
    expect(find.byType(BrowsePage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // R2 P2-R2-05：footer 判定与工具栏内部换行阈值必须同口径（可用宽度 = 画布宽 - 24）。
  for (final width in <int>[607, 608, 612, 615, 616]) {
    testWidgets('P2-R2-05：全屏 ${width}px 进度条衬底与底部工具栏零几何重叠', (tester) async {
      await _viewport(tester, Size(width.toDouble(), 320));
      await tester.tap(find.byTooltip('全屏'));
      await tester.pumpAndSettle();

      final seekRect = tester.getRect(_key('player_fullscreen_seek_scrim'));
      final toolbarRect = tester.getRect(
        _key('player_fullscreen_bottom_scrim'),
      );
      expect(
        seekRect.bottom,
        lessThanOrEqualTo(toolbarRect.top),
        reason: '${width}px 全屏进度条衬底与底部工具栏必须零几何重叠',
      );
      if (width < 616) {
        expect(
          toolbarRect.height,
          greaterThan(52),
          reason: '${width}px 工具栏可用宽度不足 592，必须判定为双行',
        );
      } else {
        expect(
          toolbarRect.height,
          lessThanOrEqualTo(52),
          reason: '${width}px 工具栏可用宽度恰为 592，必须判定为单行',
        );
      }
      expect(find.byTooltip('退出全屏'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  test('无媒体不能切换伪造轨或外部地址', () async {
    final player = AppPlayerController(enableNativePlayer: false);
    addTearDown(player.disposeOnce);
    expect(player.audioTracks, isEmpty);
    for (final track in [
      const AudioTrack('1', null, null),
      AudioTrack.uri('https://example.com/other'),
    ]) {
      expect(
        await player.selectAudioTrack(
          track,
          generation: player.playbackGeneration,
        ),
        isFalse,
      );
    }
  });

  test('明暗主题正文、选中项、实心操作和次级文字均可读', () {
    for (final theme in [AppTheme.dark(), AppTheme.light()]) {
      final c = theme.colorScheme;
      // 叠加 Material 的按下状态层和按钮亮面，检查各渐变色标的对比度。
      final pressed = Color.alphaBlend(
        c.onPrimary.withValues(alpha: .1),
        c.primary,
      );
      for (final (fg, bg) in [
        (c.onSurface, c.surface),
        (c.onSurfaceVariant, c.surfaceContainerHigh),
        (c.onPrimary, c.primary),
        for (final tint in AppButtons.sheen.colors) ...[
          (c.onPrimary, Color.alphaBlend(tint, c.primary)),
          (c.onPrimary, Color.alphaBlend(tint, pressed)),
          (
            c.onSecondaryContainer,
            Color.alphaBlend(tint, c.secondaryContainer),
          ),
        ],
        (c.onPrimaryContainer, c.primaryContainer),
        (c.primary, c.surface),
      ]) {
        final luminance = [fg.computeLuminance(), bg.computeLuminance()]
          ..sort();
        expect(
          (luminance.last + .05) / (luminance.first + .05),
          greaterThanOrEqualTo(4.5),
        );
      }
    }
  });
}
