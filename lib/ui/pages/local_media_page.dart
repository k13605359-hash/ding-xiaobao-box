import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/security/security_guard.dart';
import '../../services/app_player_controller.dart';
import '../../services/settings_service.dart';
import '../../services/subtitle_service.dart';
import '../widgets/cinema_widgets.dart';
import '../widgets/player_viewport.dart';

/// 本地媒体播放条目（仅存当次会话，绝不写入 JSON 备份）。
class LocalMediaItem {
  const LocalMediaItem({
    required this.path,
    required this.fileName,
    this.sizeBytes,
  });

  final String path;
  final String fileName;
  final int? sizeBytes;
}

/// 项 5：本地视频 / 文件夹直接播放页（纯壳零源也能立刻看片，铁律 A & C 严格隔离）。
class LocalMediaPage extends StatefulWidget {
  const LocalMediaPage({
    super.key,
    required this.playerController,
    required this.settingsController,
    this.subtitleService,
    this.pickFiles,
  });

  static const Set<String> supportedMediaExtensions = {
    'mp4',
    'mkv',
    'webm',
    'mov',
    'avi',
    'flv',
    'ts',
    'm4v',
    'm3u8',
    'mp3',
    'flac',
  };

  /// 浅层安全扫描本地文件夹下的媒体文件（过滤隐藏文件、非媒体后缀与 UNC/设备路径）。
  static Future<List<LocalMediaItem>> scanDirectoryShallow(
    String rawDirPath,
  ) async {
    final trimmed = rawDirPath.trim();
    if (!SecurityGuard.isSafeLocalMediaPath(trimmed)) {
      return const [];
    }
    final dir = Directory(trimmed);
    if (!await dir.exists()) {
      return const [];
    }
    final items = <LocalMediaItem>[];
    await for (final entity in dir.list(recursive: false, followLinks: false)) {
      if (entity is! File) continue;
      final path = entity.path;
      if (!SecurityGuard.isSafeLocalMediaPath(path)) continue;
      final name = extractFileName(path);
      if (name.isEmpty || name.startsWith('.')) continue;
      if (!isSupportedMediaFileName(name)) continue;
      int? size;
      try {
        size = await entity.length();
      } catch (_) {}
      items.add(LocalMediaItem(path: path, fileName: name, sizeBytes: size));
    }
    items.sort(
      (a, b) => a.fileName.toLowerCase().compareTo(b.fileName.toLowerCase()),
    );
    return items;
  }

  static bool isSupportedMediaFileName(String fileName) {
    final dot = fileName.lastIndexOf('.');
    if (dot < 0 || dot == fileName.length - 1) return false;
    final ext = fileName.substring(dot + 1).toLowerCase();
    return supportedMediaExtensions.contains(ext);
  }

  static String extractFileName(String path) {
    final normalized = path.replaceAll('\\', '/');
    final idx = normalized.lastIndexOf('/');
    return idx >= 0 && idx < normalized.length - 1
        ? normalized.substring(idx + 1)
        : normalized;
  }

  final AppPlayerController playerController;
  final AppSettingsController settingsController;
  final SubtitleService? subtitleService;
  final Future<List<XFile>> Function()? pickFiles;

  @override
  State<LocalMediaPage> createState() => _LocalMediaPageState();
}

class _LocalMediaPageState extends State<LocalMediaPage> {
  final GlobalKey<VideoState> _videoKey = GlobalKey<VideoState>();
  final FocusNode _playerFocusNode = FocusNode(debugLabel: 'LocalPlayerFocus');
  final Object _callbackOwner = Object();

  final List<LocalMediaItem> _playlist = [];
  int? _playingIndex;
  String? _hintText;
  bool _scanning = false;

  bool get _isDesktop =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  @override
  void dispose() {
    _playerFocusNode.dispose();
    unawaited(widget.playerController.leavePage(_callbackOwner));
    super.dispose();
  }

  void _restorePlayerFocus() {
    final focusCtx = FocusManager.instance.primaryFocus?.context;
    if (focusCtx != null &&
        (focusCtx.widget is EditableText ||
            focusCtx.findAncestorWidgetOfExactType<EditableText>() != null)) {
      return;
    }
    if (mounted) {
      _playerFocusNode.requestFocus();
    }
  }

  Future<void> _pickMediaFiles() async {
    final files =
        await (widget.pickFiles?.call() ??
            openFiles(
              acceptedTypeGroups: [
                XTypeGroup(
                  label: '本地视频/音频文件',
                  extensions: LocalMediaPage.supportedMediaExtensions.toList(),
                ),
              ],
            ));
    if (!mounted || files.isEmpty) return;

    final added = <LocalMediaItem>[];
    var rejected = 0;
    for (final file in files) {
      final path = file.path.trim();
      if (!SecurityGuard.isSafeLocalMediaPath(path)) {
        rejected += 1;
        continue;
      }
      final name = file.name.trim().isNotEmpty
          ? file.name.trim()
          : LocalMediaPage.extractFileName(path);
      if (!LocalMediaPage.isSupportedMediaFileName(name)) {
        rejected += 1;
        continue;
      }
      int? size;
      try {
        size = await file.length();
      } catch (_) {}
      if (!_playlist.any((e) => e.path == path)) {
        added.add(LocalMediaItem(path: path, fileName: name, sizeBytes: size));
      }
    }

    if (!mounted) return;
    if (added.isEmpty && rejected > 0) {
      setState(() {
        _hintText = '所选文件包含不支持格式或被安全策略拦截的路径（已忽略 $rejected 项）。';
      });
      return;
    }
    if (added.isEmpty) return;

    final firstNewIndex = _playlist.length;
    setState(() {
      _playlist.addAll(added);
      _hintText = rejected > 0
          ? '已添加 ${added.length} 个文件（忽略 $rejected 个非媒体或不安全路径）。'
          : '已添加 ${added.length} 个本地媒体文件。';
    });
    if (_playingIndex == null) {
      unawaited(_playAt(firstNewIndex));
    }
  }

  Future<void> _pickDirectory() async {
    if (!_isDesktop) return;
    final dirPath = await getDirectoryPath(confirmButtonText: '扫描此文件夹');
    if (!mounted || dirPath == null || dirPath.trim().isEmpty) return;

    if (!SecurityGuard.isSafeLocalMediaPath(dirPath)) {
      setState(() {
        _hintText = '安全拦截：不允许扫描 UNC 网络共享或设备路径。';
      });
      return;
    }

    setState(() {
      _scanning = true;
      _hintText = '正在扫描文件夹中的视频文件…';
    });
    try {
      final scanned = await LocalMediaPage.scanDirectoryShallow(dirPath);
      if (!mounted) return;
      if (scanned.isEmpty) {
        setState(() {
          _scanning = false;
          _hintText = '该文件夹下未找到可播放的视频或音频文件。';
        });
        return;
      }
      setState(() {
        _scanning = false;
        _playlist
          ..clear()
          ..addAll(scanned);
        _playingIndex = null;
        _hintText = '已从文件夹加载 ${scanned.length} 个媒体文件（仅当次会话有效，不写入备份）。';
      });
      unawaited(_playAt(0));
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _scanning = false;
        _hintText = '扫描文件夹失败，请检查目录读取权限。';
      });
    }
  }

  Future<void> _playAt(int index) async {
    if (index < 0 || index >= _playlist.length) return;
    final item = _playlist[index];
    setState(() {
      _playingIndex = index;
      _hintText = '正在播放：${item.fileName}';
    });
    final ok = await widget.playerController.openLocalFile(
      item.path,
      title: item.fileName,
      rate: widget.settingsController.playbackSpeed,
      callbackOwner: _callbackOwner,
      onCompleted: () => _handleLocalCompleted(index),
    );
    if (!mounted) return;
    if (!ok) {
      setState(() {
        _hintText = widget.playerController.statusText;
      });
    }
    _restorePlayerFocus();
  }

  void _handleLocalCompleted(int completedIndex) {
    if (!mounted || !widget.settingsController.autoPlayNext) return;
    if (_playingIndex != completedIndex) return;
    final next = completedIndex + 1;
    if (next < _playlist.length) {
      unawaited(_playAt(next));
    }
  }

  void _playAdjacent(int step) {
    final current = _playingIndex;
    if (current == null || _playlist.isEmpty) return;
    final target = current + step;
    if (target < 0 || target >= _playlist.length) return;
    unawaited(_playAt(target));
  }

  String _formatSize(int? bytes) {
    if (bytes == null || bytes <= 0) return '';
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final hasPrev = _playingIndex != null && _playingIndex! > 0;
    final hasNext =
        _playingIndex != null && _playingIndex! < _playlist.length - 1;

    return PlayerKeyboardScope(
      focusNode: _playerFocusNode,
      videoKey: _videoKey,
      playerController: widget.playerController,
      settingsController: widget.settingsController,
      onPreviousEpisode: hasPrev ? () => _playAdjacent(-1) : null,
      onNextEpisode: hasNext ? () => _playAdjacent(1) : null,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const MediaGlyph(Icons.folder_rounded),
                  const SizedBox(width: 8),
                  Text(
                    '本地播放',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              FilledButton.icon(
                key: const ValueKey('local_pick_files_btn'),
                onPressed: _scanning ? null : _pickMediaFiles,
                icon: const Icon(Icons.video_file_outlined),
                label: const Text('选择视频文件'),
              ),
              if (_isDesktop)
                FilledButton.tonalIcon(
                  key: const ValueKey('local_pick_dir_btn'),
                  onPressed: _scanning ? null : _pickDirectory,
                  icon: const Icon(Icons.create_new_folder_outlined),
                  label: const Text('打开文件夹'),
                ),
              if (_playlist.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: () {
                    setState(() {
                      _playlist.clear();
                      _playingIndex = null;
                      _hintText = '已清空本次本地播放列表。';
                    });
                    unawaited(
                      widget.playerController.leavePage(_callbackOwner),
                    );
                  },
                  icon: const Icon(Icons.clear_all_rounded),
                  label: const Text('清空列表'),
                ),
            ],
          ),
          const SizedBox(height: 12),
          PlayerViewport(
            videoKey: _videoKey,
            playerController: widget.playerController,
            settingsController: widget.settingsController,
            subtitleService: widget.subtitleService,
            statusOverride: _hintText,
            emptyHint: '选择本机视频或文件夹即可直接播放，无需添加任何视频源',
            onPreviousEpisode: hasPrev ? () => _playAdjacent(-1) : null,
            onNextEpisode: hasNext ? () => _playAdjacent(1) : null,
            onRequestFocus: _restorePlayerFocus,
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: colorScheme.outlineVariant),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.shield_outlined,
                  size: 18,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '支持 mp4 / mkv / webm / mov / avi / flv / ts / m4v / m3u8 / mp3 / flac。'
                    '本地播放列表仅在当次会话生效，绝不导出到备份文件，切回网络源时自动恢复严格网络白名单。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          if (_playlist.isEmpty)
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 28,
                ),
                child: Column(
                  children: [
                    const MediaGlyph(
                      Icons.movie_creation_outlined,
                      large: true,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      '还没有加载本地视频',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _isDesktop
                          ? '点击上方「选择视频文件」或「打开文件夹」即可开始看片，支持上一集/下一集连播、倍速、字幕导入与快捷键。'
                          : '点击上方「选择视频文件」即可直接播放手机里的影片，支持倍速、外挂字幕与触屏手势。',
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
            Card(
              margin: EdgeInsets.zero,
              clipBehavior: Clip.antiAlias,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: Text(
                      '播放列表（共 ${_playlist.length} 项）',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                  for (var i = 0; i < _playlist.length; i++)
                    ListTile(
                      selected: _playingIndex == i,
                      leading: MediaGlyph(
                        _playingIndex == i
                            ? Icons.graphic_eq_rounded
                            : Icons.video_file_outlined,
                        color: _playingIndex == i
                            ? colorScheme.primary
                            : colorScheme.onSurfaceVariant,
                      ),
                      title: Text(
                        _playlist[i].fileName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: _playingIndex == i
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                      ),
                      subtitle: _formatSize(_playlist[i].sizeBytes).isNotEmpty
                          ? Text(_formatSize(_playlist[i].sizeBytes))
                          : null,
                      onTap: () => unawaited(_playAt(i)),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
