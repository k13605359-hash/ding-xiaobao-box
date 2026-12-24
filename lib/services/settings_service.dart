import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/constants/app_meta.dart';

/// 应用级设置控制器（允许局域网源开关、当前激活视频源 ID）。
class AppSettingsController extends ChangeNotifier {
  bool _allowLanSources = false;
  String? _activeSourceId;
  bool _loaded = false;

  bool get allowLanSources => _allowLanSources;
  String? get activeSourceId => _activeSourceId;
  bool get loaded => _loaded;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _allowLanSources = prefs.getBool(AppMeta.allowLanPrefsKey) ?? false;
    final savedActive = prefs.getString(AppMeta.activeSourcePrefsKey);
    _activeSourceId =
        (savedActive != null && savedActive.isNotEmpty) ? savedActive : null;
    _loaded = true;
    notifyListeners();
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
}
