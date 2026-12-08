import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/app_typography.dart';
import '../theme/motion.dart';
import '../theme/radii.dart';
import '../theme/spacing.dart';

/// The app's one segmented control: a single choice among a short, fixed set
/// of equal-width options, such as Settings' theme and weight unit, Stats'
/// time range and block measure, and the preset browser's goal.
///
/// A filled track on the control fill holds one neutral thumb under the chosen
/// option. [SegmentedButton] can only square off the shared edges of its
/// segments, so a chosen middle segment comes out as a hard-edged slab in a
/// rounded group; here the thumb keeps its own corners, concentric with the
/// track's, and slides between options instead of jumping.
///
/// The thumb is never the accent: a selected segment is a setting, not a
/// primary action, and three accent thumbs made Settings the loudest screen in
/// the app. It is raised out of the track the way a card is raised out of the
/// page ([segmentThumbGroundColor]), and the chosen label is primary ink and
/// semibold while the others are secondary ink, so the choice never rests on
/// colour alone.
class SegmentTrack<T> extends StatelessWidget {
  /// Track height; the whole height of a segment is its tap target.
  static const double height = 48;

  /// The gap between the track's edge and the thumb.
  static const double inset = AppSpacing.xs;

  /// Wide layouts keep the segments a comfortable size rather than stretching
  /// each one across a third of the page.
  static const double maxWidth = 480;

  final List<T> values;
  final T selected;
  final String Function(T) labelFor;

  /// The spoken label, when [labelFor] is an abbreviation such as `4W`.
  final String Function(T)? semanticLabelFor;
  final ValueChanged<T> onSelected;

  /// When given, each segment is keyed `'$keyPrefix-$value'`.
  final String? keyPrefix;

  const SegmentTrack({
    super.key,
    required this.values,
    required this.selected,
    required this.labelFor,
    required this.onSelected,
    this.semanticLabelFor,
    this.keyPrefix,
  });

  @override
  Widget build(BuildContext context) {
    final index = values.indexOf(selected);
    final count = values.length;
    final duration = AppMotion.of(context, AppMotion.standard);
    final style =
        Theme.of(context).textTheme.labelLarge ??
        const TextStyle(fontSize: AppFontSize.labelLarge);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: height, maxWidth: maxWidth),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: controlFillColor(context),
          // Concentric with the thumb: its radius plus the inset.
          borderRadius: AppRadius.button,
        ),
        child: Stack(
          children: [
            if (index >= 0)
              Positioned.fill(
                child: AnimatedAlign(
                  duration: duration,
                  // Already on screen, travelling to another place on it.
                  curve: AppMotion.move,
                  alignment: Alignment(
                    count == 1 ? 0 : -1 + 2 * index / (count - 1),
                    0,
                  ),
                  child: FractionallySizedBox(
                    widthFactor: 1 / count,
                    heightFactor: 1,
                    child: Padding(
                      padding: const EdgeInsets.all(inset),
                      child: DecoratedBox(
                        key: const ValueKey('segment-thumb'),
                        decoration: BoxDecoration(
                          color: segmentThumbGroundColor(context),
                          borderRadius: AppRadius.control,
                          // Light mode lifts it like a card on the page; in
                          // dark mode the lighter fill does that job alone.
                          boxShadow: isDark ? null : raisedShadow(context),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            // The segments' ink needs a ground of its own above the track and
            // the thumb: on the nearest Material further up, both opaque fills
            // would paint over the ripple, hover and focus highlight.
            Material(
              type: MaterialType.transparency,
              // Large text grows the track instead of clipping its labels.
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < count; i++)
                      Expanded(
                        child: _Segment(
                          key:
                              keyPrefix == null
                                  ? null
                                  : ValueKey('$keyPrefix-${values[i]}'),
                          label: labelFor(values[i]),
                          semanticLabel: (semanticLabelFor ?? labelFor)(
                            values[i],
                          ),
                          selected: i == index,
                          style: style,
                          duration: duration,
                          onTap: () {
                            if (i != index) onSelected(values[i]);
                          },
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Segment extends StatelessWidget {
  final String label;
  final String semanticLabel;
  final bool selected;
  final TextStyle style;
  final Duration duration;
  final VoidCallback onTap;

  const _Segment({
    super.key,
    required this.label,
    required this.semanticLabel,
    required this.selected,
    required this.style,
    required this.duration,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final ink =
        selected ? textPrimaryColor(context) : textSecondaryColor(context);
    final action = selected ? null : onTap;
    return Semantics(
      button: true,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      label: semanticLabel,
      // Excluding the InkWell's own node drops its tap action too, so the
      // segment offers it here.
      onTap: action,
      excludeSemantics: true,
      child: InkWell(
        onTap: action,
        borderRadius: AppRadius.button,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: SegmentTrack.height),
          child: Padding(
            // Narrow sides leave a long label room in a quarter of a phone's
            // width: Stats' "Workouts" in a 360dp-wide track.
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.xs,
              vertical: AppSpacing.sm,
            ),
            child: Center(
              child: AnimatedDefaultTextStyle(
                duration: duration,
                curve: AppMotion.curve,
                style: style.copyWith(
                  color: ink,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
