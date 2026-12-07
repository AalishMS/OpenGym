import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../theme/app_theme.dart';
import '../theme/app_typography.dart';
import 'app_wordmark.dart';
import 'guided_tour.dart';
import 'nav_selection.dart';

/// Desktop sidebar navigation: the Dashboard, then the same destinations as
/// [AppBottomNav] under the same names and icons.
class AppNavRail extends StatelessWidget {
  final int currentIndex;
  final ValueChanged<int> onTap;
  final Map<int, GlobalKey> destinationKeys;

  /// The destination that carries an attention dot, such as Settings while an
  /// update is waiting.
  final int? badgedIndex;

  const AppNavRail({
    required this.currentIndex,
    required this.onTap,
    this.destinationKeys = const {},
    this.badgedIndex,
    super.key,
  });

  static const _icons = [
    LucideIcons.layoutDashboard,
    LucideIcons.house,
    LucideIcons.history,
    LucideIcons.trendingUp,
    LucideIcons.settings2,
  ];

  static const _labels = ['Dashboard', 'Home', 'History', 'Stats', 'Settings'];

  @override
  Widget build(BuildContext context) {
    final accent = accentColor(context);
    final textSecondary = textSecondaryColor(context);
    final selectedLabel = Theme.of(context).textTheme.labelMedium?.copyWith(
      color: accent,
      fontWeight: FontWeight.bold,
    );
    final unselectedLabel = Theme.of(
      context,
    ).textTheme.labelMedium?.copyWith(color: textSecondary);
    // Keep icon identity stable when the shell rebuilds during the tour.
    final iconKeys = {
      for (final entry in destinationKeys.entries)
        entry.key: GlobalObjectKey(entry.value),
    };
    // Built once here, so the selection's frames don't rebuild them.
    final icons = [
      for (var i = 0; i < _labels.length; i++)
        NavBadge(
          visible: badgedIndex == i,
          child: Icon(_icons[i], key: iconKeys[i]),
        ),
    ];

    return SizedBox(
      width: 180,
      child: Container(
        decoration: BoxDecoration(
          border: Border(right: BorderSide(color: hairlineColor(context))),
        ),
        child: NavigationRail(
          selectedIndex: currentIndex,
          onDestinationSelected: onTap,
          extended: true,
          minExtendedWidth: 180,
          backgroundColor: surfaceColor(context),
          indicatorColor: accent.withAlpha(20),
          selectedIconTheme: IconThemeData(color: accent, size: 20),
          unselectedIconTheme: IconThemeData(color: textSecondary, size: 20),
          selectedLabelTextStyle: selectedLabel,
          unselectedLabelTextStyle: unselectedLabel,
          leading: const Padding(
            padding: EdgeInsets.fromLTRB(16, 22, 16, 22),
            child: AppWordmark(fontSize: AppFontSize.titleMedium),
          ),
          destinations: [
            for (var i = 0; i < _labels.length; i++)
              NavigationRailDestination(
                icon: NavSelection(
                  selected: i == currentIndex,
                  builder:
                      (context, t) => IconTheme.merge(
                        data: IconThemeData(
                          color: Color.lerp(textSecondary, accent, t),
                        ),
                        child: icons[i],
                      ),
                ),
                label: GuidedTourTarget(
                  key: destinationKeys[i],
                  additionalTarget: iconKeys[i],
                  child: NavSelection(
                    selected: i == currentIndex,
                    builder:
                        (context, t) => Text(
                          _labels[i],
                          style: (i == currentIndex
                                  ? selectedLabel
                                  : unselectedLabel)
                              ?.copyWith(
                                color: Color.lerp(textSecondary, accent, t),
                              ),
                        ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
