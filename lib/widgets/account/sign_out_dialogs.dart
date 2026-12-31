import 'package:flutter/material.dart';

import '../../services/account_set_aside.dart';
import '../../theme/app_theme.dart';
import '../action_progress.dart';
import '../app_button.dart';
import '../confirm_dialog.dart';
import '../motion/app_modals.dart';
import '../persistence_dialog.dart';

/// Settings → *Sign out*, up to the moment of signing out. Asks first, runs a
/// last sync through [syncFirst], and warns when changes still haven't
/// reached the account. True when the person chose to sign out: with
/// everything synced, or anyway.
Future<bool> confirmSignOut(
  BuildContext context, {
  required Future<PendingChanges> Function() syncFirst,
}) async {
  PendingChanges? checked;
  final confirmed = await showAppDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder:
        (_) => PersistenceDialog(
          title: 'Sign out?',
          content: const Text(
            'Your changes sync to your account first. Then your plans and '
            'workouts are removed from this device until you sign in again, '
            'and so are your Coach key and chats.',
          ),
          actionLabel: 'Sign out',
          progressLabel: 'Syncing',
          failureMessage:
              "Couldn't check for unsynced changes. Try again or cancel.",
          onPersist: () async => checked = await syncFirst(),
        ),
  );
  final pending = checked;
  if (confirmed != true || pending == null || !context.mounted) return false;
  if (pending.isEmpty) return true;
  final anyway = await showAppDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder:
        (_) => UnsyncedChangesDialog(pending: pending, syncFirst: syncFirst),
  );
  return anyway == true;
}

/// Changes that haven't reached the account, and the three ways on: try the
/// sync again, stay signed in, or sign out and keep them on this device for
/// the account.
class UnsyncedChangesDialog extends StatefulWidget {
  const UnsyncedChangesDialog({
    required this.pending,
    required this.syncFirst,
    super.key,
  });

  final PendingChanges pending;
  final Future<PendingChanges> Function() syncFirst;

  @override
  State<UnsyncedChangesDialog> createState() => _UnsyncedChangesDialogState();
}

class _UnsyncedChangesDialogState extends State<UnsyncedChangesDialog> {
  late PendingChanges _pending = widget.pending;
  bool _busy = false;
  String? _error;

  Future<void> _tryAgain() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final pending = await widget.syncFirst();
      if (!mounted) return;
      if (pending.isEmpty) {
        Navigator.pop(context, true);
        return;
      }
      setState(() {
        _pending = pending;
        _busy = false;
        _error = "Still not synced. Check your connection and try again.";
      });
    } catch (error) {
      debugPrint('Sync before sign-out failed: $error');
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = "Couldn't sync. Try again.";
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: const Text("Some changes haven't synced"),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_pending.sentence),
              const SizedBox(height: 12),
              Text(
                '${_pending.needsUpdate ? 'Update OpenGym to sync them. ' : ''}'
                "If you sign out anyway, they're kept on this device and sync "
                'the next time you sign in here.',
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    _error!,
                    style: TextStyle(color: errorColor(context)),
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          StackedAnswers(
            answers: [
              AppButton.primary(
                label: 'Try again',
                onPressed: _busy ? null : _tryAgain,
                child: _busy ? const ActionProgress('Syncing') : null,
              ),
              AppButton.destructive(
                label: 'Sign out anyway',
                onPressed: _busy ? null : () => Navigator.pop(context, true),
              ),
              AppButton.text(
                label: 'Cancel',
                onPressed: _busy ? null : () => Navigator.pop(context, false),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
