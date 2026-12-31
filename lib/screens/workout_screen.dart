import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:provider/provider.dart';

import '../data/plan_colors.dart';
import '../models/workout_plan.dart';
import '../navigation/app_navigation_observer.dart';
import '../navigation/workout_destination.dart';
import '../providers/settings_provider.dart';
import '../providers/training_block_provider.dart';
import '../providers/workout_controller.dart';
import '../providers/workout_plan_provider.dart';
import '../providers/workout_session_provider.dart';
import '../services/hive_service.dart';
import '../services/workout_today.dart';
import '../theme/spacing.dart';
import '../utils/format.dart';
import '../utils/haptics.dart';
import '../widgets/app_header.dart';
import '../widgets/plan_theme.dart';
import '../widgets/workout/plan_pager.dart';
import '../widgets/workout/plan_swipe_region.dart';
import '../widgets/workout/set_entry_table.dart';
import '../widgets/workout/training_block_strip.dart';
import '../widgets/workout/workout_confirm_dialogs.dart';
import '../widgets/workout/workout_header.dart';
import '../widgets/workout/workout_header_actions.dart';
import '../widgets/workout/workout_plan_page.dart';

class WorkoutScreen extends StatefulWidget {
  final WorkoutPlan plan;
  final int planIndex;
  final WorkoutDestination? destination;
  final bool showLogConfirmationOnOpen;

  /// Set when opened with Home's *Start workout*: the session clock starts
  /// once the workout is on screen.
  final bool startTimerOnOpen;

  /// Set when opened from Home's Next up card; the plan name flies in.
  final String? heroTag;

  const WorkoutScreen({
    super.key,
    required this.plan,
    required this.planIndex,
    this.destination,
    this.showLogConfirmationOnOpen = false,
    this.startTimerOnOpen = false,
    this.heroTag,
  });

  @override
  State<WorkoutScreen> createState() => _WorkoutScreenState();
}

/// The workout screen: the plans of the split as pages of one book.
///
/// Each plan's workout is a [WorkoutPlanPage], built before it is seen as
/// the neighbour a swipe will bring in, and kept once built. A horizontal
/// drag carries the pages with the finger, so the next plan's log comes in
/// as the current one goes, and the plan tabs' underline travels with them;
/// let go, they settle on the hand's speed ([PlanPager]). The header and
/// the week bar hold still and show the current plan, which a settle makes
/// the one it is heading for: its name and clock cross over in place, and
/// the header takes on its colour. A plan swiped away saves its edits in
/// the background; if that save fails, the pager goes back to it, with its
/// error on show.
class _WorkoutScreenState extends State<WorkoutScreen>
    with
        SingleTickerProviderStateMixin,
        WidgetsBindingObserver,
        AppRouteParticipant<WorkoutScreen>
    implements WorkoutNavigationTarget {
  @override
  Future<void> leaveRoute() => _handleBack();

  @override
  WorkoutNavigationTarget get workoutTarget => this;

  @override
  bool displaysSession(String sessionId) {
    final c = _workout;
    return c.weeks.isNotEmpty &&
        c.savedSessionForWeek(c.currentWeek)?.id == sessionId;
  }

  @override
  bool get canHandleNotification =>
      mounted &&
      !_workout.isSaving &&
      !_workout.isNavigating &&
      _workout.timerAction == null;

  @override
  Future<bool> handleNotification({
    required bool requestLogConfirmation,
  }) async {
    if (!canHandleNotification) return false;
    final page = _pages[_currentKey]?.currentState;
    // A page built this frame can't ask yet; the request waits for it.
    if (page == null) return false;
    if (requestLogConfirmation) await page.stopWorkout();
    return true;
  }

  /// How far the pages have been carried from the current plan, in pages:
  /// positive toward the next plan.
  late final AnimationController _offset = AnimationController.unbounded(
    vsync: this,
  );

  /// The underline's offset: [_offset], stretched over the tabs between a
  /// plan left and the one chosen when a tab further than one away was
  /// tapped, as the pages travel only the last page of the way.
  late final Animation<double> _markOffset = _offset.drive(_Stretch(this));
  int _markStretch = 1;

  /// The plan on show, as the key its workout is kept by.
  late Object _currentKey;
  late final Object _initialKey;

  /// Every plan's workout and page, once built, by plan key.
  final Map<Object, WorkoutController> _workouts = {};
  final Map<Object, WorkoutPlan> _plans = {};
  final Map<Object, GlobalKey<WorkoutPlanPageState>> _pages = {};
  final Map<Object, ValueNotifier<bool>> _shown = {};
  final Map<Object, (int?, Widget)> _pageWidgets = {};

  /// The page a switch to a plan more than one away left, drawn on the side
  /// it went to in place of the real neighbour there until the pages settle,
  /// and which side that is.
  Object? _leftBehind;
  int _leftSide = 0;

  WorkoutSessionProvider? _sessionProvider;
  TrainingBlockProvider? _training;
  WorkoutPlanProvider? _planProvider;

  /// Whether a drag is carrying the pages.
  bool _dragging = false;
  double _dragFrom = 0;

  bool _neighboursScheduled = false;
  bool _neighboursAllowed = false;
  bool _refreshScheduled = false;

  WorkoutController get _workout => _workouts[_currentKey]!;

  /// Whether [workout] reads a training store of its own: the app's shared
  /// one holds another split, or there is none.
  bool _ownsTraining(WorkoutController workout) =>
      !identical(workout.training, _training);

  /// The plans of the split this screen was opened in, for the tabs and the
  /// swipe.
  List<WorkoutPlan> get _splitPlans =>
      _plansOfSplit(context.read<WorkoutPlanProvider>().plans);

  /// The provider's [active] plans, or this split's own once another split has
  /// become the active one, so the tabs stay the workout's. Read once per
  /// change of the provider's list.
  List<WorkoutPlan> _plansOfSplit(List<WorkoutPlan> active) {
    final splitId = widget.plan.splitId;
    if (splitId == null || active.any((plan) => plan.splitId == splitId)) {
      return active;
    }
    if (!identical(active, _otherPlans)) {
      _otherPlans = active;
      _ownPlans = HiveService.getPlans(splitId: splitId);
    }
    return _ownPlans;
  }

  List<WorkoutPlan>? _otherPlans;
  List<WorkoutPlan> _ownPlans = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sessionProvider =
        context.read<WorkoutSessionProvider>()..addListener(_sessionsChanged);
    _training = context.read<TrainingBlockProvider?>();
    _planProvider =
        context.read<WorkoutPlanProvider>()..addListener(_plansChanged);
    _initialKey = _currentKey = _keyOf(widget.plan);
    _build(widget.plan, destination: widget.destination);
    // The header's week bar comes from the page, which exists from the
    // first frame on.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_neighboursScheduled) return;
    _neighboursScheduled = true;
    // The neighbours are built once the page has arrived, so building them
    // never costs the push a frame; a swipe before then builds them first.
    final arrival = ModalRoute.of(context)?.animation;
    void allow() {
      if (!mounted) return;
      _neighboursAllowed = true;
      _ensureWindow();
    }

    if (arrival == null || arrival.isCompleted) {
      WidgetsBinding.instance.addPostFrameCallback((_) => allow());
    } else {
      void arrived(AnimationStatus status) {
        if (!status.isCompleted) return;
        arrival.removeStatusListener(arrived);
        allow();
      }

      arrival.addStatusListener(arrived);
    }
  }

  /// The app is leaving the screen, and Android may end it there. A set still
  /// being typed is saved as far as it has got; the keypad stays open, and the
  /// set is marked done when it closes, as ever.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.hidden &&
        state != AppLifecycleState.paused) {
      return;
    }
    for (final workout in _workouts.values) {
      if (workout.hasUnsavedChanges) unawaited(workout.autoSave());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // The pages have gone first; their workouts go with the screen.
    _sessionProvider?.removeListener(_sessionsChanged);
    _planProvider?.removeListener(_plansChanged);
    _settlingDown?.cancel();
    for (final workout in _workouts.values) {
      workout.dispose();
    }
    for (final shown in _shown.values) {
      shown.dispose();
    }
    _offset.dispose();
    super.dispose();
  }

  static Object _keyOf(WorkoutPlan plan) => plan.id ?? plan.key ?? plan;

  static bool _matches(WorkoutPlan plan, Object key) =>
      identical(plan, key) ||
      (plan.id != null && plan.id == key) ||
      (plan.key != null && plan.key == key);

  int _indexOf(List<WorkoutPlan> plans, Object key) =>
      plans.indexWhere((plan) => _matches(plan, key));

  /// The key [plan]'s workout is kept by, if it has one.
  Object? _builtKeyOf(WorkoutPlan plan) {
    for (final key in _workouts.keys) {
      if (_matches(plan, key)) return key;
    }
    return null;
  }

  BuildContext _contextOf(Object key) => _pages[key]?.currentContext ?? context;

  /// Builds [plan]'s workout and page, unless they are built already.
  Object _build(WorkoutPlan plan, {WorkoutDestination? destination}) {
    final existing = _builtKeyOf(plan);
    if (existing != null) return existing;
    final key = _keyOf(plan);
    final workout = WorkoutController(
      plan: plan,
      destination: destination,
      weightUnit: () => SettingsProvider.unitOf(context, listen: false),
      provided: _training,
      sessions: () => context.read<WorkoutSessionProvider>(),
      showMessage: (message) {
        if (!mounted) return;
        ScaffoldMessenger.of(
          _contextOf(key),
        ).showSnackBar(SnackBar(content: Text(message)));
      },
      confirmPauseOther:
          (conflict) => WorkoutConfirmDialogs.pauseOtherAndStart(
            _contextOf(key),
            conflict,
          ),
      onDeletedElsewhere: () => _closeDeleted(key),
    )..addListener(_workoutChanged);
    _workouts[key] = workout;
    if (_replayed) _replayedBefore.add(key);
    _plans[key] = plan;
    _pages[key] = GlobalKey<WorkoutPlanPageState>();
    _shown[key] = ValueNotifier(key == _currentKey);
    return key;
  }

  /// Builds the current plan's neighbours, so a swipe finds them there,
  /// then the plans further off, so a tab tap does.
  void _ensureWindow() {
    if (!mounted || !_neighboursAllowed) return;
    final plans = _splitPlans;
    final index = _indexOf(plans, _currentKey);
    if (index < 0) return;
    var built = false;
    for (final at in [index - 1, index + 1]) {
      if (at < 0 || at >= plans.length) continue;
      if (_builtKeyOf(plans[at]) != null) continue;
      _build(plans[at]);
      built = true;
    }
    if (built) setState(() {});
    _warmSoon(nudge: true);
  }

  /// The nearest plan further off than a neighbour whose page isn't built,
  /// while fewer than [PlanPager.kept] are.
  WorkoutPlan? _nextToWarm() {
    if (_workouts.length >= PlanPager.kept) return null;
    final plans = _splitPlans;
    final index = _indexOf(plans, _currentKey);
    if (index < 0) return null;
    for (var away = 2; away < plans.length; away++) {
      for (final at in [index + away, index - away]) {
        if (at < 0 || at >= plans.length) continue;
        if (_builtKeyOf(plans[at]) == null) return plans[at];
      }
    }
    return null;
  }

  bool _warmScheduled = false;

  /// True while a log is being scrolled.
  bool _scrolling = false;

  /// The next piece of work for a quiet frame, if there is any: a page off
  /// show catching up with its workout, nearest first, else the page of a
  /// plan further off being built.
  VoidCallback? _quietWork() {
    final plans = _splitPlans;
    final index = _indexOf(plans, _currentKey);
    Object? behind;
    var nearest = plans.length + 1;
    for (final key in _workouts.keys) {
      if (key == _currentKey || !_needsFreshening(key)) continue;
      final at = _indexOf(plans, key);
      final away = at < 0 || index < 0 ? plans.length : (at - index).abs();
      if (away < nearest) {
        nearest = away;
        behind = key;
      }
    }
    if (behind != null) return () => _freshen(behind!);
    final plan = _nextToWarm();
    if (plan == null) return null;
    return () {
      _build(plan);
      setState(() {});
    };
  }

  /// A page that has never read its progress needs to once; one that has
  /// only fallen behind waits until its workouts have stopped changing, so
  /// a burst of changes (a sync applying rows) rebuilds it once, not once
  /// per change.
  bool _needsFreshening(Object key) {
    final page = _pages[key]?.currentState;
    if (page != null && !page.replayed) return true;
    return _settledDown &&
        (_stale.contains(key) ||
            _stalePreviews.contains(key) ||
            (page?.needsFreshening ?? false));
  }

  /// False for a moment after a workout off show last changed.
  bool _settledDown = true;
  Timer? _settlingDown;

  /// A workout off show changed: its page catches up once they have been
  /// still for a moment.
  void _fellBehind() {
    _settledDown = false;
    _settlingDown?.cancel();
    _settlingDown = Timer(PlanPager.catchUpAfter, () {
      _settledDown = true;
      _warmSoon(nudge: true);
    });
  }

  /// The replay of training progress the pages share. Progress is replayed
  /// for the whole account, so the first page's replay serves every plan: a
  /// page built since has read what it left, and one built before reads it
  /// now. Each page replaying for itself reloaded the shared training store
  /// once per page, and every workout listening to it rebuilt its log each
  /// time.
  Future<bool>? _replay;
  bool _replayed = false;

  /// The pages built after the shared replay finished.
  final Set<Object> _replayedBefore = {};

  Future<bool> _replayFor(Object key, {required bool again}) async {
    final workout = _workouts[key]!;
    // A workout with its own training store has its own to reload.
    if (_ownsTraining(workout)) return workout.replayProgress();
    final shared = again ? null : _replay;
    if (shared == null) {
      final run = workout.replayProgress();
      _replay = run;
      try {
        final replayed = await run;
        if (identical(_replay, run)) _replayed = replayed;
        return replayed;
      } catch (_) {
        // The next page to ask replays for itself.
        if (identical(_replay, run)) _replay = null;
        rethrow;
      }
    }
    var replayed = false;
    try {
      replayed = await shared;
    } catch (_) {}
    // The active split may have changed meanwhile, and the workout with it
    // moved to a store of its own.
    if (!replayed || _ownsTraining(workout)) return workout.replayProgress();
    return _replayedBefore.remove(key) || workout.adoptReplay();
  }

  /// Does the pages' background work one piece a frame, and only in a quiet
  /// moment: pages off show catch up with their workouts, and the pages of
  /// plans further off are built, so neither a swipe nor a tap on a far tab
  /// pays for it on the frame the pages start to move. [nudge] asks for a
  /// frame to do it in; without it the next frame anything else draws will
  /// do.
  void _warmSoon({bool nudge = false}) {
    if (!mounted || !_neighboursAllowed || _quietWork() == null) return;
    if (nudge) WidgetsBinding.instance.scheduleFrame();
    if (_warmScheduled) return;
    _warmScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _warmScheduled = false;
      if (mounted) _warm();
    });
  }

  void _warm() {
    final work = _quietWork();
    if (work == null) return;
    // Something is moving: wait for it, a frame at a time.
    if (_dragging ||
        _scrolling ||
        _offset.isAnimating ||
        SchedulerBinding.instance.transientCallbackCount > 0) {
      return _warmSoon();
    }
    work();
    _warmSoon(nudge: true);
  }

  /// Plans whose saved sessions changed while they were off show, where
  /// each workout has its own training store to reload.
  final Set<Object> _stale = {};

  /// Plans whose previews of weeks not yet saved may be out of date: the
  /// plans or their programs changed. (A change to the blocks or the saved
  /// sessions reaches each workout through the training store.)
  final Set<Object> _stalePreviews = {};

  /// Saved sessions changed. A set only saves its own unfinished workout, so
  /// that one row is taken in and no history is read. For any other change,
  /// workouts on one training store reload it once and all hear it; without
  /// one, the plan on show reloads now and the rest as they catch up. Their
  /// pages catch up in quiet frames, or at the latest as they are about to be
  /// seen: reloading and rebuilding every log on one frame is what this avoids.
  void _sessionsChanged() {
    final store = _training;
    final draft = _sessionProvider?.changedDraft;
    if (store != null) {
      final own = _workouts.values.where(_ownsTraining).toList();
      _takeIn(store, draft);
      for (final workout in own) {
        // Unless that reload has just brought it back to the shared store.
        if (_ownsTraining(workout)) _takeIn(workout.training, draft);
      }
    } else {
      _stale.addAll(_workouts.keys);
      _freshen(_currentKey);
    }
    _fellBehind();
  }

  /// Brings [store] up to date with the unfinished workout [draft], or with
  /// any change when null.
  void _takeIn(TrainingBlockProvider store, String? draft) {
    if (draft != null) {
      final splitId = HiveService.getSessionById(draft)?.splitId;
      // Another split's workout, which this store never holds.
      if (splitId != null && splitId != store.splitId) return;
      if (store.adoptDraft(draft)) {
        for (final workout in _workouts.values) {
          if (identical(workout.training, store)) workout.draftSaved(draft);
        }
        return;
      }
    }
    store.reload();
  }

  /// The plans changed: a program saved for every plan changes what the
  /// pages off show preview.
  void _plansChanged() {
    _stalePreviews.addAll(_workouts.keys.where((key) => key != _currentKey));
    _fellBehind();
  }

  /// Brings [key]'s workout and page up to date before they are seen.
  void _freshen(Object key) {
    final workout = _workouts[key];
    if (workout == null) return;
    if (_stale.remove(key)) workout.reloadFromSessions();
    if (_stalePreviews.remove(key) && key != _currentKey) {
      workout.refreshPreviews();
    }
    _pages[key]?.currentState?.freshen();
  }

  /// Freshens the pages beside the current one, about to come into sight.
  void _freshenNeighbours() {
    final plans = _splitPlans;
    final index = _indexOf(plans, _currentKey);
    if (index < 0) return;
    for (final at in [index - 1, index + 1]) {
      if (at < 0 || at >= plans.length) continue;
      if (_builtKeyOf(plans[at]) case final key?) _freshen(key);
    }
  }

  void _workoutChanged() {
    if (!mounted) return;
    setState(() {});
    // A page off show may have fallen behind its workout.
    _fellBehind();
  }

  /// One frame later, for a header built before its page existed.
  void _refreshSoon() {
    if (_refreshScheduled) return;
    _refreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshScheduled = false;
      if (mounted) setState(() {});
    });
  }

  double get _pitch => MediaQuery.sizeOf(context).width + PlanPager.gap;

  bool get _reduceMotion => MediaQuery.disableAnimationsOf(context);

  /// Whether the current workout is busy with something that must finish
  /// on show: leaving, or the clock starting, pausing or logging.
  bool get _busy => _workout.isNavigating || _workout.timerAction != null;

  // The drag.

  void _dragStart() {
    if (_busy || _leaving) return;
    final plans = _splitPlans;
    if (_indexOf(plans, _currentKey) < 0) return;
    SetEntryTable.closeKeypad();
    _offset.stop();
    _neighboursAllowed = true;
    _ensureWindow();
    if (_leftBehind != null) {
      // Caught on its way in from a plan further off: the real neighbours
      // take their places beside it.
      setState(() {
        _leftBehind = null;
        _markStretch = 1;
      });
    }
    _freshenNeighbours();
    _scrolling = false;
    _dragging = true;
    _dragFrom = _offset.value;
  }

  void _dragUpdate(double distance) {
    if (!_dragging || _reduceMotion) return;
    final plans = _splitPlans;
    final index = _indexOf(plans, _currentKey);
    if (index < 0) return;
    final pitch = _pitch;
    var offset = _dragFrom - distance / pitch;
    // Past the first or last plan there is nothing to bring in.
    final towardNothing =
        (offset < 0 && index == 0) || (offset > 0 && index == plans.length - 1);
    if (towardNothing) offset = -PlanPager.atEdge(-offset * pitch) / pitch;
    _offset.value = offset.clamp(-1.0, 1.0);
  }

  void _dragEnd(double distance, double velocity) {
    if (!_dragging) return;
    _dragging = false;
    final plans = _splitPlans;
    final index = _indexOf(plans, _currentKey);
    if (index < 0) return _settle(0);
    final pitch = _pitch;
    final way = PlanPager.decide(
      // Under reduced motion the pages stayed put; the finger says it all.
      offset: _reduceMotion ? -distance / pitch : _offset.value,
      velocity: -velocity,
      reach: PlanPager.reachFor(MediaQuery.sizeOf(context).width, pitch),
      caught: !_reduceMotion && _dragFrom.abs() > 0.01,
    );
    final target = index + way;
    if (way != 0 && target >= 0 && target < plans.length) {
      _goTo(plans, target, velocity: -velocity / pitch);
      return;
    }
    // Back to rest. Past the end the log only crept, so it goes back from
    // where it is without the flick.
    final atEnd =
        (_offset.value < 0 && index == 0) ||
        (_offset.value > 0 && index == plans.length - 1);
    _settle(atEnd ? 0 : -velocity / pitch);
  }

  void _dragCancel() {
    if (!_dragging) return;
    _dragging = false;
    _settle(0);
  }

  void _settle(double velocity) {
    // Under reduced motion, or with the screen covered, the pages land.
    if (_reduceMotion || !TickerMode.valuesOf(context).enabled) {
      _offset.value = 0;
      _settled();
      return;
    }
    _offset.animateWith(PlanPager.settle(_offset.value, velocity)).whenComplete(
      () {
        _offset.value = 0;
        _settled();
      },
    );
  }

  /// The pages are at rest: the plan beside the one left stands in no more,
  /// and the new plan's neighbours are built.
  void _settled() {
    if (!mounted || _dragging) return;
    if (_leftBehind != null) {
      setState(() {
        _leftBehind = null;
        _markStretch = 1;
      });
    }
    _ensureWindow();
  }

  /// Makes the plan at [index] the one on show and settles the pages on it,
  /// at [velocity] pages a second.
  void _goTo(
    List<WorkoutPlan> plans,
    int index, {
    double velocity = 0,
    bool felt = true,
  }) {
    final from = _indexOf(plans, _currentKey);
    if (index == from || index < 0 || index >= plans.length || _busy) {
      return _settle(velocity);
    }
    final key = _build(plans[index]);
    if (from < 0) {
      // The plan on show has gone from the list: nothing to slide from.
      return _show(key);
    }
    SetEntryTable.closeKeypad();
    final left = _currentKey;
    final steps = index - from;
    // With a store each, a block or week added from one plan's page is news
    // to the next.
    if (_training != null && _ownsTraining(_workouts[key]!)) _stale.add(key);
    _freshen(key);
    // Re-based on the new plan. A plan further off comes in beside the one
    // left, which stands in for the plans between, so the pages travel at
    // most a page; so does a switch made while they were still settling.
    final far = steps.abs() > 1;
    var offset = _offset.value - steps;
    if (far || offset.abs() > 1) {
      offset = (_offset.value - steps.sign).clamp(-1.0, 1.0);
    }
    setState(() {
      _currentKey = key;
      if (far) {
        _leftBehind = left;
        _leftSide = -steps.sign;
        _markStretch = steps.abs();
      } else {
        _leftBehind = null;
        _markStretch = 1;
      }
    });
    _shown[left]?.value = false;
    _shown[key]?.value = true;
    _offset.value = offset;
    // The plan changed under the hand: a tick, as the main tabs give.
    if (felt) Haptics.selection();
    _saveLeft(left);
    _settle(velocity);
  }

  /// Puts [key]'s page on show at once, with nothing to slide from.
  void _show(Object key) {
    final left = _currentKey;
    if (left == key) return;
    _offset.stop();
    _freshen(key);
    setState(() {
      _currentKey = key;
      _leftBehind = null;
      _markStretch = 1;
    });
    _shown[left]?.value = false;
    _shown[key]?.value = true;
    _offset.value = 0;
    _saveLeft(left);
    _ensureWindow();
  }

  /// Saves the edits of the plan just swiped away, and comes back to it if
  /// they can't be saved.
  Future<void> _saveLeft(Object key) async {
    final workout = _workouts[key];
    if (workout == null || !workout.hasUnsavedChanges) return;
    final saved = await workout.autoSave();
    if (saved || !mounted || _workout.isNavigating || _leaving) return;
    _bringBack(key);
  }

  /// Puts [key]'s page back on show, sliding to it when both it and the
  /// plan on show are still in the list.
  void _bringBack(Object key) {
    if (key == _currentKey || !_workouts.containsKey(key)) return;
    final plans = _splitPlans;
    final index = _indexOf(plans, key);
    if (index >= 0 && _indexOf(plans, _currentKey) >= 0) {
      _goTo(plans, index, felt: false);
    } else {
      _show(key);
    }
  }

  void _selectPlan(WorkoutPlan plan, int index) {
    final plans = _splitPlans;
    _neighboursAllowed = true;
    _goTo(plans, index);
  }

  /// True while Back saves the plans swiped away: the pages hold still.
  bool _leaving = false;

  Future<void> _handleBack() async {
    if (_workout.isNavigating || _workout.timerAction != null || !mounted) {
      return;
    }
    // The keypad owns a LocalHistoryEntry. A pop consumes that entry without
    // leaving this route, so it must not set the screen's navigation lock.
    if (ModalRoute.of(context)?.willHandlePopInternally ?? false) {
      Navigator.pop(context);
      return;
    }
    if (!await _saveOthers() || !mounted) return;
    await _workout.saveBeforeNavigation(
      () => Navigator.pop(context),
      leavesScreen: true,
    );
  }

  /// Saves the plans swiped away before the screen goes. One that can't is
  /// put back on show, its error with it, and the screen stays.
  Future<bool> _saveOthers() async {
    if (_leaving) return false;
    _offset.stop();
    _offset.value = 0;
    setState(() => _leaving = true);
    try {
      for (final MapEntry(:key, value: workout) in _workouts.entries.toList()) {
        if (key == _currentKey) continue;
        if (!workout.hasUnsavedChanges && !workout.isSaving) continue;
        final saved = await workout.autoSave();
        if (!mounted) return false;
        if (!saved || workout.hasUnsavedChanges) {
          _leaving = false;
          _bringBack(key);
          return false;
        }
      }
      return mounted;
    } finally {
      if (mounted && _leaving) setState(() => _leaving = false);
    }
  }

  /// Leaves the screen once the plans swiped away have saved: for a page
  /// that leaves by itself (its log deleted) or a plan that has gone.
  Future<void> _leaveScreen() async {
    if (!await _saveOthers() || !mounted) return;
    Navigator.pop(context);
  }

  /// Closes the screen, and anything open over it, once the workout on show
  /// turns out to be deleted. A plan swiped away has nothing to close.
  void _closeDeleted(Object key) {
    if (!mounted || key != _currentKey) return;
    SetEntryTable.closeKeypad();
    _workout.leaveDeletedLog();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      Navigator.of(context).popUntil((r) => r == route);
      unawaited(_leaveScreen());
    });
  }

  /// Which page stands where: [index]'s place in pages from the current
  /// plan at [current], or null for a page kept but not placed.
  int? _slotOf(int index, int current, Object key) {
    if (_leftBehind != null) {
      if (key == _leftBehind) return _leftSide;
      if (index - current == _leftSide) return null;
    }
    return index - current;
  }

  /// The plan whose page stands a page to [side] of the current one, if
  /// there is one.
  WorkoutPlan? _planBeside(List<WorkoutPlan> plans, int index, int side) {
    final left = _leftBehind;
    if (left != null && _leftSide == side) {
      final at = _indexOf(plans, left);
      return at >= 0 ? plans[at] : _plans[left];
    }
    final at = index + side;
    return index < 0 || at < 0 || at >= plans.length ? null : plans[at];
  }

  /// The header's two lines for [plan], in its own colour. The plan's name
  /// is said once on this screen: here for a split's only plan, and otherwise
  /// by the marked tab under the header ([tabbed]), which leaves these lines
  /// to the week and the session clock.
  Widget _title(Object key, WorkoutPlan plan, {required bool tabbed}) {
    final workout = _workouts[key]!;
    final week = workout.selectedWeek.number;
    if (tabbed) {
      return PlanTheme(
        planColor: plan.planColor,
        child: WorkoutWeekTitle(
          planName: titleCase(plan.name),
          blockName: workout.blockName,
          week: week,
          session: workout.currentSession(),
          now: workout.now,
        ),
      );
    }
    return PlanTheme(
      planColor: plan.planColor,
      child: Builder(
        builder:
            (context) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                WorkoutPlanTitle(
                  plan: plan,
                  color: planColorOf(
                    SettingsProvider.planColorsOf(context)
                        ? plan.planColor
                        : null,
                    context,
                  ),
                  heroTag: key == _initialKey ? widget.heroTag : null,
                ),
                const SizedBox(height: AppSpacing.xs),
                WorkoutSessionMeta(
                  label: '${workout.blockName} · Week $week',
                  session: workout.currentSession(),
                  now: workout.now,
                ),
              ],
            ),
      ),
    );
  }

  /// The title of a plan beside the current one, once its page is built.
  ({Object key, Widget title})? _titleBeside(WorkoutPlan? plan) {
    if (plan == null) return null;
    final key = _builtKeyOf(plan);
    if (key == null || _workouts[key]!.weeks.isEmpty) return null;
    return (key: key, title: _title(key, plan, tabbed: true));
  }

  /// [key]'s page, the same widget from one build to the next, so the
  /// screen's own rebuilds (the header, a settle) never rebuild a log.
  Widget _page(Object key, WorkoutPlan plan) {
    final cached = _pageWidgets[key];
    if (cached != null && cached.$1 == plan.planColor) return cached.$2;
    final page = PlanTheme(
      planColor: plan.planColor,
      child: WorkoutPlanPage(
        key: _pages[key],
        controller: _workouts[key]!,
        active: _shown[key]!,
        onLeaveScreen: _leaveScreen,
        replay: ({required again}) => _replayFor(key, again: again),
        showLogConfirmationOnOpen:
            key == _initialKey && widget.showLogConfirmationOnOpen,
        startTimerOnOpen: key == _initialKey && widget.startTimerOnOpen,
      ),
    );
    _pageWidgets[key] = (plan.planColor, page);
    return page;
  }

  /// The week bar in the first frame of a page, before the page can build
  /// its own: the same strip, whose controls wait the frame.
  Widget _waitingWeekBar(WorkoutController workout) {
    void wait(Object? _) {}
    return SafeArea(
      top: false,
      child: TrainingBlockStrip(
        blocks: workout.blocks,
        weeksByBlock: workout.weeksByBlock,
        selectedWeekId: workout.currentWeek,
        enabled: !workout.busy,
        canAddWeek: workout.canAddWeek,
        activeWeekId: workout.progress?.activeWeekId,
        onSelectWeek: wait,
        onSelectBlock: wait,
        onEditBlock: wait,
        onReorderBlocks: () {},
        onAddWeek: wait,
        onDeleteWeek: workout.plan.id == null ? null : wait,
        onCreateBlock: () {},
        onProgramBlock: workout.plan.id == null ? null : wait,
        onReviewBlock: workout.plan.id == null ? null : wait,
        onRepeatBlock: workout.plan.id == null ? null : wait,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    navigationStateChanged();
    final plans = _plansOfSplit(context.watch<WorkoutPlanProvider>().plans);
    final index = _indexOf(plans, _currentKey);
    final current = _workout;
    final activePlan = index >= 0 ? plans[index] : _plans[_currentKey]!;
    if (current.weeks.isEmpty) {
      return Scaffold(
        appBar: AppHeader(
          title: Text(titleCase(activePlan.name)),
          leading: AppBackButton(onPressed: _leaveScreen),
        ),
        body: const Center(child: Text('This workout is no longer available.')),
      );
    }
    final session = current.currentSession();
    final begun = WorkoutToday.isBegun(session);
    final page = _pages[_currentKey]!.currentState;
    if (page == null) _refreshSoon();
    // The tabs are for switching: they name the plan too, unless it is no
    // longer one of the split's.
    final tabbed = index >= 0 && plans.length > 1;
    final hasTabs = tabbed || (index < 0 && plans.isNotEmpty);
    final canSwipe = tabbed && !_busy && !_leaving;

    final width = MediaQuery.sizeOf(context).width;
    final pitch = _pitch;
    final slots = <Widget>[];
    for (final key in _workouts.keys) {
      final at = plans.indexWhere((plan) => _matches(plan, key));
      final active = key == _currentKey;
      final slot =
          active ? 0 : (at < 0 || index < 0 ? null : _slotOf(at, index, key));
      slots.add(
        PlanPageSlot(
          key: ValueKey(key),
          offset: _offset,
          // A page kept but not placed waits well off screen.
          slot: slot ?? 1000,
          pitch: pitch,
          current: active,
          child: _page(key, at >= 0 ? plans[at] : _plans[key]!),
        ),
      );
    }

    final titleStyle = Theme.of(context).textTheme.headlineSmall!;
    final metaStyle = Theme.of(context).textTheme.bodySmall!;
    final textScaler = MediaQuery.textScalerOf(context);
    // Give the two-line title breathing room without returning to the tall
    // header. Grow with accessibility text while keeping the same padding.
    final toolbarHeight = (textScaler.scale(titleStyle.fontSize!) *
                (titleStyle.height ?? 1) +
            textScaler.scale(metaStyle.fontSize!) * (metaStyle.height ?? 1) +
            AppSpacing.xs +
            AppSpacing.sm * 2)
        .clamp(kToolbarHeight + AppSpacing.sm, double.infinity);
    final others = _workouts.entries.where((e) => e.key != _currentKey);
    final before = _planBeside(plans, index, -1);
    final after = _planBeside(plans, index, 1);

    // The plan's colour for a part of the header that carries the accent:
    // blended toward the neighbour's as the pages are carried to it.
    Widget carried(Widget child) => CarriedPlanTheme(
      planColor: activePlan.planColor,
      previous: before == null ? null : PlanColor(before.planColor),
      next: after == null ? null : PlanColor(after.planColor),
      offset: _offset,
      child: child,
    );

    Widget swipeRegion(Widget child) => PlanSwipeRegion(
      enabled: canSwipe,
      onDragStart: _dragStart,
      onDragUpdate: _dragUpdate,
      onDragEnd: _dragEnd,
      onDragCancel: _dragCancel,
      child: child,
    );

    return PopScope(
      // A logged workout can be edited too, so unsaved edits (a failed
      // autosave, an entry still open) leave through the save flow, and so
      // do a plan swiped away whose save hasn't finished.
      canPop:
          session.isCompleted &&
          !current.hasUnsavedChanges &&
          !current.isNavigating &&
          !current.isSaving &&
          current.timerAction == null &&
          others.every((e) => !e.value.hasUnsavedChanges && !e.value.isSaving),
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _handleBack();
      },
      child: AbsorbPointer(
        absorbing: _busy,
        // The header wears the plan on show; each page wears its own.
        // The parts that carry the accent blend toward a neighbour's colour
        // as the pages are carried ([carried]); the rest changes at once.
        child: PlanTheme(
          planColor: activePlan.planColor,
          eases: false,
          child: Scaffold(
            appBar: AppHeader(
              toolbarHeight: toolbarHeight,
              titleSpacing: AppSpacing.sm,
              leading: AppBackButton(
                onPressed: _handleBack,
                enabled:
                    !current.isSaving &&
                    current.timerAction == null &&
                    !current.isNavigating,
              ),
              // A swipe here moves the pages too; the title holds
              // still and gives way to the next plan's as they go.
              title: swipeRegion(
                PlanTitles(
                  offset: _offset,
                  currentKey: _currentKey,
                  current: _title(_currentKey, activePlan, tabbed: tabbed),
                  previous: _titleBeside(before),
                  next: _titleBeside(after),
                ),
              ),
              actions: [
                carried(
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!session.isCompleted) ...[
                        WorkoutTimerButton(
                          running: session.isTimerRunning,
                          started: session.hasStarted,
                          // Once the workout is begun, the header drops to
                          // icons so the clock, Finish and the title can share
                          // one row; large text on a narrow phone needs the
                          // room before that.
                          compact:
                              begun ||
                              (width < 400 && textScaler.scale(1) > 1.5),
                          onPressed:
                              current.isSaving ||
                                      current.timerAction != null ||
                                      !current.canUseTimer(session)
                                  ? null
                                  : current.toggleTimer,
                        ),
                        // Nothing to finish before Start or the first set,
                        // so Finish waits for either.
                        if (begun)
                          FinishWorkoutButton(
                            // Large text on a narrow phone needs the label's
                            // room for the title, so Finish falls back to its
                            // icon.
                            compact: width < 400 && textScaler.scale(1) > 1.3,
                            onPressed:
                                !current.isSaving &&
                                        current.timerAction == null &&
                                        current.canUseTimer(session)
                                    ? () => page?.stopWorkout()
                                    : null,
                          )
                        else
                          const SizedBox(width: AppSpacing.xs),
                      ],
                      WorkoutActionsMenu(
                        logged: session.isCompleted,
                        canDelete: session.id != null,
                        onDiscard: () => page?.discardCurrentWorkout(),
                        onEditTime: () => page?.editWorkoutTime(),
                        onDelete: () => page?.deleteLoggedWorkout(),
                      ),
                    ],
                  ),
                ),
              ],
              bottom:
                  !hasTabs
                      ? null
                      : WorkoutPlanTabs(
                        plans: plans,
                        selectedIndex: index,
                        controller: null,
                        markOffset: _markOffset,
                        carry: carried,
                        heroTag:
                            _currentKey == _initialKey ? widget.heroTag : null,
                        onSelect: _selectPlan,
                      ),
            ),
            bottomNavigationBar: carried(
              page?.buildWeekBar() ?? _waitingWeekBar(current),
            ),
            body: swipeRegion(
              NotificationListener<ScrollNotification>(
                onNotification: (notification) {
                  if (notification is ScrollStartNotification) {
                    _scrolling = true;
                  } else if (notification is ScrollEndNotification) {
                    _scrolling = false;
                  }
                  return false;
                },
                child: ClipRect(
                  child: Stack(fit: StackFit.expand, children: slots),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// [_WorkoutScreenState._markOffset]'s stretch over the tabs a far switch
/// crosses.
class _Stretch extends Animatable<double> {
  final _WorkoutScreenState _screen;

  _Stretch(this._screen);

  @override
  double transform(double t) => t * _screen._markStretch;
}
