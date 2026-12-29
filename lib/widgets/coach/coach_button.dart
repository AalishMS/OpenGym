import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../providers/coach_provider.dart';
import '../../screens/coach_screen.dart';
import '../../services/coach/coach_disclosure.dart';
import '../../theme/app_theme.dart';
import '../app_button.dart';
import 'coach_disclosure_sheet.dart';

/// Lets the app shell show the Coach inside the Home tab, so the navigation
/// stays on screen. Without a host, the Coach opens as a pushed route.
class CoachHost extends InheritedWidget {
  final VoidCallback open;

  const CoachHost({required this.open, required super.child, super.key});

  static CoachHost? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<CoachHost>();

  @override
  bool updateShouldNotify(CoachHost oldWidget) => false;
}

/// Opens the Coach, asking for the first-use disclosure once per account (or
/// device, without one) and disclosure version. A [prompt] is asked at once,
/// in a chat of its own.
Future<void> openCoach(BuildContext context, {String? prompt}) async {
  final coach = context.read<CoachProvider>();
  final ownerId = coach.ownerId;
  if (!await CoachDisclosure.isAccepted(ownerId)) {
    if (!context.mounted) return;
    if (!await showCoachDisclosureSheet(context)) return;
    await CoachDisclosure.accept(ownerId);
  }
  if (!context.mounted) return;
  final host = CoachHost.maybeOf(context);
  if (prompt != null) unawaited(coach.ask(prompt));
  if (host != null) return host.open();
  await Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => const CoachScreen()));
}

/// Whether other screens may offer the Coach: it is on in Settings, and there
/// is one to ask.
bool coachAvailable(BuildContext context) =>
    context.read<CoachProvider?>()?.available ?? false;

/// Asks the Coach about what is on screen. Takes no space while the Coach is
/// off.
class CoachAskButton extends StatelessWidget {
  final String label;
  final String prompt;

  const CoachAskButton({
    required this.prompt,
    this.label = 'Ask the Coach',
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final available = context.select<CoachProvider?, bool>(
      (coach) => coach?.available ?? false,
    );
    if (!available) return const SizedBox.shrink();
    return AppButton.text(
      label: label,
      icon: const Icon(LucideIcons.messageSquareText, size: 18),
      onPressed: () => openCoach(context, prompt: prompt),
    );
  }
}

/// The Home header's entry point. Hidden while the Coach is off in Settings.
class CoachButton extends StatelessWidget {
  const CoachButton({super.key});

  @override
  Widget build(BuildContext context) {
    final coach = context.watch<CoachProvider?>();
    if (coach == null || !coach.available) return const SizedBox.shrink();
    final accent = accentColor(context);

    return Semantics(
      label: 'Coach',
      button: true,
      child: Tooltip(
        message: 'Coach',
        excludeFromSemantics: true,
        child: InkWell(
          key: const ValueKey('coach-button'),
          onTap: () => openCoach(context),
          customBorder: const CircleBorder(),
          splashColor: accent.withAlpha(36),
          highlightColor: accent.withAlpha(18),
          child: SizedBox.square(
            dimension: 48,
            child: Center(
              child: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: accentMutedColor(context),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  LucideIcons.messageSquareText,
                  size: 19,
                  color: accent,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
