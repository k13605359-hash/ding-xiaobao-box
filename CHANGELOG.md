# 更新日志（Changelog）

本项目所有重要变更均记录于此文件。版本号遵循[语义化版本 2.0.0](https://semver.org/lang/zh-CN/)。

---

## [1.0.0] - 2026-12-24

首个正式开源发行版（Windows x64 安装包 / 便携版 + Android 分架构 APK）。

### 安全与稳定性加固（M3 深度二审收口）
- **阻断 Windows UNC / SMB 外连泄哈希**：`VodService` 与源管理弹窗强制拦截 `\\server\share`、`//server/share` 等 UNC 及设备路径；`BackupService` 导出自动剔除本地文件源与 `localFilePath`，导入严禁接受 `localFile` 类型源。
- **播放前置与重连 Fail-Closed DNS 校验**：`AppPlayerController` 在域名解析超时、失败或返回空列表时改为严格拒绝（Fail-Closed），并在弱网断流自动重连前复检目标 URL 与最新 DNS 解析 IP，封堵慢速 DNS 与 TTL=0 Rebinding。
- **完播连播状态机加固**：`stop()` 同步刷盘并清空播放回调；自然完播回调校验 `!_manualStop && !_retrying` 并按播放代次严格去重，彻底消除手动停止或断流重连时的误连播。
- **封面缓存与持久化协议净化**：`CoverImageLoader` 入 48 MB LRU 前强制校验光栅图片魔数（JPEG / PNG / WEBP / GIF / BMP / ICO），失败负缓存升级为 90 秒 TTL；JSON/M3U 解析器及观看历史/收藏夹模型仅落盘合法 `http`/`https` 封面与台标地址。
- **快捷键与页面生命周期优化**：桌面快捷键自动过滤 `Ctrl` / `Alt` / `Meta` 组合修饰键防误触；详情页销毁时同步刷新最新观看进度并立即解绑全局播放器回调，应用退出前等待异步进度刷盘完成。

### 发布与品牌完善
- 全新设计原创高清应用图标（适配 Windows 多尺寸 `.ico` 与安装包图标、Android Legacy + Adaptive 自适应图标、应用内导航栏与关于页徽标）。
- 全工程版本号统一为 `1.0.0+1`，GitHub Actions 支持可选 Secrets 注入 Android 正式签名并在推送 `v*` 标签时自动发布 GitHub Release。
- 补全完整开源 `README.md` 与 `CHANGELOG.md`，自动化回归测试扩充至全链路安全与交互边界。

---

## [0.3.0-m3] - 2026-12-24

### 新增
- 观看历史本地持久化、5 秒节流保存、详情页续播提示横条与一键断点续播。
- 当前剧集自然播完自动连播同线路下一集（可在详情页或设置页开关）。
- 本地收藏夹与“片库”聚合页（观看历史 + 我的收藏）。
- 单文件 JSON 备份导出与安全合并恢复（12 MB 上限、逐条 URL 协议重验、不覆盖本地同 ID 源、不导出/导入局域网安全开关）。
- `0.5x–2.0x` 播放倍速切换与记忆、移动端触屏手势、Windows 桌面全套键盘快捷键及深色/浅色/跟随系统主题切换。

### 安全加固（M2 二审闭环）
- `NativePlayer` 首播前强制写入 `ytdl=no`（阻断 `CVE-2026-123095`），切集显式覆写/清空 `user-agent` 与 `referrer`。
- 新增播放前 DNS 内网 IP 预校验、切集与页面异步请求代次防竞态。
- 新增 `CoverImageLoader` + `SafeCoverImage`，全仓清零 `Image.network`，单图硬上限 3 MB。
- `SecurityGuard` 补齐 IPv4-compatible IPv6（`::7f00:1`）与 NAT64（`64:ff9b::/96`）内嵌地址解包校验。

---

## [0.2.0-m2] - 2026-12-24

### 新增
- 接入通用标准分页影视 JSON 接口（`ac=list` / `videolist` / `detail`）与标准 M3U / M3U8 列表（链接 / 粘贴文本 / 本地文件）。
- 完成首页分类网格、关键词搜索、源管理（含连通性测试）与详情多线路选集播放闭环。
- 落地 6 道客户端真安全防线（`SecurityGuard`、`SafeHttpClient` 逐跳校验重定向防 SSRF、`HtmlSanitizer`、`LogSanitizer`、`media_kit` `protocolWhitelist` 收紧禁 `file://`）。

---

## [0.1.0-m1] - 2026-12-23

### 新增
- 初始化 `丁小宝盒子` Flutter `3.35.7` + `media_kit` 跨平台工程骨架。
- 实现首次启动阻断式开源合规免责声明、响应式跨端导航外壳与直链验证页。
- 打通 GitHub Actions `ubuntu-latest`（Android 分架构 APK）与 `windows-2022`（便携 ZIP + Inno Setup 安装包）双端自动化构建流水线。
