import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ding_xiaobao_box/core/constants/app_meta.dart';
import 'package:ding_xiaobao_box/core/network/safe_http_client.dart';
import 'package:ding_xiaobao_box/services/settings_service.dart';
import 'package:ding_xiaobao_box/services/update_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final publicIp = [InternetAddress('140.82.121.6')];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('UpdateService · 版本比较与官方链接防钓鱼校验', () {
    test('SemVer 语义版本比较正确处理多位数与预发布版本', () {
      expect(UpdateService.compareVersions('v1.2.0', '1.1.0'), greaterThan(0));
      expect(UpdateService.compareVersions('1.10.0', '1.2.0'), greaterThan(0));
      expect(UpdateService.compareVersions('v1.1.0+2', '1.1.0'), 0);
      expect(
        UpdateService.compareVersions('1.2.0', '1.2.0-beta.1'),
        greaterThan(0),
      );
      expect(UpdateService.compareVersions('1.0.9', '1.1.0'), lessThan(0));
    });

    test('严格锁死官方 GitHub Release 域名与路径，拦截外部钓鱼链接', () {
      const officialTag =
          'https://github.com/k13605359-hash/ding-xiaobao-box/releases/tag/v1.2.0';
      expect(UpdateService.sanitizeReleasePageUrl(officialTag), officialTag);

      // 非官方域名、他仓路径、userInfo、非默认端口、查询串、片段、.. 穿越、前缀粘连全部回退官方 Releases 首页。
      expect(
        UpdateService.sanitizeReleasePageUrl('https://evil.example.com/v1.2.0'),
        AppMeta.releasesPageUrl,
      );
      expect(
        UpdateService.sanitizeReleasePageUrl(
          'https://github.com/attacker/fake-repo/releases/tag/v9.9.9',
        ),
        AppMeta.releasesPageUrl,
      );
      expect(
        UpdateService.sanitizeReleasePageUrl(
          'https://evil@github.com/k13605359-hash/ding-xiaobao-box/releases/tag/v1.2.0',
        ),
        AppMeta.releasesPageUrl,
      );
      expect(
        UpdateService.sanitizeReleasePageUrl(
          'https://github.com:8443/k13605359-hash/ding-xiaobao-box/releases/tag/v1.2.0',
        ),
        AppMeta.releasesPageUrl,
      );
      expect(
        UpdateService.sanitizeReleasePageUrl(
          'https://github.com/k13605359-hash/ding-xiaobao-box/releases/tag/v1.2.0?q=1#top',
        ),
        AppMeta.releasesPageUrl,
      );
      expect(
        UpdateService.sanitizeReleasePageUrl(
          'https://github.com/k13605359-hash/ding-xiaobao-box/releases/../../../attacker/repo',
        ),
        AppMeta.releasesPageUrl,
      );
      expect(
        UpdateService.sanitizeReleasePageUrl(
          'https://github.com/k13605359-hash/ding-xiaobao-box/releasesEVIL',
        ),
        AppMeta.releasesPageUrl,
      );
      expect(
        UpdateService.sanitizeAssetDownloadUrl(
          'https://evil.example.com/setup.exe',
        ),
        isNull,
      );
      expect(
        UpdateService.sanitizeAssetDownloadUrl(
          'https://evil@github.com/k13605359-hash/ding-xiaobao-box/releases/download/v1.2.0/a.exe',
        ),
        isNull,
      );
      expect(
        UpdateService.sanitizeAssetDownloadUrl(
          'https://github.com/k13605359-hash/ding-xiaobao-box/releases/download/v1.2.0/../../../evil.exe',
        ),
        isNull,
      );
      expect(
        UpdateService.sanitizeAssetDownloadUrl(
          'https://github.com/k13605359-hash/ding-xiaobao-box/releases/download/v1.2.0/DingXiaoBaoBox-v1.2.0-windows-x64-setup.exe',
        ),
        isNotNull,
      );
    });
  });

  group('UpdateService · 检查更新流程、12 小时冷却、忽略版本与私有仓 404 处理', () {
    test('发现新版本时解析推荐安装包、清洗更新日志，并遵守 12h 节流与忽略版本', () async {
      var now = DateTime.utc(2026, 12, 27, 12, 0, 0);
      var requestCount = 0;

      final payload = jsonEncode({
        'tag_name': 'v1.2.0',
        'name': 'v1.2.0 正式版',
        'draft': false,
        'prerelease': false,
        'html_url':
            'https://github.com/k13605359-hash/ding-xiaobao-box/releases/tag/v1.2.0',
        'body': '<script>alert(1)</script>新增批量测速优化与字幕支持。',
        'published_at': '2026-12-27T11:00:00Z',
        'assets': [
          {
            'name': 'DingXiaoBaoBox-v1.2.0-windows-x64-setup.exe',
            'browser_download_url':
                'https://github.com/k13605359-hash/ding-xiaobao-box/releases/download/v1.2.0/DingXiaoBaoBox-v1.2.0-windows-x64-setup.exe',
          },
          {
            'name': 'DingXiaoBaoBox-v1.2.0-android-arm64-v8a.apk',
            'browser_download_url':
                'https://github.com/k13605359-hash/ding-xiaobao-box/releases/download/v1.2.0/DingXiaoBaoBox-v1.2.0-android-arm64-v8a.apk',
          },
        ],
      });

      final client = SafeHttpClient(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _StubHttpClient(() {
          requestCount += 1;
          return _StubHttpResponse(
            statusCode: 200,
            bodyBytes: utf8.encode(payload),
          );
        }),
      );

      final settings = AppSettingsController();
      await settings.load();
      addTearDown(settings.dispose);

      final service = UpdateService(
        httpClient: client,
        currentVersion: '1.1.0',
        clock: () => now,
        isWindowsOverride: true,
        isAndroidOverride: false,
      );
      addTearDown(service.dispose);

      // 首次自动检查 -> 发现 v1.2.0 且需要弹窗提醒。
      final first = await service.checkForUpdates(
        manual: false,
        settings: settings,
      );
      expect(requestCount, 1);
      expect(first.status, UpdateCheckStatus.updateAvailable);
      expect(first.shouldPrompt, isTrue);
      expect(first.release?.version, '1.2.0');
      expect(first.release?.notes, isNot(contains('<script>')));
      expect(
        first.release?.recommendedAssetName,
        'DingXiaoBaoBox-v1.2.0-windows-x64-setup.exe',
      );

      // 1 小时内再次自动检查 -> 命中 12 小时冷却不重复请求网络。
      now = now.add(const Duration(hours: 1));
      await service.checkForUpdates(manual: false, settings: settings);
      expect(requestCount, 1);

      // 用户勾选忽略 v1.2.0 后，即使过了 13 小时自动检查也不再自动弹窗，但手动检查仍可弹出。
      await settings.setIgnoredUpdateVersion('1.2.0');
      now = now.add(const Duration(hours: 13));
      final afterIgnoreAuto = await service.checkForUpdates(
        manual: false,
        settings: settings,
      );
      expect(requestCount, 2);
      expect(afterIgnoreAuto.status, UpdateCheckStatus.updateAvailable);
      expect(afterIgnoreAuto.shouldPrompt, isFalse);

      final manualRes = await service.checkForUpdates(
        manual: true,
        settings: settings,
      );
      expect(requestCount, 3);
      expect(manualRes.shouldPrompt, isTrue);
    });

    test('私有仓库 404 与 403 限流在后台检查时均写入 12 小时冷却，避免重复消耗配额', () async {
      var now = DateTime.utc(2026, 12, 27, 15, 0, 0);
      var hits = 0;
      var status = 404;

      final client = SafeHttpClient(
        dnsLookup: (_) async => publicIp,
        httpClientFactory: () => _StubHttpClient(() {
          hits += 1;
          return _StubHttpResponse(statusCode: status);
        }),
      );
      final settings = AppSettingsController();
      await settings.load();
      addTearDown(settings.dispose);

      final service = UpdateService(
        httpClient: client,
        currentVersion: '1.1.0',
        clock: () => now,
      );
      addTearDown(service.dispose);

      // 首次后台 404 -> 返回 privateOrUnavailable 并写入冷却。
      final auto404 = await service.checkForUpdates(
        manual: false,
        settings: settings,
      );
      expect(auto404.status, UpdateCheckStatus.privateOrUnavailable);
      expect(auto404.message, contains('私有'));
      expect(hits, 1);

      // 2 小时内再触发后台检查 -> 命中冷却不发请求。
      now = now.add(const Duration(hours: 2));
      await service.checkForUpdates(manual: false, settings: settings);
      expect(hits, 1);

      // 13 小时后遭遇 403 限流 -> 再次写入冷却。
      status = 403;
      now = now.add(const Duration(hours: 13));
      final auto403 = await service.checkForUpdates(
        manual: false,
        settings: settings,
      );
      expect(auto403.status, UpdateCheckStatus.error);
      expect(hits, 2);

      now = now.add(const Duration(hours: 1));
      await service.checkForUpdates(manual: false, settings: settings);
      expect(hits, 2);
    });
  });
}

class _StubHttpClient implements HttpClient {
  _StubHttpClient(this._handler);
  final _StubHttpResponse Function() _handler;

  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async =>
      _StubHttpRequest(url, _handler());

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubHttpRequest implements HttpClientRequest {
  _StubHttpRequest(this.uri, this._response);

  @override
  final Uri uri;
  final _StubHttpResponse _response;

  @override
  bool followRedirects = true;

  @override
  final HttpHeaders headers = _StubHttpHeaders();

  @override
  Future<HttpClientResponse> close() async => _response;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubHttpResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _StubHttpResponse({
    required this.statusCode,
    List<int> bodyBytes = const [],
  }) : _bodyBytes = bodyBytes;

  @override
  final int statusCode;
  final List<int> _bodyBytes;

  @override
  final HttpHeaders headers = _StubHttpHeaders();

  @override
  int get contentLength => _bodyBytes.length;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    if (_bodyBytes.isEmpty) {
      return const Stream<List<int>>.empty().listen(
        onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      );
    }
    return Stream<List<int>>.fromIterable([_bodyBytes]).listen(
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

class _StubHttpHeaders implements HttpHeaders {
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
