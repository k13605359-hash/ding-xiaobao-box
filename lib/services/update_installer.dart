import 'dart:async';
import 'dart:convert' show latin1;
import 'dart:io';
import 'dart:ui' show AppExitType;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../core/constants/app_meta.dart';
import '../core/network/proxy_config.dart';
import '../core/network/safe_http_client.dart';
import '../core/security/log_sanitizer.dart';
import '../core/security/security_guard.dart';
import 'update_service.dart';

/// 支持应用内下载安装的平台分类。
enum UpdatePlatform {
  windows,
  android,
  unsupported,
}

/// 触发本地安装的结果分类。
enum UpdateLaunchResult {
  /// Windows 已拉起静默安装器并准备重启；Android 已调起系统包安装器。
  launched,

  /// Android 尚未授予「安装未知应用」权限，需引导用户先开启。
  permissionRequired,
}

/// 下载进度回调。
typedef UpdateProgressCallback = void Function(
  int receivedBytes,
  int totalBytes,
);

/// OS 原生 SHA-256 计算函数签名（零手写加密算法，便于单测注入）。
typedef FileSha256Calculator = Future<String?> Function(String filePath);

/// Windows 安装器进程启动器签名（便于单测注入）。
typedef WindowsProcessLauncher = Future<void> Function(
  String executablePath,
  List<String> arguments,
);

/// 应用退出回调签名（便于单测注入）。
typedef AppExitInvoker = Future<void> Function();

/// Socket 建连钩子（便于测试验证 IP 固定拨号）。
typedef UpdateSocketConnector = Future<ConnectionTask<Socket>> Function(
  InternetAddress address,
  int port,
);

/// TLS 包装钩子（便于测试验证 SNI 与证书校验）。
typedef UpdateSecureSocketUpgrader = Future<SecureSocket> Function(
  Socket socket,
  String host,
);

/// 可取消的更新下载令牌。
class UpdateCancelToken {
  bool _cancelled = false;
  final List<VoidCallback> _listeners = [];

  bool get isCancelled => _cancelled;

  void addListener(VoidCallback listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(VoidCallback listener) {
    _listeners.remove(listener);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final snapshot = List<VoidCallback>.of(_listeners);
    _listeners.clear();
    for (final fn in snapshot) {
      try {
        fn();
      } catch (_) {}
    }
  }
}

/// 应用内更新安全异常（所有报错文本均经 LogSanitizer 脱敏）。
class UpdateInstallException implements Exception {
  UpdateInstallException(
    String message, {
    this.cancelled = false,
  }) : message = LogSanitizer.sanitize(message);

  final String message;
  final bool cancelled;

  @override
  String toString() => message;
}

/// Windows 目标安装目录与便携版探测结果。
class WindowsInstallTarget {
  const WindowsInstallTarget({
    required this.installDir,
    required this.isPortable,
  });

  /// 若当前运行目录可写且路径安全，则原地覆盖升级；否则交由 Inno Setup 使用默认用户目录。
  final String? installDir;

  /// 是否为便携绿色版（同目录不存在 `unins000.exe`）。
  final bool isPortable;
}

/// 已下载并完成完整性校验的官方安装包描述符。
class VerifiedUpdatePackage {
  const VerifiedUpdatePackage({
    required this.version,
    required this.filePath,
    required this.fileName,
    required this.fileSize,
    required this.sha256,
    required this.platform,
  });

  final String version;
  final String filePath;
  final String fileName;
  final int fileSize;
  final String sha256;
  final UpdatePlatform platform;
}

/// Android 原生 MethodChannel 桥接（FileProvider 安装、安装权限检查、MessageDigest SHA-256）。
class AndroidUpdaterBridge {
  const AndroidUpdaterBridge({
    MethodChannel? channel,
  }) : _channel = channel ?? defaultChannel;

  static const MethodChannel defaultChannel = MethodChannel(
    'com.dingxiaobao.ding_xiaobao_box/updater',
  );

  final MethodChannel _channel;

  Future<String?> getUpdateCacheDir() async {
    final res = await _channel.invokeMethod<String>('getUpdateCacheDir');
    final trimmed = res?.trim() ?? '';
    return trimmed.isEmpty ? null : trimmed;
  }

  Future<bool> canRequestPackageInstalls() async {
    final res =
        await _channel.invokeMethod<bool>('canRequestPackageInstalls');
    return res ?? false;
  }

  Future<bool> openInstallPermissionSettings() async {
    final res =
        await _channel.invokeMethod<bool>('openInstallPermissionSettings');
    return res ?? false;
  }

  Future<String?> computeSha256(String filePath) async {
    final res = await _channel.invokeMethod<String>(
      'computeSha256',
      <String, Object>{'path': filePath},
    );
    final trimmed = res?.trim().toLowerCase() ?? '';
    return UpdateInstaller.isValidSha256Hex(trimmed) ? trimmed : null;
  }

  Future<UpdateLaunchResult> installApk(String filePath) async {
    final res = await _channel.invokeMethod<String>(
      'installApk',
      <String, Object>{'path': filePath},
    );
    if (res == 'permission_required') {
      return UpdateLaunchResult.permissionRequired;
    }
    if (res == 'launched') {
      return UpdateLaunchResult.launched;
    }
    throw UpdateInstallException('调起系统安装器失败，请改用浏览器手动安装。');
  }
}

/// 安全跨平台应用内自更新下载与安装执行器（零新增第三方依赖）：
/// - 仅允许官方 GitHub Releases 初始直链及官方 CDN 域名（`github.com` / `objects.githubusercontent.com` / `release-assets.githubusercontent.com`）HTTPS 重定向；
/// - 每跳强制 `allowLan: false`、`SecurityGuard`、`NetworkProxyRuntime` 统一裁决，直连强制 Fail-Closed DNS + 固定 IP 拨号（保留 TLS SNI 与证书校验）；
/// - 200 MB 硬上限、精确体积核对、二进制魔数校验（`MZ` / `PK`）、强制 OS 原生 SHA-256 核验（Windows `System32\certutil.exe` / Android `MessageDigest`）；
/// - 写入 `.part` 临时文件并校验通过后再原子落盘；拉起安装前再次复验防止 TOCTOU 篡改。
class UpdateInstaller {
  UpdateInstaller({
    HostLookup? dnsLookup,
    HttpClient Function()? httpClientFactory,
    UpdateSocketConnector? socketConnector,
    UpdateSecureSocketUpgrader? secureSocketUpgrader,
    Future<Directory> Function()? updatesDirectoryProvider,
    FileSha256Calculator? sha256Calculator,
    WindowsProcessLauncher? windowsLauncher,
    WindowsInstallTarget Function()? windowsTargetResolver,
    AndroidUpdaterBridge? androidBridge,
    AppExitInvoker? appExiter,
    UpdatePlatform? platformOverride,
    DateTime Function()? clock,
  })  : _dnsLookup = dnsLookup ?? InternetAddress.lookup,
        _httpClientFactory = httpClientFactory ?? HttpClient.new,
        _socketConnector = socketConnector ?? Socket.startConnect,
        _secureSocketUpgrader =
            secureSocketUpgrader ??
            ((socket, host) => SecureSocket.secure(socket, host: host)),
        _updatesDirectoryProvider = updatesDirectoryProvider,
        _sha256CalculatorOverride = sha256Calculator,
        _windowsLauncher = windowsLauncher ?? _defaultWindowsLauncher,
        _windowsTargetResolver =
            windowsTargetResolver ?? detectWindowsInstallTarget,
        _androidBridge = androidBridge ?? const AndroidUpdaterBridge(),
        _appExiter = appExiter ?? _defaultAppExit,
        _platformOverride = platformOverride,
        _clock = clock ?? DateTime.now;

  static const int maxDownloadBytes = 200 * 1024 * 1024; // 200 MB 硬上限
  static const int maxRedirects = 5;
  static const Duration connectTimeout = Duration(seconds: 20);
  static const Duration chunkIdleTimeout = Duration(seconds: 30);
  static const Duration totalDownloadTimeout = Duration(minutes: 10);
  static const Duration sha256Timeout = Duration(seconds: 45);
  static const Duration _pinnedSingleAttemptTimeout = Duration(seconds: 3);

  static const Set<String> _trustedCdnHosts = {
    'objects.githubusercontent.com',
    'release-assets.githubusercontent.com',
  };

  static final RegExp _sha256HexRegex = RegExp(r'^[0-9a-fA-F]{64}$');
  static final RegExp _safeFileNameRegex = RegExp(r'^[A-Za-z0-9._-]{4,160}$');
  static final RegExp _windowsReservedDeviceRegex = RegExp(
    r'^(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)',
    caseSensitive: false,
  );

  final HostLookup _dnsLookup;
  final HttpClient Function() _httpClientFactory;
  final UpdateSocketConnector _socketConnector;
  final UpdateSecureSocketUpgrader _secureSocketUpgrader;
  final Future<Directory> Function()? _updatesDirectoryProvider;
  final FileSha256Calculator? _sha256CalculatorOverride;
  final WindowsProcessLauncher _windowsLauncher;
  final WindowsInstallTarget Function() _windowsTargetResolver;
  final AndroidUpdaterBridge _androidBridge;
  final AppExitInvoker _appExiter;
  final UpdatePlatform? _platformOverride;
  final DateTime Function() _clock;

  UpdatePlatform get currentPlatform {
    if (_platformOverride != null) return _platformOverride;
    if (kIsWeb) return UpdatePlatform.unsupported;
    if (Platform.isWindows) return UpdatePlatform.windows;
    if (Platform.isAndroid) return UpdatePlatform.android;
    return UpdatePlatform.unsupported;
  }

  bool get supportsInAppUpdate =>
      currentPlatform == UpdatePlatform.windows ||
      currentPlatform == UpdatePlatform.android;

  static bool isValidSha256Hex(String? raw) {
    if (raw == null) return false;
    return _sha256HexRegex.hasMatch(raw.trim());
  }

  /// 解析 GitHub Release API 的 `asset.digest`（格式 `sha256:<64 hex>`）。
  static String? parseGithubAssetDigest(String? raw) {
    final trimmed = (raw ?? '').trim();
    if (trimmed.isEmpty) return null;
    if (!trimmed.toLowerCase().startsWith('sha256:')) return null;
    final hex = trimmed.substring(7).trim();
    if (!isValidSha256Hex(hex)) return null;
    return hex.toLowerCase();
  }

  /// 解析官方 `SHA256SUMS.txt` 中匹配指定文件名的 64 位 SHA-256 摘要。
  static String? parseSha256SumsText(String content, String targetFileName) {
    final target = targetFileName.trim();
    if (target.isEmpty) return null;
    final lines = content.split(RegExp(r'\r?\n'));
    String? matched;
    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final m = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+)$').firstMatch(line);
      if (m == null) continue;
      final hash = m.group(1)!.toLowerCase();
      final nameRaw = m.group(2)!.trim();
      final baseName = nameRaw.split(RegExp(r'[/\\]')).last;
      if (baseName == target) {
        if (matched != null && matched != hash) {
          return null; // 同名冲突摘要，Fail-Closed
        }
        matched = hash;
      }
    }
    return matched;
  }

  /// 解析 Windows `certutil -hashfile <path> SHA256` 标准输出（兼容中英文 Windows）。
  static String? parseCertutilSha256Output(String stdoutText) {
    final matches = <String>[];
    for (final rawLine in stdoutText.split(RegExp(r'\r?\n'))) {
      final compact = rawLine.replaceAll(RegExp(r'\s+'), '');
      if (_sha256HexRegex.hasMatch(compact)) {
        matches.add(compact.toLowerCase());
      }
    }
    if (matches.length != 1) return null;
    return matches.first;
  }

  /// 校验原始重定向 URL 字符串（在 `Uri.parse` 规范化 `..` 之前即拦截路径穿越与编码变形）。
  static Uri? parseTrustedAssetRedirectUrl(String? rawUrl) {
    final trimmed = (rawUrl ?? '').trim();
    if (trimmed.isEmpty ||
        trimmed.contains('..') ||
        trimmed.toLowerCase().contains('%2e')) {
      return null;
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !isTrustedAssetRedirectUri(uri)) {
      return null;
    }
    return uri;
  }

  /// 校验重定向跳目标是否为受信任的官方 GitHub Release / GitHub CDN HTTPS 地址。
  static bool isTrustedAssetRedirectUri(Uri uri) {
    if (uri.scheme != 'https') return false;
    if (uri.userInfo.isNotEmpty) return false;
    if (uri.hasPort && uri.port != 443) return false;
    if (uri.hasFragment) return false;
    final rawPath = uri.path;
    if (rawPath.isEmpty ||
        rawPath.contains('..') ||
        rawPath.toLowerCase().contains('%2e') ||
        uri.pathSegments.any((seg) => seg == '.' || seg == '..')) {
      return false;
    }
    final host = uri.host.toLowerCase();
    if (host == 'github.com') {
      if (uri.hasQuery) return false;
      return rawPath.startsWith(
        '/${AppMeta.repoOwner}/${AppMeta.repoName}/releases/',
      );
    }
    return _trustedCdnHosts.contains(host);
  }

  /// 严格清洗并校验安装包文件名（单段安全文件名 + 平台后缀约束）。
  static String? sanitizeAssetFileName(
    String? rawName, {
    required UpdatePlatform platform,
  }) {
    final trimmed = (rawName ?? '').trim();
    if (trimmed.isEmpty) return null;
    if (!_safeFileNameRegex.hasMatch(trimmed)) return null;
    if (trimmed.contains('..') || trimmed.startsWith('.')) return null;
    if (_windowsReservedDeviceRegex.hasMatch(trimmed)) return null;
    final lower = trimmed.toLowerCase();
    if (platform == UpdatePlatform.windows && !lower.endsWith('.exe')) {
      return null;
    }
    if (platform == UpdatePlatform.android && !lower.endsWith('.apk')) {
      return null;
    }
    if (platform == UpdatePlatform.unsupported) return null;
    return trimmed;
  }

  /// 探测当前 Windows 运行实例是否为便携版及所在目录是否可写。
  static WindowsInstallTarget detectWindowsInstallTarget({
    String? executablePath,
  }) {
    final exe = (executablePath ?? Platform.resolvedExecutable).trim();
    if (exe.isEmpty) {
      return const WindowsInstallTarget(installDir: null, isPortable: false);
    }
    final dir = File(exe).parent;
    final dirPath = dir.path;
    final isPortable =
        !File('$dirPath${Platform.pathSeparator}unins000.exe').existsSync();
    if (dirPath.isEmpty ||
        dirPath.contains('"') ||
        dirPath.contains('\r') ||
        dirPath.contains('\n') ||
        dirPath.contains('\x00')) {
      return WindowsInstallTarget(installDir: null, isPortable: isPortable);
    }
    final writable = _probeDirectoryWritable(dir);
    return WindowsInstallTarget(
      installDir: writable ? dirPath : null,
      isPortable: isPortable,
    );
  }

  static bool _probeDirectoryWritable(Directory dir) {
    final probe = File(
      '${dir.path}${Platform.pathSeparator}.dxb_update_probe_$pid.tmp',
    );
    try {
      probe.writeAsBytesSync(const [0], flush: true);
      return true;
    } catch (_) {
      return false;
    } finally {
      try {
        if (probe.existsSync()) probe.deleteSync();
      } catch (_) {}
    }
  }

  /// 生成 Windows Inno Setup 静默覆盖升级并自动重启参数。
  static List<String> buildWindowsInstallerArgs(WindowsInstallTarget target) {
    final args = <String>[
      '/SP-',
      '/SILENT',
      '/CLOSEAPPLICATIONS',
      '/NORESTART',
    ];
    final dir = target.installDir?.trim() ?? '';
    if (dir.isNotEmpty &&
        !dir.contains('"') &&
        !dir.contains('\r') &&
        !dir.contains('\n') &&
        !dir.contains('\x00')) {
      args.add('/DIR=$dir');
    }
    if (target.isPortable) {
      args.add('/NOICONS');
    }
    return args;
  }

  /// 校验二进制头部魔数（Windows PE `MZ` / Android APK `PK\x03\x04`）。
  static Future<bool> verifyMagicHeader(
    File file, {
    required UpdatePlatform platform,
  }) async {
    try {
      final header = <int>[];
      await for (final chunk in file.openRead(0, 4)) {
        header.addAll(chunk);
        if (header.length >= 4) break;
      }
      if (platform == UpdatePlatform.windows) {
        return header.length >= 2 && header[0] == 0x4D && header[1] == 0x5A;
      }
      if (platform == UpdatePlatform.android) {
        return header.length >= 4 &&
            header[0] == 0x50 &&
            header[1] == 0x4B &&
            header[2] == 0x03 &&
            header[3] == 0x04;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<Directory> resolveUpdatesDirectory() async {
    if (_updatesDirectoryProvider != null) {
      final dir = await _updatesDirectoryProvider();
      if (!dir.existsSync()) {
        await dir.create(recursive: true);
      }
      return dir;
    }
    if (currentPlatform == UpdatePlatform.android) {
      final nativePath = await _androidBridge.getUpdateCacheDir();
      if (nativePath != null && nativePath.isNotEmpty) {
        final dir = Directory(nativePath);
        if (!dir.existsSync()) {
          await dir.create(recursive: true);
        }
        return dir;
      }
      final tmp = await getTemporaryDirectory();
      final dir = Directory('${tmp.path}${Platform.pathSeparator}updates');
      if (!dir.existsSync()) {
        await dir.create(recursive: true);
      }
      return dir;
    }
    final support = await getApplicationSupportDirectory();
    final dir = Directory('${support.path}${Platform.pathSeparator}updates');
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// 计算本地文件 SHA-256（完全委托 OS 原生工具，零手写加密算法）。
  Future<String?> computeFileSha256(String filePath) async {
    if (_sha256CalculatorOverride != null) {
      final raw = await _sha256CalculatorOverride(filePath);
      final normalized = raw?.trim().toLowerCase() ?? '';
      return isValidSha256Hex(normalized) ? normalized : null;
    }
    if (filePath.isEmpty ||
        filePath.contains('\r') ||
        filePath.contains('\n') ||
        filePath.contains('\x00')) {
      return null;
    }
    if (currentPlatform == UpdatePlatform.android) {
      return _androidBridge.computeSha256(filePath);
    }
    if (currentPlatform == UpdatePlatform.windows) {
      return _computeWindowsCertutilSha256(filePath);
    }
    return null;
  }

  static Future<String?> _computeWindowsCertutilSha256(String filePath) async {
    final systemRoot = (Platform.environment['SystemRoot'] ??
            Platform.environment['WINDIR'] ??
            r'C:\Windows')
        .trim();
    final certutilPath = '$systemRoot\\System32\\certutil.exe';
    if (!File(certutilPath).existsSync()) {
      return null;
    }
    Process? process;
    try {
      process = await Process.start(
        certutilPath,
        ['-hashfile', filePath, 'SHA256'],
        runInShell: false,
      );
      final stdoutFuture = latin1.decodeStream(process.stdout);
      final stderrDrain = process.stderr.drain<void>();
      final exitCode = await process.exitCode.timeout(
        sha256Timeout,
        onTimeout: () {
          process?.kill(ProcessSignal.sigkill);
          throw TimeoutException('certutil SHA-256 timeout');
        },
      );
      final stdoutText = await stdoutFuture;
      await stderrDrain;
      if (exitCode != 0) return null;
      return parseCertutilSha256Output(stdoutText);
    } catch (_) {
      try {
        process?.kill(ProcessSignal.sigkill);
      } catch (_) {}
      return null;
    }
  }

  /// 清理旧版更新包与残留 `.part` 文件（忽略被占用文件错误）。
  Future<void> cleanupStalePackages({String? keepFileName}) async {
    try {
      final dir = await resolveUpdatesDirectory();
      if (!dir.existsSync()) return;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.isEmpty
            ? ''
            : entity.uri.pathSegments.last;
        if (keepFileName != null && name == keepFileName) continue;
        if (name.endsWith('.part') ||
            name.endsWith('.exe') ||
            name.endsWith('.apk')) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  /// 下载并强制校验官方安装包（大小 + 魔数 + SHA-256），返回可直接安装的已验证包描述。
  Future<VerifiedUpdatePackage> downloadAndVerify({
    required UpdateReleaseInfo release,
    required String expectedSha256,
    required UpdateCancelToken cancelToken,
    UpdateProgressCallback? onProgress,
    VoidCallback? onVerifying,
  }) async {
    final platform = currentPlatform;
    if (platform == UpdatePlatform.unsupported) {
      throw UpdateInstallException('当前平台暂不支持应用内安装，请前往官方发布页下载。');
    }
    final safeUrl =
        UpdateService.sanitizeAssetDownloadUrl(release.recommendedAssetUrl);
    if (safeUrl == null) {
      throw UpdateInstallException('安装包链接未通过官方域名校验，已拒绝下载。');
    }
    final safeFileName = sanitizeAssetFileName(
      release.recommendedAssetName,
      platform: platform,
    );
    if (safeFileName == null) {
      throw UpdateInstallException('安装包文件名格式不符合当前平台要求，已拒绝下载。');
    }
    final normalizedSha = expectedSha256.trim().toLowerCase();
    if (!isValidSha256Hex(normalizedSha)) {
      throw UpdateInstallException('未获取到有效的官方 SHA-256 校验值，已中止自动安装。');
    }
    final expectedSize = release.recommendedAssetSize;
    if (expectedSize != null &&
        (expectedSize <= 0 || expectedSize > maxDownloadBytes)) {
      throw UpdateInstallException('安装包体积超出 200 MB 安全上限，已中止下载。');
    }

    final updatesDir = await resolveUpdatesDirectory();
    final targetPath =
        '${updatesDir.path}${Platform.pathSeparator}$safeFileName';
    final partPath = '$targetPath.part';
    final targetFile = File(targetPath);
    final partFile = File(partPath);

    // 若已存在同版本已验证完整安装包，直接复验后复用，避免重复消耗流量。
    if (targetFile.existsSync()) {
      onVerifying?.call();
      final reused = await verifyLocalPackageFile(
        filePath: targetPath,
        expectedSize: expectedSize,
        expectedSha256: normalizedSha,
        platform: platform,
        updatesDir: updatesDir,
      );
      if (cancelToken.isCancelled) {
        throw UpdateInstallException('已取消更新下载。', cancelled: true);
      }
      if (reused != null) {
        onProgress?.call(reused, reused);
        return VerifiedUpdatePackage(
          version: release.version,
          filePath: targetPath,
          fileName: safeFileName,
          fileSize: reused,
          sha256: normalizedSha,
          platform: platform,
        );
      }
      await _safeDelete(targetFile);
    }

    await cleanupStalePackages(keepFileName: safeFileName);
    await _safeDelete(partFile);

    final overallDeadline = _clock().add(totalDownloadTimeout);
    var currentUrl = safeUrl;
    int? receivedBytes;

    for (var hop = 0; hop <= maxRedirects; hop++) {
      _throwIfCancelled(cancelToken);
      final urlCheck = SecurityGuard.checkUrl(currentUrl, allowLan: false);
      if (!urlCheck.allowed || urlCheck.normalizedUri == null) {
        throw UpdateInstallException('下载跳转地址未通过安全校验：${urlCheck.message}');
      }
      final uri = urlCheck.normalizedUri!;
      if (hop == 0) {
        if (UpdateService.sanitizeAssetDownloadUrl(uri.toString()) == null) {
          throw UpdateInstallException('安装包初始地址不属于官方 GitHub 仓库。');
        }
      } else if (!isTrustedAssetRedirectUri(uri)) {
        throw UpdateInstallException('下载重定向指向非官方域名，已中止下载。');
      }

      final proxyResolution = NetworkProxyRuntime.resolveFor(uri);
      var resolvedAddresses = const <InternetAddress>[];
      if (!proxyResolution.isProxied && !SecurityGuard.isIpLiteral(uri.host)) {
        final dnsTimeout = _minDuration(
          connectTimeout,
          _remainingOverall(overallDeadline),
        );
        List<InternetAddress> addresses;
        try {
          addresses = await _dnsLookup(uri.host).timeout(dnsTimeout);
        } on TimeoutException {
          throw UpdateInstallException('解析官方下载域名超时，请检查网络连接。');
        } catch (e) {
          throw UpdateInstallException(
            '域名解析失败：${LogSanitizer.sanitize(uri.host)}',
          );
        }
        _throwIfCancelled(cancelToken);
        final ipCheck = SafeHttpClient.checkResolvedAddresses(
          addresses,
          allowLan: false,
        );
        if (!ipCheck.allowed) {
          throw UpdateInstallException('下载目标解析到非公网地址，已拦截：${ipCheck.message}');
        }
        resolvedAddresses = List<InternetAddress>.unmodifiable(addresses);
      }

      final client = _httpClientFactory();
      void abortClient() {
        try {
          client.close(force: true);
        } catch (_) {}
      }

      cancelToken.addListener(abortClient);
      try {
        try {
          client.findProxy = (_) => proxyResolution.findProxyDirective;
        } catch (e) {
          throw UpdateInstallException(
            '网络代理规则写入失败，已中止下载：${LogSanitizer.sanitize(e.toString())}',
          );
        }
        if (resolvedAddresses.isNotEmpty) {
          try {
            client.connectionFactory = (targetUri, proxyHost, proxyPort) async {
              if (proxyHost != null || !_isSameOrigin(targetUri, uri)) {
                throw UpdateInstallException('直连目标发生异常偏移，已中止下载。');
              }
              return _pinnedConnection(
                targetUri,
                resolvedAddresses,
                cancelToken,
                () => _minDuration(
                  connectTimeout,
                  _remainingOverall(overallDeadline),
                ),
              );
            };
          } catch (e) {
            throw UpdateInstallException(
              '安全连接绑定失败，已中止下载：${LogSanitizer.sanitize(e.toString())}',
            );
          }
        }
        client.autoUncompress = false;
        final connBudget = _minDuration(
          connectTimeout,
          _remainingOverall(overallDeadline),
        );
        client.connectionTimeout = connBudget;

        final request = await client.getUrl(uri).timeout(connBudget);
        request.followRedirects = false;
        request.headers.set(
          HttpHeaders.userAgentHeader,
          AppMeta.defaultBrowserUserAgent,
        );
        request.headers.set(
          HttpHeaders.acceptHeader,
          'application/octet-stream, */*',
        );

        final response = await request.close().timeout(connBudget);
        _throwIfCancelled(cancelToken);
        final statusCode = response.statusCode;

        if (_isRedirectStatus(statusCode)) {
          if (hop >= maxRedirects) {
            throw UpdateInstallException('下载重定向次数超过上限（最多 $maxRedirects 次）。');
          }
          final location =
              response.headers.value(HttpHeaders.locationHeader)?.trim() ?? '';
          if (location.isEmpty) {
            throw UpdateInstallException('服务器返回重定向（HTTP $statusCode），缺少目标地址。');
          }
          if (location.contains('..') ||
              location.toLowerCase().contains('%2e')) {
            throw UpdateInstallException('下载重定向路径包含非法穿越字符，已拦截。');
          }
          final nextUri = uri.resolve(location);
          if (!isTrustedAssetRedirectUri(nextUri)) {
            throw UpdateInstallException('下载重定向指向非官方域名，已拦截。');
          }
          currentUrl = nextUri.toString();
          continue;
        }

        if (statusCode < 200 || statusCode >= 300) {
          throw UpdateInstallException('下载官方安装包失败（HTTP $statusCode），请稍后重试。');
        }

        final headerLen = response.contentLength;
        if (headerLen > maxDownloadBytes) {
          throw UpdateInstallException('安装包体积超过 200 MB 安全上限，已中止下载。');
        }
        if (expectedSize != null &&
            headerLen > 0 &&
            headerLen != expectedSize) {
          throw UpdateInstallException('安装包响应体积与官方发布信息不一致，已中止下载。');
        }

        final reportedTotal =
            expectedSize ?? (headerLen > 0 ? headerLen : -1);
        receivedBytes = await _streamResponseToPartFile(
          response: response,
          partFile: partFile,
          reportedTotal: reportedTotal,
          expectedSize: expectedSize,
          overallDeadline: overallDeadline,
          cancelToken: cancelToken,
          onProgress: onProgress,
        );
        break;
      } on UpdateInstallException {
        await _safeDelete(partFile);
        rethrow;
      } on TimeoutException {
        await _safeDelete(partFile);
        throw UpdateInstallException('下载超时，请检查网络连接后重试。');
      } on HandshakeException {
        await _safeDelete(partFile);
        throw UpdateInstallException('HTTPS 证书校验失败，已拒绝继续下载。');
      } on TlsException {
        await _safeDelete(partFile);
        throw UpdateInstallException('安全传输握手失败，请检查系统时间或网络代理后重试。');
      } on SocketException catch (e) {
        await _safeDelete(partFile);
        if (cancelToken.isCancelled) {
          throw UpdateInstallException('已取消更新下载。', cancelled: true);
        }
        throw UpdateInstallException(
          '网络连接中断：${LogSanitizer.sanitize(e.message)}',
        );
      } catch (e) {
        await _safeDelete(partFile);
        if (cancelToken.isCancelled) {
          throw UpdateInstallException('已取消更新下载。', cancelled: true);
        }
        throw UpdateInstallException('下载安装包失败，请检查网络或改用浏览器下载。');
      } finally {
        cancelToken.removeListener(abortClient);
        abortClient();
      }
    }

    try {
      if (receivedBytes == null || receivedBytes <= 0) {
        throw UpdateInstallException('下载到的安装包为空，请重试。');
      }
      if (expectedSize != null && receivedBytes != expectedSize) {
        throw UpdateInstallException('安装包下载不完整（体积校验未通过），已自动清理，请重试。');
      }

      _throwIfCancelled(cancelToken);
      onVerifying?.call();

      final magicOk = await verifyMagicHeader(partFile, platform: platform);
      if (!magicOk) {
        throw UpdateInstallException('安装包文件头校验失败（非有效安装程序），已自动删除。');
      }

      final actualSha = await computeFileSha256(partFile.path);
      _throwIfCancelled(cancelToken);
      if (actualSha == null) {
        throw UpdateInstallException(
          '无法在当前系统上校验安装包 SHA-256，已中止自动安装，请改用浏览器核验下载。',
        );
      }
      if (actualSha.toLowerCase() != normalizedSha) {
        throw UpdateInstallException('安装包完整性校验失败（SHA-256 不匹配），已自动删除该文件。');
      }

      try {
        await _safeDelete(targetFile);
        await partFile.rename(targetPath);
      } catch (_) {
        throw UpdateInstallException('保存安装包文件失败，请检查磁盘空间或权限。');
      }
    } catch (_) {
      await _safeDelete(partFile);
      rethrow;
    }

    return VerifiedUpdatePackage(
      version: release.version,
      filePath: targetPath,
      fileName: safeFileName,
      fileSize: receivedBytes,
      sha256: normalizedSha,
      platform: platform,
    );
  }

  /// 复验本地安装包：严格校验目录归属（防路径穿越）、体积、魔数与 SHA-256；通过返回文件字节数，否则返回 null。
  Future<int?> verifyLocalPackageFile({
    required String filePath,
    required int? expectedSize,
    required String expectedSha256,
    required UpdatePlatform platform,
    Directory? updatesDir,
  }) async {
    try {
      final rootDir = updatesDir ?? await resolveUpdatesDirectory();
      final rootCanonical = rootDir.resolveSymbolicLinksSync();
      final file = File(filePath);
      if (!file.existsSync()) return null;
      final fileCanonical = file.resolveSymbolicLinksSync();
      final parentCanonical = File(fileCanonical).parent.path;
      if (!_pathsEqualForPlatform(parentCanonical, rootCanonical)) {
        return null;
      }
      final fileName = File(fileCanonical).uri.pathSegments.last;
      if (sanitizeAssetFileName(fileName, platform: platform) == null) {
        return null;
      }
      final length = await file.length();
      if (length <= 0 || length > maxDownloadBytes) return null;
      if (expectedSize != null && length != expectedSize) return null;
      if (!await verifyMagicHeader(file, platform: platform)) return null;
      final actualSha = await computeFileSha256(fileCanonical);
      if (actualSha == null ||
          actualSha.toLowerCase() != expectedSha256.trim().toLowerCase()) {
        return null;
      }
      return length;
    } catch (_) {
      return null;
    }
  }

  /// 启动本地安装流程：拉起前强制复验包完整性（防 TOCTOU）。
  Future<UpdateLaunchResult> installVerifiedPackage(
    VerifiedUpdatePackage pkg, {
    Future<void> Function()? onBeforeAppExit,
  }) async {
    final platform = currentPlatform;
    if (platform != pkg.platform || !supportsInAppUpdate) {
      throw UpdateInstallException('当前平台不支持应用内安装，请前往官方发布页下载。');
    }

    final verifiedSize = await verifyLocalPackageFile(
      filePath: pkg.filePath,
      expectedSize: pkg.fileSize,
      expectedSha256: pkg.sha256,
      platform: platform,
    );
    if (verifiedSize == null) {
      await _safeDelete(File(pkg.filePath));
      throw UpdateInstallException('安装前复验失败：安装包已变动或损坏，已自动删除，请重新下载。');
    }

    if (platform == UpdatePlatform.android) {
      final canInstall = await _androidBridge.canRequestPackageInstalls();
      if (!canInstall) {
        return UpdateLaunchResult.permissionRequired;
      }
      return _androidBridge.installApk(pkg.filePath);
    }

    // Windows：先温和停止播放/释放视频内核句柄，再脱离启动静默安装器，最后退出旧进程以便自动覆盖并重启。
    if (onBeforeAppExit != null) {
      try {
        await onBeforeAppExit();
      } catch (_) {}
    }

    final target = _windowsTargetResolver();
    final args = buildWindowsInstallerArgs(target);
    try {
      await _windowsLauncher(pkg.filePath, args);
    } catch (e) {
      throw UpdateInstallException(
        '无法启动安装程序（可能被安全软件拦截），请重试或改用浏览器手动下载：${LogSanitizer.sanitize(e.toString())}',
      );
    }

    await _appExiter();
    return UpdateLaunchResult.launched;
  }

  Future<bool> openAndroidInstallPermissionSettings() async {
    if (currentPlatform != UpdatePlatform.android) return false;
    try {
      return await _androidBridge.openInstallPermissionSettings();
    } catch (_) {
      return false;
    }
  }

  Future<int> _streamResponseToPartFile({
    required HttpClientResponse response,
    required File partFile,
    required int reportedTotal,
    required int? expectedSize,
    required DateTime overallDeadline,
    required UpdateCancelToken cancelToken,
    UpdateProgressCallback? onProgress,
  }) async {
    final sink = partFile.openWrite();
    final completer = Completer<int>();
    StreamSubscription<List<int>>? sub;
    Timer? idleTimer;
    Timer? overallTimer;
    var received = 0;
    var lastNotifiedBytes = 0;
    var finished = false;

    Future<void> fail(Object err) async {
      if (finished) return;
      finished = true;
      idleTimer?.cancel();
      overallTimer?.cancel();
      try {
        await sub?.cancel();
      } catch (_) {}
      try {
        await sink.close();
      } catch (_) {}
      if (!completer.isCompleted) {
        completer.completeError(err);
      }
    }

    void resetIdleTimer() {
      idleTimer?.cancel();
      idleTimer = Timer(chunkIdleTimeout, () {
        unawaited(fail(UpdateInstallException('下载连接长时间无响应，请重试。')));
      });
    }

    void onCancel() {
      unawaited(fail(UpdateInstallException('已取消更新下载。', cancelled: true)));
    }

    final overallLeft = _remainingOverall(overallDeadline);
    overallTimer = Timer(overallLeft, () {
      unawaited(fail(UpdateInstallException('下载总耗时超出限制，请稍后重试。')));
    });
    cancelToken.addListener(onCancel);
    resetIdleTimer();
    onProgress?.call(0, reportedTotal);

    sub = response.listen(
      (chunk) {
        if (finished) return;
        if (cancelToken.isCancelled) {
          onCancel();
          return;
        }
        resetIdleTimer();
        received += chunk.length;
        if (received > maxDownloadBytes) {
          unawaited(
            fail(UpdateInstallException('安装包体积超过 200 MB 安全上限，已中止下载。')),
          );
          return;
        }
        if (expectedSize != null && received > expectedSize) {
          unawaited(
            fail(UpdateInstallException('安装包实际体积超出官方声明，已中止下载。')),
          );
          return;
        }
        sink.add(chunk);
        if (received - lastNotifiedBytes >= 64 * 1024 ||
            (reportedTotal > 0 && received >= reportedTotal)) {
          lastNotifiedBytes = received;
          onProgress?.call(received, reportedTotal);
        }
      },
      onError: (Object error) {
        unawaited(fail(error));
      },
      onDone: () async {
        if (finished) return;
        finished = true;
        idleTimer?.cancel();
        overallTimer?.cancel();
        try {
          await sink.flush();
          await sink.close();
          onProgress?.call(received, reportedTotal);
          if (!completer.isCompleted) {
            completer.complete(received);
          }
        } catch (e) {
          if (!completer.isCompleted) {
            completer.completeError(
              UpdateInstallException('写入安装包失败，请检查磁盘空间。'),
            );
          }
        }
      },
      cancelOnError: true,
    );

    try {
      return await completer.future;
    } finally {
      cancelToken.removeListener(onCancel);
      idleTimer?.cancel();
      overallTimer.cancel();
    }
  }

  /// 交替排列 IPv6 / IPv4 地址族（保留 OS 首选在前），避免黑洞 IPv6 占满连接预算。
  static List<InternetAddress> _interleaveAddressFamilies(
    List<InternetAddress> addresses,
  ) {
    if (addresses.length <= 2) return addresses;
    final firstType = addresses.first.type;
    final primary = <InternetAddress>[];
    final secondary = <InternetAddress>[];
    for (final addr in addresses) {
      if (addr.type == firstType) {
        primary.add(addr);
      } else {
        secondary.add(addr);
      }
    }
    if (secondary.isEmpty) return addresses;
    final ordered = <InternetAddress>[];
    final maxLen = primary.length > secondary.length
        ? primary.length
        : secondary.length;
    for (var i = 0; i < maxLen; i++) {
      if (i < primary.length) ordered.add(primary[i]);
      if (i < secondary.length) ordered.add(secondary[i]);
    }
    return ordered;
  }

  ConnectionTask<Socket> _pinnedConnection(
    Uri uri,
    List<InternetAddress> addresses,
    UpdateCancelToken cancelToken,
    Duration Function() remaining,
  ) {
    final candidates = _interleaveAddressFamilies(addresses);
    ConnectionTask<Socket>? activeTask;
    Socket? activeSocket;
    var cancelled = false;

    void markCancelled() {
      cancelled = true;
      activeTask?.cancel();
      activeSocket?.destroy();
    }

    cancelToken.addListener(markCancelled);

    Future<Socket> connect() async {
      try {
        for (var i = 0; i < candidates.length; i++) {
          if (cancelled || cancelToken.isCancelled) {
            throw const SocketException('cancelled');
          }
          final address = candidates[i];
          final isLast = i == candidates.length - 1;
          final budget = remaining();
          final attemptTimeout =
              isLast || budget <= _pinnedSingleAttemptTimeout
                  ? budget
                  : _pinnedSingleAttemptTimeout;
          final attemptDeadline = _clock().add(attemptTimeout);
          Duration attemptLeft() {
            final left = attemptDeadline.difference(_clock());
            if (left <= Duration.zero) {
              throw TimeoutException('updater single-address connect');
            }
            return left;
          }

          var attemptAborted = false;
          Socket? attemptSocket;
          try {
            final startFuture = _socketConnector(
              address,
              uri.hasPort ? uri.port : 443,
            );
            unawaited(
              startFuture.then(
                (t) {
                  if (cancelled || attemptAborted) {
                    t.cancel();
                    unawaited(
                      t.socket.then((s) => s.destroy(), onError: (_) {}),
                    );
                  }
                },
                onError: (_) {},
              ),
            );
            final task = await startFuture.timeout(
              attemptLeft(),
              onTimeout: () {
                attemptAborted = true;
                throw TimeoutException('updater startConnect timeout');
              },
            );
            activeTask = task;
            unawaited(
              task.socket.then(
                (s) {
                  if (cancelled || attemptAborted) s.destroy();
                },
                onError: (_) {},
              ),
            );
            if (cancelled || cancelToken.isCancelled) {
              task.cancel();
              throw const SocketException('cancelled');
            }
            attemptSocket = await task.socket.timeout(
              attemptLeft(),
              onTimeout: () {
                attemptAborted = true;
                task.cancel();
                throw TimeoutException('updater tcp connect timeout');
              },
            );
            activeSocket = attemptSocket;
            if (cancelled || cancelToken.isCancelled) {
              throw const SocketException('cancelled');
            }
            final tlsFuture = _secureSocketUpgrader(attemptSocket, uri.host);
            unawaited(
              tlsFuture.then(
                (s) {
                  if (cancelled || attemptAborted) s.destroy();
                },
                onError: (_) {},
              ),
            );
            final secure = await tlsFuture.timeout(
              attemptLeft(),
              onTimeout: () {
                attemptAborted = true;
                attemptSocket?.destroy();
                throw TimeoutException('updater tls handshake timeout');
              },
            );
            if (cancelled || cancelToken.isCancelled) {
              secure.destroy();
              throw const SocketException('cancelled');
            }
            activeSocket = secure;
            return secure;
          } catch (e) {
            attemptAborted = true;
            attemptSocket?.destroy();
            if (cancelled || cancelToken.isCancelled || isLast) rethrow;
            if (e is HandshakeException || e is TlsException) rethrow;
          }
        }
        throw const SocketException('unable to connect to verified address');
      } finally {
        cancelToken.removeListener(markCancelled);
      }
    }

    return ConnectionTask.fromSocket(connect(), markCancelled);
  }

  static bool _isSameOrigin(Uri a, Uri b) {
    final portA = a.hasPort ? a.port : (a.scheme == 'https' ? 443 : 80);
    final portB = b.hasPort ? b.port : (b.scheme == 'https' ? 443 : 80);
    return a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
        a.host.toLowerCase() == b.host.toLowerCase() &&
        portA == portB;
  }

  static bool _pathsEqualForPlatform(String a, String b) {
    if (Platform.isWindows) {
      return a.toLowerCase() == b.toLowerCase();
    }
    return a == b;
  }

  static bool _isRedirectStatus(int code) {
    return code == 301 ||
        code == 302 ||
        code == 303 ||
        code == 307 ||
        code == 308;
  }

  static void _throwIfCancelled(UpdateCancelToken token) {
    if (token.isCancelled) {
      throw UpdateInstallException('已取消更新下载。', cancelled: true);
    }
  }

  Duration _remainingOverall(DateTime deadline) {
    final left = deadline.difference(_clock());
    if (left <= Duration.zero) {
      throw TimeoutException('overall download timeout');
    }
    return left;
  }

  static Duration _minDuration(Duration a, Duration b) => a < b ? a : b;

  static Future<void> _safeDelete(File file) async {
    try {
      if (file.existsSync()) {
        await file.delete();
      }
    } catch (_) {}
  }

  static Future<void> _defaultWindowsLauncher(
    String executablePath,
    List<String> arguments,
  ) async {
    await Process.start(
      executablePath,
      arguments,
      mode: ProcessStartMode.detached,
      runInShell: false,
    );
  }

  static Future<void> _defaultAppExit() async {
    try {
      await ServicesBinding.instance.exitApplication(AppExitType.required);
    } catch (_) {}
    // 兜底确保 Windows 进程在 Inno Setup 覆盖文件前退出释放 DLL 句柄。
    Future<void>.delayed(const Duration(milliseconds: 300), () {
      exit(0);
    });
  }
}
