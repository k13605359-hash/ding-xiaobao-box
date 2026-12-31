import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/settings_service.dart';
import '../../services/update_installer.dart';
import '../../services/update_service.dart';

/// 发现新版本弹窗：
/// - 支持 Windows / Android 应用内一键下载、官方 SHA-256 校验与自动重启/调起系统安装；
/// - Android 从「允许安装未知应用」系统设置页返回前台时自动复检权限并续装；
/// - 始终保留浏览器下载页 / 复制链接与重新检查更新作为兜底方案；
/// - 未传入 [updateService] 时保持纯提示+外跳兼容行为。
class UpdateDialog extends StatefulWidget {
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

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog>
    with WidgetsBindingObserver {
  bool _resumingPermissionCheck = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final service = widget.updateService;
    if (service == null ||
        _resumingPermissionCheck ||
        service.platform != UpdatePlatform.android ||
        service.installState.stage != UpdateInstallStage.permissionRequired) {
      return;
    }
    _resumingPermissionCheck = true;
    unawaited(() async {
      try {
        final granted = await service.canAndroidRequestPackageInstalls();
        if (!mounted) return;
        if (granted &&
            service.installState.stage ==
                UpdateInstallStage.permissionRequired) {
          await service.installReadyUpdate(
            onBeforeAppExit: widget.onBeforeAppExit,
          );
        }
      } finally {
        _resumingPermissionCheck = false;
      }
    }());
  }

  Future<void> _copyLink(
    BuildContext context,
    String url, {
    bool closeDialog = false,
  }) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('已复制官方下载页链接，请打开浏览器粘贴下载。')));
    if (closeDialog) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _openDownloadPage(BuildContext context) async {
    final opened = await UpdateService.openReleasePageInBrowser(
      widget.release.releasePageUrl,
    );
    if (!context.mounted) return;
    if (opened) {
      Navigator.of(context).pop();
      return;
    }
    await _copyLink(context, widget.release.releasePageUrl, closeDialog: true);
  }

  Future<void> _openAndroidPermissionSettings(
    BuildContext context,
    UpdateService service,
  ) async {
    final opened = await service.openAndroidInstallPermissionSettings();
    if (!context.mounted || opened) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('无法直接打开系统权限页，请在系统设置 → 应用管理中手动开启「安装未知应用」。')),
    );
  }

  Future<void> _recheckUpdates(
    BuildContext context,
    UpdateService service,
  ) async {
    service.resetInstallState();
    final res = await service.checkForUpdates(
      manual: true,
      settings: widget.settingsController,
    );
    if (!context.mounted) return;
    if (res.status == UpdateCheckStatus.upToDate) {
      final messenger = ScaffoldMessenger.of(context);
      Navigator.of(context).pop();
      messenger.showSnackBar(const SnackBar(content: Text('当前已是最新版本')));
      return;
    }
    if (res.status == UpdateCheckStatus.updateAvailable &&
        res.release != null) {
      final latest = res.release!;
      String? normalizedSha(UpdateReleaseInfo release) =>
          release.recommendedAssetSha256?.trim().toLowerCase();
      final changed =
          latest.version != widget.release.version ||
          latest.recommendedAssetName != widget.release.recommendedAssetName ||
          latest.recommendedAssetUrl != widget.release.recommendedAssetUrl ||
          normalizedSha(latest) != normalizedSha(widget.release) ||
          latest.checksumAssetUrl != widget.release.checksumAssetUrl;
      if (changed) {
        Navigator.of(context).pop();
        await UpdateDialog.show(
          context,
          currentVersion: res.currentVersion,
          release: latest,
          settingsController: widget.settingsController,
          updateService: service,
          onBeforeAppExit: widget.onBeforeAppExit,
        );
        return;
      }
    }
    if (res.message.isNotEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(res.message)));
    }
  }

  Widget _buildOtherVersionBusyPanel(
    BuildContext context,
    UpdateInstallState rawState,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Container(
      key: const ValueKey('update_other_version_busy_panel'),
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
            Icons.downloading_rounded,
            size: 18,
            color: colorScheme.onTertiaryContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '当前正在后台处理旧版本 v${rawState.targetVersion}，取消旧任务后即可开始更新 v${widget.release.version}。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onTertiaryContainer,
              ),
            ),
          ),
        ],
      ),
    );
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
          ],
        ),
      );
    }

    if (state.stage == UpdateInstallStage.readyToInstall) {
      final isAndroid = service.platform == UpdatePlatform.android;
      return Container(
        key: const ValueKey('update_ready_panel'),
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: colorScheme.primaryContainer.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: colorScheme.primary),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.check_circle_rounded,
                  size: 18,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    state.message ?? '官方安装包 SHA-256 校验通过，随时可以安装更新。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            if (isAndroid) ...[
              const SizedBox(height: 6),
              Text(
                '提示：若系统提示「签名不一致」，请先卸载旧测试版再安装正式版，或复制链接手动下载。',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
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
                state.message ?? '请先在系统设置中开启「允许安装未知应用」，开启后返回会自动继续或点击「继续安装」。',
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

  Widget _buildFallbackButton(BuildContext context, bool isWindows) {
    if (isWindows) {
      return OutlinedButton.icon(
        onPressed: () => _openDownloadPage(context),
        icon: const Icon(Icons.open_in_new_rounded, size: 16),
        label: const Text('浏览器下载'),
      );
    }
    return OutlinedButton.icon(
      onPressed: () => _copyLink(context, widget.release.releasePageUrl),
      icon: const Icon(Icons.copy_rounded, size: 16),
      label: const Text('复制下载页链接'),
    );
  }

  List<Widget> _buildActions(
    BuildContext context,
    UpdateService? service,
    UpdateInstallState rawState,
    UpdateInstallState state,
    bool canInApp,
    bool otherVersionBusy,
  ) {
    if (!canInApp || service == null) {
      return [
        TextButton(
          onPressed: () async {
            await widget.settingsController.setIgnoredUpdateVersion(
              widget.release.version,
            );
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
            widget.release.recommendedAssetUrl ?? widget.release.releasePageUrl,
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

    if (otherVersionBusy) {
      return [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('稍后提醒'),
        ),
        FilledButton.tonalIcon(
          key: const ValueKey('update_cancel_other_version_button'),
          onPressed: service.cancelInAppUpdate,
          icon: const Icon(Icons.close_rounded, size: 16),
          label: Text('取消 v${rawState.targetVersion} 下载'),
        ),
      ];
    }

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
          key: const ValueKey('update_recheck_button'),
          onPressed: service.checking
              ? null
              : () => unawaited(_recheckUpdates(context, service)),
          child: const Text('重新检查'),
        ),
        OutlinedButton.icon(
          key: const ValueKey('update_open_permission_button'),
          onPressed: () =>
              unawaited(_openAndroidPermissionSettings(context, service)),
          icon: const Icon(Icons.settings_outlined, size: 16),
          label: const Text('去开启权限'),
        ),
        FilledButton.icon(
          key: const ValueKey('update_resume_install_button'),
          onPressed: () => unawaited(
            service.installReadyUpdate(onBeforeAppExit: widget.onBeforeAppExit),
          ),
          icon: const Icon(Icons.install_mobile_rounded, size: 16),
          label: const Text('已开启，继续安装'),
        ),
      ];
    }

    if (state.stage == UpdateInstallStage.readyToInstall) {
      final alreadyLaunchedAndroid =
          !isWindows && (state.message?.contains('已调起') ?? false);
      return [
        TextButton(
          key: const ValueKey('update_recheck_button'),
          onPressed: service.checking
              ? null
              : () => unawaited(_recheckUpdates(context, service)),
          child: const Text('重新检查'),
        ),
        _buildFallbackButton(context, isWindows),
        FilledButton.icon(
          key: const ValueKey('update_in_app_action'),
          onPressed: () => unawaited(
            service.installReadyUpdate(onBeforeAppExit: widget.onBeforeAppExit),
          ),
          icon: Icon(
            isWindows
                ? Icons.restart_alt_rounded
                : Icons.install_mobile_rounded,
            size: 16,
          ),
          label: Text(
            isWindows
                ? '立即安装并重启'
                : (alreadyLaunchedAndroid ? '重新调起安装' : '立即安装'),
          ),
        ),
      ];
    }

    if (state.stage == UpdateInstallStage.installing) {
      return [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ];
    }

    if (state.stage == UpdateInstallStage.failed) {
      return [
        TextButton(
          key: const ValueKey('update_recheck_button'),
          onPressed: service.checking
              ? null
              : () => unawaited(_recheckUpdates(context, service)),
          child: const Text('重新检查'),
        ),
        _buildFallbackButton(context, isWindows),
        FilledButton.icon(
          key: const ValueKey('update_in_app_action'),
          onPressed: () => unawaited(
            service.startInAppUpdate(
              release: widget.release,
              onBeforeAppExit: widget.onBeforeAppExit,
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
          await widget.settingsController.setIgnoredUpdateVersion(
            widget.release.version,
          );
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
      _buildFallbackButton(context, isWindows),
      FilledButton.icon(
        key: const ValueKey('update_in_app_action'),
        onPressed: () => unawaited(
          service.startInAppUpdate(
            release: widget.release,
            onBeforeAppExit: widget.onBeforeAppExit,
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
    final notesText = widget.release.notes.trim().isEmpty
        ? '包含界面交互优化、兼容性增强与问题修复。'
        : widget.release.notes.trim();
    final canInApp = service != null && service.canInAppUpdate(widget.release);
    final rawState = service?.installState ?? UpdateInstallState.idle;
    final otherVersionBusy =
        rawState.isBusy &&
        rawState.targetVersion != null &&
        rawState.targetVersion != widget.release.version;
    final state =
        (rawState.targetVersion == null ||
            rawState.targetVersion == widget.release.version)
        ? rawState
        : UpdateInstallState.idle;
    final showReadOnlyDirHint = canInApp && (service.windowsInstallDirReadOnly);

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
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
                    label: Text('当前 v${widget.currentVersion}'),
                    visualDensity: VisualDensity.compact,
                  ),
                  const Icon(Icons.arrow_forward_rounded, size: 16),
                  Chip(
                    backgroundColor: colorScheme.primary.withValues(
                      alpha: 0.16,
                    ),
                    label: Text(
                      '最新 v${widget.release.version}',
                      style: TextStyle(
                        color: colorScheme.primary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    visualDensity: VisualDensity.compact,
                  ),
                  if (widget.release.recommendedAssetSize != null &&
                      widget.release.recommendedAssetSize! > 0)
                    Chip(
                      label: Text(
                        UpdateService.formatBytes(
                          widget.release.recommendedAssetSize!,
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
              if (widget.release.recommendedAssetName != null) ...[
                const SizedBox(height: 10),
                Text(
                  '本设备推荐安装包：${widget.release.recommendedAssetName}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              if (canInApp &&
                  (widget.release.recommendedAssetSha256 != null ||
                      widget.release.checksumAssetUrl != null)) ...[
                const SizedBox(height: 4),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(
                        Icons.verified_user_outlined,
                        size: 14,
                        color: colorScheme.onSurfaceVariant,
                      ),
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
              if (showReadOnlyDirHint) ...[
                const SizedBox(height: 6),
                Container(
                  key: const ValueKey('update_readonly_dir_hint'),
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '提示：当前程序目录无写入权限，应用内升级将安装到当前用户目录（原有配置与观影记录自动保留）；如需覆盖原系统目录，请改用「浏览器下载」并以管理员权限运行。',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
              if (otherVersionBusy)
                _buildOtherVersionBusyPanel(context, rawState)
              else if (service != null && state.isActive)
                _buildInstallPanel(context, service, state),
              const SizedBox(height: 10),
              SelectableText(
                widget.release.releasePageUrl,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: _buildActions(
        context,
        service,
        rawState,
        state,
        canInApp,
        otherVersionBusy,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final service = widget.updateService;
    if (service == null) {
      return _buildDialog(context, null);
    }
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) => _buildDialog(context, service),
    );
  }
}
