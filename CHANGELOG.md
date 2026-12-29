# 更新日志（Changelog）

本项目所有重要变更均记录于此文件。版本号遵循[语义化版本 2.0.0](https://semver.org/lang/zh-CN/)。

---

## [Unreleased]

### 对标 HGhub 的核心可用能力移植（保持 Flutter + 标准 JSON 安全架构）
- 跨源聚合搜索：全部源 / 当前源 / 按标签或多选源，并发与单源超时、失败隔离、标题去重、来源与线路标注、筛选排序，以及最多 20 条搜索历史。
- 详情页一键换源与来源关联持久化，按集数/标题对齐并尽量继承断点进度。
- 片库追更、进入时/手动检查更新与红点提示；观看历史多选批量删除；备份向前兼容追更、关联、搜索历史与源标签。
- 播放器内置字幕轨切换，以及经 SafeHttpClient / 本地文件导入的 WebVTT / SRT 外部字幕。
- 设置页网络代理：跟随系统 / 自定义 HTTP(S) / 关闭，接入 SafeHttpClient 与 media_kit，安全校验保持有效。
- 视频源自定义标签，首页按标签切源与跨源最新聚合入口。
- 修正 `docs/protocol-v1.md` 中滞后的 M3U 章节，与当前纯标准 JSON 协议实现保持一致。

---

## [1.1.0] - 2026-12-28

### 视觉与交互重构（亚马逊 Prime Video 风格）
- **全新顶栏通栏架构**：桌面宽屏取消左侧边栏，升级为亚马逊 Prime Video 风格全宽顶栏（主导航仅保留 `首页` 与 `视频源`，右上角 3 个实功能入口 `搜索`、`快速切源`、`我`）；移动端采用底部导航 + 带安全区内边距的底部弹窗，彻底清零冗余与无效按钮。
- **默认跟随系统昼夜模式**：手写高对比度双主题色板（午夜深海蓝黑 `#00050D` 夜晚模式 + 柔和浅灰 `#F5F5F7` 白天模式）；白天模式下播放画布仍保持暗黑影院底色，视频表面零实时高斯模糊。
- **软件级品牌自定义**：在「我 → 修改播放器名称与图标」中支持自定义软件显示名称，并通过 Flutter 官方 `file_selector` + `path_provider` 插件一键从本地选择图片作图标（限 2 MB 且校验图片魔数，支持一键恢复默认）。
- **详情页与选集体验升级**：进入影片详情自动起播（有记录则按稳定剧集标识精准断点续播）；升级为 4 列紧凑选集网格 + 一键「正序 / 倒序」切换。
- **应用内版本更新提醒**：接入只读 GitHub Releases 最新版检查（默认启动 12 小时节流静默检查 + 手动检查按钮 + 顶栏红点提醒 + 忽略版本），严格锁定仅信任本仓库官方 Release 链接，零遥测、零新增依赖。

### 协议聚焦与批量订阅导入
- **新增批量 JSON 订阅导入**：支持远程链接、明文 JSON、Base64 / Base64URL、Base58 与本地 `.json` 文件，兼容 MoonTV `api_site` 与 TVBox `sites`（仅放行 `type: 1` / 标准 `/provide/vod` 接口，自动跳过 JS/JAR 脚本插件），内置 4 并发测速校验与勾选预览。
- **精简移除 M3U 与独立直链入口**：聚焦标准 JSON 源体验；老版本本地配置或备份中若残留 M3U 条目，升级加载与导入时自动平滑忽略不报错。

### 底层兼容、稳定性与 CI 加固
- **真实源兼容增强**：`SafeHttpClient` 与 `AppPlayerController` 启用标准浏览器 `User-Agent`；`StandardVodParser` 自动补全 `//`、相对路径与 `mac://` 封面地址；`VodService.fetchDetail` 增加 `ac=videolist` 与源内缓存降级兜底且严禁跨片错配；`SecurityGuard` 放行代理软件 IPv6 Fake-IP（`fc00::/18`）。
- **播放器状态机加固**：落地顺序停播防并发竞态、`leavePage(owner)` 彻底解决跨片尾帧/转圈残影、过滤 libmpv 软硬解回退告警防误杀正常播放、起播中保护快捷键防卡死、断流重连恢复倍速，以及非全屏下绝不误吞 `Esc` 键。
- **备份与 CI 细节收口**：`BackupService` 读写与环境变量路径补齐 UNC 拦截、`exclusive: true` 防误覆盖与毫秒级文件名，支持官方文件选择器一键导入、超 200 源完整回读、跨设备同址去重与历史/收藏重映射，以及同 ID 异址隔离防串片；`build.yml` 与 `build.gradle.kts` 补齐 Android 签名 `.properties` 特殊字符转义、UTF-8 读取、`storeFile.exists()` 核验与 `if: always()` 密钥文件清理。
- **全仓三轮深度审查收口（84/84 自动化测试）**：修复横屏小窗免责声明与首页空态滚动防溢、720px/390px/640×320 窄屏零溢出、百集长剧选集限高懒加载、切集失败保留原选中态、剧集删改重排防串进度、编辑换站点自动隔离源 ID、自定义图标首帧解码验图与按可见字符安全截断，以及 Android 更新弹窗按运行架构 `Abi` 精准匹配对应 APK。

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
