import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/settings_service.dart';
import '../../services/update_service.dart';

/// 发现新版本弹窗：展示官方 GitHub Release 更新日志、当前平台推荐安装包与一键复制/跳转下载页。
class UpdateDialog extends StatelessWidget {
  const UpdateDialog({
    super.key,
    required this.currentVersion,
    required this.release,
    required this.settingsController,
  });

  final String currentVersion;
  final UpdateReleaseInfo release;
  final AppSettingsController settingsController;

  static Future<void> show(
    BuildContext context, {
    required String currentVersion,
    required UpdateReleaseInfo release,
    required AppSettingsController settingsController,
  }) {
    return showDialog<void>(
      context: context,
      builder: (_) => UpdateDialog(
        currentVersion: currentVersion,
        release: release,
        settingsController: settingsController,
      ),
    );
  }

  Future<void> _copyLink(BuildContext context, String url) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制官方下载页链接，请打开浏览器粘贴下载。')),
    );
  }

  Future<void> _openDownloadPage(BuildContext context) async {
    final opened =
        await UpdateService.openReleasePageInBrowser(release.releasePageUrl);
    if (!context.mounted) return;
    if (opened) {
      Navigator.of(context).pop();
      return;
    }
    await _copyLink(context, release.releasePageUrl);
    if (context.mounted) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final notesText = release.notes.trim().isEmpty
        ? '包含界面交互优化、兼容性增强与问题修复。'
        : release.notes.trim();

    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.system_update_alt_rounded, color: colorScheme.primary),
          const SizedBox(width: 10),
          const Expanded(child: Text('发现新版本')),
        ],
      ),
      content: SizedBox(
        width: 500,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Chip(
                    label: Text('当前 v$currentVersion'),
                    visualDensity: VisualDensity.compact,
                  ),
                  const Icon(Icons.arrow_forward_rounded, size: 16),
                  Chip(
                    backgroundColor:
                        colorScheme.primary.withValues(alpha: 0.16),
                    label: Text(
                      '最新 v${release.version}',
                      style: TextStyle(
                        color: colorScheme.primary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                '更新内容',
                style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Container(
                constraints: const BoxConstraints(maxHeight: 200),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: colorScheme.outlineVariant),
                ),
                child: SingleChildScrollView(
                  child: Text(
                    notesText,
                    style: theme.textTheme.bodySmall?.copyWith(height: 1.6),
                  ),
                ),
              ),
              if (release.recommendedAssetName != null) ...[
                const SizedBox(height: 10),
                Text(
                  '本设备推荐安装包：${release.recommendedAssetName}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              SelectableText(
                release.releasePageUrl,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () async {
            await settingsController.setIgnoredUpdateVersion(release.version);
            if (context.mounted) {
              Navigator.of(context).pop();
            }
          },
          child: const Text('忽略此版本'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('稍后提醒'),
        ),
        OutlinedButton.icon(
          onPressed: () => _copyLink(
            context,
            release.recommendedAssetUrl ?? release.releasePageUrl,
          ),
          icon: const Icon(Icons.copy_rounded, size: 16),
          label: const Text('复制链接'),
        ),
        FilledButton.icon(
          onPressed: () => _openDownloadPage(context),
          icon: const Icon(Icons.open_in_new_rounded, size: 16),
          label: const Text('前往下载页'),
        ),
      ],
    );
  }
}
