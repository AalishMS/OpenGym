import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import 'auth/auth_gate.dart';
import 'auth/data_preparation_failure.dart';
import 'auth/training_data_gate.dart';
import 'auth/unreadable_ledger_screen.dart';
import 'navigation/app_navigation_observer.dart';
import 'providers/coach_provider.dart';
import 'providers/settings_provider.dart';
import 'providers/split_provider.dart';
import 'providers/training_block_provider.dart';
import 'providers/update_provider.dart';
import 'providers/workout_plan_provider.dart';
import 'providers/workout_session_provider.dart';
import 'screens/intro_screen.dart';
import 'services/adopt_local_data.dart';
import 'services/coach/coach_memory.dart';
import 'services/hive_service.dart';
import 'services/launch_theme.dart';
import 'services/local_only_mode.dart';
import 'services/recovery_ledger.dart';
import 'services/supabase_service.dart';
import 'services/sync_service.dart';
import 'services/training_block_migration.dart';
import 'services/tutorial_preferences.dart';
import 'theme/app_theme.dart';
import 'utils/memo.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // The app draws one weight of the icon font. Without this the package's six
  // other weights ship whole, about 1.5 MB of the download.
  LucideIcons.forceCompileTimeTreeShaking();
  registerFontLicenses();

  bool showIntro = false;
  var storageReady = false;
  try {
    showIntro = await loadIntroPending();
    // Needs the intro flag just recorded: an installation from before the
    // system default keeps light instead of changing appearance on update.
    await SettingsProvider.preload();
    await Future.wait([
      HiveService.init(),
      SupabaseService.init(),
      LocalOnlyMode.load(),
    ]);
    await SyncService.instance.restoreNegotiatedSchemas();
    storageReady = true;
    await AdoptLocalData.prepareAtStartup();
  } catch (e) {
    debugPrint('Local startup error: $e');
    // Retrying can't read the record either: it has its own way out.
    if (unreadableLedgerIn(e) case final ledger?) {
      runApp(
        MaterialApp(
          home: UnreadableLedgerScreen(
            error: ledger,
            onContinue: () async => main(),
          ),
        ),
      );
      return;
    }
    runApp(
      MaterialApp(
        home: DataPreparationFailure(
          onRetry:
              e is TrainingPreparationException
                  ? () async {
                    await AdoptLocalData.prepareAtStartup();
                    runApp(MyApp(showIntro: showIntro));
                  }
                  : () async => main(),
          onExport:
              () => exportTrainingSafetyCopy(
                e is TrainingPreparationException ? e.safetySnapshotPath : null,
              ),
          // Local-only use is remembered, so without a way out this screen
          // would greet every launch.
          onLeaveLocalOnly:
              storageReady &&
                      LocalOnlyMode.active.value &&
                      SupabaseService.isConfigured
                  ? () async {
                    await LocalOnlyMode.end();
                    runApp(MyApp(showIntro: showIntro));
                  }
                  : null,
        ),
      ),
    );
    return;
  }

  runApp(MyApp(showIntro: showIntro));
}

/// The [UnreadableLedgerException] that stopped startup, when one did,
/// whether thrown as it is or inside a preparation failure.
UnreadableLedgerException? unreadableLedgerIn(Object error) => switch (error) {
  UnreadableLedgerException() => error,
  TrainingPreparationException(cause: UnreadableLedgerException cause) => cause,
  _ => null,
};

/// The bundled fonts' licences, for the licences page. The fonts themselves
/// are declared in pubspec.yaml, so the engine has them before the first
/// frame.
void registerFontLicenses() {
  LicenseRegistry.addLicense(() async* {
    for (final family in ['Manrope', 'JetBrainsMono']) {
      final license = await rootBundle.loadString(
        'assets/fonts/$family-OFL.txt',
      );
      yield LicenseEntryWithLineBreaks([family], license);
    }
  });
}

/// Decide before Hive's startup migration marks a fresh installation as old.
Future<bool> loadIntroPending() async {
  return TutorialPreferences.loadIntroPending();
}

class MyApp extends StatefulWidget {
  final bool showIntro;

  const MyApp({this.showIntro = false, super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> with WidgetsBindingObserver {
  AppNavigationObserver _navigationObserver = AppNavigationObserver();
  late WorkoutPlanProvider _workoutPlanProvider;
  late WorkoutSessionProvider _workoutSessionProvider;
  late SettingsProvider _settingsProvider;
  late SplitProvider _splitProvider;
  late CoachProvider _coachProvider;
  late bool _showIntro;
  late final TrainingBlockProvider _trainingBlockProvider;
  final _lightTheme = Memo<ThemeData>();
  final _darkTheme = Memo<ThemeData>();
  GlobalKey<NavigatorState> _accountNavigatorKey = GlobalKey<NavigatorState>();
  String? _navigatorUserId = SupabaseService.currentUserId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _showIntro = widget.showIntro;
    _splitProvider = SplitProvider();
    _workoutPlanProvider = WorkoutPlanProvider(_splitProvider);
    _workoutSessionProvider = WorkoutSessionProvider(_splitProvider);
    _trainingBlockProvider = TrainingBlockProvider(
      splitProvider: _splitProvider,
    );
    _settingsProvider = SettingsProvider();
    _coachProvider = CoachProvider(
      splitProvider: _splitProvider,
      memory: const DeviceCoachMemory(),
    );
    // The settings are already read here, so nothing would announce them.
    _syncCoachSettings();
    _settingsProvider.addListener(_syncCoachSettings);
    _syncLaunchTheme();
    _settingsProvider.addListener(_syncLaunchTheme);
  }

  void _syncCoachSettings() {
    _coachProvider
      ..enabled = _settingsProvider.coachEnabled
      ..weightUnit = _settingsProvider.weightUnit;
  }

  /// The theme Android was last told of, for the next launch screen.
  ThemeMode? _launchTheme;

  void _syncLaunchTheme() {
    final mode = _settingsProvider.themeMode;
    if (mode == _launchTheme) return;
    _launchTheme = mode;
    unawaited(LaunchTheme.follow(mode));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _settingsProvider.removeListener(_syncCoachSettings);
    _settingsProvider.removeListener(_syncLaunchTheme);
    _trainingBlockProvider.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      SyncService.instance.syncNow(givesWay: true);
    }
  }

  Future<void> _finishIntro({bool skipTutorial = false}) async {
    await TutorialPreferences.finishIntro(skipTutorial: skipTutorial);
    if (mounted) setState(() => _showIntro = false);
  }

  void _onAccountChanged(String? userId) {
    if (!mounted || userId == _navigatorUserId) return;
    setState(() {
      _navigatorUserId = userId;
      _accountNavigatorKey = GlobalKey<NavigatorState>();
      _navigationObserver = AppNavigationObserver();
    });
    _coachProvider.resetForAccount();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: _splitProvider),
        ChangeNotifierProvider.value(value: _trainingBlockProvider),
        ChangeNotifierProvider.value(value: _workoutPlanProvider),
        ChangeNotifierProvider.value(value: _workoutSessionProvider),
        ChangeNotifierProvider.value(value: _settingsProvider),
        ChangeNotifierProvider.value(value: _coachProvider),
        // Created here rather than in _initialize because it holds no state
        // that has to exist before the first frame — the check itself is
        // kicked off by AppShell once the UI is up.
        ChangeNotifierProvider(create: (_) => UpdateProvider()),
      ],
      child: Consumer<SettingsProvider>(
        builder: (context, settings, child) {
          // One seed, both themes. Each `buildTheme` call solves the seed into
          // roles against its own brightness's ground, which is what makes light
          // mode a real theme rather than the dark palette on a pale page.
          // Solved again only for a new seed: any setting rebuilds this.
          final seed = settings.accentSeed;

          return MaterialApp(
            navigatorKey: _accountNavigatorKey,
            navigatorObservers: [_navigationObserver],
            title: 'OpenGym',
            debugShowCheckedModeBanner: false,
            theme: _lightTheme([
              seed,
            ], () => buildTheme(seed, Brightness.light)),
            darkTheme: _darkTheme([
              seed,
            ], () => buildTheme(seed, Brightness.dark)),
            themeMode: settings.themeMode,
            builder:
                (context, navigator) =>
                    _showIntro
                        ? navigator!
                        : AuthGate(
                          onAccountChanged: _onAccountChanged,
                          child: TrainingDataGate(child: navigator!),
                        ),
            home:
                _showIntro
                    ? IntroScreen(
                      onFinish: _finishIntro,
                      onSkip: () => _finishIntro(skipTutorial: true),
                    )
                    : const AuthenticatedHome(),
          );
        },
      ),
    );
  }
}
