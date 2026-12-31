/// 应用基础元信息与合规声明常量。
abstract final class AppMeta {
  static const String appName = '丁小宝盒子';
  static const String appEnglishName = 'DingXiaoBao Box';
  static const String appVersion = '1.2.1';
  static const String licenseName = 'MIT License';

  static const String disclaimerPrefsKey = 'disclaimer_v1_accepted';
  static const String allowLanPrefsKey = 'security_allow_lan_sources';
  static const String sourcesPrefsKey = 'video_sources_v1';
  static const String activeSourcePrefsKey = 'active_video_source_v1';
  static const String watchHistoryPrefsKey = 'watch_history_v1';
  static const String favoritesPrefsKey = 'favorites_v1';
  static const String themeModePrefsKey = 'ui_theme_mode_v1';
  static const String themePresetPrefsKey = 'ui_theme_preset_v1';
  static const String oledPureBlackPrefsKey = 'ui_oled_pure_black_v1';
  static const String autoPlayNextPrefsKey = 'player_auto_next_v1';
  static const String resumePlaybackPrefsKey = 'player_resume_v1';
  static const String playbackSpeedPrefsKey = 'player_speed_v1';
  static const String customAppNamePrefsKey = 'brand_custom_app_name_v1';
  static const String customAppIconPathPrefsKey =
      'brand_custom_app_icon_path_v1';
  static const String autoCheckUpdatePrefsKey = 'app_auto_check_update_v1';
  static const String ignoredUpdateVersionPrefsKey =
      'app_ignored_update_version_v1';
  static const String lastUpdateCheckMsPrefsKey =
      'app_last_update_check_ms_v1';
  static const String searchHistoryPrefsKey = 'search_history_v1';
  static const String followsPrefsKey = 'follows_v1';
  static const String associationsPrefsKey = 'source_associations_v1';
  static const String proxyModePrefsKey = 'network_proxy_mode_v1';
  static const String proxyHostPrefsKey = 'network_proxy_host_v1';
  static const String proxyPortPrefsKey = 'network_proxy_port_v1';
  static const String subtitleFontSizePrefsKey = 'player_subtitle_font_v1';
  static const String subtitleColorPresetPrefsKey =
      'player_subtitle_color_preset_v1';
  static const String subtitleShadowEnabledPrefsKey =
      'player_subtitle_shadow_enabled_v1';
  static const String subtitleBgOpacityPresetPrefsKey =
      'player_subtitle_bg_opacity_preset_v1';
  static const String compatibleDecodeModePrefsKey =
      'player_compatible_decode_mode_v1';
  static const String touchGesturesEnabledPrefsKey =
      'player_touch_gestures_enabled_v1';
  static const String webDavConnectionsPrefsKey = 'webdav_connections_v1';
  static const String activeWebDavConnectionPrefsKey =
      'active_webdav_connection_v1';
  static const String hiddenHomeShelvesPrefsKey = 'ui_hidden_home_shelves_v1';
  static const String sidebarCollapsedPrefsKey = 'ui_sidebar_collapsed_v1';

  static const String repoOwner = 'k13605359-hash';
  static const String repoName = 'ding-xiaobao-box';
  static const String repoUrl = 'https://github.com/$repoOwner/$repoName';
  static const String releasesPageUrl = '$repoUrl/releases';
  static const String latestReleaseApiUrl =
      'https://api.github.com/repos/$repoOwner/$repoName/releases/latest';

  /// 标准浏览器 User-Agent，避免图片 CDN 与接口网关误拦截默认 Dart 客户端头。
  static const String defaultBrowserUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
      'AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/131.0.0.0 Safari/537.36';

  /// 开源合规免责声明。
  static const String complianceDisclaimerText =
      '本软件为开源通用视频播放器框架，仅提供本地界面与标准 JSON 协议解析能力，'
      '不内置、不提供、不托管也不推荐任何视频源或媒体内容。'
      '所有视频源均由用户自行导入，其合法性、版权授权及观看行为产生的全部法律责任由用户自行承担。'
      '本软件严禁用于任何侵犯著作权或违反所在地法律法规的用途。'
      '继续使用即表示您已阅读并同意本声明。';
}
