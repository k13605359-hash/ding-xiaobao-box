# 丁小宝盒子（DingXiaoBao Box）

[![Build](https://github.com/k13605359-hash/ding-xiaobao-box/actions/workflows/build.yml/badge.svg)](https://github.com/k13605359-hash/ding-xiaobao-box/actions/workflows/build.yml)

开源、纯净、跨平台的通用标准协议视频播放器，基于 **Flutter 3.35.7 + `media_kit`** 构建。

> 当前版本：`v0.3.0-m3`（M3 观看历史/断点续播/自动连播、收藏夹、单文件 JSON 备份、倍速/手势/快捷键、深浅主题与二审安全加固）

## 技术栈与平台策略

- **核心框架**：Flutter `3.35.7`（Stable, Dart 3.9）
- **播放内核**：`media_kit`（`libmpv` 原生跨平台解码，支持 `.m3u8` / `.mp4` 与本地视频文件）
- **V1.0 首发打包平台**：
  - **Windows x64**：安装版（`setup.exe`）与便携压缩版（`portable.zip`）
  - **Android（手机 / 平板）**：分架构 Release APK（`arm64-v8a` / `armeabi-v7a` / `x86_64`）
- **预留平台**：iOS / iPadOS 工程骨架已预留，后续按需补充签名与打包流程。

## 里程碑路线图

- [x] **M0**：立项、合规边界与通用标准数据协议定案（见 [`docs/protocol-v1.md`](docs/protocol-v1.md)）
- [x] **M1**：建仓、`丁小宝盒子` Flutter + `media_kit` 骨架、直链验证页、首次启动免责声明、GitHub Actions Windows + Android 首包自动打包
- [x] **M2**：接入通用标准分页影视 JSON 接口（`ac=list` / `videolist` / `detail`）与标准 M3U / M3U8 列表导入（URL / 粘贴内容 / 本地文件）、首页分类网格、搜索、多线路选集播放闭环及 6 道客户端真安全防线（协议白名单与内核收紧、默认内网隔离、逐跳校验重定向防 SSRF、10 秒超时/5 MB 上限、HTML 清洗、敏感参数脱敏）
- [x] **M3**：完成 M2 二审安全加固（`ytdl=no`、播放前 DNS 内网 IP 校验、封面经 `SafeHttpClient` + `Image.memory`、`::7f00:1` 解包、异步请求序号防竞态、相对 `tvg-logo` 补全），新增观看历史与断点续播、自然播完自动连播下一集、收藏夹、单文件 JSON 备份导入导出、0.5x–2.0x 倍速 / 触屏手势 / Windows 快捷键、深浅主题与设置页
- [ ] **M4**：统一版本号、Android 正式签名、原创应用图标与 `v1.0.0` 正式开源发布

## 构建产物下载

每次推送到 `main` 分支或打 `v*` 标签后，GitHub Actions 会自动运行代码检查、测试并打包上传：

- `DingXiaoBaoBox-Windows-x64`：包含 `DingXiaoBaoBox-v0.1.0-windows-x64-setup.exe` 与 `DingXiaoBaoBox-v0.1.0-windows-x64-portable.zip`
- `DingXiaoBaoBox-Android-APKs`：包含 `arm64-v8a`（主流新手机/平板）、`armeabi-v7a`、`x86_64` 安装包

## 本地开发命令

```bash
flutter pub get
flutter analyze
flutter test
flutter build windows --release
flutter build apk --release --split-per-abi
```

> 提示：Windows 本地构建包含原生插件的工程时，需在系统设置中开启“开发者模式”（Developer Mode）以支持符号链接。

## 开源合规免责声明

> 本软件为开源通用视频播放器框架，仅提供本地界面与标准协议（JSON / M3U / M3U8）解析能力，不内置、不提供、不托管也不推荐任何视频源或媒体内容。所有视频源均由用户自行导入，其合法性、版权授权及观看行为产生的全部法律责任由用户自行承担。本软件严禁用于任何侵犯著作权或违反所在地法律法规的用途。继续使用即表示您已阅读并同意本声明。

## 开源协议

本项目采用 [MIT License](LICENSE) 开源。
