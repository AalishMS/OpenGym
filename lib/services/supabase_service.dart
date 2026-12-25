import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import 'patient_client.dart';

/// Central access point for the Supabase client and the current user.
class SupabaseService {
  SupabaseService._();

  static int _accountGeneration = 0;
  static String? _observedAccount;
  static int get accountGeneration {
    final current = currentUserId;
    if (current != _observedAccount) {
      _observedAccount = current;
      _accountGeneration++;
    }
    return _accountGeneration;
  }

  static bool passwordRecoveryPending = false;
  static StreamSubscription<AuthState>? _recoverySubscription;

  // Baked-in Supabase config so EVERY build (any IDE, any `flutter run`/`build`,
  // CI) has online support with no --dart-define flags. A --dart-define or
  // --dart-define-from-file still OVERRIDES these, e.g. to point a build at a
  // different Supabase project.
  //
  // SUPABASE_ANON_KEY here is a *publishable* key (prefix `sb_publishable_`):
  // it is meant to ship in client bundles/APKs and is already public in the
  // hosted web build. RLS is the real security boundary. NEVER put a
  // service_role / `sb_secret_` key here. The checked-in publishable defaults
  // are deliberate; don't replace them with empty defaults.
  static const String supabaseUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://uhvemfdgxlhpalmkulnv.supabase.co',
  );
  static const String supabaseAnonKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: 'sb_publishable_E31uJl-4yfbbAxihs_71KQ_GaKMlVEt',
  );

  /// Whether Supabase config is present. With the baked-in defaults above this
  /// is normally always true; it becomes false only if a build passes an empty
  /// override, in which case the app runs fully offline.
  static bool get isConfigured =>
      supabaseUrl.isNotEmpty && supabaseAnonKey.isNotEmpty;

  /// How a link that opens the app may sign it in: only by finishing a request
  /// this installation made (a password reset, say). [_isSignInLink] picks
  /// those links out, and the one-time code they carry is worth nothing
  /// without the secret kept here when the request was made.
  @visibleForTesting
  static const authOptions = FlutterAuthClientOptions(
    authFlowType: AuthFlowType.pkce,
    detectSessionInUriPredicate: _isSignInLink,
  );

  /// Whether [uri] answers a request made here: a one-time code, or the error
  /// the server sent instead of one. Read as the SDK reads it, with the
  /// fragment joined to the query, so the two can't disagree about a link.
  static bool _isSignInLink(Uri uri) {
    final Map<String, String> parameters;
    try {
      parameters =
          Uri.parse(
            uri.toString().replaceAll('#', uri.hasQuery ? '&' : '?'),
          ).queryParameters;
    } catch (_) {
      return false; // Not a link anything here could have asked for.
    }
    if (parameters.containsKey('access_token') ||
        parameters.containsKey('refresh_token')) {
      return false;
    }
    return const [
      'code',
      'error',
      'error_code',
      'error_description',
    ].any(parameters.containsKey);
  }

  /// [httpClient] stands in for the network in tests.
  static Future<void> init({@visibleForTesting http.Client? httpClient}) async {
    if (!isConfigured) return; // offline-only build; skip Supabase entirely
    await Supabase.initialize(
      httpClient: PatientClient(httpClient),
      authOptions: authOptions,
      // A read that failed is tried once more, not three times: a sync that
      // waits is one that Finish waits for, and the next sync tries again.
      postgrestOptions: const PostgrestClientOptions(retryCount: 1),
      url: supabaseUrl,
      // The dart-define is still named SUPABASE_ANON_KEY (what the Supabase
      // dashboard calls the "anon public" key); supabase_flutter renamed the
      // parameter to publishableKey and accepts the legacy anon key here.
      publishableKey: supabaseAnonKey,
      headers: const {'x-opengym-training-schema': '3'},
    );
    await _recoverySubscription?.cancel();
    // The SDK replays its last auth event. Subscribe before runApp so a
    // cold-start recovery link is retained through subsequent token refreshes.
    _recoverySubscription = auth.onAuthStateChange.listen(
      (state) {
        final current = state.session?.user.id;
        if (current != _observedAccount) {
          _observedAccount = current;
          _accountGeneration++;
        }
        if (state.event == AuthChangeEvent.passwordRecovery) {
          passwordRecoveryPending = true;
        } else if (state.event == AuthChangeEvent.signedOut) {
          passwordRecoveryPending = false;
        }
      },
      onError: (Object error) {
        debugPrint('Authentication recovery failed: ${error.runtimeType}');
      },
    );
  }

  static SupabaseClient get client => Supabase.instance.client;

  static GoTrueClient get auth => client.auth;

  static User? get currentUser => isConfigured ? client.auth.currentUser : null;

  static String? get currentUserId => currentUser?.id;

  static Future<void> signIn(String email, String password) =>
      auth.signInWithPassword(email: email.trim(), password: password);

  static Future<void> signUp(String email, String password) =>
      auth.signUp(email: email.trim(), password: password);

  static Future<void> signOut() => auth.signOut();

  static const recoveryAppUrl = 'io.opengym.app://reset-password/';

  /// How long the server lets this app use a link after asking for it. The link
  /// in the email lasts longer, but opening it later than this fails.
  static const emailLinkMinutes = 5;

  /// The web app's sign-in page, where a desktop build sends someone who
  /// forgot their password.
  static const recoveryWebUrl = 'https://open-gym-product-page.vercel.app/app/';

  static Future<void> requestPasswordReset(String email) =>
      auth.resetPasswordForEmail(
        email.trim(),
        redirectTo:
            kIsWeb
                ? Uri.base
                    .replace(query: 'password_reset=true', fragment: '')
                    .toString()
                : recoveryAppUrl,
      );

  static Future<void> updatePassword(
    String password, {
    String? expectedUserId,
  }) {
    if (expectedUserId != null &&
        auth.currentSession?.user.id != expectedUserId) {
      throw const AuthException(
        'Your account changed. Open the reset link again before saving a password.',
      );
    }
    return auth.updateUser(UserAttributes(password: password));
  }
}
