import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/constants/app_meta.dart';
import '../core/network/safe_http_client.dart';
import '../core/security/html_sanitizer.dart';
import '../core/security/log_sanitizer.dart';
import 'settings_service.dart';
import 'update_installer.dart';

/// 更新检查结果分类。
enum UpdateCheckStatus {
  upToDate,
  updateAvailable,
  privateOrUnavailable,
  error,
}

/// 应用内下载与安装状态阶段。
enum UpdateInstallStage {
  idle,
  downloading,
  verifying,
  readyToInstall,
  installing,
  permissionRequired,
  failed,
}

/// 应用内下载与安装实时状态快照。
class UpdateInstallState {
  const UpdateInstallState({
    this.stage = UpdateInstallStage.idle,
    this.targetVersion,
    this.receivedBytes = 0,
    this.totalBytes = -1,
    this.downloadedFilePath,
    this.message,
    this.errorMessage,
  });

  static const UpdateInstallState idle = UpdateInstallState();

  final UpdateInstallStage stage;
  final String? targetVersion;
  final int receivedBytes;
  final int totalBytes;
  final String? downloadedFilePath;
  final String? message;
  final String? errorMessage;

  bool get isBusy =>
      stage == UpdateInstallStage.downloading ||
      stage == UpdateInstallStage.verifying;

  bool get isActive => stage != UpdateInstallStage.idle;

  bool get hasReadyPackage =>
      downloadedFilePath != null &&
      (stage == UpdateInstallStage.readyToInstall ||
          stage == UpdateInstallStage.permissionRequired);

  /// 手动点击检查更新时，是否应优先重开现有进度/安装弹窗（failed 态允许重新查询新版本）。
  bool get shouldResumeDialogOnCheck =>
      isBusy || hasReadyPackage || stage == UpdateInstallStage.installing;

  /// 0.0–1.0 下载进度；未知总大小时返回 null（UI 展示不定进度条）。
  double? get progress {
    if (stage != UpdateInstallStage.downloading) return null;
    if (totalBytes <= 0) return null;
    return (receivedBytes / totalBytes).clamp(0.0, 1.0);
  }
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
    this.recommendedAssetSize,
    this.recommendedAssetSha256,
    this.checksumAssetUrl,
  });

  final String version;
  final String tagName;
  final String title;
  final String notes;
  final String releasePageUrl;
  final DateTime? publishedAt;
  final String? recommendedAssetName;
  final String? recommendedAssetUrl;
  final int? recommendedAssetSize;
  final String? recommendedAssetSha256;
  final String? checksumAssetUrl;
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

/// 轻量安全的应用更新检查与自更新服务（零新增依赖、零遥测）：
/// - 仅向固定官方 GitHub Releases 最新版本 API 发起只读 HTTPS GET（`allowLan: false`）；
/// - 严格校验返回的 `html_url` 与安装包链接仅指向本仓库 `github.com/k13605359-hash/ding-xiaobao-box/releases`；
/// - 支持 Windows / Android 应用内流式下载、官方 SHA-256 强制核验与一键重启/调起系统安装；
/// - 取消后立即重下严格串行等待旧任务清理收尾，避免共享 `.part` 文件竞争；
/// - 后台自动检查带 12 小时冷却节流，且静默忽略离线或私有仓库 404 错误，绝不打扰日常观影。
class UpdateService extends ChangeNotifier {
  UpdateService({
    SafeHttpClient? httpClient,
    UpdateInstaller? installer,
    this.currentVersion = AppMeta.appVersion,
    this.apiUrl = AppMeta.latestReleaseApiUrl,
    DateTime Function()? clock,
    String? preferredAssetSuffixOverride,
  }) : _httpClient = httpClient ?? SafeHttpClient(),
       _usesInjectedHttpClient = httpClient != null,
       _installer = installer ?? UpdateInstaller(),
       _clock = clock ?? DateTime.now,
       _preferredAssetSuffixOverride = preferredAssetSuffixOverride;

  static const Duration autoCheckCooldown = Duration(hours: 12);
  static const Duration requestTimeout = Duration(seconds: 8);
  static const int maxNotesLength = 1500;

  static final RegExp _strictBrowserReleaseUrlRegex = RegExp(
    '^https://github\\.com/${AppMeta.repoOwner}/${AppMeta.repoName}/releases(?:/tag/[0-9A-Za-z._-]+)?\$',
  );

  final SafeHttpClient _httpClient;
  final bool _usesInjectedHttpClient;
  final UpdateInstaller _installer;
  final String currentVersion;
  final String apiUrl;
  final DateTime Function() _clock;
  final String? _preferredAssetSuffixOverride;

  bool _checking = false;
  bool _installing = false;
  bool _hasAuthoritativeUpdateCheck = false;
  bool _disposed = false;
  int _downloadGeneration = 0;
  Future<void>? _activeTaskFuture;
  UpdateCancelToken? _activeCancelToken;
  VerifiedUpdatePackage? _verifiedPackage;
  UpdateReleaseInfo? _availableUpdate;
  String? _lastStatusMessage;
  UpdateInstallState _installState = UpdateInstallState.idle;
  bool? _cachedWindowsDirReadOnly;

  bool get checking => _checking;
  UpdateReleaseInfo? get availableUpdate => _availableUpdate;
  String? get lastStatusMessage => _lastStatusMessage;
  UpdateInstallState get installState => _installState;
  UpdatePlatform get platform => _installer.currentPlatform;
  bool get supportsInAppUpdate => _installer.supportsInAppUpdate;

  /// Windows 当前程序目录是否不可写（将回退到用户默认目录安装），结果在单次运行期内缓存避免高频磁盘探测。
  bool get windowsInstallDirReadOnly {
    if (_installer.currentPlatform != UpdatePlatform.windows) return false;
    return _cachedWindowsDirReadOnly ??= _installer
        .resolveWindowsInstallTarget()
        .fallbackToUserDir;
  }

  /// 当前设备与该发行版本是否满足应用内一键下载安装条件。
  bool canInAppUpdate(UpdateReleaseInfo release) {
    if (!supportsInAppUpdate) return false;
    if (sanitizeAssetDownloadUrl(release.recommendedAssetUrl) == null) {
      return false;
    }
    return UpdateInstaller.sanitizeAssetFileName(
          release.recommendedAssetName,
          platform: _installer.currentPlatform,
        ) !=
        null;
  }

  /// 格式化字节数为人类可读字符串（如 `24.6 MB`）。
  static String formatBytes(int bytes) {
    if (bytes < 0) return '未知大小';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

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

  /// 更新元数据仅允许官方 GitHub API HTTPS 地址，拒绝明文、内网、凭据与路径穿越。
  static String? sanitizeGithubApiUrl(String? rawUrl) {
    final trimmed = (rawUrl ?? '').trim();
    if (trimmed.isEmpty ||
        trimmed.contains('..') ||
        trimmed.toLowerCase().contains('%2e')) {
      return null;
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.toLowerCase() != 'api.github.com' ||
        uri.userInfo.isNotEmpty ||
        (uri.hasPort && uri.port != 443) ||
        uri.hasFragment ||
        uri.pathSegments.any((seg) => seg == '.' || seg == '..')) {
      return null;
    }
    return uri.toString();
  }

  static String? _normalizedReleaseSha256(UpdateReleaseInfo release) {
    final raw = release.recommendedAssetSha256?.trim().toLowerCase();
    return UpdateInstaller.isValidSha256Hex(raw) ? raw : null;
  }

  /// 全链路唯一的更新目标一致性判定：严格比对版本、推荐文件名、推荐下载地址、
  /// 官方体积、校验清单地址与归一化后的官方摘要共 6 项字段。
  static bool isSameReleaseTarget(UpdateReleaseInfo a, UpdateReleaseInfo b) {
    if (a.version != b.version ||
        a.recommendedAssetName != b.recommendedAssetName ||
        a.recommendedAssetUrl != b.recommendedAssetUrl ||
        a.recommendedAssetSize != b.recommendedAssetSize ||
        a.checksumAssetUrl != b.checksumAssetUrl) {
      return false;
    }
    return _normalizedReleaseSha256(a) == _normalizedReleaseSha256(b);
  }

  bool _packageMatchesRelease(
    VerifiedUpdatePackage pkg,
    UpdateReleaseInfo release,
  ) {
    if (pkg.platform != _installer.currentPlatform ||
        pkg.version != release.version ||
        pkg.fileName != release.recommendedAssetName) {
      return false;
    }
    // 下载时锁定的完整目标快照必须与当前最新元数据逐字段一致：
    // 即便最新元数据没有直接 digest，只要体积 / 地址 / 校验清单地址或直接摘要有无发生变化，旧包一律失效。
    final snapshot = pkg.releaseSnapshot;
    if (snapshot != null && !isSameReleaseTarget(snapshot, release)) {
      return false;
    }
    if (release.recommendedAssetSize != null &&
        pkg.fileSize != release.recommendedAssetSize) {
      return false;
    }
    final expectedSha = _normalizedReleaseSha256(release);
    return expectedSha == null ||
        pkg.sha256.trim().toLowerCase() == expectedSha;
  }

  bool _packageMatchesAvailableUpdate(VerifiedUpdatePackage pkg) {
    final current = _availableUpdate;
    return current != null && _packageMatchesRelease(pkg, current);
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
    _safeNotify();

    try {
      final safeApiUrl = sanitizeGithubApiUrl(apiUrl);
      if (safeApiUrl == null) {
        throw SafeHttpException('更新接口仅允许官方 GitHub API HTTPS 地址。');
      }
      final responseBody = await _fetchReleaseMetadata(safeApiUrl);

      final parsed = _parseLatestRelease(responseBody);
      if (settings != null) {
        await settings.setLastUpdateCheckMs(now.millisecondsSinceEpoch);
      }

      if (parsed == null) {
        _hasAuthoritativeUpdateCheck = true;
        _availableUpdate = null;
        _invalidateStalePackageIfIdle(null);
        _lastStatusMessage = '当前已是最新版本（v$currentVersion）。';
        return UpdateCheckResult(
          status: UpdateCheckStatus.upToDate,
          currentVersion: currentVersion,
          message: _lastStatusMessage!,
        );
      }

      if (compareVersions(parsed.version, currentVersion) > 0) {
        _hasAuthoritativeUpdateCheck = true;
        _availableUpdate = parsed;
        _invalidateStalePackageIfIdle(parsed);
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

      _hasAuthoritativeUpdateCheck = true;
      _availableUpdate = null;
      _invalidateStalePackageIfIdle(null);
      _lastStatusMessage = '当前已是最新版本（v$currentVersion）。';
      return UpdateCheckResult(
        status: UpdateCheckStatus.upToDate,
        currentVersion: currentVersion,
        message: _lastStatusMessage!,
      );
    } on FormatException {
      // 官方响应畸形：绝不置权威标记、绝不清空已有更新、绝不写自动检查冷却、绝不谎报「已是最新版」。
      _lastStatusMessage = '检查更新失败：官方响应格式异常，请稍后重试。';
      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        currentVersion: currentVersion,
        message: _lastStatusMessage!,
      );
    } on SafeHttpException catch (e) {
      if (e.statusCode == 404) {
        if (!manual && settings != null) {
          await settings.setLastUpdateCheckMs(now.millisecondsSinceEpoch);
        }
        _lastStatusMessage = '未检测到公开新版本（若仓库仍为私有或尚未公开正式版，设为公开后即可自动接收更新）。';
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
    } catch (_) {
      _lastStatusMessage = '检查更新失败，请检查网络连接后重试。';
      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        currentVersion: currentVersion,
        message: _lastStatusMessage!,
      );
    } finally {
      _checking = false;
      _safeNotify();
    }
  }

  Future<String> _fetchReleaseMetadata(String safeApiUrl) async {
    const headers = <String, String>{
      'Accept': 'application/vnd.github+json',
      'X-GitHub-Api-Version': '2022-11-28',
    };
    if (_usesInjectedHttpClient) {
      // 保留既有 SafeHttpClient 注入测试路径；生产默认走下述严格专用通道。
      final response = await _httpClient.getText(
        safeApiUrl,
        allowLan: false,
        timeout: requestTimeout,
        headers: headers,
      );
      return response.body;
    }
    try {
      return await _installer.downloadTrustedText(
        safeApiUrl,
        cancelToken: UpdateCancelToken(),
        maxBytes: 256 * 1024,
        timeout: requestTimeout,
        headers: headers,
        extraAllowedHosts: const {'api.github.com'},
      );
    } on UpdateInstallException catch (e) {
      throw SafeHttpException(e.message, statusCode: e.statusCode);
    }
  }

  /// 一键应用内下载 → 官方 SHA-256 强制核验 → 自动启动安装（Windows 静默覆盖重启 / Android 调起系统安装器）。
  Future<bool> startInAppUpdate({
    UpdateReleaseInfo? release,
    Future<void> Function()? onBeforeAppExit,
  }) async {
    if (_disposed || _checking || _installState.isBusy || _installing) {
      return false;
    }
    final target = release ?? _availableUpdate;
    if (target == null || !canInAppUpdate(target)) {
      _setInstallState(
        UpdateInstallState(
          stage: UpdateInstallStage.failed,
          targetVersion: target?.version,
          errorMessage: '当前设备暂不支持应用内自动安装，请改用浏览器下载。',
        ),
      );
      return false;
    }

    // 测试及兼容调用可显式传入目标；一旦完成过权威重查，则绝不恢复已撤回或已过期的旧目标。
    if (release != null && !_hasAuthoritativeUpdateCheck) {
      _availableUpdate = release;
    }
    if (_hasAuthoritativeUpdateCheck &&
        (_availableUpdate == null ||
            !isSameReleaseTarget(_availableUpdate!, target))) {
      _verifiedPackage = null;
      _setInstallState(UpdateInstallState.idle);
      return false;
    }

    // 若同一有效目标已校验安装包仍在本地就绪且无旧任务收尾，直接进入安装避免重复下载。
    final existing = _verifiedPackage;
    if (_activeTaskFuture == null &&
        existing != null &&
        _packageMatchesRelease(existing, target) &&
        _packageMatchesAvailableUpdate(existing)) {
      return installReadyUpdate(onBeforeAppExit: onBeforeAppExit);
    }

    // 严格串行排队：若刚刚取消过旧下载，先等旧任务完成句柄关闭与 .part 清理，再启动新下载（防共享 .part 竞态）。
    final prevFuture = _activeTaskFuture;
    final taskDone = Completer<void>();
    _activeTaskFuture = taskDone.future;

    final gen = ++_downloadGeneration;
    final cancelToken = UpdateCancelToken();
    _activeCancelToken = cancelToken;

    _setInstallState(
      UpdateInstallState(
        stage: UpdateInstallStage.downloading,
        targetVersion: target.version,
        receivedBytes: 0,
        totalBytes: target.recommendedAssetSize ?? -1,
        message: '正在准备下载官方安装包…',
      ),
    );

    try {
      if (prevFuture != null) {
        await prevFuture.catchError((_) {});
      }
      if (_disposed || cancelToken.isCancelled || gen != _downloadGeneration) {
        return false;
      }

      final expectedSha = await _resolveExpectedSha256(target, cancelToken);
      if (_disposed || cancelToken.isCancelled || gen != _downloadGeneration) {
        return false;
      }
      if (expectedSha == null) {
        _setInstallState(
          UpdateInstallState(
            stage: UpdateInstallStage.failed,
            targetVersion: target.version,
            errorMessage: '未获取到官方 SHA-256 校验值，出于安全已中止自动安装，请前往官方发布页核验下载。',
          ),
        );
        return false;
      }

      final verified = await _installer.downloadAndVerify(
        release: target,
        expectedSha256: expectedSha,
        cancelToken: cancelToken,
        onProgress: (received, total) {
          if (_disposed ||
              cancelToken.isCancelled ||
              gen != _downloadGeneration) {
            return;
          }
          _setInstallState(
            UpdateInstallState(
              stage: UpdateInstallStage.downloading,
              targetVersion: target.version,
              receivedBytes: received,
              totalBytes: total,
              message: total > 0
                  ? '正在下载 ${formatBytes(received)} / ${formatBytes(total)}'
                  : '正在下载 ${formatBytes(received)}…',
            ),
          );
        },
        onVerifying: () {
          if (_disposed ||
              cancelToken.isCancelled ||
              gen != _downloadGeneration) {
            return;
          }
          _setInstallState(
            UpdateInstallState(
              stage: UpdateInstallStage.verifying,
              targetVersion: target.version,
              receivedBytes: target.recommendedAssetSize ?? 0,
              totalBytes: target.recommendedAssetSize ?? -1,
              message: '正在校验官方安装包完整性（体积 / 文件头 / SHA-256）…',
            ),
          );
        },
      );

      if (_disposed || cancelToken.isCancelled || gen != _downloadGeneration) {
        return false;
      }

      // 下载完成后同时复核版本、文件名与摘要；撤回、换包或同版本改摘要均不得安装。
      final available = _availableUpdate;
      if (available == null ||
          !isSameReleaseTarget(available, target) ||
          !_packageMatchesRelease(verified, target) ||
          !_packageMatchesRelease(verified, available)) {
        _verifiedPackage = null;
        _setInstallState(UpdateInstallState.idle);
        return false;
      }

      _verifiedPackage = verified;
      if (_activeCancelToken == cancelToken) {
        _activeCancelToken = null;
      }
      _setInstallState(
        UpdateInstallState(
          stage: UpdateInstallStage.readyToInstall,
          targetVersion: verified.version,
          receivedBytes: verified.fileSize,
          totalBytes: verified.fileSize,
          downloadedFilePath: verified.filePath,
          message: '官方安装包校验通过，正在启动安装…',
        ),
      );
      return installReadyUpdate(onBeforeAppExit: onBeforeAppExit);
    } on UpdateInstallException catch (e) {
      if (_disposed || gen != _downloadGeneration) return false;
      if (e.cancelled || cancelToken.isCancelled) {
        _setInstallState(UpdateInstallState.idle);
        return false;
      }
      _setInstallState(
        UpdateInstallState(
          stage: UpdateInstallStage.failed,
          targetVersion: target.version,
          errorMessage: e.message,
        ),
      );
      return false;
    } catch (e) {
      if (_disposed || gen != _downloadGeneration) return false;
      if (cancelToken.isCancelled) {
        _setInstallState(UpdateInstallState.idle);
        return false;
      }
      _setInstallState(
        UpdateInstallState(
          stage: UpdateInstallStage.failed,
          targetVersion: target.version,
          errorMessage: '更新下载失败：${LogSanitizer.sanitize(e.toString())}',
        ),
      );
      return false;
    } finally {
      if (_activeCancelToken == cancelToken) {
        _activeCancelToken = null;
      }
      if (!taskDone.isCompleted) {
        taskDone.complete();
      }
      if (identical(_activeTaskFuture, taskDone.future)) {
        _activeTaskFuture = null;
      }
    }
  }

  /// 对已下载校验的更新包执行安装（拉起前再次复验防篡改）。
  Future<bool> installReadyUpdate({
    Future<void> Function()? onBeforeAppExit,
  }) async {
    if (_disposed || _installing) return false;
    final pkg = _verifiedPackage;
    if (pkg == null) return false;
    if (!_packageMatchesAvailableUpdate(pkg)) {
      _verifiedPackage = null;
      _setInstallState(UpdateInstallState.idle);
      return false;
    }

    _installing = true;
    _setInstallState(
      UpdateInstallState(
        stage: UpdateInstallStage.installing,
        targetVersion: pkg.version,
        receivedBytes: pkg.fileSize,
        totalBytes: pkg.fileSize,
        downloadedFilePath: pkg.filePath,
        message: pkg.platform == UpdatePlatform.windows
            ? '正在复验并启动安装程序，完成后将自动重启…'
            : '正在复验并调起系统安装器…',
      ),
    );

    try {
      final result = await _installer.installVerifiedPackage(
        pkg,
        onBeforeAppExit: onBeforeAppExit,
        beforeLaunchCheck: () => _packageMatchesAvailableUpdate(pkg),
      );
      if (_disposed) return result == UpdateLaunchResult.launched;

      if (result == UpdateLaunchResult.permissionRequired) {
        _setInstallState(
          UpdateInstallState(
            stage: UpdateInstallStage.permissionRequired,
            targetVersion: pkg.version,
            receivedBytes: pkg.fileSize,
            totalBytes: pkg.fileSize,
            downloadedFilePath: pkg.filePath,
            message:
                '请先在系统设置中允许「${AppMeta.appName}」安装应用更新，开启后返回本页会自动继续或点击「继续安装」。',
          ),
        );
        return false;
      }

      if (pkg.platform == UpdatePlatform.android) {
        // Android 调起系统包安装器后本进程仍驻留后台；切回 readyToInstall 避免返回后进度条无限转圈（P1-3）。
        _setInstallState(
          UpdateInstallState(
            stage: UpdateInstallStage.readyToInstall,
            targetVersion: pkg.version,
            receivedBytes: pkg.fileSize,
            totalBytes: pkg.fileSize,
            downloadedFilePath: pkg.filePath,
            message: '已调起 Android 系统安装器，请按系统提示完成更新（若不小心返回，可点击下方「重新调起安装」）。',
          ),
        );
        return true;
      }

      _setInstallState(
        UpdateInstallState(
          stage: UpdateInstallStage.installing,
          targetVersion: pkg.version,
          receivedBytes: pkg.fileSize,
          totalBytes: pkg.fileSize,
          downloadedFilePath: pkg.filePath,
          message: '官方安装程序已启动，软件即将自动关闭并重启升级…',
        ),
      );
      return true;
    } on UpdateInstallException catch (e) {
      if (_disposed) return false;
      if (e.staleTarget) {
        _verifiedPackage = null;
        _setInstallState(UpdateInstallState.idle);
        return false;
      }
      if (e.message.contains('复验失败')) {
        _verifiedPackage = null;
      }
      _setInstallState(
        UpdateInstallState(
          stage: UpdateInstallStage.failed,
          targetVersion: pkg.version,
          downloadedFilePath: _verifiedPackage?.filePath,
          errorMessage: e.message,
        ),
      );
      return false;
    } catch (e) {
      if (_disposed) return false;
      _setInstallState(
        UpdateInstallState(
          stage: UpdateInstallStage.failed,
          targetVersion: pkg.version,
          downloadedFilePath: _verifiedPackage?.filePath,
          errorMessage: '启动安装失败：${LogSanitizer.sanitize(e.toString())}',
        ),
      );
      return false;
    } finally {
      _installing = false;
    }
  }

  /// 取消进行中的更新下载并重置安装状态。
  void cancelInAppUpdate() {
    _downloadGeneration += 1;
    final token = _activeCancelToken;
    _activeCancelToken = null;
    token?.cancel();
    if (_installState.stage == UpdateInstallStage.downloading ||
        _installState.stage == UpdateInstallStage.verifying ||
        _installState.stage == UpdateInstallStage.failed) {
      _setInstallState(UpdateInstallState.idle);
    }
  }

  /// 重置非忙碌态的本地更新状态（用于用户主动重新检查更新）。
  void resetInstallState() {
    if (_installState.isBusy || _installing) return;
    _verifiedPackage = null;
    if (_installState.stage != UpdateInstallStage.idle) {
      _setInstallState(UpdateInstallState.idle);
    }
  }

  /// 查询 Android 是否已授予「安装未知应用」权限。
  Future<bool> canAndroidRequestPackageInstalls() {
    return _installer.canAndroidRequestPackageInstalls();
  }

  /// Android 打开「允许安装未知应用」系统设置页。
  Future<bool> openAndroidInstallPermissionSettings() {
    return _installer.openAndroidInstallPermissionSettings();
  }

  Future<String?> _resolveExpectedSha256(
    UpdateReleaseInfo release,
    UpdateCancelToken cancelToken,
  ) async {
    final direct = release.recommendedAssetSha256?.trim().toLowerCase();
    if (UpdateInstaller.isValidSha256Hex(direct)) {
      return direct;
    }
    final checksumUrl = sanitizeAssetDownloadUrl(release.checksumAssetUrl);
    final targetName = release.recommendedAssetName;
    if (checksumUrl == null || targetName == null || targetName.isEmpty) {
      return null;
    }
    try {
      final text = await _installer.downloadTrustedText(
        checksumUrl,
        cancelToken: cancelToken,
      );
      return UpdateInstaller.parseSha256SumsText(text, targetName);
    } on UpdateInstallException catch (e) {
      if (e.cancelled || cancelToken.isCancelled) rethrow;
      return null;
    } catch (_) {
      if (cancelToken.isCancelled) {
        throw UpdateInstallException('已取消更新下载。', cancelled: true);
      }
      return null;
    }
  }

  void _invalidateStalePackageIfIdle(UpdateReleaseInfo? latest) {
    if (_installState.isBusy || _installing) return;
    final pkg = _verifiedPackage;
    if (pkg != null &&
        (latest == null || !_packageMatchesRelease(pkg, latest))) {
      _verifiedPackage = null;
      _installState = UpdateInstallState.idle;
    }
  }

  void _setInstallState(UpdateInstallState next) {
    _installState = next;
    _safeNotify();
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _downloadGeneration += 1;
    _activeCancelToken?.cancel();
    _activeCancelToken = null;
    super.dispose();
  }

  UpdateReleaseInfo? _parseLatestRelease(String rawBody) {
    final Object? decoded;
    try {
      decoded = jsonDecode(rawBody);
    } on FormatException {
      throw const FormatException('官方更新元数据不是合法 JSON。');
    }
    if (decoded is! Map) {
      throw const FormatException('官方更新元数据根节点不是对象。');
    }
    final map = Map<String, dynamic>.from(decoded);
    if (map['draft'] == true || map['prerelease'] == true) {
      // 合法 Release 对象明确表示暂无公开正式版，才视为无可用更新。
      return null;
    }
    final rawTag = map['tag_name'];
    if (rawTag is! String) {
      throw const FormatException('官方更新元数据缺少字符串 tag_name。');
    }
    final tagName = rawTag.trim();
    final version = normalizeVersion(tagName);
    if (version.isEmpty) {
      throw const FormatException('官方更新元数据缺少有效 tag_name。');
    }

    final titleRaw = map['name']?.toString().trim() ?? '';
    final title = titleRaw.isEmpty ? tagName : titleRaw;
    var notes = HtmlSanitizer.toPlainText(map['body']?.toString());
    if (notes.length > maxNotesLength) {
      notes = '${notes.substring(0, maxNotesLength)}…';
    }
    final pageUrl = sanitizeReleasePageUrl(map['html_url']?.toString());
    final publishedAt = DateTime.tryParse(
      map['published_at']?.toString() ?? '',
    );

    String? assetName;
    String? assetUrl;
    int? assetSize;
    String? assetSha256;
    String? checksumAssetUrl;
    final preferredSuffix = _preferredAssetSuffix;
    final rawAssets = map['assets'];
    if (rawAssets is List) {
      for (final entry in rawAssets) {
        if (entry is! Map) continue;
        final name = entry['name']?.toString().trim() ?? '';
        final lower = name.toLowerCase();
        final url = sanitizeAssetDownloadUrl(
          entry['browser_download_url']?.toString(),
        );
        if (name.isEmpty || url == null) continue;

        if (lower == 'sha256sums.txt') {
          checksumAssetUrl ??= url;
        }
        if (assetUrl == null &&
            preferredSuffix != null &&
            lower.endsWith(preferredSuffix)) {
          assetName = name;
          assetUrl = url;
          final rawSize = entry['size'];
          if (rawSize is int && rawSize > 0) {
            assetSize = rawSize;
          }
          assetSha256 = UpdateInstaller.parseGithubAssetDigest(
            entry['digest']?.toString(),
          );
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
      recommendedAssetSize: assetSize,
      recommendedAssetSha256: assetSha256,
      checksumAssetUrl: checksumAssetUrl,
    );
  }
}
