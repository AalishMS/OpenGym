import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/account_set_aside.dart';
import '../services/backup_service.dart';
import '../services/hive_service.dart';
import '../services/recovery_ledger.dart';
import '../services/training_block_restore.dart';
import '../services/training_recovery_snapshots.dart';
import '../theme/app_theme.dart';
import '../theme/spacing.dart';
import '../widgets/action_progress.dart';
import '../widgets/app_header.dart';
import '../widgets/motion/app_modals.dart';
import '../widgets/persistence_dialog.dart';

/// Every owner's data in the cache as backup files, one per owner, read
/// straight from the boxes: none of it needs the recovery ledger.
///
/// An owner whose data a backup can't hold as it is (a restore stopped
/// part-way can leave a graph that does not validate) is exported whole, as
/// the same JSON the safety copies hold, rather than not at all.
Future<List<({String name, String json})>> deviceBackupFiles() async {
  await HiveService.openBoxes();
  final prefs = await SharedPreferences.getInstance();
  final settings = <String, dynamic>{
    if (prefs.get('theme_mode') case final int value) 'themeMode': value,
    if (prefs.get('accent_color') case final int value) 'accentIndex': value,
    if (prefs.get('weight_unit') case final String value) 'weightUnit': value,
    if (prefs.get('week_starts_on') case final int value) 'weekStartsOn': value,
    if (prefs.get('plan_colors_in_workouts') case final bool value)
      'planColorsInWorkouts': value,
  };
  // Only settings an import accepts, so the backup always imports.
  settings.removeWhere((key, value) {
    try {
      TrainingBlockRestore.validateSettings({key: value});
      return false;
    } on FormatException {
      return true;
    }
  });
  final files = <({String name, String json})>[];
  for (final rows in OwnedRows.inCache(unowned: null).values) {
    if (rows.isEmpty) continue;
    final live = rows.splits.where((s) => s.deletedAt == null).toList();
    final chosen =
        HiveService.getSplitPreference(
          HiveService.preferenceKey(rows.ownerId),
        )?.activeSplitId;
    final active =
        live.any((s) => s.id == chosen) ? chosen : live.firstOrNull?.id;
    String json;
    String name;
    try {
      if (active == null) throw StateError('No live split to export.');
      final result = BackupService.exportData(
        sourceAccountId: rows.ownerId,
        splits: rows.splits,
        activeSplitId: active,
        plans: rows.plans,
        sessions: rows.sessions,
        exerciseDefinitions: rows.exerciseDefinitions,
        blocks: rows.blocks,
        weeks: rows.weeks,
        progress: rows.progress,
        settings: settings,
      );
      json = result.jsonString;
      name = result.fileName;
    } on Object catch (error) {
      debugPrint('Exported as it is: ${error.runtimeType}');
      json = jsonEncode(rows.graph.toJson());
      name = 'opengym-data.json';
    }
    if (files.isNotEmpty) {
      name = name.replaceFirst(RegExp(r'\.json$'), '-${files.length + 1}.json');
    }
    files.add((name: name, json: json));
  }
  if (files.isEmpty) throw StateError('There is no data to export.');
  return files;
}

Future<void> shareDeviceBackup() async {
  final files = await deviceBackupFiles();
  await SharePlus.instance.share(
    ShareParams(
      files: [
        for (final file in files)
          XFile.fromData(
            utf8.encode(file.json),
            name: file.name,
            mimeType: 'application/json',
          ),
      ],
      // A file made from bytes has no name of its own on every platform.
      fileNameOverrides: [for (final file in files) file.name],
      text: 'OpenGym Backup',
    ),
  );
}

/// Whether a replacement may be unfinished: any owner has its safety copy.
/// Only the ledger's journal could say whether it finished, and a copy stays
/// after a replacement completes, so this answers yes whenever it can't
/// tell. A normalization's safety copy does not count: normalization
/// replays from the rows on every start, and its journal only decides when a
/// new copy is taken, so starting a record over can't lose any of it.
Future<bool> replacementMayBeUnfinished() async {
  await HiveService.openBoxes();
  return TrainingRecoverySnapshots.anyOfKind('restore');
}

/// Startup stopped because the [RecoveryLedger] can't be read. Nothing has
/// been changed: the boxes are as they were, and so is the record.
///
/// A record a newer OpenGym wrote needs that version. A damaged one can be
/// set aside to start over, but only when no replacement may be unfinished,
/// since the record is all that could finish it. Either way a backup of
/// everything on the device can be exported first.
class UnreadableLedgerScreen extends StatefulWidget {
  const UnreadableLedgerScreen({
    required this.error,
    required this.onContinue,
    this.exportBackup = shareDeviceBackup,
    this.mayHaveUnfinishedReplacement = replacementMayBeUnfinished,
    this.setAside = RecoveryLedger.setAsideUnreadable,
    super.key,
  });

  final UnreadableLedgerException error;

  /// Starts the app again once the record is set aside.
  final Future<void> Function() onContinue;
  final Future<void> Function() exportBackup;
  final Future<bool> Function() mayHaveUnfinishedReplacement;
  final Future<void> Function() setAside;

  @override
  State<UnreadableLedgerScreen> createState() => _UnreadableLedgerScreenState();
}

class _UnreadableLedgerScreenState extends State<UnreadableLedgerScreen> {
  bool _busy = false;

  /// Null until checked, and for a record a newer OpenGym wrote.
  bool? _canSetAside;

  bool get _newer => widget.error.newerVersion != null;

  @override
  void initState() {
    super.initState();
    if (!_newer) _checkSetAside();
  }

  Future<void> _checkSetAside() async {
    bool unfinished;
    try {
      unfinished = await widget.mayHaveUnfinishedReplacement();
    } on Object catch (error) {
      debugPrint('Could not look for safety copies: ${error.runtimeType}');
      unfinished = true;
    }
    if (mounted) setState(() => _canSetAside = !unfinished);
  }

  Future<void> _export() async {
    setState(() => _busy = true);
    try {
      await widget.exportBackup();
    } on Object catch (error) {
      debugPrint('Backup export failed: ${error.runtimeType}');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Could not export. Your saved data is still on this device.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmSetAside() async {
    final setAside = await showAppDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder:
          (_) => PersistenceDialog(
            title: 'Set the record aside?',
            content: const Text(
              'OpenGym starts a new record and checks your data again '
              'before opening it. The damaged record is kept on this device, '
              'and nothing is deleted.',
            ),
            actionLabel: 'Set aside',
            progressLabel: 'Setting aside',
            failureMessage:
                'Could not set the record aside. Try again or cancel.',
            onPersist: widget.setAside,
          ),
    );
    if (setAside != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.onContinue();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final accent = accentColor(context);
    final bodyStyle = textTheme.bodyMedium?.copyWith(
      color: textSecondaryColor(context),
      height: 1.45,
    );
    return Scaffold(
      appBar: const AppHeader(
        title: Text('Data recovery'),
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
                          _newer
                              ? LucideIcons.download
                              : LucideIcons.databaseBackup,
                          size: 32,
                          color: accent,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  Text(
                    _newer
                        ? 'This data needs a newer OpenGym'
                        : 'OpenGym can\'t open your data yet',
                    textAlign: TextAlign.center,
                    style: textTheme.titleLarge?.copyWith(
                      color: textPrimaryColor(context),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    _newer
                        ? 'A newer version of OpenGym was used on this '
                            'device, and this version can\'t read its record '
                            'of unfinished work. Install the latest OpenGym '
                            'to open your data. Nothing has been deleted.'
                        : 'This device keeps a record of work that may not '
                            'have finished, such as a restore. That record '
                            'is damaged, so OpenGym stopped before changing '
                            'anything. Nothing has been deleted. Export a '
                            'backup first.',
                    textAlign: TextAlign.center,
                    style: bodyStyle,
                  ),
                  const SizedBox(height: AppSpacing.xl),
                  ElevatedButton.icon(
                    onPressed: _busy ? null : _export,
                    icon: const Icon(LucideIcons.download, size: 18),
                    label: const Text('Export a backup'),
                  ),
                  if (_canSetAside == true) ...[
                    const SizedBox(height: AppSpacing.sm),
                    OutlinedButton(
                      onPressed: _busy ? null : _confirmSetAside,
                      child: const Text('Set aside and continue'),
                    ),
                  ],
                  if (_canSetAside == false) ...[
                    const SizedBox(height: AppSpacing.lg),
                    Text(
                      'A restore may not have finished, and only that '
                      'record can finish it, so OpenGym won\'t start over '
                      'without it. Keep the backup: you can reinstall '
                      'OpenGym and import it.',
                      textAlign: TextAlign.center,
                      style: bodyStyle,
                    ),
                  ],
                  if (_busy) ...[
                    const SizedBox(height: AppSpacing.lg),
                    const Center(child: ActionProgress('Working')),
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
