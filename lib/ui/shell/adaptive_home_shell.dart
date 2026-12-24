import 'package:flutter/material.dart';

import '../../core/constants/app_meta.dart';
import '../../data/repositories/library_repository.dart';
import '../../data/repositories/source_repository.dart';
import '../../services/app_player_controller.dart';
import '../../services/backup_service.dart';
import '../../services/settings_service.dart';
import '../../services/vod_service.dart';
import '../pages/browse_page.dart';
import '../pages/direct_play_page.dart';
import '../pages/library_page.dart';
import '../pages/search_page.dart';
import '../pages/settings_page.dart';
import '../pages/sources_page.dart';

/// 响应式跨端外壳：宽屏左侧 NavigationRail、窄屏底部 NavigationBar；
/// 使用单一 Scaffold + GlobalKey 绑定 IndexedStack（5 个主入口），跨 720px 断点缩放/旋转时不断播、不丢状态；
/// 顶部/侧边提供一键「直链」播放入口。
class AdaptiveHomeShell extends StatefulWidget {
  const AdaptiveHomeShell({
    super.key,
    required this.sourceRepository,
    required this.settingsController,
    required this.vodService,
    required this.playerController,
    required this.historyRepository,
    required this.favoritesRepository,
    required this.backupService,
  });

  final SourceRepository sourceRepository;
  final AppSettingsController settingsController;
  final VodService vodService;
  final AppPlayerController playerController;
  final WatchHistoryRepository historyRepository;
  final FavoritesRepository favoritesRepository;
  final BackupService backupService;

  @override
  State<AdaptiveHomeShell> createState() => _AdaptiveHomeShellState();
}

class _AdaptiveHomeShellState extends State<AdaptiveHomeShell> {
  static const double _desktopBreakpoint = 720;

  final GlobalKey _indexedStackKey = GlobalKey(debugLabel: 'main_indexed_stack');
  int _selectedIndex = 0;

  late final List<Widget> _pages = [
    BrowsePage(
      sourceRepository: widget.sourceRepository,
      settingsController: widget.settingsController,
      vodService: widget.vodService,
      playerController: widget.playerController,
      historyRepository: widget.historyRepository,
      favoritesRepository: widget.favoritesRepository,
      onSelectTab: _selectTab,
      onOpenDirectPlay: _openDirectPlay,
    ),
    SearchPage(
      sourceRepository: widget.sourceRepository,
      settingsController: widget.settingsController,
      vodService: widget.vodService,
      playerController: widget.playerController,
      historyRepository: widget.historyRepository,
      favoritesRepository: widget.favoritesRepository,
    ),
    LibraryPage(
      sourceRepository: widget.sourceRepository,
      settingsController: widget.settingsController,
      vodService: widget.vodService,
      playerController: widget.playerController,
      historyRepository: widget.historyRepository,
      favoritesRepository: widget.favoritesRepository,
    ),
    SourcesPage(
      sourceRepository: widget.sourceRepository,
      settingsController: widget.settingsController,
      vodService: widget.vodService,
    ),
    SettingsPage(
      settingsController: widget.settingsController,
      sourceRepository: widget.sourceRepository,
      favoritesRepository: widget.favoritesRepository,
      historyRepository: widget.historyRepository,
      backupService: widget.backupService,
      playerController: widget.playerController,
      onOpenDirectPlay: _openDirectPlay,
    ),
  ];

  void _selectTab(int index) {
    if (index == _selectedIndex) {
      return;
    }
    setState(() => _selectedIndex = index);
  }

  void _openDirectPlay() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DirectPlayPage(
          playerController: widget.playerController,
          settingsController: widget.settingsController,
          asStandalonePage: true,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const destinations = [
      (
        label: '首页',
        icon: Icons.home_outlined,
        selectedIcon: Icons.home_rounded,
      ),
      (
        label: '搜索',
        icon: Icons.search_outlined,
        selectedIcon: Icons.search_rounded,
      ),
      (
        label: '片库',
        icon: Icons.bookmarks_outlined,
        selectedIcon: Icons.bookmarks_rounded,
      ),
      (
        label: '源管理',
        icon: Icons.subscriptions_outlined,
        selectedIcon: Icons.subscriptions_rounded,
      ),
      (
        label: '设置',
        icon: Icons.settings_outlined,
        selectedIcon: Icons.settings_rounded,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= _desktopBreakpoint;
        final colorScheme = Theme.of(context).colorScheme;

        return Scaffold(
          appBar: isWide
              ? null
              : AppBar(
                  title: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(7),
                        child: Image.asset(
                          'assets/icon/app_icon.png',
                          width: 28,
                          height: 28,
                          errorBuilder: (_, __, ___) => const Icon(
                            Icons.play_circle_fill_rounded,
                            size: 24,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      const Text(AppMeta.appName),
                    ],
                  ),
                  centerTitle: false,
                  actions: [
                    TextButton.icon(
                      onPressed: _openDirectPlay,
                      icon: const Icon(Icons.link_rounded, size: 18),
                      label: const Text('直链'),
                    ),
                  ],
                ),
          body: Row(
            children: [
              if (isWide) ...[
                NavigationRail(
                  selectedIndex: _selectedIndex,
                  onDestinationSelected: _selectTab,
                  labelType: NavigationRailLabelType.all,
                  leading: Padding(
                    padding: const EdgeInsets.only(top: 12, bottom: 20),
                    child: Column(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(11),
                          child: Image.asset(
                            'assets/icon/app_icon.png',
                            width: 40,
                            height: 40,
                            errorBuilder: (_, __, ___) => Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                color: colorScheme.primaryContainer,
                                borderRadius: BorderRadius.circular(11),
                              ),
                              child: Icon(
                                Icons.play_circle_fill_rounded,
                                color: colorScheme.onPrimaryContainer,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          AppMeta.appName,
                          style:
                              Theme.of(context).textTheme.labelSmall?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                        ),
                      ],
                    ),
                  ),
                  trailing: Expanded(
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 16),
                        child: IconButton.filledTonal(
                          tooltip: '直链播放',
                          onPressed: _openDirectPlay,
                          icon: const Icon(Icons.link_rounded),
                        ),
                      ),
                    ),
                  ),
                  destinations: [
                    for (final d in destinations)
                      NavigationRailDestination(
                        icon: Icon(d.icon),
                        selectedIcon: Icon(d.selectedIcon),
                        label: Text(d.label),
                      ),
                  ],
                ),
                const VerticalDivider(width: 1),
              ],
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
              : NavigationBar(
                  selectedIndex: _selectedIndex,
                  onDestinationSelected: _selectTab,
                  destinations: [
                    for (final d in destinations)
                      NavigationDestination(
                        icon: Icon(d.icon),
                        selectedIcon: Icon(d.selectedIcon),
                        label: d.label,
                      ),
                  ],
                ),
        );
      },
    );
  }
}
