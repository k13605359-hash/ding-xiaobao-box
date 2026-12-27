import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/constants/app_meta.dart';
import '../core/network/safe_http_client.dart';
import '../core/security/html_sanitizer.dart';
import 'settings_service.dart';

/// 更新检查结果分类。
enum UpdateCheckStatus {
  upToDate,
  updateAvailable,
  privateOrUnavailable,
  error,
}

/// 经严格校验的官方 GitHub Release 新版本信息。
class UpdateReleaseInfo {
  const UpdateReleaseInfo({
    required this.version,
    required this.tagName,
    required this.title,
    required this.notes,
    required this.releasePageUrl,
    this.publishedAt,
    this.recommendedAssetName,
    this.recommendedAssetUrl,
  });

  final String version;
  final String tagName;
  final String title;
  final String notes;
  final String releasePageUrl;
  final DateTime? publishedAt;
  final String? recommendedAssetName;
  final String? recommendedAssetUrl;
}

/// 单次检查更新结果。
class UpdateCheckResult {
  const UpdateCheckResult({
    required this.status,
    required this.currentVersion,
    required this.message,
    this.release,
    this.shouldPrompt = false,
  });

  final UpdateCheckStatus status;
  final String currentVersion;
  final String message;
  final UpdateReleaseInfo? release;

  /// 是否需要自动弹窗提醒（手动检查发现新版为 true；后台静默检查若用户已勾选忽略该版本则为 false）。
  final bool shouldPrompt;
}

/// 轻量安全的应用更新检查服务（零新增依赖、零遥测）：
/// - 仅向固定官方 GitHub Releases 最新版本 API 发起只读 HTTPS GET（`allowLan: false`）；
/// - 严格校验返回的 `html_url` 与安装包链接仅指向本仓库 `github.com/k13605359-hash/ding-xiaobao-box/releases`；
/// - 后台自动检查带 12 小时冷却节流，且静默忽略离线或私有仓库 404 错误，绝不打扰日常观影。
class UpdateService extends ChangeNotifier {
  UpdateService({
    SafeHttpClient? httpClient,
    this.currentVersion = AppMeta.appVersion,
    this.apiUrl = AppMeta.latestReleaseApiUrl,
    DateTime Function()? clock,
    String? preferredAssetSuffixOverride,
  })  : _httpClient = httpClient ?? SafeHttpClient(),
        _clock = clock ?? DateTime.now,
        _preferredAssetSuffixOverride = preferredAssetSuffixOverride;

  static const Duration autoCheckCooldown = Duration(hours: 12);
  static const Duration requestTimeout = Duration(seconds: 8);
  static const int maxNotesLength = 1500;

  static final RegExp _strictBrowserReleaseUrlRegex = RegExp(
    '^https://github\\.com/${AppMeta.repoOwner}/${AppMeta.repoName}/releases(?:/tag/[0-9A-Za-z._-]+)?\$',
  );

  final SafeHttpClient _httpClient;
  final String currentVersion;
  final String apiUrl;
  final DateTime Function() _clock;
  final String? _preferredAssetSuffixOverride;

  bool _checking = false;
  UpdateReleaseInfo? _availableUpdate;
  String? _lastStatusMessage;

  bool get checking => _checking;
  UpdateReleaseInfo? get availableUpdate => _availableUpdate;
  String? get lastStatusMessage => _lastStatusMessage;

  /// 根据当前真实硬件 ABI 匹配对应安装包后缀（无法识别时返回 null，仅提示前往发布页）。
  static String? preferredAssetSuffixForAbi(Abi abi) {
    if (abi == Abi.windowsX64) return 'windows-x64-setup.exe';
    if (abi == Abi.androidArm64) return 'android-arm64-v8a.apk';
    if (abi == Abi.androidArm) return 'android-armeabi-v7a.apk';
    if (abi == Abi.androidX64) return 'android-x86_64.apk';
    return null;
  }

  String? get _preferredAssetSuffix {
    if (_preferredAssetSuffixOverride != null) {
      return _preferredAssetSuffixOverride.isEmpty
          ? null
          : _preferredAssetSuffixOverride;
    }
    if (kIsWeb) return null;
    try {
      return preferredAssetSuffixForAbi(Abi.current());
    } catch (_) {
      return null;
    }
  }

  /// 标准化语义版本号（去除前导 `v`/`V` 与 `+build` 后缀）。
  static String normalizeVersion(String raw) {
    var s = raw.trim();
    if (s.startsWith('v') || s.startsWith('V')) {
      s = s.substring(1);
    }
    final plusIdx = s.indexOf('+');
    if (plusIdx != -1) {
      s = s.substring(0, plusIdx);
    }
    return s.trim();
  }

  /// 比较两个语义版本号：a > b 返回正数，相等返回 0，a < b 返回负数。
  static int compareVersions(String rawA, String rawB) {
    final a = normalizeVersion(rawA);
    final b = normalizeVersion(rawB);
    if (a == b) return 0;

    final splitA = a.split('-');
    final splitB = b.split('-');
    final coreA = splitA.first.split('.');
    final coreB = splitB.first.split('.');
    final maxLen = coreA.length > coreB.length ? coreA.length : coreB.length;

    for (var i = 0; i < maxLen; i++) {
      final numA = i < coreA.length ? (int.tryParse(coreA[i]) ?? 0) : 0;
      final numB = i < coreB.length ? (int.tryParse(coreB[i]) ?? 0) : 0;
      if (numA != numB) {
        return numA.compareTo(numB);
      }
    }

    final preA = splitA.length > 1 ? splitA.sublist(1).join('-') : '';
    final preB = splitB.length > 1 ? splitB.sublist(1).join('-') : '';
    if (preA.isEmpty && preB.isEmpty) return 0;
    if (preA.isEmpty) return 1; // 正式版 > 预发布版
    if (preB.isEmpty) return -1;
    return preA.compareTo(preB);
  }

  static bool _isTrustedGithubRepoUri(Uri uri) {
    if (uri.scheme != 'https') return false;
    if (uri.host.toLowerCase() != 'github.com') return false;
    if (uri.userInfo.isNotEmpty ||
        uri.hasPort ||
        uri.hasQuery ||
        uri.hasFragment) {
      return false;
    }
    if (uri.pathSegments.any((seg) => seg == '..' || seg == '.')) {
      return false;
    }
    return true;
  }

  /// 严格校验外跳链接必须属于本仓库官方 GitHub Releases（防 userInfo / 端口 / `..` / 前缀粘连绕过）。
  static String sanitizeReleasePageUrl(String? rawUrl) {
    final trimmed = (rawUrl ?? '').trim();
    if (trimmed.isEmpty ||
        trimmed.contains('..') ||
        trimmed.toLowerCase().contains('%2e')) {
      return AppMeta.releasesPageUrl;
    }
    if (_strictBrowserReleaseUrlRegex.hasMatch(trimmed)) {
      return trimmed;
    }
    final uri = Uri.tryParse(trimmed);
    const exactBase = '/${AppMeta.repoOwner}/${AppMeta.repoName}/releases';
    if (uri != null &&
        _isTrustedGithubRepoUri(uri) &&
        (uri.path == exactBase || uri.path.startsWith('$exactBase/'))) {
      return uri.toString();
    }
    return AppMeta.releasesPageUrl;
  }

  /// 校验安装包直链必须属于本仓库官方 GitHub Release Download 路径。
  static String? sanitizeAssetDownloadUrl(String? rawUrl) {
    final trimmed = (rawUrl ?? '').trim();
    if (trimmed.isEmpty ||
        trimmed.contains('..') ||
        trimmed.toLowerCase().contains('%2e')) {
      return null;
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !_isTrustedGithubRepoUri(uri)) return null;
    if (!uri.path.startsWith(
      '/${AppMeta.repoOwner}/${AppMeta.repoName}/releases/download/',
    )) {
      return null;
    }
    return trimmed;
  }

  /// 在桌面端安全打开经严格正则校验的官方 GitHub Release 页面（不经过 Shell）；移动端返回 false 由调用方复制链接。
  static Future<bool> openReleasePageInBrowser(String rawUrl) async {
    final safeUrl = sanitizeReleasePageUrl(rawUrl);
    if (!_strictBrowserReleaseUrlRegex.hasMatch(safeUrl)) {
      return false;
    }
    if (kIsWeb) return false;
    try {
      if (Platform.isWindows) {
        await Process.start('explorer.exe', [safeUrl], runInShell: false);
        return true;
      }
      if (Platform.isMacOS) {
        await Process.start('open', [safeUrl], runInShell: false);
        return true;
      }
      if (Platform.isLinux) {
        await Process.start('xdg-open', [safeUrl], runInShell: false);
        return true;
      }
    } catch (_) {
      return false;
    }
    return false;
  }

  /// 检查 GitHub Releases 最新正式版本。
  Future<UpdateCheckResult> checkForUpdates({
    required bool manual,
    AppSettingsController? settings,
  }) async {
    if (_checking) {
      return UpdateCheckResult(
        status: _availableUpdate != null
            ? UpdateCheckStatus.updateAvailable
            : UpdateCheckStatus.upToDate,
        currentVersion: currentVersion,
        release: _availableUpdate,
        message: '正在检查更新，请稍候…',
        shouldPrompt: false,
      );
    }

    final now = _clock();
    if (!manual && settings != null) {
      if (!settings.autoCheckUpdate) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.upToDate,
          currentVersion: currentVersion,
          message: '已关闭自动检查更新。',
        );
      }
      final lastMs = settings.lastUpdateCheckMs;
      if (lastMs > 0) {
        final elapsed = now.millisecondsSinceEpoch - lastMs;
        if (elapsed >= 0 && elapsed < autoCheckCooldown.inMilliseconds) {
          return UpdateCheckResult(
            status: _availableUpdate != null
                ? UpdateCheckStatus.updateAvailable
                : UpdateCheckStatus.upToDate,
            currentVersion: currentVersion,
            release: _availableUpdate,
            message: _lastStatusMessage ?? '当前版本 v$currentVersion',
          );
        }
      }
    }

    _checking = true;
    notifyListeners();

    try {
      final response = await _httpClient.getText(
        apiUrl,
        allowLan: false,
        timeout: requestTimeout,
        headers: const {
          'Accept': 'application/vnd.github+json',
          'X-GitHub-Api-Version': '2022-11-28',
        },
      );

      final parsed = _parseLatestRelease(response.body);
      if (settings != null) {
        await settings.setLastUpdateCheckMs(now.millisecondsSinceEpoch);
      }

      if (parsed == null) {
        _availableUpdate = null;
        _lastStatusMessage = '当前已是最新版本（v$currentVersion）。';
        return UpdateCheckResult(
          status: UpdateCheckStatus.upToDate,
          currentVersion: currentVersion,
          message: _lastStatusMessage!,
        );
      }

      if (compareVersions(parsed.version, currentVersion) > 0) {
        _availableUpdate = parsed;
        _lastStatusMessage = '发现新版本 v${parsed.version}（当前 v$currentVersion）。';
        final ignored = settings?.ignoredUpdateVersion ?? '';
        final shouldPrompt = manual || ignored != parsed.version;
        return UpdateCheckResult(
          status: UpdateCheckStatus.updateAvailable,
          currentVersion: currentVersion,
          release: parsed,
          message: _lastStatusMessage!,
          shouldPrompt: shouldPrompt,
        );
      }

      _availableUpdate = null;
      _lastStatusMessage = '当前已是最新版本（v$currentVersion）。';
      return UpdateCheckResult(
        status: UpdateCheckStatus.upToDate,
        currentVersion: currentVersion,
        message: _lastStatusMessage!,
      );
    } on SafeHttpException catch (e) {
      if (e.statusCode == 404) {
        if (!manual && settings != null) {
          await settings.setLastUpdateCheckMs(now.millisecondsSinceEpoch);
        }
        _lastStatusMessage =
            '未检测到公开新版本（若仓库仍为私有或尚未公开正式版，设为公开后即可自动接收更新）。';
        return UpdateCheckResult(
          status: UpdateCheckStatus.privateOrUnavailable,
          currentVersion: currentVersion,
          message: _lastStatusMessage!,
        );
      }
      if (e.statusCode == 403 || e.statusCode == 429) {
        if (!manual && settings != null) {
          await settings.setLastUpdateCheckMs(now.millisecondsSinceEpoch);
        }
        _lastStatusMessage = 'GitHub 接口访问较频繁，请稍后再试。';
      } else {
        _lastStatusMessage = '检查更新失败：${e.message}';
      }
      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        currentVersion: currentVersion,
        message: _lastStatusMessage!,
      );
    } catch (e) {
      _lastStatusMessage = '检查更新失败，请检查网络连接后重试。';
      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        currentVersion: currentVersion,
        message: _lastStatusMessage!,
      );
    } finally {
      _checking = false;
      notifyListeners();
    }
  }

  UpdateReleaseInfo? _parseLatestRelease(String rawBody) {
    final Object? decoded;
    try {
      decoded = jsonDecode(rawBody);
    } catch (_) {
      return null;
    }
    if (decoded is! Map) return null;
    final map = Map<String, dynamic>.from(decoded);
    if (map['draft'] == true || map['prerelease'] == true) {
      return null;
    }
    final tagName = map['tag_name']?.toString().trim() ?? '';
    final version = normalizeVersion(tagName);
    if (version.isEmpty) return null;

    final titleRaw = map['name']?.toString().trim() ?? '';
    final title = titleRaw.isEmpty ? tagName : titleRaw;
    var notes = HtmlSanitizer.toPlainText(map['body']?.toString());
    if (notes.length > maxNotesLength) {
      notes = '${notes.substring(0, maxNotesLength)}…';
    }
    final pageUrl = sanitizeReleasePageUrl(map['html_url']?.toString());
    final publishedAt =
        DateTime.tryParse(map['published_at']?.toString() ?? '');

    String? assetName;
    String? assetUrl;
    final preferredSuffix = _preferredAssetSuffix;
    final rawAssets = map['assets'];
    if (preferredSuffix != null && rawAssets is List) {
      for (final entry in rawAssets) {
        if (entry is! Map) continue;
        final name = entry['name']?.toString().trim() ?? '';
        final lower = name.toLowerCase();
        final url =
            sanitizeAssetDownloadUrl(entry['browser_download_url']?.toString());
        if (name.isEmpty || url == null) continue;

        if (lower.endsWith(preferredSuffix)) {
          assetName = name;
          assetUrl = url;
          break;
        }
      }
    }

    return UpdateReleaseInfo(
      version: version,
      tagName: tagName,
      title: title,
      notes: notes,
      releasePageUrl: pageUrl,
      publishedAt: publishedAt,
      recommendedAssetName: assetName,
      recommendedAssetUrl: assetUrl,
    );
  }
}
