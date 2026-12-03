import 'package:flutter/widgets.dart';

/// Keeps a tab that cannot be seen from rebuilding.
///
/// The shell keeps every tab alive in an `IndexedStack`, so each one would
/// rebuild for every change it depends on while another tab, or a pushed
/// screen such as the workout, is in front. While the gate is closed it hands
/// back what it last built, and the framework skips the subtree. It opens the
/// moment the tab can be seen again and builds from the data as it stands
/// then, so nothing shows stale.
///
/// A tab is in view when [active] is true and nothing covers it: a pushed
/// route turns tickers off for the screens beneath it. The build that closes
/// the gate still runs, so the tab sees its own switch to inactive.
///
/// A change in [revision] is not held back: pass what the tab shows that must
/// stay current even out of view (Home's plans), and leave the rest (the
/// completed sessions, the bulk of the work) to catch up when seen.
///
/// With [lazy], a tab that has never been in view builds nothing at all.
class TabGate extends StatefulWidget {
  final bool active;
  final bool lazy;
  final Object? revision;
  final WidgetBuilder builder;

  const TabGate({
    required this.active,
    required this.builder,
    this.lazy = false,
    this.revision,
    super.key,
  });

  @override
  State<TabGate> createState() => _TabGateState();
}

class _TabGateState extends State<TabGate> {
  Widget? _built;
  bool _wasInView = true;
  Object? _revision;

  @override
  Widget build(BuildContext context) {
    final inView = widget.active && TickerMode.valuesOf(context).enabled;
    final built = _built;
    if (!inView &&
        !_wasInView &&
        built != null &&
        widget.revision == _revision) {
      return built;
    }
    if (!inView && widget.lazy && built == null) return const SizedBox.shrink();
    _wasInView = inView;
    _revision = widget.revision;
    return _built = widget.builder(context);
  }
}
