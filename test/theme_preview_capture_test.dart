import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:ding_xiaobao_box/app.dart';
import 'package:ding_xiaobao_box/core/constants/app_meta.dart';
import 'package:ding_xiaobao_box/data/models/video_source.dart';
import 'package:ding_xiaobao_box/data/models/vod_models.dart';
import 'package:ding_xiaobao_box/services/app_player_controller.dart';
import 'package:ding_xiaobao_box/services/settings_service.dart';
import 'package:ding_xiaobao_box/services/vod_service.dart';
import 'package:ding_xiaobao_box/ui/pages/browse_page.dart';
import 'package:ding_xiaobao_box/ui/theme/app_theme.dart';
import 'package:ding_xiaobao_box/ui/widgets/player_viewport.dart';
import 'package:ding_xiaobao_box/ui/widgets/vod_poster_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _outDir = '/opt/cursor/artifacts';
const _cjkCandidates = [
  '/tmp/fonts/NotoSansSC-Regular.otf',
  '/usr/share/fonts/truetype/droid/DroidSansFallbackFull.ttf',
];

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
  }) async => const VodPageResult(
    page: 1,
    pageCount: 1,
    limit: 16,
    total: 8,
    categories: [VodCategory(id: '1', name: '国产剧')],
    items: [
      VodSummary(
        id: 'demo',
        name: '山海之间',
        typeId: '1',
        typeName: '华语剧集',
        remarks: '更新至第 18 集',
      ),
      VodSummary(
        id: 'film2',
        name: '长风渡',
        typeId: '1',
        typeName: '华语剧集',
        remarks: '全 40 集',
      ),
      VodSummary(
        id: 'film3',
        name: '繁花',
        typeId: '1',
        typeName: '华语剧集',
        remarks: '全 30 集',
      ),
      VodSummary(
        id: 'film4',
        name: '漫长的季节',
        typeId: '1',
        typeName: '华语剧集',
        remarks: '全 12 集',
      ),
      VodSummary(
        id: 'film5',
        name: '狂飙',
        typeId: '1',
        typeName: '华语剧集',
        remarks: '全 39 集',
      ),
      VodSummary(
        id: 'film6',
        name: '三体',
        typeId: '1',
        typeName: '科幻',
        remarks: '全 30 集',
      ),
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
    content: '一段穿越山海的旅程。夜色落在旧城墙上，风把灯影吹得很慢。',
    typeName: summary.typeName,
    year: '2026',
    area: '中国大陆',
    remarks: summary.remarks,
    playSources: [
      PlaySource(
        name: '高清线路',
        episodes: [
          for (var i = 1; i <= 18; i++)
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
  Duration get position => const Duration(minutes: 12, seconds: 8);
  @override
  Duration get duration => const Duration(minutes: 48, seconds: 20);
}

Future<void> _loadPreviewFonts() async {
  Future<void> load(String family, String path) async {
    final file = File(path);
    if (!file.existsSync()) return;
    final bytes = await file.readAsBytes();
    final loader = FontLoader(family)
      ..addFont(Future.value(ByteData.view(bytes.buffer)));
    await loader.load();
  }

  for (final path in _cjkCandidates) {
    if (File(path).existsSync()) {
      await load('Noto Sans CJK SC', path);
      await load('Noto Sans SC', path);
      await load('Segoe UI', path);
      await load('Microsoft YaHei', path);
      await load('Microsoft YaHei UI', path);
      break;
    }
  }
  await load(
    'Roboto',
    '/tmp/flutter-sdk/flutter/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
  );
  await load('Inter', 'assets/fonts/Inter-Regular.ttf');
  await load('Inter', 'assets/fonts/Inter-SemiBold.ttf');
  await load('Nunito Sans', 'assets/fonts/NunitoSans-Regular.ttf');
  await load('Nunito Sans', 'assets/fonts/NunitoSans-SemiBold.ttf');
  await load(
    'MaterialIcons',
    '/tmp/flutter-sdk/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  );
}

Future<void> _savePng(WidgetTester tester, String name) async {
  final boundary =
      tester.renderObject(find.byKey(const ValueKey('preview_root')))
          as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('$_outDir/$name');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  final enabled = Platform.environment['WRITE_THEME_PREVIEWS'] == '1';

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await _loadPreviewFonts();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({
      AppMeta.sourcesPrefsKey: jsonEncode([
        {
          'id': 'sample',
          'name': '影院精选',
          'type': 'standardJson',
          'url': 'https://example.com/api.php/provide/vod',
          'createdAt': '2026-01-01T00:00:00Z',
        },
      ]),
    });
  });

  testWidgets('capture theme preview frames', (tester) async {
    if (!enabled) return;
    // ignore: avoid_print
    print('preview capture start');

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    Future<void> settle() async {
      await tester.pump();
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
    }

    var pumpSeq = 0;
    Future<AppSettingsController> pumpApp(Size size) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      pumpSeq += 1;
      await tester.pumpWidget(
        RepaintBoundary(
          key: const ValueKey('preview_root'),
          child: DingXiaoBaoApp(
            key: ValueKey('preview_app_$pumpSeq'),
            initialDisclaimerAccepted: true,
            enableNativePlayer: false,
            enableAutoUpdateCheck: false,
            vodService: _Catalogue(),
          ),
        ),
      );
      await settle();
      await tester.pump(const Duration(milliseconds: 800));
      return tester
          .widget<BrowsePage>(find.byType(BrowsePage, skipOffstage: false))
          .settingsController;
    }

    Future<void> apply(
      AppSettingsController settings, {
      required AppThemePreset preset,
      required ThemeMode mode,
    }) async {
      await settings.setThemePreset(preset);
      await settings.setThemeMode(mode);
      await settle();
    }

    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var settings = await pumpApp(const Size(1280, 800));
    // ignore: avoid_print
    print('desktop app pumped');
    await apply(
      settings,
      preset: AppThemePreset.classic,
      mode: ThemeMode.dark,
    );
    await _savePng(tester, 'frame-desktop-classic-dark.png');

    await apply(
      settings,
      preset: AppThemePreset.inkCinema,
      mode: ThemeMode.dark,
    );
    await _savePng(tester, 'frame-desktop-ink-dark.png');

    await apply(
      settings,
      preset: AppThemePreset.warmPaper,
      mode: ThemeMode.light,
    );
    await _savePng(tester, 'frame-desktop-paper-light.png');

    settings = await pumpApp(const Size(390, 844));
    await apply(
      settings,
      preset: AppThemePreset.inkCinema,
      mode: ThemeMode.dark,
    );
    await _savePng(tester, 'frame-mobile-ink-dark-home.png');
    await tester.tap(find.byKey(const ValueKey('mobile_profile_button')));
    await settle();
    await tester.ensureVisible(find.text('播放设置与备份'));
    await tester.tap(find.text('播放设置与备份'));
    await settle();
    await _savePng(tester, 'frame-mobile-ink-dark-settings.png');

    settings = await pumpApp(const Size(390, 844));
    await apply(
      settings,
      preset: AppThemePreset.inkCinema,
      mode: ThemeMode.light,
    );
    await _savePng(tester, 'frame-mobile-ink-light-home.png');

    settings = await pumpApp(const Size(390, 844));
    await apply(
      settings,
      preset: AppThemePreset.warmPaper,
      mode: ThemeMode.light,
    );
    await _savePng(tester, 'frame-mobile-paper-light-home.png');
    await tester.tap(find.byKey(const ValueKey('mobile_profile_button')));
    await settle();
    await tester.ensureVisible(find.text('播放设置与备份'));
    await tester.tap(find.text('播放设置与备份'));
    await settle();
    await _savePng(tester, 'frame-mobile-paper-light-settings.png');

    settings = await pumpApp(const Size(390, 844));
    await apply(
      settings,
      preset: AppThemePreset.warmPaper,
      mode: ThemeMode.dark,
    );
    await _savePng(tester, 'frame-mobile-paper-dark-home.png');

    settings = await pumpApp(const Size(390, 844));
    await apply(
      settings,
      preset: AppThemePreset.inkCinema,
      mode: ThemeMode.light,
    );
    await tester.tap(find.byType(VodPosterCard).first);
    await settle();
    await tester.pump(const Duration(milliseconds: 400));
    await _savePng(tester, 'frame-detail-ink-light.png');

    final player = _Playback();
    final playerSettings = AppSettingsController();
    await playerSettings.load();
    await playerSettings.setThemePreset(AppThemePreset.inkCinema);
    await playerSettings.setThemeMode(ThemeMode.light);
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('com.alexmercerind/media_kit_video');
    messenger.setMockMethodCallHandler(channel, (method) async => null);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      player.videoController.notifier.dispose();
      await player.disposeOnce();
      playerSettings.dispose();
    });
    tester.view.physicalSize = const Size(960, 540);
    final videoKey = GlobalKey<VideoState>();
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('preview_root'),
        child: MaterialApp(
          theme: AppTheme.light(preset: AppThemePreset.inkCinema),
          home: Scaffold(
            backgroundColor: const Color(0xFF0D0F14),
            body: Stack(
              fit: StackFit.expand,
              children: [
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        Color(0xFF3A2A1C),
                        Color(0xFF8A6238),
                        Color(0xFF1A1410),
                      ],
                    ),
                  ),
                ),
                PlayerViewport(
              videoKey: videoKey,
              playerController: player,
              settingsController: playerSettings,
              onOpenEpisodes: (_) async {},
              onNextEpisode: () {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await settle();
    await tester.tap(find.byType(PlayerViewport));
    await settle();
    await _savePng(tester, 'frame-player-overlay.png');
  });
}
