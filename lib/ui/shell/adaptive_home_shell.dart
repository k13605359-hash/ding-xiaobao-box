import 'dart:async';

import 'package:flutter/material.dart';

import '../../data/models/video_source.dart';
import '../../data/repositories/association_repository.dart';
import '../../data/repositories/library_repository.dart';
import '../../data/repositories/search_history_repository.dart';
import '../../data/repositories/source_repository.dart';
import '../../services/aggregate_search_service.dart';
import '../../services/app_player_controller.dart';
import '../../services/backup_service.dart';
import '../../services/follow_update_service.dart';
import '../../services/settings_service.dart';
import '../../services/subtitle_service.dart';
import '../../services/update_service.dart';
import '../../services/vod_service.dart';
import '../pages/browse_page.dart';
import '../pages/library_page.dart';
import '../pages/search_page.dart';
import '../pages/settings_page.dart';
import '../pages/sources_page.dart';
import '../widgets/app_brand_logo.dart';
import '../widgets/brand_customize_dialog.dart';
import '../widgets/update_dialog.dart';

/// 亚马逊 Prime Video 风格跨端外壳（零左侧栏、零废键、零重复导航）：
/// - 桌面宽屏（>= 720px）：顶部通栏固定导航，左侧 [Logo+名称] + 2 个主导航（首页 / 视频源），
///   右侧 3 个实功能控制（搜索 / 快捷切源 MenuAnchor / 个人中心「我」MenuAnchor）。
/// - 移动窄屏（< 720px）：顶部精简栏（品牌 + 快捷切源 BottomSheet +「我」BottomSheet）+ 底部导航栏，
///   所有 BottomSheet 带安全区底部内边距。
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

  @override
  State<AdaptiveHomeShell> createState() => _AdaptiveHomeShellState();
}

class _AdaptiveHomeShellState extends State<AdaptiveHomeShell> {
  static const double _desktopBreakpoint = 720;

  static const int _homeIndex = 0;
  static const int _sourcesIndex = 1;
  static const int _searchIndex = 2;

  final GlobalKey _indexedStackKey = GlobalKey(debugLabel: 'main_indexed_stack');
  final ValueNotifier<int> _browseRefreshSignal = ValueNotifier<int>(0);
  final ValueNotifier<int> _openBatchImportSignal = ValueNotifier<int>(0);
  final MenuController _sourceMenuController = MenuController();
  final MenuController _profileMenuController = MenuController();

  int _selectedIndex = _homeIndex;
  bool _autoUpdateTriggered = false;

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
    );
  }

  Future<void> _manualCheckUpdates() async {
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
      );
      return;
    }
    if (res.message.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(res.message)),
      );
    }
  }

  late final List<Widget> _pages = [
    BrowsePage(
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
      onOpenSources: () => _selectTab(_sourcesIndex),
      onOpenBatchImport: () {
        _selectTab(_sourcesIndex);
        _openBatchImportSignal.value += 1;
      },
      onOpenHistory: () => _openLibrary(LibraryTab.history),
    ),
    SourcesPage(
      sourceRepository: widget.sourceRepository,
      settingsController: widget.settingsController,
      vodService: widget.vodService,
      openBatchImportSignal: _openBatchImportSignal,
    ),
    SearchPage(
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
    ),
  ];

  @override
  void dispose() {
    widget.settingsController.removeListener(_maybeTriggerAutoUpdate);
    _browseRefreshSignal.dispose();
    _openBatchImportSignal.dispose();
    super.dispose();
  }

  VideoSource? get _activeSource {
    final sources = widget.sourceRepository.sources;
    if (sources.isEmpty) return null;
    return widget.sourceRepository
            .findById(widget.settingsController.activeSourceId) ??
        sources.first;
  }

  void _selectTab(int index) {
    if (index == _selectedIndex) return;
    setState(() => _selectedIndex = index);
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
              final maxListHeight =
                  (mq.size.height * 0.4).clamp(96.0, 280.0).toDouble();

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
                              selectedTileColor:
                                  colorScheme.primary.withValues(alpha: 0.14),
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
                                widget.settingsController
                                    .setActiveSourceId(src.id);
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
                        AppBrandLogo(
                          settingsController: settings,
                          size: 40,
                        ),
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
                        isLabelVisible:
                            widget.followRepository.updateCount > 0,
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
                        widget.updateService.checking
                            ? '正在检查更新…'
                            : (widget.updateService.availableUpdate != null
                                ? '发现新版本 v${widget.updateService.availableUpdate!.version}'
                                : '检查更新'),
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
            child: Container(
              constraints: BoxConstraints(maxWidth: maxWidth),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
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
                          ? const Color(0xFF22C55E)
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
            widget.updateService.checking
                ? '正在检查更新…'
                : (widget.updateService.availableUpdate != null
                    ? '发现新版本 v${widget.updateService.availableUpdate!.version}'
                    : '检查更新'),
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
            child: Container(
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

  Widget _buildDesktopTopBar(
    BuildContext context,
    VideoSource? active,
    List<VideoSource> sources, {
    required double availableWidth,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final barColor = isDark
        ? const Color(0xF200050D)
        : const Color(0xF5FFFFFF);
    final isCompactDesktop = availableWidth < 840;

    return Container(
      height: 64,
      padding: EdgeInsets.symmetric(horizontal: isCompactDesktop ? 16 : 24),
      decoration: BoxDecoration(
        color: barColor,
        border: Border(
          bottom: BorderSide(color: colorScheme.outlineVariant),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => _selectTab(_homeIndex),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 6,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          AppBrandLogo(
                            settingsController: widget.settingsController,
                            size: 32,
                          ),
                          const SizedBox(width: 10),
                          Flexible(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 180),
                              child: Text(
                                widget.settingsController.displayAppName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.2,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                SizedBox(width: isCompactDesktop ? 12 : 24),
                _TopNavTab(
                  label: '首页',
                  selected: _selectedIndex == _homeIndex,
                  onTap: () => _selectTab(_homeIndex),
                ),
                const SizedBox(width: 6),
                _TopNavTab(
                  label: '视频源',
                  selected: _selectedIndex == _sourcesIndex,
                  onTap: () => _selectTab(_sourcesIndex),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Tooltip(
            message: '搜索影片',
            child: IconButton(
              key: const ValueKey('top_search_button'),
              onPressed: () => _selectTab(_searchIndex),
              style: IconButton.styleFrom(
                backgroundColor: _selectedIndex == _searchIndex
                    ? colorScheme.primary.withValues(alpha: 0.16)
                    : Colors.transparent,
                foregroundColor: _selectedIndex == _searchIndex
                    ? colorScheme.primary
                    : colorScheme.onSurface,
              ),
              icon: const Icon(Icons.search_rounded),
            ),
          ),
          const SizedBox(width: 8),
          _buildDesktopSourceSwitcher(
            context,
            active,
            sources,
            maxWidth: isCompactDesktop ? 148 : 190,
          ),
          const SizedBox(width: 10),
          _buildDesktopProfileMenu(context),
        ],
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
            final theme = Theme.of(context);
            final colorScheme = theme.colorScheme;

            return Scaffold(
              appBar: isWide
                  ? null
                  : AppBar(
                      titleSpacing: 14,
                      title: Row(
                        children: [
                          AppBrandLogo(
                            settingsController: widget.settingsController,
                            size: 28,
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              widget.settingsController.displayAppName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w800,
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
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: InkWell(
                            key: const ValueKey('mobile_source_switcher'),
                            borderRadius: BorderRadius.circular(18),
                            onTap: _showMobileSourceSheet,
                            child: Container(
                              constraints: const BoxConstraints(maxWidth: 132),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: colorScheme.surfaceContainerHigh,
                                borderRadius: BorderRadius.circular(18),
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
                                          ? const Color(0xFF22C55E)
                                          : colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                  const SizedBox(width: 5),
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
                          key: const ValueKey('mobile_profile_button'),
                          tooltip: '我',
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
              body: Column(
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
                      children: _pages,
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
                        selectedIndex: _selectedIndex,
                        onDestinationSelected: _selectTab,
                        destinations: const [
                          NavigationDestination(
                            icon: Icon(Icons.home_outlined),
                            selectedIcon: Icon(Icons.home_rounded),
                            label: '首页',
                          ),
                          NavigationDestination(
                            icon: Icon(Icons.subscriptions_outlined),
                            selectedIcon: Icon(Icons.subscriptions_rounded),
                            label: '视频源',
                          ),
                          NavigationDestination(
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

class _TopNavTab extends StatelessWidget {
  const _TopNavTab({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected
              ? colorScheme.primary.withValues(alpha: 0.14)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          label,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
            color: selected
                ? colorScheme.onSurface
                : colorScheme.onSurfaceVariant,
          ),
        ),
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
