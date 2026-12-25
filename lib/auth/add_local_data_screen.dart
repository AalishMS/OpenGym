import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../services/adopt_local_data.dart';
import '../services/supabase_service.dart';
import '../theme/app_theme.dart';
import '../theme/spacing.dart';
import '../widgets/action_progress.dart';
import '../widgets/app_button.dart';
import '../widgets/app_header.dart';

/// Asked when an account signs in on a device that was used without one:
/// whether the work made here goes into that account. It names the account,
/// since a yes uploads everything to it. Nothing has moved while this shows,
/// and backing out signs out and leaves the device as it was.
class AddLocalDataScreen extends StatefulWidget {
  final LocalDataNeedsConsent request;

  /// The signed-in account's email, when it has one.
  final String? email;
  final VoidCallback onAdd;

  const AddLocalDataScreen({
    required this.request,
    required this.email,
    required this.onAdd,
    super.key,
  });

  @override
  State<AddLocalDataScreen> createState() => _AddLocalDataScreenState();
}

class _AddLocalDataScreenState extends State<AddLocalDataScreen> {
  bool _busy = false;

  Future<void> _cancel() async {
    setState(() => _busy = true);
    try {
      // Only the session ends. The data on the device was never the
      // account's, so there is nothing to hand over.
      await SupabaseService.signOut();
    } catch (error) {
      // The session leaves the device before the server is told, so being
      // offline doesn't keep anyone signed in.
      debugPrint('Sign-in not cancelled cleanly: ${error.runtimeType}');
      if (mounted && SupabaseService.currentUserId != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not sign out. Try again.')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static String _count(int count, String noun) =>
      '$count $noun${count == 1 ? '' : 's'}';

  /// What would be added, as the subject of a sentence.
  String get _contents {
    final request = widget.request;
    final counts = [
      if (request.plans > 0) _count(request.plans, 'plan'),
      if (request.workouts > 0) _count(request.workouts, 'workout'),
    ];
    // Splits or exercises of their own, and nothing else yet.
    if (counts.isEmpty) return 'What you made on this device';
    return 'The ${counts.join(' and ')} on this device';
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final secondary = textTheme.bodyMedium?.copyWith(
      color: textSecondaryColor(context),
      height: 1.45,
    );
    final email = widget.email?.trim();
    final named = email != null && email.isNotEmpty;
    return Scaffold(
      appBar: const AppHeader(
        title: Text('Sign in'),
        automaticallyImplyLeading: false,
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: accentMutedColor(context),
                        shape: BoxShape.circle,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(AppSpacing.lg),
                        child: Icon(
                          LucideIcons.circleUserRound,
                          size: 32,
                          color: accentOnMutedColor(context),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  Semantics(
                    header: true,
                    child: Text(
                      "Add this device's training to this account?",
                      textAlign: TextAlign.center,
                      style: textTheme.titleLarge?.copyWith(
                        color: textPrimaryColor(context),
                      ),
                    ),
                  ),
                  if (named) ...[
                    const SizedBox(height: AppSpacing.md),
                    Text(
                      email,
                      textAlign: TextAlign.center,
                      style: textTheme.titleMedium?.copyWith(
                        color: textPrimaryColor(context),
                      ),
                    ),
                  ],
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    '$_contents will upload to '
                    '${named ? 'this account' : 'the account you signed in to'}'
                    '. Only continue if it is yours.',
                    textAlign: TextAlign.center,
                    style: secondary,
                  ),
                  const SizedBox(height: AppSpacing.xl),
                  AppButton.primary(
                    label: 'Add to account',
                    onPressed: _busy ? null : widget.onAdd,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  AppButton.secondary(
                    label: 'Cancel sign-in',
                    onPressed: _busy ? null : _cancel,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    'Cancelling keeps everything on this device and signs '
                    'you out.',
                    textAlign: TextAlign.center,
                    style: textTheme.bodySmall?.copyWith(
                      color: textSecondaryColor(context),
                    ),
                  ),
                  if (_busy) ...[
                    const SizedBox(height: AppSpacing.lg),
                    const Center(child: ActionProgress('Signing out')),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
