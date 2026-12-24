import 'package:flutter/material.dart';

import '../../core/constants/app_meta.dart';
import '../../data/repositories/source_repository.dart';
import '../../services/app_player_controller.dart';
import '../../services/settings_service.dart';
import '../../services/vod_service.dart';
import '../pages/about_page.dart';
import '../pages/browse_page.dart';
import '../pages/direct_play_page.dart';
import '../pages/search_page.dart';
import '../pages/sources_page.dart';

/// 响应式跨端外壳：宽屏左侧 NavigationRail、窄屏底部 NavigationBar；
/// 使用单一 Scaffold + GlobalKey 绑定 IndexedStack，跨 720px 断点缩放/旋转时不断播、不丢状态。
class AdaptiveHomeShell extends StatefulWidget {
  const AdaptiveHomeShell({
    super.key,
    required this.sourceRepository,
    required this.settingsController,
    required this.vodService,
    required this.playerController,
  });

  final SourceRepository sourceRepository;
  final AppSettingsController settingsController;
  final VodService vodService;
  final AppPlayerController playerController;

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
      onSelectTab: _selectTab,
    ),
    SearchPage(
      sourceRepository: widget.sourceRepository,
      settingsController: widget.settingsController,
      vodService: widget.vodService,
      playerController: widget.playerController,
    ),
    SourcesPage(
      sourceRepository: widget.sourceRepository,
      settingsController: widget.settingsController,
      vodService: widget.vodService,
    ),
    DirectPlayPage(
      playerController: widget.playerController,
      settingsController: widget.settingsController,
    ),
    AboutPage(
      settingsController: widget.settingsController,
    ),
  ];

  void _selectTab(int index) {
    if (index == _selectedIndex) {
      return;
    }
    setState(() => _selectedIndex = index);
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
        label: '源管理',
        icon: Icons.subscriptions_outlined,
        selectedIcon: Icons.subscriptions_rounded,
      ),
      (
        label: '直链',
        icon: Icons.play_arrow_outlined,
        selectedIcon: Icons.play_arrow_rounded,
      ),
      (
        label: '关于',
        icon: Icons.info_outline_rounded,
        selectedIcon: Icons.info_rounded,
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
                  title: const Text(AppMeta.appName),
                  centerTitle: false,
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
                        Container(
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
