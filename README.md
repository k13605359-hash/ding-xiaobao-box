<div align="center">
  <img src="assets/icon/app_icon.png" alt="丁小宝盒子 Logo" width="96" height="96" />
  <h1>丁小宝盒子（DingXiaoBao Box）</h1>
  <p><strong>开源 · 纯净 · 安全优先的跨平台通用标准 JSON 协议视频播放器</strong></p>
  <p>
    <a href="https://github.com/k13605359-hash/ding-xiaobao-box/actions/workflows/build.yml"><img src="https://github.com/k13605359-hash/ding-xiaobao-box/actions/workflows/build.yml/badge.svg" alt="Build Status" /></a>
    <a href="https://github.com/k13605359-hash/ding-xiaobao-box/releases"><img src="https://img.shields.io/badge/version-v1.1.0-00A8E1" alt="Version v1.1.0" /></a>
    <img src="https://img.shields.io/badge/Flutter-3.35.7-02569B?logo=flutter" alt="Flutter 3.35.7" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-22c55e" alt="MIT License" /></a>
  </p>
</div>

---

**丁小宝盒子（DingXiaoBao Box）** 是一款基于 **Flutter `3.35.7` + `media_kit`（`libmpv`）** 从零原创构建的跨平台通用视频播放器框架。软件**不内置任何视频源**，100% 聚焦通用标准影视 JSON 目录协议与批量 JSON 订阅清单，提供影院级跨端播放体验与严格的客户端安全隔离。

## 核心特性

- **100% 聚焦标准 JSON 协议与批量订阅**（详见 [`docs/protocol-v1.md`](docs/protocol-v1.md)）
  - **单源标准分页影视 JSON 接口**：支持分类筛选、分页浏览、关键词搜索、`$$$ / # / $` 多线路选集解析，自动补全相对/`//`/`mac://` 封面地址、容错参数拼接与详情接口降级兜底。
  - **批量订阅清单导入**：支持远程链接、粘贴文本或本地 `.json` 文件，自动识别明文 JSON / Base64 / Base58 封装，兼容 MoonTV `api_site` 与 TVBox `sites`（仅保留标准 `type: 1` / `/provide/vod` 接口，自动跳过非标准与 JS/JAR 爬虫插件），内置并发测速与勾选预览。
- **亚马逊 Prime Video 风格跨端界面**
  - 桌面宽屏（`≥ 720px`）采用全宽顶部通栏导航（`首页`、`视频源` + 右上角 `搜索`、`快速切源`、`我`），无多余侧栏与废键；移动窄屏适配底部导航与带安全区的底部弹窗。
  - **默认跟随系统昼夜切换**（午夜深海蓝黑 `#00050D` 夜晚模式 + 柔和浅灰 `#F5F5F7` 白天模式）；白天模式下播放画布仍维持影院暗黑底色，视频表面零实时高斯模糊。
  - 支持软件级自定义**播放器名称与本地图标**（经 Flutter 官方 `file_selector` 一键选图，支持一键恢复默认）。
- **顺手完整的观影体验**
  - **进详情自动播放 & 4 列紧凑选集**：无历史记录自动开播首集，有记录按稳定剧集标识精准断点续播；退出详情页安全清停防跨片残影；4 列紧凑选集网格支持一键「正序 / 倒序」与自动连播下一集。
  - **本地收藏夹 & 单文件 JSON 备份**：一键收藏常看条目；支持导出/导入单个 `.json` 备份文件（兼容官方文件选择器与剪贴板），跨设备安全合并恢复。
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

> 本软件为开源通用视频播放器框架，仅提供本地界面与标准 JSON 协议解析能力，不内置、不提供、不托管也不推荐任何视频源或媒体内容。所有视频源均由用户自行导入，其合法性、版权授权及观看行为产生的全部法律责任由用户自行承担。本软件严禁用于任何侵犯著作权或违反所在地法律法规的用途。继续使用即表示您已阅读并同意本声明。

## 开源协议

本项目基于 [MIT License](LICENSE) 开源发布。
