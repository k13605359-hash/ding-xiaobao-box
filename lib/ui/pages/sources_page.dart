import 'package:flutter/material.dart';

import '../../core/security/security_guard.dart';
import '../../data/models/video_source.dart';
import '../../data/repositories/source_repository.dart';
import '../../services/settings_service.dart';
import '../../services/vod_service.dart';

/// 源管理页：支持标准 JSON 接口与 M3U/M3U8（URL / 粘贴内容 / 本地文件）增删改查、测试连通与局域网隔离控制。
class SourcesPage extends StatelessWidget {
  const SourcesPage({
    super.key,
    required this.sourceRepository,
    required this.settingsController,
    required this.vodService,
  });

  final SourceRepository sourceRepository;
  final AppSettingsController settingsController;
  final VodService vodService;

  Future<void> _openEditor(
    BuildContext context, {
    required VideoSourceType initialType,
    VideoSource? existing,
  }) async {
    final result = await showDialog<VideoSource>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _SourceEditorDialog(
        initialType: existing?.type ?? initialType,
        existing: existing,
        allowLan: settingsController.allowLanSources,
        vodService: vodService,
      ),
    );
    if (result == null) {
      return;
    }
    if (existing != null) {
      vodService.clearCache(existing.id);
      await sourceRepository.updateSource(result);
    } else {
      await sourceRepository.addSource(result);
      if (settingsController.activeSourceId == null ||
          sourceRepository.findById(settingsController.activeSourceId) ==
              null) {
        await settingsController.setActiveSourceId(result.id);
      }
    }
  }

  Future<void> _confirmDelete(
    BuildContext context,
    VideoSource source,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除视频源'),
        content: Text('确认删除「${source.name}」吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }
    vodService.clearCache(source.id);
    await sourceRepository.deleteSource(source.id);
    if (settingsController.activeSourceId == source.id) {
      final next = sourceRepository.sources.isNotEmpty
          ? sourceRepository.sources.first.id
          : null;
      await settingsController.setActiveSourceId(next);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ListenableBuilder(
      listenable: Listenable.merge([sourceRepository, settingsController]),
      builder: (context, _) {
        final sources = sourceRepository.sources;
        final activeId = settingsController.activeSourceId;
        final allowLan = settingsController.allowLanSources;

        return SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 960),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '源管理',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '本软件不内置任何视频源，仅做纯数据协议解析（不执行外部脚本/爬虫/JS 沙箱）。全部配置仅保存在本机。',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Card(
                    child: SwitchListTile(
                      value: allowLan,
                      onChanged: (value) =>
                          settingsController.setAllowLanSources(value),
                      secondary: Icon(
                        allowLan
                            ? Icons.lan_outlined
                            : Icons.shield_outlined,
                      ),
                      title: const Text('允许局域网源（默认关闭）'),
                      subtitle: const Text(
                        '开启后可访问 192.168.x.x / 10.x / 172.16-31.x 内网源；'
                        '本机回环（127.0.0.1 / localhost）与链路本地（169.254.x.x）始终强制拦截。',
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      FilledButton.icon(
                        onPressed: () => _openEditor(
                          context,
                          initialType: VideoSourceType.standardJson,
                        ),
                        icon: const Icon(Icons.data_object_rounded),
                        label: const Text('添加标准 JSON 源'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: () => _openEditor(
                          context,
                          initialType: VideoSourceType.m3uPlaylist,
                        ),
                        icon: const Icon(Icons.playlist_play_rounded),
                        label: const Text('导入 M3U / M3U8 源'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  if (sources.isEmpty)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(28),
                        child: Column(
                          children: [
                            Icon(
                              Icons.subscriptions_outlined,
                              size: 44,
                              color: colorScheme.onSurfaceVariant
                                  .withValues(alpha: 0.65),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              '尚未添加任何视频源',
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '请点击上方按钮添加符合标准协议的 JSON 接口，或导入 M3U / M3U8 播放列表。',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  else
                    for (final source in sources) ...[
                      _SourceCard(
                        source: source,
                        isActive: source.id == activeId,
                        onSetActive: () =>
                            settingsController.setActiveSourceId(source.id),
                        onEdit: () => _openEditor(
                          context,
                          initialType: source.type,
                          existing: source,
                        ),
                        onDelete: () => _confirmDelete(context, source),
                      ),
                      const SizedBox(height: 10),
                    ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SourceCard extends StatelessWidget {
  const _SourceCard({
    required this.source,
    required this.isActive,
    required this.onSetActive,
    required this.onEdit,
    required this.onDelete,
  });

  final VideoSource source;
  final bool isActive;
  final VoidCallback onSetActive;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isJson = source.type == VideoSourceType.standardJson;

    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: isActive ? colorScheme.primary : colorScheme.outlineVariant,
          width: isActive ? 1.5 : 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Icon(
                  isJson ? Icons.data_object_rounded : Icons.playlist_play_rounded,
                  size: 20,
                  color: colorScheme.primary,
                ),
                Text(
                  source.name,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Chip(
                  label: Text(isJson ? 'JSON' : 'M3U'),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                if (isActive)
                  Chip(
                    avatar: const Icon(Icons.check_circle_rounded, size: 16),
                    label: const Text('当前源'),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
              ],
            ),
            const SizedBox(height: 8),
            SelectableText(
              source.displayLocation,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (!isActive)
                  FilledButton.tonalIcon(
                    onPressed: onSetActive,
                    icon: const Icon(Icons.radio_button_checked, size: 16),
                    label: const Text('设为当前'),
                  ),
                OutlinedButton.icon(
                  onPressed: onEdit,
                  icon: const Icon(Icons.edit_outlined, size: 16),
                  label: const Text('编辑'),
                ),
                OutlinedButton.icon(
                  onPressed: onDelete,
                  icon: const Icon(Icons.delete_outline_rounded, size: 16),
                  label: const Text('删除'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SourceEditorDialog extends StatefulWidget {
  const _SourceEditorDialog({
    required this.initialType,
    this.existing,
    required this.allowLan,
    required this.vodService,
  });

  final VideoSourceType initialType;
  final VideoSource? existing;
  final bool allowLan;
  final VodService vodService;

  @override
  State<_SourceEditorDialog> createState() => _SourceEditorDialogState();
}

class _SourceEditorDialogState extends State<_SourceEditorDialog> {
  late final VideoSourceType _type = widget.initialType;
  late M3uInputMode _m3uMode = widget.existing?.m3uInputMode ?? M3uInputMode.url;

  late final TextEditingController _nameController =
      TextEditingController(text: widget.existing?.name ?? '');
  late final TextEditingController _urlController =
      TextEditingController(text: widget.existing?.url ?? '');
  late final TextEditingController _inlineController =
      TextEditingController(text: widget.existing?.inlineContent ?? '');
  late final TextEditingController _filePathController =
      TextEditingController(text: widget.existing?.localFilePath ?? '');

  String? _validationError;
  String? _testMessage;
  bool _testing = false;

  @override
  void dispose() {
    _nameController.dispose();
    _urlController.dispose();
    _inlineController.dispose();
    _filePathController.dispose();
    super.dispose();
  }

  VideoSource? _buildDraft() {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      setState(() => _validationError = '请填写视频源名称。');
      return null;
    }

    if (_type == VideoSourceType.standardJson) {
      final url = _urlController.text.trim();
      final check = SecurityGuard.checkUrl(url, allowLan: widget.allowLan);
      if (!check.allowed) {
        setState(() => _validationError = check.message);
        return null;
      }
      setState(() => _validationError = null);
      return VideoSource(
        id: widget.existing?.id ??
            'src_${DateTime.now().microsecondsSinceEpoch}',
        name: name,
        type: VideoSourceType.standardJson,
        url: url,
        createdAt: widget.existing?.createdAt ?? DateTime.now(),
      );
    }

    // M3U / M3U8 模式校验。
    switch (_m3uMode) {
      case M3uInputMode.url:
        final url = _urlController.text.trim();
        final check = SecurityGuard.checkUrl(url, allowLan: widget.allowLan);
        if (!check.allowed) {
          setState(() => _validationError = check.message);
          return null;
        }
        setState(() => _validationError = null);
        return VideoSource(
          id: widget.existing?.id ??
              'src_${DateTime.now().microsecondsSinceEpoch}',
          name: name,
          type: VideoSourceType.m3uPlaylist,
          m3uInputMode: M3uInputMode.url,
          url: url,
          createdAt: widget.existing?.createdAt ?? DateTime.now(),
        );
      case M3uInputMode.inlineText:
        final content = _inlineController.text.trim();
        if (content.isEmpty) {
          setState(() => _validationError = '请粘贴 M3U / M3U8 列表内容。');
          return null;
        }
        setState(() => _validationError = null);
        return VideoSource(
          id: widget.existing?.id ??
              'src_${DateTime.now().microsecondsSinceEpoch}',
          name: name,
          type: VideoSourceType.m3uPlaylist,
          m3uInputMode: M3uInputMode.inlineText,
          inlineContent: content,
          createdAt: widget.existing?.createdAt ?? DateTime.now(),
        );
      case M3uInputMode.localFile:
        final path = _filePathController.text.trim();
        if (SecurityGuard.isUncOrDevicePath(path)) {
          setState(
            () => _validationError =
                '出于安全考虑，不支持网络共享（UNC）或设备路径，请选择本机磁盘上的 .m3u 或 .m3u8 文件。',
          );
          return null;
        }
        final lower = path.toLowerCase();
        if (path.isEmpty ||
            (!lower.endsWith('.m3u') && !lower.endsWith('.m3u8'))) {
          setState(() => _validationError = '请输入合法的本地 .m3u 或 .m3u8 文件路径。');
          return null;
        }
        setState(() => _validationError = null);
        return VideoSource(
          id: widget.existing?.id ??
              'src_${DateTime.now().microsecondsSinceEpoch}',
          name: name,
          type: VideoSourceType.m3uPlaylist,
          m3uInputMode: M3uInputMode.localFile,
          localFilePath: path,
          createdAt: widget.existing?.createdAt ?? DateTime.now(),
        );
    }
  }

  Future<void> _testDraft() async {
    final draft = _buildDraft();
    if (draft == null) {
      return;
    }
    setState(() {
      _testing = true;
      _testMessage = '正在检测…';
    });
    try {
      final summary = await widget.vodService.testSource(
        draft,
        allowLan: widget.allowLan,
      );
      if (!mounted) return;
      setState(() {
        _testing = false;
        _testMessage = summary;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _testing = false;
        _testMessage = '检测失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isJson = _type == VideoSourceType.standardJson;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return AlertDialog(
      title: Text(
        widget.existing != null
            ? '编辑视频源'
            : (isJson ? '添加标准 JSON 源' : '导入 M3U / M3U8 源'),
      ),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _nameController,
                decoration: const InputDecoration(
                  labelText: '源名称',
                  hintText: '例如：公开测试目录',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              if (!isJson) ...[
                SegmentedButton<M3uInputMode>(
                  segments: const [
                    ButtonSegment(
                      value: M3uInputMode.url,
                      label: Text('URL 链接'),
                    ),
                    ButtonSegment(
                      value: M3uInputMode.inlineText,
                      label: Text('粘贴内容'),
                    ),
                    ButtonSegment(
                      value: M3uInputMode.localFile,
                      label: Text('本地文件'),
                    ),
                  ],
                  selected: {_m3uMode},
                  onSelectionChanged: (selection) {
                    setState(() {
                      _m3uMode = selection.first;
                      _validationError = null;
                    });
                  },
                ),
                const SizedBox(height: 12),
              ],
              if (isJson || _m3uMode == M3uInputMode.url)
                TextField(
                  controller: _urlController,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(
                    labelText: isJson ? '标准 JSON 接口地址' : 'M3U / M3U8 链接地址',
                    hintText: isJson
                        ? 'https://example.com/api.php/provide/vod'
                        : 'https://example.com/playlist.m3u8',
                    border: const OutlineInputBorder(),
                  ),
                ),
              if (!isJson && _m3uMode == M3uInputMode.inlineText)
                TextField(
                  controller: _inlineController,
                  maxLines: 6,
                  decoration: const InputDecoration(
                    labelText: '粘贴 M3U / M3U8 文本内容',
                    hintText: '#EXTM3U\n#EXTINF:-1 group-title="示例",频道1\nhttps://example.com/live/1.m3u8',
                    border: OutlineInputBorder(),
                    alignLabelWithHint: true,
                  ),
                ),
              if (!isJson && _m3uMode == M3uInputMode.localFile)
                TextField(
                  controller: _filePathController,
                  decoration: const InputDecoration(
                    labelText: '本地 .m3u / .m3u8 文件完整路径',
                    hintText: '例如：D:\\videos\\list.m3u',
                    border: OutlineInputBorder(),
                  ),
                ),
              if (_validationError != null) ...[
                const SizedBox(height: 10),
                Text(
                  _validationError!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.error,
                  ),
                ),
              ],
              if (_testMessage != null) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerHighest.withValues(
                      alpha: 0.5,
                    ),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    _testMessage!,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _testing ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        OutlinedButton.icon(
          onPressed: _testing ? null : _testDraft,
          icon: const Icon(Icons.network_check_rounded, size: 18),
          label: const Text('测试连通性'),
        ),
        FilledButton(
          onPressed: _testing
              ? null
              : () {
                  final draft = _buildDraft();
                  if (draft != null) {
                    Navigator.of(context).pop(draft);
                  }
                },
          child: const Text('保存'),
        ),
      ],
    );
  }
}
