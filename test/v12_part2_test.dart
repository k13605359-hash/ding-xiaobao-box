import 'dart:convert';
import 'dart:io';

import 'package:ding_xiaobao_box/core/network/proxy_config.dart';
import 'package:ding_xiaobao_box/core/security/security_guard.dart';
import 'package:ding_xiaobao_box/data/models/library_models.dart';
import 'package:ding_xiaobao_box/data/models/video_source.dart';
import 'package:ding_xiaobao_box/data/repositories/library_repository.dart';
import 'package:ding_xiaobao_box/data/repositories/source_repository.dart';
import 'package:ding_xiaobao_box/services/app_player_controller.dart';
import 'package:ding_xiaobao_box/services/backup_service.dart';
import 'package:ding_xiaobao_box/services/settings_service.dart';
import 'package:ding_xiaobao_box/ui/pages/local_media_page.dart';
import 'package:ding_xiaobao_box/ui/widgets/player_viewport.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('项 5 · SecurityGuard UNC/设备路径全变体拦截与安全本地路径', () {
    test('isUncOrDevicePath 拦截所有 UNC、设备命名空间、编码伪装、ADS、保留设备名与路径穿越', () {
      const blockedCases = [
        r'\\server\share\a.mp4',
        '//server/share/a.mp4',
        r'\/server/share/a.mp4',
        r'\ server\share\a.mp4',
        r'\\?\UNC\server\share\a.mp4',
        r'\\.\UNC\server\share\a.mp4',
        '//?/UNC/server/share/a.mp4',
        '//./PhysicalDrive0',
        r'\\.\pipe\evil',
        'file:///C:/movies/a.mp4',
        'file://server/share/a.mp4',
        'smb://nas/share/a.mp4',
        'dav://nas/share/a.mp4',
        'fd://0',
        'pipe://1',
        '%5c%5cserver%5cshare%5ca.mp4',
        'file:%2f%2fserver/share/a.mp4',
        'C:relative.mp4',
        r'C:\movies\CON',
        r'C:\movies\NUL.mp4',
        r'C:\movies\COM1.mkv',
        r'C:\movies\LPT9.ts',
        r'C:\movies\a.mp4:secret_stream',
        r'C:\movies\..\secret\a.mp4',
        '/tmp/../etc/passwd',
        'C:\\movies\\bad\x00.mp4',
      ];
      for (final path in blockedCases) {
        expect(
          SecurityGuard.isUncOrDevicePath(path),
          isTrue,
          reason: '应拦截危险路径: $path',
        );
        expect(
          SecurityGuard.isSafeLocalMediaPath(path),
          isFalse,
          reason: 'isSafeLocalMediaPath 应拒绝: $path',
        );
      }

      expect(SecurityGuard.isSafeLocalMediaPath(''), isFalse);
      expect(SecurityGuard.isSafeLocalMediaPath('relative/video.mp4'), isFalse);
      expect(
        SecurityGuard.isSafeLocalMediaPath(r'D:\Movies\第01集.mp4'),
        isTrue,
      );
      expect(
        SecurityGuard.isSafeLocalMediaPath('/storage/emulated/0/Movies/ep1.mkv'),
        isTrue,
      );
    });

    test('LocalMediaPage.scanDirectoryShallow 过滤隐藏文件与非媒体文件并按文件名排序', () async {
      final tempDir = await Directory.systemTemp.createTemp('dxb_local_scan_');
      try {
        await File('${tempDir.path}/b_ep2.mkv').writeAsString('x');
        await File('${tempDir.path}/a_ep1.mp4').writeAsString('x');
        await File('${tempDir.path}/.hidden.mp4').writeAsString('x');
        await File('${tempDir.path}/readme.txt').writeAsString('x');
        final subDir = Directory('${tempDir.path}/sub');
        await subDir.create();
        await File('${subDir.path}/deep.mp4').writeAsString('x');

        final scanned = await LocalMediaPage.scanDirectoryShallow(tempDir.path);
        expect(scanned.map((e) => e.fileName).toList(), [
          'a_ep1.mp4',
          'b_ep2.mkv',
        ]);
      } finally {
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('项 5 & 铁律 A · openLocalFile → openRemoteStream 白名单强恢复', () {
    setUp(() {
      NetworkProxyRuntime.apply(NetworkProxySettings.defaults);
    });

    test('本地播放放行 file,crypto 后切回直连远程流强制重写严格白名单且绝不含 file', () async {
      final tempDir = await Directory.systemTemp.createTemp('dxb_local_play_');
      final localVideo = File('${tempDir.path}/demo.mp4');
      await localVideo.writeAsString('dummy');
      final written = <(String, String)>[];

      final controller = AppPlayerController(
        enableNativePlayer: false,
        nativePropertyWriteHookForTest: (prop, val) async {
          written.add((prop, val));
        },
      );

      try {
        // 1. 非法 UNC 路径直接 Fail-Closed 拦截
        final uncOk = await controller.openLocalFile(r'\\evil\share\a.mp4');
        expect(uncOk, isFalse);

        // 2. 打开合法本地文件：仅放行 file,crypto（不含 http/https/httpproxy）
        final localOk = await controller.openLocalFile(localVideo.path);
        expect(localOk, isTrue);
        expect(controller.isLocalPlayback, isTrue);
        expect(controller.nativeWhitelistModeForTest, 'localOnly');
        final localDemuxer = written
            .lastWhere((e) => e.$1 == 'demuxer-lavf-o')
            .$2;
        expect(localDemuxer, contains('protocol_whitelist=[file,crypto]'));
        expect(localDemuxer, isNot(contains('http,')));
        expect(localDemuxer, isNot(contains('https')));
        expect(localDemuxer, isNot(contains('httpproxy')));

        // 3. 本地播放期间后台代理变更不往本地会话写入 httpproxy
        final beforeProxyCount = written.length;
        NetworkProxyRuntime.apply(
          const NetworkProxySettings(
            mode: NetworkProxyMode.custom,
            host: '127.0.0.1',
            port: 7890,
          ),
        );
        await controller.applyNetworkProxy();
        expect(written.length, beforeProxyCount);
        expect(controller.nativeWhitelistModeForTest, 'localOnly');

        // 切回直连（模拟本地前/后均为直连 _appliedProxyUrl == '' 的经典短路陷阱）
        NetworkProxyRuntime.apply(NetworkProxySettings.defaults);

        // 4. 切回远程流必须强制重刷严格远程白名单且绝不含 file
        final remoteOk = await controller.openRemoteStream(
          'https://cdn.example.com/live/ep1.m3u8',
          allowLan: false,
        );
        expect(remoteOk, isTrue);
        expect(controller.isLocalPlayback, isFalse);
        expect(controller.nativeWhitelistModeForTest, 'remoteStrict');
        final remoteDemuxer = written
            .lastWhere((e) => e.$1 == 'demuxer-lavf-o')
            .$2;
        expect(remoteDemuxer, contains('tcp,tls,http,https,crypto'));
        expect(remoteDemuxer, isNot(contains('file')));
        expect(
          written.lastWhere((e) => e.$1 == 'http-header-fields').$2,
          isEmpty,
        );

        // 5. 本地播放后经 leavePage 离页退出也必须归零 sub-delay 并立刻恢复严格远程白名单（防残余 file）
        final owner = Object();
        final localAgain = await controller.openLocalFile(
          localVideo.path,
          callbackOwner: owner,
        );
        expect(localAgain, isTrue);
        await controller.setSubtitleDelay(1.2);
        expect(controller.nativeWhitelistModeForTest, 'localOnly');
        await controller.leavePage(owner);
        expect(controller.isLocalPlayback, isFalse);
        expect(controller.subtitleDelaySeconds, 0.0);
        expect(controller.nativeWhitelistModeForTest, 'remoteStrict');
        final afterLeaveDemuxer = written
            .lastWhere((e) => e.$1 == 'demuxer-lavf-o')
            .$2;
        expect(afterLeaveDemuxer, isNot(contains('file')));
      } finally {
        await controller.disposeOnce();
        await tempDir.delete(recursive: true);
      }
    });

    test('verifyNativeProxyReadback 显式拒绝包含 file 的远程白名单', () {
      expect(
        AppPlayerController.verifyNativeProxyReadback(
          expected: const ProxyResolution.direct(),
          actualHttpProxy: '',
          actualStreamLavf: 'http_proxy=none',
          actualDemuxerLavf:
              'allowed_extensions=ALL,protocol_whitelist=[tcp,tls,http,https,crypto,file],http_proxy=none',
        ),
        isFalse,
      );
    });
  });

  group('项 7 & 项 9 · sub-delay 偏移归零、hwdec 切换与设置备份兼容', () {
    test('sub-delay 支持 ±0.1s 偏移与边界裁剪，切集/停止自动归零', () async {
      final written = <(String, String)>[];
      final controller = AppPlayerController(
        enableNativePlayer: false,
        nativePropertyWriteHookForTest: (prop, val) async {
          written.add((prop, val));
        },
      );
      try {
        await controller.adjustSubtitleDelay(0.1);
        expect(controller.subtitleDelaySeconds, 0.1);
        expect(written.last, ('sub-delay', '0.1'));

        await controller.adjustSubtitleDelay(-0.6);
        expect(controller.subtitleDelaySeconds, -0.5);
        expect(written.last, ('sub-delay', '-0.5'));

        await controller.setSubtitleDelay(99.0);
        expect(controller.subtitleDelaySeconds, 10.0);

        await controller.openRemoteStream(
          'https://cdn.example.com/v/ep2.m3u8',
          allowLan: false,
        );
        expect(controller.subtitleDelaySeconds, 0.0);
        expect(
          written.lastWhere((e) => e.$1 == 'sub-delay').$2,
          '0.0',
        );

        await controller.setCompatibleDecodeMode(true);
        expect(controller.compatibleDecodeMode, isTrue);
        expect(written.last, ('hwdec', 'no'));

        await controller.setCompatibleDecodeMode(false);
        expect(controller.compatibleDecodeMode, isFalse);
        expect(written.last, ('hwdec', 'auto-safe'));
      } finally {
        await controller.disposeOnce();
      }
    });

    test('AppSettingsController 新设置持久化与旧备份向后兼容', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = AppSettingsController();
      await settings.load();
      expect(settings.subtitleColorPreset, SubtitleColorPreset.white);
      expect(settings.subtitleShadowEnabled, isTrue);
      expect(settings.subtitleBgOpacityPreset, SubtitleBgOpacityPreset.light);
      expect(settings.compatibleDecodeMode, isFalse);
      expect(settings.touchGesturesEnabled, isTrue);

      await settings.setSubtitleColorPreset(SubtitleColorPreset.yellow);
      await settings.setSubtitleShadowEnabled(false);
      await settings.setSubtitleBgOpacityPreset(SubtitleBgOpacityPreset.dark);
      await settings.setCompatibleDecodeMode(true);
      await settings.setTouchGesturesEnabled(false);

      final exported = settings.toBackupJson();
      expect(exported['subtitleColorPreset'], 'yellow');
      expect(exported['subtitleShadowEnabled'], isFalse);
      expect(exported['subtitleBgOpacityPreset'], 'dark');
      expect(exported['compatibleDecodeMode'], isTrue);
      expect(exported['touchGesturesEnabled'], isFalse);

      // 旧版本备份（缺少新字段）导入不崩溃且保留已有有效值
      final restored = AppSettingsController();
      await restored.applyBackupJson({'themeMode': 'dark', 'autoPlayNext': false});
      expect(restored.themeMode, ThemeMode.dark);
      expect(restored.autoPlayNext, isFalse);
      expect(restored.subtitleColorPreset, SubtitleColorPreset.white);
      expect(restored.touchGesturesEnabled, isTrue);
    });
  });

  group('项 8 & 铁律 C · WatchHistoryEntry 已看标记、续播不断档与备份本地隔离', () {
    test('WatchHistoryEntry 已看列表上限 300 条、新字段往返及旧 JSON 兼容', () {
      final many = List<String>.generate(350, (i) => 'ep_$i');
      final normalized = WatchHistoryEntry.normalizeWatchedEpisodeIds(many);
      expect(normalized.length, WatchHistoryEntry.maxWatchedEpisodeIds);
      expect(normalized.first, 'ep_50');
      expect(normalized.last, 'ep_349');

      final entry = WatchHistoryEntry(
        sourceId: 'src1',
        sourceName: '测试源',
        vodId: 'vod1',
        vodName: '庆余年',
        lineIndex: 0,
        episodeIndex: 1,
        episodeTitle: '第02集',
        episodeId: 'ep_2',
        positionMs: 0,
        durationMs: 0,
        updatedAt: DateTime(2026, 12, 30),
        watchedEpisodeIds: const ['ep_1'],
        completedCurrentEpisode: true,
        nextEpisodeTitle: '第02集',
        nextEpisodeId: 'ep_2',
        nextEpisodeIndex: 1,
      );
      final parsed = WatchHistoryEntry.tryFromJson(entry.toJson());
      expect(parsed, isNotNull);
      expect(parsed!.isEpisodeWatched('ep_1'), isTrue);
      expect(parsed.completedCurrentEpisode, isTrue);
      expect(parsed.nextEpisodeTitle, '第02集');
      expect(parsed.nextEpisodeIndex, 1);

      // 旧版 JSON 缺省所有新字段
      final legacy = WatchHistoryEntry.tryFromJson({
        'sourceId': 'src1',
        'sourceName': '测试源',
        'vodId': 'vod2',
        'vodName': '老剧',
        'lineIndex': 0,
        'episodeIndex': 0,
        'episodeTitle': '第01集',
        'positionMs': 12000,
        'durationMs': 60000,
        'updatedAt': '2026-12-01T00:00:00.000',
      });
      expect(legacy, isNotNull);
      expect(legacy!.watchedEpisodeIds, isEmpty);
      expect(legacy.completedCurrentEpisode, isFalse);
      expect(legacy.nextEpisodeTitle, isEmpty);
      expect(legacy.nextEpisodeIndex, isNull);
    });

    test('BackupService 绝不导出本地路径历史记录，导入亦严格拒绝本地路径', () async {
      SharedPreferences.setMockInitialValues({});
      final sourceRepo = SourceRepository();
      final favRepo = FavoritesRepository();
      final histRepo = WatchHistoryRepository();
      final settings = AppSettingsController();
      await Future.wait([
        sourceRepo.load(),
        favRepo.load(),
        histRepo.load(),
        settings.load(),
      ]);

      await sourceRepo.addSource(
        VideoSource(
          id: 'src_ok',
          name: '正规源',
          type: VideoSourceType.standardJson,
          url: 'https://api.example.com/api.php/provide/vod',
          createdAt: DateTime(2026, 12, 30),
        ),
      );
      final src = sourceRepo.sources.first;
      await histRepo.upsert(
        WatchHistoryEntry(
          sourceId: src.id,
          sourceName: src.name,
          vodId: '100',
          vodName: '网络剧',
          lineIndex: 0,
          episodeIndex: 0,
          episodeTitle: '第1集',
          updatedAt: DateTime(2026, 12, 30),
        ),
      );
      await histRepo.upsert(
        WatchHistoryEntry(
          sourceId: 'local_media',
          sourceName: '本地',
          vodId: r'D:\Movies\secret.mp4',
          vodName: '本地片',
          lineIndex: 0,
          episodeIndex: 0,
          episodeTitle: 'secret.mp4',
          updatedAt: DateTime(2026, 12, 30),
        ),
      );

      final backup = BackupService(
        sourceRepository: sourceRepo,
        favorites: favRepo,
        history: histRepo,
        settings: settings,
      );
      final exported = backup.exportJson();
      expect(exported, isNot(contains('secret.mp4')));
      expect(exported, isNot(contains('local_media')));

      // 导入含本地路径的恶意备份 JSON 时自动过滤掉本地记录
      final malicious = jsonEncode({
        'format': BackupService.formatId,
        'schemaVersion': BackupService.schemaVersion,
        'sources': [
          {
            'id': 's1',
            'name': '非法本地源',
            'url': 'file:///C:/evil.json',
          },
        ],
        'favorites': const [],
        'history': [
          {
            'sourceId': 'local_media',
            'sourceName': '本地',
            'vodId': '/Users/me/private.mkv',
            'vodName': '私密视频',
            'lineIndex': 0,
            'episodeIndex': 0,
            'episodeTitle': 'private.mkv',
            'updatedAt': '2026-12-30T00:00:00.000',
          },
        ],
        'settings': const {},
      });
      final report = await backup.importJson(malicious);
      expect(report.sourcesAdded, 0);
      expect(report.historyMerged, 0);
    });
  });

  group('项 8 & 项 9 & 项 10 · 倒计时浮窗、长按 PointerCancel 恢复与亮度遮罩组件测试', () {
    testWidgets('NextEpisodeCountdownCard 支持立即播放与取消且零悬空 Timer', (tester) async {
      var playedNow = false;
      var cancelled = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NextEpisodeCountdownCard(
              nextEpisodeTitle: '第02集',
              remainingSeconds: 12,
              onPlayNow: () => playedNow = true,
              onCancel: () => cancelled = true,
            ),
          ),
        ),
      );

      expect(find.text('即将播放下一集：第02集（12s）'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('next_episode_cancel')));
      expect(cancelled, isTrue);
      await tester.tap(find.byKey(const ValueKey('next_episode_play_now')));
      expect(playedNow, isTrue);
    });

    testWidgets('长按临时 2.0x 在 PointerCancelEvent 后必须 100% 恢复原倍速', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = AppSettingsController();
      await settings.load();
      final player = AppPlayerController(enableNativePlayer: false);
      await player.setRate(1.25);
      final videoKey = GlobalKey<VideoState>();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlayerViewport(
              videoKey: videoKey,
              playerController: player,
              settingsController: settings,
            ),
          ),
        ),
      );

      final gestureFinder = find.byKey(
        const ValueKey('player_touch_gesture_layer'),
      );
      final center = tester.getCenter(gestureFinder);
      final gesture = await tester.startGesture(center);
      // 超过 500ms 触发长按 2.0x 临时倍速
      await tester.pump(const Duration(milliseconds: 650));
      expect(player.rate, 2.0);
      expect(find.text('2.0x 临时倍速中'), findsOneWidget);

      // 模拟 Flutter 3.35 系统打断触发 PointerCancelEvent
      await gesture.cancel();
      await tester.pump();
      expect(player.rate, 1.25);

      await tester.pump(const Duration(seconds: 2));
      await player.disposeOnce();
    });

    testWidgets('左侧上下滑触发纯 Flutter 亮度遮罩；关闭 touchGesturesEnabled 后禁用手势', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = AppSettingsController();
      await settings.load();
      final player = AppPlayerController(enableNativePlayer: false);
      await player.setRate(1.0);
      final videoKey = GlobalKey<VideoState>();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlayerViewport(
              videoKey: videoKey,
              playerController: player,
              settingsController: settings,
            ),
          ),
        ),
      );

      final gestureFinder = find.byKey(
        const ValueKey('player_touch_gesture_layer'),
      );
      final rect = tester.getRect(gestureFinder);
      final leftPoint = Offset(rect.left + rect.width * 0.2, rect.center.dy);

      // 左侧向下滑调低亮度 -> 出现纯 Flutter 亮度遮罩
      await tester.dragFrom(leftPoint, const Offset(0, 80));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('player_brightness_overlay')),
        findsOneWidget,
      );

      // 关闭手势总开关后，长按不再触发 2.0x
      await settings.setTouchGesturesEnabled(false);
      await tester.pump();
      final g2 = await tester.startGesture(rect.center);
      await tester.pump(const Duration(milliseconds: 650));
      expect(player.rate, 1.0);
      await g2.up();
      await tester.pump(const Duration(seconds: 2));

      await player.disposeOnce();
    });

    testWidgets('PlayerKeyboardScope 在 EditableText 输入框获焦时不抢占空格键', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = AppSettingsController();
      await settings.load();
      final player = AppPlayerController(enableNativePlayer: false);
      await player.openRemoteStream(
        'https://cdn.example.com/v/ep1.m3u8',
        allowLan: false,
      );
      final videoKey = GlobalKey<VideoState>();
      final textController = TextEditingController();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlayerKeyboardScope(
              videoKey: videoKey,
              playerController: player,
              settingsController: settings,
              child: TextField(
                key: const ValueKey('search_input'),
                controller: textController,
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('search_input')));
      await tester.pump();
      expect(player.isPlaying, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      // 焦点在输入框时 Space 绝不暂停播放
      expect(player.isPlaying, isTrue);

      textController.dispose();
      await player.disposeOnce();
    });
  });
}
