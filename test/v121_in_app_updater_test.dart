import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ding_xiaobao_box/core/network/proxy_config.dart';
import 'package:ding_xiaobao_box/core/network/safe_http_client.dart';
import 'package:ding_xiaobao_box/services/settings_service.dart';
import 'package:ding_xiaobao_box/services/update_installer.dart';
import 'package:ding_xiaobao_box/services/update_service.dart';
import 'package:ding_xiaobao_box/ui/theme/app_theme.dart';
import 'package:ding_xiaobao_box/ui/widgets/update_dialog.dart';
import 'package:flutter/foundation.dart' show listEquals;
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
const _apiUrl =
    'https://api.github.com/repos/k13605359-hash/ding-xiaobao-box/releases/latest';

List<int> _fakePeBytes([int extraLen = 64]) => <int>[
  0x4D, 0x5A, 0x90, 0x00, // MZ header
  ...List<int>.filled(extraLen, 0x41),
];

List<int> _fakeApkBytes([int extraLen = 64]) => <int>[
  0x50, 0x4B, 0x03, 0x04, // PK\x03\x04 ZIP/APK header
  ...List<int>.filled(extraLen, 0x42),
];

UpdateReleaseInfo _windowsRelease({
  String version = '1.2.1',
  String? sha256 = _shaA,
  int size = 68,
  String? checksumUrl,
}) {
  final name = 'DingXiaoBaoBox-v$version-windows-x64-setup.exe';
  return UpdateReleaseInfo(
    version: version,
    tagName: 'v$version',
    title: 'v$version',
    notes: 'Codex 回归测试',
    releasePageUrl: _releasePage,
    recommendedAssetName: name,
    recommendedAssetUrl:
        'https://github.com/k13605359-hash/ding-xiaobao-box/releases/download/v$version/$name',
    recommendedAssetSize: size,
    recommendedAssetSha256: sha256,
    checksumAssetUrl: checksumUrl,
  );
}

String _releaseApiJson({
  String version = '1.2.1',
  String? sha256 = _shaA,
  int size = 68,
  bool includeAsset = true,
}) {
  final name = 'DingXiaoBaoBox-v$version-windows-x64-setup.exe';
  return jsonEncode({
    'tag_name': 'v$version',
    'name': 'v$version',
    'draft': false,
    'prerelease': false,
    'html_url': _releasePage,
    'body': 'Codex 回归测试',
    'assets': [
      if (includeAsset)
        {
          'name': name,
          'size': size,
          if (sha256 != null) 'digest': 'sha256:$sha256',
          'browser_download_url':
              'https://github.com/k13605359-hash/ding-xiaobao-box/releases/download/v$version/$name',
        },
    ],
  });
}

void main() {
  final publicIp = [InternetAddress('140.82.121.6')];
  final lanIp = [InternetAddress('192.168.1.25')];

  late NetworkProxySettings previousProxySettings;

  setUp(() {
    previousProxySettings = NetworkProxyRuntime.current;
    NetworkProxyRuntime.apply(
      const NetworkProxySettings(mode: NetworkProxyMode.off),
    );
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    NetworkProxyRuntime.apply(previousProxySettings);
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
      expect(UpdateInstaller.parseGithubAssetDigest('sha256:$_shaA'), _shaA);
      expect(UpdateInstaller.parseGithubAssetDigest('md5:$_shaA'), isNull);
      expect(UpdateInstaller.parseGithubAssetDigest('sha256:1234'), isNull);

      const certutilZh =
          'SHA256 的 C:\\tmp\\setup.exe 哈希:\r\n'
          'a98efeb7 3989aa6a 00ad2010 fb8d784c 75f59aa7 ef2b5c3a d03fdd5a 3e422587\r\n'
          'CertUtil: -hashfile 命令成功完成。\r\n';
      expect(UpdateInstaller.parseCertutilSha256Output(certutilZh), _shaA);
      expect(UpdateInstaller.parseCertutilSha256Output('invalid'), isNull);

      const sums =
          '''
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
        environment: const {'LOCALAPPDATA': r'D:\Users\Test\AppData\Local'},
      );
      expect(
        fallbackArgs,
        contains(r'/DIR=D:\Users\Test\AppData\Local\Programs\DingXiaoBaoBox'),
      );
      expect(fallbackArgs, contains('/NOICONS'));

      final profileFallbackArgs = UpdateInstaller.buildWindowsInstallerArgs(
        const WindowsInstallTarget(installDir: null, isPortable: false),
        environment: const {
          'LOCALAPPDATA': '',
          'USERPROFILE': r'D:\Users\Test',
        },
      );
      expect(
        profileFallbackArgs,
        contains(r'/DIR=D:\Users\Test\AppData\Local\Programs\DingXiaoBaoBox'),
      );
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

    test(
      'Windows 闭环：GitHub 302 跳转官方 CDN → 流式落盘 → 校验通过 → 停播 → 拉起安装器并退出',
      () async {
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
        expect(
          launchedExe,
          endsWith('DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe'),
        );
        expect(launchedArgs, contains('/SILENT'));
        expect(launchedArgs, contains('/CLOSEAPPLICATIONS'));
        expect(launchedArgs, contains(r'/DIR=D:\MyApp'));
        expect(launchedArgs, contains('/NOICONS'));
        expect(File('$launchedExe.part').existsSync(), isFalse);
        expect(File(launchedExe!).existsSync(), isTrue);
        expect(service.installState.stage, UpdateInstallStage.installing);
      },
    );

    test(
      '安全拦截：恶意域名重定向、DNS 解析内网 IP、SHA-256 不匹配与伪造文件头均 Fail-Closed 且不留残文件',
      () async {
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
            predicate<UpdateInstallException>((e) => e.message.contains('穿越')),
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
        final fakeHtml = utf8.encode(
          '<html>not an exe</html>'.padRight(payload.length),
        );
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
            predicate<UpdateInstallException>((e) => e.message.contains('文件头')),
          ),
        );
        expect(tempDir.listSync(), isEmpty);
      },
    );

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
          predicate<UpdateInstallException>((e) => e.message.contains('复验失败')),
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
        httpClientFactory: () => _RoutingStubHttpClient((uri) {
          if (uri.path.endsWith('SHA256SUMS.txt')) {
            return _DownloadStubResponse(
              statusCode: 200,
              chunks: [
                utf8.encode(
                  '$_shaA  DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe\n',
                ),
              ],
            );
          }
          return _DownloadStubResponse(statusCode: 200, chunks: [payload]);
        }),
        updatesDirectoryProvider: () async => tempDir,
        sha256Calculator: (_) async => _shaA,
        windowsLauncher: (_, __) async => launchCount += 1,
        appExiter: () async {},
        platformOverride: UpdatePlatform.windows,
      );

      final service = UpdateService(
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
      expect(service.installState.stage, UpdateInstallStage.readyToInstall);
      expect(service.installState.message, contains('已调起'));
      expect(service.installState.shouldResumeDialogOnCheck, isTrue);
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

      expect(
        find.byKey(const ValueKey('update_progress_panel')),
        findsOneWidget,
      );
      expect(find.text('35%'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('update_cancel_button')),
        findsOneWidget,
      );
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
      // Android 调起安装器后回到 readyToInstall（无无限转圈），保留重新调起安装与重新检查入口。
      expect(find.byKey(const ValueKey('update_ready_panel')), findsOneWidget);
      expect(find.text('重新调起安装'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('update_recheck_button')),
        findsOneWidget,
      );
      expect(find.text('复制下载页链接'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'P1-2 & P2-2 & P2-3 & P2-7 & P2-9：跨版本忙碌提示、只读目录提示、回前台自动续装与 360px 1.5x 大字无溢出',
      (tester) async {
        final gateA = Completer<VerifiedUpdatePackage>();
        var granted = false;
        var autoResumedInstall = false;

        // 1) 正在后台下载 v1.2.1 时，打开 v1.2.2 弹窗显示旧任务提示并可直接取消
        final installerA = _FakeDialogInstaller(
          platform: UpdatePlatform.windows,
          windowsTarget: const WindowsInstallTarget(
            installDir: null,
            isPortable: true,
          ),
          onDownload: (release, cancelToken, onProgress, onVerifying) {
            cancelToken.addListener(() {
              if (!gateA.isCompleted) {
                gateA.completeError(
                  UpdateInstallException('已取消更新下载。', cancelled: true),
                );
              }
            });
            onProgress?.call(100, 1000);
            return gateA.future;
          },
          onInstall: (_) async => UpdateLaunchResult.launched,
        );
        final settings = AppSettingsController();
        await settings.load();
        addTearDown(settings.dispose);
        final winService = UpdateService(
          installer: installerA,
          currentVersion: '1.2.0',
        );
        addTearDown(winService.dispose);

        const relA = UpdateReleaseInfo(
          version: '1.2.1',
          tagName: 'v1.2.1',
          title: 'v1.2.1',
          notes: '版本 A',
          releasePageUrl: _releasePage,
          recommendedAssetName: 'DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe',
          recommendedAssetUrl: _winUrl,
          recommendedAssetSize: 1000,
          recommendedAssetSha256: _shaA,
        );
        const relB = UpdateReleaseInfo(
          version: '1.2.2',
          tagName: 'v1.2.2',
          title: 'v1.2.2',
          notes: '版本 B',
          releasePageUrl: _releasePage,
          recommendedAssetName: 'DingXiaoBaoBox-v1.2.2-windows-x64-setup.exe',
          recommendedAssetUrl:
              'https://github.com/k13605359-hash/ding-xiaobao-box/releases/download/v1.2.2/DingXiaoBaoBox-v1.2.2-windows-x64-setup.exe',
          recommendedAssetSize: 1000,
          recommendedAssetSha256: _shaB,
        );

        unawaited(winService.startInAppUpdate(release: relA));
        await tester.pump();

        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(360, 740);
        tester.platformDispatcher.textScaleFactorTestValue = 1.5;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: UpdateDialog(
                currentVersion: '1.2.0',
                release: relB,
                settingsController: settings,
                updateService: winService,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('update_readonly_dir_hint')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('update_other_version_busy_panel')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        await tester.tap(
          find.byKey(const ValueKey('update_cancel_other_version_button')),
        );
        await tester.pumpAndSettle();
        expect(find.text('立即更新并重启'), findsOneWidget);

        // 2) Android 权限页打开失败给出 SnackBar；切回前台已授权时自动续装
        final androidInstaller = _FakeDialogInstaller(
          platform: UpdatePlatform.android,
          canAndroidInstall: () async => granted,
          onOpenSettings: () async => false,
          onDownload: (release, cancelToken, onProgress, onVerifying) async =>
              VerifiedUpdatePackage(
                version: release.version,
                filePath: '/cache/updates/${release.recommendedAssetName}',
                fileName: release.recommendedAssetName!,
                fileSize: 68,
                sha256: _shaB,
                platform: UpdatePlatform.android,
              ),
          onInstall: (_) async {
            if (!granted) return UpdateLaunchResult.permissionRequired;
            autoResumedInstall = true;
            return UpdateLaunchResult.launched;
          },
        );
        final andService = UpdateService(
          installer: androidInstaller,
          currentVersion: '1.2.0',
        );
        addTearDown(andService.dispose);
        const andRel = UpdateReleaseInfo(
          version: '1.2.1',
          tagName: 'v1.2.1',
          title: 'v1.2.1',
          notes: 'Android 回前台续装测试。',
          releasePageUrl: _releasePage,
          recommendedAssetName: 'DingXiaoBaoBox-v1.2.1-android-arm64-v8a.apk',
          recommendedAssetUrl: _apkUrl,
          recommendedAssetSize: 68,
          recommendedAssetSha256: _shaB,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: UpdateDialog(
                currentVersion: '1.2.0',
                release: andRel,
                settingsController: settings,
                updateService: andService,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('update_in_app_action')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('update_permission_panel')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey('update_open_permission_button')),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('无法直接打开系统权限页'), findsOneWidget);

        granted = true;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(autoResumedInstall, isTrue);
        expect(
          find.byKey(const ValueKey('update_ready_panel')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('R1 审计 P1/P2 专项回归 · 串行取消重下、新版本中断、206 拒绝、DNS/SHA256SUMS 取消与边界', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('dxb_r1_reg_');
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('P1-1：取消后立刻重新下载严格串行等待旧任务清理，校验期取消立即通知取消令牌且不损坏新包', () async {
      final payload = _fakePeBytes(64);
      final verifyStarted = Completer<void>();
      final verifyRelease = Completer<void>();
      var cancelCallbackFired = false;
      var verifyCallCount = 0;
      var launchCount = 0;

      final installer = UpdateInstaller(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _RoutingStubHttpClient(
          (_) => _DownloadStubResponse(
            statusCode: 200,
            chunks: [payload],
            contentLengthOverride: payload.length,
          ),
        ),
        updatesDirectoryProvider: () async => tempDir,
        cancellableSha256Calculator: (path, cancelToken) async {
          verifyCallCount += 1;
          if (verifyCallCount == 1) {
            cancelToken?.addListener(() {
              cancelCallbackFired = true;
            });
            if (!verifyStarted.isCompleted) verifyStarted.complete();
            await verifyRelease.future;
            return _shaA;
          }
          return _shaA;
        },
        windowsLauncher: (_, __) async => launchCount += 1,
        appExiter: () async {},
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
        notes: 'serial cancel',
        releasePageUrl: _releasePage,
        recommendedAssetName: 'DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe',
        recommendedAssetUrl: _winUrl,
        recommendedAssetSize: payload.length,
        recommendedAssetSha256: _shaA,
      );

      final first = service.startInAppUpdate(release: release);
      await verifyStarted.future;
      expect(service.installState.stage, UpdateInstallStage.verifying);

      service.cancelInAppUpdate();
      expect(cancelCallbackFired, isTrue);
      expect(service.installState.stage, UpdateInstallStage.idle);

      // 立刻重下：新任务应等待旧任务收尾后再继续，避免共用 .part 被旧任务误删
      final second = service.startInAppUpdate(release: release);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(verifyCallCount, 1);

      verifyRelease.complete();
      expect(await first, isFalse);
      expect(await second, isTrue);
      expect(verifyCallCount, greaterThanOrEqualTo(2));
      expect(launchCount, 1);
    });

    test('P1-2：下载旧版本 A 期间 checkForUpdates 发现新版 B，A 完成后不自动安装且复位', () async {
      final payload = _fakePeBytes(48);
      final holdDownload = Completer<void>();
      var launchCount = 0;

      final apiB = jsonEncode({
        'tag_name': 'v1.2.2',
        'name': 'v1.2.2',
        'draft': false,
        'prerelease': false,
        'html_url': _releasePage,
        'body': '更新版本 B',
        'assets': [
          {
            'name': 'DingXiaoBaoBox-v1.2.2-windows-x64-setup.exe',
            'size': payload.length,
            'digest': 'sha256:$_shaB',
            'browser_download_url':
                'https://github.com/k13605359-hash/ding-xiaobao-box/releases/download/v1.2.2/DingXiaoBaoBox-v1.2.2-windows-x64-setup.exe',
          },
        ],
      });

      final installer = UpdateInstaller(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _RoutingStubHttpClient(
          (_) => _DownloadStubResponse(statusCode: 200, chunks: [payload]),
        ),
        updatesDirectoryProvider: () async => tempDir,
        cancellableSha256Calculator: (_, __) async {
          await holdDownload.future;
          return _shaA;
        },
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
              chunks: [utf8.encode(apiB)],
            ),
          ),
        ),
        installer: installer,
        currentVersion: '1.2.0',
        preferredAssetSuffixOverride: 'windows-x64-setup.exe',
      );
      addTearDown(service.dispose);

      final relA = UpdateReleaseInfo(
        version: '1.2.1',
        tagName: 'v1.2.1',
        title: 'v1.2.1',
        notes: 'A',
        releasePageUrl: _releasePage,
        recommendedAssetName: 'DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe',
        recommendedAssetUrl: _winUrl,
        recommendedAssetSize: payload.length,
        recommendedAssetSha256: _shaA,
      );

      final dlA = service.startInAppUpdate(release: relA);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final checkB = await service.checkForUpdates(manual: true);
      expect(checkB.release?.version, '1.2.2');

      holdDownload.complete();
      expect(await dlA, isFalse);
      expect(launchCount, 0);
      expect(service.installState.stage, UpdateInstallStage.idle);

      // P1-3：failed 态不应短路手动检查更新，允许再次请求接口并可 resetInstallState
      final failedService = UpdateService(
        installer: installer,
        currentVersion: '1.2.0',
        preferredAssetSuffixOverride: 'windows-x64-setup.exe',
      );
      addTearDown(failedService.dispose);
      final failedRelease = UpdateReleaseInfo(
        version: '1.2.1',
        tagName: 'v1.2.1',
        title: 'v1.2.1',
        notes: 'missing hash',
        releasePageUrl: _releasePage,
        recommendedAssetName: 'DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe',
        recommendedAssetUrl: _winUrl,
      );
      expect(
        await failedService.startInAppUpdate(release: failedRelease),
        isFalse,
      );
      expect(failedService.installState.stage, UpdateInstallStage.failed);
      expect(failedService.installState.shouldResumeDialogOnCheck, isFalse);
      failedService.resetInstallState();
      expect(failedService.installState.stage, UpdateInstallStage.idle);
    });

    test(
      'P2-1 / P2-11 / P2-12：安装包拒绝 206、拒绝超限分块流、拒绝 >5 跳重定向、安装包 DNS 挂起取消及校验清单恶意跳转拦截',
      () async {
        final payload = _fakePeBytes(64);
        final release = UpdateReleaseInfo(
          version: '1.2.1',
          tagName: 'v1.2.1',
          title: 'v1.2.1',
          notes: 'edge',
          releasePageUrl: _releasePage,
          recommendedAssetName: 'DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe',
          recommendedAssetUrl: _winUrl,
          recommendedAssetSize: payload.length,
          recommendedAssetSha256: _shaA,
        );

        // 1) 拒绝 HTTP 206 Partial Content
        final status206Installer = UpdateInstaller(
          dnsLookup: (_) async => publicIp,
          httpClientFactory: () => _RoutingStubHttpClient(
            (_) => _DownloadStubResponse(statusCode: 206, chunks: [payload]),
          ),
          updatesDirectoryProvider: () async => tempDir,
          sha256Calculator: (_) async => _shaA,
          platformOverride: UpdatePlatform.windows,
        );
        await expectLater(
          status206Installer.downloadAndVerify(
            release: release,
            expectedSha256: _shaA,
            cancelToken: UpdateCancelToken(),
          ),
          throwsA(
            predicate<UpdateInstallException>(
              (e) => e.message.contains('HTTP 206'),
            ),
          ),
        );

        // 2) 无 Content-Length 的分块流超出 expectedSize 时中止并删除 .part
        final oversizedInstaller = UpdateInstaller(
          dnsLookup: (_) async => publicIp,
          httpClientFactory: () => _RoutingStubHttpClient(
            (_) => _DownloadStubResponse(
              statusCode: 200,
              chunks: [
                payload,
                const [1, 2, 3],
              ],
              contentLengthOverride: -1,
            ),
          ),
          updatesDirectoryProvider: () async => tempDir,
          sha256Calculator: (_) async => _shaA,
          platformOverride: UpdatePlatform.windows,
        );
        await expectLater(
          oversizedInstaller.downloadAndVerify(
            release: release,
            expectedSha256: _shaA,
            cancelToken: UpdateCancelToken(),
          ),
          throwsA(isA<UpdateInstallException>()),
        );
        expect(tempDir.listSync(), isEmpty);

        // 3) 超过 5 次重定向被拒
        final loopRedirectInstaller = UpdateInstaller(
          dnsLookup: (_) async => publicIp,
          httpClientFactory: () => _RoutingStubHttpClient(
            (_) => _DownloadStubResponse(
              statusCode: 302,
              headersMap: {
                'location':
                    'https://release-assets.githubusercontent.com/hop?n=1',
              },
            ),
          ),
          updatesDirectoryProvider: () async => tempDir,
          sha256Calculator: (_) async => _shaA,
          platformOverride: UpdatePlatform.windows,
        );
        await expectLater(
          loopRedirectInstaller.downloadAndVerify(
            release: release,
            expectedSha256: _shaA,
            cancelToken: UpdateCancelToken(),
          ),
          throwsA(
            predicate<UpdateInstallException>(
              (e) => e.message.contains('重定向次数'),
            ),
          ),
        );

        // 4) DNS 查询挂起期间取消立刻退出（不傻等 20s 超时）
        final neverDns = Completer<List<InternetAddress>>();
        final dnsCancelInstaller = UpdateInstaller(
          dnsLookup: (_) => neverDns.future,
          updatesDirectoryProvider: () async => tempDir,
          sha256Calculator: (_) async => _shaA,
          platformOverride: UpdatePlatform.windows,
        );
        final dnsToken = UpdateCancelToken();
        final dnsFuture = dnsCancelInstaller.downloadAndVerify(
          release: release,
          expectedSha256: _shaA,
          cancelToken: dnsToken,
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        dnsToken.cancel();
        await expectLater(
          dnsFuture,
          throwsA(predicate<UpdateInstallException>((e) => e.cancelled)),
        );

        // 5) SHA256SUMS.txt 走同一套逐跳白名单，恶意跳转直接被拦
        final evilSumsInstaller = UpdateInstaller(
          dnsLookup: (_) async => publicIp,
          httpClientFactory: () => _RoutingStubHttpClient(
            (_) => _DownloadStubResponse(
              statusCode: 302,
              headersMap: {
                'location': 'https://evil.example.com/SHA256SUMS.txt',
              },
            ),
          ),
          updatesDirectoryProvider: () async => tempDir,
          sha256Calculator: (_) async => _shaA,
          platformOverride: UpdatePlatform.windows,
        );
        await expectLater(
          evilSumsInstaller.downloadTrustedText(
            _sumsUrl,
            cancelToken: UpdateCancelToken(),
          ),
          throwsA(isA<UpdateInstallException>()),
        );
      },
    );

    test(
      'R2-B-1：downloadTrustedText 在 DNS 挂起或请求响应头挂起期间触发 cancel 立即抛出 cancelled=true 的 UpdateInstallException',
      () async {
        // 场景 A：DNS 解析挂起期间取消
        final neverDns = Completer<List<InternetAddress>>();
        final dnsCancelInstaller = UpdateInstaller(
          dnsLookup: (_) => neverDns.future,
          updatesDirectoryProvider: () async => tempDir,
          platformOverride: UpdatePlatform.windows,
        );
        final dnsToken = UpdateCancelToken();
        final dnsWatch = Stopwatch()..start();
        final dnsFuture = dnsCancelInstaller.downloadTrustedText(
          _sumsUrl,
          cancelToken: dnsToken,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        dnsToken.cancel();
        await expectLater(
          dnsFuture,
          throwsA(
            predicate<UpdateInstallException>(
              (e) => e.cancelled,
              'cancelled == true',
            ),
          ),
        );
        expect(dnsWatch.elapsedMilliseconds, lessThan(2000));

        // 场景 B：请求已发出但响应头挂起期间取消（强制关闭底层 HttpClient 立即中止）
        final hangingClient = _HangingHeaderHttpClient();
        final headerCancelInstaller = UpdateInstaller(
          dnsLookup: (_) async => publicIp,
          httpClientFactory: () => hangingClient,
          updatesDirectoryProvider: () async => tempDir,
          platformOverride: UpdatePlatform.windows,
        );
        final headerToken = UpdateCancelToken();
        final headerWatch = Stopwatch()..start();
        final headerFuture = headerCancelInstaller.downloadTrustedText(
          _sumsUrl,
          cancelToken: headerToken,
          timeout: const Duration(seconds: 30),
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        headerToken.cancel();
        await expectLater(
          headerFuture,
          throwsA(
            predicate<UpdateInstallException>(
              (e) => e.cancelled,
              'cancelled == true',
            ),
          ),
        );
        expect(headerWatch.elapsedMilliseconds, lessThan(2000));
        expect(hangingClient.forceClosed, isTrue);
      },
    );

    test(
      'R2-B-2：downloadTrustedText 收到 HTTP 206 Partial Content 时拒绝并抛出 UpdateInstallException',
      () async {
        final text206Installer = UpdateInstaller(
          dnsLookup: (_) async => publicIp,
          httpClientFactory: () => _RoutingStubHttpClient(
            (_) => _DownloadStubResponse(
              statusCode: 206,
              chunks: [utf8.encode('partial checksum line')],
            ),
          ),
          updatesDirectoryProvider: () async => tempDir,
          platformOverride: UpdatePlatform.windows,
        );
        await expectLater(
          text206Installer.downloadTrustedText(
            _sumsUrl,
            cancelToken: UpdateCancelToken(),
          ),
          throwsA(
            predicate<UpdateInstallException>(
              (e) => e.message.contains('HTTP 206'),
            ),
          ),
        );
      },
    );

    test(
      'R2-B-3：downloadTrustedText 响应体超过 64 KB（maxChecksumsTextBytes）时中止并抛出 UpdateInstallException',
      () async {
        const limit = UpdateInstaller.maxChecksumsTextBytes;
        expect(limit, 64 * 1024);

        // 声明 Content-Length 超过 64 KB -> 响应头阶段直接拒绝
        final headerTooLarge = UpdateInstaller(
          dnsLookup: (_) async => publicIp,
          httpClientFactory: () => _RoutingStubHttpClient(
            (_) => _DownloadStubResponse(
              statusCode: 200,
              chunks: [List<int>.filled(128, 0x41)],
              contentLengthOverride: limit + 1,
            ),
          ),
          updatesDirectoryProvider: () async => tempDir,
          platformOverride: UpdatePlatform.windows,
        );
        await expectLater(
          headerTooLarge.downloadTrustedText(
            _sumsUrl,
            cancelToken: UpdateCancelToken(),
          ),
          throwsA(
            predicate<UpdateInstallException>(
              (e) => e.message.contains('超过体积安全上限'),
            ),
          ),
        );

        // 无 Content-Length 分块流累计超过 64 KB -> 读取流中途截停
        final streamTooLarge = UpdateInstaller(
          dnsLookup: (_) async => publicIp,
          httpClientFactory: () => _RoutingStubHttpClient(
            (_) => _DownloadStubResponse(
              statusCode: 200,
              chunks: [
                List<int>.filled(limit, 0x41),
                List<int>.filled(2048, 0x42),
              ],
              contentLengthOverride: -1,
            ),
          ),
          updatesDirectoryProvider: () async => tempDir,
          platformOverride: UpdatePlatform.windows,
        );
        await expectLater(
          streamTooLarge.downloadTrustedText(
            _sumsUrl,
            cancelToken: UpdateCancelToken(),
          ),
          throwsA(
            predicate<UpdateInstallException>(
              (e) => e.message.contains('超过体积安全上限'),
            ),
          ),
        );
      },
    );

    test(
      'R2-B-4：downloadTrustedText 当 DNS 解析到 127.0.0.1 / 192.168.1.1 内网或回环地址时拒绝并抛出 UpdateInstallException',
      () async {
        for (final badIp in ['127.0.0.1', '192.168.1.1']) {
          var httpClientCreated = false;
          final lanDnsInstaller = UpdateInstaller(
            dnsLookup: (_) async => [InternetAddress(badIp)],
            httpClientFactory: () {
              httpClientCreated = true;
              return _RoutingStubHttpClient(
                (_) => _DownloadStubResponse(
                  statusCode: 200,
                  chunks: [utf8.encode('should never be fetched')],
                ),
              );
            },
            updatesDirectoryProvider: () async => tempDir,
            platformOverride: UpdatePlatform.windows,
          );
          await expectLater(
            lanDnsInstaller.downloadTrustedText(
              _sumsUrl,
              cancelToken: UpdateCancelToken(),
            ),
            throwsA(
              predicate<UpdateInstallException>(
                (e) => e.message.contains('非公网地址') && e.message.contains('拦截'),
              ),
            ),
            reason: 'DNS 指向 $badIp 必须拒绝',
          );
          expect(httpClientCreated, isFalse, reason: '内网地址不得发起 HTTP 连接');
        }
      },
    );

    test(
      'R2-B-5：Windows installVerifiedPackage 在 onBeforeAppExit 期间安装包被外部篡改时复验拦截、删除文件、抛出含复验失败的异常且零次拉起安装器',
      () async {
        final payload = _fakePeBytes(96);
        const fileName = 'DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe';
        final packageFile = File(
          '${tempDir.path}${Platform.pathSeparator}$fileName',
        );
        await packageFile.writeAsBytes(payload, flush: true);

        var launchCount = 0;
        var exitCount = 0;
        var beforeExitCalled = false;
        var verifyAfterExitCount = 0;
        final installer = UpdateInstaller(
          dnsLookup: (_) async => publicIp,
          updatesDirectoryProvider: () async => tempDir,
          // 跨平台读取真实磁盘字节判别是否被篡改（兼容 Linux CI 无 Windows certutil.exe 环境）。
          sha256Calculator: (path) async {
            if (beforeExitCalled) {
              verifyAfterExitCount += 1;
            }
            final currentBytes = await File(path).readAsBytes();
            return listEquals(currentBytes, payload) ? _shaA : _shaB;
          },
          windowsTargetResolver: () => const WindowsInstallTarget(
            installDir: r'D:\MyApp',
            isPortable: true,
          ),
          windowsLauncher: (_, __) async => launchCount += 1,
          appExiter: () async => exitCount += 1,
          platformOverride: UpdatePlatform.windows,
        );
        final expectedSha = await installer.computeFileSha256(packageFile.path);
        expect(expectedSha, _shaA);

        final pkg = VerifiedUpdatePackage(
          version: '1.2.1',
          filePath: packageFile.path,
          fileName: fileName,
          fileSize: payload.length,
          sha256: expectedSha!,
          platform: UpdatePlatform.windows,
        );

        await expectLater(
          installer.installVerifiedPackage(
            pkg,
            onBeforeAppExit: () async {
              beforeExitCalled = true;
              // 外部篡改：保持文件长度不变且保留 MZ 魔数，确保只能由 SHA-256 复验捕获。
              final tampered = List<int>.of(payload);
              tampered[4] = tampered[4] ^ 0x5A;
              await packageFile.writeAsBytes(tampered, flush: true);
            },
          ),
          throwsA(
            predicate<UpdateInstallException>(
              (e) => e.message.contains('复验失败') && !e.cancelled,
            ),
          ),
        );
        expect(beforeExitCalled, isTrue);
        expect(verifyAfterExitCount, 1, reason: '停播回调完成后必须再次复验磁盘安装包');
        expect(launchCount, 0, reason: '_windowsLauncher 绝不被调用');
        expect(exitCount, 0, reason: '被篡改时不得退出应用进入安装流程');
        expect(packageFile.existsSync(), isFalse, reason: '被篡改安装包已自动删除');
        expect(tempDir.listSync(), isEmpty);
      },
    );

    test('R2-A：downloadTrustedText 确定性记录剩余响应头预算，不依赖真实时钟区间', () async {
      var fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      final hangingClient = _HangingHeaderHttpClient(
        onGetUrl: () {
          // 模拟 getUrl（连接建立等）消耗了 1200ms 总预算中的 900ms。
          fakeNow = fakeNow.add(const Duration(milliseconds: 900));
        },
      );
      final installer = UpdateInstaller(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => hangingClient,
        updatesDirectoryProvider: () async => tempDir,
        clock: () => fakeNow,
        platformOverride: UpdatePlatform.windows,
      );
      final token = UpdateCancelToken();
      final pending = installer.downloadTrustedText(
        _sumsUrl,
        cancelToken: token,
        timeout: const Duration(milliseconds: 1200),
      );
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(
        hangingClient.closeTimeoutBudgets,
        [const Duration(milliseconds: 300)],
        reason: '测试 Future 直接记录 request.close().timeout 收到的剩余预算',
      );
      token.cancel();
      await expectLater(
        pending,
        throwsA(predicate<UpdateInstallException>((e) => e.cancelled)),
      );
    });

    test('P2-6 & P2-10：兼容 unins001.exe 安装版探测，且 SystemRoot 为空串时正确回退', () async {
      final uninsFile = File(
        '${tempDir.path}${Platform.pathSeparator}unins001.exe',
      );
      uninsFile.writeAsBytesSync(const [0x4D, 0x5A]);
      final fakeExe = File('${tempDir.path}${Platform.pathSeparator}app.exe');
      fakeExe.writeAsBytesSync(const [0x4D, 0x5A]);

      final detected = UpdateInstaller.detectWindowsInstallTarget(
        executablePath: fakeExe.path,
      );
      expect(detected.isPortable, isFalse);
      expect(detected.fallbackToUserDir, isFalse);

      expect(
        UpdateInstaller.resolveWindowsSystemRoot(const {
          'SystemRoot': '   ',
          'WINDIR': r'D:\WinOS',
        }),
        r'D:\WinOS',
      );
      expect(
        UpdateInstaller.resolveWindowsSystemRoot(const {
          'SystemRoot': '',
          'WINDIR': '',
        }),
        r'C:\Windows',
      );
    });
  });

  group('Codex P1-01 / P1-02 · 更新目标失效与磁盘写入回归', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('dxb_codex_p12_');
    });

    tearDown(() async {
      if (tempDir.existsSync()) await tempDir.delete(recursive: true);
    });

    test('P1-01：同版本同文件名但官方摘要变化时，旧包立即失效且不能再次安装', () async {
      var launchCount = 0;
      final installer = _FakeDialogInstaller(
        platform: UpdatePlatform.windows,
        onDownload: (release, cancelToken, onProgress, onVerifying) async =>
            VerifiedUpdatePackage(
              version: release.version,
              filePath:
                  '${tempDir.path}${Platform.pathSeparator}${release.recommendedAssetName}',
              fileName: release.recommendedAssetName!,
              fileSize: 68,
              sha256: release.recommendedAssetSha256!,
              platform: UpdatePlatform.windows,
            ),
        onInstall: (_) async {
          launchCount += 1;
          return UpdateLaunchResult.launched;
        },
      );
      final service = UpdateService(
        httpClient: SafeHttpClient(
          dnsLookup: (_) async => publicIp,
          httpClientFactory: () => _RoutingStubHttpClient(
            (_) => _DownloadStubResponse(
              statusCode: 200,
              chunks: [utf8.encode(_releaseApiJson(sha256: _shaB))],
            ),
          ),
        ),
        installer: installer,
        currentVersion: '1.2.0',
        preferredAssetSuffixOverride: 'windows-x64-setup.exe',
      );
      addTearDown(service.dispose);

      expect(
        await service.startInAppUpdate(release: _windowsRelease()),
        isTrue,
      );
      expect(launchCount, 1);
      final recheck = await service.checkForUpdates(manual: true);
      expect(recheck.release?.recommendedAssetSha256, _shaB);
      expect(service.installState.stage, UpdateInstallStage.idle);
      expect(await service.installReadyUpdate(), isFalse);
      expect(launchCount, 1, reason: '摘要变化后旧包绝不再次拉起');
    });

    test('P1-01：下载期间官方撤回版本时，校验完成后仍拒绝安装并归位 idle', () async {
      final started = Completer<void>();
      final releaseDownload = Completer<void>();
      var downloadCount = 0;
      var launchCount = 0;
      final installer = _FakeDialogInstaller(
        platform: UpdatePlatform.windows,
        onDownload: (release, cancelToken, onProgress, onVerifying) async {
          downloadCount += 1;
          if (!started.isCompleted) started.complete();
          await releaseDownload.future;
          return VerifiedUpdatePackage(
            version: release.version,
            filePath:
                '${tempDir.path}${Platform.pathSeparator}${release.recommendedAssetName}',
            fileName: release.recommendedAssetName!,
            fileSize: 68,
            sha256: _shaA,
            platform: UpdatePlatform.windows,
          );
        },
        onInstall: (_) async {
          launchCount += 1;
          return UpdateLaunchResult.launched;
        },
      );
      final service = UpdateService(
        httpClient: SafeHttpClient(
          dnsLookup: (_) async => publicIp,
          httpClientFactory: () => _RoutingStubHttpClient(
            (_) => _DownloadStubResponse(
              statusCode: 200,
              chunks: [
                utf8.encode(
                  _releaseApiJson(version: '1.2.0', includeAsset: false),
                ),
              ],
            ),
          ),
        ),
        installer: installer,
        currentVersion: '1.2.0',
        preferredAssetSuffixOverride: 'windows-x64-setup.exe',
      );
      addTearDown(service.dispose);

      final pending = service.startInAppUpdate(release: _windowsRelease());
      await started.future;
      final withdrawn = await service.checkForUpdates(manual: true);
      expect(withdrawn.status, UpdateCheckStatus.upToDate);
      expect(service.availableUpdate, isNull);
      releaseDownload.complete();
      expect(await pending, isFalse);
      expect(service.installState.stage, UpdateInstallStage.idle);
      expect(launchCount, 0);
      // 权威重查确认撤回后，再次传入旧 release 必须入口秒拒、不再浪费带宽重下。
      expect(
        await service.startInAppUpdate(release: _windowsRelease()),
        isFalse,
      );
      expect(downloadCount, 1);
      expect(launchCount, 0);
    });

    test('P1-02：RandomAccessFile 写入失败统一转成磁盘异常、关闭句柄且不留残包', () async {
      final payload = _fakePeBytes();
      final raf = _FakeRandomAccessFile(
        onWrite: (_) async =>
            throw const FileSystemException('simulated disk full'),
      );
      final installer = UpdateInstaller(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _RoutingStubHttpClient(
          (_) => _DownloadStubResponse(statusCode: 200, chunks: [payload]),
        ),
        updatesDirectoryProvider: () async => tempDir,
        partFileOpener: (_) async => raf,
        sha256Calculator: (_) async => _shaA,
        platformOverride: UpdatePlatform.windows,
      );
      await expectLater(
        installer.downloadAndVerify(
          release: _windowsRelease(size: payload.length),
          expectedSha256: _shaA,
          cancelToken: UpdateCancelToken(),
        ),
        throwsA(
          predicate<UpdateInstallException>(
            (e) => e.message == '写入安装包失败，请检查磁盘空间。',
          ),
        ),
      );
      expect(raf.closeCount, 1);
      expect(tempDir.listSync(), isEmpty);
    });

    test('P1-02：写入期间流真实暂停，取消等待当前写块结束后才关闭 RAF', () async {
      final payload = _fakePeBytes();
      final writeStarted = Completer<void>();
      final releaseWrite = Completer<void>();
      final paused = Completer<void>();
      final raf = _FakeRandomAccessFile(
        onWrite: (_) async {
          if (!writeStarted.isCompleted) writeStarted.complete();
          await releaseWrite.future;
        },
      );
      late StreamController<List<int>> streamCtrl;
      streamCtrl = StreamController<List<int>>(
        onListen: () {
          scheduleMicrotask(() => streamCtrl.add(payload));
        },
        onPause: () {
          if (!paused.isCompleted) paused.complete();
        },
      );
      addTearDown(() async {
        if (!releaseWrite.isCompleted) releaseWrite.complete();
        await streamCtrl.close();
      });
      final token = UpdateCancelToken();
      final installer = UpdateInstaller(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _RoutingStubHttpClient(
          (_) => _StreamDownloadStubResponse(
            statusCode: 200,
            stream: streamCtrl.stream,
            contentLengthOverride: payload.length,
          ),
        ),
        updatesDirectoryProvider: () async => tempDir,
        partFileOpener: (_) async => raf,
        sha256Calculator: (_) async => _shaA,
        platformOverride: UpdatePlatform.windows,
      );

      final pending = installer.downloadAndVerify(
        release: _windowsRelease(size: payload.length),
        expectedSha256: _shaA,
        cancelToken: token,
      );
      await writeStarted.future;
      await paused.future;
      token.cancel();
      await Future<void>.delayed(Duration.zero);
      expect(raf.closeCount, 0, reason: '当前 writeFrom 未完成前不得 close');
      releaseWrite.complete();
      await expectLater(
        pending,
        throwsA(predicate<UpdateInstallException>((e) => e.cancelled)),
      );
      expect(raf.closeCount, 1);
      expect(tempDir.listSync(), isEmpty);
    });
  });

  group('Codex P1-03 / P1-04 / P2-01 / P2-02 · 原生取消与 Windows 安装收口', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('dxb_codex_native_');
    });

    tearDown(() async {
      if (tempDir.existsSync()) await tempDir.delete(recursive: true);
    });

    test('P1-03：Android SHA-256 取消立即返回并通知原生任务，超时同样取消', () async {
      final cancelBridge = _FakeHashAndroidBridge();
      final cancelInstaller = UpdateInstaller(
        androidBridge: cancelBridge,
        platformOverride: UpdatePlatform.android,
      );
      final token = UpdateCancelToken();
      final pending = cancelInstaller.computeFileSha256(
        '/cache/updates/test.apk.part',
        cancelToken: token,
      );
      await cancelBridge.started.future;
      token.cancel();
      await expectLater(
        pending,
        throwsA(predicate<UpdateInstallException>((e) => e.cancelled)),
      );
      expect(cancelBridge.cancelCount, 1);
      expect(cancelBridge.cancelledTaskId, cancelBridge.taskId);
      cancelBridge.complete(_shaA);

      final timeoutBridge = _FakeHashAndroidBridge();
      final timeoutInstaller = UpdateInstaller(
        androidBridge: timeoutBridge,
        sha256TimeoutOverride: const Duration(milliseconds: 20),
        platformOverride: UpdatePlatform.android,
      );
      expect(
        await timeoutInstaller.computeFileSha256(
          '/cache/updates/test.apk.part',
          cancelToken: UpdateCancelToken(),
        ),
        isNull,
      );
      expect(timeoutBridge.cancelCount, 1);
      expect(timeoutBridge.cancelledTaskId, timeoutBridge.taskId);
      timeoutBridge.complete(_shaA);
    });

    test('P1-04：目录探测先于最终复验，启动器使用同一 canonicalPath', () async {
      final payload = _fakePeBytes();
      const fileName = 'DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe';
      final rawPath =
          '${tempDir.path}${Platform.pathSeparator}.${Platform.pathSeparator}$fileName';
      await File(rawPath).writeAsBytes(payload, flush: true);
      final canonicalPath = File(rawPath).resolveSymbolicLinksSync();
      final events = <String>[];
      String? launchedPath;
      final installer = UpdateInstaller(
        updatesDirectoryProvider: () async => tempDir,
        sha256Calculator: (_) async {
          events.add('hash');
          return _shaA;
        },
        windowsTargetResolver: () {
          events.add('resolve');
          return const WindowsInstallTarget(
            installDir: r'D:\MyApp',
            isPortable: false,
          );
        },
        windowsLauncher: (path, args) async {
          events.add('launch');
          launchedPath = path;
        },
        appExiter: () async {},
        platformOverride: UpdatePlatform.windows,
      );
      final pkg = VerifiedUpdatePackage(
        version: '1.2.1',
        filePath: rawPath,
        fileName: fileName,
        fileSize: payload.length,
        sha256: _shaA,
        platform: UpdatePlatform.windows,
      );
      expect(
        await installer.installVerifiedPackage(
          pkg,
          beforeLaunchCheck: () {
            events.add('check');
            return true;
          },
        ),
        UpdateLaunchResult.launched,
      );
      expect(events, ['resolve', 'hash', 'check', 'launch']);
      expect(launchedPath, canonicalPath);
    });

    test('P1-04：最终复验后目标失效时删除规范路径文件且零次拉起', () async {
      final payload = _fakePeBytes();
      const fileName = 'DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe';
      final file = File('${tempDir.path}${Platform.pathSeparator}$fileName');
      await file.writeAsBytes(payload, flush: true);
      var launchCount = 0;
      final installer = UpdateInstaller(
        updatesDirectoryProvider: () async => tempDir,
        sha256Calculator: (_) async => _shaA,
        windowsLauncher: (_, __) async => launchCount += 1,
        appExiter: () async {},
        platformOverride: UpdatePlatform.windows,
      );
      await expectLater(
        installer.installVerifiedPackage(
          VerifiedUpdatePackage(
            version: '1.2.1',
            filePath: file.path,
            fileName: fileName,
            fileSize: payload.length,
            sha256: _shaA,
            platform: UpdatePlatform.windows,
          ),
          beforeLaunchCheck: () => false,
        ),
        throwsA(predicate<UpdateInstallException>((e) => e.staleTarget)),
      );
      expect(launchCount, 0);
      expect(file.existsSync(), isFalse);
    });

    test(
      'P1-04：Windows 真 certutil.exe 可在 FileLock.shared 下完成最终复验',
      () async {
        final payload = _fakePeBytes(128);
        const fileName = 'DingXiaoBaoBox-v1.2.1-windows-x64-setup.exe';
        final file = File('${tempDir.path}${Platform.pathSeparator}$fileName');
        await file.writeAsBytes(payload, flush: true);
        var launchCount = 0;
        final installer = UpdateInstaller(
          updatesDirectoryProvider: () async => tempDir,
          windowsLauncher: (_, __) async => launchCount += 1,
          appExiter: () async {},
          platformOverride: UpdatePlatform.windows,
        );
        final sha = await installer.computeFileSha256(file.path);
        expect(UpdateInstaller.isValidSha256Hex(sha), isTrue);
        expect(
          await installer.installVerifiedPackage(
            VerifiedUpdatePackage(
              version: '1.2.1',
              filePath: file.path,
              fileName: fileName,
              fileSize: payload.length,
              sha256: sha!,
              platform: UpdatePlatform.windows,
            ),
          ),
          UpdateLaunchResult.launched,
        );
        expect(launchCount, 1);
      },
      skip: !Platform.isWindows,
    );

    test('P2-02：写权限探测排他随机文件，不覆写或误删旧同名文件', () async {
      final legacyProbe = File(
        '${tempDir.path}${Platform.pathSeparator}.dxb_update_probe_$pid.tmp',
      );
      await legacyProbe.writeAsString('keep', flush: true);
      final exe = File('${tempDir.path}${Platform.pathSeparator}app.exe');
      await exe.writeAsBytes(const [0x4D, 0x5A]);

      final target = UpdateInstaller.detectWindowsInstallTarget(
        executablePath: exe.path,
      );
      expect(target.fallbackToUserDir, isFalse);
      expect(await legacyProbe.readAsString(), 'keep');
      final randomProbeLeftovers = tempDir.listSync().where((entity) {
        final name = entity.path.split(RegExp(r'[/\\]')).last;
        return name.startsWith('.dxb_update_probe_') &&
            entity.path != legacyProbe.path;
      });
      expect(randomProbeLeftovers, isEmpty);
    });
  });

  group('Codex P2-03 / P2-13 · 更新元数据严格通道与固定 IP 拨号', () {
    test('P2-03：仅放行官方 API，严格拒绝 206、跨站重定向并保留 404 语义', () async {
      for (final bad in [
        'http://api.github.com/repos/k13605359-hash/ding-xiaobao-box/releases/latest',
        'https://evil.example.com/repos/k13605359-hash/ding-xiaobao-box/releases/latest',
        'https://127.0.0.1/repos/k13605359-hash/ding-xiaobao-box/releases/latest',
        'https://api.github.com/repos/../secret',
      ]) {
        expect(UpdateService.sanitizeGithubApiUrl(bad), isNull, reason: bad);
      }
      expect(UpdateService.sanitizeGithubApiUrl(_apiUrl), _apiUrl);

      var statusCode = 206;
      final client = _RoutingStubHttpClient((uri) {
        if (statusCode == 302) {
          return _DownloadStubResponse(
            statusCode: 302,
            headersMap: {'location': 'https://evil.example.com/latest'},
          );
        }
        return _DownloadStubResponse(
          statusCode: statusCode,
          chunks: [utf8.encode(_releaseApiJson())],
        );
      });
      final installer = UpdateInstaller(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => client,
      );
      final service = UpdateService(
        installer: installer,
        currentVersion: '1.2.0',
        preferredAssetSuffixOverride: 'windows-x64-setup.exe',
      );
      addTearDown(service.dispose);

      expect(
        (await service.checkForUpdates(manual: true)).status,
        UpdateCheckStatus.error,
      );
      expect(client.requests.single.uri.host, 'api.github.com');
      expect(
        client.requests.single.headers.value('X-GitHub-Api-Version'),
        '2022-11-28',
      );
      expect(
        client.requests.single.headers.value(HttpHeaders.acceptHeader),
        'application/vnd.github+json',
      );

      statusCode = 404;
      expect(
        (await service.checkForUpdates(manual: true)).status,
        UpdateCheckStatus.privateOrUnavailable,
      );
      statusCode = 302;
      expect(
        (await service.checkForUpdates(manual: true)).status,
        UpdateCheckStatus.error,
      );
    });

    test('P2-03：生产严格通道的更新元数据响应体硬上限为 256 KB', () async {
      final installer = UpdateInstaller(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _RoutingStubHttpClient(
          (_) => _DownloadStubResponse(
            statusCode: 200,
            chunks: [List<int>.filled(256 * 1024 + 1, 0x41)],
          ),
        ),
      );
      final service = UpdateService(
        installer: installer,
        currentVersion: '1.2.0',
      );
      addTearDown(service.dispose);
      expect(
        (await service.checkForUpdates(manual: true)).status,
        UpdateCheckStatus.error,
      );
    });

    test('P2-13：getUrl 真正执行 connectionFactory，固定公网 IP 且保留 HTTPS 主机名', () async {
      InternetAddress? connectedAddress;
      int? connectedPort;
      String? tlsHost;
      final client = _RoutingStubHttpClient(
        (_) => _DownloadStubResponse(
          statusCode: 200,
          chunks: [utf8.encode('{"ok":true}')],
        ),
        exerciseConnectionFactory: true,
      );
      final installer = UpdateInstaller(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => client,
        socketConnector: (address, port) async {
          connectedAddress = address;
          connectedPort = port;
          return ConnectionTask.fromSocket(
            Future<Socket>.value(_StubSocket()),
            () {},
          );
        },
        secureSocketUpgrader: (socket, host) async {
          tlsHost = host;
          return _StubSecureSocket();
        },
      );
      final text = await installer.downloadTrustedText(
        _apiUrl,
        cancelToken: UpdateCancelToken(),
        headers: const {'Accept': 'application/vnd.github+json'},
        extraAllowedHosts: const {'api.github.com'},
      );
      expect(text, '{"ok":true}');
      expect(connectedAddress, publicIp.single);
      expect(connectedPort, 443);
      expect(client.capturedConnectionFactory, isNotNull);
      expect(client.requests.single.uri.host, 'api.github.com');
      expect(client.requests.single.uri.scheme, 'https');
      expect(client.connectionSocketsCompleted, 1);
      expect(client.connectionError, isNull);
      expect(tlsHost, 'api.github.com');
    });

    test('P2-13：固定 IP 建连挂起时取消可打断并调用 ConnectionTask.cancel', () async {
      final connectorStarted = Completer<void>();
      final socketResult = Completer<Socket>();
      var taskCancelled = false;
      final client = _RoutingStubHttpClient(
        (_) => _DownloadStubResponse(
          statusCode: 200,
          chunks: [utf8.encode('{"ok":true}')],
        ),
        exerciseConnectionFactory: true,
      );
      final token = UpdateCancelToken();
      final installer = UpdateInstaller(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => client,
        socketConnector: (address, port) async {
          if (!connectorStarted.isCompleted) connectorStarted.complete();
          return ConnectionTask.fromSocket(socketResult.future, () {
            taskCancelled = true;
            if (!socketResult.isCompleted) {
              socketResult.completeError(const SocketException('cancelled'));
            }
          });
        },
      );
      final pending = installer.downloadTrustedText(
        _apiUrl,
        cancelToken: token,
        extraAllowedHosts: const {'api.github.com'},
      );
      await connectorStarted.future;
      token.cancel();
      await expectLater(
        pending,
        throwsA(predicate<UpdateInstallException>((e) => e.cancelled)),
      );
      expect(taskCancelled, isTrue);
    });
  });

  group('Codex P1-01 · 更新弹窗重查换包与撤回', () {
    testWidgets('同版本摘要变化时关闭旧弹窗并以最新 release 打开新弹窗', (tester) async {
      final installer = _FakeDialogInstaller(
        platform: UpdatePlatform.windows,
        onDownload: (release, cancelToken, onProgress, onVerifying) async =>
            throw UpdateInstallException('模拟下载失败'),
        onInstall: (_) async => UpdateLaunchResult.launched,
      );
      final service = UpdateService(
        httpClient: SafeHttpClient(
          dnsLookup: (_) async => publicIp,
          httpClientFactory: () => _RoutingStubHttpClient(
            (_) => _DownloadStubResponse(
              statusCode: 200,
              chunks: [utf8.encode(_releaseApiJson(sha256: _shaB))],
            ),
          ),
        ),
        installer: installer,
        currentVersion: '1.2.0',
        preferredAssetSuffixOverride: 'windows-x64-setup.exe',
      );
      addTearDown(service.dispose);
      final settings = AppSettingsController();
      await settings.load();
      addTearDown(settings.dispose);
      final oldRelease = _windowsRelease();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () => UpdateDialog.show(
                  context,
                  currentVersion: '1.2.0',
                  release: oldRelease,
                  settingsController: settings,
                  updateService: service,
                ),
                child: const Text('打开更新'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开更新'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('update_in_app_action')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('update_recheck_button')),
        findsOneWidget,
      );
      final recheckButton = tester.widget<TextButton>(
        find.byKey(const ValueKey('update_recheck_button')),
      );
      expect(recheckButton.onPressed, isNotNull);
      recheckButton.onPressed!();
      await tester.runAsync(() async {
        for (var i = 0; i < 100 && service.checking; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
      });
      await tester.pumpAndSettle();
      expect(service.availableUpdate?.recommendedAssetSha256, _shaB);

      final dialog = tester.widget<UpdateDialog>(find.byType(UpdateDialog));
      expect(dialog.release.recommendedAssetSha256, _shaB);
      expect(dialog.release.version, oldRelease.version);
      expect(tester.takeException(), isNull);
    });

    testWidgets('官方撤回后重查 upToDate，关闭旧弹窗并提示当前已是最新版本', (tester) async {
      final installer = _FakeDialogInstaller(
        platform: UpdatePlatform.windows,
        onDownload: (release, cancelToken, onProgress, onVerifying) async =>
            throw UpdateInstallException('模拟下载失败'),
        onInstall: (_) async => UpdateLaunchResult.launched,
      );
      final service = UpdateService(
        httpClient: SafeHttpClient(
          dnsLookup: (_) async => publicIp,
          httpClientFactory: () => _RoutingStubHttpClient(
            (_) => _DownloadStubResponse(
              statusCode: 200,
              chunks: [
                utf8.encode(
                  _releaseApiJson(version: '1.2.0', includeAsset: false),
                ),
              ],
            ),
          ),
        ),
        installer: installer,
        currentVersion: '1.2.0',
        preferredAssetSuffixOverride: 'windows-x64-setup.exe',
      );
      addTearDown(service.dispose);
      final settings = AppSettingsController();
      await settings.load();
      addTearDown(settings.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () => UpdateDialog.show(
                  context,
                  currentVersion: '1.2.0',
                  release: _windowsRelease(),
                  settingsController: settings,
                  updateService: service,
                ),
                child: const Text('打开更新'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开更新'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('update_in_app_action')));
      await tester.pumpAndSettle();
      final recheckButton = tester.widget<TextButton>(
        find.byKey(const ValueKey('update_recheck_button')),
      );
      expect(recheckButton.onPressed, isNotNull);
      recheckButton.onPressed!();
      await tester.runAsync(() async {
        for (var i = 0; i < 100 && service.checking; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
      });
      await tester.pumpAndSettle();
      expect(service.availableUpdate, isNull);
      expect(service.lastStatusMessage, contains('当前已是最新版本'));

      expect(find.byType(UpdateDialog), findsNothing);
      expect(find.text('当前已是最新版本'), findsOneWidget);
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
    this.canAndroidInstall,
    WindowsInstallTarget? windowsTarget,
  }) : super(
         platformOverride: platform,
         windowsTargetResolver: windowsTarget == null
             ? null
             : () => windowsTarget,
       );

  final Future<VerifiedUpdatePackage> Function(
    UpdateReleaseInfo release,
    UpdateCancelToken cancelToken,
    UpdateProgressCallback? onProgress,
    VoidCallback? onVerifying,
  )
  onDownload;
  final Future<UpdateLaunchResult> Function(VerifiedUpdatePackage pkg)
  onInstall;
  final Future<bool> Function()? onOpenSettings;
  final Future<bool> Function()? canAndroidInstall;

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
    bool Function()? beforeLaunchCheck,
  }) {
    if (beforeLaunchCheck?.call() == false) {
      throw UpdateInstallException(
        '更新目标已变化，安装包已失效，请重新检查更新。',
        staleTarget: true,
      );
    }
    return onInstall(pkg);
  }

  @override
  Future<bool> canAndroidRequestPackageInstalls() async =>
      (await canAndroidInstall?.call()) ?? false;

  @override
  Future<bool> openAndroidInstallPermissionSettings() async =>
      (await onOpenSettings?.call()) ?? true;
}

class _FakeAndroidBridge extends AndroidUpdaterBridge {
  _FakeAndroidBridge({required this.canInstall, required this.onInstall});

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

class _FakeHashAndroidBridge extends AndroidUpdaterBridge {
  final Completer<void> started = Completer<void>();
  final Completer<String?> _result = Completer<String?>();
  String? taskId;
  String? cancelledTaskId;
  int cancelCount = 0;

  @override
  Future<String?> computeSha256(String filePath, {String? taskId}) {
    this.taskId = taskId;
    if (!started.isCompleted) started.complete();
    return _result.future;
  }

  @override
  Future<void> cancelSha256(String taskId) async {
    cancelCount += 1;
    cancelledTaskId = taskId;
  }

  void complete(String value) {
    if (!_result.isCompleted) _result.complete(value);
  }
}

class _FakeRandomAccessFile implements RandomAccessFile {
  _FakeRandomAccessFile({required this.onWrite});

  final Future<void> Function(List<int> data) onWrite;
  int closeCount = 0;
  int flushCount = 0;

  @override
  Future<RandomAccessFile> writeFrom(
    List<int> buffer, [
    int start = 0,
    int? end,
  ]) async {
    await onWrite(buffer);
    return this;
  }

  @override
  Future<RandomAccessFile> flush() async {
    flushCount += 1;
    return this;
  }

  @override
  Future<RandomAccessFile> close() async {
    closeCount += 1;
    return this;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubSocket implements Socket {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubSecureSocket implements SecureSocket {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TimeoutRecordingFuture<T> implements Future<T> {
  _TimeoutRecordingFuture(this._delegate, this._onTimeout);

  final Future<T> _delegate;
  final void Function(Duration budget) _onTimeout;

  @override
  Stream<T> asStream() => _delegate.asStream();

  @override
  Future<T> catchError(Function onError, {bool Function(Object error)? test}) =>
      _delegate.catchError(onError, test: test);

  @override
  Future<R> then<R>(
    FutureOr<R> Function(T value) onValue, {
    Function? onError,
  }) => _delegate.then(onValue, onError: onError);

  @override
  Future<T> timeout(Duration timeLimit, {FutureOr<T> Function()? onTimeout}) {
    _onTimeout(timeLimit);
    return _delegate.timeout(timeLimit, onTimeout: onTimeout);
  }

  @override
  Future<T> whenComplete(FutureOr<void> Function() action) =>
      _delegate.whenComplete(action);
}

class _HangingHeaderHttpClient implements HttpClient {
  _HangingHeaderHttpClient({this.onGetUrl});

  final void Function()? onGetUrl;
  final Completer<HttpClientResponse> closeCompleter =
      Completer<HttpClientResponse>();
  final List<Duration> closeTimeoutBudgets = [];
  bool forceClosed = false;
  Future<ConnectionTask<Socket>> Function(
    Uri url,
    String? proxyHost,
    int? proxyPort,
  )?
  capturedConnectionFactory;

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
  ) {
    capturedConnectionFactory = f;
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    onGetUrl?.call();
    return _HangingHeaderHttpRequest(url, this);
  }

  @override
  void close({bool force = false}) {
    if (force) {
      forceClosed = true;
      if (!closeCompleter.isCompleted) {
        closeCompleter.completeError(
          const HttpException('client force closed'),
        );
      }
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _HangingHeaderHttpRequest implements HttpClientRequest {
  _HangingHeaderHttpRequest(this.uri, this._client);

  @override
  final Uri uri;
  final _HangingHeaderHttpClient _client;

  @override
  bool followRedirects = true;

  @override
  final HttpHeaders headers = _StubHeaders();

  @override
  Future<HttpClientResponse> close() => _TimeoutRecordingFuture(
    _client.closeCompleter.future,
    _client.closeTimeoutBudgets.add,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RoutingStubHttpClient implements HttpClient {
  _RoutingStubHttpClient(
    this._handler, {
    this.exerciseConnectionFactory = false,
  });

  final HttpClientResponse Function(Uri uri) _handler;
  final bool exerciseConnectionFactory;
  final List<_RoutingStubHttpRequest> requests = [];
  Future<ConnectionTask<Socket>> Function(
    Uri url,
    String? proxyHost,
    int? proxyPort,
  )?
  capturedConnectionFactory;
  Object? connectionError;
  int connectionSocketsCompleted = 0;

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
  ) {
    capturedConnectionFactory = f;
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    if (exerciseConnectionFactory && capturedConnectionFactory != null) {
      try {
        final task = await capturedConnectionFactory!(url, null, null);
        unawaited(
          task.socket.then(
            (_) => connectionSocketsCompleted += 1,
            onError: (Object e) => connectionError = e,
          ),
        );
      } catch (e) {
        connectionError = e;
      }
    }
    final request = _RoutingStubHttpRequest(url, _handler(url));
    requests.add(request);
    return request;
  }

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
  }) : _chunks = chunks,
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
  }) : _stream = stream,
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
