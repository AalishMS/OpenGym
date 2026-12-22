import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/training_block.dart';
import '../../models/training_week.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/motion.dart';
import '../../theme/radii.dart';
import '../../theme/spacing.dart';
import '../motion/surface_fade.dart';
import 'plan_pager.dart';

/// A block's intended length. A migrated block with no stored length falls
/// back to its highest week number, the same rule
/// `TrainingBlockRepository.updateBlock` uses for the shortest it may become.
int trainingBlockLength(TrainingBlock block, List<TrainingWeek> weeks) =>
    block.plannedWeekCount ??
    weeks.fold<int>(1, (highest, w) => w.number > highest ? w.number : highest);

/// `4 weeks` for [trainingBlockLength].
String trainingBlockLengthLabel(TrainingBlock block, List<TrainingWeek> weeks) {
  final count = trainingBlockLength(block, weeks);
  return count == 1 ? '1 week' : '$count weeks';
}

/// The screen owns selection; only the week list scrolls between fixed controls.
class TrainingBlockStrip extends StatefulWidget {
  final List<TrainingBlock> blocks;
  final Map<String, List<TrainingWeek>> weeksByBlock;
  final String? selectedWeekId;
  final ValueChanged<String> onSelectWeek;
  final ValueChanged<String> onSelectBlock;
  final ValueChanged<String> onEditBlock;
  final VoidCallback onReorderBlocks;
  final VoidCallback onCreateBlock;
  final ValueChanged<String> onAddWeek;

  /// The block's week-by-week program, repeating it, and its review. Hidden
  /// when null.
  final ValueChanged<String>? onProgramBlock;
  final ValueChanged<String>? onRepeatBlock;
  final ValueChanged<String>? onReviewBlock;

  /// Holding a week tab asks to delete that week.
  final ValueChanged<String>? onDeleteWeek;

  /// The week this workout is training now, marked with a dot so it reads
  /// apart from a week that is only being browsed.
  final String? activeWeekId;
  final bool enabled;

  /// The block's final week is logged, so Add week is the next step. The plus
  /// always responds; this only decides whether it carries the accent.
  final bool canAddWeek;

  const TrainingBlockStrip({
    super.key,
    required this.blocks,
    required this.weeksByBlock,
    required this.selectedWeekId,
    required this.onSelectWeek,
    required this.onSelectBlock,
    required this.onEditBlock,
    required this.onReorderBlocks,
    required this.onCreateBlock,
    required this.onAddWeek,
    this.onProgramBlock,
    this.onRepeatBlock,
    this.onReviewBlock,
    this.onDeleteWeek,
    this.activeWeekId,
    this.enabled = true,
    this.canAddWeek = true,
  });

  @override
  State<TrainingBlockStrip> createState() => _TrainingBlockStripState();
}

class _TrainingBlockStripState extends State<TrainingBlockStrip>
    with SingleTickerProviderStateMixin {
  final _scroll = ScrollController();
  final _selected = GlobalKey();
  final _blockButton = GlobalKey();
  bool _menuOpen = false;
  bool _fadeStart = false;
  bool _fadeEnd = false;

  /// The row of tabs the underline travels in, and each tab's underlined
  /// box by week, to measure where the underline is and where it goes.
  final _track = GlobalKey();
  final Map<String, GlobalKey> _lineKeys = {};

  /// Carries the underline from the week left to the week chosen, from 0 to
  /// 1, on the spring the log slides to the week on.
  late final AnimationController _travel = AnimationController.unbounded(
    vsync: this,
  )..addStatusListener(_travelled);

  /// Where the travelling underline starts and ends, in the row's space.
  /// Set while it travels, when the tabs draw no underline of their own;
  /// [_to] is null for the frame before the chosen tab has been laid out.
  Rect? _from;
  Rect? _to;

  TrainingBlock? get _block => _blockOf(widget);

  static TrainingBlock? _blockOf(TrainingBlockStrip strip) =>
      strip.blocks
          .where(
            (block) =>
                strip.weeksByBlock[block.id]?.any(
                  (week) => week.id == strip.selectedWeekId,
                ) ??
                false,
          )
          .firstOrNull ??
      strip.blocks.firstOrNull;

  /// The tabs this strip shows. Compared by value, because the screen rebuilds
  /// its week maps on every provider reload.
  static List<String> _shownWeekIds(TrainingBlockStrip strip) => [
    for (final week
        in strip.weeksByBlock[_blockOf(strip)?.id] ?? <TrainingWeek>[])
      week.id,
  ];

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_updateFades);
    _reveal();
  }

  @override
  void didUpdateWidget(covariant TrainingBlockStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    final moved = oldWidget.selectedWeekId != widget.selectedWeekId;
    final sameRow = listEquals(_shownWeekIds(oldWidget), _shownWeekIds(widget));
    // Only a new selection or a changed row scrolls. A sync that rebuilds the
    // same weeks must not pull the row back while someone is scrolling it.
    if (moved || !sameRow) _reveal();
    // The underline travels only along the same row: another block's weeks
    // fade in as a new row with the chosen week already underlined.
    if (moved && sameRow) {
      _travelFrom(oldWidget.selectedWeekId);
    } else if (!sameRow) {
      _settle();
    }
  }

  /// The bottom edge of [weekId]'s underlined box, where its underline is
  /// drawn, in the row's space; null when it isn't laid out.
  Rect? _lineOf(String? weekId) {
    final track = _track.currentContext?.findRenderObject();
    final line = _lineKeys[weekId]?.currentContext?.findRenderObject();
    if (track is! RenderBox || line is! RenderBox) return null;
    if (!track.hasSize || !line.hasSize || !line.attached) return null;
    final origin = line.localToGlobal(Offset.zero, ancestor: track);
    return Rect.fromLTWH(
      origin.dx,
      origin.dy + line.size.height - _WeekTab.lineWidth,
      line.size.width,
      _WeekTab.lineWidth,
    );
  }

  /// Where the travelling underline is now.
  Rect? get _travelling {
    final from = _from;
    if (from == null) return null;
    return Rect.lerp(from, _to ?? from, _travel.value.clamp(0.0, 1.0));
  }

  /// Starts the underline from where it is (mid-travel, or under
  /// [weekId]) toward the tab now chosen, which is measured once it has been
  /// laid out. A change the reader can't see lands at rest.
  void _travelFrom(String? weekId) {
    final from = _travelling ?? _lineOf(weekId);
    if (from == null ||
        !TickerMode.valuesOf(context).enabled ||
        MediaQuery.disableAnimationsOf(context)) {
      _settle();
      return;
    }
    _travel.stop();
    _from = from;
    _to = null;
    final target = widget.selectedWeekId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _from != from || widget.selectedWeekId != target) {
        return;
      }
      final to = _lineOf(target);
      if (to == null) {
        setState(_settle);
        return;
      }
      _to = to;
      _travel.value = 0;
      _travel.animateWith(
        SpringSimulation(AppMotion.settle, 0, 1, 0, tolerance: PlanPager.rest),
      );
    });
  }

  void _travelled(AnimationStatus status) {
    if (status.isCompleted && mounted) setState(_settle);
  }

  /// Puts the underline back under the chosen tab.
  void _settle() {
    _travel.stop();
    _from = null;
    _to = null;
  }

  /// Fades only the edge that hides more weeks, so a short block reads as a
  /// complete row and a long one hints that it scrolls.
  void _updateFades() {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final start = position.pixels > position.minScrollExtent + 1;
    final end = position.pixels < position.maxScrollExtent - 1;
    if (start != _fadeStart || end != _fadeEnd) {
      setState(() {
        _fadeStart = start;
        _fadeEnd = end;
      });
    }
  }

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _updateFades();
      final selected = _selected.currentContext;
      if (selected != null) {
        Scrollable.ensureVisible(
          selected,
          alignment: .65,
          duration: AppMotion.of(context, AppMotion.standard),
          curve: AppMotion.curve,
        );
      }
    });
  }

  Future<void> _showBlocks(TrainingBlock block) async {
    if (_menuOpen || !widget.enabled) return;
    final navigator = Navigator.of(context);
    final overlay = navigator.overlay!.context.findRenderObject()! as RenderBox;
    final button =
        _blockButton.currentContext!.findRenderObject()! as RenderBox;
    final anchor =
        button.localToGlobal(Offset.zero, ancestor: overlay) & button.size;
    final media = MediaQuery.of(context);
    final maxHeight = anchor.top - media.padding.top - AppSpacing.lg;
    if (maxHeight < 48) return;
    setState(() => _menuOpen = true);
    final action = await navigator.push<VoidCallback>(
      _BlockMenuRoute(
        anchor: anchor,
        media: media,
        themes: InheritedTheme.capture(from: context, to: navigator.context),
        menu: _BlockMenu(
          blocks: widget.blocks,
          weeksByBlock: widget.weeksByBlock,
          currentId: block.id,
          onSelectBlock: widget.onSelectBlock,
          onCreateBlock: widget.onCreateBlock,
          onEditBlock: () => widget.onEditBlock(block.id),
          onReorderBlocks: widget.onReorderBlocks,
          onProgramBlock:
              widget.onProgramBlock == null
                  ? null
                  : () => widget.onProgramBlock!(block.id),
          onRepeatBlock:
              widget.onRepeatBlock == null
                  ? null
                  : () => widget.onRepeatBlock!(block.id),
          onReviewBlock:
              widget.onReviewBlock == null
                  ? null
                  : () => widget.onReviewBlock!(block.id),
        ),
      ),
    );
    if (!mounted) return;
    setState(() => _menuOpen = false);
    if (widget.enabled) action?.call();
  }

  @override
  void dispose() {
    _travel.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final height = math.max(
      56.0,
      MediaQuery.textScalerOf(context).scale(AppFontSize.labelLarge) + 28,
    );
    final block = _block;
    final weeks = widget.weeksByBlock[block?.id] ?? <TrainingWeek>[];
    final canPress = widget.enabled && block != null;
    final ready = canPress && widget.canAddWeek;
    // A Material, not a plain DecoratedBox: the tabs' ink needs a surface of
    // its own, or splashes paint behind the bar's opaque ground.
    return Material(
      color: backgroundColor(context),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: hairlineColor(context))),
        ),
        child: SizedBox(
          height: height,
          child: LayoutBuilder(
            builder:
                (context, constraints) => Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(left: AppSpacing.sm),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: math.min(168, constraints.maxWidth * .42),
                          ),
                          child: SurfaceFade(
                            identity: block?.id,
                            child: _BlockButton(
                              key: _blockButton,
                              name: block?.name ?? 'Blocks',
                              open: _menuOpen,
                              onPressed:
                                  widget.enabled && block != null
                                      ? () => _showBlocks(block)
                                      : null,
                            ),
                          ),
                        ),
                      ),
                    ),
                    // Without a ground of its own, the block needs a rule to
                    // part it from the weeks it holds.
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.xs,
                      ),
                      child: Center(
                        child: SizedBox(
                          width: 1,
                          height: 28,
                          child: ColoredBox(color: hairlineColor(context)),
                        ),
                      ),
                    ),
                    Expanded(
                      child: ShaderMask(
                        shaderCallback: (bounds) {
                          final ramp = (24 / bounds.width).clamp(0.0, 0.4);
                          return LinearGradient(
                            // dstIn reads alpha only — these are mask stops,
                            // not UI colours, so opaque/transparent is all
                            // that black and white mean here.
                            colors: const [
                              Colors.transparent,
                              Colors.black,
                              Colors.black,
                              Colors.transparent,
                            ],
                            stops: [
                              0,
                              _fadeStart ? ramp : 0,
                              _fadeEnd ? 1 - ramp : 1,
                              1,
                            ],
                          ).createShader(bounds);
                        },
                        blendMode: BlendMode.dstIn,
                        child: NotificationListener<ScrollMetricsNotification>(
                          onNotification: (_) {
                            _updateFades();
                            return false;
                          },
                          child: SingleChildScrollView(
                            controller: _scroll,
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.xs,
                            ),
                            // Another block's weeks are a new row, which
                            // fades in where the last one was.
                            child: SurfaceFade(
                              identity: block?.id,
                              child: Stack(
                                key: _track,
                                fit: StackFit.passthrough,
                                children: [
                                  Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      for (final week in weeks)
                                        _WeekTab(
                                          key:
                                              week.id == widget.selectedWeekId
                                                  ? _selected
                                                  : null,
                                          buttonKey: ValueKey(
                                            'training-week-${week.id}',
                                          ),
                                          number: week.number,
                                          lineKey: _lineKeys.putIfAbsent(
                                            week.id,
                                            GlobalKey.new,
                                          ),
                                          selected:
                                              week.id == widget.selectedWeekId,
                                          underlined:
                                              week.id ==
                                                  widget.selectedWeekId &&
                                              _from == null,
                                          active:
                                              week.id == widget.activeWeekId,
                                          onPressed:
                                              widget.enabled
                                                  ? () => widget.onSelectWeek(
                                                    week.id,
                                                  )
                                                  : null,
                                          onLongPress:
                                              widget.enabled &&
                                                      widget.onDeleteWeek !=
                                                          null
                                                  ? () => widget.onDeleteWeek!(
                                                    week.id,
                                                  )
                                                  : null,
                                        ),
                                    ],
                                  ),
                                  if (_from != null)
                                    Positioned.fill(
                                      child: IgnorePointer(
                                        child: CustomPaint(
                                          painter: _TravellingLine(
                                            at: () => _travelling,
                                            color: accentColor(context),
                                            repaint: _travel,
                                          ),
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
                    Padding(
                      padding: const EdgeInsets.only(right: AppSpacing.xs),
                      child: Center(
                        child: IconButton(
                          tooltip: 'Add week',
                          // Before the block's last week is logged the screen
                          // explains how weeks unlock, so a tap never does
                          // nothing.
                          onPressed:
                              canPress
                                  ? () => widget.onAddWeek(block.id)
                                  : null,
                          // Once the block's last week is done, the plus is
                          // the next step, so it gains a ground to say so.
                          style: IconButton.styleFrom(
                            fixedSize: const Size.square(40),
                            minimumSize: const Size.square(40),
                            shape: const RoundedRectangleBorder(
                              borderRadius: AppRadius.control,
                            ),
                            backgroundColor:
                                ready ? accentFillColor(context) : null,
                            foregroundColor:
                                ready ? onAccentColor(context) : null,
                          ),
                          icon: const Icon(LucideIcons.plus, size: 20),
                        ),
                      ),
                    ),
                  ],
                ),
          ),
        ),
      ),
    );
  }
}

/// The selected block's name as ink on the page, like the week tabs beside it:
/// the accent icon and chevron say tappable, and a wash appears only while
/// pressed or while the block menu above it is open.
class _BlockButton extends StatelessWidget {
  final String name;
  final bool open;
  final VoidCallback? onPressed;

  const _BlockButton({
    super.key,
    required this.name,
    required this.open,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final accent = accentColor(context);
    final textSecondary = textSecondaryColor(context);
    return Semantics(
      button: true,
      expanded: open,
      hint: 'Opens the block menu',
      child: Tooltip(
        message: name,
        child: Material(
          color: open ? accentMutedColor(context) : Colors.transparent,
          shape: const RoundedRectangleBorder(borderRadius: AppRadius.control),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            splashColor: accent.withAlpha(36),
            highlightColor: accent.withAlpha(18),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.xs,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      LucideIcons.layers,
                      size: 16,
                      color: enabled ? accent : textSecondary,
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Flexible(
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                          color:
                              enabled
                                  ? textPrimaryColor(context)
                                  : textSecondary,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    // Points the way the menu opens, then flips to close it.
                    AnimatedRotation(
                      turns: open ? 0.5 : 0,
                      duration: AppMotion.of(context, AppMotion.quick),
                      curve: AppMotion.curve,
                      child: Icon(
                        LucideIcons.chevronUp,
                        size: 14,
                        color: textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A week label underlined like the plan tabs above the workout, so the two
/// strips that frame the log speak the same language. The week being trained
/// now carries a small leading dot, whether or not it is selected.
class _WeekTab extends StatelessWidget {
  /// How thick the selected week's underline is.
  static const double lineWidth = 2;

  final Key buttonKey;

  /// The underlined box, which the strip measures to carry the underline
  /// from one tab to another.
  final Key lineKey;
  final int number;
  final bool selected;

  /// Whether this tab draws its underline: the selected tab's, except while
  /// the strip carries the underline to it.
  final bool underlined;
  final bool active;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;

  const _WeekTab({
    super.key,
    required this.buttonKey,
    required this.lineKey,
    required this.number,
    required this.selected,
    required this.underlined,
    required this.active,
    required this.onPressed,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final accent = accentColor(context);
    final text = 'Week $number';
    TextStyle style(FontWeight weight, Color color) => AppTypography.figures(
      fontSize: AppFontSize.labelLarge,
      fontWeight: weight,
      color: color,
    );
    // Every tab is as wide as its label in bold, so choosing a week never
    // pushes the tabs after it along the row.
    final bold = TextPainter(
      text: TextSpan(text: text, style: style(FontWeight.w700, accent)),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = bold.width.ceilToDouble();
    bold.dispose();
    final label = SizedBox(
      width: width,
      child: Text(
        text,
        maxLines: 1,
        softWrap: false,
        textAlign: TextAlign.center,
        style:
            selected
                ? style(FontWeight.w700, accent)
                : style(FontWeight.w500, textSecondaryColor(context)),
      ),
    );
    return Semantics(
      button: true,
      enabled: onPressed != null,
      selected: selected,
      value: active ? 'Current week' : null,
      onLongPressHint: onLongPress == null ? null : 'Week actions',
      child: InkWell(
        key: buttonKey,
        onTap: onPressed,
        onLongPress: onLongPress,
        borderRadius: AppRadius.control,
        splashColor: accent.withAlpha(36),
        highlightColor: accent.withAlpha(18),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            child: Center(
              child: Container(
                key: lineKey,
                // Top padding matches the underline's depth, so the label
                // shares a centre line with the block button beside it.
                padding: const EdgeInsets.only(top: 8, bottom: 6),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(
                      color: underlined ? accent : Colors.transparent,
                      width: lineWidth,
                    ),
                  ),
                ),
                child:
                    active
                        ? Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            DecoratedBox(
                              key: const ValueKey('active-week-dot'),
                              decoration: BoxDecoration(
                                color: accent,
                                shape: BoxShape.circle,
                              ),
                              child: const SizedBox.square(dimension: 6),
                            ),
                            const SizedBox(
                              width: AppSpacing.xs + AppSpacing.xxs,
                            ),
                            label,
                          ],
                        )
                        : label,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Anchors the block menu above its button. A route rather than an overlay
/// entry, so Back and an outside tap close it like any other menu.
class _BlockMenuRoute extends PopupRoute<VoidCallback> {
  final Rect anchor;
  final MediaQueryData media;
  final CapturedThemes themes;
  final Widget menu;

  _BlockMenuRoute({
    required this.anchor,
    required this.media,
    required this.themes,
    required this.menu,
  });

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'Close block menu';

  // Like a dialog: one duration, and the leaving menu gives way at once on
  // the exit curve, so it reads shorter than its arrival.
  @override
  Duration get transitionDuration =>
      media.disableAnimations ? Duration.zero : AppMotion.standard;

  CurvedAnimation? _curved;
  Animation<double>? _scale;

  @override
  void dispose() {
    _curved?.dispose();
    super.dispose();
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => MediaQuery(
    data: media,
    child: themes.wrap(
      CustomSingleChildLayout(
        delegate: _BlockMenuLayout(anchor: anchor, padding: media.padding),
        child: menu,
      ),
    ),
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    // Made once: this runs on every frame of the transition.
    final curved =
        _curved ??= CurvedAnimation(
          parent: animation,
          curve: AppMotion.curve,
          reverseCurve: AppMotion.exit,
        );
    return FadeTransition(
      opacity: curved,
      child: ScaleTransition(
        // Grows out of the block button, which sits under its start edge.
        alignment: AlignmentDirectional.bottomStart.resolve(
          Directionality.of(context),
        ),
        // As a dialog does, it settles to full size arriving and holds it
        // leaving, so the departure is a plain fade.
        scale: _scale ??= _ArrivalScale(curved),
        child: child,
      ),
    );
  }
}

/// [AppMotion.scale] to full size while [parent] runs forward, and full size
/// while it runs in reverse.
class _ArrivalScale extends Animation<double>
    with AnimationWithParentMixin<double> {
  @override
  final Animation<double> parent;

  _ArrivalScale(this.parent);

  @override
  double get value =>
      parent.status == AnimationStatus.reverse
          ? 1
          : AppMotion.scale + (1 - AppMotion.scale) * parent.value;
}

class _BlockMenuLayout extends SingleChildLayoutDelegate {
  static const double _gap = AppSpacing.sm;
  final Rect anchor;
  final EdgeInsets padding;

  const _BlockMenuLayout({required this.anchor, required this.padding});

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final width = math.min(292.0, constraints.maxWidth - AppSpacing.lg);
    return BoxConstraints(
      minWidth: width,
      maxWidth: width,
      maxHeight: math.max(0, anchor.top - _gap - padding.top - AppSpacing.sm),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final left =
        anchor.left
            .clamp(
              AppSpacing.sm,
              math.max(
                AppSpacing.sm,
                size.width - childSize.width - AppSpacing.sm,
              ),
            )
            .toDouble();
    return Offset(left, anchor.top - _gap - childSize.height);
  }

  @override
  bool shouldRelayout(_BlockMenuLayout oldDelegate) =>
      anchor != oldDelegate.anchor || padding != oldDelegate.padding;
}

/// Blocks to pick from, then the commands under a rule — the same shape as the
/// split switcher on Home, so both "which workspace am I in" menus match.
class _BlockMenu extends StatefulWidget {
  final List<TrainingBlock> blocks;
  final Map<String, List<TrainingWeek>> weeksByBlock;
  final String currentId;
  final ValueChanged<String> onSelectBlock;
  final VoidCallback onCreateBlock;
  final VoidCallback onEditBlock;
  final VoidCallback onReorderBlocks;
  final VoidCallback? onProgramBlock;
  final VoidCallback? onRepeatBlock;
  final VoidCallback? onReviewBlock;

  const _BlockMenu({
    required this.blocks,
    required this.weeksByBlock,
    required this.currentId,
    required this.onSelectBlock,
    required this.onCreateBlock,
    required this.onEditBlock,
    required this.onReorderBlocks,
    this.onProgramBlock,
    this.onRepeatBlock,
    this.onReviewBlock,
  });

  @override
  State<_BlockMenu> createState() => _BlockMenuState();
}

class _BlockMenuState extends State<_BlockMenu> {
  final _current = GlobalKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final current = _current.currentContext;
      if (mounted && current != null) {
        Scrollable.ensureVisible(current, alignment: .5);
      }
    });
  }

  void _close(VoidCallback? action) => Navigator.pop(context, action);

  @override
  Widget build(BuildContext context) {
    final border = hairlineColor(context);
    final textSecondary = textSecondaryColor(context);
    final scaler = MediaQuery.textScalerOf(context);
    final count = widget.blocks.length;
    final header = Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.sm,
        AppSpacing.xs,
        AppSpacing.sm,
        AppSpacing.xs,
      ),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Text(
              'Training blocks',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(
                context,
              ).textTheme.labelMedium?.copyWith(color: textSecondary),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            flex: 2,
            child: Text(
              count == 1 ? '1 block' : '$count blocks',
              textAlign: TextAlign.end,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(
                context,
              ).textTheme.labelMedium?.copyWith(color: textSecondary),
            ),
          ),
        ],
      ),
    );
    final rows = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final block in widget.blocks)
          _BlockMenuRow(
            key: block.id == widget.currentId ? _current : null,
            name: block.name,
            caption: trainingBlockLengthLabel(
              block,
              widget.weeksByBlock[block.id] ?? const [],
            ),
            selected: block.id == widget.currentId,
            onTap:
                () => _close(
                  block.id == widget.currentId
                      ? null
                      : () => widget.onSelectBlock(block.id),
                ),
          ),
      ],
    );
    final actions = [
      Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
        child: Divider(height: 1, thickness: 1, color: border),
      ),
      _BlockMenuAction(
        icon: LucideIcons.plus,
        label: 'Create block',
        onTap: () => _close(widget.onCreateBlock),
      ),
      _BlockMenuAction(
        icon: LucideIcons.pencilLine,
        label: 'Edit block',
        onTap: () => _close(widget.onEditBlock),
      ),
      if (widget.onProgramBlock != null)
        _BlockMenuAction(
          icon: LucideIcons.calendarRange,
          label: 'Program weeks',
          onTap: () => _close(widget.onProgramBlock!),
        ),
      if (widget.onReviewBlock != null)
        _BlockMenuAction(
          icon: LucideIcons.chartColumn,
          label: 'Review block',
          onTap: () => _close(widget.onReviewBlock!),
        ),
      if (widget.onRepeatBlock != null)
        _BlockMenuAction(
          icon: LucideIcons.copy,
          label: 'Repeat block',
          onTap: () => _close(widget.onRepeatBlock!),
        ),
      _BlockMenuAction(
        icon: LucideIcons.arrowUpDown,
        label: 'Reorder blocks',
        caption: count < 2 ? 'Needs 2 blocks' : null,
        onTap: count < 2 ? null : () => _close(widget.onReorderBlocks),
      ),
    ];

    return Material(
      color: surfaceColor(context),
      elevation: 8,
      shadowColor: Theme.of(context).colorScheme.shadow.withAlpha(90),
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.card,
        side:
            Theme.of(context).brightness == Brightness.dark
                ? BorderSide(color: border)
                : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // The commands stay pinned below a scrolling block list while at
          // least one block row still fits; past that, everything scrolls.
          // Heights assume a generous 1.6 line height so the estimate errs
          // towards scrolling rather than overflowing.
          double line(double size) => scaler.scale(size) * 1.6;
          final row = math.max(48.0, line(14) + line(12) + AppSpacing.lg);
          final action = math.max(48.0, line(14));
          final pinned =
              AppSpacing.sm * 2 +
              line(12) +
              AppSpacing.sm +
              AppSpacing.sm * 2 +
              1 +
              action * 3 +
              row;
          final content =
              constraints.maxHeight >= pinned
                  ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      header,
                      Flexible(child: SingleChildScrollView(child: rows)),
                      ...actions,
                    ],
                  )
                  : SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [header, rows, ...actions],
                    ),
                  );
          return Padding(
            padding: const EdgeInsets.all(AppSpacing.sm),
            child: content,
          );
        },
      ),
    );
  }
}

class _BlockMenuRow extends StatelessWidget {
  final String name;
  final String caption;
  final bool selected;
  final VoidCallback onTap;

  const _BlockMenuRow({
    super.key,
    required this.name,
    required this.caption,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final accent = accentColor(context);
    final textSecondary = textSecondaryColor(context);
    return Semantics(
      button: true,
      selected: selected,
      // The check and the weight mark the current block; a wash behind the
      // row would only add a coloured slab to the menu.
      child: Ink(
        decoration: const BoxDecoration(borderRadius: AppRadius.control),
        child: InkWell(
          onTap: onTap,
          borderRadius: AppRadius.control,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.sm,
              ),
              // Radio-style leading mark: the blocks read as "pick one of
              // these", unlike the icon-led commands under the rule.
              child: Row(
                children: [
                  Icon(
                    selected ? LucideIcons.circleCheck : LucideIcons.circle,
                    size: 18,
                    color: selected ? accent : textSecondary,
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(
                            context,
                          ).textTheme.bodyMedium?.copyWith(
                            fontWeight:
                                selected ? FontWeight.w700 : FontWeight.w500,
                            color: textPrimaryColor(context),
                          ),
                        ),
                        Text(
                          caption,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.figures(
                            fontSize: AppFontSize.bodySmall,
                            color: textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A command row under the block list: accent icon plus a one-line label.
class _BlockMenuAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final String? caption;
  final VoidCallback? onTap;

  const _BlockMenuAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.caption,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final textSecondary = textSecondaryColor(context);
    return InkWell(
      onTap: onTap,
      borderRadius: AppRadius.control,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
          child: Row(
            children: [
              Icon(
                icon,
                size: 18,
                color: enabled ? accentColor(context) : textSecondary,
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                    color: enabled ? textPrimaryColor(context) : textSecondary,
                  ),
                ),
              ),
              if (caption != null)
                Text(
                  caption!,
                  style: Theme.of(
                    context,
                  ).textTheme.labelSmall?.copyWith(color: textSecondary),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The selected week's underline on its way from the week left to the week
/// chosen, painted over the row so the tabs never relay out for it.
class _TravellingLine extends CustomPainter {
  final Rect? Function() at;
  final Color color;

  _TravellingLine({required this.at, required this.color, super.repaint});

  @override
  void paint(Canvas canvas, Size size) {
    final rect = at();
    if (rect != null) canvas.drawRect(rect, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_TravellingLine oldDelegate) => oldDelegate.color != color;
}
