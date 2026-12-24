import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/constants/app_meta.dart';
import '../../core/network/cover_image_loader.dart';
import '../../data/repositories/library_repository.dart';
import '../../data/repositories/source_repository.dart';
import '../../services/app_player_controller.dart';
import '../../services/backup_service.dart';
import '../../services/settings_service.dart';
import '../widgets/player_viewport.dart';

/// 设置与关于页：深浅主题、播放体验、单文件 JSON 备份导入导出、安全防线、快捷键说明与合规免责声明。
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.settingsController,
    required this.sourceRepository,
    required this.favoritesRepository,
    required this.historyRepository,
    required this.backupService,
    required this.playerController,
    required this.onOpenDirectPlay,
  });

  final AppSettingsController settingsController;
  final SourceRepository sourceRepository;
  final FavoritesRepository favoritesRepository;
  final WatchHistoryRepository historyRepository;
  final BackupService backupService;
  final AppPlayerController playerController;
  final VoidCallback onOpenDirectPlay;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _copyBackupJson() async {
    final jsonText = widget.backupService.exportJson();
    await Clipboard.setData(ClipboardData(text: jsonText));
    _showSnack('已复制备份 JSON 到剪贴板（${jsonText.length} 字符）。');
  }

  Future<void> _exportBackupToFile() async {
    final dir = BackupService.defaultExportDirectory() ?? '';
    final fileName = BackupService.defaultFileName(DateTime.now());
    final sep = Platform.pathSeparator;
    final defaultPath = dir.isEmpty ? fileName : '$dir$sep$fileName';

    final controller = TextEditingController(text: defaultPath);
    String? errorText;

    final savedPath = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('导出 JSON 备份文件'),
          content: SizedBox(
            width: 500,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('将视频源、收藏夹、观看历史与播放偏好导出为单个 .json 文件（不含局域网安全开关）。'),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  decoration: InputDecoration(
                    labelText: '导出文件路径（.json）',
                    border: const OutlineInputBorder(),
                    errorText: errorText,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
            FilledButton.icon(
              onPressed: () async {
                try {
                  final path =
                      await widget.backupService.exportToFile(controller.text);
                  if (context.mounted) {
                    Navigator.of(context).pop(path);
                  }
                } catch (e) {
                  setDialogState(() => errorText = e.toString());
                }
              },
              icon: const Icon(Icons.save_alt_rounded, size: 18),
              label: const Text('导出'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();

    if (savedPath != null) {
      _showSnack('备份已导出至：$savedPath');
    }
  }

  Future<void> _importBackupFromJsonText() async {
    final controller = TextEditingController();
    String? errorText;

    final report = await showDialog<BackupImportReport>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('粘贴 JSON 备份恢复'),
          content: SizedBox(
            width: 540,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  '导入采用安全合并模式：不会覆盖本地已有同 ID 视频源，自动校验每条链接协议，且不会自动开启局域网开关。',
                ),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      final clip = await Clipboard.getData(Clipboard.kTextPlain);
                      if (clip?.text != null && clip!.text!.isNotEmpty) {
                        controller.text = clip.text!;
                        setDialogState(() => errorText = null);
                      }
                    },
                    icon: const Icon(Icons.content_paste_rounded, size: 16),
                    label: const Text('从剪贴板粘贴'),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: controller,
                  maxLines: 8,
                  decoration: InputDecoration(
                    labelText: '备份 JSON 内容',
                    hintText: '{"format":"dingxiaobao-box-backup", ...}',
                    border: const OutlineInputBorder(),
                    alignLabelWithHint: true,
                    errorText: errorText,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
            FilledButton.icon(
              onPressed: () async {
                try {
                  final res =
                      await widget.backupService.importJson(controller.text);
                  if (context.mounted) {
                    Navigator.of(context).pop(res);
                  }
                } catch (e) {
                  setDialogState(() => errorText = e.toString());
                }
              },
              icon: const Icon(Icons.restore_rounded, size: 18),
              label: const Text('开始导入'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();

    if (report != null) {
      await widget.playerController
          .setRate(widget.settingsController.playbackSpeed);
      _showSnack(report.summary);
    }
  }

  Future<void> _importBackupFromFile() async {
    final controller = TextEditingController();
    String? errorText;

    final report = await showDialog<BackupImportReport>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('从本地 JSON 文件导入'),
          content: SizedBox(
            width: 500,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('请输入之前导出的 .json 备份文件完整路径。'),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  decoration: InputDecoration(
                    labelText: '备份文件路径（.json）',
                    hintText: '例如：C:\\Users\\...\\Downloads\\dingxiaobao_backup.json',
                    border: const OutlineInputBorder(),
                    errorText: errorText,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
            FilledButton.icon(
              onPressed: () async {
                try {
                  final res = await widget.backupService
                      .importFromFile(controller.text);
                  if (context.mounted) {
                    Navigator.of(context).pop(res);
                  }
                } catch (e) {
                  setDialogState(() => errorText = e.toString());
                }
              },
              icon: const Icon(Icons.file_open_rounded, size: 18),
              label: const Text('导入'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();

    if (report != null) {
      await widget.playerController
          .setRate(widget.settingsController.playbackSpeed);
      _showSnack(report.summary);
    }
  }

  Future<void> _showDisclaimerDialog(BuildContext context) {
    return showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('开源合规免责声明'),
        content: const SingleChildScrollView(
          child: Text(
            AppMeta.complianceDisclaimerText,
            style: TextStyle(height: 1.65),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('我已知晓'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.settingsController,
        widget.sourceRepository,
        widget.favoritesRepository,
        widget.historyRepository,
      ]),
      builder: (context, _) {
        final settings = widget.settingsController;
        final cacheKb = (CoverImageLoader.instance.cachedBytes / 1024).ceil();
        final cacheCount = CoverImageLoader.instance.cachedCount;

        return SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 920),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '设置与关于',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 16),

                  // 1. 外观与主题
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '外观主题',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 12),
                          SegmentedButton<ThemeMode>(
                            segments: const [
                              ButtonSegment(
                                value: ThemeMode.dark,
                                icon: Icon(Icons.dark_mode_outlined, size: 18),
                                label: Text('深色'),
                              ),
                              ButtonSegment(
                                value: ThemeMode.light,
                                icon: Icon(Icons.light_mode_outlined, size: 18),
                                label: Text('浅色'),
                              ),
                              ButtonSegment(
                                value: ThemeMode.system,
                                icon: Icon(Icons.brightness_auto_outlined,
                                    size: 18),
                                label: Text('跟随系统'),
                              ),
                            ],
                            selected: {settings.themeMode},
                            onSelectionChanged: (sel) =>
                                settings.setThemeMode(sel.first),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),

                  // 2. 播放体验
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(18, 10, 18, 6),
                            child: Text(
                              '播放体验',
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          SwitchListTile(
                            value: settings.resumePlayback,
                            onChanged: settings.setResumePlayback,
                            title: const Text('断点续播'),
                            subtitle: const Text('自动记录观看进度，再次打开时从上次位置续播。'),
                          ),
                          SwitchListTile(
                            value: settings.autoPlayNext,
                            onChanged: settings.setAutoPlayNext,
                            title: const Text('自动连播下一集'),
                            subtitle: const Text('当前剧集自然播放完毕后自动切换并播放下一集。'),
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '默认播放倍速',
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    for (final speed in AppSettingsController
                                        .supportedSpeeds)
                                      ChoiceChip(
                                        label: Text(formatPlaybackSpeed(speed)),
                                        selected: (settings.playbackSpeed -
                                                    speed)
                                                .abs() <
                                            0.01,
                                        onSelected: (_) async {
                                          await settings
                                              .setPlaybackSpeed(speed);
                                          await widget.playerController
                                              .setRate(speed);
                                        },
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),

                  // 3. 单文件 JSON 备份导入导出
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '单文件 JSON 备份与恢复',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '当前本机数据：视频源 ${widget.sourceRepository.sources.length} 个 · '
                            '收藏 ${widget.favoritesRepository.items.length} 条 · '
                            '历史 ${widget.historyRepository.items.length} 条。'
                            '（备份纯本地操作，安全开关不导出也不导入）',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            children: [
                              FilledButton.icon(
                                onPressed: _copyBackupJson,
                                icon: const Icon(Icons.copy_all_rounded,
                                    size: 18),
                                label: const Text('复制备份 JSON'),
                              ),
                              if (BackupService.supportsFileIo)
                                FilledButton.tonalIcon(
                                  onPressed: _exportBackupToFile,
                                  icon: const Icon(Icons.save_alt_rounded,
                                      size: 18),
                                  label: const Text('导出 JSON 文件'),
                                ),
                              OutlinedButton.icon(
                                onPressed: _importBackupFromJsonText,
                                icon: const Icon(Icons.content_paste_go_rounded,
                                    size: 18),
                                label: const Text('粘贴 JSON 恢复'),
                              ),
                              if (BackupService.supportsFileIo)
                                OutlinedButton.icon(
                                  onPressed: _importBackupFromFile,
                                  icon: const Icon(Icons.file_open_outlined,
                                      size: 18),
                                  label: const Text('从文件导入'),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),

                  // 4. 安全与工具
                  Card(
                    child: Column(
                      children: [
                        SwitchListTile(
                          value: settings.allowLanSources,
                          onChanged: settings.setAllowLanSources,
                          secondary: Icon(
                            settings.allowLanSources
                                ? Icons.lan_outlined
                                : Icons.shield_outlined,
                          ),
                          title: const Text('允许局域网源（默认关闭）'),
                          subtitle: const Text(
                            '仅放行 192.168.x.x / 10.x / 172.16-31.x；回环与链路本地地址始终强制拦截。',
                          ),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(Icons.cleaning_services_outlined),
                          title: const Text('清除封面内存缓存'),
                          subtitle: Text('当前已缓存 $cacheCount 张（约 $cacheKb KB）'),
                          trailing: OutlinedButton(
                            onPressed: () {
                              CoverImageLoader.instance.clear();
                              setState(() {});
                              _showSnack('已清空封面内存缓存。');
                            },
                            child: const Text('清理'),
                          ),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(Icons.link_rounded),
                          title: const Text('直链播放验证'),
                          subtitle: const Text('直接输入单个 http(s):// .m3u8 或 .mp4 播放。'),
                          trailing: OutlinedButton(
                            onPressed: widget.onOpenDirectPlay,
                            child: const Text('打开'),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),

                  // 5. 快捷操作与手势说明
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '快捷键与手势操作',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 10),
                          const _InfoRow(
                            label: '桌面快捷键',
                            value: 'Space 播放/暂停 ｜ ← / → 快退/快进 10 秒（Shift ±30 秒）｜ '
                                '↑ / ↓ 音量 ±5% ｜ M 静音 ｜ [ / ] 倍速 ｜ F / Esc 全屏 ｜ P / N 上/下一集',
                          ),
                          const SizedBox(height: 8),
                          const _InfoRow(
                            label: '触屏手势',
                            value: '左右滑动调进度 ｜ 双击左右 ±10 秒 ｜ 右侧上下调音量 ｜ 长按 2.0x 临时加速',
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),

                  // 6. 关于、6 道安全防线与免责声明
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(12),
                                child: Image.asset(
                                  'assets/icon/app_icon.png',
                                  width: 52,
                                  height: 52,
                                  errorBuilder: (_, __, ___) => Icon(
                                    Icons.play_circle_fill_rounded,
                                    size: 48,
                                    color: colorScheme.primary,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '${AppMeta.appName} v${AppMeta.appVersion}',
                                      style:
                                          theme.textTheme.titleLarge?.copyWith(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      '${AppMeta.appEnglishName} · 开源跨平台通用标准协议视频播放器',
                                      style:
                                          theme.textTheme.bodyMedium?.copyWith(
                                        color: colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const Divider(height: 24),
                          const _InfoRow(
                            label: '技术栈',
                            value: 'Flutter 3.35.7 + media_kit',
                          ),
                          const SizedBox(height: 6),
                          const _InfoRow(
                            label: '开源协议',
                            value: AppMeta.licenseName,
                          ),
                          const SizedBox(height: 6),
                          const _InfoRow(
                            label: '代码仓库',
                            value: AppMeta.repoUrl,
                          ),
                          const Divider(height: 24),
                          Text(
                            '6 道客户端真安全防线',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '1. 纯数据解析，无 JS 沙箱或 WebView 脚本执行。\n'
                            '2. 严格 http/https 白名单 + 内核协议收紧（禁 file://）+ ytdl=no + 播放前 DNS 内网 IP 校验；局域网源开关：${settings.allowLanSources ? "已开启" : "已关闭（默认隔离）"}。\n'
                            '3. 接口与封面均走 SafeHttpClient（10 秒超时、最多 3 次逐跳校验重定向、响应/封面体积硬上限），简介剥离全部 HTML/script。\n'
                            '4. 最小权限（Android 仅 INTERNET）、零遥测、配置与历史收藏纯本地存储。\n'
                            '5. 干净供应链：零新增第三方依赖，安装包由 GitHub Actions 从零编译。\n'
                            '6. 日志与报错自动脱敏 token / key / auth / pwd 及 URL 账号密码。',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                              height: 1.65,
                            ),
                          ),
                          const Divider(height: 24),
                          Text(
                            '开源合规免责声明',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            AppMeta.complianceDisclaimerText,
                            style: theme.textTheme.bodySmall
                                ?.copyWith(height: 1.65),
                          ),
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            onPressed: () => _showDisclaimerDialog(context),
                            icon: const Icon(Icons.article_outlined, size: 18),
                            label: const Text('弹窗重阅完整声明'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 82,
          child: Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        Expanded(
          child: SelectableText(
            value,
            style: theme.textTheme.bodySmall?.copyWith(height: 1.5),
          ),
        ),
      ],
    );
  }
}
