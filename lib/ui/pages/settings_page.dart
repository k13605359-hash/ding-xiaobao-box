import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/constants/app_meta.dart';
import '../../core/network/cover_image_loader.dart';
import '../../core/network/friendly_error.dart';
import '../../core/network/proxy_config.dart';
import '../../data/repositories/library_repository.dart';
import '../../data/repositories/source_repository.dart';
import '../../data/repositories/webdav_repository.dart';
import '../../services/app_player_controller.dart';
import '../../services/backup_service.dart';
import '../../services/settings_service.dart';
import '../../services/update_service.dart';
import '../../services/webdav_service.dart';
import '../theme/app_theme.dart';
import '../widgets/app_brand_logo.dart';
import '../widgets/brand_customize_dialog.dart';
import '../widgets/cinema_widgets.dart';
import '../widgets/picked_file.dart';
import '../widgets/player_viewport.dart';
import '../widgets/update_dialog.dart';

/// 播放设置、备份与关于页（由「我」入口打开）：
/// - 软件名称与图标自定义
/// - 外观主题（经典 / 墨夜影院 / 暖纸书房 + 跟随系统 / 浅色 / 深色 + OLED 纯黑）
/// - 播放体验（断点续播 / 自动连播 / 默认倍速）
/// - 单文件 JSON 备份导入导出（支持官方 file_selector 一键选文件）
/// - 安全防线、快捷键说明与开源合规免责声明
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.settingsController,
    required this.sourceRepository,
    required this.favoritesRepository,
    required this.historyRepository,
    required this.backupService,
    required this.playerController,
    required this.updateService,
    this.webDavRepository,
    this.webDavService,
    this.onOpenWebDav,
  });

  final AppSettingsController settingsController;
  final SourceRepository sourceRepository;
  final FavoritesRepository favoritesRepository;
  final WatchHistoryRepository historyRepository;
  final BackupService backupService;
  final AppPlayerController playerController;
  final UpdateService updateService;
  final WebDavRepository? webDavRepository;
  final WebDavService? webDavService;
  final VoidCallback? onOpenWebDav;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool _webDavSyncing = false;

  Future<void> _runWebDavSync({required bool upload}) async {
    final repo = widget.webDavRepository;
    final svc = widget.webDavService;
    final active = repo?.activeConnection;
    if (repo == null || svc == null || active == null) {
      _showSnack('请先在「网盘/NAS」页面添加并启用 WebDAV 连接。');
      return;
    }
    setState(() => _webDavSyncing = true);
    try {
      final report = upload
          ? await svc.uploadSync(
              connection: active,
              backupService: widget.backupService,
              allowLan: widget.settingsController.allowLanSources,
              allowLanProvider: () => widget.settingsController.allowLanSources,
            )
          : await svc.downloadAndMergeSync(
              connection: active,
              backupService: widget.backupService,
              allowLan: widget.settingsController.allowLanSources,
              allowLanProvider: () => widget.settingsController.allowLanSources,
            );
      await repo.markSynced(active.id, report.syncedAt);
      if (!mounted) return;
      setState(() => _webDavSyncing = false);
      _showSnack(report.summary);
    } catch (e) {
      if (!mounted) return;
      setState(() => _webDavSyncing = false);
      _showSnack(FriendlyErrorFormatter.format(e, isWebDav: true));
    }
  }

  static String _formatSyncTime(DateTime? dt) {
    if (dt == null) return '尚未同步';
    final local = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _prepareForUpdateExit() async {
    await widget.playerController.stop();
  }

  Future<void> _checkUpdatesNow() async {
    final existing = widget.updateService.availableUpdate;
    if (existing != null &&
        widget.updateService.installState.shouldResumeDialogOnCheck) {
      await UpdateDialog.show(
        context,
        currentVersion: widget.updateService.currentVersion,
        release: existing,
        settingsController: widget.settingsController,
        updateService: widget.updateService,
        onBeforeAppExit: _prepareForUpdateExit,
      );
      return;
    }
    final res = await widget.updateService.checkForUpdates(
      manual: true,
      settings: widget.settingsController,
    );
    if (!mounted) return;
    if (res.shouldPrompt &&
        res.status == UpdateCheckStatus.updateAvailable &&
        res.release != null) {
      await UpdateDialog.show(
        context,
        currentVersion: res.currentVersion,
        release: res.release!,
        settingsController: widget.settingsController,
        updateService: widget.updateService,
        onBeforeAppExit: _prepareForUpdateExit,
      );
      return;
    }
    _showSnack(res.message);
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
                const Text(
                  '将标准 JSON 视频源、收藏夹、观看历史与播放偏好导出为单个 .json 文件（不含局域网安全开关）。',
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  decoration: InputDecoration(
                    labelText: '导出文件路径（.json）',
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
                  final path = await widget.backupService.exportToFile(
                    controller.text,
                  );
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

  Future<void> _importBackupFromPicker() async {
    try {
      const group = XTypeGroup(label: 'JSON 备份文件', extensions: ['json']);
      final file = await openFile(acceptedTypeGroups: const [group]);
      if (file == null) return;
      final bytes = await readPickedFile(
        file,
        maxBytes: BackupService.maxImportChars,
      );
      if (bytes == null) {
        _showSnack('导入失败：备份文件超过 12 MB 安全上限。');
        return;
      }
      final report = await widget.backupService.importFromBytes(bytes);
      await widget.playerController.setRate(
        widget.settingsController.playbackSpeed,
      );
      _showSnack(report.summary);
    } catch (e) {
      _showSnack('导入失败：$e');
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
                      final clip = await Clipboard.getData(
                        Clipboard.kTextPlain,
                      );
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
                  final res = await widget.backupService.importJson(
                    controller.text,
                  );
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
      await widget.playerController.setRate(
        widget.settingsController.playbackSpeed,
      );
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

    return Scaffold(
      appBar: AppBar(title: const Text('播放设置与备份')),
      body: ListenableBuilder(
        listenable: Listenable.merge([
          widget.settingsController,
          widget.sourceRepository,
          widget.favoritesRepository,
          widget.historyRepository,
          widget.updateService,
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
                    // 1. 播放器名称与图标自定义
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(18),
                        child: Row(
                          children: [
                            AppBrandLogo(
                              settingsController: settings,
                              size: 48,
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '播放器名称与图标',
                                    style: theme.textTheme.titleMedium
                                        ?.copyWith(fontWeight: FontWeight.w600),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    '当前名称：${settings.displayAppName} · '
                                    '${settings.customAppIconBytes != null ? "已启用自定义图标" : "默认图标"}',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 10),
                            FilledButton.tonalIcon(
                              onPressed: () => BrandCustomizeDialog.show(
                                context,
                                settingsController: settings,
                              ),
                              icon: const Icon(Icons.edit_outlined, size: 18),
                              label: const Text('修改'),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),

                    // 2. 外观主题（主题风格 + 深浅模式 + OLED 纯黑）
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SectionHeading(
                              Icons.contrast_rounded,
                              '外观主题',
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '三套精调配色自由搭配深浅模式；播放画布在浅色模式下仍保持影院级暗黑背景。',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 14),
                            Text('主题风格', style: theme.textTheme.titleSmall),
                            const SizedBox(height: 8),
                            LayoutBuilder(
                              builder: (context, constraints) {
                                final maxW = constraints.maxWidth;
                                final double itemWidth;
                                if (maxW >= 560) {
                                  itemWidth = (maxW - 20) / 3;
                                } else if (maxW >= 220) {
                                  itemWidth = (maxW - 10) / 2;
                                } else {
                                  itemWidth = maxW;
                                }
                                return Wrap(
                                  spacing: 10,
                                  runSpacing: 10,
                                  children: [
                                    for (final preset
                                        in AppThemePreset.values)
                                      _ThemePresetOptionCard(
                                        key: ValueKey(
                                          'theme_preset_${preset.name}',
                                        ),
                                        preset: preset,
                                        selected:
                                            settings.themePreset == preset,
                                        width: itemWidth,
                                        onTap: () => settings.setThemePreset(
                                          preset,
                                        ),
                                      ),
                                  ],
                                );
                              },
                            ),
                            const SizedBox(height: 6),
                            Text(
                              settings.themePreset.description,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 16),
                            Text('深浅模式', style: theme.textTheme.titleSmall),
                            const SizedBox(height: 8),
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: SegmentedButton<ThemeMode>(
                                segments: const [
                                  ButtonSegment(
                                    value: ThemeMode.system,
                                    icon: Icon(
                                      Icons.brightness_auto_outlined,
                                      size: 18,
                                    ),
                                    label: Text('跟随系统'),
                                  ),
                                  ButtonSegment(
                                    value: ThemeMode.light,
                                    icon: Icon(
                                      Icons.light_mode_outlined,
                                      size: 18,
                                    ),
                                    label: Text('浅色'),
                                  ),
                                  ButtonSegment(
                                    value: ThemeMode.dark,
                                    icon: Icon(
                                      Icons.dark_mode_outlined,
                                      size: 18,
                                    ),
                                    label: Text('深色'),
                                  ),
                                ],
                                selected: {settings.themeMode},
                                onSelectionChanged: (sel) =>
                                    settings.setThemeMode(sel.first),
                              ),
                            ),
                            const SizedBox(height: 8),
                            SwitchListTile(
                              key: const ValueKey('settings_oled_pure_black'),
                              contentPadding: EdgeInsets.zero,
                              value: settings.oledPureBlack,
                              onChanged: settings.setOledPureBlack,
                              title: const Text('OLED 纯黑深色背景'),
                              subtitle: const Text(
                                '默认关闭。仅在深色模式下将浏览背景设为纯黑（卡片保持层次灰），浅色模式不受影响',
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),

                    // 3. 播放体验
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(18, 10, 18, 6),
                              child: const SectionHeading(
                                Icons.play_circle_outline_rounded,
                                '播放体验',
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
                              subtitle: const Text(
                                '当前剧集自然播放完毕后自动切换并播放下一集（片尾 15 秒可取消）。',
                              ),
                            ),
                            SwitchListTile(
                              key: const ValueKey('settings_compatible_decode'),
                              value: settings.compatibleDecodeMode,
                              onChanged: (v) async {
                                final ok = await widget.playerController
                                    .setCompatibleDecodeMode(v);
                                if (!ok) {
                                  _showSnack('切换解码模式失败，请重试。');
                                  return;
                                }
                                await settings.setCompatibleDecodeMode(v);
                              },
                              title: const Text('兼容解码模式'),
                              subtitle: const Text(
                                '画面黑屏、花屏或卡顿时开启（切换为软件解码 hwdec=no）。',
                              ),
                            ),
                            SwitchListTile(
                              key: const ValueKey('settings_touch_gestures'),
                              value: settings.touchGesturesEnabled,
                              onChanged: settings.setTouchGesturesEnabled,
                              title: const Text('触屏滑动与长按手势'),
                              subtitle: const Text(
                                '支持长按 2x 临时倍速、横滑进度与左亮右音；关闭可防躺看误触。',
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '字幕外观',
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      fontWeight: FontWeight.w400,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      for (final preset
                                          in SubtitleColorPreset.values)
                                        ChoiceChip(
                                          label: Text(preset.label),
                                          selected:
                                              settings.subtitleColorPreset ==
                                              preset,
                                          onSelected: (_) => settings
                                              .setSubtitleColorPreset(preset),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      for (final bg
                                          in SubtitleBgOpacityPreset.values)
                                        ChoiceChip(
                                          label: Text('底条：${bg.label}'),
                                          selected:
                                              settings
                                                  .subtitleBgOpacityPreset ==
                                              bg,
                                          onSelected: (_) => settings
                                              .setSubtitleBgOpacityPreset(bg),
                                        ),
                                      FilterChip(
                                        label: const Text('字幕描边阴影'),
                                        selected:
                                            settings.subtitleShadowEnabled,
                                        onSelected:
                                            settings.setSubtitleShadowEnabled,
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '默认播放倍速',
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      fontWeight: FontWeight.w400,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      for (final speed
                                          in AppSettingsController
                                              .supportedSpeeds)
                                        ChoiceChip(
                                          label: Text(
                                            formatPlaybackSpeed(speed),
                                          ),
                                          selected:
                                              (settings.playbackSpeed - speed)
                                                  .abs() <
                                              0.01,
                                          onSelected: (_) async {
                                            await settings.setPlaybackSpeed(
                                              speed,
                                            );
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

                    // 3.5 网络代理
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(18),
                        child: _ProxySettingsCard(
                          settings: settings,
                          playerController: widget.playerController,
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),

                    // 4. 单文件 JSON 备份导入导出
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SectionHeading(
                              Icons.inventory_2_outlined,
                              '单文件 JSON 备份与恢复',
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '当前本机数据：视频源 ${widget.sourceRepository.sources.length} 个 · '
                              '收藏 ${widget.favoritesRepository.items.length} 条 · '
                              '历史 ${widget.historyRepository.items.length} 条。'
                              '（备份纯本地操作，安全开关与本机图标路径不导出）',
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
                                  icon: const Icon(
                                    Icons.copy_all_rounded,
                                    size: 18,
                                  ),
                                  label: const Text('复制备份 JSON'),
                                ),
                                if (BackupService.supportsFileIo)
                                  FilledButton.tonalIcon(
                                    onPressed: _exportBackupToFile,
                                    icon: const Icon(
                                      Icons.save_alt_rounded,
                                      size: 18,
                                    ),
                                    label: const Text('导出 JSON 文件'),
                                  ),
                                OutlinedButton.icon(
                                  onPressed: _importBackupFromPicker,
                                  icon: const Icon(
                                    Icons.file_open_outlined,
                                    size: 18,
                                  ),
                                  label: const Text('选择文件导入'),
                                ),
                                OutlinedButton.icon(
                                  onPressed: _importBackupFromJsonText,
                                  icon: const Icon(
                                    Icons.content_paste_go_rounded,
                                    size: 18,
                                  ),
                                  label: const Text('粘贴 JSON 恢复'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),

                    // 4.5 WebDAV 双端手动同步
                    if (widget.webDavRepository != null &&
                        widget.webDavService != null) ...[
                      ListenableBuilder(
                        listenable: widget.webDavRepository!,
                        builder: (context, _) {
                          final activeDav =
                              widget.webDavRepository!.activeConnection;
                          return Card(
                            key: const ValueKey('settings_webdav_sync_card'),
                            child: Padding(
                              padding: const EdgeInsets.all(18),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const SectionHeading(
                                    Icons.cloud_sync_outlined,
                                    'WebDAV 双端手动同步',
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    activeDav == null
                                        ? '尚未配置 WebDAV 连接。支持在电脑与手机间手动同步视频源、历史、收藏与追更（密码仅存本机，不随同步导出）。'
                                        : '当前连接：${activeDav.name} · 同步文件：${activeDav.syncFilePath} · '
                                              '上次同步：${_formatSyncTime(activeDav.lastSyncAt)}',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  Wrap(
                                    spacing: 10,
                                    runSpacing: 10,
                                    children: [
                                      OutlinedButton.icon(
                                        onPressed:
                                            activeDav == null || _webDavSyncing
                                            ? null
                                            : () =>
                                                  _runWebDavSync(upload: true),
                                        icon: const Icon(
                                          Icons.cloud_upload_outlined,
                                          size: 18,
                                        ),
                                        label: const Text('上传本地记录到 WebDAV'),
                                      ),
                                      FilledButton.tonalIcon(
                                        onPressed:
                                            activeDav == null || _webDavSyncing
                                            ? null
                                            : () =>
                                                  _runWebDavSync(upload: false),
                                        icon: const Icon(
                                          Icons.cloud_download_outlined,
                                          size: 18,
                                        ),
                                        label: const Text('从 WebDAV 下载合并'),
                                      ),
                                      if (widget.onOpenWebDav != null)
                                        OutlinedButton.icon(
                                          onPressed: widget.onOpenWebDav,
                                          icon: const Icon(
                                            Icons.cloud_outlined,
                                            size: 18,
                                          ),
                                          label: const Text('管理 WebDAV 连接'),
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 14),
                    ],

                    // 5. 安全与缓存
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
                            leading: const Icon(
                              Icons.cleaning_services_outlined,
                            ),
                            title: const Text('清除封面内存缓存'),
                            subtitle: Text(
                              '当前已缓存 $cacheCount 张（约 $cacheKb KB）',
                            ),
                            trailing: OutlinedButton(
                              onPressed: () {
                                CoverImageLoader.instance.clear();
                                setState(() {});
                                _showSnack('已清空封面内存缓存。');
                              },
                              child: const Text('清理'),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    // 6. 快捷键与手势
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SectionHeading(
                              Icons.keyboard_alt_outlined,
                              '快捷键与手势操作',
                            ),
                            const SizedBox(height: 10),
                            const _InfoRow(
                              label: '桌面快捷键',
                              value:
                                  'Space 播放/暂停 ｜ ← / → 快退/快进 10 秒（Shift ±30 秒）｜ '
                                  '↑ / ↓ 音量 ±5% ｜ M 静音 ｜ [ / ] 倍速 ｜ F / Esc 全屏 ｜ P / N 上/下一集',
                            ),
                            const SizedBox(height: 8),
                            const _InfoRow(
                              label: '触屏手势',
                              value:
                                  '左右滑动调进度 ｜ 双击左右 ±10 秒 ｜ 左侧上下调亮度 ｜ 右侧上下调音量 ｜ 长按 2.0x 临时加速',
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),

                    // 7. 关于、6 道安全防线与免责声明
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                AppBrandLogo(
                                  settingsController: settings,
                                  size: 52,
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '${settings.displayAppName} v${AppMeta.appVersion}',
                                        style: theme.textTheme.titleLarge
                                            ?.copyWith(
                                              fontWeight: FontWeight.w600,
                                            ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        '${AppMeta.appEnglishName} · 开源跨平台通用标准 JSON 视频播放器',
                                        style: theme.textTheme.bodyMedium
                                            ?.copyWith(
                                              color:
                                                  colorScheme.onSurfaceVariant,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const Divider(height: 24),
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              value: settings.autoCheckUpdate,
                              onChanged: settings.setAutoCheckUpdate,
                              title: const Text('启动时自动检查更新'),
                              subtitle: const Text(
                                '每 12 小时静默对比 GitHub Releases 最新正式版，不上传任何个人或设备信息。',
                              ),
                            ),
                            LayoutBuilder(
                              builder: (context, constraints) {
                                final titleText =
                                    widget.updateService.availableUpdate != null
                                    ? '发现新版本 v${widget.updateService.availableUpdate!.version}'
                                    : '版本更新检查';
                                final subtitleText =
                                    widget.updateService.installState.isActive
                                    ? (widget
                                              .updateService
                                              .installState
                                              .message ??
                                          widget
                                              .updateService
                                              .installState
                                              .errorMessage ??
                                          '正在更新…')
                                    : (widget.updateService.lastStatusMessage ??
                                          '当前版本 v${AppMeta.appVersion}');
                                final buttonText = widget.updateService.checking
                                    ? '检查中…'
                                    : (widget.updateService.installState.isBusy
                                          ? '查看进度'
                                          : (widget
                                                    .updateService
                                                    .installState
                                                    .hasReadyPackage
                                                ? '安装更新'
                                                : (widget
                                                              .updateService
                                                              .availableUpdate !=
                                                          null
                                                      ? '立即更新'
                                                      : '检查更新')));
                                final actionButton = FilledButton.tonal(
                                  onPressed: widget.updateService.checking
                                      ? null
                                      : _checkUpdatesNow,
                                  child: Text(buttonText),
                                );
                                final isNarrow = constraints.maxWidth < 420;
                                if (isNarrow) {
                                  return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      ListTile(
                                        contentPadding: EdgeInsets.zero,
                                        leading: const Icon(
                                          Icons.system_update_alt_rounded,
                                        ),
                                        title: Text(titleText),
                                        subtitle: Text(subtitleText),
                                      ),
                                      const SizedBox(height: 6),
                                      actionButton,
                                    ],
                                  );
                                }
                                return ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: const Icon(
                                    Icons.system_update_alt_rounded,
                                  ),
                                  title: Text(titleText),
                                  subtitle: Text(subtitleText),
                                  trailing: actionButton,
                                );
                              },
                            ),
                            const Divider(height: 24),
                            const _InfoRow(
                              label: '技术栈',
                              value:
                                  'Flutter 3.35.7 + media_kit + file_selector / path_provider（官方包）',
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
                              '1. 纯数据解析，无 JS/JAR 插件沙箱或 WebView 脚本执行。\n'
                              '2. 严格 http/https 白名单 + 内核协议收紧（禁 file://）+ ytdl=no + 播放与重连 Fail-Closed DNS 校验；局域网源开关：${settings.allowLanSources ? "已开启" : "已关闭（默认隔离）"}。\n'
                              '3. 接口、批量订阅与封面均走 SafeHttpClient（10 秒超时、最多 3 次逐跳校验重定向、体积上限），简介剥离全部 HTML/script。\n'
                              '4. 最小权限（Android 仅 INTERNET 与应用内安装更新所需的 REQUEST_INSTALL_PACKAGES，选文件走系统 SAF 零额外存储权限）、零遥测、全部数据纯本地存储。\n'
                              '5. 干净供应链：仅依赖 Flutter 官方插件与 media_kit，安装包由 GitHub Actions 从零编译。\n'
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
                              style: theme.textTheme.bodySmall?.copyWith(
                                height: 1.65,
                              ),
                            ),
                            const SizedBox(height: 12),
                            OutlinedButton.icon(
                              onPressed: () => _showDisclaimerDialog(context),
                              icon: const Icon(
                                Icons.article_outlined,
                                size: 18,
                              ),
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
      ),
    );
  }
}

class _ProxySettingsCard extends StatefulWidget {
  const _ProxySettingsCard({
    required this.settings,
    required this.playerController,
  });

  final AppSettingsController settings;
  final AppPlayerController playerController;

  @override
  State<_ProxySettingsCard> createState() => _ProxySettingsCardState();
}

class _ProxySettingsCardState extends State<_ProxySettingsCard> {
  late NetworkProxySettings _lastObservedProxy = widget.settings.proxy;
  late NetworkProxyMode _draftMode = widget.settings.proxy.mode;
  late final TextEditingController _hostController = TextEditingController(
    text: widget.settings.proxy.host,
  );
  late final TextEditingController _portController = TextEditingController(
    text: widget.settings.proxy.port > 0
        ? widget.settings.proxy.port.toString()
        : '',
  );
  int _applyOpSeq = 0;

  @override
  void didUpdateWidget(covariant _ProxySettingsCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_lastObservedProxy != widget.settings.proxy) {
      _lastObservedProxy = widget.settings.proxy;
      _draftMode = widget.settings.proxy.mode;
      if (widget.settings.proxy.host != _hostController.text) {
        _hostController.text = widget.settings.proxy.host;
      }
      final nextPortText = widget.settings.proxy.port > 0
          ? widget.settings.proxy.port.toString()
          : '';
      if (nextPortText != _portController.text) {
        _portController.text = nextPortText;
      }
    }
  }

  @override
  void dispose() {
    _hostController.dispose();
    _portController.dispose();
    super.dispose();
  }

  Future<void> _apply(NetworkProxyMode mode) async {
    final safeHost = NetworkProxySettings.sanitizeHost(_hostController.text);
    final safePort = NetworkProxySettings.sanitizePort(
      int.tryParse(_portController.text.trim()) ?? 0,
    );
    if (mode == NetworkProxyMode.custom &&
        (safeHost.isEmpty || safePort == 0)) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('请填写有效的代理主机与端口（1–65535）。')));
      return;
    }
    final normalizedNext = NetworkProxySettings(
      mode: mode,
      host: safeHost,
      port: safePort,
    );
    final opSeq = ++_applyOpSeq;
    setState(() {
      _draftMode = mode;
    });
    await widget.settings.setProxy(normalizedNext);
    if (!mounted || opSeq != _applyOpSeq) return;
    final applied = await widget.playerController.applyNetworkProxy();
    if (!mounted ||
        opSeq != _applyOpSeq ||
        widget.settings.proxy != normalizedNext) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          applied
              ? '代理设置已保存，将在新请求与下次起播时生效。'
              : '代理设置已保存，但播放内核应用或回读失败，下次起播前将强制复核并拦截。',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeading(Icons.lan_outlined, '网络代理'),
        const SizedBox(height: 4),
        Text(
          '接口、封面与播放拉流共用此配置。URL 与 IP 安全校验（协议白名单、回环/内网地址拦截、重定向逐跳复检）始终生效。'
          '「跟随系统」读取 HTTP_PROXY / HTTPS_PROXY / NO_PROXY 环境变量（不读取 Windows 系统注册表或 Android 系统代理，暂不支持 SOCKS5）。'
          '直连时会在本机做 DNS 安全预检；实际走代理时目标域名由代理端解析。'
          '「关闭代理」会强制直连，并通过播放内核写入 http_proxy=none 覆盖环境变量中的代理。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ChoiceChip(
              label: const Text('跟随系统'),
              selected: _draftMode == NetworkProxyMode.system,
              onSelected: (_) => _apply(NetworkProxyMode.system),
            ),
            ChoiceChip(
              label: const Text('自定义 HTTP(S)'),
              selected: _draftMode == NetworkProxyMode.custom,
              onSelected: (_) {
                setState(() {
                  _draftMode = NetworkProxyMode.custom;
                });
              },
            ),
            ChoiceChip(
              label: const Text('关闭代理'),
              selected: _draftMode == NetworkProxyMode.off,
              onSelected: (_) => _apply(NetworkProxyMode.off),
            ),
          ],
        ),
        if (_draftMode == NetworkProxyMode.custom) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _hostController,
                  decoration: const InputDecoration(
                    labelText: '代理主机',
                    hintText: '127.0.0.1 或 proxy.example.com',
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _portController,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '端口',
                    hintText: '7890',
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.tonal(
              onPressed: () => _apply(NetworkProxyMode.custom),
              child: const Text('保存自定义代理'),
            ),
          ),
        ],
      ],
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

class _ThemePresetOptionCard extends StatelessWidget {
  const _ThemePresetOptionCard({
    super.key,
    required this.preset,
    required this.selected,
    required this.width,
    required this.onTap,
  });

  final AppThemePreset preset;
  final bool selected;
  final double width;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    final darkPreview = AppTheme.dark(preset: preset).colorScheme;
    final lightPreview = AppTheme.light(preset: preset).colorScheme;
    final foreground = selected ? c.onPrimaryContainer : c.onSurface;

    return Semantics(
      label: preset.label,
      button: true,
      selected: selected,
      child: SizedBox(
        width: width,
        child: Material(
          color: selected ? c.primaryContainer : c.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Container(
              constraints: const BoxConstraints(minHeight: 84),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: selected ? c.primary : c.outlineVariant,
                  width: selected ? 1.8 : 1,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 42,
                        height: 24,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: c.outlineVariant),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(5),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: ColoredBox(
                                      color: darkPreview.surface,
                                    ),
                                  ),
                                  Expanded(
                                    child: ColoredBox(
                                      color: lightPreview.surface,
                                    ),
                                  ),
                                ],
                              ),
                              Align(
                                alignment: Alignment.bottomCenter,
                                child: ColoredBox(
                                  color: darkPreview.primary,
                                  child: const SizedBox(
                                    height: 6,
                                    width: double.infinity,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const Spacer(),
                      if (selected)
                        Icon(
                          Icons.check_circle_rounded,
                          size: 18,
                          color: foreground,
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    preset.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w600,
                      color: foreground,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
