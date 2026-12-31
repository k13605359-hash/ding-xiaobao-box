import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show Color, ThemeMode;
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/constants/app_meta.dart';
import '../core/network/cover_image_loader.dart';
import '../core/network/proxy_config.dart';
import '../core/security/security_guard.dart';

/// 字幕字体颜色预设（高对比护眼配色）。
enum SubtitleColorPreset {
  white('纯白', 0xFFFFFFFF),
  yellow('暖黄', 0xFFFFE066),
  iceBlue('冰蓝', 0xFF9BE7FF),
  mint('柔绿', 0xFFB7F7C8);

  const SubtitleColorPreset(this.label, this.colorValue);

  final String label;
  final int colorValue;

  Color get color => Color(colorValue);

  static SubtitleColorPreset parse(String? raw) {
    return SubtitleColorPreset.values.firstWhere(
      (e) => e.name == raw,
      orElse: () => SubtitleColorPreset.white,
    );
  }
}

/// 应用外观主题预设（三套精调色板，独立于昼夜深浅模式）。
enum AppThemePreset {
  inkCinema('墨夜影院', '深炭金 · 夜间追剧'),
  warmPaper('暖纸书房', '奶油暖 · 白天护眼'),
  classic('经典青蓝', '深海青 · 原版配色');

  const AppThemePreset(this.label, this.description);

  final String label;
  final String description;

  static AppThemePreset parse(String? raw) {
    return AppThemePreset.values.firstWhere(
      (e) => e.name == raw,
      orElse: () => AppThemePreset.inkCinema,
    );
  }
}

/// 字幕底条背景透明度预设。
enum SubtitleBgOpacityPreset {
  none('无底', 0x00000000),
  light('轻底', 0x99000000),
  dark('深底', 0xDD000000);

  const SubtitleBgOpacityPreset(this.label, this.bgColorValue);

  final String label;
  final int bgColorValue;

  Color get backgroundColor => Color(bgColorValue);

  static SubtitleBgOpacityPreset parse(String? raw) {
    return SubtitleBgOpacityPreset.values.firstWhere(
      (e) => e.name == raw,
      orElse: () => SubtitleBgOpacityPreset.light,
    );
  }
}

/// 应用级设置控制器：安全开关、激活源、主题（默认跟随系统）、播放偏好及软件自身名称/图标自定义。
class AppSettingsController extends ChangeNotifier {
  AppSettingsController({Directory? iconStorageDirOverride})
      : _iconStorageDirOverride = iconStorageDirOverride;

  static const List<double> supportedSpeeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];
  static const int maxCustomNameLength = 24;
  static const int maxCustomIconBytes = 2 * 1024 * 1024;

  final Directory? _iconStorageDirOverride;

  bool _allowLanSources = false;
  String? _activeSourceId;
  ThemeMode _themeMode = ThemeMode.system;
  AppThemePreset _themePreset = AppThemePreset.inkCinema;
  bool _oledPureBlack = false;
  bool _autoPlayNext = true;
  bool _resumePlayback = true;
  double _playbackSpeed = 1.0;
  String _customAppName = '';
  String? _customAppIconPath;
  Uint8List? _customAppIconBytes;
  bool _autoCheckUpdate = true;
  String _ignoredUpdateVersion = '';
  int _lastUpdateCheckMs = 0;
  NetworkProxySettings _proxy = NetworkProxySettings.defaults;
  double _subtitleFontSize = 22;
  SubtitleColorPreset _subtitleColorPreset = SubtitleColorPreset.white;
  bool _subtitleShadowEnabled = true;
  SubtitleBgOpacityPreset _subtitleBgOpacityPreset =
      SubtitleBgOpacityPreset.light;
  bool _compatibleDecodeMode = false;
  bool _touchGesturesEnabled = true;
  Set<String> _hiddenHomeShelves = <String>{};
  bool _sidebarCollapsed = false;
  bool _loaded = false;

  bool get allowLanSources => _allowLanSources;
  String? get activeSourceId => _activeSourceId;
  ThemeMode get themeMode => _themeMode;
  AppThemePreset get themePreset => _themePreset;
  bool get oledPureBlack => _oledPureBlack;
  bool get autoPlayNext => _autoPlayNext;
  bool get resumePlayback => _resumePlayback;
  double get playbackSpeed => _playbackSpeed;

  /// 用户自定义的软件名称原始值（为空表示使用默认名称）。
  String get customAppName => _customAppName;

  /// 实际显示在顶栏、标题栏与关于页的软件名称。
  String get displayAppName =>
      _customAppName.trim().isEmpty ? AppMeta.appName : _customAppName.trim();

  /// 自定义图标本机路径（仅保存在本机，绝不随备份导出）。
  String? get customAppIconPath => _customAppIconPath;

  /// 预校验后的自定义图标光栅字节（为空时展示默认内置图标）。
  Uint8List? get customAppIconBytes => _customAppIconBytes;

  bool get hasCustomBranding =>
      _customAppName.trim().isNotEmpty || _customAppIconBytes != null;

  bool get autoCheckUpdate => _autoCheckUpdate;
  String get ignoredUpdateVersion => _ignoredUpdateVersion;
  int get lastUpdateCheckMs => _lastUpdateCheckMs;
  NetworkProxySettings get proxy => _proxy;
  double get subtitleFontSize => _subtitleFontSize;
  SubtitleColorPreset get subtitleColorPreset => _subtitleColorPreset;
  bool get subtitleShadowEnabled => _subtitleShadowEnabled;
  SubtitleBgOpacityPreset get subtitleBgOpacityPreset =>
      _subtitleBgOpacityPreset;
  bool get compatibleDecodeMode => _compatibleDecodeMode;
  bool get touchGesturesEnabled => _touchGesturesEnabled;
  Set<String> get hiddenHomeShelves =>
      Set<String>.unmodifiable(_hiddenHomeShelves);
  bool isHomeShelfHidden(String channelName) =>
      _hiddenHomeShelves.contains(channelName);
  bool get sidebarCollapsed => _sidebarCollapsed;

  bool get loaded => _loaded;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _allowLanSources = prefs.getBool(AppMeta.allowLanPrefsKey) ?? false;
    final savedActive = prefs.getString(AppMeta.activeSourcePrefsKey);
    _activeSourceId =
        (savedActive != null && savedActive.isNotEmpty) ? savedActive : null;
    _themeMode = parseThemeMode(prefs.getString(AppMeta.themeModePrefsKey));
    _themePreset = AppThemePreset.parse(
      prefs.getString(AppMeta.themePresetPrefsKey),
    );
    _oledPureBlack = prefs.getBool(AppMeta.oledPureBlackPrefsKey) ?? false;
    _autoPlayNext = prefs.getBool(AppMeta.autoPlayNextPrefsKey) ?? true;
    _resumePlayback = prefs.getBool(AppMeta.resumePlaybackPrefsKey) ?? true;
    _playbackSpeed =
        normalizeSpeed(prefs.getDouble(AppMeta.playbackSpeedPrefsKey) ?? 1.0);
    _customAppName =
        _sanitizeCustomName(prefs.getString(AppMeta.customAppNamePrefsKey));
    _autoCheckUpdate = prefs.getBool(AppMeta.autoCheckUpdatePrefsKey) ?? true;
    _ignoredUpdateVersion =
        (prefs.getString(AppMeta.ignoredUpdateVersionPrefsKey) ?? '').trim();
    _lastUpdateCheckMs = prefs.getInt(AppMeta.lastUpdateCheckMsPrefsKey) ?? 0;
    _proxy = NetworkProxySettings(
      mode: NetworkProxySettings.parseMode(
        prefs.getString(AppMeta.proxyModePrefsKey),
      ),
      host: NetworkProxySettings.sanitizeHost(
        prefs.getString(AppMeta.proxyHostPrefsKey) ?? '',
      ),
      port: NetworkProxySettings.sanitizePort(
        prefs.getInt(AppMeta.proxyPortPrefsKey) ?? 0,
      ),
    );
    NetworkProxyRuntime.apply(_proxy);
    _subtitleFontSize = _normalizeSubtitleFont(
      prefs.getDouble(AppMeta.subtitleFontSizePrefsKey) ?? 22,
    );
    _subtitleColorPreset = SubtitleColorPreset.parse(
      prefs.getString(AppMeta.subtitleColorPresetPrefsKey),
    );
    _subtitleShadowEnabled =
        prefs.getBool(AppMeta.subtitleShadowEnabledPrefsKey) ?? true;
    _subtitleBgOpacityPreset = SubtitleBgOpacityPreset.parse(
      prefs.getString(AppMeta.subtitleBgOpacityPresetPrefsKey),
    );
    _compatibleDecodeMode =
        prefs.getBool(AppMeta.compatibleDecodeModePrefsKey) ?? false;
    _touchGesturesEnabled =
        prefs.getBool(AppMeta.touchGesturesEnabledPrefsKey) ?? true;
    _hiddenHomeShelves = _sanitizeHiddenShelves(
      prefs.getStringList(AppMeta.hiddenHomeShelvesPrefsKey),
    );
    _sidebarCollapsed =
        prefs.getBool(AppMeta.sidebarCollapsedPrefsKey) ?? false;

    final savedIconPath = prefs.getString(AppMeta.customAppIconPathPrefsKey);
    _customAppIconPath = null;
    _customAppIconBytes = null;
    if (savedIconPath != null &&
        savedIconPath.trim().isNotEmpty &&
        !SecurityGuard.isUncOrDevicePath(savedIconPath)) {
      try {
        final file = File(savedIconPath);
        if (await file.exists()) {
          final size = await file.length();
          if (size > 0 && size <= maxCustomIconBytes) {
            final bytes = await file.readAsBytes();
            if (CoverImageLoader.hasValidImageMagicBytes(bytes)) {
              _customAppIconPath = savedIconPath;
              _customAppIconBytes = bytes;
            }
          }
        }
      } catch (_) {
        // 图标文件丢失或损坏时安全回退默认图标。
      }
    }

    _loaded = true;
    notifyListeners();
  }

  /// 解析主题模式；未设置或无效时默认跟随系统（昼夜自动切换）。
  static ThemeMode parseThemeMode(String? raw) {
    return ThemeMode.values.firstWhere(
      (m) => m.name == raw,
      orElse: () => ThemeMode.system,
    );
  }

  static String _sanitizeCustomName(String? raw) {
    final clean = (raw ?? '')
        .replaceAll(RegExp(r'[\r\n\0]'), ' ')
        .trim();
    if (clean.isEmpty) return '';
    // 按可见字形簇截取，避免 23 汉字 + 1 表情时截断 UTF-16 代理项。
    final chars = clean.characters;
    if (chars.length <= maxCustomNameLength) {
      return clean;
    }
    return chars.take(maxCustomNameLength).toString();
  }

  /// 将任意倍速吸附到受支持的最近档位（0.5x–2.0x）。
  static double normalizeSpeed(double raw) {
    if (raw.isNaN) return 1.0;
    var best = supportedSpeeds.first;
    for (final s in supportedSpeeds) {
      if ((s - raw).abs() < (best - raw).abs()) {
        best = s;
      }
    }
    return best;
  }

  /// 在档位列表中前进/后退一档（键盘 [ ] 快捷键用）。
  static double stepSpeed(double current, int delta) {
    final idx = supportedSpeeds.indexOf(normalizeSpeed(current));
    final next = (idx + delta).clamp(0, supportedSpeeds.length - 1);
    return supportedSpeeds[next];
  }

  Future<void> setAllowLanSources(bool value) async {
    if (_allowLanSources == value) return;
    _allowLanSources = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppMeta.allowLanPrefsKey, value);
  }

  Future<void> setActiveSourceId(String? id) async {
    final normalized = (id != null && id.isNotEmpty) ? id : null;
    if (_activeSourceId == normalized) return;
    _activeSourceId = normalized;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    if (normalized == null) {
      await prefs.remove(AppMeta.activeSourcePrefsKey);
    } else {
      await prefs.setString(AppMeta.activeSourcePrefsKey, normalized);
    }
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    if (_themeMode == mode) return;
    _themeMode = mode;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppMeta.themeModePrefsKey, mode.name);
  }

  Future<void> setThemePreset(AppThemePreset preset) async {
    if (_themePreset == preset) return;
    _themePreset = preset;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppMeta.themePresetPrefsKey, preset.name);
  }

  Future<void> setOledPureBlack(bool enabled) async {
    if (_oledPureBlack == enabled) return;
    _oledPureBlack = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppMeta.oledPureBlackPrefsKey, enabled);
  }

  Future<void> setAutoPlayNext(bool value) async {
    if (_autoPlayNext == value) return;
    _autoPlayNext = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppMeta.autoPlayNextPrefsKey, value);
  }

  Future<void> setResumePlayback(bool value) async {
    if (_resumePlayback == value) return;
    _resumePlayback = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppMeta.resumePlaybackPrefsKey, value);
  }

  Future<void> setPlaybackSpeed(double value) async {
    final normalized = normalizeSpeed(value);
    if (_playbackSpeed == normalized) return;
    _playbackSpeed = normalized;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(AppMeta.playbackSpeedPrefsKey, normalized);
  }

  /// 修改软件显示名称（传入空字符串或与默认名一致时恢复默认）。
  Future<void> setCustomAppName(String value) async {
    final sanitized = _sanitizeCustomName(value);
    final stored = sanitized == AppMeta.appName ? '' : sanitized;
    if (_customAppName == stored) return;
    _customAppName = stored;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    if (stored.isEmpty) {
      await prefs.remove(AppMeta.customAppNamePrefsKey);
    } else {
      await prefs.setString(AppMeta.customAppNamePrefsKey, stored);
    }
  }

  /// 从已读取的图片字节设置软件自定义图标：
  /// - 校验 ≤ 2 MB 与真实光栅图片魔数（PNG / JPEG / WEBP / GIF / BMP / ICO）
  /// - 拷贝到应用私有目录，重启后原图移动/删除也不失效
  Future<String?> setCustomAppIconFromBytes(
    Uint8List bytes, {
    String? fileName,
  }) async {
    if (bytes.isEmpty) {
      return '所选图片文件为空，请重新选择。';
    }
    if (bytes.length > maxCustomIconBytes) {
      return '图片超过 2 MB 上限，请选择更小的 PNG / JPG / WEBP 图标。';
    }
    if (!CoverImageLoader.hasValidImageMagicBytes(bytes)) {
      return '文件不是有效的图片格式（仅支持 PNG / JPG / WEBP / GIF / BMP / ICO）。';
    }

    // 使用 Flutter 内置解码器验证首帧，避免仅有合法文件头的损坏图片覆盖现有好图标。
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      try {
        final frame = await codec.getNextFrame();
        frame.image.dispose();
      } finally {
        codec.dispose();
      }
    } catch (_) {
      return '所选图片已损坏或无法解码，已保留当前图标。';
    }

    final ext = _detectImageExtension(bytes, fileName: fileName);
    final baseDir =
        _iconStorageDirOverride ?? await getApplicationSupportDirectory();
    final brandDir = Directory('${baseDir.path}${Platform.pathSeparator}brand');
    await brandDir.create(recursive: true);

    final targetPath =
        '${brandDir.path}${Platform.pathSeparator}custom_app_icon.$ext';
    final oldPath = _customAppIconPath;
    await File(targetPath).writeAsBytes(bytes, flush: true);

    if (oldPath != null &&
        oldPath != targetPath &&
        !SecurityGuard.isUncOrDevicePath(oldPath)) {
      try {
        final oldFile = File(oldPath);
        if (await oldFile.exists()) {
          await oldFile.delete();
        }
      } catch (_) {}
    }

    _customAppIconPath = targetPath;
    _customAppIconBytes = Uint8List.fromList(bytes);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppMeta.customAppIconPathPrefsKey, targetPath);
    return null;
  }

  /// 仅清除自定义图标，恢复默认应用图标。
  Future<void> clearCustomAppIcon() async {
    final oldPath = _customAppIconPath;
    _customAppIconPath = null;
    _customAppIconBytes = null;
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(AppMeta.customAppIconPathPrefsKey);
    if (oldPath != null && !SecurityGuard.isUncOrDevicePath(oldPath)) {
      try {
        final oldFile = File(oldPath);
        if (await oldFile.exists()) {
          await oldFile.delete();
        }
      } catch (_) {}
    }
  }

  /// 一键恢复默认播放器名称与图标。
  Future<void> resetBranding() async {
    await setCustomAppName('');
    await clearCustomAppIcon();
  }

  Future<void> setAutoCheckUpdate(bool value) async {
    if (_autoCheckUpdate == value) return;
    _autoCheckUpdate = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppMeta.autoCheckUpdatePrefsKey, value);
  }

  Future<void> setIgnoredUpdateVersion(String version) async {
    final clean = version.trim();
    if (_ignoredUpdateVersion == clean) return;
    _ignoredUpdateVersion = clean;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    if (clean.isEmpty) {
      await prefs.remove(AppMeta.ignoredUpdateVersionPrefsKey);
    } else {
      await prefs.setString(AppMeta.ignoredUpdateVersionPrefsKey, clean);
    }
  }

  Future<void> setLastUpdateCheckMs(int epochMs) async {
    _lastUpdateCheckMs = epochMs;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(AppMeta.lastUpdateCheckMsPrefsKey, epochMs);
  }

  Future<void> setProxy(NetworkProxySettings settings) async {
    final sanitized = NetworkProxySettings(
      mode: settings.mode,
      host: NetworkProxySettings.sanitizeHost(settings.host),
      port: NetworkProxySettings.sanitizePort(settings.port),
    );
    _proxy = sanitized;
    NetworkProxyRuntime.apply(sanitized);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppMeta.proxyModePrefsKey, sanitized.mode.name);
    if (sanitized.host.isEmpty) {
      await prefs.remove(AppMeta.proxyHostPrefsKey);
    } else {
      await prefs.setString(AppMeta.proxyHostPrefsKey, sanitized.host);
    }
    if (sanitized.port <= 0) {
      await prefs.remove(AppMeta.proxyPortPrefsKey);
    } else {
      await prefs.setInt(AppMeta.proxyPortPrefsKey, sanitized.port);
    }
  }

  Future<void> setSubtitleFontSize(double size) async {
    final normalized = _normalizeSubtitleFont(size);
    if ((_subtitleFontSize - normalized).abs() < 0.1) return;
    _subtitleFontSize = normalized;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(AppMeta.subtitleFontSizePrefsKey, normalized);
  }

  static double _normalizeSubtitleFont(double raw) {
    if (raw.isNaN) return 22;
    if (raw <= 18) return 16;
    if (raw >= 26) return 28;
    return 22;
  }

  static String _detectImageExtension(Uint8List bytes, {String? fileName}) {
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'png';
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'jpg';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45) {
      return 'webp';
    }
    if (bytes.length >= 6 && bytes[0] == 0x47 && bytes[1] == 0x49) {
      return 'gif';
    }
    if (bytes.length >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4D) {
      return 'bmp';
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0x00 &&
        bytes[1] == 0x00 &&
        bytes[2] == 0x01 &&
        bytes[3] == 0x00) {
      return 'ico';
    }
    final lower = (fileName ?? '').toLowerCase();
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'jpg';
    if (lower.endsWith('.webp')) return 'webp';
    return 'png';
  }

  Future<void> setSubtitleColorPreset(SubtitleColorPreset preset) async {
    if (_subtitleColorPreset == preset) return;
    _subtitleColorPreset = preset;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppMeta.subtitleColorPresetPrefsKey, preset.name);
  }

  Future<void> setSubtitleShadowEnabled(bool enabled) async {
    if (_subtitleShadowEnabled == enabled) return;
    _subtitleShadowEnabled = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppMeta.subtitleShadowEnabledPrefsKey, enabled);
  }

  Future<void> setSubtitleBgOpacityPreset(
    SubtitleBgOpacityPreset preset,
  ) async {
    if (_subtitleBgOpacityPreset == preset) return;
    _subtitleBgOpacityPreset = preset;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      AppMeta.subtitleBgOpacityPresetPrefsKey,
      preset.name,
    );
  }

  Future<void> setCompatibleDecodeMode(bool enabled) async {
    if (_compatibleDecodeMode == enabled) return;
    _compatibleDecodeMode = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppMeta.compatibleDecodeModePrefsKey, enabled);
  }

  static const Set<String> _validHomeShelfNames = {
    'movies',
    'series',
    'variety',
    'anime',
  };

  static Set<String> _sanitizeHiddenShelves(Iterable<String>? raw) {
    if (raw == null) return <String>{};
    return {
      for (final item in raw)
        if (_validHomeShelfNames.contains(item.trim())) item.trim(),
    };
  }

  Future<void> setHomeShelfHidden(String channelName, bool hidden) async {
    final clean = channelName.trim();
    if (!_validHomeShelfNames.contains(clean)) return;
    final next = Set<String>.from(_hiddenHomeShelves);
    final changed = hidden ? next.add(clean) : next.remove(clean);
    if (!changed) return;
    _hiddenHomeShelves = next;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    if (next.isEmpty) {
      await prefs.remove(AppMeta.hiddenHomeShelvesPrefsKey);
    } else {
      await prefs.setStringList(
        AppMeta.hiddenHomeShelvesPrefsKey,
        next.toList()..sort(),
      );
    }
  }

  Future<void> setHiddenHomeShelves(Iterable<String> names) async {
    final next = _sanitizeHiddenShelves(names);
    if (setEquals(_hiddenHomeShelves, next)) return;
    _hiddenHomeShelves = next;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    if (next.isEmpty) {
      await prefs.remove(AppMeta.hiddenHomeShelvesPrefsKey);
    } else {
      await prefs.setStringList(
        AppMeta.hiddenHomeShelvesPrefsKey,
        next.toList()..sort(),
      );
    }
  }

  Future<void> setSidebarCollapsed(bool collapsed) async {
    if (_sidebarCollapsed == collapsed) return;
    _sidebarCollapsed = collapsed;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppMeta.sidebarCollapsedPrefsKey, collapsed);
  }

  Future<void> setTouchGesturesEnabled(bool enabled) async {
    if (_touchGesturesEnabled == enabled) return;
    _touchGesturesEnabled = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppMeta.touchGesturesEnabledPrefsKey, enabled);
  }

  /// 备份导出：包含体验偏好与自定义软件名；安全开关与本机图标路径刻意不导出。
  Map<String, dynamic> toBackupJson() => {
        'themeMode': _themeMode.name,
        'themePreset': _themePreset.name,
        'oledPureBlack': _oledPureBlack,
        'autoPlayNext': _autoPlayNext,
        'resumePlayback': _resumePlayback,
        'playbackSpeed': _playbackSpeed,
        'subtitleFontSize': _subtitleFontSize,
        'subtitleColorPreset': _subtitleColorPreset.name,
        'subtitleShadowEnabled': _subtitleShadowEnabled,
        'subtitleBgOpacityPreset': _subtitleBgOpacityPreset.name,
        'compatibleDecodeMode': _compatibleDecodeMode,
        'touchGesturesEnabled': _touchGesturesEnabled,
        'autoCheckUpdate': _autoCheckUpdate,
        if (_hiddenHomeShelves.isNotEmpty)
          'hiddenHomeShelves': _hiddenHomeShelves.toList()..sort(),
        if (_sidebarCollapsed) 'sidebarCollapsed': _sidebarCollapsed,
        if (_customAppName.isNotEmpty) 'customAppName': _customAppName,
      };

  Future<void> applyBackupJson(Map<String, dynamic> json) async {
    final theme = json['themeMode'];
    if (theme is String) {
      await setThemeMode(parseThemeMode(theme));
    }
    final themePreset = json['themePreset'];
    if (themePreset is String) {
      await setThemePreset(AppThemePreset.parse(themePreset));
    }
    final oledPureBlack = json['oledPureBlack'];
    if (oledPureBlack is bool) {
      await setOledPureBlack(oledPureBlack);
    }
    final autoNext = json['autoPlayNext'];
    if (autoNext is bool) {
      await setAutoPlayNext(autoNext);
    }
    final resume = json['resumePlayback'];
    if (resume is bool) {
      await setResumePlayback(resume);
    }
    final speed = json['playbackSpeed'];
    if (speed is num) {
      await setPlaybackSpeed(speed.toDouble());
    }
    final subFontSize = json['subtitleFontSize'];
    if (subFontSize is num) {
      await setSubtitleFontSize(subFontSize.toDouble());
    }
    final subColor = json['subtitleColorPreset'];
    if (subColor is String) {
      await setSubtitleColorPreset(SubtitleColorPreset.parse(subColor));
    }
    final subShadow = json['subtitleShadowEnabled'];
    if (subShadow is bool) {
      await setSubtitleShadowEnabled(subShadow);
    }
    final subBg = json['subtitleBgOpacityPreset'];
    if (subBg is String) {
      await setSubtitleBgOpacityPreset(SubtitleBgOpacityPreset.parse(subBg));
    }
    final compatDecode = json['compatibleDecodeMode'];
    if (compatDecode is bool) {
      await setCompatibleDecodeMode(compatDecode);
    }
    final touchGestures = json['touchGesturesEnabled'];
    if (touchGestures is bool) {
      await setTouchGesturesEnabled(touchGestures);
    }
    final autoUpdate = json['autoCheckUpdate'];
    if (autoUpdate is bool) {
      await setAutoCheckUpdate(autoUpdate);
    }
    final hiddenShelves = json['hiddenHomeShelves'];
    if (hiddenShelves is List) {
      await setHiddenHomeShelves(hiddenShelves.whereType<String>());
    }
    final collapsed = json['sidebarCollapsed'];
    if (collapsed is bool) {
      await setSidebarCollapsed(collapsed);
    }
    final brandName = json['customAppName'];
    if (brandName is String) {
      await setCustomAppName(brandName);
    }
  }
}
