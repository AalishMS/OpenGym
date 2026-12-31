import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../theme/app_theme.dart';
import '../theme/app_typography.dart';
import '../theme/motion.dart';
import '../theme/radii.dart';
import '../theme/spacing.dart';
import '../widgets/action_progress.dart';
import '../widgets/app_wordmark.dart';
import '../widgets/motion/state_switcher.dart';
import '../widgets/raised_card.dart';

/// A short, optional introduction shown once on a new installation.
class IntroScreen extends StatefulWidget {
  final Future<void> Function() onFinish;
  final Future<void> Function()? onSkip;

  const IntroScreen({required this.onFinish, this.onSkip, super.key});

  @override
  State<IntroScreen> createState() => _IntroScreenState();
}

class _IntroScreenState extends State<IntroScreen> {
  final PageController _controller = PageController();
  int _page = 0;
  bool _finishing = false;

  static const _pages = [
    (
      title: 'Make a plan that fits you',
      body: 'Your exercises, sets and targets, ready each time you train.',
      label: 'Your plan',
    ),
    (
      title: 'Log as you lift',
      body:
          'Record your weight and reps, then look back at your workouts and progress.',
      label: 'Today\'s workout',
    ),
  ];

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _finish({bool skipped = false}) async {
    if (_finishing) return;
    setState(() => _finishing = true);
    try {
      await (skipped ? widget.onSkip ?? widget.onFinish : widget.onFinish)();
    } catch (error) {
      if (!mounted) return;
      setState(() => _finishing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save your choice. Try again.')),
      );
    }
  }

  void _next() {
    if (_page == _pages.length - 1) {
      _finish();
      return;
    }
    // A page turn travels from one place on screen to the next. Under
    // reduced motion it jumps: a page animation given no time asserts.
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.jumpToPage(_page + 1);
      return;
    }
    _controller.nextPage(duration: AppMotion.long, curve: AppMotion.move);
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _finish(skipped: true);
      },
      child: Scaffold(
        backgroundColor: backgroundColor(context),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.xl,
                      AppSpacing.lg,
                      AppSpacing.lg,
                      0,
                    ),
                    child: Row(
                      children: [
                        const Expanded(child: AppWordmark()),
                        TextButton(
                          onPressed:
                              _finishing ? null : () => _finish(skipped: true),
                          child: const Text('Skip'),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: PageView.builder(
                      controller: _controller,
                      itemCount: _pages.length,
                      onPageChanged: (page) => setState(() => _page = page),
                      itemBuilder: (context, index) {
                        final page = _pages[index];
                        return SingleChildScrollView(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.xl,
                            vertical: AppSpacing.xl,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              AnimatedScale(
                                scale: _page == index ? 1 : AppMotion.scale,
                                duration: AppMotion.of(context, AppMotion.long),
                                curve: AppMotion.curve,
                                child: _TrainingPreview(step: index),
                              ),
                              const SizedBox(height: AppSpacing.xxl),
                              Text(
                                page.label,
                                style: textTheme.labelLarge?.copyWith(
                                  color: accentColor(context),
                                ),
                              ),
                              const SizedBox(height: AppSpacing.md),
                              Semantics(
                                header: true,
                                child: Text(
                                  page.title,
                                  style: textTheme.displayMedium,
                                ),
                              ),
                              const SizedBox(height: AppSpacing.md),
                              Text(
                                page.body,
                                style: textTheme.bodyLarge?.copyWith(
                                  color: textSecondaryColor(context),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.xl,
                      AppSpacing.sm,
                      AppSpacing.xl,
                      AppSpacing.xl,
                    ),
                    child: Column(
                      children: [
                        Semantics(
                          label: 'Page ${_page + 1} of ${_pages.length}',
                          liveRegion: true,
                          child: ExcludeSemantics(
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: List.generate(_pages.length, (index) {
                                return AnimatedContainer(
                                  duration: AppMotion.of(
                                    context,
                                    AppMotion.standard,
                                  ),
                                  curve: AppMotion.curve,
                                  width: index == _page ? 24 : 6,
                                  height: 6,
                                  margin: const EdgeInsets.symmetric(
                                    horizontal: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color:
                                        index == _page
                                            ? accentColor(context)
                                            : borderColor(context),
                                    borderRadius: AppRadius.chip,
                                  ),
                                );
                              }),
                            ),
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xl),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton(
                            onPressed: _finishing ? null : _next,
                            // The label crosses to the next, or to progress.
                            child: StateSwitcher(
                              alignment: Alignment.center,
                              child:
                                  _finishing
                                      ? const ActionProgress(
                                        'Saving your choice',
                                        key: ValueKey('finishing'),
                                      )
                                      : Text(
                                        _page == _pages.length - 1
                                            ? 'Get started'
                                            : 'Next',
                                        key: ValueKey(
                                          _page == _pages.length - 1,
                                        ),
                                      ),
                            ),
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

class _TrainingPreview extends StatelessWidget {
  final int step;

  const _TrainingPreview({required this.step});

  @override
  Widget build(BuildContext context) {
    final accent = accentColor(context);
    final secondary = textSecondaryColor(context);
    final primary = textPrimaryColor(context);
    final theme = Theme.of(context).textTheme;
    final rows = switch (step) {
      0 => [
        ('Bench press', '3 sets'),
        ('Squat', '3 sets'),
        ('Pull-up', '3 sets'),
      ],
      1 => [
        // Weight × reps, as the workout log writes a set.
        ('Set 1', '60 kg × 8'),
        ('Set 2', '60 kg × 8'),
        ('Set 3', 'Next set'),
      ],
      _ => [
        ('Workouts', '12'),
        ('Best bench', '80 kg'),
        ('This week', '3 days'),
      ],
    };
    return Container(
      height: 278,
      padding: const EdgeInsets.all(AppSpacing.xl),
      decoration: raisedDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 32,
                decoration: BoxDecoration(
                  color: accentFillColor(context),
                  borderRadius: AppRadius.micro,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(switch (step) {
                  0 => 'Strength day',
                  1 => 'Bench press',
                  _ => 'Training summary',
                }, style: theme.titleLarge),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xl),
          ...rows.map(
            (row) => Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.lg),
              child: Row(
                children: [
                  if (step == 1)
                    Icon(
                      row.$2 == 'Next set'
                          ? LucideIcons.circle
                          : LucideIcons.circleCheck,
                      size: 20,
                      color: accent,
                    )
                  else
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: accent,
                        shape: BoxShape.circle,
                      ),
                    ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Text(
                      row.$1,
                      style: theme.bodyMedium?.copyWith(color: primary),
                    ),
                  ),
                  Text(
                    row.$2,
                    style: AppTypography.figures(
                      fontSize: theme.bodyMedium?.fontSize,
                      color: secondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const Spacer(),
          ClipRRect(
            borderRadius: AppRadius.micro,
            child: LinearProgressIndicator(
              value: switch (step) {
                0 => .34,
                1 => .66,
                _ => .83,
              },
              minHeight: 4,
              backgroundColor: accentMutedColor(context),
              valueColor: AlwaysStoppedAnimation<Color>(
                accentFillColor(context),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
