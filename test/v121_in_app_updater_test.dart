import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ding_xiaobao_box/core/network/safe_http_client.dart';
import 'package:ding_xiaobao_box/services/settings_service.dart';
import 'package:ding_xiaobao_box/services/update_installer.dart';
import 'package:ding_xiaobao_box/services/update_service.dart';
import 'package:ding_xiaobao_box/ui/theme/app_theme.dart';
import 'package:ding_xiaobao_box/ui/widgets/update_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _shaA =
    'a98efeb73989aa6a00ad2010fb8d784c75f59aa7ef2b5c3ad03fdd5a3e422587';
const _shaB =
    '757537965f7e77487c43af9db077bad4dd14128e8afcfd7822b76f694015019c';
const _winUrl =
    'https://github.com/k13605359-hash/ding-xiaobao-box/releases/download/v1.2.1/DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe';
const _apkUrl =
    'https://github.com/k13605359-hash/ding-xiaobao-box/releases/download/v1.2.1/DingXiaoBaoBox-v1.2.1-android-arm64-v8a.apk';
const _sumsUrl =
    'https://github.com/k13605359-hash/ding-xiaobao-box/releases/download/v1.2.1/SHA256SUMS.txt';
const _releasePage =
    'https://github.com/k13605359-hash/ding-xiaobao-box/releases/tag/v1.2.1';

List<int> _fakePeBytes([int extraLen = 64]) => <int>[
  0x4D, 0x5A, 0x90, 0x00, // MZ header
  ...List<int>.filled(extraLen, 0x41),
];

List<int> _fakeApkBytes([int extraLen = 64]) => <int>[
  0x50, 0x4B, 0x03, 0x04, // PK\x03\x04 ZIP/APK header
  ...List<int>.filled(extraLen, 0x42),
];

void main() {
  final publicIp = [InternetAddress('140.82.121.6')];
  final lanIp = [InternetAddress('192.168.1.25')];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('UpdateInstaller · 域名白名单、文件名安全与摘要解析', () {
    test('官方下载重定向白名单仅放行本仓 GitHub 与官方 CDN HTTPS', () {
      expect(
        UpdateInstaller.isTrustedAssetRedirectUri(Uri.parse(_winUrl)),
        isTrue,
      );
      expect(
        UpdateInstaller.isTrustedAssetRedirectUri(
          Uri.parse(
            'https://release-assets.githubusercontent.com/github-production-release-asset/1/a.exe?sp=r&sig=abc',
          ),
        ),
        isTrue,
      );
      expect(
        UpdateInstaller.isTrustedAssetRedirectUri(
          Uri.parse(
            'https://objects.githubusercontent.com/github-production-release-asset-123/file?token=xyz',
          ),
        ),
        isTrue,
      );

      // 拦截降级 HTTP、第三方域名、后缀仿冒、userInfo、非标准端口、他仓路径、路径穿越、fragment
      for (final bad in [
        'http://release-assets.githubusercontent.com/a.exe',
        'https://evil.example.com/a.exe',
        'https://objects.githubusercontent.com.evil.com/a.exe',
        'https://evil@objects.githubusercontent.com/a.exe',
        'https://objects.githubusercontent.com:8443/a.exe',
        'https://github.com/attacker/other/releases/download/v1/a.exe',
        'https://objects.githubusercontent.com/a/../b.exe',
        'https://objects.githubusercontent.com/a/%2e%2e/b.exe',
        'https://objects.githubusercontent.com/a.exe#frag',
      ]) {
        expect(
          UpdateInstaller.parseTrustedAssetRedirectUrl(bad),
          isNull,
          reason: bad,
        );
      }
    });

    test('安装包文件名严格过滤穿越、保留设备名与跨平台错配后缀', () {
      expect(
        UpdateInstaller.sanitizeAssetFileName(
          'DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe',
          platform: UpdatePlatform.windows,
        ),
        'DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe',
      );
      expect(
        UpdateInstaller.sanitizeAssetFileName(
          'DingXiaoBaoBox-v1.2.1-android-arm64-v8a.apk',
          platform: UpdatePlatform.android,
        ),
        'DingXiaoBaoBox-v1.2.1-android-arm64-v8a.apk',
      );

      for (final bad in [
        '../evil.exe',
        r'sub\evil.exe',
        'CON.exe',
        'NUL.exe',
        'setup.apk',
        'file name.exe',
        '.hidden.exe',
      ]) {
        expect(
          UpdateInstaller.sanitizeAssetFileName(
            bad,
            platform: UpdatePlatform.windows,
          ),
          isNull,
          reason: bad,
        );
      }
      expect(
        UpdateInstaller.sanitizeAssetFileName(
          'setup.exe',
          platform: UpdatePlatform.android,
        ),
        isNull,
      );
    });

    test('准确解析 GitHub digest、中英文 certutil 输出与 SHA256SUMS.txt', () {
      expect(
        UpdateInstaller.parseGithubAssetDigest('sha256:$_shaA'),
        _shaA,
      );
      expect(UpdateInstaller.parseGithubAssetDigest('md5:$_shaA'), isNull);
      expect(UpdateInstaller.parseGithubAssetDigest('sha256:1234'), isNull);

      const certutilZh =
          'SHA256 的 C:\\tmp\\setup.exe 哈希:\r\n'
          'a98efeb7 3989aa6a 00ad2010 fb8d784c 75f59aa7 ef2b5c3a d03fdd5a 3e422587\r\n'
          'CertUtil: -hashfile 命令成功完成。\r\n';
      expect(UpdateInstaller.parseCertutilSha256Output(certutilZh), _shaA);
      expect(UpdateInstaller.parseCertutilSha256Output('invalid'), isNull);

      const sums = '''
# official checksums
$_shaA  DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe
$_shaB *dist/DingXiaoBaoBox-v1.2.1-android-arm64-v8a.apk
''';
      expect(
        UpdateInstaller.parseSha256SumsText(
          sums,
          'DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe',
        ),
        _shaA,
      );
      expect(
        UpdateInstaller.parseSha256SumsText(
          sums,
          'DingXiaoBaoBox-v1.2.1-android-arm64-v8a.apk',
        ),
        _shaB,
      );
      // 冲突同名摘要 Fail-Closed
      expect(
        UpdateInstaller.parseSha256SumsText(
          '$_shaA  a.exe\n$_shaB  a.exe\n',
          'a.exe',
        ),
        isNull,
      );
    });

    test('Windows 安装参数区分安装版与便携版，并处理不可写目录回退', () {
      final installedArgs = UpdateInstaller.buildWindowsInstallerArgs(
        const WindowsInstallTarget(
          installDir: r'D:\Apps\DingXiaoBaoBox',
          isPortable: false,
        ),
      );
      expect(
        installedArgs,
        containsAllInOrder([
          '/SP-',
          '/SILENT',
          '/CLOSEAPPLICATIONS',
          '/NORESTART',
          r'/DIR=D:\Apps\DingXiaoBaoBox',
        ]),
      );
      expect(installedArgs, isNot(contains('/NOICONS')));

      final portableArgs = UpdateInstaller.buildWindowsInstallerArgs(
        const WindowsInstallTarget(
          installDir: r'D:\Portable\丁小宝盒子',
          isPortable: true,
        ),
      );
      expect(portableArgs, contains(r'/DIR=D:\Portable\丁小宝盒子'));
      expect(portableArgs, contains('/NOICONS'));

      final fallbackArgs = UpdateInstaller.buildWindowsInstallerArgs(
        const WindowsInstallTarget(installDir: null, isPortable: true),
      );
      expect(fallbackArgs.any((a) => a.startsWith('/DIR=')), isFalse);
      expect(fallbackArgs, contains('/NOICONS'));
    });
  });

  group('UpdateInstaller + UpdateService · 全链路下载校验、防篡改与双端安装', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('dxb_updater_test_');
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('Windows 闭环：GitHub 302 跳转官方 CDN → 流式落盘 → 校验通过 → 停播 → 拉起安装器并退出', () async {
      final payload = _fakePeBytes(128);
      final requestedUris = <Uri>[];
      var beforeExitCalled = false;
      var exitCalled = false;
      String? launchedExe;
      List<String>? launchedArgs;

      final installer = UpdateInstaller(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _RoutingStubHttpClient((uri) {
          requestedUris.add(uri);
          if (uri.host == 'github.com') {
            return _DownloadStubResponse(
              statusCode: 302,
              headersMap: {
                'location':
                    'https://release-assets.githubusercontent.com/asset/setup.exe?sig=ok',
              },
            );
          }
          return _DownloadStubResponse(
            statusCode: 200,
            chunks: [payload.sublist(0, 40), payload.sublist(40)],
            contentLengthOverride: payload.length,
          );
        }),
        updatesDirectoryProvider: () async => tempDir,
        sha256Calculator: (_) async => _shaA,
        windowsTargetResolver: () => const WindowsInstallTarget(
          installDir: r'D:\MyApp',
          isPortable: true,
        ),
        windowsLauncher: (exe, args) async {
          expect(beforeExitCalled, isTrue);
          launchedExe = exe;
          launchedArgs = args;
        },
        appExiter: () async {
          exitCalled = true;
        },
        platformOverride: UpdatePlatform.windows,
      );

      final apiPayload = jsonEncode({
        'tag_name': 'v1.2.1',
        'name': 'v1.2.1 正式版',
        'draft': false,
        'prerelease': false,
        'html_url': _releasePage,
        'body': '新增应用内一键更新。',
        'assets': [
          {
            'name': 'DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe',
            'size': payload.length,
            'digest': 'sha256:$_shaA',
            'browser_download_url': _winUrl,
          },
        ],
      });

      final service = UpdateService(
        httpClient: SafeHttpClient(
          dnsLookup: (_) async => publicIp,
          httpClientFactory: () => _RoutingStubHttpClient(
            (_) => _DownloadStubResponse(
              statusCode: 200,
              chunks: [utf8.encode(apiPayload)],
            ),
          ),
        ),
        installer: installer,
        currentVersion: '1.2.0',
        preferredAssetSuffixOverride: 'windows-x64-setup.exe',
      );
      addTearDown(service.dispose);

      final check = await service.checkForUpdates(manual: true);
      expect(check.status, UpdateCheckStatus.updateAvailable);
      expect(check.release?.recommendedAssetSize, payload.length);
      expect(check.release?.recommendedAssetSha256, _shaA);

      final ok = await service.startInAppUpdate(
        onBeforeAppExit: () async {
          beforeExitCalled = true;
        },
      );
      expect(ok, isTrue);
      expect(requestedUris.length, 2);
      expect(requestedUris[1].host, 'release-assets.githubusercontent.com');
      expect(beforeExitCalled, isTrue);
      expect(exitCalled, isTrue);
      expect(launchedExe, endsWith('DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe'));
      expect(launchedArgs, contains('/SILENT'));
      expect(launchedArgs, contains('/CLOSEAPPLICATIONS'));
      expect(launchedArgs, contains(r'/DIR=D:\MyApp'));
      expect(launchedArgs, contains('/NOICONS'));
      expect(File('$launchedExe.part').existsSync(), isFalse);
      expect(File(launchedExe!).existsSync(), isTrue);
      expect(service.installState.stage, UpdateInstallStage.installing);
    });

    test('安全拦截：恶意域名重定向、DNS 解析内网 IP、SHA-256 不匹配与伪造文件头均 Fail-Closed 且不留残文件', () async {
      final payload = _fakePeBytes(64);
      final release = UpdateReleaseInfo(
        version: '1.2.1',
        tagName: 'v1.2.1',
        title: 'v1.2.1',
        notes: 'test',
        releasePageUrl: _releasePage,
        recommendedAssetName: 'DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe',
        recommendedAssetUrl: _winUrl,
        recommendedAssetSize: payload.length,
        recommendedAssetSha256: _shaA,
      );

      // 1) 恶意第三方重定向
      final evilRedirectInstaller = UpdateInstaller(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _RoutingStubHttpClient(
          (_) => _DownloadStubResponse(
            statusCode: 302,
            headersMap: {'location': 'https://evil.example.com/setup.exe'},
          ),
        ),
        updatesDirectoryProvider: () async => tempDir,
        sha256Calculator: (_) async => _shaA,
        platformOverride: UpdatePlatform.windows,
      );
      await expectLater(
        evilRedirectInstaller.downloadAndVerify(
          release: release,
          expectedSha256: _shaA,
          cancelToken: UpdateCancelToken(),
        ),
        throwsA(isA<UpdateInstallException>()),
      );

      // 1b) 含 .. 路径穿越的重定向 Location 必须在 resolve 前被拦截
      final traversalRedirectInstaller = UpdateInstaller(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _RoutingStubHttpClient(
          (_) => _DownloadStubResponse(
            statusCode: 302,
            headersMap: {
              'location': 'https://objects.githubusercontent.com/a/../b.exe',
            },
          ),
        ),
        updatesDirectoryProvider: () async => tempDir,
        sha256Calculator: (_) async => _shaA,
        platformOverride: UpdatePlatform.windows,
      );
      await expectLater(
        traversalRedirectInstaller.downloadAndVerify(
          release: release,
          expectedSha256: _shaA,
          cancelToken: UpdateCancelToken(),
        ),
        throwsA(
          predicate<UpdateInstallException>(
            (e) => e.message.contains('穿越'),
          ),
        ),
      );

      // 2) DNS 解析落入局域网 IP
      final lanDnsInstaller = UpdateInstaller(
        dnsLookup: (_) async => lanIp,
        httpClientFactory: () => _RoutingStubHttpClient(
          (_) => _DownloadStubResponse(statusCode: 200, chunks: [payload]),
        ),
        updatesDirectoryProvider: () async => tempDir,
        sha256Calculator: (_) async => _shaA,
        platformOverride: UpdatePlatform.windows,
      );
      await expectLater(
        lanDnsInstaller.downloadAndVerify(
          release: release,
          expectedSha256: _shaA,
          cancelToken: UpdateCancelToken(),
        ),
        throwsA(isA<UpdateInstallException>()),
      );

      // 3) SHA-256 不匹配：自动清理 .part，不落盘最终文件
      final badShaInstaller = UpdateInstaller(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _RoutingStubHttpClient(
          (_) => _DownloadStubResponse(statusCode: 200, chunks: [payload]),
        ),
        updatesDirectoryProvider: () async => tempDir,
        sha256Calculator: (_) async => _shaB,
        platformOverride: UpdatePlatform.windows,
      );
      await expectLater(
        badShaInstaller.downloadAndVerify(
          release: release,
          expectedSha256: _shaA,
          cancelToken: UpdateCancelToken(),
        ),
        throwsA(
          predicate<UpdateInstallException>(
            (e) => e.message.contains('SHA-256'),
          ),
        ),
      );
      expect(tempDir.listSync(), isEmpty);

      // 4) 伪造非 PE 文件头（例如被劫持的 HTML 页面）
      final fakeHtml = utf8.encode('<html>not an exe</html>'.padRight(payload.length));
      final badMagicInstaller = UpdateInstaller(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _RoutingStubHttpClient(
          (_) => _DownloadStubResponse(statusCode: 200, chunks: [fakeHtml]),
        ),
        updatesDirectoryProvider: () async => tempDir,
        sha256Calculator: (_) async => _shaA,
        platformOverride: UpdatePlatform.windows,
      );
      await expectLater(
        badMagicInstaller.downloadAndVerify(
          release: release,
          expectedSha256: _shaA,
          cancelToken: UpdateCancelToken(),
        ),
        throwsA(
          predicate<UpdateInstallException>(
            (e) => e.message.contains('文件头'),
          ),
        ),
      );
      expect(tempDir.listSync(), isEmpty);
    });

    test('TOCTOU 防护：下载后安装前文件被篡改，拉起前复验拦截并删除，绝不执行', () async {
      final payload = _fakePeBytes(48);
      var launchCount = 0;
      var currentSha = _shaA;

      final installer = UpdateInstaller(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _RoutingStubHttpClient(
          (_) => _DownloadStubResponse(statusCode: 200, chunks: [payload]),
        ),
        updatesDirectoryProvider: () async => tempDir,
        sha256Calculator: (_) async => currentSha,
        windowsLauncher: (_, __) async => launchCount += 1,
        appExiter: () async {},
        platformOverride: UpdatePlatform.windows,
      );

      final release = UpdateReleaseInfo(
        version: '1.2.1',
        tagName: 'v1.2.1',
        title: 'v1.2.1',
        notes: 'test',
        releasePageUrl: _releasePage,
        recommendedAssetName: 'DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe',
        recommendedAssetUrl: _winUrl,
        recommendedAssetSize: payload.length,
        recommendedAssetSha256: _shaA,
      );

      final pkg = await installer.downloadAndVerify(
        release: release,
        expectedSha256: _shaA,
        cancelToken: UpdateCancelToken(),
      );
      expect(File(pkg.filePath).existsSync(), isTrue);

      // 模拟安装前落盘文件被篡改
      currentSha = _shaB;
      await expectLater(
        installer.installVerifiedPackage(pkg),
        throwsA(
          predicate<UpdateInstallException>(
            (e) => e.message.contains('复验失败'),
          ),
        ),
      );
      expect(launchCount, 0);
      expect(File(pkg.filePath).existsSync(), isFalse);
    });

    test('缺少 digest 时回退校验 SHA256SUMS.txt；两者皆缺时 Fail-Closed 拒绝执行', () async {
      final payload = _fakePeBytes(32);
      var launchCount = 0;

      final installer = UpdateInstaller(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _RoutingStubHttpClient(
          (_) => _DownloadStubResponse(statusCode: 200, chunks: [payload]),
        ),
        updatesDirectoryProvider: () async => tempDir,
        sha256Calculator: (_) async => _shaA,
        windowsLauncher: (_, __) async => launchCount += 1,
        appExiter: () async {},
        platformOverride: UpdatePlatform.windows,
      );

      final service = UpdateService(
        httpClient: SafeHttpClient(
          dnsLookup: (_) async => publicIp,
          httpClientFactory: () => _RoutingStubHttpClient(
            (_) => _DownloadStubResponse(
              statusCode: 200,
              chunks: [
                utf8.encode(
                  '$_shaA  DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe\n',
                ),
              ],
            ),
          ),
        ),
        installer: installer,
        currentVersion: '1.2.0',
      );
      addTearDown(service.dispose);

      // 1) 无 digest 也无 SHA256SUMS.txt → 必须拒绝
      final noHashRelease = UpdateReleaseInfo(
        version: '1.2.1',
        tagName: 'v1.2.1',
        title: 'v1.2.1',
        notes: 'no hash',
        releasePageUrl: _releasePage,
        recommendedAssetName: 'DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe',
        recommendedAssetUrl: _winUrl,
        recommendedAssetSize: payload.length,
      );
      final denied = await service.startInAppUpdate(release: noHashRelease);
      expect(denied, isFalse);
      expect(service.installState.stage, UpdateInstallStage.failed);
      expect(launchCount, 0);

      // 2) 有官方 SHA256SUMS.txt → 拉取摘要并成功验证安装
      final sumsRelease = UpdateReleaseInfo(
        version: '1.2.1',
        tagName: 'v1.2.1',
        title: 'v1.2.1',
        notes: 'with sums',
        releasePageUrl: _releasePage,
        recommendedAssetName: 'DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe',
        recommendedAssetUrl: _winUrl,
        recommendedAssetSize: payload.length,
        checksumAssetUrl: _sumsUrl,
      );
      final ok = await service.startInAppUpdate(release: sumsRelease);
      expect(ok, isTrue);
      expect(launchCount, 1);
    });

    test('Android 权限引导与恢复安装闭环：未授权进 permissionRequired，授权后复验并调起安装', () async {
      final apkBytes = _fakeApkBytes(64);
      var granted = false;
      var installInvocations = 0;

      final bridge = _FakeAndroidBridge(
        canInstall: () => granted,
        onInstall: (_) {
          installInvocations += 1;
          return granted
              ? UpdateLaunchResult.launched
              : UpdateLaunchResult.permissionRequired;
        },
      );

      final installer = UpdateInstaller(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _RoutingStubHttpClient(
          (_) => _DownloadStubResponse(statusCode: 200, chunks: [apkBytes]),
        ),
        updatesDirectoryProvider: () async => tempDir,
        sha256Calculator: (_) async => _shaB,
        androidBridge: bridge,
        platformOverride: UpdatePlatform.android,
      );

      final service = UpdateService(
        installer: installer,
        currentVersion: '1.2.0',
      );
      addTearDown(service.dispose);

      final release = UpdateReleaseInfo(
        version: '1.2.1',
        tagName: 'v1.2.1',
        title: 'v1.2.1',
        notes: 'Android 测试',
        releasePageUrl: _releasePage,
        recommendedAssetName: 'DingXiaoBaoBox-v1.2.1-android-arm64-v8a.apk',
        recommendedAssetUrl: _apkUrl,
        recommendedAssetSize: apkBytes.length,
        recommendedAssetSha256: _shaB,
      );

      final first = await service.startInAppUpdate(release: release);
      expect(first, isFalse);
      expect(service.installState.stage, UpdateInstallStage.permissionRequired);
      expect(installInvocations, 0);

      // 模拟用户开启「允许安装未知应用」后点击继续安装
      granted = true;
      final second = await service.installReadyUpdate();
      expect(second, isTrue);
      expect(installInvocations, 1);
      expect(service.installState.stage, UpdateInstallStage.installing);
    });

    test('下载中途取消立刻中止并清理 .part，状态回到 idle', () async {
      final streamCtrl = StreamController<List<int>>();
      addTearDown(streamCtrl.close);
      final chunkSent = Completer<void>();

      final installer = UpdateInstaller(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _RoutingStubHttpClient((_) {
          scheduleMicrotask(() {
            streamCtrl.add(_fakePeBytes(16));
            if (!chunkSent.isCompleted) chunkSent.complete();
          });
          return _StreamDownloadStubResponse(
            statusCode: 200,
            stream: streamCtrl.stream,
            contentLengthOverride: 1024 * 1024,
          );
        }),
        updatesDirectoryProvider: () async => tempDir,
        sha256Calculator: (_) async => _shaA,
        platformOverride: UpdatePlatform.windows,
      );

      final service = UpdateService(
        installer: installer,
        currentVersion: '1.2.0',
      );
      addTearDown(service.dispose);

      final release = UpdateReleaseInfo(
        version: '1.2.1',
        tagName: 'v1.2.1',
        title: 'v1.2.1',
        notes: 'cancel test',
        releasePageUrl: _releasePage,
        recommendedAssetName: 'DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe',
        recommendedAssetUrl: _winUrl,
        recommendedAssetSize: 1024 * 1024,
        recommendedAssetSha256: _shaA,
      );

      final future = service.startInAppUpdate(release: release);
      await chunkSent.future;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(service.installState.stage, UpdateInstallStage.downloading);

      service.cancelInAppUpdate();
      final res = await future;
      expect(res, isFalse);
      expect(service.installState.stage, UpdateInstallStage.idle);
      expect(tempDir.listSync(), isEmpty);
    });
  });

  group('UpdateDialog · 应用内更新进度、权限引导与失败回退 UI', () {
    testWidgets('Windows 弹窗展示一键更新并重启按钮，点击后展示下载进度与取消入口', (tester) async {
      final downloadGate = Completer<VerifiedUpdatePackage>();
      var cancelled = false;
      final installer = _FakeDialogInstaller(
        platform: UpdatePlatform.windows,
        onDownload: (release, cancelToken, onProgress, onVerifying) {
          cancelToken.addListener(() {
            cancelled = true;
            if (!downloadGate.isCompleted) {
              downloadGate.completeError(
                UpdateInstallException('已取消更新下载。', cancelled: true),
              );
            }
          });
          onProgress?.call(350, 1000);
          return downloadGate.future;
        },
        onInstall: (_) async => UpdateLaunchResult.launched,
      );

      final settings = AppSettingsController();
      await settings.load();
      addTearDown(settings.dispose);

      final service = UpdateService(
        installer: installer,
        currentVersion: '1.2.0',
      );
      addTearDown(service.dispose);

      const release = UpdateReleaseInfo(
        version: '1.2.1',
        tagName: 'v1.2.1',
        title: 'v1.2.1',
        notes: '应用内更新 UI 测试。',
        releasePageUrl: _releasePage,
        recommendedAssetName: 'DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe',
        recommendedAssetUrl: _winUrl,
        recommendedAssetSize: 1000,
        recommendedAssetSha256: _shaA,
      );

      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: UpdateDialog(
              currentVersion: '1.2.0',
              release: release,
              settingsController: settings,
              updateService: service,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('立即更新并重启'), findsOneWidget);
      expect(find.text('浏览器下载'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('update_in_app_action')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byKey(const ValueKey('update_progress_panel')), findsOneWidget);
      expect(find.text('35%'), findsOneWidget);
      expect(find.byKey(const ValueKey('update_cancel_button')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey('update_cancel_button')));
      await tester.pumpAndSettle();
      expect(cancelled, isTrue);
      expect(find.text('立即更新并重启'), findsOneWidget);
    });

    testWidgets('Android 弹窗在 360px 窄屏无溢出展示权限引导与继续安装按钮', (tester) async {
      var granted = false;
      var openedSettings = false;
      var launched = false;

      final installer = _FakeDialogInstaller(
        platform: UpdatePlatform.android,
        onDownload: (release, cancelToken, onProgress, onVerifying) async {
          onProgress?.call(68, 68);
          onVerifying?.call();
          return VerifiedUpdatePackage(
            version: release.version,
            filePath: '/cache/updates/${release.recommendedAssetName}',
            fileName: release.recommendedAssetName!,
            fileSize: 68,
            sha256: _shaB,
            platform: UpdatePlatform.android,
          );
        },
        onInstall: (_) async {
          if (!granted) return UpdateLaunchResult.permissionRequired;
          launched = true;
          return UpdateLaunchResult.launched;
        },
        onOpenSettings: () async {
          openedSettings = true;
          return true;
        },
      );

      final settings = AppSettingsController();
      await settings.load();
      addTearDown(settings.dispose);

      final service = UpdateService(
        installer: installer,
        currentVersion: '1.2.0',
      );
      addTearDown(service.dispose);

      const release = UpdateReleaseInfo(
        version: '1.2.1',
        tagName: 'v1.2.1',
        title: 'v1.2.1',
        notes: 'Android 权限流测试。',
        releasePageUrl: _releasePage,
        recommendedAssetName: 'DingXiaoBaoBox-v1.2.1-android-arm64-v8a.apk',
        recommendedAssetUrl: _apkUrl,
        recommendedAssetSize: 68,
        recommendedAssetSha256: _shaB,
      );

      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 740);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: UpdateDialog(
              currentVersion: '1.2.0',
              release: release,
              settingsController: settings,
              updateService: service,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('立即下载并安装'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('update_in_app_action')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('update_permission_panel')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await tester.tap(
        find.byKey(const ValueKey('update_open_permission_button')),
      );
      await tester.pump();
      expect(openedSettings, isTrue);

      granted = true;
      await tester.tap(
        find.byKey(const ValueKey('update_resume_install_button')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(launched, isTrue);
      expect(find.byKey(const ValueKey('update_status_panel')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

class _FakeDialogInstaller extends UpdateInstaller {
  _FakeDialogInstaller({
    required UpdatePlatform platform,
    required this.onDownload,
    required this.onInstall,
    this.onOpenSettings,
  }) : super(platformOverride: platform);

  final Future<VerifiedUpdatePackage> Function(
    UpdateReleaseInfo release,
    UpdateCancelToken cancelToken,
    UpdateProgressCallback? onProgress,
    VoidCallback? onVerifying,
  ) onDownload;
  final Future<UpdateLaunchResult> Function(VerifiedUpdatePackage pkg)
      onInstall;
  final Future<bool> Function()? onOpenSettings;

  @override
  Future<VerifiedUpdatePackage> downloadAndVerify({
    required UpdateReleaseInfo release,
    required String expectedSha256,
    required UpdateCancelToken cancelToken,
    UpdateProgressCallback? onProgress,
    VoidCallback? onVerifying,
  }) => onDownload(release, cancelToken, onProgress, onVerifying);

  @override
  Future<UpdateLaunchResult> installVerifiedPackage(
    VerifiedUpdatePackage pkg, {
    Future<void> Function()? onBeforeAppExit,
  }) => onInstall(pkg);

  @override
  Future<bool> openAndroidInstallPermissionSettings() async =>
      (await onOpenSettings?.call()) ?? true;
}

class _FakeAndroidBridge extends AndroidUpdaterBridge {
  _FakeAndroidBridge({
    required this.canInstall,
    required this.onInstall,
  });

  final bool Function() canInstall;
  final UpdateLaunchResult Function(String path) onInstall;

  @override
  Future<bool> canRequestPackageInstalls() async => canInstall();

  @override
  Future<bool> openInstallPermissionSettings() async => true;

  @override
  Future<UpdateLaunchResult> installApk(String filePath) async =>
      onInstall(filePath);
}

class _RoutingStubHttpClient implements HttpClient {
  _RoutingStubHttpClient(this._handler);

  final HttpClientResponse Function(Uri uri) _handler;

  @override
  Duration? connectionTimeout;

  @override
  bool autoUncompress = true;

  @override
  set findProxy(String Function(Uri url)? f) {}

  @override
  set connectionFactory(
    Future<ConnectionTask<Socket>> Function(
      Uri url,
      String? proxyHost,
      int? proxyPort,
    )?
        f,
  ) {}

  @override
  Future<HttpClientRequest> getUrl(Uri url) async =>
      _RoutingStubHttpRequest(url, _handler(url));

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RoutingStubHttpRequest implements HttpClientRequest {
  _RoutingStubHttpRequest(this.uri, this._response);

  @override
  final Uri uri;
  final HttpClientResponse _response;

  @override
  bool followRedirects = true;

  @override
  final HttpHeaders headers = _StubHeaders();

  @override
  Future<HttpClientResponse> close() async => _response;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DownloadStubResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _DownloadStubResponse({
    required this.statusCode,
    List<List<int>> chunks = const [],
    Map<String, String> headersMap = const {},
    int? contentLengthOverride,
  })  : _chunks = chunks,
        _contentLength =
            contentLengthOverride ??
            chunks.fold<int>(0, (sum, c) => sum + c.length),
        headers = _StubHeaders(headersMap);

  @override
  final int statusCode;
  final List<List<int>> _chunks;
  final int _contentLength;

  @override
  final HttpHeaders headers;

  @override
  int get contentLength => _contentLength;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.fromIterable(_chunks).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  Future<E> drain<E>([E? futureValue]) async => futureValue as E;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StreamDownloadStubResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _StreamDownloadStubResponse({
    required this.statusCode,
    required Stream<List<int>> stream,
    required int contentLengthOverride,
  })  : _stream = stream,
        _contentLength = contentLengthOverride;

  @override
  final int statusCode;
  final Stream<List<int>> _stream;
  final int _contentLength;

  @override
  final HttpHeaders headers = _StubHeaders();

  @override
  int get contentLength => _contentLength;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return _stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  Future<E> drain<E>([E? futureValue]) async => futureValue as E;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubHeaders implements HttpHeaders {
  _StubHeaders([Map<String, String> initial = const {}]) {
    initial.forEach((k, v) => _map[k.toLowerCase()] = [v]);
  }

  final Map<String, List<String>> _map = {};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _map[name.toLowerCase()] = [value.toString()];
  }

  @override
  String? value(String name) => _map[name.toLowerCase()]?.firstOrNull;

  @override
  void forEach(void Function(String name, List<String> values) action) {
    _map.forEach(action);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
