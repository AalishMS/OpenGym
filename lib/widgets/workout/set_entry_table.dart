import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../providers/settings_provider.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/motion.dart';
import '../../theme/radii.dart';
import '../../theme/semantic_colors.dart';
import '../../theme/spacing.dart';
import '../../utils/weight_units.dart';
import '../motion/collapsible.dart';
import '../motion/press_give.dart';
import '../readable_table_viewport.dart';
import 'set_done_toggle.dart';

/// A display snapshot. Editing it never mutates a session or a plan implicitly.
///
/// [weight] is kilograms, as stored. The table shows it in the chosen unit and
/// hands kilograms back through `onChanged`. [previous] is already formatted,
/// so callers build it with `formatEntryWeight` in the same unit.
class SetEntry {
  /// Null when the set has no weight yet, which the table shows as a dash so
  /// it is not read as 0 kg.
  final double? weight;
  final int reps;
  final String? previous;
  final String? annotation;
  final int? rpe;

  /// The entered values are heavier than anything logged for this exercise
  /// before, so the live log marks the set as a record while you lift.
  final bool record;

  /// The entered values go past the set shown in Previous.
  final bool beatsPrevious;

  /// The row is prefilled and not performed yet: it shows its number until
  /// the lifter marks it done. Its values read as a done row's do.
  final bool pending;

  /// The row is the workout's next set to do.
  final bool next;

  const SetEntry({
    required this.weight,
    required this.reps,
    this.previous,
    this.annotation,
    this.rpe,
    this.record = false,
    this.beatsPrevious = false,
    this.pending = false,
    this.next = false,
  });

  bool get isPrMarker {
    if (record) return true;
    final note = annotation?.trim().toLowerCase().replaceAll(
      RegExp(r'[.!]+$'),
      '',
    );
    return note == 'pr' || note == 'new pr' || note == 'pr attempt';
  }
}

/// A figure at set-table precision, with no unit conversion. Weights that
/// came from storage go through `formatEntryWeight` instead.
String entryWeight(double weight) => formatEntryValue(weight);

/// What a weight cell shows for a set with no weight yet.
const String _kNoWeight = '–';

String _shownWeight(SetEntry entry, String unit) => switch (entry.weight) {
  null => _kNoWeight,
  final weight => formatEntryWeight(weight, unit),
};

enum _SetField { weight, reps, rpe }

/// Marks the value fields so a tap on one re-targets the open keypad instead of
/// dismissing it.
const Object _kValueField = Object();

Widget _valueFieldTarget(Widget child) => MetaData(
  metaData: _kValueField,
  behavior: HitTestBehavior.translucent,
  child: child,
);

const double _kSetNumberWidth = 32;
const double _kColumnGap = 8;
const int _kPreviousFlex = 6;
const int _kWeightFlex = 5;
const int _kRepsFlex = 4;
const int _kRpeFlex = 4;

double _numberWidth(BuildContext context, bool numberIsAction) => [
  numberIsAction ? 48.0 : _kSetNumberWidth,
  readableTextWidth(context, 'Set', Theme.of(context).textTheme.titleSmall!),
  readableTextWidth(context, '999', Theme.of(context).textTheme.titleMedium!),
  readableTextWidth(
        context,
        'PR',
        Theme.of(
          context,
        ).textTheme.labelSmall!.copyWith(fontWeight: FontWeight.w700),
      ) +
      8,
].reduce(math.max);

double _detailsWidth(BuildContext context) => math.max(
  48,
  readableTextWidth(context, '@10', Theme.of(context).textTheme.labelLarge!) +
      16,
);

double _minimumTableWidth(
  BuildContext context,
  List<SetEntry> sets, {
  required String weightUnit,
  required bool showHistoryColumns,
  required bool showPrevious,
  required bool showRpe,
  required bool numberIsAction,
  required bool trailing,
}) {
  final valueStyle = Theme.of(context).textTheme.titleLarge!.copyWith(
    fontSize: AppFontSize.headlineMedium,
    fontWeight: FontWeight.bold,
    fontFeatures: const [FontFeature.tabularFigures()],
  );
  double widest(Iterable<String> values, TextStyle style) => values.fold(
    48,
    (width, value) =>
        math.max(width, readableTextWidth(context, value, style) + 16),
  );
  final weight = widest([
    '999.99',
    ...sets.map((set) => _shownWeight(set, weightUnit)),
  ], valueStyle);
  final reps = widest(['999', ...sets.map((set) => '${set.reps}')], valueStyle);
  final previous = widest(
    ['Previous', ...sets.map((set) => set.previous ?? '—')],
    Theme.of(context).textTheme.bodyMedium!.copyWith(
      fontSize: AppFontSize.bodyLarge,
      fontFeatures: const [FontFeature.tabularFigures()],
    ),
  );
  final rpe = widest(
    ['@10', 'RPE'],
    Theme.of(
      context,
    ).textTheme.labelLarge!.copyWith(fontSize: AppFontSize.headlineMedium),
  );
  final unit = [
    weight / _kWeightFlex,
    reps / (showRpe ? _kRepsFlex : _kWeightFlex),
    if (showRpe) rpe / _kRpeFlex,
    if (showHistoryColumns && showPrevious) previous / _kPreviousFlex,
  ].reduce(math.max);
  final flex =
      _kWeightFlex +
      (showRpe ? _kRepsFlex + _kRpeFlex : _kWeightFlex) +
      (showHistoryColumns && showPrevious ? _kPreviousFlex : 0);
  return unit * flex +
      (showHistoryColumns
          ? _numberWidth(context, numberIsAction) + _kColumnGap
          : 0) +
      (showHistoryColumns && showPrevious ? _kColumnGap : 0) +
      _kColumnGap * (showRpe ? 2 : 1) +
      (trailing ? _detailsWidth(context) : 0);
}

double _rpeColumnWidth(
  BuildContext context,
  double width, {
  bool showHistoryColumns = true,
  bool showPrevious = true,
  bool numberIsAction = false,
  bool trailing = false,
}) {
  final historyWidth =
      showHistoryColumns
          ? _numberWidth(context, numberIsAction) +
              _kColumnGap +
              (showPrevious ? _kColumnGap : 0)
          : 0;
  final flexibleWidth =
      width -
      historyWidth -
      2 * _kColumnGap -
      (trailing ? _detailsWidth(context) : 0);
  final flex =
      _kWeightFlex +
      _kRepsFlex +
      _kRpeFlex +
      (showHistoryColumns && showPrevious ? _kPreviousFlex : 0);
  final rpeWidth = flexibleWidth * _kRpeFlex / flex;
  return rpeWidth < 48 ? 48 : rpeWidth;
}

/// An exercise heading whose action is centered over the log's last column,
/// RPE.
class SetEntryHeading extends StatelessWidget {
  final Widget title;
  final Widget action;

  /// The rows' set numbers mark sets done, which makes that column a full
  /// tap target and the others a little narrower.
  final bool tick;

  const SetEntryHeading({
    super.key,
    required this.title,
    required this.action,
    this.tick = false,
  });

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = _rpeColumnWidth(
        context,
        constraints.maxWidth,
        numberIsAction: tick,
      );
      return Row(
        children: [
          Expanded(child: title),
          ConstrainedBox(
            constraints: BoxConstraints(minWidth: width, minHeight: 48),
            child: Center(child: action),
          ),
        ],
      );
    },
  );
}

/// Shared by prescribed sets, live sets, and the set detail dialogs.
class SetEntryTable extends StatefulWidget {
  static final ValueNotifier<double> _keyboardHeight = ValueNotifier(0);

  /// Space needed at the end of a workout list to reveal its last set.
  static ValueListenable<double> get keyboardHeight => _keyboardHeight;

  /// Closes the keypad if one is open, finishing its entry as a tap elsewhere
  /// would. An exercise picked up to be moved does this.
  static void closeKeypad() => _SetEntryTableState._activeKeyboard?._close();

  /// Whether a table's keypad is open.
  static bool get keypadOpen => _SetEntryTableState._activeKeyboard != null;

  /// Opens the keypad on set [index]'s weight in the table under [host].
  static void editWeight(BuildContext host, int index) {
    _SetEntryTableState? table;
    void find(Element element) {
      if (table != null) return;
      if (element case StatefulElement(:final _SetEntryTableState state)) {
        table = state;
      } else {
        element.visitChildElements(find);
      }
    }

    host.visitChildElements(find);
    final found = table;
    if (found == null || index >= found.sets.length) return;
    found._open(found.context, index, _SetField.weight);
  }

  final List<SetEntry> sets;
  final bool isTimed;

  /// The lifter changed a set's weight or reps. The weight is null while its
  /// cell is empty; a typed 0 is 0.
  final void Function(int index, double? weight, int reps) onChanged;
  final void Function(int index, int? rpe)? onRpeChanged;
  final ValueChanged<int>? onDetails;
  final ValueChanged<int>? onDelete;
  final VoidCallback? onEntryFinished;
  final bool showHistoryColumns;
  final bool showPrevious;
  final bool continuousLog;

  /// Plan editors have no horizontal plan-swipe gesture and can scroll wide
  /// tables to preserve readable values at large accessibility text sizes.
  final bool scrollWideTable;

  /// The host list adds [keyboardHeight] below its content, so the table does
  /// not pad itself. Without it the padding sits inside the table's card.
  final bool hostReservesSpace;

  /// `kg` or `lbs` for display and entry. Null follows `SettingsProvider`,
  /// or kilograms when none is in scope. Values in and out stay kilograms.
  final String? weightUnit;

  /// Shows which plates load the given stored kilograms, completing when
  /// that view is closed. When given, the keypad's bottom-right key is
  /// *Plates* instead of the hide key: the table puts the keypad away, shows
  /// the plates for the set in edit, and brings the keypad back on the same
  /// cell afterwards.
  final Future<void> Function(double kilograms)? onShowPlates;

  /// Makes each row's set number the control that toggles it between
  /// performed and pending. Null leaves the number plain (a plan, or a
  /// logged workout).
  final void Function(int index, bool done)? onToggleDone;

  /// A row whose weight, reps or RPE the lifter changed, once the keypad
  /// leaves it for another set or closes: in a workout under way, entering a
  /// set's figures is doing it. Rows the keys only pass through, and a row
  /// filled by *Copy to set N*, are not reported. Null in a plan or a log.
  final ValueChanged<int>? onEntered;

  /// The weight column's heading in place of the unit, for assisted or
  /// added-load exercises (`Assist kg`, `+kg`).
  final String? weightLabel;

  /// The exercise's own progression step in kilograms, which leads the
  /// keypad's steps for weight. Null keeps the unit's own.
  final double? stepKg;

  /// The lifter rated this exercise last time, so the keypad's *Next* stops
  /// at RPE on its way to the next set. A set rated in this table says the
  /// same; for anyone else it would be one more tap on every set.
  final bool ratesSets;

  const SetEntryTable({
    super.key,
    required this.sets,
    this.isTimed = false,
    required this.onChanged,
    this.onRpeChanged,
    this.onDetails,
    this.onDelete,
    this.onEntryFinished,
    this.showHistoryColumns = true,
    this.showPrevious = true,
    this.continuousLog = false,
    this.scrollWideTable = false,
    this.hostReservesSpace = false,
    this.weightUnit,
    this.onShowPlates,
    this.onToggleDone,
    this.onEntered,
    this.weightLabel,
    this.stepKg,
    this.ratesSets = false,
  });

  @override
  State<SetEntryTable> createState() => _SetEntryTableState();
}

/// Keeps the sheet and its back entry alive while another table takes over.
class _SetKeypadSession {
  _SetEntryTableState owner;
  int index;
  _SetField field;
  late final OverlayEntry overlay;
  late final OverlayEntry dismissOverlay;
  late final LocalHistoryEntry history;

  /// Set once the keypad is dismissed: the sheet slides back down, ignoring
  /// input, and its overlay is removed when the slide ends.
  bool closing = false;

  /// Where the sheet is heading, as a fraction of its height below its resting
  /// place: 1 is off screen, 0 is open.
  final ValueNotifier<double> slide = ValueNotifier(1);

  /// The overlay is gone, so nothing may rebuild it.
  bool removed = false;

  /// The latest [slideTo] wins, so a close cannot be undone by an open that
  /// was still waiting for its frames.
  int _slideRequest = 0;

  _SetKeypadSession(this.owner, this.index, this.field);

  /// Opening or closing the keypad rebuilds the table and the list around it,
  /// which can take longer than the slide itself on a slower phone. A slide
  /// started in that frame would count it and arrive finished, so the sheet
  /// would jump. Starting it once the next two frames are drawn lets every
  /// step of the slide reach the screen.
  void slideTo(double target, {VoidCallback? onSettled}) {
    final request = ++_slideRequest;
    var frames = 2;
    void wait() => SchedulerBinding.instance.addPostFrameCallback((_) {
      if (removed || request != _slideRequest) return;
      if (--frames > 0) {
        SchedulerBinding.instance.scheduleFrame();
        wait();
        return;
      }
      if (slide.value == target) {
        onSettled?.call();
        return;
      }
      slide.value = target;
    });
    wait();
  }

  void remove() {
    if (removed) return;
    removed = true;
    overlay
      ..remove()
      ..dispose();
    // The sheet may still be listening until the overlay unmounts.
    SchedulerBinding.instance.addPostFrameCallback((_) => slide.dispose());
  }
}

class _SetEntryTableState extends State<SetEntryTable> {
  static _SetEntryTableState? _activeKeyboard;
  final _keyboardKey = GlobalKey<_SetKeyboardState>();
  _SetKeypadSession? _keypad;

  /// A dismissed sheet still sliding out. It holds [_keyboardKey], so it is
  /// removed outright before this table opens a sheet again.
  _SetKeypadSession? _exiting;
  OverlayEntry? get _overlay => _keypad?.overlay;
  Offset? _tapStart;
  int? _tapPointer;
  bool _changed = false;

  /// The row whose weight, reps or RPE the lifter has changed since the keys
  /// came to it, reported to [SetEntryTable.onEntered] once they leave it.
  int? _editedRow;
  bool _disposing = false;
  String _weightUnit = kWeightUnitKg;
  final Map<int, GlobalKey> _rowKeys = {};

  /// Rows that carried a live record mark when the table was last laid out.
  /// A mark pops in only when it is earned with the table on screen; one the
  /// table is built with (opening the workout, a card scrolled back into
  /// view) is simply there. Null until the first layout.
  Set<int>? _markedRecords;

  /// The set this table's menu has just asked its host to delete. The host's
  /// next build answers it, or the request lapses after that frame.
  int? _deleting;

  /// A set the host has just deleted at this table's request, folding away
  /// where it was so the rows below rise into its place instead of jumping.
  _RemovedSet? _removed;
  List<SetEntry> get sets => widget.sets;
  void Function(int, double?, int) get onChanged => widget.onChanged;
  void Function(int, int?)? get onRpeChanged => widget.onRpeChanged;
  ValueChanged<int>? get onDetails => widget.onDetails;
  ValueChanged<int>? get onDelete => widget.onDelete;
  bool get continuousLog => widget.continuousLog;
  bool get _hostReserves => widget.continuousLog || widget.hostReservesSpace;
  bool get showHistoryColumns => widget.showHistoryColumns;

  double get _keyboardSpace =>
      _keypadSheetHeight(Overlay.of(context).context) + 12;

  void _close() => _keypad?.history.remove();

  /// Reports the row the lifter changed as entered, unless the keys are
  /// [staying] on it (moving from its weight to its reps).
  void _leaveEditedRow({int? staying}) {
    final row = _editedRow;
    if (row == null || row == staying) return;
    _editedRow = null;
    if (row < sets.length) widget.onEntered?.call(row);
  }

  /// The keypad's Plates key: the keypad sits above every route, so it steps
  /// aside for the plates and returns to the cell it was on.
  Future<void> _showPlates(int index, double kilograms) async {
    final show = widget.onShowPlates;
    if (show == null) return;
    final field = _keyboardKey.currentState?._field ?? _SetField.weight;
    // The keys come back to this set, so it has not been left.
    final edited = _editedRow;
    _editedRow = null;
    _close();
    await show(kilograms);
    if (!mounted || _disposing || index >= sets.length) return;
    _editedRow = edited;
    // Another cell may have taken the keys while the plates were up.
    if (_activeKeyboard != null) {
      _leaveEditedRow();
      return;
    }
    _open(context, index, field);
    _editedRow = edited;
  }

  @override
  void didUpdateWidget(SetEntryTable oldWidget) {
    super.didUpdateWidget(oldWidget);
    final deleting = _deleting;
    if (deleting != null &&
        deleting < oldWidget.sets.length &&
        sets.length == oldWidget.sets.length - 1) {
      _deleting = null;
      // The rows below moved up one place; the marks they carry aren't new.
      _markedRecords =
          _markedRecords
              ?.expand<int>(
                (i) => i == deleting ? const [] : [i > deleting ? i - 1 : i],
              )
              .toSet();
      _removed =
          MediaQuery.disableAnimationsOf(context)
              ? null
              : _RemovedSet(deleting, oldWidget.sets[deleting]);
    }
    // A row gone from above the one in edit moves it: it can't be told apart.
    if (sets.length < oldWidget.sets.length) _editedRow = null;
    final keyboard = _keyboardKey.currentState;
    if (keyboard == null) return;
    if (keyboard.widget.sets.length != sets.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _close());
    } else if (!identical(oldWidget.sets, sets)) {
      keyboard.widget.sets.setAll(0, sets);
    }
  }

  void _removeKeyboard() {
    if (_activeKeyboard == this) {
      _activeKeyboard = null;
      // Row disposal can happen while the workout list is building.
      if (_disposing) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_activeKeyboard == null) SetEntryTable._keyboardHeight.value = 0;
        });
      } else {
        SetEntryTable._keyboardHeight.value = 0;
      }
    }
    _removeOverlays(animate: true);
    if (mounted && !_disposing) {
      setState(() {});
      _leaveEditedRow();
      if (_changed) widget.onEntryFinished?.call();
    } else {
      _editedRow = null;
    }
  }

  void _removeOverlays({bool animate = false}) {
    _finishExit();
    final session = _keypad;
    _keypad = null;
    if (session == null) return;
    session.dismissOverlay
      ..remove()
      ..dispose();
    // The sheet's own builder runs the slide; under reduced motion it ends at
    // once and removes the overlay on the next frame.
    if (animate && mounted && !_disposing) {
      _keyboardKey.currentState?._keyboardFocus.unfocus();
      session.closing = true;
      _exiting = session;
      session.overlay.markNeedsBuild();
      // Closed before it had begun to rise: there is nothing to slide away.
      session.slideTo(1, onSettled: () => _finishExit(session));
    } else {
      session.remove();
    }
  }

  void _finishExit([_SetKeypadSession? session]) {
    final exiting = _exiting;
    if (exiting == null || (session != null && session != exiting)) return;
    _exiting = null;
    exiting.remove();
  }

  // A tap is a pointer that goes down and up without travelling. It closes the
  // keypad unless it landed on a value field, which re-targets the keypad. The
  // listener is translucent and never claims a gesture, so the tap still
  // reaches whatever was underneath it and scrolling is unaffected.
  void _trackPointer(PointerEvent event) {
    switch (event) {
      case PointerDownEvent():
        _tapPointer = _tapPointer == null ? event.pointer : -1;
        _tapStart = _tapPointer == event.pointer ? event.position : null;
      case PointerMoveEvent():
        if (event.pointer == _tapPointer &&
            _tapStart != null &&
            (event.position - _tapStart!).distance > kTouchSlop) {
          _tapStart = null;
        }
      case PointerUpEvent():
        final start = _tapStart;
        final wasTap = event.pointer == _tapPointer && start != null;
        if (event.pointer == _tapPointer || _tapPointer == -1) {
          _tapPointer = null;
          _tapStart = null;
        }
        // Deferred until the tap itself has been handled, so a target that
        // pops the route (toolbar Back) still finds the keypad to dismiss
        // first, as it always has.
        if (wasTap && !_hitsValueField(event.position)) {
          scheduleMicrotask(_close);
        }
      default:
        _tapPointer = null;
        _tapStart = null;
    }
  }

  bool _hitsValueField(Offset position) {
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(
      result,
      position,
      View.of(context).viewId,
    );
    return result.path.any((entry) {
      final target = entry.target;
      return target is RenderMetaData && target.metaData == _kValueField;
    });
  }

  @override
  void dispose() {
    _disposing = true;
    _finishAfterDisposal();
    // Remove the overlay before its owning row disappears.
    final history = _keypad?.history;
    _removeOverlays();
    history?.remove();
    super.dispose();
  }

  /// Scrolled out of the list with the keys still open: the entry is finished
  /// as closing them would, once the tree can be changed again.
  void _finishAfterDisposal() {
    if (_keypad == null || !_changed) return;
    final row = _editedRow;
    final entered = widget.onEntered;
    final finished = widget.onEntryFinished;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (row != null) entered?.call(row);
      finished?.call();
    });
  }

  void _open(BuildContext context, int index, _SetField field) {
    // A tick as the cell takes the keys, like the keys' own.
    HapticFeedback.selectionClick();
    _finishExit();
    if (_overlay != null) {
      _keyboardKey.currentState?._select(index, field);
      return;
    }
    final previous = _activeKeyboard;
    if (previous != null &&
        ModalRoute.of(previous.context) == ModalRoute.of(context) &&
        Overlay.of(previous.context) == Overlay.of(context)) {
      final session = previous._keypad!;
      previous._leaveEditedRow();
      previous.setState(() => previous._keypad = null);
      session.owner = this;
      session.index = index;
      session.field = field;
      _keypad = session;
      _activeKeyboard = this;
      _changed = false;
      _editedRow = null;
      SetEntryTable._keyboardHeight.value = _hostReserves ? _keyboardSpace : 0;
      session.overlay.markNeedsBuild();
      _refreshKeyboard(index);
      if (previous._changed) previous.widget.onEntryFinished?.call();
      return;
    }
    _activeKeyboard?._close();
    _activeKeyboard = this;
    SetEntryTable._keyboardHeight.value = _hostReserves ? _keyboardSpace : 0;
    FocusManager.instance.primaryFocus?.unfocus();
    _changed = false;
    _editedRow = null;
    final session = _keypad = _SetKeypadSession(this, index, field);
    session.history = LocalHistoryEntry(
      onRemove: () => session.owner._removeKeyboard(),
    );
    ModalRoute.of(context)!.addLocalHistoryEntry(session.history);
    session.dismissOverlay = OverlayEntry(
      builder:
          (_) => Positioned.fill(
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (event) => session.owner._trackPointer(event),
              onPointerMove: (event) => session.owner._trackPointer(event),
              onPointerUp: (event) => session.owner._trackPointer(event),
              onPointerCancel: (event) => session.owner._trackPointer(event),
            ),
          ),
    );
    session.overlay = OverlayEntry(
      builder: (overlayContext) {
        final owner = session.owner;
        final context = owner.context;
        return Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Theme(
            data: Theme.of(context),
            // Slides up once on open, and back down on close; all tables
            // reuse the same sheet while it is open. Only this wrapper
            // listens to the slide, so starting it never rebuilds the keys.
            child: ValueListenableBuilder<double>(
              valueListenable: session.slide,
              builder:
                  (context, target, child) => TweenAnimationBuilder<double>(
                    tween: Tween(begin: 1, end: target),
                    // Quick both ways: entry starts the moment it is open.
                    duration: AppMotion.of(context, AppMotion.quick),
                    curve: session.closing ? AppMotion.exit : AppMotion.curve,
                    onEnd: () {
                      if (session.closing && session.slide.value == 1) {
                        session.owner._finishExit(session);
                      }
                    },
                    builder:
                        (_, offset, child) => FractionalTranslation(
                          translation: Offset(0, offset),
                          child: child,
                        ),
                    child: child,
                  ),
              child: IgnorePointer(
                ignoring: session.closing,
                child: ExcludeSemantics(
                  excluding: session.closing,
                  child: BottomSheet(
                    onClosing: () => session.owner._close(),
                    backgroundColor: _keypadTrayColor(context),
                    shape: RoundedRectangleBorder(
                      borderRadius: AppRadius.sheet,
                      side: BorderSide(color: hairlineColor(context)),
                    ),
                    clipBehavior: Clip.antiAlias,
                    enableDrag: false,
                    builder:
                        (_) => _SetKeyboard(
                          key: owner._keyboardKey,
                          weightUnit: owner._weightUnit,
                          isTimed: owner.widget.isTimed,
                          stepKg: owner.widget.stepKg,
                          ratesSets: owner.widget.ratesSets,
                          sets: List.of(owner.sets),
                          initialIndex: session.index,
                          initialField: session.field,
                          onClose: owner._close,
                          onPlates:
                              owner.widget.onShowPlates == null
                                  ? null
                                  : owner._showPlates,
                          onEditingChanged: () {
                            if (owner.mounted) {
                              owner.setState(() {});
                            }
                          },
                          onSelectionChanged: (index) {
                            owner._leaveEditedRow(staying: index);
                            owner._revealRow(index);
                          },
                          onEdited: (index) => owner._editedRow = index,
                          onChanged: (index, weight, reps) {
                            owner._changed = true;
                            owner.onChanged(index, weight, reps);
                          },
                          onRpeChanged:
                              owner.onRpeChanged == null
                                  ? null
                                  : (index, rpe) {
                                    owner._changed = true;
                                    owner.onRpeChanged!(index, rpe);
                                  },
                        ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
    Overlay.of(context).insertAll([session.dismissOverlay, session.overlay]);
    session.slideTo(0);
    _refreshKeyboard(index);
  }

  void _refreshKeyboard(int index) {
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _overlay != null) {
        _keyboardKey.currentState?._keyboardFocus.requestFocus();
        setState(() {});
        _revealRow(index);
      }
    });
  }

  void _revealRow(int index) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final rowContext = _rowKeys[index]?.currentContext;
      if (!mounted || _overlay == null || rowContext == null) return;
      final box = rowContext.findRenderObject() as RenderBox?;
      final keyboardBox =
          _keyboardKey.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || keyboardBox == null) return;
      final top = box.localToGlobal(Offset.zero).dy;
      // Measure where the sheet settles, not where its slide-in currently is.
      final overlayBox =
          Overlay.of(context).context.findRenderObject() as RenderBox?;
      if (overlayBox == null) return;
      final keyboardTop =
          overlayBox.localToGlobal(Offset(0, overlayBox.size.height)).dy -
          keyboardBox.size.height;
      // The editor nests a shrink-wrapped reorder list inside the page scroll.
      // Skip disabled and horizontal viewports to reach the one that can move.
      rowContext.visitAncestorElements((element) {
        if (element is! StatefulElement || element.state is! ScrollableState) {
          return true;
        }
        final scrollable = element.state as ScrollableState;
        final position = scrollable.position;
        if (axisDirectionToAxis(position.axisDirection) != Axis.vertical ||
            !position.physics.allowImplicitScrolling) {
          return true;
        }
        final viewport =
            position.context.notificationContext?.findRenderObject()
                as RenderBox?;
        if (viewport == null) return true;
        final viewportTop = viewport.localToGlobal(Offset.zero).dy;
        final available =
            math.min(keyboardTop, viewportTop + viewport.size.height) - 12;
        final delta =
            top < viewportTop + 12
                ? top - viewportTop - 12
                : math.max(0.0, top + box.size.height - available);
        final target = (position.pixels + delta).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        if ((target - position.pixels).abs() > .5) {
          // A scroll the reader follows to the row the keys now edit; under
          // reduced motion the row is simply there.
          final duration = AppMotion.of(context, AppMotion.enter);
          if (duration == Duration.zero) {
            position.jumpTo(target);
          } else {
            position.animateTo(
              target,
              duration: duration,
              curve: AppMotion.curve,
            );
          }
        }
        return false;
      });
    });
  }

  Future<void> _showDelete(
    BuildContext context,
    int index, {
    Offset? position,
  }) async {
    _close();
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final row = context.findRenderObject()! as RenderBox;
    final anchor = overlay.globalToLocal(
      position ?? row.localToGlobal(row.size.center(Offset.zero)),
    );
    final delete = await showMenu<bool>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(anchor.dx, anchor.dy, 0, 0),
        Offset.zero & overlay.size,
      ),
      items: [
        PopupMenuItem(
          value: true,
          height: 48,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.trash2, size: 18, color: errorColor(context)),
              const SizedBox(width: AppSpacing.sm),
              Text('Delete set', style: TextStyle(color: errorColor(context))),
            ],
          ),
        ),
      ],
    );
    if (delete == true && context.mounted && onDelete != null) {
      _deleting = index;
      onDelete!(index);
      WidgetsBinding.instance.addPostFrameCallback((_) => _deleting = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Kept on the state so the keypad overlay, built from another context,
    // reads the same unit as the rows.
    _weightUnit = normalizeWeightUnit(
      widget.weightUnit ?? SettingsProvider.unitOf(context),
    );
    return _buildTable(context, _weightUnit);
  }

  /// [removed] drawn as its row was, laid out like the rows around it. It is
  /// only ever seen folding away, so it holds no keys and no actions.
  Widget _removedRow(
    BuildContext context,
    _RemovedSet removed, {
    required String weightUnit,
    required bool showPrevious,
    required bool detailsNumber,
    required bool showTrailing,
  }) {
    final entry = removed.entry;
    void inert() {}
    return Padding(
      padding: EdgeInsets.only(bottom: continuousLog ? 4 : 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _EntryRow(
            isTimed: widget.isTimed,
            showHistoryColumns: showHistoryColumns,
            showPrevious: showPrevious,
            continuousLog: continuousLog,
            index: removed.index,
            previous: entry.previous,
            weightUnit: weightUnit,
            weight: _shownWeight(entry, weightUnit),
            reps: '${entry.reps}',
            rpe: entry.rpe,
            isPrMarker: entry.isPrMarker,
            beatsPrevious: entry.beatsPrevious,
            onDetails: detailsNumber ? inert : null,
            onToggle: widget.onToggleDone == null ? null : inert,
            pending: entry.pending,
            weightLabel: widget.weightLabel,
            onWeight: inert,
            onReps: inert,
            onRpe: onRpeChanged == null ? null : inert,
            trailing: showTrailing ? const SizedBox() : null,
          ),
          if ((entry.annotation?.trim().isNotEmpty ?? false) &&
              !entry.isPrMarker)
            Padding(
              padding: const EdgeInsets.only(left: 40, top: 6),
              child: Text(entry.annotation!, style: _quiet(context)),
            ),
        ],
      ),
    );
  }

  /// What a screen reader says for a whole row: `Set 2, 80 kilograms, 8 reps,
  /// RPE 8, personal record`. Effort and the record are left out when unset,
  /// and a set with nothing entered says so.
  String _rowSummary(int index, String weightUnit) {
    final entry = sets[index];
    final weight = _shownWeight(entry, weightUnit);
    final state =
        widget.onToggleDone == null
            ? null
            : entry.pending
            ? (entry.next ? 'next set, not done yet' : 'not done yet')
            : 'done';
    if ((entry.weight ?? 0) == 0 && entry.reps == 0 && entry.rpe == null) {
      return ['Set ${index + 1}', 'empty', ?state].join(', ');
    }
    final unit = widget.isTimed ? 'second' : 'rep';
    return [
      'Set ${index + 1}',
      ?state,
      _spokenWeight(weight, weightUnit),
      '${entry.reps} $unit${entry.reps == 1 ? '' : 's'}',
      if (onRpeChanged != null && entry.rpe != null) 'RPE ${entry.rpe}',
      if (entry.isPrMarker) 'personal record',
    ].join(', ');
  }

  Widget _buildTable(BuildContext context, String weightUnit) => LayoutBuilder(
    builder: (context, constraints) {
      final detailsNumber = onDetails != null && onDelete != null;
      // Either way the number is a control, and its column a tap target.
      final numberIsAction = detailsNumber || widget.onToggleDone != null;
      final showTrailing =
          onDetails != null || (onDelete != null && !continuousLog);
      final showPrevious =
          widget.showPrevious &&
          (!detailsNumber ||
              constraints.maxWidth >=
                  400 * MediaQuery.textScalerOf(context).scale(1));
      final shownRecords = _markedRecords;
      _markedRecords = {
        for (var index = 0; index < sets.length; index++)
          if (sets[index].record) index,
      };
      bool earnedNow(int index) =>
          shownRecords != null &&
          sets[index].record &&
          !shownRecords.contains(index);
      final removed = _removed;
      // A row that has just gone folds out of its place, closing from the
      // bottom up and fading, so the rows under it rise into its place. It
      // takes no taps and says nothing from its first frame.
      Widget folding(_RemovedSet removed) => Collapsible(
        key: ObjectKey(removed),
        initiallyOpen: true,
        open: false,
        onClosed: () {
          if (mounted && identical(_removed, removed)) {
            setState(() => _removed = null);
          }
        },
        child: _removedRow(
          context,
          removed,
          weightUnit: weightUnit,
          showPrevious: showPrevious,
          detailsNumber: detailsNumber,
          showTrailing: showTrailing,
        ),
      );
      final table = Column(
        children: [
          _EntryHeader(
            isTimed: widget.isTimed,
            weightUnit: weightUnit,
            weightLabel: widget.weightLabel,
            trailing: showTrailing,
            showHistoryColumns: showHistoryColumns,
            showRpe: onRpeChanged != null,
            numberIsAction: numberIsAction,
            showPrevious: showPrevious,
            continuousLog: continuousLog,
          ),
          for (var index = 0; index < sets.length; index++) ...[
            if (removed != null && removed.index == index) folding(removed),
            Padding(
              padding: EdgeInsets.only(bottom: continuousLog ? 4 : 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Builder(
                    builder:
                        (rowContext) => Semantics(
                          // The row reads as one unit, then its cells are the
                          // controls. Its summary is what a screen reader
                          // says on arriving at the row.
                          container: true,
                          label: _rowSummary(index, weightUnit),
                          customSemanticsActions:
                              continuousLog && onDelete != null
                                  ? {
                                    const CustomSemanticsAction(
                                          label: 'Delete set',
                                        ):
                                        () => _showDelete(rowContext, index),
                                  }
                                  : null,
                          child: GestureDetector(
                            key: ValueKey('set_entry_row_$index'),
                            behavior: HitTestBehavior.opaque,
                            onLongPressStart:
                                continuousLog && onDelete != null
                                    ? (details) => _showDelete(
                                      rowContext,
                                      index,
                                      position: details.globalPosition,
                                    )
                                    : null,
                            child: _EntryRow(
                              isTimed: widget.isTimed,
                              key: _rowKeys.putIfAbsent(
                                index,
                                () => GlobalKey(),
                              ),
                              showHistoryColumns: showHistoryColumns,
                              showPrevious: showPrevious,
                              continuousLog: continuousLog,
                              index: index,
                              editing:
                                  _overlay == null
                                      ? null
                                      : _keyboardKey.currentState,
                              previous: sets[index].previous,
                              weightUnit: weightUnit,
                              weight: _shownWeight(sets[index], weightUnit),
                              reps: '${sets[index].reps}',
                              rpe: sets[index].rpe,
                              isPrMarker: sets[index].isPrMarker,
                              liveRecord: earnedNow(index),
                              beatsPrevious: sets[index].beatsPrevious,
                              weightLabel: widget.weightLabel,
                              pending: sets[index].pending,
                              next: sets[index].next,
                              onToggle:
                                  widget.onToggleDone == null
                                      ? null
                                      : () {
                                        _close();
                                        widget.onToggleDone!(
                                          index,
                                          sets[index].pending,
                                        );
                                      },
                              onDetails:
                                  onDetails != null && onDelete != null
                                      ? () {
                                        _close();
                                        onDetails!(index);
                                      }
                                      : null,
                              onWeight:
                                  () => _open(context, index, _SetField.weight),
                              onReps:
                                  () => _open(context, index, _SetField.reps),
                              onRpe:
                                  onRpeChanged == null
                                      ? null
                                      : () =>
                                          _open(context, index, _SetField.rpe),
                              trailing:
                                  showTrailing
                                      ? Semantics(
                                        label:
                                            onDelete != null
                                                ? 'Delete set'
                                                : 'Set details',
                                        button: true,
                                        container: true,
                                        excludeSemantics: true,
                                        onTap:
                                            () =>
                                                (onDelete ?? onDetails)!(index),
                                        child: IconButton(
                                          iconSize: 32,
                                          tooltip:
                                              onDelete != null
                                                  ? 'Delete set'
                                                  : 'Set details',
                                          onPressed:
                                              () => (onDelete ?? onDetails)!(
                                                index,
                                              ),
                                          icon:
                                              onDelete == null &&
                                                      sets[index].rpe != null
                                                  ? _effort(
                                                    context,
                                                    sets[index].rpe!,
                                                  )
                                                  : Icon(
                                                    onDelete != null
                                                        ? LucideIcons.x
                                                        : LucideIcons.ellipsis,
                                                    size: 18,
                                                    color:
                                                        onDelete != null
                                                            ? errorColor(
                                                              context,
                                                            )
                                                            : textSecondaryColor(
                                                              context,
                                                            ),
                                                  ),
                                        ),
                                      )
                                      : null,
                            ),
                          ),
                        ),
                  ),
                  if ((sets[index].annotation?.trim().isNotEmpty ?? false) &&
                      !sets[index].isPrMarker)
                    Padding(
                      padding: const EdgeInsets.only(left: 40, top: 6),
                      child: Text(
                        sets[index].annotation!,
                        style: _quiet(context),
                      ),
                    ),
                ],
              ),
            ),
          ],
          if (removed != null && removed.index >= sets.length) folding(removed),
        ],
      );
      // Workout rows use the card's existing column geometry. A horizontal
      // viewport would widen them and compete with plan navigation swipes.
      final bottom = _overlay == null || _hostReserves ? 0.0 : _keyboardSpace;
      if (continuousLog && !widget.scrollWideTable) {
        return table;
      }
      return Padding(
        padding: EdgeInsets.only(bottom: bottom),
        child: ReadableTableViewport(
          minimumWidth: _minimumTableWidth(
            context,
            sets,
            weightUnit: weightUnit,
            showHistoryColumns: showHistoryColumns,
            showPrevious: showPrevious,
            showRpe: onRpeChanged != null,
            numberIsAction: numberIsAction,
            trailing: showTrailing,
          ),
          child: table,
        ),
      );
    },
  );
}

/// A set the host deleted, with the values it had and the place it held.
class _RemovedSet {
  final int index;
  final SetEntry entry;

  const _RemovedSet(this.index, this.entry);
}

TextStyle _quiet(BuildContext context) =>
    Theme.of(context).textTheme.bodyMedium!.copyWith(
      fontWeight: FontWeight.w600,
      color: textSecondaryColor(context),
      fontFeatures: const [FontFeature.tabularFigures()],
    );

/// A weight as a screen reader says it. Assistance is stored as a negative
/// weight and is never spoken with a minus, as on screen elsewhere: `20
/// kilograms assist`. A weight of 0 is bodyweight, and none yet says so.
String _spokenWeight(String shown, String weightUnit) {
  if (shown == _kNoWeight) return 'no weight yet';
  final unit = weightUnitSpoken(weightUnit);
  if (shown.startsWith('-')) return '${shown.substring(1)} $unit assist';
  if (shown == '0') return 'bodyweight';
  return '$shown $unit';
}

Widget _effort(BuildContext context, int rpe, {double? fontSize}) => Semantics(
  label: 'RPE $rpe',
  excludeSemantics: true,
  child: Text(
    '@$rpe',
    maxLines: 1,
    softWrap: false,
    style: Theme.of(context).textTheme.labelLarge!.copyWith(
      fontSize: fontSize,
      fontWeight: FontWeight.w700,
      color: rpeColor(rpe, context),
      fontFeatures: const [FontFeature.tabularFigures()],
    ),
  ),
);

/// Header and data share the exact same column geometry at every width.
Widget _columns(
  List<Widget> cells, {
  Widget? trailing,
  bool showHistoryColumns = true,
  bool showRpe = false,
  bool numberIsAction = false,
  bool showPrevious = true,
}) => LayoutBuilder(
  builder:
      (context, constraints) => Row(
        children: [
          if (showHistoryColumns) ...[
            SizedBox(
              width: _numberWidth(context, numberIsAction),
              child: cells[0],
            ),
            const SizedBox(width: _kColumnGap),
            if (showPrevious) ...[
              Expanded(flex: _kPreviousFlex, child: cells[1]),
              const SizedBox(width: _kColumnGap),
            ],
          ],
          Expanded(flex: _kWeightFlex, child: cells[2]),
          const SizedBox(width: _kColumnGap),
          Expanded(flex: showRpe ? _kRepsFlex : _kWeightFlex, child: cells[3]),
          if (showRpe) ...[
            const SizedBox(width: _kColumnGap),
            SizedBox(
              width: _rpeColumnWidth(
                context,
                constraints.maxWidth,
                showHistoryColumns: showHistoryColumns,
                showPrevious: showPrevious,
                numberIsAction: numberIsAction,
                trailing: trailing != null,
              ),
              child: cells[4],
            ),
          ],
          if (trailing != null)
            SizedBox(width: _detailsWidth(context), child: trailing),
        ],
      ),
);

class _EntryHeader extends StatelessWidget {
  final bool isTimed;
  final String weightUnit;
  final String? weightLabel;
  final bool trailing;
  final bool showHistoryColumns;
  final bool showRpe;
  final bool numberIsAction;
  final bool showPrevious;
  final bool continuousLog;
  const _EntryHeader({
    this.isTimed = false,
    required this.weightUnit,
    this.weightLabel,
    this.trailing = false,
    this.showHistoryColumns = true,
    this.showRpe = false,
    this.numberIsAction = false,
    this.showPrevious = true,
    this.continuousLog = false,
  });

  // No rules here: the host already divides exercises, and rows are
  // separated by space alone, so a header rule would stack with that divider.
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    // Each cell below names its own column ("Set 2 Kg"), so the header row
    // would only be read again as loose words.
    child: Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: _columns(
        [
          for (final label in [
            'Set',
            continuousLog ? 'Previous' : 'Prev',
            weightLabel ?? weightColumnLabel(weightUnit),
            isTimed ? 'Seconds' : 'Reps',
            if (showRpe) 'RPE',
          ])
            Text(
              label,
              textAlign: TextAlign.center,
              style: (continuousLog
                      ? Theme.of(context).textTheme.labelMedium!
                      : Theme.of(context).textTheme.titleSmall!)
                  .copyWith(
                    fontWeight: continuousLog ? FontWeight.w400 : null,
                    color: textSecondaryColor(context),
                  ),
            ),
        ],
        trailing: trailing ? const SizedBox() : null,
        showHistoryColumns: showHistoryColumns,
        showRpe: showRpe,
        numberIsAction: numberIsAction,
        showPrevious: showPrevious,
      ),
    ),
  );
}

class _EntryRow extends StatelessWidget {
  final int index;
  final _SetKeyboardState? editing;
  final String? previous;
  final bool isTimed;
  final String weightUnit;
  final String weight;
  final String reps;
  final int? rpe;
  final bool isPrMarker;

  /// The PR mark was earned by values entered just now, so it pops in.
  final bool liveRecord;
  final bool beatsPrevious;
  final VoidCallback? onDetails;

  /// Toggles the row between performed and pending, from its set number.
  final VoidCallback? onToggle;
  final bool pending;
  final bool next;
  final String? weightLabel;
  final VoidCallback onWeight;
  final VoidCallback onReps;
  final VoidCallback? onRpe;
  final Widget? trailing;
  final bool showHistoryColumns;
  final bool showPrevious;
  final bool continuousLog;

  const _EntryRow({
    super.key,
    required this.index,
    this.editing,
    this.previous,
    this.isTimed = false,
    required this.weightUnit,
    required this.weight,
    required this.reps,
    this.rpe,
    this.isPrMarker = false,
    this.liveRecord = false,
    this.beatsPrevious = false,
    this.onDetails,
    this.onToggle,
    this.pending = false,
    this.next = false,
    this.weightLabel,
    required this.onWeight,
    required this.onReps,
    this.onRpe,
    this.trailing,
    this.showHistoryColumns = true,
    this.showPrevious = true,
    this.continuousLog = false,
  });

  @override
  Widget build(BuildContext context) => _columns(
    [
      _setNumber(context),
      _previousCell(context),
      _valueFieldTarget(
        _field(
          context,
          weight,
          weightLabel ?? weightColumnLabel(weightUnit),
          onWeight,
          _SetField.weight,
        ),
      ),
      _valueFieldTarget(
        _field(
          context,
          reps,
          isTimed ? 'Seconds' : 'Reps',
          onReps,
          _SetField.reps,
        ),
      ),
      if (onRpe != null) _valueFieldTarget(_rpeReadout(context)),
    ],
    trailing: trailing,
    showHistoryColumns: showHistoryColumns,
    showRpe: onRpe != null,
    numberIsAction: onDetails != null || onToggle != null,
    showPrevious: showPrevious,
  );

  Widget _previousCell(BuildContext context) {
    final text = Text(
      previous ?? '—',
      textAlign: TextAlign.center,
      style: Theme.of(context).textTheme.bodyMedium!.copyWith(
        fontSize:
            continuousLog ? AppFontSize.titleSmall : AppFontSize.bodyLarge,
        fontWeight: continuousLog ? FontWeight.w400 : FontWeight.w600,
        color: textSecondaryColor(context),
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    final improved = beatsPrevious && previous != null;
    // Nothing earlier is nothing to say: the dash would only read as noise.
    if (previous == null) return ExcludeSemantics(child: text);
    final label = 'Previous set ${index + 1}: $previous';
    if (!improved) {
      return Semantics(label: label, excludeSemantics: true, child: text);
    }
    // An accent arrow beside the old set says this one went past it.
    return Semantics(
      label: '$label, beaten',
      excludeSemantics: true,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              LucideIcons.arrowUp,
              key: ValueKey('beats-previous-$index'),
              size: MediaQuery.textScalerOf(context).scale(13),
              color: accentColor(context),
            ),
            const SizedBox(width: AppSpacing.xxs),
            text,
          ],
        ),
      ),
    );
  }

  /// The PR mark under a set's number.
  Widget _recordBadge(BuildContext context) => Semantics(
    label: 'Personal record',
    excludeSemantics: true,
    child: _PopIn(
      key: ValueKey('live-record-$index'),
      enabled: liveRecord,
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.xs,
          vertical: AppSpacing.xxs,
        ),
        decoration: BoxDecoration(
          color: accentFillColor(context),
          borderRadius: AppRadius.badge,
        ),
        child: Text(
          'PR',
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: onAccentColor(context),
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    ),
  );

  Widget _setNumber(BuildContext context) {
    // In a workout under way the number is how the set is marked done.
    if (onToggle != null) {
      return Center(
        child: SetDoneToggle(
          index: index,
          done: !pending,
          next: next,
          onTap: onToggle,
          badge: isPrMarker ? _recordBadge(context) : null,
        ),
      );
    }
    final number = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '${index + 1}',
          style: Theme.of(context).textTheme.titleMedium!.copyWith(
            fontWeight: continuousLog ? FontWeight.w400 : FontWeight.w700,
            color: continuousLog ? textSecondaryColor(context) : null,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        if (isPrMarker) ...[
          const SizedBox(height: AppSpacing.xxs),
          _recordBadge(context),
        ],
      ],
    );
    // The row's summary already says the number and the record.
    if (onDetails == null) {
      return Center(child: ExcludeSemantics(child: number));
    }
    return Semantics(
      // The row's summary already says when the set is a record.
      label: 'Set ${index + 1} details',
      // Its own node: otherwise it merges into the row's summary and the
      // whole row reads, and activates, as this button.
      container: true,
      button: true,
      excludeSemantics: true,
      onTap: onDetails,
      child: Tooltip(
        message: 'Set ${index + 1} details',
        child: Material(
          color: Colors.transparent,
          borderRadius: AppRadius.control,
          child: InkWell(
            borderRadius: AppRadius.control,
            onTap: onDetails,
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
              decoration: BoxDecoration(
                border: Border.all(color: hairlineColor(context)),
                borderRadius: AppRadius.control,
              ),
              child: Center(child: number),
            ),
          ),
        ),
      ),
    );
  }

  bool _active(_SetField field) =>
      editing?._index == index && editing?._field == field;

  Widget _rpeReadout(BuildContext context) => _field(
    context,
    rpe?.toString() ?? '\u2014',
    'RPE',
    onRpe!,
    _SetField.rpe,
  );

  /// What a resting cell shows. Effort reads as its coloured `@7`, and an
  /// unset one as a faint dash under the RPE header.
  Widget _restingValue(BuildContext context, String value, _SetField field) {
    if (field == _SetField.rpe) {
      // Sized with the figures beside it, so the row reads as one line.
      if (rpe != null) {
        return _effort(context, rpe!, fontSize: _valueStyle(context).fontSize);
      }
      // A quiet dash, not a repeat of the column header on every row.
      return Text(
        '\u2014',
        maxLines: 1,
        softWrap: false,
        style: Theme.of(context).textTheme.labelLarge!.copyWith(
          fontWeight: FontWeight.w600,
          color: textSecondaryColor(context),
        ),
      );
    }
    if (field == _SetField.weight && value == _kNoWeight) {
      // As quiet as the other dashes: there is nothing to read yet.
      return Text(
        value,
        maxLines: 1,
        softWrap: false,
        style: _valueStyle(context).copyWith(
          fontWeight: FontWeight.w400,
          color: textSecondaryColor(context),
        ),
      );
    }
    return _EntryValue(
      value: value,
      active: false,
      style: _valueStyle(context),
    );
  }

  TextStyle _valueStyle(BuildContext context, {bool active = false}) =>
      Theme.of(context).textTheme.titleLarge!.copyWith(
        fontSize:
            continuousLog
                ? AppFontSize.headlineSmall
                : AppFontSize.headlineMedium,
        fontFeatures: const [FontFeature.tabularFigures()],
        // A pending row reads as a done one: the set about to be lifted is
        // the most legible thing on screen, and its number alone says
        // whether it is done. Previous, beside it, is the quiet record.
        fontWeight: FontWeight.bold,
        color: active ? accentColor(context) : textPrimaryColor(context),
      );

  Widget _field(
    BuildContext context,
    String value,
    String label,
    VoidCallback onTap,
    _SetField field,
  ) => Semantics(
    label: 'Set ${index + 1} $label',
    container: true,
    excludeSemantics: true,
    onTap: onTap,
    value:
        _active(field)
            ? (field == _SetField.rpe
                ? (editing!._input.isEmpty
                    ? 'Not set'
                    : '${editing!._input} out of 10')
                : field == _SetField.weight && editing!._set.weight == null
                ? 'no weight yet'
                : '${editing!._input.isEmpty ? '0' : editing!._input} ${field == _SetField.weight ? weightUnitSpoken(weightUnit) : (isTimed ? 'seconds' : 'repetitions')}')
            : field == _SetField.rpe
            ? (rpe == null ? 'Not set' : '$rpe out of 10')
            : field == _SetField.reps
            ? '$value ${isTimed ? 'second' : 'repetition'}${value == '1' ? '' : 's'}'
            : _spokenWeight(value, weightUnit),
    hint: _active(field) ? null : 'Opens the keypad',
    selected: _active(field),
    liveRegion: _active(field),
    button: true,
    child: Material(
      color: Colors.transparent,
      borderRadius: AppRadius.field,
      child: InkWell(
        onTap: onTap,
        borderRadius: AppRadius.field,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxs),
          // Figures sit bare in the table. Only the cell the keys edit
          // lifts into an accent wash; the keypad header carries the value
          // and replace mode.
          child: AnimatedContainer(
            duration: AppMotion.of(context, AppMotion.quick),
            curve: AppMotion.curve,
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.all(AppSpacing.xs),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color:
                  _active(field)
                      ? accentMutedColor(context)
                      : accentMutedColor(context).withAlpha(0),
              borderRadius: AppRadius.field,
            ),
            child:
                _active(field)
                    ? _EntryValue(
                      value: editing!._input,
                      active: true,
                      style: _valueStyle(context, active: true),
                    )
                    : _restingValue(context, value, field),
          ),
        ),
      ),
    ),
  );
}

/// Pops its child in from nothing, past full size and back, for a mark earned
/// just now: the one mark in the app that appears that way.
///
/// It decides once, on its first build: [enabled] is read then and never
/// again, so a rebuild can't replay the pop or cut it short. Disabled, or
/// under reduced motion, the child simply shows.
class _PopIn extends StatefulWidget {
  final bool enabled;
  final Widget child;

  const _PopIn({super.key, required this.enabled, required this.child});

  @override
  State<_PopIn> createState() => _PopInState();
}

class _PopInState extends State<_PopIn> with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  CurvedAnimation? _curve;
  Animation<double> _scale = kAlwaysCompleteAnimation;
  bool _decided = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_decided) return;
    _decided = true;
    if (!widget.enabled || MediaQuery.disableAnimationsOf(context)) return;
    final controller = AnimationController(
      vsync: this,
      duration: AppMotion.enter,
    );
    _controller = controller;
    // The overshoot is the pop's character, and this mark's alone.
    _scale =
        _curve = CurvedAnimation(parent: controller, curve: Curves.easeOutBack);
    controller.forward();
  }

  @override
  void dispose() {
    _curve?.dispose();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      ScaleTransition(scale: _scale, child: widget.child);
}

class _SetKeyboard extends StatefulWidget {
  final List<SetEntry> sets;
  final bool isTimed;
  final double? stepKg;
  final bool ratesSets;
  final String weightUnit;
  final int initialIndex;
  final _SetField initialField;
  final VoidCallback onClose;

  /// Shows the plates for a set's stored kilograms. Null keeps the hide key.
  final void Function(int index, double kilograms)? onPlates;
  final VoidCallback onEditingChanged;
  final ValueChanged<int> onSelectionChanged;

  /// The lifter changed a value of this set with the keys. Copying into the
  /// next set is not an edit of it.
  final ValueChanged<int> onEdited;
  final void Function(int, double?, int) onChanged;
  final void Function(int, int?)? onRpeChanged;

  const _SetKeyboard({
    super.key,
    required this.sets,
    this.isTimed = false,
    this.stepKg,
    this.ratesSets = false,
    required this.weightUnit,
    required this.initialIndex,
    required this.initialField,
    required this.onClose,
    this.onPlates,
    required this.onEditingChanged,
    required this.onSelectionChanged,
    required this.onEdited,
    required this.onChanged,
    this.onRpeChanged,
  });

  @override
  State<_SetKeyboard> createState() => _SetKeyboardState();
}

class _SetKeyboardState extends State<_SetKeyboard> {
  final FocusNode _keyboardFocus = FocusNode(debugLabel: 'Set numeric entry');
  late int _index = widget.initialIndex;
  late _SetField _field = widget.initialField;
  late String _input = _value;
  bool _replace = true;

  /// How many times a step key has changed the value, and which way the last
  /// one went: the keypad's readout moves with each step.
  int _nudges = 0;
  bool _nudgeUp = true;

  /// The stored kilograms of the weight cell when it was selected. Typing back
  /// the figure it showed restores this exactly instead of a re-converted
  /// value, so opening a pounds cell never drifts what is stored.
  late double _selectedWeight = _set.weight ?? 0;

  String get _unit => widget.weightUnit;

  @override
  void dispose() {
    _keyboardFocus.dispose();
    super.dispose();
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      widget.onClose();
    } else if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (_hasNext) {
        _next();
      } else {
        widget.onClose();
      }
    } else if (key == LogicalKeyboardKey.backspace) {
      _type('delete');
    } else if (key == LogicalKeyboardKey.delete) {
      _clear();
    } else {
      final digit =
          {
            LogicalKeyboardKey.numpad0: '0',
            LogicalKeyboardKey.numpad1: '1',
            LogicalKeyboardKey.numpad2: '2',
            LogicalKeyboardKey.numpad3: '3',
            LogicalKeyboardKey.numpad4: '4',
            LogicalKeyboardKey.numpad5: '5',
            LogicalKeyboardKey.numpad6: '6',
            LogicalKeyboardKey.numpad7: '7',
            LogicalKeyboardKey.numpad8: '8',
            LogicalKeyboardKey.numpad9: '9',
            LogicalKeyboardKey.numpadDecimal: '.',
          }[key] ??
          event.character ??
          key.keyLabel;
      if (!RegExp(r'^[0-9.]$').hasMatch(digit)) return KeyEventResult.ignored;
      _type(digit);
    }
    return KeyEventResult.handled;
  }

  SetEntry get _set => widget.sets[_index];
  String get _value => switch (_field) {
    _SetField.weight => switch (_set.weight) {
      null => '',
      final weight => formatEntryWeight(weight, _unit),
    },
    _SetField.reps => '${_set.reps}',
    _SetField.rpe => _set.rpe?.toString() ?? '',
  };

  void _select(int index, _SetField field) => setState(() {
    _index = index;
    _field = field;
    _selectedWeight = _set.weight ?? 0;
    _input = _value;
    _replace = true;
    _keyboardFocus.requestFocus();
    widget.onEditingChanged();
    widget.onSelectionChanged(index);
  });

  void _publish() {
    // Clearing reps sets them to zero. Clearing weight or RPE removes the
    // value. Reps and RPE are always integral. Weight is typed in the display
    // unit and stored in kilograms.
    final value = double.tryParse(_input) ?? 0;
    final updated = SetEntry(
      weight:
          _field != _SetField.weight
              ? _set.weight
              : _input.isEmpty
              ? null
              : kilogramsFromEntry(value, _unit, original: _selectedWeight),
      reps: _field == _SetField.reps ? value.toInt() : _set.reps,
      previous: _set.previous,
      annotation: _set.annotation,
      rpe:
          _field == _SetField.rpe
              ? (_input.isEmpty ? null : value.toInt())
              : _set.rpe,
      pending: _set.pending,
      next: _set.next,
    );
    widget.sets[_index] = updated;
    widget.onEdited(_index);
    if (_field == _SetField.rpe) {
      widget.onRpeChanged?.call(_index, updated.rpe);
    } else {
      widget.onChanged(_index, updated.weight, updated.reps);
    }
    widget.onEditingChanged();
  }

  void _type(String key) => setState(() {
    if (key == '.' && _field != _SetField.weight) return;
    var next = _replace ? '' : _input;
    if (key == 'delete') {
      next =
          _replace || _input.isEmpty
              ? ''
              : _input.substring(0, _input.length - 1);
    } else if (key == '.') {
      if (next.contains('.')) return;
      next = next.isEmpty ? '0.' : '$next.';
    } else {
      next = next == '0' ? key : '$next$key';
    }
    final value = double.tryParse(next) ?? 0;
    if (_field == _SetField.rpe) {
      // A rating is one figure, so the next key typed is a new one rather
      // than a second digit, except in 10.
      if (value > 10) next = key;
      if (key != 'delete' && (double.tryParse(next) ?? 0) < 1) return;
    } else if (next.length > 6 || value > 999) {
      return;
    }
    if (next.contains('.') && next.split('.').last.length > 2) return;
    _input = next;
    _replace = false;
    _publish();
  });

  void _clear() => setState(() {
    _input = '';
    _replace = true;
    _publish();
  });

  void _adjust(double delta) => setState(() {
    _nudges++;
    _nudgeUp = delta > 0;
    _input = switch (_field) {
      // Step from the figure on screen, so 226 + 5 reads 231, not 230.97.
      _SetField.weight => formatEntryValue(
        (roundShownWeight(kilogramsToUnit(_set.weight ?? 0, _unit), _unit) +
                delta)
            .clamp(0, 999)
            .toDouble(),
      ),
      _SetField.reps => '${(_set.reps + delta.toInt()).clamp(0, 999)}',
      _SetField.rpe => '${_steppedRpe(delta.toInt())}',
    };
    _replace = true;
    _publish();
  });

  /// The first step on a set with no rating fills in the last one given above
  /// it, the likeliest answer, or 8; the next ones move from there.
  int _steppedRpe(int delta) {
    if (_set.rpe case final rpe?) return (rpe + delta).clamp(1, 10);
    for (var i = _index - 1; i >= 0; i--) {
      if (widget.sets[i].rpe case final rpe?) return rpe;
    }
    return 8;
  }

  bool get _ratesSets =>
      widget.onRpeChanged != null &&
      (widget.ratesSets || widget.sets.any((set) => set.rpe != null));

  /// Where *Next* goes: across the set, then to the next one's weight. Null
  /// on the last field.
  (int, _SetField)? get _following => switch (_field) {
    _SetField.weight => (_index, _SetField.reps),
    _SetField.reps when _ratesSets => (_index, _SetField.rpe),
    _ when _index + 1 < widget.sets.length => (_index + 1, _SetField.weight),
    _ => null,
  };

  void _next() {
    if (_following case (final index, final field)) _select(index, field);
  }

  bool get _hasNext => _following != null;

  void _copy() {
    if (_index + 1 >= widget.sets.length) return;
    final source = _set;
    final target = widget.sets[_index + 1];
    widget.sets[_index + 1] = SetEntry(
      weight: source.weight,
      reps: source.reps,
      rpe: source.rpe,
      previous: target.previous,
      annotation: target.annotation,
    );
    widget.onChanged(_index + 1, source.weight, source.reps);
    widget.onRpeChanged?.call(_index + 1, source.rpe);
    _select(_index + 1, _SetField.weight);
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _keyboardFocus,
    autofocus: true,
    onKeyEvent: _handleKey,
    child: SafeArea(
      top: false,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final keyHeight = _keyHeight(context);
          // Measured on weight's labels, the widest, so the keys hold still
          // while the steps follow the selected field.
          final minimumKeyWidth = [
            48.0,
            for (final step in _weightSteps)
              readableTextWidth(
                    context,
                    '−${formatEntryValue(step)}',
                    Theme.of(context).textTheme.labelLarge!,
                  ) +
                  8,
          ].reduce(math.max);
          final width = math.max(
            math.min(constraints.maxWidth, 680.0),
            5 * minimumKeyWidth + 4 * _kKeyGap + 2 * _kKeypadPadding,
          );
          final screen = MediaQuery.sizeOf(context).height;
          final bottom = MediaQuery.paddingOf(context).bottom;
          return SizedBox(
            height: math.min(_keypadHeight(context), screen * .6 - bottom),
            child: SingleChildScrollView(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: ConstrainedBox(
                  constraints: BoxConstraints(minWidth: constraints.maxWidth),
                  child: Center(
                    child: SizedBox(
                      width: width,
                      child: Column(
                        children: [
                          _header(
                            context,
                            columnWidth:
                                (width - 2 * _kKeypadPadding - 4 * _kKeyGap) /
                                5,
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(
                              _kKeypadPadding,
                              0,
                              _kKeypadPadding,
                              _kKeypadPadding,
                            ),
                            child: _grid(context, keyHeight),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    ),
  );

  String get _fieldLabel => switch (_field) {
    _SetField.weight => weightFieldLabel(_unit),
    _SetField.reps => widget.isTimed ? 'Seconds' : 'Reps',
    _SetField.rpe => 'RPE (1–10)',
  };

  /// Names what the keys are editing above the value at a readable size,
  /// plus the one action that targets another set and so reads better as a
  /// sentence than as a key. A done tick closes the keypad from the top right,
  /// centred over the action column beneath it.
  Widget _header(BuildContext context, {required double columnWidth}) {
    final style = Theme.of(context).textTheme.labelLarge!;
    final hasNextSet = _index + 1 < widget.sets.length;
    return SizedBox(
      height: _headerHeight(context),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          0,
          _kKeypadPadding,
          0,
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: 'Set ${_index + 1}',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: textPrimaryColor(context),
                          ),
                        ),
                        TextSpan(text: '  ·  $_fieldLabel'),
                      ],
                    ),
                    maxLines: _headerLabelLines(context),
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelMedium!.copyWith(
                      fontWeight: FontWeight.w500,
                      color: textSecondaryColor(context),
                    ),
                  ),
                  // The cell is the live region; reading this too would
                  // announce every keystroke twice.
                  ExcludeSemantics(
                    child: _HeaderValue(
                      value: _input,
                      replace: _replace && _input.isNotEmpty,
                      nudges: _nudges,
                      nudgeUp: _nudgeUp,
                    ),
                  ),
                ],
              ),
            ),
            if (hasNextSet && _compactCopy(context))
              // Large text leaves the label no room beside a worded button,
              // so Copy keeps its glyph and its name.
              Tooltip(
                message: 'Copy to set ${_index + 2}',
                excludeFromSemantics: true,
                child: TextButton(
                  onPressed: _withHaptic(_copy),
                  style: TextButton.styleFrom(
                    foregroundColor: accentColor(context),
                    minimumSize: const Size(48, 48),
                    padding: EdgeInsets.zero,
                    shape: const RoundedRectangleBorder(
                      borderRadius: AppRadius.button,
                    ),
                  ),
                  child: Semantics(
                    label: 'Copy to set ${_index + 2}',
                    excludeSemantics: true,
                    child: const Icon(LucideIcons.copy, size: 18),
                  ),
                ),
              )
            else if (hasNextSet)
              TextButton.icon(
                onPressed: _withHaptic(_copy),
                style: TextButton.styleFrom(
                  foregroundColor: accentColor(context),
                  minimumSize: const Size(48, 40),
                  // Its own padding is the gap before the tick, so the set
                  // and field label keep room on a ~380dp phone.
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                  ),
                  shape: const RoundedRectangleBorder(
                    borderRadius: AppRadius.button,
                  ),
                  textStyle: style.copyWith(fontWeight: FontWeight.w600),
                ),
                icon: const Icon(LucideIcons.copy, size: 18),
                label: Text('Copy to set ${_index + 2}'),
              ),
            SizedBox(
              width: columnWidth,
              height: 48,
              child: Tooltip(
                message: 'Close keypad',
                excludeFromSemantics: true,
                child: Semantics(
                  label: 'Close keypad',
                  button: true,
                  excludeSemantics: true,
                  onTap: widget.onClose,
                  // A bare tick on the tray, not a key: it reads as done
                  // rather than as one more value to type.
                  child: TextButton(
                    onPressed: _withHaptic(widget.onClose),
                    style: TextButton.styleFrom(
                      foregroundColor: accentColor(context),
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(48, 48),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: const RoundedRectangleBorder(
                        borderRadius: AppRadius.button,
                      ),
                    ),
                    child: const Icon(LucideIcons.check, size: 24),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Five equal columns: adjustments, three digit columns, then actions. The
  /// action column spans rows so the key pressed most after typing, Next, is
  /// also the largest one.
  Widget _grid(BuildContext context, double keyHeight) {
    double span(int rows) => rows * keyHeight + (rows - 1) * _kKeyGap;
    Widget column(List<(int, Widget)> keys) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < keys.length; i++) ...[
            if (i > 0) const SizedBox(height: _kKeyGap),
            SizedBox(height: span(keys[i].$1), child: keys[i].$2),
          ],
        ],
      ),
    );
    final hasRpe = widget.onRpeChanged != null;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        column([
          for (final delta in _adjustments)
            (4 ~/ _adjustments.length, _incrementKey(context, delta)),
        ]),
        for (final keys in const [
          ['1', '4', '7', '.'],
          ['2', '5', '8', '0'],
          ['3', '6', '9', 'delete'],
        ]) ...[
          const SizedBox(width: _kKeyGap),
          column([for (final key in keys) (1, _digitKey(context, key))]),
        ],
        const SizedBox(width: _kKeyGap),
        column([
          if (hasRpe)
            (
              1,
              _key(
                context,
                tone:
                    _field == _SetField.rpe
                        ? _KeyTone.selected
                        : _KeyTone.action,
                onPressed: () => _select(_index, _SetField.rpe),
                selected: _field == _SetField.rpe,
                child: const _KeyLabel('RPE'),
              ),
            ),
          (
            hasRpe ? 2 : 3,
            _key(
              context,
              tone: _KeyTone.primary,
              onPressed: _hasNext ? _next : widget.onClose,
              semanticLabel: _hasNext ? 'Next' : 'Done',
              semanticHint: switch (_following?.$2) {
                _SetField.reps =>
                  widget.isTimed ? 'Moves to seconds' : 'Moves to reps',
                _SetField.rpe => 'Moves to RPE',
                _SetField.weight => 'Moves to the next set',
                null => 'Closes the keypad',
              },
              child: _KeyLabel(_hasNext ? 'Next' : 'Done'),
            ),
          ),
          // The header's tick already closes the keypad, so where a host can
          // show plates this key does that instead, for the set in edit
          // whichever of its fields has the keys.
          if (widget.onPlates case final onPlates?)
            (
              1,
              _key(
                context,
                tone: _KeyTone.action,
                onPressed: () => onPlates(_index, _set.weight ?? 0),
                semanticLabel: 'Plates',
                semanticHint: 'Shows the plates for this set',
                child: const _KeyLabel('Plates'),
              ),
            )
          else
            (
              1,
              Semantics(
                label: 'Hide keypad',
                button: true,
                excludeSemantics: true,
                onTap: widget.onClose,
                child: _key(
                  context,
                  tone: _KeyTone.action,
                  onPressed: widget.onClose,
                  child: const Icon(LucideIcons.chevronDown, size: 24),
                ),
              ),
            ),
        ]),
      ],
    );
  }

  /// Weight's two steps, the one to reach for first: the exercise's own when
  /// its plan has one, backed by the unit's larger step. A step set in the
  /// other unit isn't a round figure in this one, so it gives way to the
  /// unit's own.
  List<double> get _weightSteps {
    final (:large, :small) = weightSteps(_unit);
    final own = kilogramsToUnit(widget.stepKg ?? 0, _unit);
    final shown = roundShownWeight(own, _unit);
    return own <= 0 || shown == large || (own - shown).abs() > 0.005
        ? [large, small]
        : [shown, large];
  }

  /// The adjustment column, top to bottom, up before down. Reps and RPE step
  /// by one, on two double-height keys; a hold also steps by five seconds.
  List<double> get _adjustments => [
    for (final step in switch (_field) {
      _SetField.weight => _weightSteps,
      _SetField.reps => widget.isTimed ? const [5.0, 1.0] : const [1.0],
      _SetField.rpe => const [1.0],
    }) ...[step, -step],
  ];

  Widget _incrementKey(BuildContext context, double delta) {
    final label = '${delta < 0 ? '−' : '+'}${formatEntryValue(delta.abs())}';
    final noun = switch (_field) {
      _SetField.weight => weightUnitSpoken(_unit),
      _SetField.reps => widget.isTimed ? 'seconds' : 'reps',
      _SetField.rpe => 'RPE',
    };
    return _key(
      context,
      // The first pair is the step to reach for.
      tone:
          delta.abs() == _adjustments.first
              ? _KeyTone.emphasized
              : _KeyTone.action,
      onPressed: () => _adjust(delta),
      semanticLabel: '$label $noun',
      child: Text(label),
    );
  }

  Widget _digitKey(BuildContext context, String key) {
    // RPE is a whole number, so the decimal point's key is its one rating
    // with two digits.
    if (key == '.' && _field == _SetField.rpe) key = '10';
    final isDelete = key == 'delete';
    final enabled = key != '.' || _field == _SetField.weight;
    return _key(
      context,
      tone: _KeyTone.digit,
      onPressed: enabled ? () => _type(key) : null,
      onLongPress: isDelete ? _clear : null,
      semanticLabel:
          isDelete
              ? 'Delete digit'
              : key == '.'
              ? 'Decimal point'
              : null,
      semanticHint: isDelete ? 'Long press to clear' : null,
      child: isDelete ? const Icon(LucideIcons.delete, size: 20) : Text(key),
    );
  }

  VoidCallback? _withHaptic(VoidCallback? action) =>
      action == null
          ? null
          : () {
            HapticFeedback.selectionClick();
            action();
          };

  Widget _key(
    BuildContext context, {
    required _KeyTone tone,
    required VoidCallback? onPressed,
    VoidCallback? onLongPress,
    required Widget child,
    String? semanticLabel,
    String? semanticHint,
    bool? selected,
  }) {
    final textTheme = Theme.of(context).textTheme;
    final (ground, ink) = switch (tone) {
      _KeyTone.primary => (accentFillColor(context), onAccentColor(context)),
      _KeyTone.selected => (
        accentMutedColor(context),
        textPrimaryColor(context),
      ),
      _KeyTone.emphasized => (_keyColor(context), accentColor(context)),
      _KeyTone.digit ||
      _KeyTone.action => (_keyColor(context), textPrimaryColor(context)),
    };
    return PressGive(
      enabled: onPressed != null,
      scale: AppMotion.keyScale,
      child: TextButton(
        onPressed: _withHaptic(onPressed),
        onLongPress:
            onLongPress == null
                ? null
                : () {
                  HapticFeedback.mediumImpact();
                  onLongPress();
                },
        style: TextButton.styleFrom(
          padding: EdgeInsets.zero,
          minimumSize: const Size(48, 48),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          backgroundColor: ground,
          foregroundColor: ink,
          // A disabled key sinks into the tray instead of fading in place.
          disabledBackgroundColor: _keypadTrayColor(context),
          disabledForegroundColor: textSecondaryColor(context),
          side:
              onPressed == null
                  ? BorderSide(color: hairlineColor(context))
                  : BorderSide.none,
          shape: const RoundedRectangleBorder(borderRadius: AppRadius.button),
          textStyle:
              tone == _KeyTone.digit
                  ? textTheme.headlineSmall!.copyWith(
                    fontSize: AppFontSize.displaySmall,
                    fontWeight: FontWeight.w500,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  )
                  : textTheme.titleMedium!.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
        ),
        // The name goes on the key's own node, in place of its glyphs, so a key
        // is read once as one button.
        child:
            semanticLabel == null && selected == null
                ? child
                : Semantics(
                  label: semanticLabel,
                  hint: semanticHint,
                  selected: selected,
                  excludeSemantics: semanticLabel != null,
                  child: child,
                ),
      ),
    );
  }
}

enum _KeyTone { digit, action, emphasized, selected, primary }

/// The keys always sit one step above the tray: dark mode puts lifted keys on
/// the black page ground, light mode puts white keys on a control-grey tray.
Color _keypadTrayColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
        ? backgroundColor(context)
        : controlFillColor(context);

Color _keyColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
        ? controlFillColor(context)
        : surfaceColor(context);

/// Action labels stay on one line; at extreme text sizes they shrink to fit
/// the key rather than breaking a word in half.
class _KeyLabel extends StatelessWidget {
  final String text;
  const _KeyLabel(this.text);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xxs),
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(text, maxLines: 1, softWrap: false),
    ),
  );
}

const double _kKeyGap = 6;
const double _kKeypadPadding = 8;
const double _kHeaderValueSize = AppFontSize.displayMedium;

/// Keys are wider than tall on a phone; they grow with short screens' floor of
/// 48dp and with the text scale so a scaled label never clips.
double _keyHeight(BuildContext context) => math.max(
  (MediaQuery.sizeOf(context).height * .065).clamp(48.0, 56.0),
  MediaQuery.textScalerOf(context).scale(AppFontSize.displaySmall) + 24,
);

/// The keypad header's name for the field in edit may take two lines once the
/// text is large, instead of being cut off at one.
int _headerLabelLines(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(1) >= 1.3 ? 2 : 1;

/// Whether Copy to the next set shows as its glyph alone, to leave the
/// header's label the room it needs.
bool _compactCopy(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(1) >= 1.3;

/// A 12px label over the 28px value, with room for the replace underline.
double _headerHeight(BuildContext context) {
  final scaler = MediaQuery.textScalerOf(context);
  return math.max(
    64.0,
    _headerLabelLines(context) * scaler.scale(AppFontSize.labelMedium) * 1.25 +
        scaler.scale(_kHeaderValueSize) * 1.2 +
        14,
  );
}

double _keypadHeight(BuildContext context) =>
    _headerHeight(context) +
    4 * _keyHeight(context) +
    3 * _kKeyGap +
    _kKeypadPadding;

/// The whole sheet, bottom safe area included: what a list has to leave free.
double _keypadSheetHeight(BuildContext context) {
  final bottom = MediaQuery.paddingOf(context).bottom;
  return math.min(
        _keypadHeight(context),
        MediaQuery.sizeOf(context).height * .6 - bottom,
      ) +
      bottom;
}

/// Selection and cursor stay in the original row while the custom keyboard edits.
class _EntryValue extends StatefulWidget {
  final String value;
  final bool active;
  final TextStyle style;
  const _EntryValue({
    required this.value,
    required this.active,
    required this.style,
  });
  @override
  State<_EntryValue> createState() => _EntryValueState();
}

class _EntryValueState extends State<_EntryValue> {
  Timer? _timer;
  bool _visible = true;
  @override
  void initState() {
    super.initState();
    _updateCursor();
  }

  @override
  void didUpdateWidget(_EntryValue oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active || oldWidget.value != widget.value) {
      _updateCursor();
    }
  }

  void _updateCursor() {
    _timer?.cancel();
    _visible = true;
    if (widget.active && widget.value.isEmpty) {
      _timer = Timer.periodic(const Duration(milliseconds: 500), (_) {
        if (mounted) setState(() => _visible = !_visible);
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.active && widget.value.isEmpty) {
      return SizedBox(
        width: 2,
        height: widget.style.fontSize ?? AppFontSize.headlineMedium,
        child: ColoredBox(
          color: _visible ? accentColor(context) : Colors.transparent,
        ),
      );
    }
    return Text(
      widget.value.isEmpty ? '—' : widget.value,
      softWrap: false,
      style: widget.style,
    );
  }
}

/// The value being edited, large enough to read at arm's length. An accent
/// underline says the next digit replaces it rather than appending.
///
/// A step key moves the value the way it went: it comes up from below for a
/// plus and down from above for a minus, and settles on [AppMotion.spring].
/// [nudges] counts the steps, so each one plays; typed digits land at once.
class _HeaderValue extends StatelessWidget {
  final String value;
  final bool replace;
  final int nudges;
  final bool nudgeUp;
  const _HeaderValue({
    required this.value,
    required this.replace,
    this.nudges = 0,
    this.nudgeUp = true,
  });

  @override
  Widget build(BuildContext context) {
    final readout = _readout(context);
    if (nudges == 0 || MediaQuery.disableAnimationsOf(context)) return readout;
    return TweenAnimationBuilder<double>(
      key: ValueKey(nudges),
      tween: Tween(begin: nudgeUp ? AppMotion.lift : -AppMotion.lift, end: 0),
      duration: AppMotion.standard,
      curve: AppMotion.spring,
      builder:
          (context, offset, child) =>
              Transform.translate(offset: Offset(0, offset), child: child),
      child: readout,
    );
  }

  Widget _readout(BuildContext context) => Container(
    padding: const EdgeInsets.only(bottom: 1),
    decoration: BoxDecoration(
      border: Border(
        bottom: BorderSide(
          color: replace ? accentColor(context) : Colors.transparent,
          width: 2,
        ),
      ),
    ),
    child: _EntryValue(
      value: value,
      active: true,
      style: AppTypography.figures(
        fontSize: _kHeaderValueSize,
        fontWeight: FontWeight.w700,
        color: textPrimaryColor(context),
        height: 1.2,
      ),
    ),
  );
}
