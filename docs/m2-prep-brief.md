> **总控验收结论：✅ 9.7/10 通过（2026-12-24，任务单号 AGY-20261224-M2PREP）**
>
> **总控补充编码红线（M2 必守）**：
> 1. **内核级防 ile:// 注入**：media_kit 默认 PlayerConfiguration.protocolWhitelist 含 ile 和 data，远程播放场景必须显式收紧为 ['tcp', 'tls', 'http', 'https', 'crypto']，防止恶意 .m3u8 借 libmpv 读取本地文件。
> 2. **HTTP 3xx 重定向二次校验（防 SSRF 绕过）**：禁用自动重定向或逐跳校验 Location 目标地址，每一跳都必须重新通过 SecurityGuard（防止公网 URL 通过 302 跳转到 127.0.0.1 / 192.168.x.x / 169.254.169.254）。
> 3. **Windows 稳定性**：因 media_kit 1.2.6 存在 #1449（重复 Player.dispose() 引发 CoUninitialize 不成对），播放页必须复用单一 Player 实例（换片只调 open()），并在 didRequestAppExit() 中先 stop() 再 dispose()。

---
# AGY-20261224-M2PREP 交付：M2 战前侦察与安全脏数据测试集

> 依据：media_kit 1.2.6 / media_kit_video 2.0.1 源码（pub.dev 当前最新即此版本）、mpv 手册、media-kit/media-kit GitHub Issues。项目目标平台为 Windows + Android（native/libmpv 后端）。

## 板块 1：media_kit 播 HLS/M3U8 与双端高频避坑清单

### 1. 防盗链 403：透传 User-Agent / Referer
- **现象**：同一链接浏览器能播，App 里报 403 或打不开；#1113 反馈 Android 上在 `httpHeaders` 里传 `referer` 后反而播放失败。
- **原因**：`Media(url, httpHeaders: {...})` 的请求头在文件加载钩子里写入 mpv 的 `http-header-fields`，卸载时清空；mpv 另有独立的 `--referrer` 选项。请求头按 URI 缓存在 `Media` 内部，同一 URI 再次打开且不传头时会沿用上次的头（#897：头在播放期间无法动态更换）。
- **解法**：
```dart
await player.open(Media(url, httpHeaders: {
  'User-Agent': 'Mozilla/5.0',
  'Referer': 'https://example.com/',
}));
// 若 Referer 仍不生效，改用 mpv 专用属性（NativePlayer 已由 package:media_kit 导出）
final np = player.platform;
if (np is NativePlayer) {
  await np.setProperty('user-agent', 'Mozilla/5.0');
  await np.setProperty('referrer', 'https://example.com/');
}
```
头的键名统一写成 `Referer`。分片请求是否都带上这些头，需在 M2 用抓包实测【待核实】。

### 2. 弱网断流、切换清晰度卡住：缓冲与重连
- **现象**：弱网时卡在缓冲；#1295 报告 HLS 分片下载不全时直接跳到下一片（日志 `Stream ends prematurely`），画面会跳秒。
- **原因**：media_kit 默认 `network-timeout=5`（秒），`demuxer-lavf-o` 默认含 `seg_max_retry=5`；跳片问题官方尚未修复。
- **解法**：
```dart
final player = Player(configuration: const PlayerConfiguration(
  bufferSize: 64 * 1024 * 1024, // 写入 demuxer-max-bytes
));
final np = player.platform as NativePlayer;
await np.setProperty('network-timeout', '15');
await np.setProperty('cache-secs', '30');
await np.setProperty('stream-lavf-o',
    'reconnect=1,reconnect_streamed=1,reconnect_delay_max=5');
```
`reconnect*` 对 HLS 分片是否生效【待核实】，所以要在应用层兜底：监听 `player.stream.error`，出错时记下 `player.state.position`，重新 `open` 同一 `Media` 后 `seek` 回去，最多重试 3 次并退避。切换清晰度用 `player.setVideoTrack(track)`，不要销毁重建 Player；卡住时按上面的重开流程处理。

### 3. Android 切后台黑屏、音频焦点、横竖屏
- **现象**：#1198 切后台马上回来只有声音没有画面；#1200 黑屏但有声音；#1445 直播流在 Surface 重新挂载后画面一直黑；#1289 在 Flutter 3.35.7 上切后台出现 `FlutterJNI is not attached to native` 崩溃；#1395 横竖屏切换或缩放时主线程被 mpv 阻塞，导致 ANR。
- **原因**：Surface/纹理重建与解码器重新初始化之间存在竞态；直播流不可 seek，内部恢复用的 seek 会失败。
- **解法**：
  - 用 `WidgetsBindingObserver.didChangeAppLifecycleState`：进入 `paused` 时调用 `player.pause()`，回到 `resumed` 且之前在播放时调用 `player.play()`；黑屏仍在时，点播流 `seek(player.state.position)` 触发重绘，直播流则重新 `open`。
  - 保持默认 `VideoControllerConfiguration(hwdec: 'auto-safe')`，不要随意改 `vo`。
  - 横竖屏只改布局，用 `SystemChrome.setPreferredOrientations`，不要重建 `VideoController` 或 `Player`。
  - 音频焦点：在 media_kit 源码里没有找到音频焦点处理【待核实】。建议用 `audio_session` 包监听打断事件，被打断时 `pause()`。

### 4. Windows 关闭窗口时释放 Player
- **现象**：#857 反复 dispose 后偶发卡死；#1449（media_kit 1.2.6）每 dispose 一次，平台线程就多一次不成对的 `CoUninitialize`，反复几次后拖放失效，修复 PR #1479 尚未合并。Android 上也有 dispose 后数秒 SIGABRT 的报告（#1443）。
- **原因**：`dispose()` 会在返回约 5 秒后才调用 `mpv_terminate_destroy`。
- **解法**：整个播放页复用一个 Player，换片用 `open()`，不要反复创建和销毁。退出时先停再释放：
```dart
// State 混入 WidgetsBindingObserver，并在 initState 注册
@override
Future<AppExitResponse> didRequestAppExit() async {
  await player.stop();
  await player.dispose();
  return AppExitResponse.exit;
}
```
释放后不要再调用任何 Player 方法，也不要再向已销毁的页面 setState。

### 5. 野源 JSON / M3U8 常见脏格式
- **现象与处理**：
  - 文件开头带 UTF-8 BOM（`\uFEFF`）：解析前去掉，否则 `jsonDecode` 或首行 `#EXTM3U` 判断会失败。
  - `\r\n` 与 `\n` 混用：统一按 `RegExp(r'\r?\n')` 切行。
  - `code` 是字符串 `"1"`，`page`/`limit` 类型不一：一律 `toString()` 后再比较。
  - 基准 URL 自带 `?provide=vod`：追加参数时用 `&`，不能再拼 `?`。
  - 剧集之间用换行代替 `#`，末尾多出 `#`，单集省略 `标题$`：按 `#` 和换行一起切分，丢掉空段；没有 `$` 时整段当 URL，标题按序号补。
  - `vod_content` 混入 HTML 和 `<script>`：先删除 script/style 整块，再去掉标签、解码实体。
  - 整条线路都是 `.html` 播放页：标记为非直链，不交给播放器。
  - M3U 条目 URL 可能写成 `url|User-Agent=...&Referer=...`：拆出请求头，交给第 1 条的 `httpHeaders`。

### 6. 默认协议白名单包含 file（安全防线必看）
- **现象**：如果不在应用层拦截，`file://` 地址可能被直接打开。
- **原因**：`PlayerConfiguration.protocolWhitelist` 默认值为 `['udp','rtp','tcp','tls','data','file','http','https','crypto']`，包含 `file`。
- **解法**：在调用 `player.open` 之前先过 6 道防线；同时收紧白名单：
```dart
const PlayerConfiguration(protocolWhitelist: ['tcp', 'tls', 'http', 'https', 'crypto']);
```
去掉 `file` 后本地文件能否播放、`crypto` 是否为 HLS 解密所必需【待核实】，需在双端回归。

## 板块 2：M2 解析器与 6 道安全防线单元测试样例集

### 2.1 脏数据 JSON 样例
```json
{
  "code": "1",
  "msg": "数据列表",
  "page": "1",
  "pagecount": 1,
  "limit": 20,
  "total": "1",
  "list": [
    {
      "vod_id": "1001",
      "vod_name": "示例影片",
      "vod_pic": "https://example.com/pic/1001.jpg",
      "vod_content": "<p><script>alert(1)</script>正文</p>",
      "vod_play_from": "lineA$$$lineB$$$lineC",
      "vod_play_url": "第01集$https://example.com/a/01.m3u8\n第02集$https://example.com/a/02.m3u8\nhttps://example.com/a/03.m3u8#$$$https://example.com/play/1001-1.html#https://example.com/play/1001-2.html$$$第01集$https://example.com/c/01.mp4#第02集$https://example.com/c/02.mp4#"
    }
  ]
}
```
边界说明与预期：
1. `code` 为字符串 `"1"`：视为成功，正常解析 `list`。
2. 基准 URL `https://example.com/api.php/provide/vod?provide=vod`：拼详情参数后应为 `...?provide=vod&ac=detail&ids=1001`，不能出现第二个 `?`。
3. lineA 用 `\n` 分隔剧集，末尾有多余 `#`：解析出 3 集，不产生空集；第 3 集没有标题，补为“第3集”或“03”。
4. lineB 两集都是 `.html`：整条线路标记为“非直链”，列表中可隐藏或置灰，不送入播放器。
5. lineC 末尾有多余 `#`：解析出 2 集。
6. `vod_content`：输出纯文本“正文”，不含 `<script>`、`alert(1)` 和任何标签。
7. `vod_id` 为字符串：统一转成字符串保存，不抛类型异常。

### 2.2 标准 M3U / M3U8 样例
① 多条目频道列表（含空行、注释、一条带请求头的 URL）：
```
#EXTM3U x-tvg-url="https://example.com/epg.xml"

#EXTINF:-1 tvg-id="demo1" tvg-name="示例一台" tvg-logo="https://example.com/logo/1.png" group-title="央视频道",示例一台
https://example.com/live/demo1.m3u8

# 这是一行注释
#EXTINF:-1 tvg-logo="https://example.com/logo/2.png" group-title="卫视频道",示例二台
https://example.com/live/demo2.m3u8|User-Agent=DemoUA&Referer=https://example.com/
#EXTINF:-1 group-title="卫视频道",
https://example.com/live/demo3.m3u8
```
预期：识别为“片单”，共 3 条；正确读取 `group-title`、`tvg-logo`；忽略空行与 `#` 注释；第 2 条拆出 URL 与 `User-Agent`/`Referer`；第 3 条标题为空时用 URL 文件名或“未命名”补齐。

② 独立单流 HLS：
```
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:6
#EXT-X-MEDIA-SEQUENCE:0
#EXTINF:6.000,
seg0.ts
#EXTINF:6.000,
seg1.ts
#EXT-X-ENDLIST
```
预期：出现 `#EXT-X-TARGETDURATION`（或 `#EXT-X-STREAM-INF`）即判定为“单视频流”，不当成片单；直接把该 m3u8 地址作为 1 个播放项，分片相对路径按 m3u8 所在目录解析。

### 2.3 安全防御攻击拦截测试用例表

| # | 输入 | 预期判定 |
|---|------|----------|
| 1 | `file:///etc/passwd` | 拒绝（非 http/https 协议） |
| 2 | `file:///C:/Windows/win.ini` | 拒绝（非 http/https 协议） |
| 3 | `javascript:alert(1)` | 拒绝（危险协议） |
| 4 | `intent://scan/#Intent;end` | 拒绝（危险协议） |
| 5 | `cmd://calc` | 拒绝（未知/危险协议） |
| 6 | `http://127.0.0.1:8080/a.m3u8` | 拒绝（回环地址，局域网开关开启也不放行） |
| 7 | `http://localhost/a.m3u8` | 拒绝（回环地址） |
| 8 | `http://192.168.1.1/a.m3u8` | 默认拒绝；仅“允许局域网”开关开启时放行 |
| 9 | `http://10.0.0.5/a.m3u8`、`http://172.16.0.5/a.m3u8` | 同第 8 条 |
| 10 | `http://169.254.169.254/latest/meta-data` | 拒绝（链路本地/云元数据地址） |
| 11 | `https://example.com/api?token=SECRET123&ac=list` | 放行播放；日志输出脱敏为 `https://example.com/api?token=***&ac=list` |
| 12 | `https://user:pass@example.com/a.m3u8` | 放行与否按产品规则；日志中 userinfo 脱敏为 `https://***@example.com/a.m3u8` |
| 13 | `https://example.com/play/1001.html` | 标记为非直链，不送入播放器 |

Dart 单测骨架：
```dart
test('拒绝 file 协议', () {
  expect(SecurityGuard.check('file:///etc/passwd').allowed, isFalse);
});
test('日志脱敏 token', () {
  expect(LogSanitizer.sanitize('https://example.com/api?token=SECRET123&ac=list'),
      isNot(contains('SECRET123')));
});
```
`SecurityGuard` / `LogSanitizer` 为建议命名，按 M2 实际类名替换。
