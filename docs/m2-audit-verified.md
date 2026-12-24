> **大基米独立源码 / CVE 验真结论与裁定（2026-12-24）：✅ 9.8/10 高分通过（零造假、零投毒）**
>
> 已逐条对照本机 `D:\dev_tools\projects\ding_xiaobao_box` 源码、`D:\dev_tools\pub_cache\hosted\pub.dev\media_kit-1.2.6` 及 NVD/GitHub 官方信息独立验真：
> - **CI 状态确认**：`f02436f` Run `#51511738886` 全绿通过（`Analyze & Test` 35/35 ✅、`Build Android APKs` 52.7 MB ✅、`Build Windows x64` 57.2 MB ✅）。
> - **M3 开头必修 3 项安全加固**：
>   1. **`ytdl=no`（封死 CVE-2026-123095）**：经实锤为 2026-12 真实 mpv <0.42.0 `ytdl_hook` 换行注入漏洞（USN-9455-1），本地 `media_kit-1.2.6` 未设置 `ytdl=no`；在 `AppPlayerController._ensureInitialized()` 中增加 `await platform.setProperty('ytdl', 'no')`。
>   2. **播放直链补齐 DNS IP 校验（P1）**：`app_player_controller.dart:116-143` 仅校验 IP 字面量，未在交给 libmpv 前执行 `InternetAddress.lookup` 校验；需补齐前置 DNS 校验（注：明示 libmpv 内部 302 跟随边界）。
>   3. **封面图改走 `SafeHttpClient` + `Image.memory`（P1）**：`vod_poster_card.dart:23-24,39` 与 `vod_detail_page.dart:371-372,384` 直接使用 `Image.network` 绕过了 DNS 校验、302 逐跳校验及响应体上限；需改为通过 `SafeHttpClient` 限体积拉字节（建议上限 2–3 MB + 轻量内存缓存）后渲染。
> - **M3 开头顺修 3 项 P2 细节**：
>   1. `security_guard.dart:296-306`：同步解包 IPv4-compatible IPv6（`::x.x.x.x`，前 12 字节全 0 且非 `0.0.0.0`/`0.0.0.1`）。
>   2. 异步防竞态请求序号：`search_page.dart`、`browse_page.dart`（校验 `_selectedTypeId`）、`app_player_controller.dart`（`openRemoteStream` 代次计数）。
>   3. `m3u_parser.dart:142`：使用 `sourceUrl` 通过 `Uri.resolve` 补全相对 `tvg-logo`。
> - **已验真但理性暂缓/盯防项**：
>   - `CVE-2026-8461`（PixelSmash，FFmpeg MagicYUV 堆越界，CVSS 8.8，8.1.2 修复）与 `media_kit` Windows `#1482`/`#1484`/`#1485` 均经实锤为真实上游问题，持续盯防上游发版并在 Windows 真机测试重点观察缩放。
>   - 自定义 `connectionFactory` 防 DNS 重绑定暂缓（避免过度工程）；Android 正式签名与版本号统一（`pubspec.yaml` / `app_meta.dart` / `build.yml`）留 M4 发布收口。
---
# AGY-20261224-M2AUDIT：丁小宝盒子 M1+M2 协同二审报告

仓库：k13605359-hash/ding-xiaobao-box（main / f02436f / v0.2.0-m2）｜协同：哈基米、代码、last30days、X情报官

## 板块 1：CI 核验（哈基米｜GitHub 直查）
- 私有库可读；f02436f（12-24 12:45 UTC+8）Build **Run 51511738886** 全过（仅 Node 20 警告）：
  - Analyze & Test（Job 159194528662）：成功；analyze 无问题，test 35/35 通过。
  - Build Android APKs（Job 159195269376）：成功；DingXiaoBaoBox-Android-APKs（52,740,947 B；arm64 34.0M / armeabi 30.7M / x86_64 38.6M）。
  - Build Windows x64（Job 159195269305）：成功；DingXiaoBaoBox-Windows-x64（57,176,491 B；portable.zip 32,926,929 B / setup.exe 24,828,541 B）。
  - Publish GitHub Release：非 tag 跳过（build.yml L153）。
- 源码比对（代码）：审查范围与远端 f02436f blob 哈希全一致（范围外 installer.iss 快照不一致）。

## 板块 2：源码二审（主力：代码｜复核：哈基米）
**1. 安全防线**
- **P1｜播放直链无 DNS 校验且 libmpv 302 不受拦**（代码、哈基米）：app_player_controller.dart L116-143/183 仅验字面量，DNS 校验仅在 safe_http_client.dart L80-102；域名解析/302 至内网会被 libmpv 跟随。修：open 前复用 DNS 校验，明示边界。
- **P1｜封面 Image.network 绕过 SafeHttpClient**（代码、哈基米）：vod_poster_card.dart L23-24/39、vod_detail_page.dart L371-372/384。修：经 SafeHttpClient 限体积拉字节后 Image.memory 渲染。
- **P2｜::7f00:1 未还原 IPv4 校验**（代码）：security_guard.dart L296-306 仅还原 ::ffff:x.x.x.x，前 12 字节全 0 落入 L331 放行（OS 路由【未核实】）。修：后 4 字节交 _checkIpv4Bytes。
- **P2｜DNS 重绑定窗口**（代码、哈基米）：safe_http_client.dart L84/109 两次解析。修：用 connectionFactory 固定已校验 IP 保留 Host/SNI。
- protocolWhitelist（L64）收紧为 tcp/tls/http/https/crypto（crypto 本地文件面【未核实】）；其余无明显缺陷。

**2. 生命周期**
- **P2｜搜索竞态**（代码、哈基米）：search_page.dart L82-89/153/164，修：加请求序号并验源 ID。
- **P2｜分类竞态**（代码）：browse_page.dart L126/141/215-246 未验 _selectedTypeId，修：加请求序号。
- **P2｜切集竞态**（代码、哈基米）：app_player_controller.dart L116-188、vod_detail_page.dart L96（表现【未核实】），修：加代次计数。
- disposeOnce（L296-319）、#1449 规避及监听器释放无明显缺陷。

**3. 解析器**：**P2｜M3U 相对 tvg-logo 未补全**（代码、哈基米）：m3u_parser.dart L142/184，修：用 sourceUrl 执行 Uri.resolve。其余无明显缺陷。

**4. 跨端 UI**：无明显缺陷（代码、哈基米）。720px 由 adaptive_home_shell.dart L37/163 GlobalKey 保活；960px 重建 Video 及双 Video 共用控制器【未核实】。

**5. 依赖与权限**：零内置源、零统计 SDK、AndroidManifest.xml L2 仅 INTERNET（L7 usesCleartextTraffic=true）。
- **P2｜版本号不一致**（代码、哈基米）：app_meta.dart L5（0.2.0-m2）vs pubspec.yaml L19（0.1.0+1）/ build.yml（v0.1.0），修：以 pubspec.yaml 为真源。
- **P2｜Android release 用 debug 签名**（代码、哈基米）：android/app/build.gradle.kts L37，修：接正式签名与 Secrets。

## 板块 3：近 30 天新坑/新洞（2026-11-24 至 12-24）
**社区（last30days）**
- media-kit 均**部分受影响**：#1484（Win 切分辨率 0xC0000409 崩溃，高风险）、#1485（Win resize 漏 D3D11 内存）、#1482/PR #1499（1 字节写 MPV_FORMAT_FLAG 致假死）、#1498（Win 冷启动不调度帧卡死，低风险）、PR #1490（修 #1477/#1443，Android 销毁 SIGABRT）、#1487（缓存泄漏，低风险）、#1489（Win 高刷屏黑闪）。
- Flutter 3.35.7：无 3.35.x 新增回归（Win 崩溃属 3.50.x）；#198454 Impeller 缓存损坏【未核实】。
- FFmpeg CVE（CVE-2026-154756 / 2025-71475 / 2025-71476）：内置版本未公开，**【未核实】**。

**X 情报（X情报官）**
- CVE-2026-123095（@r3vpwnx）：mpv <0.42.0 ytdl_hook 换行注入；Win 打包 2024-10-21 旧版，是否启用 ytdl_hook **【未核实】**，建议设 ytdl=no。
- CVE-2026-8461 PixelSmash（@ToasteddWith2Ds）：FFmpeg MagicYUV 堆越界波及 mpv，内置版本 **【未核实】**。
- Flutter 3.35 compileSdk=36（@NeemiiDev）；Android .so 16 KB 页静默对齐坑（@Deep__Boda 等，2027-02-01 起 Play 拦截）：建议查 APK libmpv.so 对齐。
- 无命中：media_kit 1.2.6/2.0.1 精确版本缺陷、Flutter 3.35.x 运行时崩溃、libmpv Win 打包新坑。

## 板块 4：1 轮交叉审核与分歧汇总（哈基米总装）
1. **分歧：CVE-2026-123095 口径**【待核实/存在分歧】：X情报官（@r3vpwnx）与哈基米初稿（USN-9455-1）检出，last30days 查 NVD/GHSA/OSV 报 mpv 近 30 天为 0（疑收录口径差）。建议配 ytdl=no。
2. **消歧与互补**：last30days 仅搜 media_kit 未命中 X，X情报官扩检补齐 4 条；代码新增检出 ::7f00:1 与 browse_page 竞态，复核属实已采纳。
3. **优先项**：① 先修 2 个 P1（libmpv 前 DNS 校验 + 封面走 SafeHttpClient）并加 ytdl=no；② 实测 Win 切分辨率（#1484/#1485）、Android 退出（PR #1490）与 .so 16 KB 对齐。
