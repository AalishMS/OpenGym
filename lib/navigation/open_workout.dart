import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/workout_session.dart';
import '../providers/split_provider.dart';
import '../providers/workout_plan_provider.dart';
import '../screens/history_screen.dart';
import '../screens/workout_screen.dart';
import '../services/hive_service.dart';
import '../services/supabase_service.dart';
import '../widgets/plan_theme.dart';
import 'app_navigation_observer.dart';
import 'workout_destination.dart';

/// Shares modal/autosave deferral and account invalidation across entry points.
/// [startTimer] starts the session clock once the workout is on screen, as its
/// header's *Start* would.
Future<void> openWorkoutDestination(
  BuildContext context,
  WorkoutDestination destination, {
  bool requestLogConfirmation = false,
  bool requireIncomplete = false,
  bool startTimer = false,
  String? heroTag,
}) async {
  final generation = SupabaseService.accountGeneration;
  final owner = SupabaseService.currentUserId;
  Future<void> deliver(bool confirm) async {
    if (!context.mounted || generation != SupabaseService.accountGeneration) {
      return;
    }
    final resolved = destination.resolve(ownerId: owner);
    if (resolved == null ||
        requireIncomplete && resolved.session?.isCompleted != false) {
      return;
    }
    final splitProvider = context.read<SplitProvider?>();
    final splitId = resolved.plan?.splitId;
    if (splitId != null &&
        splitProvider != null &&
        splitProvider.activeSplitId != splitId) {
      try {
        await splitProvider.setActiveSplit(splitId);
      } catch (_) {
        // An unavailable preference write must not strand an offline timer.
      }
      if (!context.mounted || generation != SupabaseService.accountGeneration) {
        return;
      }
    }
    // Re-fetch after the asynchronous preference write as well.
    final delivered = destination.resolve(ownerId: owner);
    if (delivered == null ||
        requireIncomplete && delivered.session?.isCompleted != false) {
      return;
    }
    context.read<WorkoutPlanProvider?>()?.loadPlans();
    final plan = delivered.plan;
    final session = delivered.session;
    if (plan == null || delivered.week == null) {
      // A workout whose plan or week is gone has no logger to open in, so
      // it opens in the editor instead.
      if (session == null) return;
      unawaited(
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => EditSessionScreen(session: session),
          ),
        ),
      );
    } else {
      final plans = HiveService.getPlans(splitId: plan.splitId);
      final index = plans.indexWhere((p) => p.id == plan.id);
      unawaited(
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder:
                (_) => PlanTheme(
                  planColor: plan.planColor,
                  child: WorkoutScreen(
                    plan: plan,
                    planIndex: index < 0 ? 0 : index,
                    destination: destination,
                    showLogConfirmationOnOpen: confirm,
                    startTimerOnOpen: startTimer,
                    heroTag: heroTag,
                  ),
                ),
          ),
        ),
      );
    }
    await WidgetsBinding.instance.endOfFrame;
  }

  final observer = AppNavigationObserver.maybeOf(context);
  if (observer == null) {
    await deliver(requestLogConfirmation);
  } else {
    await observer.openWorkout(
      destination.navigationKey,
      requestLogConfirmation: requestLogConfirmation,
      openIfMissing: deliver,
      isStillValid: () {
        if (!context.mounted ||
            generation != SupabaseService.accountGeneration) {
          return false;
        }
        final resolved = destination.resolve(ownerId: owner);
        return resolved != null &&
            (!requireIncomplete || resolved.session?.isCompleted == false);
      },
    );
  }
}

/// Opens a logged workout where it was logged: its plan's workout screen at
/// its block and week, where it can be edited in place. Back returns to the
/// caller. A workout whose plan or week is gone opens in the editor.
Future<void> openLoggedWorkout(BuildContext context, WorkoutSession session) {
  final id = session.id;
  if (id == null) {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => EditSessionScreen(session: session),
      ),
    );
  }
  return openWorkoutDestination(context, WorkoutDestination.session(id));
}
