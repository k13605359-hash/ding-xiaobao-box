import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/constants/app_meta.dart';

/// 应用级设置控制器：安全开关、激活源、主题与播放偏好（全部纯本地存储）。
class AppSettingsController extends ChangeNotifier {
  static const List<double> supportedSpeeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

  bool _allowLanSources = false;
  String? _activeSourceId;
  ThemeMode _themeMode = ThemeMode.dark;
  bool _autoPlayNext = true;
  bool _resumePlayback = true;
  double _playbackSpeed = 1.0;
  bool _loaded = false;

  bool get allowLanSources => _allowLanSources;
  String? get activeSourceId => _activeSourceId;
  ThemeMode get themeMode => _themeMode;
  bool get autoPlayNext => _autoPlayNext;
  bool get resumePlayback => _resumePlayback;
  double get playbackSpeed => _playbackSpeed;
  bool get loaded => _loaded;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _allowLanSources = prefs.getBool(AppMeta.allowLanPrefsKey) ?? false;
    final savedActive = prefs.getString(AppMeta.activeSourcePrefsKey);
    _activeSourceId =
        (savedActive != null && savedActive.isNotEmpty) ? savedActive : null;
    _themeMode = parseThemeMode(prefs.getString(AppMeta.themeModePrefsKey));
    _autoPlayNext = prefs.getBool(AppMeta.autoPlayNextPrefsKey) ?? true;
    _resumePlayback = prefs.getBool(AppMeta.resumePlaybackPrefsKey) ?? true;
    _playbackSpeed =
        normalizeSpeed(prefs.getDouble(AppMeta.playbackSpeedPrefsKey) ?? 1.0);
    _loaded = true;
    notifyListeners();
  }

  static ThemeMode parseThemeMode(String? raw) {
    return ThemeMode.values.firstWhere(
      (m) => m.name == raw,
      orElse: () => ThemeMode.dark,
    );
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
    if (_allowLanSources == value) {
      return;
    }
    _allowLanSources = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppMeta.allowLanPrefsKey, value);
  }

  Future<void> setActiveSourceId(String? id) async {
    final normalized = (id != null && id.isNotEmpty) ? id : null;
    if (_activeSourceId == normalized) {
      return;
    }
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

  /// 备份导出：仅包含体验偏好；安全开关（局域网源）刻意不导出，防导入时被静默开启。
  Map<String, dynamic> toBackupJson() => {
        'themeMode': _themeMode.name,
        'autoPlayNext': _autoPlayNext,
        'resumePlayback': _resumePlayback,
        'playbackSpeed': _playbackSpeed,
      };

  Future<void> applyBackupJson(Map<String, dynamic> json) async {
    final theme = json['themeMode'];
    if (theme is String) {
      await setThemeMode(parseThemeMode(theme));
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
  }
}
