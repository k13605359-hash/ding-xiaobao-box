import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/settings_service.dart';
import '../../services/update_installer.dart';
import '../../services/update_service.dart';

/// 发现新版本弹窗：
/// - 支持 Windows / Android 应用内一键下载、官方 SHA-256 校验与自动重启/调起系统安装；
/// - 始终保留浏览器下载页与复制链接作为兜底方案；
/// - 未传入 [updateService] 时保持纯提示+外跳兼容行为。
class UpdateDialog extends StatelessWidget {
  const UpdateDialog({
    super.key,
    required this.currentVersion,
    required this.release,
    required this.settingsController,
    this.updateService,
    this.onBeforeAppExit,
  });

  final String currentVersion;
  final UpdateReleaseInfo release;
  final AppSettingsController settingsController;
  final UpdateService? updateService;
  final Future<void> Function()? onBeforeAppExit;

  static Future<void> show(
    BuildContext context, {
    required String currentVersion,
    required UpdateReleaseInfo release,
    required AppSettingsController settingsController,
    UpdateService? updateService,
    Future<void> Function()? onBeforeAppExit,
  }) {
    return showDialog<void>(
      context: context,
      builder: (_) => UpdateDialog(
        currentVersion: currentVersion,
        release: release,
        settingsController: settingsController,
        updateService: updateService,
        onBeforeAppExit: onBeforeAppExit,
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

  Widget _buildInstallPanel(
    BuildContext context,
    UpdateService service,
    UpdateInstallState state,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final pct = state.progress != null
        ? '${(state.progress! * 100).round()}%'
        : null;

    if (state.stage == UpdateInstallStage.downloading) {
      return Container(
        key: const ValueKey('update_progress_panel'),
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: colorScheme.primaryContainer.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: colorScheme.primary.withValues(alpha: 0.35),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  Icons.downloading_rounded,
                  size: 18,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    state.message ?? '正在下载官方安装包…',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (pct != null)
                  Text(
                    pct,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colorScheme.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: state.progress,
                minHeight: 6,
              ),
            ),
          ],
        ),
      );
    }

    if (state.stage == UpdateInstallStage.verifying ||
        state.stage == UpdateInstallStage.installing) {
      return Container(
        key: const ValueKey('update_status_panel'),
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: colorScheme.primaryContainer.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: colorScheme.primary.withValues(alpha: 0.35),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  state.stage == UpdateInstallStage.verifying
                      ? Icons.verified_user_outlined
                      : Icons.restart_alt_rounded,
                  size: 18,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    state.message ?? '正在处理安装包…',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const ClipRRect(
              borderRadius: BorderRadius.all(Radius.circular(4)),
              child: LinearProgressIndicator(minHeight: 6),
            ),
            if (state.stage == UpdateInstallStage.installing &&
                service.platform == UpdatePlatform.android) ...[
              const SizedBox(height: 6),
              Text(
                '提示：若系统提示「签名不一致」，请先卸载旧测试版再安装正式版，或改用浏览器下载。',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      );
    }

    if (state.stage == UpdateInstallStage.readyToInstall) {
      return Container(
        key: const ValueKey('update_ready_panel'),
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: colorScheme.primaryContainer.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: colorScheme.primary),
        ),
        child: Row(
          children: [
            Icon(
              Icons.check_circle_rounded,
              size: 18,
              color: colorScheme.primary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '官方安装包 SHA-256 校验通过，随时可以安装更新。',
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (state.stage == UpdateInstallStage.permissionRequired) {
      return Container(
        key: const ValueKey('update_permission_panel'),
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: colorScheme.tertiaryContainer.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: colorScheme.tertiary),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.admin_panel_settings_outlined,
              size: 18,
              color: colorScheme.onTertiaryContainer,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                state.message ??
                    '请先在系统设置中开启「允许安装未知应用」，开启后返回点击「继续安装」。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onTertiaryContainer,
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (state.stage == UpdateInstallStage.failed &&
        (state.errorMessage?.isNotEmpty ?? false)) {
      return Container(
        key: const ValueKey('update_error_panel'),
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: colorScheme.errorContainer.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: colorScheme.error),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.error_outline_rounded,
              size: 18,
              color: colorScheme.onErrorContainer,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                state.errorMessage!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onErrorContainer,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return const SizedBox.shrink();
  }

  List<Widget> _buildActions(
    BuildContext context,
    UpdateService? service,
    UpdateInstallState state,
    bool canInApp,
  ) {
    if (!canInApp || service == null) {
      return [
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
      ];
    }

    final isWindows = service.platform == UpdatePlatform.windows;

    if (state.isBusy) {
      return [
        TextButton(
          key: const ValueKey('update_cancel_button'),
          onPressed: service.cancelInAppUpdate,
          child: const Text('取消下载'),
        ),
        FilledButton.tonal(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('后台继续下载'),
        ),
      ];
    }

    if (state.stage == UpdateInstallStage.permissionRequired) {
      return [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('稍后安装'),
        ),
        OutlinedButton.icon(
          key: const ValueKey('update_open_permission_button'),
          onPressed: () => unawaited(service.openAndroidInstallPermissionSettings()),
          icon: const Icon(Icons.settings_outlined, size: 16),
          label: const Text('去开启权限'),
        ),
        FilledButton.icon(
          key: const ValueKey('update_resume_install_button'),
          onPressed: () => unawaited(
            service.installReadyUpdate(onBeforeAppExit: onBeforeAppExit),
          ),
          icon: const Icon(Icons.install_mobile_rounded, size: 16),
          label: const Text('已开启，继续安装'),
        ),
      ];
    }

    if (state.stage == UpdateInstallStage.readyToInstall) {
      return [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('稍后安装'),
        ),
        OutlinedButton.icon(
          onPressed: () => _openDownloadPage(context),
          icon: const Icon(Icons.open_in_new_rounded, size: 16),
          label: const Text('浏览器下载'),
        ),
        FilledButton.icon(
          key: const ValueKey('update_in_app_action'),
          onPressed: () => unawaited(
            service.installReadyUpdate(onBeforeAppExit: onBeforeAppExit),
          ),
          icon: Icon(
            isWindows
                ? Icons.restart_alt_rounded
                : Icons.install_mobile_rounded,
            size: 16,
          ),
          label: Text(isWindows ? '立即安装并重启' : '立即安装'),
        ),
      ];
    }

    if (state.stage == UpdateInstallStage.installing) {
      return [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
        if (!isWindows)
          FilledButton.tonalIcon(
            key: const ValueKey('update_relaunch_install_button'),
            onPressed: () => unawaited(
              service.installReadyUpdate(onBeforeAppExit: onBeforeAppExit),
            ),
            icon: const Icon(Icons.install_mobile_rounded, size: 16),
            label: const Text('重新调起安装'),
          ),
      ];
    }

    if (state.stage == UpdateInstallStage.failed) {
      return [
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
        OutlinedButton.icon(
          onPressed: () => _openDownloadPage(context),
          icon: const Icon(Icons.open_in_new_rounded, size: 16),
          label: const Text('浏览器下载'),
        ),
        FilledButton.icon(
          key: const ValueKey('update_in_app_action'),
          onPressed: () => unawaited(
            service.startInAppUpdate(
              release: release,
              onBeforeAppExit: onBeforeAppExit,
            ),
          ),
          icon: const Icon(Icons.refresh_rounded, size: 16),
          label: const Text('重试更新'),
        ),
      ];
    }

    // idle（支持应用内一键下载并安装）
    return [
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
        onPressed: () => _openDownloadPage(context),
        icon: const Icon(Icons.open_in_new_rounded, size: 16),
        label: const Text('浏览器下载'),
      ),
      FilledButton.icon(
        key: const ValueKey('update_in_app_action'),
        onPressed: () => unawaited(
          service.startInAppUpdate(
            release: release,
            onBeforeAppExit: onBeforeAppExit,
          ),
        ),
        icon: Icon(
          isWindows
              ? Icons.system_update_alt_rounded
              : Icons.download_for_offline_rounded,
          size: 16,
        ),
        label: Text(isWindows ? '立即更新并重启' : '立即下载并安装'),
      ),
    ];
  }

  Widget _buildDialog(BuildContext context, UpdateService? service) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final notesText = release.notes.trim().isEmpty
        ? '包含界面交互优化、兼容性增强与问题修复。'
        : release.notes.trim();
    final canInApp = service != null && service.canInAppUpdate(release);
    final rawState = service?.installState ?? UpdateInstallState.idle;
    final state = (rawState.targetVersion == null ||
            rawState.targetVersion == release.version)
        ? rawState
        : UpdateInstallState.idle;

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
                  if (release.recommendedAssetSize != null &&
                      release.recommendedAssetSize! > 0)
                    Chip(
                      label: Text(
                        UpdateService.formatBytes(
                          release.recommendedAssetSize!,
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
                constraints: const BoxConstraints(maxHeight: 190),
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
              if (canInApp &&
                  (release.recommendedAssetSha256 != null ||
                      release.checksumAssetUrl != null)) ...[
                const SizedBox(height: 4),
                Row(
                  children: [
                    Icon(
                      Icons.verified_user_outlined,
                      size: 14,
                      color: colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        '已启用官方 GitHub HTTPS 校验与 SHA-256 完整性核验，不覆盖本地设置与观影记录。',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (service != null && state.isActive)
                _buildInstallPanel(context, service, state),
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
      actions: _buildActions(context, service, state, canInApp),
    );
  }

  @override
  Widget build(BuildContext context) {
    final service = updateService;
    if (service == null) {
      return _buildDialog(context, null);
    }
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) => _buildDialog(context, service),
    );
  }
}
