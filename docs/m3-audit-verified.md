> **大基米独立源码验真裁定（2026-12-24）：✅ 9.5/10 通过（抓出 3 项真 P1 + 4 项真 P2 + 剔除 1 项 Bot 误报）**
>
> 已逐条对照本机 D:\dev_tools\projects\ding_xiaobao_box 源码独立验真：
> - **M3 CI 状态确认**：5bc96f Run #51586350889 全绿通过（Analyze & Test 48/48 ✅、Build Android APKs 53.1 MB ✅、Build Windows x64 57.4 MB ✅）。
> - **M4 开头必修 3 项真 P1**：
>   1. **备份导入禁 localFile / 防 Windows UNC/SMB 外连泄哈希**：经实锤 ackup_service.dart:248-250 仅查后缀、od_service.dart:362-383 直接 File(path).readAsBytes()；恶意备份填入 \\attacker\share\a.m3u 可在 Windows 触发 SMB 外连泄漏 Net-NTLMv2 哈希。修：导入拒收 localFile 源、导出剔除 localFile（或剥离 localFilePath）、od_service.dart 拦截 \\ 与 // 开头的 UNC 路径。
>   2. **播放前置 DNS 改 Fail-Closed + 重连复检**：经实锤 pp_player_controller.dart:288-303 在超时/报错/空列表时返回 
ull（Fail-Open），且 L370 重连未复检 DNS。修：改 Fail-Closed，重连前复检。
>   3. **_handleCompleted 状态/代次去重 & stop() 清回调**：经实锤 pp_player_controller.dart:318-327 与 L436-448；修：stop() 清空 _onCompleted = null，_handleCompleted() 校验 !_disposed && !_manualStop && !_retrying && _completedGeneration != _openGeneration。
> - **M4 开头顺修 4 项真 P2**：
>   1. player_viewport.dart:438-518：过滤 Ctrl / Alt / Meta 修饰键，防 Ctrl+F / Ctrl+P 误触全屏/上一集。
>   2. cover_image_loader.dart:31,65-67,109-114：负缓存 _failed 改为带 90s TTL 的 Map，并在入 48 MB LRU 前校验常见图片魔数（JPEG/PNG/WEBP/GIF/BMP）。
>   3. m3u_parser.dart:191-209 & library_models.dart：仅落盘 http/https 协议封面与台标 URL。
>   4. od_detail_page.dart：页面销毁时解绑 AppPlayerController 回调，退出时干净刷新进度。
> - **大基米剔除的 1 项 Bot 误报**：代码 Bot 所报「非全屏吞 Esc」经查 player_viewport.dart:492-498 为 **FALSE**——非全屏分支本就返回 KeyEventResult.ignored，无需改动。

---
# AGY-20261224-M3AUDIT：丁小宝盒子 M3 变更深审与 CI 核验

仓库：k13605359-hash/ding-xiaobao-box（main / f02436f..a5bc96f / v0.3.0-m3，31 文件 +4842/-627）｜协同：哈基米（板块 1+总装）、代码（板块 2+3 主审）

## 板块 1：M3 CI 核验（哈基米｜GitHub 直查）
- a5bc96f 对应 Build **Run 51586350889**（12-24 20:44）， **success**：
  - Analyze & Test（159440603168）：成功；analyze 无问题，48 tests passed。
  - Build Android APKs（159441458173）：成功；DingXiaoBaoBox-Android-APKs **53,111,662 B**（arm64 34.2M/armeabi 31.0M/x86_64 38.9M）。
  - Build Windows x64（159441458292）：成功；DingXiaoBaoBox-Windows-x64 **57,390,424 B**（portable.zip 33,052,170 B/setup.exe 24,917,395 B）。
  - Publish GitHub Release（159445070518）：非 tag 跳过。
- 源码一致（代码）：与远端 a5bc96f 一致；pubspec/Manifest 未改（产物名仍 v0.1.0，M4 统一）。

## 板块 2：M2 六项整改复核（代码主审｜哈基米复核）
1. **ytdl=no**：✅ 已闭环。app_player_controller.dart L106 设置，L252/255 在首次 open（L272）前 await；重连 L370 复用。
2. **播放前置 DNS**：⚠️ 有遗漏。直链（direct_play_page.dart L32）与选集/续播/连播（vod_detail_page.dart L278）均进 openRemoteStream，但 _checkHostResolution（L213, L287-303）超时/报错返回 null 致 Fail-Open；重连 L370 未复检。
3. **封面安全加载**：✅ 已闭环。lib/ 无 Image.network/NetworkImage；CoverImageLoader（L22-23, L73-86）限 3 MB/10s，但仅拒 text/* 无魔数校验。
4. **::7f00:1 与 NAT64**：✅ 已闭环。security_guard.dart L306-319 还原 IPv4-compatible，L322-328 解包 64:ff9b::/96。
5. **防竞态序号**：✅ 已闭环。search_page（L96/117-120）、browse_page（L122/142-145）、vod_detail_page（L53/98）与 app_player_controller（_openGeneration L181/210/256/439）均覆盖。
6. **相对 tvg-logo**：⚠️ 有遗漏（P2）。m3u_parser.dart L191-209 见 hasScheme 即返回且未限 base.scheme，非 http(s) 可落盘（展示时 SafeCoverImage 拦截）。

## 板块 3：M3 新代码深审（代码主审｜哈基米复核）
未发现 P0。
1. **P1｜播放 DNS 失败/超时 Fail-Open**（双方一致）：app_player_controller.dart L213, L287-303；重连 L370 未复检（P2）。修：改 Fail-Closed，重连前复检。
2. **P1｜备份放行 localFile，Win UNC 可触发 SMB 外连**（代码判 P1，哈基米复核升 P1）：backup_service.dart L248-250 仅查后缀，vod_service.dart L362-383 直接 File(path).readAsBytes() 绕过防线。修：导入禁 localFile/UNC，导出剔除路径。
3. **P1｜_handleCompleted 缺标志校验与去重**（代码判 P1，哈基米采纳）：app_player_controller.dart L147-150, L318-327, L436-448。stop() 未清回调，异常/停止若发 completed（【未核实】）会误连播。修：stop() 清回调，验 !_manualStop && !_retrying 并按代次去重。
4. **P2｜导出含凭证/路径；历史/收藏未洗 pic 协议**（代码）：backup_service.dart L80、library_models.dart L138/209。修：去路径，tryFromJson 仅留 http(s)。
5. **P2｜封面负缓存无 TTL；未校魔数**（双方一致）：cover_image_loader.dart L31/65-67/80-86/109-114。修：加 60-120s TTL，入 48 MB LRU 前校魔数。
6. **P2｜退出未等异步刷盘；详情页未解绑回调**（代码）：app_player_controller.dart L482-496、vod_detail_page.dart L70-75/230。修：提供 await flushAndClearCallbacks()。
7. **P2｜快捷键未滤修饰键、非全屏吞 Esc、移动音量手势与滚动冲突**（代码）：player_viewport.dart L147-149/225/438-518（TextField 已放行；手势【未核实】）。修：滤 Ctrl/Alt/Meta、非全屏不吞 Esc、仅全屏开 volumeGesture。
- 已通过：备份 12 MB/不覆盖同 ID/排 allowLanSources、48 MB LRU 与合并、最后一集边界、GlobalKey 无双 Video 冲突（跨 960px【未核实】）、零新增依赖与仅 INTERNET 权限。

## 板块 4：1 轮交叉核对与优先级（哈基米总装）
- **交叉复核**：双方对 CI、M2 整改与 DNS Fail-Open 一致；代码补充 UNC/SMB 外连与 _handleCompleted 误连播路径，复核属实升 P1，并补 4 项 P2。
- **M4 前必修（3 项 P1）**：① DNS 改 Fail-Closed + 重连复检；② 备份导入禁 localFile/UNC；③ stop() 清回调 + _handleCompleted 验标志与代次去重。
- **可延后**：协议落盘收紧、封面魔数/TTL、退出刷盘解绑、快捷键/手势优化、版本号统一。
