import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../core/constants/app_meta.dart';
import '../../services/settings_service.dart';
import 'app_brand_logo.dart';
import 'picked_file.dart';

/// 软件级个性化设置弹窗：仅修改播放器自身显示名称与图标（支持一键选图与一键恢复默认）。
class BrandCustomizeDialog extends StatefulWidget {
  const BrandCustomizeDialog({
    super.key,
    required this.settingsController,
  });

  final AppSettingsController settingsController;

  static Future<void> show(
    BuildContext context, {
    required AppSettingsController settingsController,
  }) {
    return showDialog<void>(
      context: context,
      builder: (_) => BrandCustomizeDialog(
        settingsController: settingsController,
      ),
    );
  }

  @override
  State<BrandCustomizeDialog> createState() => _BrandCustomizeDialogState();
}

class _BrandCustomizeDialogState extends State<BrandCustomizeDialog> {
  late final TextEditingController _nameController = TextEditingController(
    text: widget.settingsController.customAppName,
  );
  String? _statusMessage;
  bool _isError = false;
  bool _busy = false;

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _pickLocalIcon() async {
    setState(() {
      _busy = true;
      _statusMessage = null;
      _isError = false;
    });
    try {
      const group = XTypeGroup(
        label: '图片文件',
        extensions: ['png', 'jpg', 'jpeg', 'webp', 'gif', 'bmp', 'ico'],
      );
      final file = await openFile(acceptedTypeGroups: const [group]);
      if (file == null) {
        if (mounted) setState(() => _busy = false);
        return;
      }
      final bytes = await readPickedFile(
        file,
        maxBytes: AppSettingsController.maxCustomIconBytes,
      );
      if (bytes == null) {
        if (!mounted) return;
        setState(() {
          _busy = false;
          _isError = true;
          _statusMessage = '图片超过 2 MB 上限，请选择更小的 PNG / JPG / WEBP 图标。';
        });
        return;
      }
      final err = await widget.settingsController.setCustomAppIconFromBytes(
        bytes,
        fileName: file.name,
      );
      if (!mounted) return;
      setState(() {
        _busy = false;
        _isError = err != null;
        _statusMessage = err ?? '已更换播放器图标（已安全拷贝至本地私有目录）。';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _isError = true;
        _statusMessage = '选择图片失败：$e';
      });
    }
  }

  Future<void> _saveAndClose() async {
    await widget.settingsController.setCustomAppName(_nameController.text);
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _resetAll() async {
    await widget.settingsController.resetBranding();
    _nameController.clear();
    if (!mounted) return;
    setState(() {
      _isError = false;
      _statusMessage = '已恢复默认名称「${AppMeta.appName}」与默认图标。';
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ListenableBuilder(
      listenable: Listenable.merge([widget.settingsController, _nameController]),
      builder: (context, _) {
        final previewName = _nameController.text.trim().isEmpty
            ? AppMeta.appName
            : _nameController.text.trim();

        return AlertDialog(
          title: const Text('修改播放器名称与图标'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '仅修改本软件自身顶栏与关于页的品牌名称和图标，不影响任何影片资料。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: colorScheme.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: colorScheme.outlineVariant),
                    ),
                    child: Row(
                      children: [
                        AppBrandLogo(
                          settingsController: widget.settingsController,
                          size: 44,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                previewName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '顶栏实时效果预览',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _nameController,
                    maxLength: AppSettingsController.maxCustomNameLength,
                    decoration: InputDecoration(
                      labelText: '自定义播放器名称',
                      hintText: AppMeta.appName,
                      helperText: '留空则显示默认名称「${AppMeta.appName}」',
                      suffixIcon: _nameController.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: '清空',
                              onPressed: () => _nameController.clear(),
                              icon: const Icon(Icons.close_rounded, size: 18),
                            ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: _busy ? null : _pickLocalIcon,
                        icon: const Icon(Icons.image_outlined, size: 18),
                        label: Text(_busy ? '读取中…' : '选择本地图片作图标'),
                      ),
                      if (widget.settingsController.customAppIconBytes != null)
                        OutlinedButton.icon(
                          onPressed: _busy
                              ? null
                              : () async {
                                  await widget.settingsController
                                      .clearCustomAppIcon();
                                  if (mounted) {
                                    setState(() {
                                      _isError = false;
                                      _statusMessage = '已恢复默认图标。';
                                    });
                                  }
                                },
                          icon: const Icon(Icons.restore_rounded, size: 18),
                          label: const Text('恢复默认图标'),
                        ),
                    ],
                  ),
                  if (_statusMessage != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _statusMessage!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: _isError
                            ? colorScheme.error
                            : colorScheme.primary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            if (widget.settingsController.hasCustomBranding ||
                _nameController.text.trim().isNotEmpty)
              TextButton(
                onPressed: _busy ? null : _resetAll,
                child: const Text('恢复全部默认'),
              ),
            TextButton(
              onPressed: _busy ? null : () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: _busy ? null : _saveAndClose,
              child: const Text('保存名称'),
            ),
          ],
        );
      },
    );
  }
}
