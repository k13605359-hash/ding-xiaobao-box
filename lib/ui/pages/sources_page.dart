import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/network/friendly_error.dart';
import '../../core/security/log_sanitizer.dart';
import '../../core/security/security_guard.dart';
import '../../data/models/video_source.dart';
import '../../data/parsers/subscription_parser.dart';
import '../../data/repositories/source_repository.dart';
import '../../services/settings_service.dart';
import '../../services/vod_service.dart';
import '../widgets/cinema_widgets.dart';
import '../widgets/picked_file.dart';

/// 视频源管理页（100% 聚焦标准 JSON 协议）：
/// - 添加单个标准 JSON 接口源（支持实时连通性测速）
/// - 批量导入订阅清单（支持远程链接 / 明文 JSON / Base64 / Base58 / 本地 .json 文件，
///   兼容 MoonTV `api_site` 与 TVBox `sites type:1`，自动跳过非标准/JS 爬虫，带并发测速与勾选预览）
/// - 局域网源隔离总开关（默认关闭）
class SourcesPage extends StatefulWidget {
  const SourcesPage({
    super.key,
    required this.sourceRepository,
    required this.settingsController,
    required this.vodService,
    this.openBatchImportSignal,
    this.openSingleAddSignal,
  });

  final SourceRepository sourceRepository;
  final AppSettingsController settingsController;
  final VodService vodService;
  final ValueNotifier<int>? openBatchImportSignal;
  final ValueNotifier<int>? openSingleAddSignal;

  @override
  State<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends State<SourcesPage> {
  final Map<String, String> _quickTestMessages = {};
  final Map<String, int> _latencyMs = {};
  final Set<String> _testingIds = {};
  String? _tagFilter;

  @override
  void initState() {
    super.initState();
    widget.openBatchImportSignal?.addListener(_handleExternalBatchImport);
    widget.openSingleAddSignal?.addListener(_handleExternalSingleAdd);
  }

  @override
  void dispose() {
    widget.openBatchImportSignal?.removeListener(_handleExternalBatchImport);
    widget.openSingleAddSignal?.removeListener(_handleExternalSingleAdd);
    super.dispose();
  }

  void _handleExternalBatchImport() {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_openBatchImportDialog());
      }
    });
  }

  void _handleExternalSingleAdd() {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_openEditor());
      }
    });
  }

  Future<void> _openEditor({VideoSource? existing}) async {
    final result = await showDialog<VideoSource>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _SourceEditorDialog(
        existing: existing,
        allowLan: widget.settingsController.allowLanSources,
        allowLanProvider: () => widget.settingsController.allowLanSources,
        vodService: widget.vodService,
      ),
    );
    if (result == null) return;
    if (existing != null) {
      widget.vodService.clearCache(existing.id);
      final urlChanged =
          VideoSource.normalizedUrlKey(existing.url) !=
          VideoSource.normalizedUrlKey(result.url);
      if (urlChanged) {
        // 真实更换接口站点时分配新源身份，避免旧站点的收藏与历史进度串片到新站点。
        var newId = 'src_${DateTime.now().microsecondsSinceEpoch}';
        if (newId == existing.id ||
            widget.sourceRepository.findById(newId) != null) {
          newId = '${newId}_1';
        }
        final isolated = result.copyWith(id: newId, createdAt: DateTime.now());
        await widget.sourceRepository.replaceSource(existing.id, isolated);
        if (widget.settingsController.activeSourceId == existing.id) {
          await widget.settingsController.setActiveSourceId(isolated.id);
        }
      } else {
        await widget.sourceRepository.updateSource(result);
      }
    } else {
      await widget.sourceRepository.addSource(result);
      if (widget.settingsController.activeSourceId == null ||
          widget.sourceRepository.findById(
                widget.settingsController.activeSourceId,
              ) ==
              null) {
        await widget.settingsController.setActiveSourceId(result.id);
      }
    }
  }

  Future<void> _openBatchImportDialog() async {
    final imported = await showDialog<List<VideoSource>>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _BatchSubscriptionDialog(
        allowLan: widget.settingsController.allowLanSources,
        allowLanProvider: () => widget.settingsController.allowLanSources,
        existingUrlKeys: widget.sourceRepository.existingUrlKeys,
        vodService: widget.vodService,
      ),
    );
    if (imported == null || imported.isEmpty) return;

    final added = await widget.sourceRepository.addSources(imported);
    if (added > 0 &&
        (widget.settingsController.activeSourceId == null ||
            widget.sourceRepository.findById(
                  widget.settingsController.activeSourceId,
                ) ==
                null)) {
      await widget.settingsController.setActiveSourceId(
        widget.sourceRepository.sources.first.id,
      );
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          added > 0 ? '批量导入完成：成功新增 $added 个标准 JSON 视频源。' : '所选视频源均已存在，未重复添加。',
        ),
      ),
    );
  }

  Future<void> _quickTest(VideoSource source) async {
    final watch = Stopwatch()..start();
    setState(() {
      _latencyMs.remove(source.id);
      _testingIds.add(source.id);
      _quickTestMessages[source.id] = '正在检测…';
    });
    try {
      final msg = await widget.vodService.testSource(
        source,
        allowLan: widget.settingsController.allowLanSources,
        allowLanProvider: () => widget.settingsController.allowLanSources,
      );
      if (!mounted) return;
      setState(() {
        _testingIds.remove(source.id);
        _latencyMs[source.id] = watch.elapsedMilliseconds;
        _quickTestMessages[source.id] = msg;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _testingIds.remove(source.id);
        _quickTestMessages[source.id] = FriendlyErrorFormatter.format(e);
      });
    }
  }

  Future<void> _editTags(VideoSource source) async {
    final controller = TextEditingController(text: source.tags.join('，'));
    final saved = await showDialog<List<String>>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('编辑「${source.name}」标签'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(labelText: '标签（用逗号分隔，如 主力，4K，动漫）'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(
              VideoSource.normalizeTags(controller.text.split(RegExp(r'[,，]'))),
            ),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (saved == null) return;
    await widget.sourceRepository.setSourceTags(source.id, saved);
  }

  Future<void> _confirmDelete(VideoSource source) async {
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
    if (confirmed != true) return;
    widget.vodService.clearCache(source.id);
    await widget.sourceRepository.deleteSource(source.id);
    if (_tagFilter != null &&
        !widget.sourceRepository.allTags.contains(_tagFilter) &&
        mounted) {
      setState(() => _tagFilter = null);
    }
    if (widget.settingsController.activeSourceId == source.id) {
      final next = widget.sourceRepository.sources.isNotEmpty
          ? widget.sourceRepository.sources.first.id
          : null;
      await widget.settingsController.setActiveSourceId(next);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.sourceRepository,
        widget.settingsController,
      ]),
      builder: (context, _) {
        final tags = widget.sourceRepository.allTags;
        final activeTagFilter =
            (_tagFilter != null && tags.contains(_tagFilter))
            ? _tagFilter
            : null;
        if (_tagFilter != null && activeTagFilter == null) {
          _tagFilter = null;
        }
        final sources = activeTagFilter == null
            ? widget.sourceRepository.sources
            : widget.sourceRepository.sourcesWithTag(activeTagFilter);
        final activeId = widget.settingsController.activeSourceId;
        final allowLan = widget.settingsController.allowLanSources;

        return SingleChildScrollView(
          primary: false,
          padding: const EdgeInsets.all(20),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 960),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '视频源',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '仅做标准 JSON 纯数据协议解析（不内置片源、不执行任何 JS/JAR 外部脚本插件）。所有配置仅保存在本机。',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      FilledButton.icon(
                        onPressed: _openBatchImportDialog,
                        icon: const Icon(Icons.playlist_add_rounded),
                        label: const Text('批量导入订阅清单'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: () => _openEditor(),
                        icon: const Icon(Icons.add_link_rounded),
                        label: const Text('添加单个 JSON 源'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Card(
                    child: SwitchListTile(
                      value: allowLan,
                      onChanged: (value) =>
                          widget.settingsController.setAllowLanSources(value),
                      secondary: Icon(
                        allowLan ? Icons.lan_outlined : Icons.shield_outlined,
                      ),
                      title: const Text('允许局域网源（默认关闭）'),
                      subtitle: const Text(
                        '开启后可访问 192.168.x.x / 10.x / 172.16-31.x 内网源；'
                        '本机回环（127.0.0.1 / localhost）与链路本地（169.254.x.x）始终强制拦截。',
                      ),
                    ),
                  ),
                  if (tags.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        FilterChip(
                          label: const Text('全部标签'),
                          selected: _tagFilter == null,
                          onSelected: (_) => setState(() => _tagFilter = null),
                        ),
                        for (final tag in tags)
                          FilterChip(
                            label: Text(tag),
                            selected: _tagFilter == tag,
                            onSelected: (_) => setState(() => _tagFilter = tag),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 16),
                  if (widget.sourceRepository.sources.isEmpty)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(30),
                        child: Column(
                          children: [
                            const MediaGlyph(
                              Icons.subscriptions_outlined,
                              large: true,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              '尚未添加任何视频源',
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '支持单个标准 MacCMS v10 JSON 接口，也支持一键粘贴 MoonTV / TVBox 批量 JSON 或 Base64 订阅清单。',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                                height: 1.55,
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
                        latencyMs: _latencyMs[source.id],
                        testing: _testingIds.contains(source.id),
                        testMessage: _quickTestMessages[source.id],
                        onSetActive: () => widget.settingsController
                            .setActiveSourceId(source.id),
                        onTest: () => _quickTest(source),
                        onEdit: () => _openEditor(existing: source),
                        onEditTags: () => _editTags(source),
                        onDelete: () => _confirmDelete(source),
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
    required this.testing,
    required this.latencyMs,
    required this.testMessage,
    required this.onSetActive,
    required this.onTest,
    required this.onEdit,
    required this.onEditTags,
    required this.onDelete,
  });

  final VideoSource source;
  final bool isActive;
  final bool testing;
  final int? latencyMs;
  final String? testMessage;
  final VoidCallback onSetActive;
  final VoidCallback onTest;
  final VoidCallback onEdit;
  final VoidCallback onEditTags;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final statusColor = testing
        ? colorScheme.primary
        : latencyMs == null
        ? colorScheme.error
        : colorScheme.tertiary;
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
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
                const MediaGlyph(Icons.data_object_rounded),
                Text(
                  source.name,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Chip(
                  label: Text('JSON'),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                if (isActive)
                  Chip(
                    avatar: Icon(
                      Icons.check_circle_rounded,
                      size: 16,
                      color: colorScheme.primary,
                    ),
                    label: const Text('当前源'),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                for (final tag in source.tags)
                  Chip(
                    label: Text(tag),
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
            if (testMessage != null) ...[
              const SizedBox(height: 8),
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: .09),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: statusColor.withValues(alpha: .28)),
                ),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Icon(
                      testing
                          ? Icons.network_check_rounded
                          : latencyMs == null
                          ? Icons.error_outline_rounded
                          : Icons.check_circle_outline_rounded,
                      color: statusColor,
                      size: 17,
                    ),
                    if (latencyMs != null)
                      Text(
                        '$latencyMs ms',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: statusColor,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    Text(
                      testMessage!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            ],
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
                  onPressed: testing ? null : onTest,
                  icon: const Icon(Icons.network_check_rounded, size: 16),
                  label: Text(testing ? '测速中…' : '测速'),
                ),
                OutlinedButton.icon(
                  onPressed: onEdit,
                  icon: const Icon(Icons.edit_outlined, size: 16),
                  label: const Text('编辑'),
                ),
                OutlinedButton.icon(
                  onPressed: onEditTags,
                  icon: const Icon(Icons.sell_outlined, size: 16),
                  label: const Text('标签'),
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

/// 单个标准 JSON 视频源编辑弹窗。
class _SourceEditorDialog extends StatefulWidget {
  const _SourceEditorDialog({
    this.existing,
    required this.allowLan,
    required this.allowLanProvider,
    required this.vodService,
  });

  final VideoSource? existing;
  final bool allowLan;
  final bool Function() allowLanProvider;
  final VodService vodService;

  @override
  State<_SourceEditorDialog> createState() => _SourceEditorDialogState();
}

class _SourceEditorDialogState extends State<_SourceEditorDialog> {
  late final TextEditingController _nameController = TextEditingController(
    text: widget.existing?.name ?? '',
  );
  late final TextEditingController _urlController = TextEditingController(
    text: widget.existing?.url ?? '',
  );
  final TextEditingController _jsonPasteController = TextEditingController();

  bool _showJsonPasteBox = false;
  String? _quickImportMessage;
  bool _quickImportIsWarning = false;
  String? _validationError;
  String? _testMessage;
  bool _testing = false;

  @override
  void dispose() {
    _nameController.dispose();
    _urlController.dispose();
    _jsonPasteController.dispose();
    super.dispose();
  }

  void _applyParsedJsonText(String rawText) {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _validationError = '请先粘贴 JSON 文本或选择本地 .json 文件。';
        _quickImportMessage = null;
      });
      return;
    }
    try {
      final result = SubscriptionParser.parse(
        trimmed,
        allowLan: widget.allowLanProvider(),
      );
      final first = result.candidates.first;
      _nameController.text = first.name;
      _urlController.text = first.url;
      setState(() {
        _validationError = null;
        if (result.candidates.length == 1) {
          _quickImportIsWarning = false;
          _quickImportMessage = '已自动识别并填入标准源「${first.name}」。';
        } else {
          _quickImportIsWarning = true;
          _quickImportMessage =
              '检测到共 ${result.candidates.length} 个源，已填入第 1 个；如需全部导入请使用批量导入订阅。';
        }
      });
    } catch (e) {
      setState(() {
        _quickImportMessage = null;
        _validationError = FriendlyErrorFormatter.format(e);
      });
    }
  }

  Future<void> _pickLocalJsonFile() async {
    try {
      const group = XTypeGroup(
        label: 'JSON / 订阅文本文件',
        extensions: ['json', 'txt'],
      );
      final file = await openFile(acceptedTypeGroups: const [group]);
      if (file == null) return;
      final bytes = await readPickedFile(file, maxBytes: 5 * 1024 * 1024);
      if (bytes == null) {
        if (!mounted) return;
        setState(() => _validationError = '所选文件超过 5 MB 安全上限。');
        return;
      }
      final text = utf8.decode(bytes, allowMalformed: true);
      if (!mounted) return;
      _jsonPasteController.text = text;
      _applyParsedJsonText(text);
    } catch (e) {
      if (!mounted) return;
      setState(() => _validationError = FriendlyErrorFormatter.format(e));
    }
  }

  VideoSource? _buildDraft() {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      setState(() => _validationError = '请填写视频源名称。');
      return null;
    }
    if (name.characters.length > VideoSource.maxNameLength) {
      setState(
        () => _validationError = '视频源名称最多 ${VideoSource.maxNameLength} 个字符。',
      );
      return null;
    }
    final url = _urlController.text.trim();
    final check = SecurityGuard.checkUrl(
      url,
      allowLan: widget.allowLanProvider(),
    );
    if (!check.allowed) {
      setState(() => _validationError = check.message);
      return null;
    }
    setState(() => _validationError = null);
    return VideoSource(
      id: widget.existing?.id ?? 'src_${DateTime.now().microsecondsSinceEpoch}',
      name: name,
      type: VideoSourceType.standardJson,
      url: url,
      createdAt: widget.existing?.createdAt ?? DateTime.now(),
      tags: widget.existing?.tags ?? const [],
    );
  }

  Future<void> _testDraft() async {
    final draft = _buildDraft();
    if (draft == null) return;
    setState(() {
      _testing = true;
      _testMessage = '正在检测连通性…';
    });
    try {
      final summary = await widget.vodService.testSource(
        draft,
        allowLan: widget.allowLanProvider(),
        allowLanProvider: widget.allowLanProvider,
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
        _testMessage = FriendlyErrorFormatter.format(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return AlertDialog(
      title: Text(widget.existing != null ? '编辑视频源' : '添加单个标准 JSON 源'),
      content: SizedBox(
        width: 500,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _testing
                        ? null
                        : () => setState(
                            () => _showJsonPasteBox = !_showJsonPasteBox,
                          ),
                    icon: const Icon(Icons.content_paste_go_rounded, size: 17),
                    label: Text(
                      _showJsonPasteBox ? '收起 JSON 粘贴框' : '粘贴 JSON 识别',
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: _testing ? null : _pickLocalJsonFile,
                    icon: const Icon(Icons.folder_open_rounded, size: 17),
                    label: const Text('选择本地 JSON 文件'),
                  ),
                ],
              ),
              if (_showJsonPasteBox) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _jsonPasteController,
                  minLines: 3,
                  maxLines: 6,
                  decoration: const InputDecoration(
                    labelText: '粘贴单源或订阅 JSON 文本',
                    hintText:
                        '支持 {"name":"测试源","url":"https://.../api.php/provide/vod"}、MoonTV 或 TVBox JSON',
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.tonalIcon(
                    onPressed: _testing
                        ? null
                        : () => _applyParsedJsonText(_jsonPasteController.text),
                    icon: const Icon(Icons.auto_fix_high_rounded, size: 17),
                    label: const Text('识别并填入'),
                  ),
                ),
              ],
              if (_quickImportMessage != null) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color:
                        (_quickImportIsWarning
                                ? const Color(0xFFF59E0B)
                                : const Color(0xFF22C55E))
                            .withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    _quickImportMessage!,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _nameController,
                maxLength: VideoSource.maxNameLength,
                decoration: const InputDecoration(
                  labelText: '源名称',
                  hintText: '例如：公开测试目录',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _urlController,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: '标准 JSON 接口地址',
                  hintText: 'https://example.com/api.php/provide/vod',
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
                    color: colorScheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(_testMessage!, style: theme.textTheme.bodySmall),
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

/// 批量订阅清单导入弹窗（支持远程链接 / 明文 JSON / Base64 / Base58 / 本地 .json 文件 + 并发测速预览）。
class _BatchSubscriptionDialog extends StatefulWidget {
  const _BatchSubscriptionDialog({
    required this.allowLan,
    required this.allowLanProvider,
    required this.existingUrlKeys,
    required this.vodService,
  });

  final bool allowLan;
  final bool Function() allowLanProvider;
  final Set<String> existingUrlKeys;
  final VodService vodService;

  @override
  State<_BatchSubscriptionDialog> createState() =>
      _BatchSubscriptionDialogState();
}

class _BatchSubscriptionDialogState extends State<_BatchSubscriptionDialog> {
  final TextEditingController _urlController = TextEditingController();
  final TextEditingController _contentController = TextEditingController();

  bool _fetchingUrl = false;
  bool _probing = false;
  String? _errorText;
  SubscriptionParseResult? _parsed;
  final Set<int> _selectedIndices = {};
  final Map<int, SubscriptionProbeStatus> _probeStatus = {};
  final Map<int, String> _probeMessages = {};

  @override
  void dispose() {
    _urlController.dispose();
    _contentController.dispose();
    super.dispose();
  }

  Future<void> _fetchFromUrl() async {
    final url = _urlController.text.trim();
    if (url.isEmpty) {
      setState(() => _errorText = '请先输入订阅链接（http:// 或 https://）。');
      return;
    }
    setState(() {
      _fetchingUrl = true;
      _errorText = null;
    });
    try {
      final text = await widget.vodService.fetchSubscriptionText(
        url,
        allowLan: widget.allowLanProvider(),
        allowLanProvider: widget.allowLanProvider,
      );
      if (!mounted) return;
      _contentController.text = text;
      setState(() => _fetchingUrl = false);
      _parseInput();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _fetchingUrl = false;
        _errorText = FriendlyErrorFormatter.format(e);
      });
    }
  }

  Future<void> _pickLocalJsonFile() async {
    try {
      const group = XTypeGroup(
        label: 'JSON / 订阅文本文件',
        extensions: ['json', 'txt'],
      );
      final file = await openFile(acceptedTypeGroups: const [group]);
      if (file == null) return;
      final bytes = await readPickedFile(file, maxBytes: 5 * 1024 * 1024);
      if (bytes == null) {
        if (!mounted) return;
        setState(() => _errorText = '所选文件超过 5 MB 安全上限。');
        return;
      }
      final text = utf8.decode(bytes, allowMalformed: true);
      if (!mounted) return;
      _contentController.text = text;
      _parseInput();
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorText = '读取本地文件失败：$e');
    }
  }

  void _parseInput() {
    setState(() => _errorText = null);
    try {
      final result = SubscriptionParser.parse(
        _contentController.text,
        allowLan: widget.allowLanProvider(),
        existingUrlKeys: widget.existingUrlKeys,
      );
      _selectedIndices
        ..clear()
        ..addAll([
          for (var i = 0; i < result.candidates.length; i++)
            if (!result.candidates[i].alreadyExists) i,
        ]);
      _probeStatus.clear();
      _probeMessages.clear();
      setState(() => _parsed = result);
    } catch (e) {
      setState(() => _errorText = FriendlyErrorFormatter.format(e));
    }
  }

  Future<void> _probeAllCandidates() async {
    final parsed = _parsed;
    if (parsed == null || _probing) return;

    setState(() {
      _probing = true;
      for (var i = 0; i < parsed.candidates.length; i++) {
        _probeStatus[i] = SubscriptionProbeStatus.checking;
        _probeMessages[i] = '测速中…';
      }
    });

    const maxConcurrency = 4;
    var cursor = 0;

    Future<void> worker() async {
      while (mounted) {
        final idx = cursor;
        if (idx >= parsed.candidates.length) return;
        cursor += 1;
        final candidate = parsed.candidates[idx];
        final res = await widget.vodService.probeSourceLatency(
          candidate.url,
          allowLan: widget.allowLanProvider(),
          allowLanProvider: widget.allowLanProvider,
        );
        if (!mounted) return;
        setState(() {
          _probeStatus[idx] = res.ok
              ? SubscriptionProbeStatus.ok
              : SubscriptionProbeStatus.failed;
          _probeMessages[idx] = res.message;
        });
      }
    }

    await Future.wait([for (var w = 0; w < maxConcurrency; w++) worker()]);
    if (mounted) {
      setState(() => _probing = false);
    }
  }

  void _confirmImport() {
    final parsed = _parsed;
    if (parsed == null || _selectedIndices.isEmpty) return;
    final now = DateTime.now();
    final baseMicros = now.microsecondsSinceEpoch;
    final selected = <VideoSource>[];
    final sorted = _selectedIndices.toList()..sort();
    for (var k = 0; k < sorted.length; k++) {
      final candidate = parsed.candidates[sorted[k]];
      selected.add(
        candidate.toVideoSource(id: 'sub_${baseMicros}_$k', createdAt: now),
      );
    }
    Navigator.of(context).pop(selected);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final parsed = _parsed;

    return AlertDialog(
      title: Text(parsed == null ? '批量导入订阅清单' : '确认导入标准 JSON 源'),
      content: SizedBox(
        width: 600,
        child: parsed == null
            ? SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '支持 MoonTV（api_site）与 TVBox（sites 标准接口）的明文 JSON、Base64 或 Base58 订阅；'
                      '自动跳过非标准接口与 JS/JAR 爬虫插件。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _urlController,
                            keyboardType: TextInputType.url,
                            decoration: const InputDecoration(
                              labelText: '方式一：远程订阅链接（可选）',
                              hintText: 'https://example.com/sub.json',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.tonal(
                          onPressed: _fetchingUrl ? null : _fetchFromUrl,
                          child: Text(_fetchingUrl ? '拉取中…' : '拉取链接'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          onPressed: () async {
                            final clip = await Clipboard.getData(
                              Clipboard.kTextPlain,
                            );
                            if (clip?.text != null && clip!.text!.isNotEmpty) {
                              _contentController.text = clip.text!;
                              setState(() => _errorText = null);
                            }
                          },
                          icon: const Icon(
                            Icons.content_paste_rounded,
                            size: 16,
                          ),
                          label: const Text('从剪贴板粘贴'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _pickLocalJsonFile,
                          icon: const Icon(Icons.file_open_outlined, size: 16),
                          label: const Text('选择本地 .json 文件'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _contentController,
                      maxLines: 7,
                      decoration: const InputDecoration(
                        labelText: '方式二：直接粘贴 JSON / Base64 / Base58 订阅文本',
                        hintText:
                            '{"api_site":{"demo":{"name":"示例站","api":"https://example.com/api.php/provide/vod"}}}',
                        alignLabelWithHint: true,
                      ),
                    ),
                    if (_errorText != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        _errorText!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.error,
                        ),
                      ),
                    ],
                  ],
                ),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Chip(
                        label: Text(parsed.formatLabel),
                        visualDensity: VisualDensity.compact,
                      ),
                      Text(
                        '发现 ${parsed.candidates.length} 个标准 JSON 源',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (parsed.totalSkipped > 0)
                        Text(
                          '（已自动跳过 ${parsed.totalSkipped} 条非标准/重复/不安全项）',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: _probing ? null : _probeAllCandidates,
                        icon: const Icon(Icons.speed_rounded, size: 16),
                        label: Text(_probing ? '正在并发测速…' : '一键测速校验'),
                      ),
                      OutlinedButton(
                        onPressed: () {
                          setState(() {
                            _selectedIndices
                              ..clear()
                              ..addAll([
                                for (
                                  var i = 0;
                                  i < parsed.candidates.length;
                                  i++
                                )
                                  if (!parsed.candidates[i].alreadyExists) i,
                              ]);
                          });
                        },
                        child: const Text('全选新源'),
                      ),
                      if (_probeStatus.values.any(
                        (s) => s == SubscriptionProbeStatus.ok,
                      ))
                        OutlinedButton(
                          onPressed: () {
                            setState(() {
                              _selectedIndices
                                ..clear()
                                ..addAll([
                                  for (
                                    var i = 0;
                                    i < parsed.candidates.length;
                                    i++
                                  )
                                    if (_probeStatus[i] ==
                                            SubscriptionProbeStatus.ok &&
                                        !parsed.candidates[i].alreadyExists)
                                      i,
                                ]);
                            });
                          },
                          child: const Text('仅选测速可用'),
                        ),
                      TextButton(
                        onPressed: () =>
                            setState(() => _selectedIndices.clear()),
                        child: const Text('取消全选'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 320),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: parsed.candidates.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final item = parsed.candidates[index];
                        final checked = _selectedIndices.contains(index);
                        final status =
                            _probeStatus[index] ?? SubscriptionProbeStatus.idle;
                        final probeMsg = _probeMessages[index];

                        return CheckboxListTile(
                          dense: true,
                          value: checked,
                          onChanged: (v) {
                            setState(() {
                              if (v == true) {
                                _selectedIndices.add(index);
                              } else {
                                _selectedIndices.remove(index);
                              }
                            });
                          },
                          title: Row(
                            children: [
                              Flexible(
                                child: Text(
                                  item.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (item.alreadyExists) ...[
                                const SizedBox(width: 6),
                                Text(
                                  '已存在',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ],
                          ),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                LogSanitizer.sanitize(item.url),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                              if (probeMsg != null)
                                Text(
                                  probeMsg,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: status == SubscriptionProbeStatus.ok
                                        ? const Color(0xFF22C55E)
                                        : status ==
                                              SubscriptionProbeStatus.failed
                                        ? colorScheme.error
                                        : colorScheme.primary,
                                  ),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
      ),
      actions: [
        if (parsed != null)
          TextButton(
            onPressed: _probing ? null : () => setState(() => _parsed = null),
            child: const Text('返回修改'),
          ),
        TextButton(
          onPressed: (_fetchingUrl || _probing)
              ? null
              : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        if (parsed == null)
          FilledButton.icon(
            onPressed: _fetchingUrl ? null : _parseInput,
            icon: const Icon(Icons.auto_fix_high_rounded, size: 18),
            label: const Text('解析清单'),
          )
        else
          FilledButton.icon(
            onPressed: _selectedIndices.isEmpty ? null : _confirmImport,
            icon: const Icon(Icons.check_rounded, size: 18),
            label: Text('导入已选 (${_selectedIndices.length})'),
          ),
      ],
    );
  }
}
