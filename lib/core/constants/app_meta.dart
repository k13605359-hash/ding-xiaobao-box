/// 应用基础元信息与合规声明常量。
abstract final class AppMeta {
  static const String appName = '丁小宝盒子';
  static const String appEnglishName = 'DingXiaoBao Box';
  static const String appVersion = '0.3.0-m3';
  static const String licenseName = 'MIT License';
  static const String disclaimerPrefsKey = 'disclaimer_v1_accepted';
  static const String allowLanPrefsKey = 'security_allow_lan_sources';
  static const String sourcesPrefsKey = 'video_sources_v1';
  static const String activeSourcePrefsKey = 'active_video_source_v1';
  static const String watchHistoryPrefsKey = 'watch_history_v1';
  static const String favoritesPrefsKey = 'favorites_v1';
  static const String themeModePrefsKey = 'ui_theme_mode_v1';
  static const String autoPlayNextPrefsKey = 'player_auto_next_v1';
  static const String resumePlaybackPrefsKey = 'player_resume_v1';
  static const String playbackSpeedPrefsKey = 'player_speed_v1';
  static const String repoUrl = 'https://github.com/k13605359-hash/ding-xiaobao-box';

  /// 与 docs/protocol-v1.md 第三节保持一致的开源合规免责声明。
  static const String complianceDisclaimerText =
      '本软件为开源通用视频播放器框架，仅提供本地界面与标准协议（JSON / M3U / M3U8）解析能力，'
      '不内置、不提供、不托管也不推荐任何视频源或媒体内容。'
      '所有视频源均由用户自行导入，其合法性、版权授权及观看行为产生的全部法律责任由用户自行承担。'
      '本软件严禁用于任何侵犯著作权或违反所在地法律法规的用途。'
      '继续使用即表示您已阅读并同意本声明。';
}
