# V1.0 通用标准视频源数据协议规范 & 开源合规声明

> 来源：AGY 派单 #002（哈基米交付，AGY 验收 9.6/10 通过）+ AGY 总指挥补充的实战解析器补丁。
> 合规红线：纯通用标准字段解析，**严禁内置任何站点/片源链接、严禁编写特定网站爬虫/解密/Cookie 注入/绕过防护/JS 沙箱执行器**。

---

## 一、通用标准影视目录 JSON 接口协议（HTTP GET，UTF-8）

设用户配置的标准接口基准地址为 `{base_url}`（例如 `https://example.com/api/vod`）。

### 1.1 总指挥强制解析器容错补丁（编码必守）
1. **安全 URL 拼接**：禁止直接字符串拼接 `?ac=list`（防止用户填入自带参数的地址如 `api.php?provide=vod` 产生双问号）；必须用 `Uri.parse(baseUrl).replace(queryParameters: {...existing, ...added})` 合并参数。
2. **宽松 JSON 解码**：不要死卡 HTTP 响应头 `Content-Type: application/json`（部分服务端误标 `text/html`）；统一按 UTF-8 读取响应文本后直接尝试 `jsonDecode`，失败再报白话错误。
3. **数值强转容错**：所有标注 `int | string` 的字段统一用 `int.tryParse(v?.toString() ?? '') ?? 0` 解析。
4. **换行与尾部标记兼容**：剧集拆分除 `#` 外同时兼容 `\r\n` / `\n` 换行分隔；提取 URL 时只切第一个 `$`，若 URL 尾部混入多余 `$xxx` 标识需按需截断校验合法协议头。

### 1.2 通用响应顶层结构

| 字段名 | 类型 | 必填 | 说明 |
| :--- | :--- | :--- | :--- |
| `code` | `int \| string` | 是 | `1` 或 `"1"` 表示成功，其余视为业务失败 |
| `msg` | `string` | 否 | 状态说明 |
| `page` | `int \| string` | 是 | 当前页码（从 1 开始） |
| `pagecount` | `int \| string` | 是 | 总页数 |
| `limit` | `int \| string` | 是 | 每页条数（常见 20） |
| `total` | `int \| string` | 是 | 符合条件总条目数 |
| `class` | `Array<Category>` | 场景 A 必填 | 分类列表（`type_id`、`type_name`、可选 `type_pid` 默认 0） |
| `list` | `Array<VodSummary \| VodDetail>` | 是 | 影片数组，无数据时为 `[]` |

### 1.3 四大核心场景请求参数

- **场景 A（分类与分页列表）**：`ac=list&pg={page}`（或 `ac=videolist&pg={page}` 直接带封面；若未返回 `class` 则先调一次 `ac=list&pg=1` 缓存分类表）。
- **场景 B（按分类筛选）**：`ac=videolist&t={type_id}&pg={page}`（可选 `h={hours}`；不支持 `videolist` 时降级 `ac=list`）。
- **场景 C（关键词搜索）**：`ac=videolist&wd={encoded_keyword}&pg={page}`（必须 UTF-8 URL 编码；不支持 `videolist` 时降级 `ac=list`）。
- **场景 D（影片详情与选集）**：`ac=detail&ids={vod_ids}`（单个 ID 或英文逗号分隔批量 ID）。

### 1.4 影片核心字段

- **摘要字段（`VodSummary`）**：`vod_id`（必填）、`vod_name`（必填）、`type_id`（必填）、`type_name`、`vod_en`、`vod_time`、`vod_remarks`、`vod_play_from`、`vod_pic`。
- **详情扩展字段（`VodDetail`）**：`vod_blurb`、`vod_content`（需剥离 `<p>`/`<br/>` 等 HTML 标签做纯文本清洗）、`vod_year`、`vod_area`、`vod_lang`、`vod_actor`、`vod_director`、`vod_play_from`（必填）、`vod_play_url`（必填）。

### 1.5 多线路与剧集拆解规则（`List<PlaySource>`）

1. **线路层（`$$$`）**：分别按 `$$$` 拆分 `vod_play_from` 与 `vod_play_url`；缺名回退 `"线路 ${i + 1}"`，空块跳过。
2. **剧集层（`#` 或换行）**：按 `#`（及兼容 `\r\n`/`\n`）拆分，过滤空项。
3. **标题与地址层（首个 `$`）**：查找第一个 `$` 位置 `idx`：
   - `idx != -1`：`title = [0..idx]`（空则回退 `"第 ${n} 集"`），`url = [idx+1..]`；
   - `idx == -1`：整段作为 `url`，单集标题为 `"正片"`，多集回退 `"第 ${n} 集"`。
4. **直链边界过滤**：仅保留 `http://` 或 `https://` 开头的直链（V1.0 原生解码 `.m3u8` 与 `.mp4`）；非直链网页标记 `isDirectStream = false` 并提示「非标准直链，暂不支持播放」。
5. **空线路清理**：剔除清洗后无剧集的线路；全空则返回「当前影片暂无可播放直链」。

### 1.6 脱敏测试样例 JSON

```json
{
  "code": 1,
  "msg": "数据列表",
  "page": 1,
  "pagecount": 1,
  "limit": "20",
  "total": 1,
  "class": [
    { "type_id": 1, "type_pid": 0, "type_name": "纪录片" },
    { "type_id": 2, "type_pid": 0, "type_name": "公开课" }
  ],
  "list": [
    {
      "vod_id": 1001,
      "type_id": 1,
      "type_name": "纪录片",
      "vod_name": "示例开源测试影片",
      "vod_time": "2026-12-23 12:00:00",
      "vod_remarks": "全2集",
      "vod_pic": "https://example.com/covers/demo-1001.jpg",
      "vod_content": "<p>用于验证标准 JSON 目录与多线路 HLS/MP4 播放的公开测试数据。</p>",
      "vod_play_from": "hls_main$$$mp4_backup",
      "vod_play_url": "第1集$https://example.com/streams/1001/ep01.m3u8#第2集$https://example.com/streams/1001/ep02.m3u8$$$第1集$https://example.com/streams/1001/ep01.mp4#第2集$https://example.com/streams/1001/ep02.mp4"
    }
  ]
}
```

---

## 二、协议范围（v1.1+ 纯标准 JSON）

- 客户端仅接受用户导入的**标准影视目录 JSON 接口**与 **MoonTV / TVBox 批量 JSON 订阅清单**。
- 已移除独立 M3U / M3U8 片单导入入口；播放阶段仍可由标准 JSON 详情返回 `http(s)` 直链（含 HLS `.m3u8` 媒体流）。
- 旧版本地配置或备份中若残留 `m3uPlaylist` 条目，加载与导入时自动平滑忽略，不中断升级。
- 严禁 JS / JAR 爬虫插件与任意第三方脚本执行。
- 网络代理支持跟随系统、自定义 HTTP(S) 与关闭。关闭模式对接口请求强制 `DIRECT`，并对 libmpv 通过 `stream-lavf-o=http_proxy=` 覆盖进程环境变量，避免空 `http-proxy` 回落到系统代理。

---

## 三、开源合规免责声明（首次启动弹窗 & README 共用）

> 本软件为开源通用视频播放器框架，仅提供本地界面与标准 JSON 协议解析能力，不内置、不提供、不托管也不推荐任何视频源或媒体内容。所有视频源均由用户自行导入，其合法性、版权授权及观看行为产生的全部法律责任由用户自行承担。本软件严禁用于任何侵犯著作权或违反所在地法律法规的用途。继续使用即表示您已阅读并同意本声明。

---

## 四、V1.0 客户端 6 道真安全防线（M2 编码必守）

1. **纯数据解析，绝不执行外部脚本**：绝不内置 JS 沙箱，绝不使用 WebView 运行未知第三方视频源脚本；恶意源最多解析报错，不可能在本机执行代码。
2. **严格 URL 协议白名单 + 默认内网隔离**：仅放行 `http://` 与 `https://`，拒收 `file://`、`javascript:`、`intent:`、`cmd:` 等危险协议；默认拦截本机与局域网内网地址（`localhost`、`127.0.0.0/8`、`10.x`、`172.16-31.x`、`192.168.x`、`::1`、`fe80::`），仅当用户在设置中显式开启「允许局域网源」才放行。
3. **请求与解析防资源耗尽**：单次接口请求 10 秒超时、最多 3 次重定向、响应体硬上限 5 MB；`vod_content` 剥离全部 HTML 标签做纯文本清洗。
4. **最小权限与零遥测**：Android 仅保留 `INTERNET` 权限，零第三方统计/广告 SDK，所有源与观影记录 100% 留存本机。
5. **干净供应链**：全部依赖仅走官方 `pub.dev`，安装包由本人 GitHub Actions 从零编译。
6. **日志与报错脱敏**：对源 URL 查询参数中的 `token` / `key` / `auth` / `pwd` / `pass` 等敏感字段脱敏显示，分享/导出备份不夹带隐私日志。
