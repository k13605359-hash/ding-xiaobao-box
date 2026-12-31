import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/network/friendly_error.dart';
import '../../core/security/security_guard.dart';
import '../../data/models/webdav_models.dart';
import '../../data/repositories/webdav_repository.dart';
import '../../services/app_player_controller.dart';
import '../../services/backup_service.dart';
import '../../services/settings_service.dart';
import '../../services/subtitle_service.dart';
import '../../services/webdav_service.dart';
import '../widgets/cinema_widgets.dart';
import '../widgets/player_viewport.dart';

/// 标准 WebDAV 观影与双端手动同步页面（☁️ 网盘/NAS）：
/// - 多组 WebDAV 连接管理（添加 / 编辑 / 测试连接 / 删除 / 一键切换，密码仅存本机）；
/// - 顶部显式双端手动同步卡片（上传本地记录 / 下载智能合并并即时刷新内存仓库）；
/// - 目录浏览器（面包屑导航 + 文件夹/视频列表）与内置 PlayerViewport 连播。
class WebDavPage extends StatefulWidget {
  const WebDavPage({
    super.key,
    required this.webDavRepository,
    required this.webDavService,
    required this.backupService,
    required this.settingsController,
    required this.playerController,
    this.subtitleService,
    this.isActive = true,
  });

  final WebDavRepository webDavRepository;
  final WebDavService webDavService;
  final BackupService backupService;
  final AppSettingsController settingsController;
  final AppPlayerController playerController;
  final SubtitleService? subtitleService;
  final bool isActive;

  @override
  State<WebDavPage> createState() => _WebDavPageState();
}

class _WebDavPageState extends State<WebDavPage> {
  final GlobalKey<VideoState> _videoKey = GlobalKey<VideoState>(
    debugLabel: 'webdav_video',
  );
  final FocusNode _playerFocusNode = FocusNode(
    debugLabel: 'webdav_player_focus',
  );

  String _currentPath = '/';
  List<WebDavEntry> _entries = const <WebDavEntry>[];
  bool _loadingDir = false;
  bool _testing = false;
  bool _syncing = false;
  String? _statusMessage;
  FriendlyErrorDiagnosis? _dirError;
  bool _dirErrorIsLanBlocked = false;

  WebDavConnection? _lastLoadedConnection;
  int _dirLoadSeq = 0;
  int? _playingVideoIndex;
  List<WebDavEntry> _currentVideos = const <WebDavEntry>[];
  String? _playerHint;
  int _playSeq = 0;

  @override
  void initState() {
    super.initState();
    widget.webDavRepository.addListener(_onConnectionsChanged);
    final active = widget.webDavRepository.activeConnection;
    if (active != null) {
      _currentPath = active.rootPath;
      _lastLoadedConnection = active;
      _loadingDir = true;
      unawaited(
        _loadDirectory(active, _currentPath, updateLoadingState: false),
      );
    }
  }

  void _invalidatePlayback() {
    ++_playSeq;
    _playerHint = null;
    _playingVideoIndex = null;
    unawaited(widget.playerController.leavePage(this));
  }

  @override
  void didUpdateWidget(covariant WebDavPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive && !widget.isActive) {
      _invalidatePlayback();
    }
  }

  @override
  void dispose() {
    widget.webDavRepository.removeListener(_onConnectionsChanged);
    unawaited(widget.playerController.leavePage(this));
    _playerFocusNode.dispose();
    super.dispose();
  }

  void _onConnectionsChanged() {
    if (!mounted) return;
    final active = widget.webDavRepository.activeConnection;
    if (active == null) {
      ++_dirLoadSeq;
      _invalidatePlayback();
      setState(() {
        _lastLoadedConnection = null;
        _loadingDir = false;
        _entries = const <WebDavEntry>[];
        _currentVideos = const <WebDavEntry>[];
        _playingVideoIndex = null;
        _dirError = null;
      });
      return;
    }
    final previous = _lastLoadedConnection;
    if (active.id != previous?.id ||
        active.url != previous?.url ||
        active.username != previous?.username ||
        active.password != previous?.password ||
        active.rootPath != previous?.rootPath) {
      _lastLoadedConnection = active;
      _currentPath = active.rootPath;
      unawaited(_loadDirectory(active, _currentPath));
    } else {
      setState(() {});
    }
  }

  Future<void> _loadDirectory(
    WebDavConnection connection,
    String logicalPath, {
    bool updateLoadingState = true,
  }) async {
    final loadSeq = ++_dirLoadSeq;
    _invalidatePlayback();
    _entries = const [];
    _currentVideos = const [];
    final normalizedPath = WebDavConnection.normalizeLogicalPath(logicalPath);
    if (updateLoadingState && mounted) {
      setState(() {
        _loadingDir = true;
        _dirError = null;
        _dirErrorIsLanBlocked = false;
        _currentPath = normalizedPath;
        _playingVideoIndex = null;
      });
    } else {
      _loadingDir = true;
      _dirError = null;
      _dirErrorIsLanBlocked = false;
      _currentPath = normalizedPath;
      _playingVideoIndex = null;
    }

    try {
      final list = await widget.webDavService.listDirectory(
        connection,
        normalizedPath,
        allowLan: widget.settingsController.allowLanSources,
        allowLanProvider: () => widget.settingsController.allowLanSources,
      );
      if (!mounted ||
          loadSeq != _dirLoadSeq ||
          widget.webDavRepository.activeConnection?.id != connection.id) {
        return;
      }
      final videos = list.where((e) => e.isVideoFile).toList(growable: false);
      setState(() {
        _entries = list;
        _currentVideos = videos;
        _loadingDir = false;
      });
    } catch (e) {
      if (!mounted ||
          loadSeq != _dirLoadSeq ||
          widget.webDavRepository.activeConnection?.id != connection.id) {
        return;
      }
      final isLanBlocked =
          e is WebDavException &&
          e.blockReason == SecurityBlockReason.lanAddressBlocked;
      setState(() {
        _loadingDir = false;
        _entries = const <WebDavEntry>[];
        _currentVideos = const <WebDavEntry>[];
        _dirError = FriendlyErrorFormatter.diagnose(e, isWebDav: true);
        _dirErrorIsLanBlocked = isLanBlocked;
      });
    }
  }

  Future<void> _testActiveConnection(WebDavConnection connection) async {
    setState(() {
      _testing = true;
      _statusMessage = '正在测试 WebDAV 连接（PROPFIND Depth: 0）…';
    });
    try {
      await widget.webDavService.testConnection(
        connection,
        allowLan: widget.settingsController.allowLanSources,
        allowLanProvider: () => widget.settingsController.allowLanSources,
      );
      if (!mounted) return;
      setState(() {
        _testing = false;
        _statusMessage =
            '连接测试通过：${connection.name}（${connection.sanitizedUrl}）。';
      });
    } catch (e) {
      if (!mounted) return;
      final msg = FriendlyErrorFormatter.format(e, isWebDav: true);
      setState(() {
        _testing = false;
        _statusMessage = '连接测试失败：$msg';
      });
    }
  }

  Future<void> _uploadSync(WebDavConnection connection) async {
    setState(() {
      _syncing = true;
      _statusMessage = '正在上传本地记录至 ${connection.syncFilePath}…';
    });
    try {
      final report = await widget.webDavService.uploadSync(
        connection: connection,
        backupService: widget.backupService,
        allowLan: widget.settingsController.allowLanSources,
        allowLanProvider: () => widget.settingsController.allowLanSources,
      );
      await widget.webDavRepository.markSynced(connection.id, report.syncedAt);
      if (!mounted) return;
      setState(() {
        _syncing = false;
        _statusMessage = report.summary;
      });
    } catch (e) {
      if (!mounted) return;
      final msg = FriendlyErrorFormatter.format(e, isWebDav: true);
      setState(() {
        _syncing = false;
        _statusMessage = '上传同步失败：$msg';
      });
    }
  }

  Future<void> _downloadSync(WebDavConnection connection) async {
    setState(() {
      _syncing = true;
      _statusMessage = '正在从 ${connection.syncFilePath} 下载并智能合并…';
    });
    try {
      final report = await widget.webDavService.downloadAndMergeSync(
        connection: connection,
        backupService: widget.backupService,
        allowLan: widget.settingsController.allowLanSources,
        allowLanProvider: () => widget.settingsController.allowLanSources,
      );
      await widget.webDavRepository.markSynced(connection.id, report.syncedAt);
      if (!mounted) return;
      setState(() {
        _syncing = false;
        _statusMessage = report.summary;
      });
    } catch (e) {
      if (!mounted) return;
      final msg = FriendlyErrorFormatter.format(e, isWebDav: true);
      setState(() {
        _syncing = false;
        _statusMessage = '下载合并失败：$msg';
      });
    }
  }

  Future<void> _playVideoAt(int videoIndex) async {
    final connection = widget.webDavRepository.activeConnection;
    if (!widget.isActive ||
        _loadingDir ||
        connection == null ||
        videoIndex < 0 ||
        videoIndex >= _currentVideos.length) {
      return;
    }
    final seq = ++_playSeq;
    final player = widget.playerController;
    final settings = widget.settingsController;
    final epoch = player.playbackRequestEpoch;
    bool current() {
      if (!mounted || seq != _playSeq || !widget.isActive) return false;
      if (epoch == player.playbackRequestEpoch) return true;
      // 其他页面已接管或用户已停止，只清本页等待提示，不能干预新会话。
      setState(() {
        _playingVideoIndex = null;
        _playerHint = null;
      });
      return false;
    }

    final entry = _currentVideos[videoIndex];
    setState(() {
      _playingVideoIndex = videoIndex;
      _playerHint = '正在安全解析播放地址：${entry.name}…';
    });

    WebDavPlaybackRelay? relay;
    try {
      final target = await widget.webDavService.resolvePlaybackTarget(
        connection,
        entry,
        allowLan: settings.allowLanSources,
        allowLanProvider: () => settings.allowLanSources,
      );
      if (!current()) return;
      relay = await widget.webDavService.startPlaybackRelay(
        connection,
        target,
        allowLanProvider: () => settings.allowLanSources,
      );
      if (!current()) {
        relay.close();
        return;
      }

      final ok = await player.openRemoteStream(
        target.uri.toString(),
        title: entry.name,
        webDavRelay: relay,
        allowLan: settings.allowLanSources,
        allowLanProvider: () => settings.allowLanSources,
        rate: settings.playbackSpeed,
        onCompleted: () {
          if (mounted &&
              seq == _playSeq &&
              widget.isActive &&
              settings.autoPlayNext &&
              _playingVideoIndex != null &&
              _playingVideoIndex! + 1 < _currentVideos.length) {
            unawaited(_playVideoAt(_playingVideoIndex! + 1));
          }
        },
        callbackOwner: this,
      );
      if (!mounted || seq != _playSeq) return;
      setState(() {
        _playerHint = ok
            ? (target.redirectedCrossOrigin
                  ? '正在播放：${entry.name}（已安全剥离凭据并切换直链）'
                  : '正在播放：${entry.name}')
            : widget.playerController.statusText;
      });
      _restorePlayerFocus();
    } catch (e) {
      relay?.close();
      if (!mounted || seq != _playSeq || (relay == null && !current())) return;
      setState(() {
        _playerHint = FriendlyErrorFormatter.format(e, isWebDav: true);
      });
    }
  }

  void _restorePlayerFocus() {
    if (!mounted) return;
    _playerFocusNode.requestFocus();
  }

  Future<void> _openConnectionDialog({WebDavConnection? editing}) async {
    final nameCtrl = TextEditingController(text: editing?.name ?? '');
    final urlCtrl = TextEditingController(text: editing?.url ?? '');
    final userCtrl = TextEditingController(text: editing?.username ?? '');
    final passCtrl = TextEditingController(text: editing?.password ?? '');
    final rootCtrl = TextEditingController(text: editing?.rootPath ?? '/');
    var obscurePassword = true;
    String? formError;

    WebDavConnection? saved;
    try {
      saved = await showDialog<WebDavConnection>(
        context: context,
        builder: (dialogContext) {
          return StatefulBuilder(
            builder: (context, setDialogState) {
              return AlertDialog(
                title: Text(editing == null ? '添加 WebDAV 连接' : '编辑 WebDAV 连接'),
                content: SizedBox(
                  width: 440,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextField(
                          controller: nameCtrl,
                          decoration: const InputDecoration(
                            labelText: '连接名称',
                            hintText: '例如：家里群晖 NAS / Alist 网盘',
                          ),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: urlCtrl,
                          decoration: const InputDecoration(
                            labelText: 'WebDAV 地址',
                            hintText:
                                'https://example.com/dav 或 http://192.168.1.10:5244/dav',
                          ),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: userCtrl,
                          decoration: const InputDecoration(
                            labelText: '用户名（可选）',
                          ),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: passCtrl,
                          obscureText: obscurePassword,
                          decoration: InputDecoration(
                            labelText: '密码 / 应用专用密码（可选）',
                            suffixIcon: IconButton(
                              tooltip: obscurePassword ? '显示密码' : '隐藏密码',
                              onPressed: () {
                                setDialogState(() {
                                  obscurePassword = !obscurePassword;
                                });
                              },
                              icon: Icon(
                                obscurePassword
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: rootCtrl,
                          decoration: const InputDecoration(
                            labelText: '默认根目录',
                            hintText: '/',
                          ),
                        ),
                        const SizedBox(height: 12),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.lock_outline_rounded,
                              size: 16,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '密码仅存本机，不随 JSON 备份导出；跨主机重定向时自动剥离凭据。',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ),
                          ],
                        ),
                        if (formError != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            formError!,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: () {
                      final rawUrl = WebDavConnection.stripUserInfoFromUrl(
                        urlCtrl.text,
                      );
                      final parsed = Uri.tryParse(rawUrl);
                      if (parsed == null ||
                          !parsed.hasScheme ||
                          (parsed.scheme.toLowerCase() != 'http' &&
                              parsed.scheme.toLowerCase() != 'https') ||
                          parsed.host.isEmpty) {
                        setDialogState(() {
                          formError = '请填写有效的 http:// 或 https:// WebDAV 地址。';
                        });
                        return;
                      }
                      String normalizedRoot;
                      try {
                        normalizedRoot = WebDavConnection.normalizeLogicalPath(
                          rootCtrl.text,
                        );
                      } catch (_) {
                        setDialogState(() {
                          formError = '根目录路径无效，不允许包含上级穿越（..）。';
                        });
                        return;
                      }
                      final conn = WebDavConnection(
                        id:
                            editing?.id ??
                            'webdav_${DateTime.now().microsecondsSinceEpoch}',
                        name: nameCtrl.text.trim().isEmpty
                            ? parsed.host
                            : nameCtrl.text.trim(),
                        url: rawUrl,
                        username: userCtrl.text.trim(),
                        password: passCtrl.text,
                        rootPath: normalizedRoot,
                        lastSyncAt: editing?.lastSyncAt,
                      );
                      Navigator.of(dialogContext).pop(conn);
                    },
                    child: const Text('保存'),
                  ),
                ],
              );
            },
          );
        },
      );
    } finally {
      nameCtrl.dispose();
      urlCtrl.dispose();
      userCtrl.dispose();
      passCtrl.dispose();
      rootCtrl.dispose();
    }

    if (saved == null || !mounted) return;
    await widget.webDavRepository.saveConnection(saved);
    await widget.webDavRepository.setActiveConnection(saved.id);
    // 仓库通知已负责切换及同一连接修改后的重新加载。
  }

  Future<void> _confirmDelete(WebDavConnection connection) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除 WebDAV 连接'),
        content: Text('确定删除「${connection.name}」吗？仅删除本机连接配置，不会删除网盘文件。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await widget.webDavRepository.deleteConnection(connection.id);
  }

  static String _formatDateTime(DateTime? dt) {
    if (dt == null) return '尚未同步';
    final local = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  List<({String label, String path})> _buildBreadcrumbs(String logicalPath) {
    final normalized = WebDavConnection.normalizeLogicalPath(logicalPath);
    final crumbs = <({String label, String path})>[(label: '根目录', path: '/')];
    if (normalized == '/') return crumbs;
    final parts = normalized.split('/').where((p) => p.isNotEmpty).toList();
    final acc = StringBuffer();
    for (final part in parts) {
      acc.write('/$part');
      crumbs.add((label: part, path: acc.toString()));
    }
    return crumbs;
  }

  String _parentPathOf(String logicalPath) {
    final normalized = WebDavConnection.normalizeLogicalPath(logicalPath);
    if (normalized == '/') return '/';
    final idx = normalized.lastIndexOf('/');
    if (idx <= 0) return '/';
    return normalized.substring(0, idx);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final connections = widget.webDavRepository.connections;
    final active = widget.webDavRepository.activeConnection;

    final folders = _entries
        .where((e) => e.isDirectory)
        .toList(growable: false);
    final videos = _currentVideos;
    final otherFilesCount = _entries.length - folders.length - videos.length;

    final hasPrev = _playingVideoIndex != null && _playingVideoIndex! > 0;
    final hasNext =
        _playingVideoIndex != null &&
        _playingVideoIndex! + 1 < _currentVideos.length;

    return PlayerKeyboardScope(
      focusNode: _playerFocusNode,
      videoKey: _videoKey,
      playerController: widget.playerController,
      settingsController: widget.settingsController,
      onPreviousEpisode: hasPrev
          ? () => unawaited(_playVideoAt(_playingVideoIndex! - 1))
          : null,
      onNextEpisode: hasNext
          ? () => unawaited(_playVideoAt(_playingVideoIndex! + 1))
          : null,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
        children: [
          // 1. 标题与连接管理栏
          Wrap(
            spacing: 10,
            runSpacing: 10,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const MediaGlyph(Icons.cloud_outlined),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      '网盘 / NAS（WebDAV）',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    key: const ValueKey('webdav_add_connection_btn'),
                    onPressed: () => _openConnectionDialog(),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('添加连接'),
                  ),
                  if (active != null) ...[
                    OutlinedButton.icon(
                      onPressed: _testing
                          ? null
                          : () => _testActiveConnection(active),
                      icon: const Icon(Icons.wifi_tethering_rounded, size: 18),
                      label: Text(_testing ? '测试中…' : '测试连接'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _openConnectionDialog(editing: active),
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      label: const Text('编辑'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _confirmDelete(active),
                      icon: const Icon(Icons.delete_outline_rounded, size: 18),
                      label: const Text('删除'),
                    ),
                  ],
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),

          // 多组连接切换条
          if (connections.isNotEmpty) ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final conn in connections)
                  ChoiceChip(
                    selected: active?.id == conn.id,
                    label: Text(conn.name),
                    avatar: const Icon(Icons.dns_outlined, size: 16),
                    onSelected: (_) {
                      unawaited(
                        widget.webDavRepository.setActiveConnection(conn.id),
                      );
                    },
                  ),
              ],
            ),
            const SizedBox(height: 12),
          ],

          // 2. 显式双端手动同步卡片（顶部直达）
          Card(
            key: const ValueKey('webdav_sync_card'),
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.sync_rounded,
                        size: 20,
                        color: colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '双端手动同步（视频源 / 观看进度 / 收藏 / 追更）',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    active == null
                        ? '添加标准 WebDAV 连接后，可在手机与电脑间一键上传或下载合并观影记录。密码仅存本机，不随 JSON 备份导出。'
                        : '当前连接：${active.name} · 同步文件：${active.syncFilePath} · '
                              '上次同步：${_formatDateTime(active.lastSyncAt)}（密码仅存本机，不随同步导出）',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      FilledButton.tonalIcon(
                        key: const ValueKey('webdav_upload_sync_btn'),
                        onPressed: active == null || _syncing
                            ? null
                            : () => _uploadSync(active),
                        icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                        label: const Text('上传本地记录到 WebDAV'),
                      ),
                      FilledButton.tonalIcon(
                        key: const ValueKey('webdav_download_sync_btn'),
                        onPressed: active == null || _syncing
                            ? null
                            : () => _downloadSync(active),
                        icon: const Icon(
                          Icons.cloud_download_outlined,
                          size: 18,
                        ),
                        label: const Text('从 WebDAV 下载合并'),
                      ),
                    ],
                  ),
                  if (_statusMessage != null) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: colorScheme.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        _statusMessage!,
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),

          // 3. 播放视口（选中视频后展示，支持同目录上下集连播与全套倍速/字幕/手势/快捷键）
          if (_playingVideoIndex != null) ...[
            PlayerViewport(
              videoKey: _videoKey,
              playerController: widget.playerController,
              settingsController: widget.settingsController,
              subtitleService: widget.subtitleService,
              statusOverride: _playerHint,
              emptyHint: '点击下方 WebDAV 视频文件即可直接播放',
              onPreviousEpisode: hasPrev
                  ? () => unawaited(_playVideoAt(_playingVideoIndex! - 1))
                  : null,
              onNextEpisode: hasNext
                  ? () => unawaited(_playVideoAt(_playingVideoIndex! + 1))
                  : null,
              onRequestFocus: _restorePlayerFocus,
            ),
            const SizedBox(height: 14),
          ],

          // 4. 目录浏览器
          if (active == null)
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 30,
                ),
                child: Column(
                  children: [
                    const MediaGlyph(Icons.cloud_queue_rounded, large: true),
                    const SizedBox(height: 10),
                    Text(
                      '还没有配置 WebDAV 网盘或家庭 NAS',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '支持群晖、飞牛、Alist、Nextcloud、坚果云等标准 WebDAV 服务。密码仅存本机，不随 JSON 备份导出。',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 14),
                    FilledButton.icon(
                      onPressed: () => _openConnectionDialog(),
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('立即添加 WebDAV 连接'),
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
                  // 面包屑与刷新栏
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (_currentPath != '/')
                          IconButton(
                            tooltip: '返回上级目录',
                            onPressed: _loadingDir
                                ? null
                                : () => _loadDirectory(
                                    active,
                                    _parentPathOf(_currentPath),
                                  ),
                            icon: const Icon(Icons.arrow_upward_rounded),
                          ),
                        for (final crumb in _buildBreadcrumbs(_currentPath))
                          ActionChip(
                            label: Text(crumb.label),
                            onPressed: _loadingDir
                                ? null
                                : () => _loadDirectory(active, crumb.path),
                          ),
                        IconButton(
                          tooltip: '刷新目录',
                          onPressed: _loadingDir
                              ? null
                              : () => _loadDirectory(active, _currentPath),
                          icon: const Icon(Icons.refresh_rounded),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  if (_loadingDir)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: LoadingPreview(),
                    )
                  else if (_dirError != null)
                    Padding(
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _dirError!.title,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: colorScheme.error,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            _dirError!.fullMessage,
                            style: theme.textTheme.bodySmall,
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              if (_dirErrorIsLanBlocked)
                                FilledButton.icon(
                                  onPressed: () async {
                                    await widget.settingsController
                                        .setAllowLanSources(true);
                                    if (!mounted) return;
                                    await _loadDirectory(active, _currentPath);
                                  },
                                  icon: const Icon(
                                    Icons.lan_outlined,
                                    size: 18,
                                  ),
                                  label: const Text('开启局域网源并重试'),
                                ),
                              OutlinedButton.icon(
                                onPressed: () =>
                                    _loadDirectory(active, _currentPath),
                                icon: const Icon(
                                  Icons.refresh_rounded,
                                  size: 18,
                                ),
                                label: const Text('重试'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    )
                  else if (folders.isEmpty && videos.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(24),
                      child: Center(
                        child: Text(
                          otherFilesCount > 0
                              ? '当前目录没有可播放的视频文件（另有 $otherFilesCount 个非视频文件）。'
                              : '当前目录为空。',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    )
                  else
                    Column(
                      children: [
                        for (final folder in folders)
                          ListTile(
                            leading: const MediaGlyph(Icons.folder_rounded),
                            title: Text(
                              folder.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () => _loadDirectory(active, folder.path),
                          ),
                        for (var i = 0; i < videos.length; i++)
                          ListTile(
                            selected: _playingVideoIndex == i,
                            leading: MediaGlyph(
                              _playingVideoIndex == i
                                  ? Icons.graphic_eq_rounded
                                  : Icons.video_file_outlined,
                              color: _playingVideoIndex == i
                                  ? colorScheme.primary
                                  : colorScheme.onSurfaceVariant,
                            ),
                            title: Text(
                              videos[i].name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: videos[i].formattedSize.isEmpty
                                ? null
                                : Text(videos[i].formattedSize),
                            trailing: TextButton(
                              onPressed: () => unawaited(_playVideoAt(i)),
                              child: Text(
                                _playingVideoIndex == i ? '重播' : '播放',
                              ),
                            ),
                            onTap: () => unawaited(_playVideoAt(i)),
                          ),
                      ],
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
