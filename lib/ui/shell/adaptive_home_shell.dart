import 'package:flutter/material.dart';

import '../../core/constants/app_meta.dart';
import '../pages/about_page.dart';
import '../pages/direct_play_page.dart';
import '../pages/sources_placeholder_page.dart';

class AdaptiveHomeShell extends StatefulWidget {
  const AdaptiveHomeShell({super.key, this.enableNativePlayer = true});

  final bool enableNativePlayer;

  @override
  State<AdaptiveHomeShell> createState() => _AdaptiveHomeShellState();
}

class _AdaptiveHomeShellState extends State<AdaptiveHomeShell> {
  static const double _desktopBreakpoint = 720;
  int _selectedIndex = 0;

  @override
  Widget build(BuildContext context) {
    final pages = [
      DirectPlayPage(enableNativePlayer: widget.enableNativePlayer),
      const SourcesPlaceholderPage(),
      const AboutPage(),
    ];

    const destinations = [
      (
        label: '直链播放',
        icon: Icons.play_arrow_outlined,
        selectedIcon: Icons.play_arrow_rounded,
      ),
      (
        label: '源管理',
        icon: Icons.subscriptions_outlined,
        selectedIcon: Icons.subscriptions_rounded,
      ),
      (
        label: '关于与声明',
        icon: Icons.info_outline_rounded,
        selectedIcon: Icons.info_rounded,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= _desktopBreakpoint;
        final colorScheme = Theme.of(context).colorScheme;

        if (isWide) {
          return Scaffold(
            body: Row(
              children: [
                NavigationRail(
                  selectedIndex: _selectedIndex,
                  onDestinationSelected: (index) {
                    setState(() => _selectedIndex = index);
                  },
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
                          style: Theme.of(context).textTheme.labelSmall?.copyWith(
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
                Expanded(
                  child: IndexedStack(
                    index: _selectedIndex,
                    children: pages,
                  ),
                ),
              ],
            ),
          );
        }

        return Scaffold(
          appBar: AppBar(
            title: const Text(AppMeta.appName),
            centerTitle: false,
          ),
          body: IndexedStack(
            index: _selectedIndex,
            children: pages,
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: _selectedIndex,
            onDestinationSelected: (index) {
              setState(() => _selectedIndex = index);
            },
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
