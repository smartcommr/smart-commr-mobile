import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../l10n/gen/app_localizations.dart';

/// Bottom-nav shell: Home · Capture · Communities · My Work · More.
///
/// Changed with the UI revamp, from Capture · Communities · My Work ·
/// My Schedule · Settings. Two things moved and both were deliberate:
///
///  * **Home is new.** The capture grid had become the app's front door by
///    default, so it carried a greeting's worth of status — sync banner,
///    project chip, category filter — above the tools it exists to show.
///    Splitting them lets the grid be a grid.
///  * **Schedule and Settings collapse into More**, which is what freed the
///    slot. Neither is a per-round destination; both are places you go
///    occasionally and on purpose. More also gives Organization a home at the
///    level SRD-M §4.1's navigation map always put it.
///
/// Icons + labels always shown together (M-SYS-041).
class AppShell extends StatelessWidget {
  const AppShell({super.key, required this.shell});

  final StatefulNavigationShell shell;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      body: shell,
      bottomNavigationBar: NavigationBar(
        selectedIndex: shell.currentIndex,
        onDestinationSelected: (index) => shell.goBranch(
          index,
          initialLocation: index == shell.currentIndex,
        ),
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        destinations: [
          NavigationDestination(
            icon: const Icon(Icons.home_outlined),
            selectedIcon: const Icon(Icons.home_rounded),
            label: l10n.navHome,
          ),
          NavigationDestination(
            icon: const Icon(Icons.add_circle_outline_rounded),
            selectedIcon: const Icon(Icons.add_circle_rounded),
            label: l10n.navCapture,
          ),
          NavigationDestination(
            icon: const Icon(Icons.holiday_village_outlined),
            selectedIcon: const Icon(Icons.holiday_village_rounded),
            label: l10n.navCommunities,
          ),
          NavigationDestination(
            icon: const Icon(Icons.assignment_outlined),
            selectedIcon: const Icon(Icons.assignment_rounded),
            label: l10n.navMyWork,
          ),
          NavigationDestination(
            icon: const Icon(Icons.more_horiz_rounded),
            selectedIcon: const Icon(Icons.more_horiz_rounded),
            label: l10n.navMore,
          ),
        ],
      ),
    );
  }
}
