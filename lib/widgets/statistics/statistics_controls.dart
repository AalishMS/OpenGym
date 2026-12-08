import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/motion.dart';
import '../../theme/radii.dart';
import '../../theme/spacing.dart';

/// A single scrolling row of pills, for options too many or too long to share
/// a track. The edge with more pills behind it fades, so the row reads as
/// scrollable instead of cut off.
class ScrollingPills<T> extends StatefulWidget {
  final List<T> values;
  final T selected;
  final String Function(T) labelFor;
  final ValueChanged<T> onSelected;
  final String keyPrefix;

  /// Start scrolled to the end, for rows whose latest option comes last.
  final bool startAtEnd;

  const ScrollingPills({
    super.key,
    required this.values,
    required this.selected,
    required this.labelFor,
    required this.onSelected,
    required this.keyPrefix,
    this.startAtEnd = false,
  });

  @override
  State<ScrollingPills<T>> createState() => _ScrollingPillsState<T>();
}

class _ScrollingPillsState<T> extends State<ScrollingPills<T>> {
  static const double _fade = 24;

  bool _fadeStart = false;
  bool _fadeEnd = false;

  bool _update(ScrollMetrics metrics) {
    final start = metrics.pixels > metrics.minScrollExtent + 1;
    final end = metrics.pixels < metrics.maxScrollExtent - 1;
    if (start != _fadeStart || end != _fadeEnd) {
      setState(() {
        _fadeStart = start;
        _fadeEnd = end;
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(
      context,
    ).textTheme.labelLarge?.copyWith(fontSize: AppFontSize.titleSmall);
    final row = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      reverse: widget.startAtEnd,
      child: Row(
        children: [
          for (final (index, value) in widget.values.indexed) ...[
            if (index > 0) const SizedBox(width: AppSpacing.sm),
            _Pill(
              key: ValueKey('${widget.keyPrefix}-$value'),
              label: widget.labelFor(value),
              selected: value == widget.selected,
              style: style,
              onTap: () => widget.onSelected(value),
            ),
          ],
        ],
      ),
    );
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) => _update(notification.metrics),
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) => _update(notification.metrics),
        child: ShaderMask(
          // Alpha-only mask under dstIn: black keeps a pixel, transparent
          // fades it. These stops are opacity, not colours.
          blendMode: BlendMode.dstIn,
          shaderCallback: (bounds) {
            final stop = bounds.width == 0 ? 0.0 : _fade / bounds.width;
            return LinearGradient(
              colors: [
                _fadeStart ? Colors.transparent : Colors.black,
                Colors.black,
                Colors.black,
                _fadeEnd ? Colors.transparent : Colors.black,
              ],
              stops: [0, stop, 1 - stop, 1],
            ).createShader(bounds);
          },
          child: row,
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  final String label;
  final bool selected;
  final TextStyle? style;
  final VoidCallback onTap;

  const _Pill({
    super.key,
    required this.label,
    required this.selected,
    required this.style,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final settle = AppMotion.of(context, AppMotion.quick);
    final action = selected ? null : onTap;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      // Excluding the InkWell's own node drops its tap action too, so the
      // pill offers it here.
      onTap: action,
      excludeSemantics: true,
      // The visible pill is compact; the tap target keeps the full 48px.
      child: InkWell(
        onTap: action,
        borderRadius: AppRadius.chip,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Center(
            widthFactor: 1,
            // The ground and its label settle together.
            child: AnimatedContainer(
              duration: settle,
              curve: AppMotion.curve,
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.xs + AppSpacing.xxs,
              ),
              decoration: BoxDecoration(
                color:
                    selected
                        ? accentFillColor(context)
                        : controlFillColor(context),
                borderRadius: AppRadius.pill,
              ),
              child: AnimatedDefaultTextStyle(
                duration: settle,
                curve: AppMotion.curve,
                style: (style ?? const TextStyle()).copyWith(
                  fontWeight: FontWeight.w600,
                  color:
                      selected
                          ? onAccentColor(context)
                          : textPrimaryColor(context),
                ),
                child: Text(label, textAlign: TextAlign.center),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
