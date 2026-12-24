<div align="center">
  <img src="assets/icon/app_icon.png" alt="丁小宝盒子 Logo" width="96" height="96" />
  <h1>丁小宝盒子（DingXiaoBao Box）</h1>
  <p><strong>开源 · 纯净 · 安全优先的跨平台通用标准协议视频播放器</strong></p>
  <p>
    <a href="https://github.com/k13605359-hash/ding-xiaobao-box/actions/workflows/build.yml"><img src="https://github.com/k13605359-hash/ding-xiaobao-box/actions/workflows/build.yml/badge.svg" alt="Build Status" /></a>
    <a href="https://github.com/k13605359-hash/ding-xiaobao-box/releases"><img src="https://img.shields.io/badge/release-v1.0.0-06b6d4" alt="Release v1.0.0" /></a>
    <img src="https://img.shields.io/badge/Flutter-3.35.7-02569B?logo=flutter" alt="Flutter 3.35.7" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-22c55e" alt="MIT License" /></a>
  </p>
</div>

---

**丁小宝盒子（DingXiaoBao Box）** 是一款基于 **Flutter `3.35.7` + `media_kit`（`libmpv`）** 从零原创构建的跨平台通用视频播放器框架。软件**不内置任何视频源**，专注为标准协议（通用分页影视 JSON 目录与 M3U / M3U8 列表）提供流畅的跨端播放体验与严格的客户端安全隔离。

## 核心特性

- **双标准协议原生解析**（详见 [`docs/protocol-v1.md`](docs/protocol-v1.md)）
  - **通用标准分页影视 JSON 接口**：支持分类筛选、分页浏览、关键词搜索与 `$$$ / # / $` 多线路选集解析，自动容错参数拼接、UTF-8 BOM 及非标准响应头。
  - **标准 M3U / M3U8 播放列表**：支持远程链接、粘贴文本与本地 `.m3u` / `.m3u8` 文件导入，自动识别多频道分组片单与独立单流 HLS 影片，支持 `|User-Agent=...&Referer=...` 请求头语法。
  - **一键直链播放**：顶部/侧栏随时输入单个 `http(s)://` `.m3u8` 或 `.mp4` 直链验证播放。
- **跨端自适应界面**
  - 桌面宽屏（`≥ 720px`）自动切换左侧 `NavigationRail` + 详情双栏布局，手机/平板窄屏切换底部 `NavigationBar`；跨断点缩放或旋转屏幕时不断播、不丢状态。
  - 支持**深色 / 浅色 / 跟随系统**三种外观主题实时切换。
- **顺手完整的观影体验**
  - **观看历史与断点续播**：每 5 秒及暂停/切集/退出时自动保存进度，重进详情页一键定位续播。
  - **自然完播自动连播**：当前集播放完毕后自动切换并播放同线路下一集（可随时开关）。
  - **本地收藏夹 & 单文件 JSON 备份**：一键收藏常看条目；支持将视频源、收藏夹、观看历史与播放偏好导出为单个 `.json` 文件或剪贴板文本，跨设备安全合并恢复。
  - **全套交互控制**：`0.5x–2.0x` 倍速切换并自动记忆偏好，移动端触屏手势 + 桌面端完整键盘快捷键。

## 客户端安全防线

针对第三方不可信视频源常见攻击面，内置多层纵深防御（零新增第三方运行时依赖）：

1. **纯数据解析，零外部代码执行**：绝不内置 JS 沙箱，绝不使用 WebView 运行第三方源脚本；影片简介剥离全部 HTML / `<script>` 标签。
2. **协议白名单与播放内核收紧**：全链路仅放行 `http://` 与 `https://`；`media_kit` 显式锁定 `protocolWhitelist: ['tcp', 'tls', 'http', 'https', 'crypto']`（禁 `file://` 读取本机文件）并强制 `ytdl=no`（封死 `mpv ytdl_hook` 注入 `CVE-2026-123095`）。
3. **默认内网隔离与 Fail-Closed DNS 校验**：默认拦截局域网地址（`10.x` / `172.16-31.x` / `192.168.x` / `fc00::/7`，可由用户在源管理显式开启），始终强制拦截回环与链路本地/云元数据地址（`localhost`、`127.0.0.0/8`、`169.254.0.0/16`、`::1`、`::7f00:1`、NAT64 `64:ff9b::/96` 及混淆进制 IPv4）。接口请求、首次播放与断流重连前均执行 **Fail-Closed DNS 解析校验**，阻断慢速 DNS 与 TTL=0 Rebinding。
4. **逐跳重定向校验与封面内存防护**：接口与封面图统一走 `SafeHttpClient`（禁止自动重定向，最多 3 跳且每一跳重验 URL 与 DNS IP；接口硬上限 5 MB、封面硬上限 3 MB），彻底弃用 `Image.network`；封面入 48 MB LRU 缓存前校验光栅图片魔数（JPEG/PNG/WEBP/GIF/BMP/ICO），负缓存带 90 秒 TTL。
5. **阻断 Windows UNC / SMB 哈希外泄**：本地 M3U 导入强制拦截 `\\server\share` / `//server/share` 等 UNC 与设备路径；JSON 备份导出自动剥离本地路径、导入严禁接受 `localFile` 源，且绝不导出/导入局域网安全开关、绝不覆盖本地已有同 ID 源。
6. **最小权限、零遥测与敏感信息脱敏**：Android 仅声明 `INTERNET` 单一权限，无任何统计/广告 SDK；日志与错误提示自动脱敏 `token` / `key` / `auth` / `pwd` / `cookie` 及 URL 账号密码。

## 安装包下载

前往 [**GitHub Releases**](https://github.com/k13605359-hash/ding-xiaobao-box/releases) 下载 `v1.0.0` 编译产物：

| 平台 | 文件名 | 适用设备与说明 |
| :--- | :--- | :--- |
| **Windows x64（安装版）** | `DingXiaoBaoBox-v1.0.0-windows-x64-setup.exe` | Windows 10 / 11 64 位，向导式安装（支持桌面快捷方式与卸载） |
| **Windows x64（便携版）** | `DingXiaoBaoBox-v1.0.0-windows-x64-portable.zip` | 免安装绿色版，解压后双击 `ding_xiaobao_box.exe` 即可运行 |
| **Android（主流 64 位）** | `DingXiaoBaoBox-v1.0.0-android-arm64-v8a.apk` | 绝大多数现代安卓手机与平板（推荐首选） |
| **Android（32 位老设备）** | `DingXiaoBaoBox-v1.0.0-android-armeabi-v7a.apk` | 早期 32 位 ARM 安卓设备或电视盒 |
| **Android（x86_64）** | `DingXiaoBaoBox-v1.0.0-android-x86_64.apk` | x86_64 架构安卓平板或桌面模拟器 |

> iOS / iPadOS 工程骨架已预留于 `ios/` 目录，计划在后续迭代补充签名打包支持。

## 快捷键与触屏手势速查

| 端别 | 操作方式 | 功能说明 |
| :--- | :--- | :--- |
| **桌面端键盘** | `Space` | 播放 / 暂停 |
| | `←` / `→`（配合 `Shift`） | 快退 / 快进 10 秒（按住 `Shift` 为 ±30 秒） |
| | `↑` / `↓` | 音量 +5% / -5%（亦支持播放器上方鼠标滚轮调音量） |
| | `M` | 静音 / 取消静音 |
| | `[` / `]` | 降低 / 提高播放倍速（`0.5x` – `2.0x`） |
| | `F` / `Esc` | 切换全屏 / 退出全屏（双击画面亦可切换全屏） |
| | `P` / `N` | 切换上一集 / 下一集 |
| **移动端触屏** | 画面左右滑动 / 双击左右侧 | 拖动调节进度 / 快退或快进 10 秒 |
| | 画面右侧上下滑动 | 调节播放音量 |
| | 长按画面 | 临时 `2.0x` 倍速加速播放（松手恢复） |

## 本地开发与构建

### 环境要求
- Flutter `3.35.7` Stable（Dart `^3.9.2`）
- Windows 编译需安装 Visual Studio 2022（含“使用 C++ 的桌面开发”工作负载）并开启系统“开发者模式”；Android 编译需 JDK 17 与 Android SDK。

### 常用命令
```bash
flutter pub get
flutter analyze
flutter test
flutter build windows --release
flutter build apk --release --split-per-abi
```

### Android 正式签名配置（可选）
工程支持开箱即编译（未配置密钥时自动回退默认签名）。如需使用自有正式签名密钥：
- **本地构建**：在 `android/key.properties`（已被 `.gitignore` 忽略）中填写 `storeFile`、`storePassword`、`keyAlias`、`keyPassword`。
- **GitHub Actions 自动签名**：在仓库 `Settings → Secrets and variables → Actions` 中添加以下 4 个 Secrets 后推送或打 Tag 即可自动启用正式签名：
  - `ANDROID_KEYSTORE_BASE64`（`.jks` 密钥库文件的 Base64 编码字符串）
  - `ANDROID_KEYSTORE_PASSWORD`
  - `ANDROID_KEY_ALIAS`
  - `ANDROID_KEY_PASSWORD`

## 开源合规免责声明

> 本软件为开源通用视频播放器框架，仅提供本地界面与标准协议（JSON / M3U / M3U8）解析能力，不内置、不提供、不托管也不推荐任何视频源或媒体内容。所有视频源均由用户自行导入，其合法性、版权授权及观看行为产生的全部法律责任由用户自行承担。本软件严禁用于任何侵犯著作权或违反所在地法律法规的用途。继续使用即表示您已阅读并同意本声明。

## 开源协议

本项目基于 [MIT License](LICENSE) 开源发布。
