import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'action_progress.dart';
import 'app_button.dart';

/// A `showConfirmDialog` whose answer runs work that can fail: it stays open,
/// saying so, until the work is done, and offers another try when it isn't.
class PersistenceDialog extends StatefulWidget {
  const PersistenceDialog({
    required this.title,
    required this.content,
    required this.actionLabel,
    required this.progressLabel,
    required this.failureMessage,
    required this.onPersist,
    this.cancelLabel = 'Cancel',
    this.failureMessageFor,
    this.destructive = false,
    this.startImmediately = false,
    super.key,
  });

  final String title;
  final Widget content;
  final String actionLabel;
  final String progressLabel;
  final String failureMessage;
  final Future<void> Function() onPersist;

  /// A message for one particular failure, or null for [failureMessage].
  /// For a failure that trying again cannot fix.
  final String? Function(Object error)? failureMessageFor;

  /// What declining is called. Name the outcome when *Cancel* could be read
  /// as undoing something that has already happened.
  final String cancelLabel;
  final bool destructive;
  final bool startImmediately;

  @override
  State<PersistenceDialog> createState() => _PersistenceDialogState();
}

class _PersistenceDialogState extends State<PersistenceDialog> {
  bool _busy = false;
  bool _saved = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.startImmediately) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _persist();
      });
    }
  }

  Future<void> _persist() async {
    if (_busy || _saved) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onPersist();
      if (!mounted) return;
      setState(() {
        _saved = true;
        _busy = false;
      });
      // Let PopScope publish its updated canPop before dismissing.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.pop(context, true);
      });
    } catch (error) {
      debugPrint('${widget.progressLabel} failed: $error');
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = widget.failureMessageFor?.call(error) ?? widget.failureMessage;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: Text(widget.title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              widget.content,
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
        actionsOverflowDirection: VerticalDirection.up,
        actions: [
          AppButton.text(
            label: widget.cancelLabel,
            onPressed:
                _busy || _saved ? null : () => Navigator.pop(context, false),
          ),
          AppButton(
            kind:
                widget.destructive
                    ? AppButtonKind.destructive
                    : AppButtonKind.primary,
            label: widget.actionLabel,
            onPressed: _busy || _saved ? null : _persist,
            child: _busy ? ActionProgress(widget.progressLabel) : null,
          ),
        ],
      ),
    );
  }
}
