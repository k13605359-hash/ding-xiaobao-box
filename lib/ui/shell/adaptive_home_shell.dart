import 'dart:async';

import 'package:flutter/material.dart';

import '../../data/models/video_source.dart';
import '../../data/parsers/category_channel_grouper.dart';
import '../../data/repositories/association_repository.dart';
import '../../data/repositories/library_repository.dart';
import '../../data/repositories/search_history_repository.dart';
import '../../data/repositories/source_repository.dart';
import '../../data/repositories/webdav_repository.dart';
import '../../services/aggregate_search_service.dart';
import '../../services/app_player_controller.dart';
import '../../services/backup_service.dart';
import '../../services/follow_update_service.dart';
import '../../services/settings_service.dart';
import '../../services/subtitle_service.dart';
import '../../services/update_service.dart';
import '../../services/vod_service.dart';
import '../../services/webdav_service.dart';
import '../pages/browse_page.dart';
import '../pages/library_page.dart';
import '../pages/local_media_page.dart';
import '../pages/ranking_page.dart';
import '../pages/search_page.dart';
import '../pages/settings_page.dart';
import '../pages/sources_page.dart';
import '../pages/webdav_page.dart';
import '../theme/app_theme.dart';
import '../widgets/app_brand_logo.dart';
import '../widgets/brand_customize_dialog.dart';
import '../widgets/update_dialog.dart';

/// 影院级跨端主框架：
/// - 桌面宽屏（>= 720px）：左侧常驻频道侧边栏（首页 / 电影 / 剧集 / 综艺 / 动漫 / 片库追更 / 视频源）
///   + 右侧顶部快捷工具栏（宽幅搜索入口 / 快捷切源 MenuAnchor / 个人中心「我」MenuAnchor）+ 大海报画布；
/// - 移动窄屏（< 720px）：顶部精简栏（品牌 + 快捷切源 +「我」）+ 底部导航栏（首页 / 片库 / 视频源 / 搜索）
///   + 首页顶部横向频道条，跨断点缩放通过 GlobalKey 锚定 IndexedStack 保持页面状态不重置。
class AdaptiveHomeShell extends StatefulWidget {
  const AdaptiveHomeShell({
    super.key,
    required this.sourceRepository,
    required this.settingsController,
    required this.vodService,
    required this.playerController,
    required this.historyRepository,
    required this.favoritesRepository,
    required this.followRepository,
    required this.searchHistoryRepository,
    required this.associationRepository,
    required this.aggregateSearchService,
    required this.followUpdateService,
    required this.subtitleService,
    required this.backupService,
    required this.updateService,
    this.enableAutoUpdateCheck = true,
    this.webDavRepository,
    this.webDavService,
    this.onOpenLocalMedia,
    this.onOpenWebDav,
  });

  final SourceRepository sourceRepository;
  final AppSettingsController settingsController;
  final VodService vodService;
  final AppPlayerController playerController;
  final WatchHistoryRepository historyRepository;
  final FavoritesRepository favoritesRepository;
  final FollowRepository followRepository;
  final SearchHistoryRepository searchHistoryRepository;
  final AssociationRepository associationRepository;
  final AggregateSearchService aggregateSearchService;
  final FollowUpdateService followUpdateService;
  final SubtitleService subtitleService;
  final BackupService backupService;
  final UpdateService updateService;
  final bool enableAutoUpdateCheck;
  final WebDavRepository? webDavRepository;
  final WebDavService? webDavService;
  final VoidCallback? onOpenLocalMedia;
  final VoidCallback? onOpenWebDav;

  @override
  State<AdaptiveHomeShell> createState() => _AdaptiveHomeShellState();
}

class _AdaptiveHomeShellState extends State<AdaptiveHomeShell> {
  static const double _desktopBreakpoint = 720;

  static const int _homeIndex = 0;
  static const int _libraryIndex = 1;
  static const int _sourcesIndex = 2;
  static const int _searchIndex = 3;
  static const int _rankingIndex = 4;
  static const int _localMediaIndex = 5;
  static const int _webDavIndex = 6;

  WebDavRepository? _fallbackWebDavRepo;
  WebDavService? _fallbackWebDavService;

  WebDavRepository get _effectiveWebDavRepo {
    if (widget.webDavRepository != null) return widget.webDavRepository!;
    return _fallbackWebDavRepo ??= WebDavRepository()..load();
  }

  WebDavService get _effectiveWebDavService =>
      widget.webDavService ?? (_fallbackWebDavService ??= WebDavService());

  final GlobalKey _indexedStackKey = GlobalKey(
    debugLabel: 'main_indexed_stack',
  );
  final GlobalKey _browsePageKey = GlobalKey(debugLabel: 'browse_page');
  final GlobalKey _rankingPageKey = GlobalKey(debugLabel: 'ranking_page');
  final ValueNotifier<int> _browseRefreshSignal = ValueNotifier<int>(0);
  final ValueNotifier<int> _openBatchImportSignal = ValueNotifier<int>(0);
  final ValueNotifier<int> _openSingleAddSignal = ValueNotifier<int>(0);
  final MenuController _sourceMenuController = MenuController();
  final MenuController _profileMenuController = MenuController();

  int _selectedIndex = _homeIndex;
  final Set<int> _visitedTabs = <int>{_homeIndex};
  BrowseChannel _activeChannel = BrowseChannel.home;
  bool _autoUpdateTriggered = false;

  late final Widget _libraryEmbeddedPage = LibraryPage(
    sourceRepository: widget.sourceRepository,
    settingsController: widget.settingsController,
    vodService: widget.vodService,
    playerController: widget.playerController,
    historyRepository: widget.historyRepository,
    favoritesRepository: widget.favoritesRepository,
    followRepository: widget.followRepository,
    followUpdateService: widget.followUpdateService,
    associationRepository: widget.associationRepository,
    aggregateSearchService: widget.aggregateSearchService,
    subtitleService: widget.subtitleService,
    initialTab: LibraryTab.follows,
    embedded: true,
  );

  late final Widget _sourcesPage = SourcesPage(
    sourceRepository: widget.sourceRepository,
    settingsController: widget.settingsController,
    vodService: widget.vodService,
    openBatchImportSignal: _openBatchImportSignal,
    openSingleAddSignal: _openSingleAddSignal,
  );

  late final Widget _searchPage = SearchPage(
    sourceRepository: widget.sourceRepository,
    settingsController: widget.settingsController,
    vodService: widget.vodService,
    playerController: widget.playerController,
    historyRepository: widget.historyRepository,
    favoritesRepository: widget.favoritesRepository,
    searchHistoryRepository: widget.searchHistoryRepository,
    followRepository: widget.followRepository,
    associationRepository: widget.associationRepository,
    aggregateSearchService: widget.aggregateSearchService,
    subtitleService: widget.subtitleService,
    onOpenSources: () => _selectTab(_sourcesIndex),
  );

  @override
  void initState() {
    super.initState();
    widget.settingsController.addListener(_maybeTriggerAutoUpdate);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _maybeTriggerAutoUpdate();
    });
  }

  void _maybeTriggerAutoUpdate() {
    if (!widget.enableAutoUpdateCheck ||
        _autoUpdateTriggered ||
        !widget.settingsController.loaded) {
      return;
    }
    _autoUpdateTriggered = true;
    unawaited(_runBackgroundUpdateCheck());
  }

  Future<void> _prepareForUpdateExit() async {
    await widget.playerController.stop();
  }

  Future<void> _runBackgroundUpdateCheck() async {
    final res = await widget.updateService.checkForUpdates(
      manual: false,
      settings: widget.settingsController,
    );
    if (!mounted || !res.shouldPrompt || res.release == null) {
      return;
    }
    await UpdateDialog.show(
      context,
      currentVersion: res.currentVersion,
      release: res.release!,
      settingsController: widget.settingsController,
      updateService: widget.updateService,
      onBeforeAppExit: _prepareForUpdateExit,
    );
  }

  Future<void> _manualCheckUpdates() async {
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
    if (res.message.isNotEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(res.message)));
    }
  }

  String _updateActionLabel() {
    final service = widget.updateService;
    if (service.checking) return '正在检查更新…';
    final st = service.installState;
    if (st.stage == UpdateInstallStage.downloading) {
      final pct = st.progress != null ? ' ${(st.progress! * 100).round()}%' : '';
      return '正在下载更新$pct…';
    }
    if (st.stage == UpdateInstallStage.verifying) return '正在校验安装包…';
    if (st.stage == UpdateInstallStage.permissionRequired) {
      return '待开启安装权限，点击继续';
    }
    if (st.hasReadyPackage) return '更新已就绪，点击安装';
    if (st.stage == UpdateInstallStage.installing) return '正在安装更新…';
    if (st.stage == UpdateInstallStage.failed) return '更新失败，点击重新检查';
    if (service.availableUpdate != null) {
      return '发现新版本 v${service.availableUpdate!.version}';
    }
    return '检查更新';
  }

  @override
  void dispose() {
    _fallbackWebDavRepo?.dispose();
    widget.settingsController.removeListener(_maybeTriggerAutoUpdate);
    _browseRefreshSignal.dispose();
    _openBatchImportSignal.dispose();
    _openSingleAddSignal.dispose();
    super.dispose();
  }

  VideoSource? get _activeSource {
    final sources = widget.sourceRepository.sources;
    if (sources.isEmpty) {
      return null;
    }
    return widget.sourceRepository.findById(
          widget.settingsController.activeSourceId,
        ) ??
        sources.first;
  }

  void _selectTab(int index) {
    if (index == _selectedIndex) return;
    setState(() {
      _visitedTabs.add(index);
      _selectedIndex = index;
    });
  }

  void _selectChannel(BrowseChannel channel) {
    setState(() {
      _activeChannel = channel;
      _selectedIndex = _homeIndex;
    });
  }

  void _refreshActiveSource() {
    final active = _activeSource;
    if (active == null) return;
    widget.vodService.clearCache(active.id);
    _browseRefreshSignal.value += 1;
    if (_selectedIndex != _homeIndex) {
      _selectTab(_homeIndex);
    }
  }

  void _openLibrary(LibraryTab initialTab) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LibraryPage(
          sourceRepository: widget.sourceRepository,
          settingsController: widget.settingsController,
          vodService: widget.vodService,
          playerController: widget.playerController,
          historyRepository: widget.historyRepository,
          favoritesRepository: widget.favoritesRepository,
          followRepository: widget.followRepository,
          followUpdateService: widget.followUpdateService,
          associationRepository: widget.associationRepository,
          aggregateSearchService: widget.aggregateSearchService,
          subtitleService: widget.subtitleService,
          initialTab: initialTab,
        ),
      ),
    );
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SettingsPage(
          settingsController: widget.settingsController,
          sourceRepository: widget.sourceRepository,
          favoritesRepository: widget.favoritesRepository,
          historyRepository: widget.historyRepository,
          backupService: widget.backupService,
          playerController: widget.playerController,
          updateService: widget.updateService,
          webDavRepository: _effectiveWebDavRepo,
          webDavService: _effectiveWebDavService,
          onOpenWebDav: () {
            Navigator.of(context).pop();
            _selectTab(_webDavIndex);
          },
        ),
      ),
    );
  }

  void _openBrandCustomize() {
    BrandCustomizeDialog.show(
      context,
      settingsController: widget.settingsController,
    );
  }

  Future<void> _showMobileSourceSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        return SafeArea(
          top: false,
          child: ListenableBuilder(
            listenable: Listenable.merge([
              widget.sourceRepository,
              widget.settingsController,
            ]),
            builder: (context, _) {
              final sources = widget.sourceRepository.sources;
              final active = _activeSource;
              final theme = Theme.of(context);
              final colorScheme = theme.colorScheme;
              final mq = MediaQuery.of(context);
              final maxListHeight = (mq.size.height * 0.4)
                  .clamp(96.0, 280.0)
                  .toDouble();

              return SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  16,
                  4,
                  16,
                  16 + mq.viewInsets.bottom,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '快速切换视频源',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (active != null)
                          TextButton.icon(
                            onPressed: () {
                              Navigator.of(sheetContext).pop();
                              _refreshActiveSource();
                            },
                            icon: const Icon(Icons.refresh_rounded, size: 18),
                            label: const Text('刷新当前'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (sources.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: Text(
                          '尚未配置视频源，点击下方按钮立即导入。',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      )
                    else
                      ConstrainedBox(
                        constraints: BoxConstraints(maxHeight: maxListHeight),
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: sources.length,
                          itemBuilder: (context, index) {
                            final src = sources[index];
                            final selected = src.id == active?.id;
                            return ListTile(
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              selected: selected,
                              selectedTileColor: colorScheme.primary.withValues(
                                alpha: 0.14,
                              ),
                              leading: Icon(
                                selected
                                    ? Icons.check_circle_rounded
                                    : Icons.radio_button_unchecked_rounded,
                                color: selected
                                    ? colorScheme.primary
                                    : colorScheme.onSurfaceVariant,
                              ),
                              title: Text(
                                src.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: Text(
                                src.displayLocation,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              onTap: () {
                                widget.settingsController.setActiveSourceId(
                                  src.id,
                                );
                                Navigator.of(sheetContext).pop();
                              },
                            );
                          },
                        ),
                      ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: () {
                        Navigator.of(sheetContext).pop();
                        _selectTab(_sourcesIndex);
                      },
                      icon: const Icon(Icons.subscriptions_outlined, size: 18),
                      label: const Text('导入与管理视频源'),
                    ),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }

  Future<void> _showMobileProfileSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        return SafeArea(
          top: false,
          child: ListenableBuilder(
            listenable: Listenable.merge([
              widget.settingsController,
              widget.historyRepository,
              widget.favoritesRepository,
              widget.followRepository,
              widget.sourceRepository,
              widget.updateService,
            ]),
            builder: (context, _) {
              final theme = Theme.of(context);
              final colorScheme = theme.colorScheme;
              final settings = widget.settingsController;

              return SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        AppBrandLogo(settingsController: settings, size: 40),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                settings.displayAppName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                '历史 ${widget.historyRepository.items.length} · '
                                '收藏 ${widget.favoritesRepository.items.length} · '
                                '源 ${widget.sourceRepository.sources.length}',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    _ThemeQuickToggle(settingsController: settings),
                    const SizedBox(height: 10),
                    ListTile(
                      leading: const Icon(Icons.history_rounded),
                      title: Text(
                        '观看历史 (${widget.historyRepository.items.length})',
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () {
                        Navigator.of(sheetContext).pop();
                        _openLibrary(LibraryTab.history);
                      },
                    ),
                    ListTile(
                      leading: const Icon(Icons.favorite_outline_rounded),
                      title: Text(
                        '我的收藏 (${widget.favoritesRepository.items.length})',
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () {
                        Navigator.of(sheetContext).pop();
                        _openLibrary(LibraryTab.favorites);
                      },
                    ),
                    ListTile(
                      leading: Badge(
                        isLabelVisible: widget.followRepository.updateCount > 0,
                        smallSize: 8,
                        child: const Icon(Icons.notifications_outlined),
                      ),
                      title: Text(
                        '追更 (${widget.followRepository.items.length})',
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () {
                        Navigator.of(sheetContext).pop();
                        _openLibrary(LibraryTab.follows);
                      },
                    ),
                    ListTile(
                      leading: const Icon(Icons.subscriptions_outlined),
                      title: const Text('导入与管理视频源'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () {
                        Navigator.of(sheetContext).pop();
                        _selectTab(_sourcesIndex);
                      },
                    ),
                    ListTile(
                      leading: const Icon(Icons.palette_outlined),
                      title: const Text('修改播放器名称与图标'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () {
                        Navigator.of(sheetContext).pop();
                        _openBrandCustomize();
                      },
                    ),
                    ListTile(
                      enabled: !widget.updateService.checking,
                      leading: Icon(
                        Icons.system_update_alt_rounded,
                        color: widget.updateService.availableUpdate != null
                            ? colorScheme.primary
                            : null,
                      ),
                      title: Text(
                        _updateActionLabel(),
                        style: widget.updateService.availableUpdate != null
                            ? TextStyle(
                                color: colorScheme.primary,
                                fontWeight: FontWeight.w700,
                              )
                            : null,
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: widget.updateService.checking
                          ? null
                          : () {
                              Navigator.of(sheetContext).pop();
                              unawaited(_manualCheckUpdates());
                            },
                    ),
                    ListTile(
                      leading: const Icon(Icons.tune_rounded),
                      title: const Text('播放设置与备份'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () {
                        Navigator.of(sheetContext).pop();
                        _openSettings();
                      },
                    ),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildDesktopSourceSwitcher(
    BuildContext context,
    VideoSource? active,
    List<VideoSource> sources, {
    double maxWidth = 190,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final hasSource = active != null;

    return MenuAnchor(
      controller: _sourceMenuController,
      alignmentOffset: const Offset(0, 8),
      menuChildren: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '当前视频源（${sources.length}）',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
        if (sources.isEmpty)
          MenuItemButton(
            leadingIcon: const Icon(Icons.add_circle_outline_rounded, size: 18),
            onPressed: () => _selectTab(_sourcesIndex),
            child: const Text('尚未配置，去导入视频源'),
          )
        else ...[
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 280, minWidth: 240),
            child: SingleChildScrollView(
              primary: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final src in sources)
                    MenuItemButton(
                      leadingIcon: Icon(
                        src.id == active?.id
                            ? Icons.check_circle_rounded
                            : Icons.radio_button_unchecked_rounded,
                        size: 18,
                        color: src.id == active?.id
                            ? colorScheme.primary
                            : colorScheme.onSurfaceVariant,
                      ),
                      onPressed: () {
                        widget.settingsController.setActiveSourceId(src.id);
                      },
                      child: SizedBox(
                        width: 210,
                        child: Text(
                          src.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: src.id == active?.id
                                ? FontWeight.w700
                                : FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const Divider(height: 8),
          MenuItemButton(
            leadingIcon: const Icon(Icons.refresh_rounded, size: 18),
            onPressed: _refreshActiveSource,
            child: const Text('刷新当前视频源'),
          ),
          MenuItemButton(
            leadingIcon: const Icon(Icons.subscriptions_outlined, size: 18),
            onPressed: () => _selectTab(_sourcesIndex),
            child: const Text('导入与管理视频源'),
          ),
        ],
      ],
      builder: (context, controller, child) {
        return Tooltip(
          message: '快速切换视频源',
          child: InkWell(
            key: const ValueKey('top_source_switcher'),
            borderRadius: BorderRadius.circular(20),
            onTap: () {
              if (controller.isOpen) {
                controller.close();
              } else {
                _profileMenuController.close();
                controller.open();
              }
            },
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: Ink(
                height: 40,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: controller.isOpen
                        ? colorScheme.primary
                        : colorScheme.outlineVariant,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: hasSource
                            ? colorScheme.tertiary
                            : colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 7),
                    Flexible(
                      child: Text(
                        active?.name ?? '未添加源',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 3),
                    Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 16,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildDesktopProfileMenu(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final settings = widget.settingsController;

    return MenuAnchor(
      controller: _profileMenuController,
      alignmentOffset: const Offset(-160, 8),
      menuChildren: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
          child: SizedBox(
            width: 248,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    AppBrandLogo(settingsController: settings, size: 34),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            settings.displayAppName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            '历史 ${widget.historyRepository.items.length} · '
                            '收藏 ${widget.favoritesRepository.items.length}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _ThemeQuickToggle(settingsController: settings),
              ],
            ),
          ),
        ),
        const Divider(height: 6),
        MenuItemButton(
          leadingIcon: const Icon(Icons.history_rounded, size: 18),
          onPressed: () => _openLibrary(LibraryTab.history),
          child: Text('观看历史 (${widget.historyRepository.items.length})'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.favorite_outline_rounded, size: 18),
          onPressed: () => _openLibrary(LibraryTab.favorites),
          child: Text('我的收藏 (${widget.favoritesRepository.items.length})'),
        ),
        MenuItemButton(
          leadingIcon: Badge(
            isLabelVisible: widget.followRepository.updateCount > 0,
            smallSize: 8,
            child: const Icon(Icons.notifications_outlined, size: 18),
          ),
          onPressed: () => _openLibrary(LibraryTab.follows),
          child: Text('追更 (${widget.followRepository.items.length})'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.subscriptions_outlined, size: 18),
          onPressed: () => _selectTab(_sourcesIndex),
          child: const Text('导入与管理视频源'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.palette_outlined, size: 18),
          onPressed: _openBrandCustomize,
          child: const Text('修改播放器名称与图标'),
        ),
        MenuItemButton(
          leadingIcon: Icon(
            Icons.system_update_alt_rounded,
            size: 18,
            color: widget.updateService.availableUpdate != null
                ? colorScheme.primary
                : null,
          ),
          onPressed: widget.updateService.checking
              ? null
              : () => unawaited(_manualCheckUpdates()),
          child: Text(
            _updateActionLabel(),
            style: widget.updateService.availableUpdate != null
                ? TextStyle(
                    color: colorScheme.primary,
                    fontWeight: FontWeight.w700,
                  )
                : null,
          ),
        ),
        const Divider(height: 6),
        MenuItemButton(
          leadingIcon: const Icon(Icons.tune_rounded, size: 18),
          onPressed: _openSettings,
          child: const Text('播放设置与备份'),
        ),
      ],
      builder: (context, controller, child) {
        return Tooltip(
          message: '我（历史、收藏、外观与设置）',
          child: InkWell(
            key: const ValueKey('top_profile_button'),
            borderRadius: BorderRadius.circular(20),
            onTap: () {
              if (controller.isOpen) {
                controller.close();
              } else {
                _sourceMenuController.close();
                controller.open();
              }
            },
            child: Ink(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
              decoration: BoxDecoration(
                color: controller.isOpen
                    ? colorScheme.primary.withValues(alpha: 0.16)
                    : colorScheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: controller.isOpen
                      ? colorScheme.primary
                      : colorScheme.outlineVariant,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.person_rounded,
                    size: 18,
                    color: controller.isOpen
                        ? colorScheme.primary
                        : colorScheme.onSurface,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    '我',
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (widget.updateService.availableUpdate != null) ...[
                    const SizedBox(width: 5),
                    Container(
                      key: const ValueKey('update_badge_dot'),
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: colorScheme.primary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildDesktopSidebar(
    BuildContext context, {
    required bool compact,
    required int sourceCount,
    required int followUpdateCount,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final collapsed = widget.settingsController.sidebarCollapsed;
    final width = collapsed
        ? 72.0
        : compact
        ? 168.0
        : 206.0;
    return AnimatedContainer(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : AppTheme.transition,
      curve: AppTheme.curve,
      key: const ValueKey('desktop_sidebar'),
      width: width,
      decoration: BoxDecoration(
        color: theme.brightness == Brightness.dark
            ? colorScheme.surfaceContainerLow
            : colorScheme.surface,
        border: Border(right: BorderSide(color: colorScheme.outlineVariant)),
      ),
      child: LayoutBuilder(
        builder: (context, size) {
          // 按动画中每一帧的真实宽度判断，避免展开瞬间挤压标签。
          final iconsOnly = size.maxWidth < 148;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 品牌标识区
              InkWell(
                onTap: () => _selectChannel(BrowseChannel.home),
                child: Container(
                  height: 64,
                  padding: EdgeInsets.symmetric(horizontal: iconsOnly ? 0 : 14),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      AppBrandLogo(
                        settingsController: widget.settingsController,
                        size: 32,
                      ),
                      if (!iconsOnly) ...[
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            widget.settingsController.displayAppName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              Divider(height: 1, color: colorScheme.outlineVariant),
              Expanded(
                child: SingleChildScrollView(
                  primary: false,
                  padding: const EdgeInsets.fromLTRB(10, 12, 10, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!iconsOnly) const _SidebarSectionLabel(label: '探索频道'),
                      _SidebarNavItem(
                        iconsOnly: iconsOnly,
                        icon: Icons.home_outlined,
                        selectedIcon: Icons.home_rounded,
                        label: '首页',
                        selected:
                            _selectedIndex == _homeIndex &&
                            _activeChannel == BrowseChannel.home,
                        onTap: () => _selectChannel(BrowseChannel.home),
                      ),
                      _SidebarNavItem(
                        iconsOnly: iconsOnly,
                        key: const ValueKey('sidebar_ranking'),
                        icon: Icons.local_fire_department_outlined,
                        selectedIcon: Icons.local_fire_department_rounded,
                        label: '排行榜',
                        selected: _selectedIndex == _rankingIndex,
                        onTap: () => _selectTab(_rankingIndex),
                      ),
                      _SidebarNavItem(
                        iconsOnly: iconsOnly,
                        icon: Icons.tv_outlined,
                        selectedIcon: Icons.tv_rounded,
                        label: '剧集',
                        selected:
                            _selectedIndex == _homeIndex &&
                            _activeChannel == BrowseChannel.series,
                        onTap: () => _selectChannel(BrowseChannel.series),
                      ),
                      _SidebarNavItem(
                        iconsOnly: iconsOnly,
                        icon: Icons.movie_outlined,
                        selectedIcon: Icons.movie_filter_rounded,
                        label: '电影',
                        selected:
                            _selectedIndex == _homeIndex &&
                            _activeChannel == BrowseChannel.movies,
                        onTap: () => _selectChannel(BrowseChannel.movies),
                      ),
                      _SidebarNavItem(
                        iconsOnly: iconsOnly,
                        icon: Icons.animation_outlined,
                        selectedIcon: Icons.animation_rounded,
                        label: '动漫',
                        selected:
                            _selectedIndex == _homeIndex &&
                            _activeChannel == BrowseChannel.anime,
                        onTap: () => _selectChannel(BrowseChannel.anime),
                      ),
                      _SidebarNavItem(
                        iconsOnly: iconsOnly,
                        icon: Icons.auto_awesome_outlined,
                        selectedIcon: Icons.auto_awesome_rounded,
                        label: '综艺',
                        selected:
                            _selectedIndex == _homeIndex &&
                            _activeChannel == BrowseChannel.variety,
                        onTap: () => _selectChannel(BrowseChannel.variety),
                      ),
                      const SizedBox(height: 12),
                      if (!iconsOnly)
                        const _SidebarSectionLabel(label: '我的空间')
                      else
                        const Divider(height: 18),
                      _SidebarNavItem(
                        iconsOnly: iconsOnly,
                        icon: Icons.collections_bookmark_outlined,
                        selectedIcon: Icons.collections_bookmark_rounded,
                        label: '片库追更',
                        badgeCount: followUpdateCount,
                        selected: _selectedIndex == _libraryIndex,
                        onTap: () => _selectTab(_libraryIndex),
                      ),
                      _SidebarNavItem(
                        iconsOnly: iconsOnly,
                        key: const ValueKey('sidebar_local_media'),
                        icon: Icons.folder_outlined,
                        selectedIcon: Icons.folder_rounded,
                        label: '本地播放',
                        selected: _selectedIndex == _localMediaIndex,
                        onTap: () => _selectTab(_localMediaIndex),
                      ),
                      _SidebarNavItem(
                        iconsOnly: iconsOnly,
                        key: const ValueKey('sidebar_webdav'),
                        icon: Icons.cloud_outlined,
                        selectedIcon: Icons.cloud_rounded,
                        label: '网盘/NAS',
                        selected: _selectedIndex == _webDavIndex,
                        onTap: () => _selectTab(_webDavIndex),
                      ),
                      _SidebarNavItem(
                        iconsOnly: iconsOnly,
                        icon: Icons.subscriptions_outlined,
                        selectedIcon: Icons.subscriptions_rounded,
                        label: '视频源',
                        trailingText: sourceCount > 0 ? '$sourceCount' : null,
                        selected: _selectedIndex == _sourcesIndex,
                        onTap: () => _selectTab(_sourcesIndex),
                      ),
                    ],
                  ),
                ),
              ),
              Divider(height: 1, color: colorScheme.outlineVariant),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                child: _SidebarNavItem(
                  iconsOnly: iconsOnly,
                  icon: Icons.tune_rounded,
                  selectedIcon: Icons.tune_rounded,
                  label: '设置与备份',
                  selected: false,
                  onTap: _openSettings,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildDesktopTopBar(
    BuildContext context,
    VideoSource? active,
    List<VideoSource> sources, {
    required double availableWidth,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final barColor = theme.brightness == Brightness.dark
        ? colorScheme.surfaceContainerLow
        : colorScheme.surface;
    final isCompactDesktop = availableWidth < 880;
    final isSearchActive = _selectedIndex == _searchIndex;

    return Container(
      height: 64,
      padding: EdgeInsets.symmetric(horizontal: isCompactDesktop ? 14 : 22),
      decoration: BoxDecoration(
        color: barColor,
        border: Border(bottom: BorderSide(color: colorScheme.outlineVariant)),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Row(
          children: [
            IconButton(
              key: const ValueKey('sidebar_toggle'),
              tooltip: widget.settingsController.sidebarCollapsed
                  ? '展开侧栏'
                  : '收起侧栏',
              onPressed: () => unawaited(
                widget.settingsController.setSidebarCollapsed(
                  !widget.settingsController.sidebarCollapsed,
                ),
              ),
              icon: AnimatedRotation(
                turns: widget.settingsController.sidebarCollapsed ? .5 : 0,
                duration: AppTheme.transition,
                curve: AppTheme.curve,
                child: const Icon(Icons.menu_open_rounded),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: isCompactDesktop ? 240 : 380,
                  ),
                  child: Tooltip(
                    message: '搜索影片（支持多源聚合搜索）',
                    child: InkWell(
                      key: const ValueKey('top_search_button'),
                      borderRadius: BorderRadius.circular(22),
                      onTap: () => _selectTab(_searchIndex),
                      child: Ink(
                        height: 40,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        decoration: BoxDecoration(
                          color: isSearchActive
                              ? colorScheme.primary.withValues(alpha: 0.14)
                              : colorScheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(22),
                          border: Border.all(
                            color: isSearchActive
                                ? colorScheme.primary
                                : colorScheme.outlineVariant,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.search_rounded,
                              size: 18,
                              color: isSearchActive
                                  ? colorScheme.primary
                                  : colorScheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                isSearchActive ? '多源聚合搜索' : '搜索影片、剧集、动漫…',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: isSearchActive
                                      ? colorScheme.primary
                                      : colorScheme.onSurfaceVariant,
                                  fontWeight: isSearchActive
                                      ? FontWeight.w600
                                      : FontWeight.normal,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            _buildDesktopSourceSwitcher(
              context,
              active,
              sources,
              maxWidth: isCompactDesktop ? 148 : 200,
            ),
            const SizedBox(width: 10),
            _buildDesktopProfileMenu(context),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.sourceRepository,
        widget.settingsController,
        widget.historyRepository,
        widget.favoritesRepository,
        widget.followRepository,
        widget.updateService,
      ]),
      builder: (context, _) {
        final sources = widget.sourceRepository.sources;
        final active = _activeSource;

        return LayoutBuilder(
          builder: (context, constraints) {
            final isWide = constraints.maxWidth >= _desktopBreakpoint;
            final isCompactDesktop = constraints.maxWidth < 880;
            final theme = Theme.of(context);
            final colorScheme = theme.colorScheme;

            final pages = <Widget>[
              BrowsePage(
                key: _browsePageKey,
                sourceRepository: widget.sourceRepository,
                settingsController: widget.settingsController,
                vodService: widget.vodService,
                playerController: widget.playerController,
                historyRepository: widget.historyRepository,
                favoritesRepository: widget.favoritesRepository,
                followRepository: widget.followRepository,
                associationRepository: widget.associationRepository,
                aggregateSearchService: widget.aggregateSearchService,
                subtitleService: widget.subtitleService,
                refreshSignal: _browseRefreshSignal,
                activeChannel: _activeChannel,
                onSelectChannel: _selectChannel,
                showMobileChannelStrip: !isWide,
                onOpenSources: () => _selectTab(_sourcesIndex),
                onOpenBatchImport: () {
                  _selectTab(_sourcesIndex);
                  _openBatchImportSignal.value += 1;
                },
                onOpenSingleAdd: () {
                  _selectTab(_sourcesIndex);
                  _openSingleAddSignal.value += 1;
                },
                onOpenRanking: () => _selectTab(_rankingIndex),
                onOpenLocalMedia:
                    widget.onOpenLocalMedia ??
                    () => _selectTab(_localMediaIndex),
                onOpenWebDav:
                    widget.onOpenWebDav ?? () => _selectTab(_webDavIndex),
                onOpenHistory: () => _openLibrary(LibraryTab.history),
              ),
              _libraryEmbeddedPage,
              _sourcesPage,
              _searchPage,
              if (_visitedTabs.contains(_rankingIndex))
                RankingPage(
                  key: _rankingPageKey,
                  sourceRepository: widget.sourceRepository,
                  settingsController: widget.settingsController,
                  vodService: widget.vodService,
                  playerController: widget.playerController,
                  historyRepository: widget.historyRepository,
                  favoritesRepository: widget.favoritesRepository,
                  followRepository: widget.followRepository,
                  associationRepository: widget.associationRepository,
                  aggregateSearchService: widget.aggregateSearchService,
                  subtitleService: widget.subtitleService,
                  onOpenSources: () => _selectTab(_sourcesIndex),
                  showMobileChannelStrip: !isWide,
                  onSelectChannel: _selectChannel,
                )
              else
                const SizedBox.shrink(),
              if (_visitedTabs.contains(_localMediaIndex))
                LocalMediaPage(
                  playerController: widget.playerController,
                  settingsController: widget.settingsController,
                  subtitleService: widget.subtitleService,
                )
              else
                const SizedBox.shrink(),
              if (_visitedTabs.contains(_webDavIndex))
                WebDavPage(
                  isActive: _selectedIndex == _webDavIndex,
                  webDavRepository: _effectiveWebDavRepo,
                  webDavService: _effectiveWebDavService,
                  backupService: widget.backupService,
                  settingsController: widget.settingsController,
                  playerController: widget.playerController,
                  subtitleService: widget.subtitleService,
                )
              else
                const SizedBox.shrink(),
            ];

            return Scaffold(
              appBar: isWide
                  ? null
                  : AppBar(
                      titleSpacing: constraints.maxWidth < 400 ? 8 : 14,
                      title: Row(
                        children: [
                          AppBrandLogo(
                            settingsController: widget.settingsController,
                            size: 26,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              widget.settingsController.displayAppName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontSize: constraints.maxWidth < 390 ? 14 : 16,
                                letterSpacing: .15,
                              ),
                            ),
                          ),
                        ],
                      ),
                      bottom: PreferredSize(
                        preferredSize: const Size.fromHeight(1),
                        child: Divider(
                          height: 1,
                          color: colorScheme.outlineVariant,
                        ),
                      ),
                      actions: [
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 5),
                          child: InkWell(
                            key: const ValueKey('mobile_source_switcher'),
                            borderRadius: BorderRadius.circular(23),
                            onTap: _showMobileSourceSheet,
                            child: Container(
                              height: 46,
                              constraints: BoxConstraints(
                                minWidth: 48,
                                maxWidth: constraints.maxWidth < 400 ? 88 : 124,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: colorScheme.surfaceContainerHigh,
                                borderRadius: BorderRadius.circular(23),
                                border: Border.all(
                                  color: colorScheme.outlineVariant,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: active != null
                                          ? colorScheme.tertiary
                                          : colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Flexible(
                                    child: Text(
                                      active?.name ?? '切源',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                          ),
                                    ),
                                  ),
                                  const Icon(
                                    Icons.keyboard_arrow_down_rounded,
                                    size: 15,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        IconButton(
                          key: const ValueKey('mobile_local_media_button'),
                          tooltip: '本地播放',
                          constraints: const BoxConstraints.tightFor(
                            width: 46,
                            height: 46,
                          ),
                          onPressed: () => _selectTab(_localMediaIndex),
                          icon: const Icon(Icons.folder_outlined),
                        ),
                        IconButton(
                          key: const ValueKey('mobile_webdav_button'),
                          tooltip: '网盘/NAS',
                          constraints: const BoxConstraints.tightFor(
                            width: 46,
                            height: 46,
                          ),
                          onPressed: () => _selectTab(_webDavIndex),
                          icon: const Icon(Icons.cloud_outlined),
                        ),
                        IconButton(
                          key: const ValueKey('mobile_profile_button'),
                          tooltip: '我',
                          constraints: const BoxConstraints.tightFor(
                            width: 46,
                            height: 46,
                          ),
                          onPressed: _showMobileProfileSheet,
                          icon: Badge(
                            isLabelVisible:
                                widget.updateService.availableUpdate != null,
                            smallSize: 8,
                            child: const Icon(Icons.person_outline_rounded),
                          ),
                        ),
                        const SizedBox(width: 4),
                      ],
                    ),
              body: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (isWide)
                    _buildDesktopSidebar(
                      context,
                      compact: isCompactDesktop,
                      sourceCount: sources.length,
                      followUpdateCount: widget.followRepository.updateCount,
                    ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (isWide)
                          _buildDesktopTopBar(
                            context,
                            active,
                            sources,
                            availableWidth: constraints.maxWidth,
                          ),
                        Expanded(
                          child: IndexedStack(
                            key: _indexedStackKey,
                            index: _selectedIndex,
                            children: [
                              for (var i = 0; i < pages.length; i++)
                                AnimatedOpacity(
                                  opacity: i == _selectedIndex ? 1 : 0,
                                  duration:
                                      MediaQuery.disableAnimationsOf(context)
                                      ? Duration.zero
                                      : AppTheme.quick,
                                  curve: AppTheme.curve,
                                  child: TickerMode(
                                    enabled: i == _selectedIndex,
                                    child: pages[i],
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              bottomNavigationBar: isWide
                  ? null
                  : Container(
                      decoration: BoxDecoration(
                        border: Border(
                          top: BorderSide(color: colorScheme.outlineVariant),
                        ),
                      ),
                      child: NavigationBar(
                        height: constraints.maxHeight < 420 ? 60 : 72,
                        selectedIndex: _selectedIndex < 4
                            ? _selectedIndex
                            : _homeIndex,
                        onDestinationSelected: _selectTab,
                        destinations: [
                          const NavigationDestination(
                            icon: Icon(Icons.home_outlined),
                            selectedIcon: Icon(Icons.home_rounded),
                            label: '首页',
                          ),
                          NavigationDestination(
                            icon: Badge(
                              isLabelVisible:
                                  widget.followRepository.updateCount > 0,
                              smallSize: 8,
                              child: const Icon(
                                Icons.collections_bookmark_outlined,
                              ),
                            ),
                            selectedIcon: Badge(
                              isLabelVisible:
                                  widget.followRepository.updateCount > 0,
                              smallSize: 8,
                              child: const Icon(
                                Icons.collections_bookmark_rounded,
                              ),
                            ),
                            label: '片库',
                          ),
                          const NavigationDestination(
                            icon: Icon(Icons.subscriptions_outlined),
                            selectedIcon: Icon(Icons.subscriptions_rounded),
                            label: '视频源',
                          ),
                          const NavigationDestination(
                            icon: Icon(Icons.search_outlined),
                            selectedIcon: Icon(Icons.search_rounded),
                            label: '搜索',
                          ),
                        ],
                      ),
                    ),
            );
          },
        );
      },
    );
  }
}

class _SidebarSectionLabel extends StatelessWidget {
  const _SidebarSectionLabel({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}

class _SidebarNavItem extends StatelessWidget {
  const _SidebarNavItem({
    super.key,
    required this.iconsOnly,
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.badgeCount = 0,
    this.trailingText,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final int badgeCount;
  final String? trailingText;
  final bool iconsOnly;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final glyph = Icon(
      selected ? selectedIcon : icon,
      size: 21,
      color: selected ? colorScheme.primary : colorScheme.onSurfaceVariant,
    );
    final tile = Material(
      color: selected ? colorScheme.primaryContainer : Colors.transparent,
      animationDuration: AppTheme.quick,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.controlRadius),
        side: BorderSide(
          color: selected
              ? colorScheme.primary.withValues(alpha: .28)
              : Colors.transparent,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: 43,
          child: iconsOnly
              ? Center(
                  child: Badge(isLabelVisible: badgeCount > 0, child: glyph),
                )
              : Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 11),
                  child: Row(
                    children: [
                      glyph,
                      const SizedBox(width: 9),
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: selected
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: selected
                                ? colorScheme.onPrimaryContainer
                                : colorScheme.onSurface,
                          ),
                        ),
                      ),
                      if (badgeCount > 0)
                        Badge(
                          label: Text(
                            badgeCount > 99 ? "99+" : badgeCount.toString(),
                          ),
                        )
                      else if (trailingText != null)
                        Text(
                          trailingText!,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
        ),
      ),
    );
    return Semantics(
      selected: selected,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 3),
        child: iconsOnly ? Tooltip(message: label, child: tile) : tile,
      ),
    );
  }
}

/// 外观昼夜快速三态切换（跟随系统 / 白天 / 夜晚）。
class _ThemeQuickToggle extends StatelessWidget {
  const _ThemeQuickToggle({required this.settingsController});

  final AppSettingsController settingsController;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final current = settingsController.themeMode;

    Widget chip(ThemeMode mode, String label, IconData icon) {
      final active = current == mode;
      return Expanded(
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => settingsController.setThemeMode(mode),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 7),
            decoration: BoxDecoration(
              color: active ? colorScheme.primary : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  icon,
                  size: 14,
                  color: active
                      ? colorScheme.onPrimary
                      : colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Text(
                  label,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                    color: active
                        ? colorScheme.onPrimary
                        : colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colorScheme.outlineVariant),
      ),
      child: Row(
        children: [
          chip(ThemeMode.system, '跟随系统', Icons.brightness_auto_outlined),
          chip(ThemeMode.light, '白天', Icons.light_mode_outlined),
          chip(ThemeMode.dark, '夜晚', Icons.dark_mode_outlined),
        ],
      ),
    );
  }
}
