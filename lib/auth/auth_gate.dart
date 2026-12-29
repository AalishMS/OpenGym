import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../app_shell.dart';
import '../providers/coach_provider.dart';
import '../providers/split_provider.dart';
import '../providers/workout_plan_provider.dart';
import '../providers/workout_session_provider.dart';
import '../screens/login_screen.dart';
import '../services/adopt_local_data.dart';
import '../services/local_only_mode.dart';
import '../services/supabase_service.dart';
import '../services/training_block_migration.dart';
import '../theme/app_theme.dart';
import '../widgets/floating_notice.dart';
import '../widgets/motion/patient_progress.dart';
import '../widgets/motion/surface_fade.dart';
import 'add_local_data_screen.dart';
import 'auth_error_message.dart';
import 'data_preparation_failure.dart';

const String _kOfflineTitle = "You're offline";
const String _kOfflineDetail =
    'Your workouts are saved on this device and will sync when you reconnect.';

/// How long the offline notice stays before it leaves on its own. Closing it
/// either way starts the same cooldown, so a retrying token refresh can't keep
/// bringing it back.
const Duration kOfflineNoticeDuration = Duration(seconds: 6);

class AuthGate extends StatefulWidget {
  /// Wrap the app Navigator so incoming recovery is visible above pushed routes.
  final Widget child;
  final ValueChanged<String?> onAccountChanged;

  const AuthGate({
    required this.child,
    required this.onAccountChanged,
    super.key,
  });

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  StreamSubscription<AuthState>? _subscription;
  bool _recoveringPassword = SupabaseService.passwordRecoveryPending;
  String? _recoveryUserId =
      SupabaseService.passwordRecoveryPending
          ? SupabaseService.auth.currentSession?.user.id
          : null;
  bool _requestingPasswordReset =
      kIsWeb && Uri.base.queryParameters['reset_password'] == 'true';
  bool _authStateReady = false;
  String? _authError;
  bool _authErrorIsOffline = false;
  Timer? _offlineNoticeCooldown;
  String? _presentedUserId = SupabaseService.currentUserId;

  @override
  void initState() {
    super.initState();
    if (!SupabaseService.isConfigured) return;
    LocalOnlyMode.active.addListener(_onLocalOnlyChanged);
    _subscription = SupabaseService.auth.onAuthStateChange.listen(
      (state) {
        if (!mounted) return;
        final userId = state.session?.user.id;
        if (userId != _presentedUserId) {
          _offlineNoticeCooldown?.cancel();
          _offlineNoticeCooldown = null;
          _presentedUserId = userId;
          widget.onAccountChanged(userId);
        }
        setState(() {
          _authStateReady = true;
          _authError = null;
          _authErrorIsOffline = false;
          if (state.event == AuthChangeEvent.passwordRecovery) {
            _requestingPasswordReset = false;
            _recoveringPassword = true;
            _recoveryUserId = state.session?.user.id;
            SupabaseService.passwordRecoveryPending = true;
          } else if (state.event == AuthChangeEvent.signedOut ||
              (_recoveringPassword &&
                  state.session?.user.id != _recoveryUserId)) {
            _recoveringPassword = false;
            _recoveryUserId = null;
            SupabaseService.passwordRecoveryPending = false;
          } else if (state.event == AuthChangeEvent.signedIn) {
            _requestingPasswordReset = false;
          }
        });
      },
      onError: (Object error) {
        if (!mounted) return;
        setState(() {
          _authStateReady = true;
          final offline = isNetworkError(error);
          // Refresh retries must respect dismissal, even across successful auth
          // events. Only a new account or the cooldown expiry resets it.
          if (offline && _offlineNoticeCooldown != null) return;
          _authErrorIsOffline = offline;
          // A background token refresh with no network lands here too; it is
          // retried automatically and the next auth event clears the notice.
          _authError =
              offline
                  ? '$_kOfflineTitle. $_kOfflineDetail'
                  : error is AuthRetryableFetchException
                  ? kServerUnavailableMessage
                  : 'Could not verify the sign-in or reset link. Request a new link and open it on this device within ${SupabaseService.emailLinkMinutes} minutes.';
        });
      },
    );
  }

  @override
  void dispose() {
    LocalOnlyMode.active.removeListener(_onLocalOnlyChanged);
    _offlineNoticeCooldown?.cancel();
    _subscription?.cancel();
    super.dispose();
  }

  void _onLocalOnlyChanged() {
    if (mounted) setState(() {});
  }

  void _dismissAuthError() {
    setState(() {
      if (_authErrorIsOffline) {
        _offlineNoticeCooldown?.cancel();
        _offlineNoticeCooldown = Timer(const Duration(minutes: 30), () {
          _offlineNoticeCooldown = null;
        });
      }
      _authError = null;
      _authErrorIsOffline = false;
    });
  }

  /// Every gate message is a headline sentence followed by advice; the notice
  /// shows the headline as its title and the advice beneath it.
  Widget _buildNotice(String message) {
    final split = message.indexOf('. ');
    final title = split < 0 ? message : message.substring(0, split);
    final detail = split < 0 ? null : message.substring(split + 2);
    return FloatingNotice(
      key: ValueKey(message),
      icon:
          _authErrorIsOffline ? LucideIcons.cloudOff : LucideIcons.circleAlert,
      title: title,
      detail: detail,
      isError: !_authErrorIsOffline,
      // Being offline is information, not a problem to solve, so it leaves on
      // its own. A failed link or server error waits to be read.
      autoDismissAfter: _authErrorIsOffline ? kOfflineNoticeDuration : null,
      // An outgoing notice is still mounted while it animates away; its timer
      // or a late swipe must not close the message that replaced it.
      onDismiss: () {
        if (_authError == message) _dismissAuthError();
      },
    );
  }

  // The page colour under every surface, so one arriving fades in from the
  // page rather than from black.
  @override
  Widget build(BuildContext context) => Overlay.wrap(
    child: ColoredBox(
      color: backgroundColor(context),
      child: _buildContent(context),
    ),
  );

  /// Whether the last surface shown was password recovery, so the app it
  /// uncovers fades back in.
  bool _showedRecovery = false;

  /// The surface in place and its identity. Each surface fades in on the page
  /// colour where it replaces another (login, password recovery, the app
  /// uncovered when recovery finishes), and what it replaces is removed at
  /// once rather than kept beside it: on an account change that would be the
  /// previous account's app, its routes and its focus.
  Widget _buildContent(BuildContext context) {
    // Offline-only build (no Supabase config): behave exactly like before.
    if (!SupabaseService.isConfigured) {
      return widget.child;
    }
    final showedRecovery = _showedRecovery;
    _showedRecovery = false;
    // Local-only use opens the app without the sign-in check: no session is
    // stored, so there is nothing to check and no network to wait for. The
    // app fades in through AuthenticatedHome once its data is ready, as it
    // does after signing in.
    if (LocalOnlyMode.active.value &&
        !_requestingPasswordReset &&
        SupabaseService.auth.currentSession == null) {
      return SurfaceFade(
        identity: 'local-only',
        enabled: false,
        child: KeyedSubtree(
          key: const ValueKey('local-only-content'),
          child: widget.child,
        ),
      );
    }
    // Wait for the SDK's replayed event before preparing account data. A
    // recovered session may already exist when this widget is first mounted.
    if (!_authStateReady) {
      return SurfaceFade(
        identity: 'checking',
        child: Scaffold(
          body: Center(
            child: Semantics(
              label: 'Checking sign-in',
              liveRegion: true,
              child: const PatientProgress(child: CircularProgressIndicator()),
            ),
          ),
        ),
      );
    }
    final session = SupabaseService.auth.currentSession;
    if (session != null && !_requestingPasswordReset) {
      final recovering =
          _recoveringPassword && session.user.id == _recoveryUserId;
      _showedRecovery = recovering;
      // A reset link opened in local-only use signs in to that account, and
      // the app under the recovery screen would adopt this device's data
      // into it before the new password is saved. So the app isn't built
      // until the reset is done; cancelling it returns to local-only use
      // with nothing moved.
      final holdApp = recovering && LocalOnlyMode.active.value;
      return SurfaceFade(
        identity:
            recovering ? 'password-recovery:${session.user.id}' : 'signed-in',
        // The app arriving from login or the sign-in check fades in through
        // AuthenticatedHome once its data is ready; a second fade here would
        // only dim it. The gate fades it back in only when it uncovers it.
        enabled: recovering || showedRecovery,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Offstage(
              offstage: recovering,
              child: Focus(
                descendantsAreFocusable: !recovering,
                descendantsAreTraversable: !recovering,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (!holdApp)
                      KeyedSubtree(
                        key: const ValueKey('signed-in-content'),
                        child: widget.child,
                      ),
                    // Floats over the app rather than pushing every screen
                    // down.
                    FloatingNoticeHost(
                      notice:
                          _authError != null && !recovering
                              ? _buildNotice(_authError!)
                              : null,
                    ),
                  ],
                ),
              ),
            ),
            if (recovering)
              LoginScreen(
                key: ValueKey('password-recovery:${session.user.id}'),
                passwordRecovery: true,
                initialError: _authError,
                onPasswordRecovered:
                    () => setState(() {
                      _recoveringPassword = false;
                      _recoveryUserId = null;
                      _authError = null;
                      SupabaseService.passwordRecoveryPending = false;
                    }),
              ),
          ],
        ),
      );
    }
    return SurfaceFade(
      identity: 'login',
      child: LoginScreen(
        key: ValueKey(_authError),
        initialError: _authError,
        onContinueWithoutAccount: LocalOnlyMode.start,
      ),
    );
  }
}

/// Exposes cached data after network-free account preparation, then reconciles
/// with the server in the background.
class AuthenticatedHome extends StatefulWidget {
  const AuthenticatedHome({super.key});

  @override
  State<AuthenticatedHome> createState() => _AuthenticatedHomeState();
}

class _AuthenticatedHomeState extends State<AuthenticatedHome> {
  late Future<void> _ready = _prepare();

  /// [addLocalDataTo] is the account the person agreed to add this device's
  /// data to, once they have been asked.
  Future<void> _prepare({String? addLocalDataTo}) async {
    await AdoptLocalData.prepareLocal(addLocalDataTo: addLocalDataTo);
    if (!mounted) return;
    // Before the splits: a new active split loads the Coach's chats.
    context.read<CoachProvider?>()?.rereadMemory();
    context.read<SplitProvider>().loadSplits();
    context.read<WorkoutPlanProvider>().loadPlans();
    context.read<WorkoutSessionProvider>().loadSessions();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(AdoptLocalData.syncInBackground());
    });
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<void>(
      future: _ready,
      builder: (context, snap) {
        final String phase;
        final Widget surface;
        if (snap.connectionState != ConnectionState.done) {
          phase = 'loading';
          surface = Scaffold(
            backgroundColor: backgroundColor(context),
            body: Center(
              child: Semantics(
                label: 'Loading your data',
                value: 'In progress',
                liveRegion: true,
                child: const PatientProgress(
                  child: CircularProgressIndicator(),
                ),
              ),
            ),
          );
        } else if (snap.error case final LocalDataNeedsConsent request) {
          phase = 'add-local-data';
          surface = AddLocalDataScreen(
            request: request,
            email: SupabaseService.currentUser?.email,
            onAdd: () {
              final ready = _prepare(addLocalDataTo: request.userId);
              setState(() {
                _ready = ready;
              });
            },
          );
        } else if (snap.hasError) {
          final error = snap.error;
          phase = 'preparation-failed';
          surface = DataPreparationFailure(
            onRetry: () async {
              setState(() => _ready = _prepare());
            },
            // Local-only use is remembered, so a failure here would greet
            // every launch. Signing in instead is a way out.
            onLeaveLocalOnly:
                LocalOnlyMode.active.value &&
                        SupabaseService.isConfigured &&
                        SupabaseService.currentUserId == null
                    ? LocalOnlyMode.end
                    : null,
            onExport:
                () => exportTrainingSafetyCopy(
                  error is TrainingPreparationException
                      ? error.safetySnapshotPath
                      : null,
                ),
          );
        } else {
          phase = 'app';
          surface = const AppShell();
        }
        // The app, or the failure, fades in on the page colour in place of
        // the wait; what it replaces is gone at once.
        return SurfaceFade(
          identity: phase,
          child: KeyedSubtree(key: ValueKey(phase), child: surface),
        );
      },
    );
  }
}
