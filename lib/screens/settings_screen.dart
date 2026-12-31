import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../providers/coach_provider.dart';
import '../providers/settings_provider.dart';
import '../providers/split_provider.dart';
import '../providers/training_block_provider.dart';
import '../providers/update_provider.dart';
import '../providers/workout_plan_provider.dart';
import '../providers/workout_session_provider.dart';
import '../services/account_set_aside.dart';
import '../services/adopt_local_data.dart';
import '../services/backup_service.dart';
import '../services/exercise_catalog.dart';
import '../services/hive_service.dart';
import '../services/sample_data_seeder.dart';
import '../services/supabase_service.dart';
import '../services/sync_service.dart';
import '../services/update_service.dart';
import '../theme/app_theme.dart';
import '../theme/app_typography.dart';
import '../theme/motion.dart';
import '../theme/radii.dart';
import '../utils/format.dart';
import '../utils/scroll_to_top.dart';
import '../utils/weight_units.dart';
import '../widgets/account/sign_out_dialogs.dart';
import '../widgets/action_progress.dart';
import '../widgets/app_header.dart';
import '../widgets/coach/coach_key_entry.dart';
import '../widgets/coach/coach_profile_sheet.dart';
import '../widgets/motion/app_modals.dart';
import '../widgets/motion/patient_progress.dart';
import '../widgets/motion/state_switcher.dart';
import '../widgets/persistence_dialog.dart';
import '../widgets/raised_card.dart';
import '../widgets/segment_track.dart';
import '../widgets/splits/split_dialogs.dart' show splitLimitMessage;
import '../widgets/update_dialog.dart';
import 'exercise_management_screen.dart';
import 'login_screen.dart';

/// The Coach switch's line while on, and while off, where it also has to say
/// what turning it on adds and where to find it.
const String kCoachOnDescription =
    'Ask about your training, and build or change your plans';
const String kCoachOffDescription =
    'An AI coach that reads your log. Turn it on to add a Coach button to Home.';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    this.onClearData,
    this.onLoadSampleData,
    this.onSignOut,
    this.syncBeforeSignOut,
    this.onReplayTutorial,
    this.showSampleData = kDebugMode,
    this.scrollToTopRequest = 0,
  });

  /// Bumped when the Settings tab is tapped while showing.
  final int scrollToTopRequest;

  final Future<void> Function(String splitId)? onClearData;
  final Future<void> Function()? onLoadSampleData;

  /// Signs out once the person has confirmed it; [AdoptLocalData.signOut]
  /// by default.
  final Future<void> Function()? onSignOut;

  /// The last sync before signing out, reporting what is still unsynced;
  /// [AdoptLocalData.syncBeforeSignOut] by default.
  final Future<PendingChanges> Function()? syncBeforeSignOut;

  final Future<void> Function()? onReplayTutorial;

  /// Shows *Load sample data*. It replaces the active split's workouts, so it
  /// is a development tool and stays out of release builds.
  final bool showSampleData;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  String? _busyAction;
  bool _confirmingMutation = false;
  final ScrollController _scrollController = ScrollController();

  @override
  void didUpdateWidget(covariant SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.scrollToTopRequest != oldWidget.scrollToTopRequest) {
      scrollToTop(context, _scrollController);
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _confirmMutation({
    required String title,
    required String message,
    required String actionLabel,
    required String progressLabel,
    required String successMessage,
    required Future<void> Function() persist,
    bool destructive = false,
  }) async {
    if (_busyAction != null || _confirmingMutation) return;
    setState(() => _confirmingMutation = true);
    try {
      final saved = await showAppDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder:
            (_) => PersistenceDialog(
              title: title,
              content: Text(message),
              actionLabel: actionLabel,
              progressLabel: progressLabel,
              failureMessage:
                  'Could not complete this action. Try again or cancel.',
              failureMessageFor:
                  (error) =>
                      error is SyncRequiredException ? error.message : null,
              onPersist: () async {
                if (mounted) setState(() => _busyAction = progressLabel);
                try {
                  await persist();
                } finally {
                  if (mounted) setState(() => _busyAction = null);
                }
              },
              destructive: destructive,
            ),
      );
      if (saved == true && mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(successMessage)));
      }
    } finally {
      if (mounted) {
        setState(() {
          _busyAction = null;
          _confirmingMutation = false;
        });
      }
    }
  }

  @override
  void initState() {
    super.initState();
    // Needed for the VERSION line. Cheap, cached in the provider, and harmless
    // if it fails — the label falls back to an em dash.
    context.read<UpdateProvider>().loadInstalledVersion();
  }

  String? _signedInEmail() {
    try {
      return SupabaseService.currentUser?.email;
    } catch (_) {
      return null;
    }
  }

  /// The tile's second line, which doubles as the result readout for a manual
  /// check — the outcome stays visible after the snackbar has gone.
  String _updateSubtitle(UpdateProvider updates) {
    if (updates.isPreview) return 'Preview update dialog';
    if (!UpdateService.isSupportedPlatform) {
      return 'Only available on Android';
    }
    switch (updates.status) {
      case UpdateStatus.checking:
        return 'Checking GitHub...';
      case UpdateStatus.available:
        return '${updates.release?.version.displayLabel ?? 'A new version'} is ready';
      case UpdateStatus.upToDate:
        return "You're up to date";
      case UpdateStatus.downloading:
        if (updates.isWaitingForNetwork) return 'Waiting for network...';
        return 'Downloading... ${(updates.progress * 100).round()}%';
      case UpdateStatus.downloaded:
        return '${updates.release?.version.displayLabel ?? 'The update'} is ready to install';
      case UpdateStatus.installing:
        return 'Opening the installer...';
      case UpdateStatus.failed:
        return updates.error ?? 'Last check failed';
      case UpdateStatus.idle:
        return 'Check GitHub for a new release';
    }
  }

  Future<void> _handleUpdateCheck(
    BuildContext context,
    UpdateProvider updates,
  ) async {
    // Already found one, or already working — reopen the dialog rather than
    // starting a second check on top of the first.
    if (updates.isUpdateAvailable || updates.isBusy) {
      await showUpdateDialog(context);
      return;
    }
    if (updates.status == UpdateStatus.checking) return;

    try {
      await updates.checkManually();
    } catch (e) {
      if (!context.mounted) return;
      _showError(context, 'Update check failed: $e');
      return;
    }
    if (!context.mounted) return;

    if (updates.isUpdateAvailable) {
      await showUpdateDialog(context);
      return;
    }

    // The user asked, so say something either way. Silence on a tapped button
    // reads as a bug.
    final failed = updates.status == UpdateStatus.failed;
    final ground = failed ? errorColor(context) : accentColor(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          failed ? updates.error ?? 'Update check failed' : "You're up to date",
          style: TextStyle(color: onColor(ground)),
        ),
        backgroundColor: ground,
      ),
    );
  }

  Future<void> _runSettingsAction(
    BuildContext context,
    Future<void> Function() action, {
    String progressLabel = 'Saving settings',
    String failureMessage = 'Could not complete this action. Try again.',
  }) async {
    if (_busyAction != null || _confirmingMutation) return;
    setState(() => _busyAction = progressLabel);
    try {
      await action();
    } catch (e) {
      if (!context.mounted) return;
      debugPrint('$progressLabel failed: $e');
      _showError(context, failureMessage);
    } finally {
      if (mounted) setState(() => _busyAction = null);
    }
  }

  void _showError(BuildContext context, String message) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          message,
          style: TextStyle(color: onColor(errorColor(context))),
        ),
        backgroundColor: errorColor(context),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final updates = context.watch<UpdateProvider>();
    final bg = backgroundColor(context);
    final surface = surfaceColor(context);
    final signedIn = widget.onSignOut != null || _signedInEmail() != null;

    return Scaffold(
      backgroundColor: bg,
      appBar: const AppHeader(
        automaticallyImplyLeading: false,
        title: Text('Settings'),
      ),
      body: Stack(
        children: [
          Positioned.fill(
            child: AbsorbPointer(
              absorbing: _busyAction != null || _confirmingMutation,
              child: Consumer<SettingsProvider>(
                builder: (context, settings, child) {
                  return SingleChildScrollView(
                    controller: _scrollController,
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _SettingsGroup(
                          title: 'Appearance',
                          children: [
                            _buildThemeChoice(context, settings),
                            _buildAccentChoice(context, settings),
                            _SwitchRow(
                              title: 'Plan colors in workouts',
                              subtitle:
                                  settings.planColorsInWorkouts
                                      ? 'Each workout uses its plan\'s color'
                                      : 'Every workout uses your accent color',
                              value: settings.planColorsInWorkouts,
                              onChanged:
                                  (value) => _runSettingsAction(
                                    context,
                                    () =>
                                        settings.setPlanColorsInWorkouts(value),
                                  ),
                            ),
                          ],
                        ),
                        _SettingsGroup(
                          title: 'Workout',
                          children: [
                            _buildWeightUnitChoice(context, settings),
                            _buildWeekStartChoice(context, settings),
                            _SwitchRow(
                              title: 'Coach',
                              // Off, the switch alone doesn't say what
                              // turning it on adds or where to find it.
                              subtitle:
                                  settings.coachEnabled
                                      ? kCoachOnDescription
                                      : kCoachOffDescription,
                              value: settings.coachEnabled,
                              onChanged:
                                  (value) => _runSettingsAction(
                                    context,
                                    () => settings.setCoachEnabled(value),
                                  ),
                            ),
                            // A row, not a gap: the group draws a rule between
                            // rows, so there is none without a Coach to ask.
                            if (settings.coachEnabled &&
                                context.read<CoachProvider?>() != null)
                              const _CoachProfileRow(),
                            if (settings.coachEnabled &&
                                context.read<CoachProvider?>() != null)
                              const _CoachKeyRow(),
                            _ActionRow(
                              title: 'Manage exercises',
                              subtitle: 'Rename and merge your exercises',
                              opensPage: true,
                              onTap:
                                  () => Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder:
                                          (_) => ExerciseManagementScreen(
                                            userId:
                                                context
                                                    .read<SplitProvider>()
                                                    .activeSplit
                                                    ?.userId,
                                          ),
                                    ),
                                  ),
                            ),
                          ],
                        ),
                        _SettingsGroup(
                          title: 'Data',
                          children: [
                            _ActionRow(
                              title: 'Export data',
                              subtitle: 'Save a backup of everything',
                              onTap: () => _exportData(context),
                            ),
                            _ActionRow(
                              title: 'Import data',
                              subtitle: 'Replace everything with a backup',
                              onTap: () => _importData(context),
                            ),
                            if (widget.showSampleData)
                              _ActionRow(
                                title: 'Load sample data',
                                subtitle: 'Development only',
                                onTap: () => _loadSampleData(context),
                              ),
                            _ActionRow(
                              title: 'Clear current split data',
                              subtitle: 'Delete its plans and history',
                              destructive: true,
                              onTap: () => _confirmClearData(context),
                            ),
                          ],
                        ),
                        if (signedIn)
                          _SettingsGroup(
                            title: 'Account',
                            children: [
                              _buildSyncRow(context),
                              _ActionRow(
                                title: 'Sign out',
                                onTap: () => _signOut(context),
                              ),
                            ],
                          )
                        else if (SupabaseService.isConfigured)
                          // Using the app without an account.
                          _SettingsGroup(
                            title: 'Account',
                            children: [
                              _ActionRow(
                                title: 'Sign in or create account',
                                subtitle:
                                    'Back up and sync. Your plans and workouts move into the account.',
                                opensPage: true,
                                onTap:
                                    () => Navigator.of(context).push(
                                      MaterialPageRoute<void>(
                                        builder:
                                            (_) =>
                                                const LoginScreen(asPage: true),
                                      ),
                                    ),
                              ),
                            ],
                          ),
                        _SettingsGroup(
                          title: 'About',
                          children: [
                            _ActionRow(
                              title: 'Check for updates',
                              subtitle: _updateSubtitle(updates),
                              // A new state crosses in; a download's
                              // percentage just counts in place. A fixed line
                              // never crosses.
                              subtitleState:
                                  updates.isPreview ||
                                          !UpdateService.isSupportedPlatform
                                      ? null
                                      : (
                                        updates.status,
                                        updates.isWaitingForNetwork,
                                      ),
                              onTap: () => _handleUpdateCheck(context, updates),
                            ),
                            if (UpdateService.isSupportedPlatform)
                              _SwitchRow(
                                title: 'Download updates on Wi-Fi',
                                subtitle: 'So installing takes seconds',
                                value: updates.autoDownload,
                                onChanged:
                                    (value) => _runSettingsAction(
                                      context,
                                      () => updates.setAutoDownload(value),
                                    ),
                              ),
                            if (widget.onReplayTutorial != null)
                              _ActionRow(
                                title: 'Replay tutorial',
                                onTap:
                                    () => _runSettingsAction(
                                      context,
                                      widget.onReplayTutorial!,
                                      progressLabel: 'Opening tutorial',
                                    ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 24),
                        // Left out until the installed version is known,
                        // rather than reading *Version —*.
                        if (updates.installedVersionLabel != '—') ...[
                          Text(
                            updates.installedVersionLabel,
                            textAlign: TextAlign.center,
                            style: AppTypography.figures(
                              fontSize: AppFontSize.bodySmall,
                              color: textSecondaryColor(context),
                            ),
                          ),
                          const SizedBox(height: 2),
                        ],
                        Text(
                          'Made by Aalish',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
          // Saving must not resize the viewport or move the controls being
          // used. The banner fades in over the page, and only for work still
          // going after a beat, so a save that finishes at once never
          // flashes it.
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: PatientProgress(
              child:
                  _busyAction == null
                      ? null
                      : SizedBox(
                        width: double.infinity,
                        child: Material(
                          color: surface,
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: ActionProgress(_busyAction!),
                          ),
                        ),
                      ),
            ),
          ),
        ],
      ),
    );
  }

  /// Asks, syncs and warns about anything unsynced (`confirmSignOut`), then
  /// signs out. AuthGate then shows the login screen.
  Future<void> _signOut(BuildContext context) async {
    if (_busyAction != null || _confirmingMutation) return;
    setState(() => _confirmingMutation = true);
    final bool leave;
    try {
      leave = await confirmSignOut(
        context,
        syncFirst: widget.syncBeforeSignOut ?? AdoptLocalData.syncBeforeSignOut,
      );
    } finally {
      if (mounted) setState(() => _confirmingMutation = false);
    }
    if (!leave || !context.mounted) return;
    await _runSettingsAction(
      context,
      widget.onSignOut ?? AdoptLocalData.signOut,
      progressLabel: 'Signing out',
    );
  }

  /// The account's sync state, with *Retry* while there is work left to send.
  /// The split limit, said plainly when it is why something didn't sync.
  String? _splitLimitDetail(BuildContext context) {
    final over = SyncService.instance.splitsOverLimit;
    if (over.isEmpty) return null;
    final names = [
      for (final id in over)
        if (HiveService.getSplitById(id) case final split?) split.name,
    ];
    return splitLimitMessage(names);
  }

  Widget _buildSyncRow(BuildContext context) {
    final email = _signedInEmail();
    return StreamBuilder<void>(
      stream: SyncService.instance.statusChanges,
      builder: (context, _) {
        final status = SyncService.instance.status;
        final detail = switch (status) {
          SyncStatus.savedOnDevice => 'Saved on this device',
          SyncStatus.pending => 'Waiting to sync',
          SyncStatus.synced => 'Synced',
          SyncStatus.upgradeRequired => 'Update OpenGym to sync',
          SyncStatus.retryableError => "Couldn't sync, saved on this device",
          SyncStatus.notAllSynced =>
            _splitLimitDetail(context) ??
                switch (SyncService.instance.rejectedCount) {
                  1 => "1 change couldn't sync. Retry, or update OpenGym",
                  final count =>
                    "$count changes couldn't sync. Retry, or update OpenGym",
                },
        };
        final canRetry =
            status == SyncStatus.retryableError ||
            status == SyncStatus.pending ||
            status == SyncStatus.notAllSynced;
        return ConstrainedBox(
          constraints: const BoxConstraints(minHeight: _rowMinHeight),
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 10, 8, 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        email ?? 'Signed in',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _rowTitleStyle(context),
                      ),
                      // One status crosses to the next in place.
                      StateSwitcher(
                        animateSize: true,
                        child: Text(
                          detail,
                          key: ValueKey(status),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                ),
                // Retry fades in or out.
                StateSwitcher(
                  animateSize: true,
                  alignment: AlignmentDirectional.centerEnd,
                  child:
                      canRetry
                          ? TextButton(
                            key: const ValueKey('retry'),
                            onPressed:
                                () => _runSettingsAction(
                                  context,
                                  () => SyncService.instance.syncNow(
                                    fullReconciliation: true,
                                  ),
                                  progressLabel: 'Syncing',
                                ),
                            child: const Text('Retry'),
                          )
                          : const SizedBox.shrink(key: ValueKey('no-retry')),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildThemeChoice(BuildContext context, SettingsProvider settings) {
    return _ChoiceRow(
      title: 'Theme',
      child: SegmentTrack<ThemeMode>(
        values: const [ThemeMode.dark, ThemeMode.light, ThemeMode.system],
        labelFor:
            (mode) => switch (mode) {
              ThemeMode.dark => 'Dark',
              ThemeMode.light => 'Light',
              ThemeMode.system => 'System',
            },
        selected: settings.themeMode,
        onSelected:
            (mode) =>
                _runSettingsAction(context, () => settings.setThemeMode(mode)),
      ),
    );
  }

  /// Switching converts what is shown and how typed weights are read; stored
  /// weights stay in kilograms.
  Widget _buildWeightUnitChoice(
    BuildContext context,
    SettingsProvider settings,
  ) {
    return _ChoiceRow(
      title: 'Weight unit',
      child: SegmentTrack<String>(
        key: const ValueKey('weight-unit-selector'),
        values: const [kWeightUnitKg, kWeightUnitLbs],
        labelFor: (unit) => unit == kWeightUnitLbs ? 'Pounds' : 'Kilograms',
        selected: normalizeWeightUnit(settings.weightUnit),
        onSelected:
            (unit) =>
                _runSettingsAction(context, () => settings.setWeightUnit(unit)),
      ),
    );
  }

  Widget _buildWeekStartChoice(
    BuildContext context,
    SettingsProvider settings,
  ) {
    return _ChoiceRow(
      title: 'Week starts on',
      child: SegmentTrack<int>(
        key: const ValueKey('week-start-selector'),
        values: SettingsProvider.weekStartChoices,
        labelFor: (day) => kWeekdayNames[day - 1],
        selected: settings.weekStartsOn,
        onSelected:
            (day) => _runSettingsAction(
              context,
              () => settings.setWeekStartsOn(day),
            ),
      ),
    );
  }

  Widget _buildAccentChoice(BuildContext context, SettingsProvider settings) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    const columns = 4;
    const gap = 8.0;
    final count = SettingsProvider.accents.length;
    final rows = (count / columns).ceil();

    return _ChoiceRow(
      title: 'Accent color',
      labelsControl: false,
      // Equal-width cells in a fixed grid, so the eight options always fill
      // complete rows instead of wrapping to a ragged last line.
      child: Column(
        children: [
          for (var row = 0; row < rows; row++) ...[
            if (row > 0) const SizedBox(height: gap),
            Row(
              children: [
                for (var col = 0; col < columns; col++) ...[
                  if (col > 0) const SizedBox(width: gap),
                  Expanded(
                    child:
                        row * columns + col < count
                            ? _buildColorBox(
                              context,
                              row * columns + col,
                              settings,
                              isDark,
                            )
                            : const SizedBox.shrink(),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildColorBox(
    BuildContext context,
    int index,
    SettingsProvider settings,
    bool isDark,
  ) {
    final option = SettingsProvider.accents[index];
    final isSelected = settings.accentIndex == index;
    final brightness = isDark ? Brightness.dark : Brightness.light;
    // The accent's fill tone, resolved through the same solver the theme uses:
    // the ground its buttons, bars and selected chips are painted in, so this
    // swatch is exactly the colour that selecting it will paint. (The ink
    // tone, used for accent text, is darker than this in light mode.)
    final swatch = accentFillToneFor(option.seed, brightness);
    // The ring is the accent's ink tone, which is solved to read on every
    // ground, so the choice stays visible on the card round the swatches.
    final ring = accentToneFor(option.seed, brightness);

    return Semantics(
      label: '${option.name} accent',
      button: true,
      selected: isSelected,
      excludeSemantics: true,
      child: InkWell(
        key: ValueKey('accent-swatch-$index'),
        onTap:
            () => _runSettingsAction(
              context,
              () => settings.setAccentColor(index),
            ),
        borderRadius: AppRadius.button,
        // Bare swatches: the colour itself is the control, and the choice is
        // a ring round it rather than a tile behind it.
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 76),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // The ring and the check settle together.
              AnimatedContainer(
                duration: AppMotion.of(context, AppMotion.quick),
                curve: AppMotion.curve,
                width: 42,
                height: 42,
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  // Constant width so selecting never shifts the layout.
                  border: Border.all(
                    // Fades from the accent's own hue, not from black.
                    color: isSelected ? ring : ring.withAlpha(0),
                    width: 2,
                  ),
                ),
                child: Container(
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: swatch,
                    shape: BoxShape.circle,
                  ),
                  child: StateSwitcher(
                    alignment: Alignment.center,
                    child:
                        isSelected
                            ? Icon(
                              LucideIcons.check,
                              key: const ValueKey('check'),
                              size: 18,
                              color: onColor(swatch),
                            )
                            : const SizedBox.shrink(key: ValueKey('none')),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                option.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: textPrimaryColor(context),
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _loadSampleData(BuildContext context) {
    final splitId = context.read<SplitProvider>().activeSplitId;
    final plans = context.read<WorkoutPlanProvider>();
    final sessions = context.read<WorkoutSessionProvider>();
    final training = context.read<TrainingBlockProvider?>();
    _confirmMutation(
      title: 'Load sample data?',
      message:
          'This will replace workout data in the active split with fresh sample plans and workouts.',
      actionLabel: 'Load',
      progressLabel: 'Loading sample data',
      successMessage: 'Sample data refreshed',
      persist: () async {
        try {
          if (widget.onLoadSampleData != null) {
            await widget.onLoadSampleData!();
          } else {
            if (splitId == null) throw StateError('No active split available.');
            await SampleDataSeeder.seedSampleData(splitId: splitId);
          }
        } finally {
          plans.loadPlans();
          sessions.loadSessions();
          training?.reload();
        }
      },
    );
  }

  /// Straight to the share sheet: a backup changes nothing, so there is
  /// nothing to confirm, and closing the sheet backs out.
  Future<void> _exportData(BuildContext context) {
    final settings = context.read<SettingsProvider>();
    final splits = context.read<SplitProvider>();
    return _runSettingsAction(
      context,
      () async {
        final activeSplitId = splits.activeSplitId;
        if (activeSplitId == null) {
          throw StateError('No active split available.');
        }
        final result = BackupService.exportData(
          sourceAccountId: SupabaseService.currentUserId,
          splits: HiveService.getAllSplitsRaw(),
          activeSplitId: activeSplitId,
          plans: HiveService.getAllPlansRaw(),
          sessions: HiveService.getAllSessionsRaw(),
          blocks: HiveService.getAllTrainingBlocksRaw(),
          weeks: HiveService.getAllTrainingWeeksRaw(),
          progress: HiveService.getAllWorkoutProgressRaw(),
          exerciseDefinitions: ExerciseCatalog.stored,
          settings: {
            'themeMode': settings.themeMode.index,
            'accentIndex': settings.accentIndex,
            'weightUnit': settings.weightUnit,
            'weekStartsOn': settings.weekStartsOn,
            'planColorsInWorkouts': settings.planColorsInWorkouts,
          },
        );
        final shared = await SharePlus.instance.share(
          ShareParams(
            files: [
              XFile.fromData(
                utf8.encode(result.jsonString),
                name: result.fileName,
                mimeType: 'application/json',
              ),
            ],
            // A file made from bytes has no name of its own on a phone.
            fileNameOverrides: [result.fileName],
            text: 'OpenGym Backup',
          ),
        );
        if (!context.mounted) return;
        // The sheet can be closed without choosing where the file goes.
        final saved = shared.status != ShareResultStatus.dismissed;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              saved ? 'Backup exported successfully' : 'No backup was saved',
            ),
          ),
        );
      },
      progressLabel: 'Exporting backup',
      failureMessage: 'Could not export the backup. Try again.',
    );
  }

  Future<void> _importData(BuildContext context) async {
    if (_busyAction != null || _confirmingMutation) return;
    setState(() => _busyAction = 'Reading backup');
    try {
      final pickedFile = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      if (!context.mounted || pickedFile == null) return;
      final jsonString = utf8.decode(await pickedFile.readAsBytes());
      if (!context.mounted) return;
      final userId = SupabaseService.currentUserId;
      final imported = BackupService.importData(jsonString, userId: userId);
      if (!imported.success) {
        _showError(
          context,
          imported.errorMessage ??
              'Could not read the backup. Choose another file.',
        );
        return;
      }
      final settingsError = _validateImportedSettings(imported.settings!);
      if (settingsError != null) {
        _showError(context, settingsError);
        return;
      }
      final settings = context.read<SettingsProvider>();
      final plans = context.read<WorkoutPlanProvider>();
      final sessions = context.read<WorkoutSessionProvider>();
      final training = context.read<TrainingBlockProvider?>();
      final splits = context.read<SplitProvider>();
      setState(() => _busyAction = null);
      await _confirmMutation(
        title: 'Import backup?',
        message:
            "Your plans, history and app settings will be replaced by the "
            "backup's. This can't be undone.",
        actionLabel: 'Import',
        progressLabel: 'Importing backup',
        successMessage: 'Backup imported successfully',
        destructive: true,
        persist: () async {
          // Retain this validated backup in the dialog for retries.
          try {
            await HiveService.replaceAllWorkoutData(
              userId: userId,
              splits: imported.splits!,
              activeSplitId: imported.activeSplitId!,
              plans: imported.plans!,
              sessions: imported.sessions!,
              blocks: imported.blocks!,
              weeks: imported.weeks!,
              progress: imported.progress!,
              exerciseDefinitions: imported.graph!.exerciseDefinitions,
              settings: imported.settings!,
              operationId: imported.operationId,
            );
            await settings.reload();
            SyncService.instance.scheduleSync();
          } finally {
            // A settings write may fail after the workout data was replaced.
            // Always reconcile the visible workspace with persisted data.
            splits.loadSplits();
            plans.loadPlans();
            sessions.loadSessions();
            training?.reload();
          }
        },
      );
    } catch (error) {
      debugPrint('Failed to read backup: $error');
      if (context.mounted) {
        _showError(
          context,
          'Could not read the backup. Try choosing the file again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busyAction = null);
    }
  }

  void _confirmClearData(BuildContext context) {
    final split = context.read<SplitProvider>().activeSplit;
    if (split == null) {
      _showError(context, 'Select a split before clearing its data.');
      return;
    }
    final plans = context.read<WorkoutPlanProvider>();
    final sessions = context.read<WorkoutSessionProvider>();
    final training = context.read<TrainingBlockProvider?>();
    _confirmMutation(
      title: 'Clear split data?',
      message:
          'Every plan and workout in “${split.name}” will be deleted. Your '
          "other splits stay. This can't be undone.",
      actionLabel: 'Clear split data',
      progressLabel: 'Clearing split data',
      successMessage: 'Data cleared for “${split.name}”',
      destructive: true,
      persist: () async {
        try {
          await (widget.onClearData ?? SampleDataSeeder.clearDataForSplit)(
            split.id,
          );
        } finally {
          plans.loadPlans();
          sessions.loadSessions();
          training?.reload();
        }
      },
    );
  }

  String? _validateImportedSettings(Map<String, dynamic> settings) {
    final themeMode = settings['themeMode'];
    final accentIndex = settings['accentIndex'];
    final weightUnit = settings['weightUnit'];
    // Optional: backups from before these settings existed leave them out.
    final weekStartsOn = settings['weekStartsOn'];
    final planColors = settings['planColorsInWorkouts'];
    if (themeMode is! int ||
        themeMode < 0 ||
        themeMode >= ThemeMode.values.length ||
        accentIndex is! int ||
        accentIndex < 0 ||
        accentIndex >= SettingsProvider.accents.length ||
        weightUnit is! String ||
        (weightUnit != 'kg' && weightUnit != 'lbs') ||
        (weekStartsOn != null && !SettingsProvider.isWeekday(weekStartsOn)) ||
        (planColors != null && planColors is! bool)) {
      return 'Invalid settings in backup';
    }
    return null;
  }
}

/// Every row in a group is at least this tall, so each is a full tap target.
const double _rowMinHeight = 56;

TextStyle? _rowTitleStyle(BuildContext context, {Color? color}) => Theme.of(
  context,
).textTheme.titleMedium?.copyWith(color: color ?? textPrimaryColor(context));

/// A quiet label over one raised card that holds a few related rows, split
/// by hairlines. The card, not a large heading, is what groups them.
class _SettingsGroup extends StatelessWidget {
  final String title;
  final List<Widget> children;

  const _SettingsGroup({required this.title, required this.children});

  @override
  Widget build(BuildContext context) {
    final rule = hairlineColor(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(4, 20, 4, 8),
          child: Semantics(
            header: true,
            child: Text(
              title,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                color: textSecondaryColor(context),
              ),
            ),
          ),
        ),
        RaisedCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0)
                  Divider(height: 1, thickness: 1, indent: 16, color: rule),
                children[i],
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// A setting picked from a few options: its name, then the control under it.
class _ChoiceRow extends StatelessWidget {
  final String title;
  final Widget child;

  /// Names the control after the row for a screen reader. Off for a control
  /// whose options already carry their own labels.
  final bool labelsControl;

  const _ChoiceRow({
    required this.title,
    required this.child,
    this.labelsControl = true,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: _rowTitleStyle(context)),
          const SizedBox(height: 12),
          labelsControl ? Semantics(label: title, child: child) : child,
        ],
      ),
    );
  }
}

/// What the Coach knows about the user, to fill in before the first chat.
class _CoachProfileRow extends StatefulWidget {
  const _CoachProfileRow();

  @override
  State<_CoachProfileRow> createState() => _CoachProfileRowState();
}

class _CoachProfileRowState extends State<_CoachProfileRow> {
  @override
  void initState() {
    super.initState();
    context.read<CoachProvider?>()?.loadMemory();
  }

  @override
  Widget build(BuildContext context) => _ActionRow(
    title: 'About you',
    subtitle: 'Your goal, days, equipment and injuries, for the Coach',
    opensPage: true,
    onTap: () => showCoachProfileSheet(context),
  );
}

/// The Coach's Gemini key: whether one is saved, and the way to replace or
/// remove it. The key itself is never shown.
class _CoachKeyRow extends StatefulWidget {
  const _CoachKeyRow();

  @override
  State<_CoachKeyRow> createState() => _CoachKeyRowState();
}

class _CoachKeyRowState extends State<_CoachKeyRow> {
  @override
  void initState() {
    super.initState();
    context.read<CoachProvider?>()?.loadKey();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.select<CoachProvider?, CoachKeyState>(
      (coach) => coach?.keyState ?? CoachKeyState.unknown,
    );
    return _ActionRow(
      title: 'Coach key',
      subtitle: switch (state) {
        CoachKeyState.present => 'Saved on this device. Change or remove it.',
        CoachKeyState.missing => 'Not set. Add your free Google AI Studio key.',
        CoachKeyState.unknown => 'Your Google AI Studio key',
      },
      subtitleState: state,
      opensPage: true,
      onTap: () => showCoachKeySheet(context),
    );
  }
}

/// A row that does something when tapped. Only a row that opens another page
/// carries a chevron; one that opens a dialog or runs at once does not.
class _ActionRow extends StatelessWidget {
  final String title;
  final String? subtitle;
  final VoidCallback onTap;
  final bool opensPage;
  final bool destructive;

  /// What the subtitle reports. When it changes, the subtitle crosses to the
  /// new one; while it holds, the text just updates in place.
  final Object? subtitleState;

  const _ActionRow({
    required this.title,
    required this.onTap,
    this.subtitle,
    this.opensPage = false,
    this.destructive = false,
    this.subtitleState,
  });

  @override
  Widget build(BuildContext context) {
    final subtitle = this.subtitle;
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: _rowMinHeight),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: _rowTitleStyle(
                        context,
                        color: destructive ? errorColor(context) : null,
                      ),
                    ),
                    if (subtitle != null)
                      StateSwitcher(
                        animateSize: true,
                        child: Text(
                          subtitle,
                          key: ValueKey(subtitleState ?? subtitle),
                          // Tabular figures keep version numbers and the
                          // download percentage from shifting width.
                          style: Theme.of(
                            context,
                          ).textTheme.bodySmall?.copyWith(
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (opensPage) ...[
                const SizedBox(width: 12),
                Icon(
                  LucideIcons.chevronRight,
                  color: textSecondaryColor(context),
                  size: 20,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// An on/off setting. The card is its ground, so the tile paints none.
class _SwitchRow extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  const _SwitchRow({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      contentPadding: const EdgeInsetsDirectional.fromSTEB(16, 2, 12, 2),
      title: Text(title, style: _rowTitleStyle(context)),
      // A subtitle that changes with the switch crosses to the new line, and
      // the row eases to its new height rather than shoving what's below.
      subtitle: StateSwitcher(
        animateSize: true,
        child: Text(
          subtitle,
          key: ValueKey(subtitle),
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ),
      value: value,
      onChanged: onChanged,
    );
  }
}
