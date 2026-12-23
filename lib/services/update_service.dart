import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

import 'device_abi_io.dart'
    if (dart.library.js_interop) 'device_abi_web.dart'
    as device;

/// Reads the "install unknown apps" toggle and opens its settings screen.
///
/// Implemented in MainActivity rather than pulled in as a package: this is two
/// platform calls, and permission_handler wanted 30+ permission handlers and a
/// compileSdk bump to provide them. Must match INSTALLER_CHANNEL there.
const MethodChannel _installerChannel = MethodChannel(
  'com.aalishms.opengym/installer',
);

/// Where the app looks for new builds. The repo is public, so the GitHub REST
/// API needs no token; unauthenticated callers get 60 requests/hour per IP,
/// which the startup throttle keeps us far below.
const String kReleasesApiUrl =
    'https://api.github.com/repos/AalishMS/OpenGym/releases/latest';

const String kReleasesPageUrl = 'https://github.com/AalishMS/OpenGym/releases';

/// Ends the name of the release's second build, which carries only the 64-bit ARM
/// code nearly every phone runs and is about half the size of the APK beside it.
///
/// It is an APK, but its name must not end in `.apk`: versions up to 1.0.30 take
/// the first asset that does, whatever phone they are on.
/// `.github/workflows/release.yml` names it.
const String kArm64UpdateSuffix = '-arm64.update';

/// Requests are abandoned after this, so a captive portal or a stalled socket
/// can never leave a check hanging.
const Duration kUpdateRequestTimeout = Duration(seconds: 10);

/// An app version split into its numeric parts plus the build number.
///
/// The build number is the Android `versionCode` (the `+N` in pubspec's
/// `version:`). It is the authoritative signal for "is newer": it must strictly
/// increase every release, and Android itself refuses to install an APK whose
/// versionCode is not greater than the installed one.
@immutable
class AppVersion {
  /// Numeric components of the version name, e.g. `1.2.3` -> `[1, 2, 3]`.
  final List<int> parts;

  /// The `+N` build number, or null when the source did not carry one.
  final int? build;

  const AppVersion(this.parts, this.build);

  /// Parses a git tag or version string: `v1.2.3+4`, `1.2.3+4`, `v1.2.3`, `2.1`.
  ///
  /// Returns null for anything it cannot read with confidence. Callers treat
  /// null as "no update information", never as version zero — guessing here
  /// would either offer every release forever or silence the updater entirely.
  static AppVersion? tryParse(String? raw) {
    if (raw == null) return null;
    var s = raw.trim();
    if (s.isEmpty) return null;
    if (s.startsWith('v') || s.startsWith('V')) s = s.substring(1);

    final plus = s.indexOf('+');
    String namePart = s;
    int? build;
    if (plus >= 0) {
      namePart = s.substring(0, plus);
      final buildPart = s.substring(plus + 1).trim();
      build = int.tryParse(buildPart);
      // A `+` that is present but unreadable means the tag is not shaped the
      // way we publish. Refuse it rather than silently dropping the build.
      if (build == null) return null;
    }

    final segments = namePart.split('.');
    final parts = <int>[];
    for (final segment in segments) {
      final n = int.tryParse(segment.trim());
      if (n == null) return null;
      parts.add(n);
    }
    if (parts.isEmpty) return null;
    return AppVersion(parts, build);
  }

  /// Builds a version from the two strings package_info_plus reports, where the
  /// build number arrives separately from the version name.
  static AppVersion? of(String version, String buildNumber) {
    final parsed = tryParse(version);
    if (parsed == null) return null;
    final build = int.tryParse(buildNumber.trim());
    return AppVersion(parsed.parts, build);
  }

  /// Compares version names component-wise, padding the shorter side with
  /// zeroes. Never a string compare: `1.10.0` must outrank `1.9.0`.
  int compareName(AppVersion other) {
    final len =
        parts.length > other.parts.length ? parts.length : other.parts.length;
    for (var i = 0; i < len; i++) {
      final a = i < parts.length ? parts[i] : 0;
      final b = i < other.parts.length ? other.parts[i] : 0;
      if (a != b) return a.compareTo(b);
    }
    return 0;
  }

  String get name => parts.join('.');

  /// User-facing release number; older releases without a build use their name.
  String get displayLabel => 'Version ${build ?? name}';

  @override
  String toString() => build == null ? name : '$name+$build';
}

/// A published release, reduced to what the update prompt needs.
@immutable
class ReleaseInfo {
  final String tagName;
  final String displayVersion;
  final String changelog;
  final String htmlUrl;
  final String apkUrl;
  final int apkSize;
  final AppVersion version;

  /// Lowercase hex SHA-256 of the APK from GitHub's asset `digest`, or null for
  /// releases published before GitHub reported one. The installer checks the
  /// downloaded file against it.
  final String? sha256;

  const ReleaseInfo({
    required this.tagName,
    required this.displayVersion,
    required this.changelog,
    required this.htmlUrl,
    required this.apkUrl,
    required this.apkSize,
    required this.version,
    this.sha256,
  });

  /// The public page for this exact build.
  ///
  /// GitHub normally supplies [htmlUrl]. Treat it as untrusted API data and
  /// fall back to a URL derived from the tag if it is missing or points away
  /// from this repository.
  Uri get releasePageUri {
    final supplied = Uri.tryParse(htmlUrl);
    if (supplied != null &&
        supplied.scheme == 'https' &&
        supplied.host.toLowerCase() == 'github.com' &&
        supplied.pathSegments.length >= 4 &&
        supplied.pathSegments[0].toLowerCase() == 'aalishms' &&
        supplied.pathSegments[1].toLowerCase() == 'opengym' &&
        supplied.pathSegments[2].toLowerCase() == 'releases') {
      return supplied;
    }

    return Uri.parse('$kReleasesPageUrl/tag/${Uri.encodeComponent(tagName)}');
  }

  /// Reads a GitHub release payload, returning null if it is not something we
  /// can offer as an update. Every field is treated as untrusted.
  ///
  /// On a 64-bit ARM phone ([arm64]) the smaller build made for it is preferred.
  /// The universal APK serves every other phone, and releases without one.
  static ReleaseInfo? fromJson(
    Map<String, dynamic> json, {
    bool arm64 = false,
  }) {
    final tagName = json['tag_name'];
    if (tagName is! String) return null;
    final version = AppVersion.tryParse(tagName);
    if (version == null) return null;

    final assets = json['assets'];
    if (assets is! List) return null;

    // Located by how the name ends, so renaming the artifact never breaks the
    // updater.
    Map<String, dynamic>? assetEndingWith(String suffix) {
      for (final asset in assets) {
        if (asset is! Map) continue;
        final name = asset['name'];
        if (name is String && name.toLowerCase().endsWith(suffix)) {
          return asset.cast<String, dynamic>();
        }
      }
      return null;
    }

    final apk =
        (arm64 ? assetEndingWith(kArm64UpdateSuffix) : null) ??
        assetEndingWith('.apk');
    if (apk == null) return null;

    final url = apk['browser_download_url'];
    if (url is! String || url.isEmpty) return null;
    final size = apk['size'];
    final digest = apk['digest'];

    final name = json['name'];
    final body = json['body'];
    final htmlUrl = json['html_url'];

    return ReleaseInfo(
      tagName: tagName,
      displayVersion:
          (name is String && name.trim().isNotEmpty) ? name : tagName,
      changelog: body is String ? body.trim() : '',
      htmlUrl: htmlUrl is String ? htmlUrl : '',
      apkUrl: url,
      apkSize: size is int ? size : 0,
      version: version,
      sha256: digest is String ? parseSha256Digest(digest) : null,
    );
  }

  /// The chosen build, under a name [fromJson] accepts on any phone.
  Map<String, dynamic> toCache() => {
    'tag_name': tagName,
    'name': displayVersion,
    'body': changelog,
    'html_url': htmlUrl,
    'assets': [
      {
        'name': 'cached.apk',
        'size': apkSize,
        'browser_download_url': apkUrl,
        if (sha256 != null) 'digest': 'sha256:$sha256',
      },
    ],
  };
}

/// Reads GitHub's `sha256:<hex>` asset digest. Anything else, including other
/// algorithms, is ignored rather than half-trusted.
String? parseSha256Digest(String digest) {
  final match = RegExp(r'^sha256:([0-9a-fA-F]{64})$').firstMatch(digest.trim());
  return match?.group(1)!.toLowerCase();
}

/// The hosts an update may be downloaded from: GitHub's own. `github.com`
/// serves the release asset URL and answers with a redirect to GitHub's
/// release-asset storage. That storage host is `release-assets.` today and was
/// `objects.` until late 2025; both stay allowed so an older release keeps
/// working. Nothing else is: a release whose asset points anywhere else, or
/// whose redirect leaves this list, is refused.
const Set<String> kUpdateDownloadHosts = {
  'github.com',
  'release-assets.githubusercontent.com',
  'objects.githubusercontent.com',
};

/// How many redirects [UpdateService.verifyDownloadSource] will follow.
const int kMaxUpdateRedirects = 5;

/// Whether [uri] is an acceptable place to download from at any hop: HTTPS, on
/// the standard port, a [kUpdateDownloadHosts] host, no embedded credentials.
bool isTrustedUpdateHost(Uri uri) {
  if (uri.scheme != 'https') return false;
  if (uri.userInfo.isNotEmpty) return false;
  if (uri.hasPort && uri.port != 443) return false;
  return kUpdateDownloadHosts.contains(uri.host.toLowerCase());
}

/// Whether [uri] is an acceptable *first* URL: an asset of this repository's
/// releases on github.com, not merely any GitHub-hosted file.
bool isTrustedUpdateAssetUrl(Uri uri) {
  if (!isTrustedUpdateHost(uri) || uri.host.toLowerCase() != 'github.com') {
    return false;
  }
  final segments = uri.pathSegments;
  return segments.length >= 5 &&
      segments[0].toLowerCase() == 'aalishms' &&
      segments[1].toLowerCase() == 'opengym' &&
      segments[2] == 'releases' &&
      segments[3] == 'download';
}

/// Raised when an update is refused for a reason the user can be told about.
/// The text is shown as it is.
class UpdateRefusedException implements Exception {
  const UpdateRefusedException(this.message);
  final String message;

  @override
  String toString() => 'UpdateRefusedException: $message';
}

/// Shown when GitHub's release carries no checksum for the APK.
const String kMissingChecksumMessage =
    'This release has no checksum to verify the download against, so it was '
    'not installed. Get the update from GitHub instead.';

/// Shown when the release points the download somewhere other than GitHub.
const String kUntrustedSourceMessage =
    'This update does not come from GitHub, so it was not downloaded. Get '
    'the update from the GitHub releases page instead.';

/// Shown when the downloaded APK is not signed by the key that signed the
/// installed app.
const String kWrongSignerMessage =
    'This update is signed with a different key from the OpenGym on this '
    'phone, so it was not installed. If this phone has a test build, back up '
    'your data in Settings, uninstall OpenGym, then install the latest '
    'release from GitHub.';

/// Renders a byte count for display. Returns an empty string when the size is
/// unknown, so the UI can omit it rather than print a confident "0 B".
String formatBytes(int bytes) {
  if (bytes <= 0) return '';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// Reads the installed version, asks GitHub what the newest release is, and
/// hands a downloaded APK to the system installer.
///
/// Every method fails soft: callers get null or false, never an exception. The
/// app is offline-first, so a failed update check must be indistinguishable
/// from not having checked.
class UpdateService {
  const UpdateService._();

  /// Whether self-updating can work at all here. The downloader and installer
  /// are Android-only, and this app also builds for web and desktop.
  static bool get isSupportedPlatform => !kIsWeb && Platform.isAndroid;

  /// True when [candidate] should be offered over [installed].
  ///
  /// The build number decides whenever both sides have one, because it is what
  /// Android enforces. Only when a build number is missing does this fall back
  /// to comparing version names numerically.
  static bool isNewer({
    required AppVersion installed,
    required AppVersion candidate,
  }) {
    final a = installed.build;
    final b = candidate.build;
    if (a != null && b != null) return b > a;
    return candidate.compareName(installed) > 0;
  }

  /// The running app's version, or null if the platform will not report it.
  static Future<AppVersion?> installedVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      return AppVersion.of(info.version, info.buildNumber);
    } catch (e) {
      debugPrint('UpdateService: could not read installed version: $e');
      return null;
    }
  }

  /// Fetches the latest published release, or null on any failure.
  ///
  /// Note this hits `/releases/latest`, which by design skips drafts and
  /// prereleases — the publish workflow must mark releases as neither.
  static Future<ReleaseInfo?> fetchLatestRelease({http.Client? client}) async {
    final owned = client == null;
    final c = client ?? http.Client();
    try {
      final response = await c
          .get(
            Uri.parse(kReleasesApiUrl),
            headers: const {
              'Accept': 'application/vnd.github+json',
              'X-GitHub-Api-Version': '2022-11-28',
            },
          )
          .timeout(kUpdateRequestTimeout);

      if (response.statusCode != 200) {
        // 404 before the first release, 403 when rate-limited. Both are normal.
        debugPrint('UpdateService: GitHub returned ${response.statusCode}');
        return null;
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) return null;
      return ReleaseInfo.fromJson(decoded, arm64: device.isArm64Android);
    } catch (e) {
      // No network, DNS failure, timeout, TLS error, malformed JSON.
      debugPrint('UpdateService: update check failed: $e');
      return null;
    } finally {
      if (owned) c.close();
    }
  }

  /// Refuses an update that cannot be verified or that does not come from
  /// GitHub. Throws [UpdateRefusedException]; returns when the release may be
  /// downloaded.
  ///
  /// The checksum comes from the same API response as the link, so it catches
  /// damage, not tampering; the signer check at install time is what stops a
  /// forged release. Still, an update with no checksum is refused outright.
  ///
  /// Android's DownloadManager follows redirects on its own, so they are walked
  /// here first, one hop at a time, with every hop held to the same host rule.
  /// An unreachable server is not a refusal: it throws the original error so
  /// the caller reports a failed download, not a distrusted one.
  static Future<void> verifyDownloadSource(
    ReleaseInfo release, {
    http.Client? client,
  }) async {
    if (release.sha256 == null) {
      throw const UpdateRefusedException(kMissingChecksumMessage);
    }
    var uri = Uri.tryParse(release.apkUrl);
    if (uri == null || !isTrustedUpdateAssetUrl(uri)) {
      throw const UpdateRefusedException(kUntrustedSourceMessage);
    }

    final owned = client == null;
    final c = client ?? http.Client();
    try {
      for (var hop = 0; hop <= kMaxUpdateRedirects; hop++) {
        final request =
            http.Request('GET', uri!)
              ..followRedirects = false
              // Only the headers matter. One byte keeps the final hop cheap.
              ..headers['Range'] = 'bytes=0-0';
        final response = await c.send(request).timeout(kUpdateRequestTimeout);
        final status = response.statusCode;
        final location = response.headers['location'];
        // Closing the client below drops whatever body is still streaming.
        if (status >= 300 && status < 400 && location != null) {
          final next = uri.resolve(location);
          if (!isTrustedUpdateHost(next)) {
            throw const UpdateRefusedException(kUntrustedSourceMessage);
          }
          uri = next;
          continue;
        }
        if (status >= 200 && status < 300) return;
        throw http.ClientException('Download source answered $status', uri);
      }
      throw const UpdateRefusedException(kUntrustedSourceMessage);
    } finally {
      if (owned) c.close();
    }
  }

  /// Whether the user has allowed this app to install APKs.
  static Future<bool> hasInstallPermission() async {
    if (!isSupportedPlatform) return false;
    try {
      final granted = await _installerChannel.invokeMethod<bool>(
        'canRequestPackageInstalls',
      );
      return granted ?? false;
    } catch (e) {
      debugPrint('UpdateService: permission check failed: $e');
      return false;
    }
  }

  /// Sends the user to the "install unknown apps" screen when the toggle is off.
  ///
  /// Returns whether the app may install right now. This cannot wait for the
  /// user's answer — Android gives no callback and the settings screen is a
  /// separate activity — so a false return means "ask them to try again", not
  /// "they refused".
  static Future<bool> ensureInstallPermission() async {
    if (!isSupportedPlatform) return false;
    if (await hasInstallPermission()) return true;
    try {
      await _installerChannel.invokeMethod<bool>(
        'openInstallPermissionSettings',
      );
    } catch (e) {
      debugPrint('UpdateService: could not open install settings: $e');
    }
    // Re-read rather than assuming: on a device where the toggle was already on
    // but the first read raced, this lets the update proceed immediately.
    return hasInstallPermission();
  }
}

/// Where the system download of an update stands.
enum UpdateDownloadState { none, pending, running, paused, successful, failed }

/// One reading of the system download, as reported by `UpdateDownloads.kt`.
@immutable
class UpdateDownloadSnapshot {
  final UpdateDownloadState state;

  /// The release tag the download belongs to, so a restarted app can tell
  /// whether it is still the build it wants.
  final String? tag;
  final int downloadedBytes;
  final int totalBytes;

  /// DownloadManager's COLUMN_REASON: why it paused, why it failed, or the
  /// HTTP status of a failed request. Zero when there is nothing to explain.
  final int reason;

  /// The app started this download by itself (Wi-Fi only, no notification)
  /// rather than because the user tapped "Update now".
  final bool background;

  const UpdateDownloadSnapshot({
    required this.state,
    this.tag,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.reason = 0,
    this.background = false,
  });

  static const UpdateDownloadSnapshot none = UpdateDownloadSnapshot(
    state: UpdateDownloadState.none,
  );

  /// Reads the platform map, treating anything unexpected as "no download".
  factory UpdateDownloadSnapshot.fromMap(Map<Object?, Object?>? map) {
    if (map == null) return none;
    final state = UpdateDownloadState.values.asNameMap()[map['state']];
    if (state == null || state == UpdateDownloadState.none) return none;
    final tag = map['tag'];
    int count(Object? value) => value is int ? value : 0;
    return UpdateDownloadSnapshot(
      state: state,
      tag: tag is String ? tag : null,
      downloadedBytes: count(map['downloaded']),
      totalBytes: count(map['total']),
      reason: count(map['reason']),
      background: map['background'] == true,
    );
  }

  /// Whether this is the file [release] offers this phone. A release has two
  /// builds under one tag, so a download of the other one, told apart by its
  /// size once that is known, would fail the checksum.
  bool isFor(ReleaseInfo release) =>
      tag == release.tagName &&
      (totalBytes <= 0 ||
          release.apkSize <= 0 ||
          totalBytes == release.apkSize);

  /// Still working towards a file: queued, running, or paused to retry.
  bool get isActive =>
      state == UpdateDownloadState.pending ||
      state == UpdateDownloadState.running ||
      state == UpdateDownloadState.paused;

  /// Paused until the phone is back online (DownloadManager's
  /// PAUSED_WAITING_TO_RETRY, PAUSED_WAITING_FOR_NETWORK, PAUSED_QUEUED_FOR_WIFI).
  bool get isWaitingForNetwork =>
      state == UpdateDownloadState.paused && reason >= 1 && reason <= 3;

  /// Paused only because it may not use mobile data (PAUSED_QUEUED_FOR_WIFI).
  bool get isWaitingForWifi =>
      state == UpdateDownloadState.paused && reason == 3;

  /// Progress as 0..1, or null while the size is still unknown.
  double? get fraction {
    if (totalBytes <= 0) return null;
    return (downloadedBytes / totalBytes).clamp(0.0, 1.0);
  }
}

/// How the system installer answered. [corrupt] means the downloaded file did
/// not match the release's checksum and was never handed to Android.
/// [confirming] is progress rather than an answer: Android's confirm screen
/// is now showing. [unverified] means the release had no checksum and
/// [untrusted] that the APK is not signed by this app's key; neither was ever
/// handed to Android.
enum InstallOutcome {
  installed,
  canceled,
  failed,
  corrupt,
  confirming,
  unverified,
  untrusted,
}

@immutable
class InstallResult {
  final InstallOutcome outcome;

  /// PackageManager's INSTALL_FAILED code when [outcome] is failed, else 0.
  final int code;

  const InstallResult(this.outcome, [this.code = 0]);

  static InstallResult? fromMap(Map<Object?, Object?>? map) {
    if (map == null) return null;
    final outcome = InstallOutcome.values.asNameMap()[map['outcome']];
    if (outcome == null) return null;
    final code = map['code'];
    return InstallResult(outcome, code is int ? code : 0);
  }
}

/// Explains a failed system download in words a person can act on.
String downloadFailureMessage(int reason) {
  switch (reason) {
    case 1006: // ERROR_INSUFFICIENT_SPACE
    case 1007: // ERROR_DEVICE_NOT_FOUND
      return 'There is not enough free storage for the update. Free up some '
          'space and try again.';
    case 404:
    case 410:
      return 'The update file is no longer on GitHub. Check for updates '
          'again.';
    default:
      return 'The download stopped before it finished. Check your connection '
          'and try again.';
  }
}

/// Shown when the downloaded file does not match the release checksum.
const String kCorruptDownloadMessage =
    'The download was damaged on the way, so it was not installed. Tap Try '
    'again to download it again.';

/// Explains a failed install, keyed by PackageManager's INSTALL_FAILED code.
String installFailureMessage(int code) {
  switch (code) {
    case -7: // INSTALL_FAILED_UPDATE_INCOMPATIBLE
      return 'Android could not install this update because the OpenGym on '
          'this phone was signed differently, such as a test build. Back up '
          'your data in Settings, uninstall OpenGym, then install the latest '
          'release from GitHub.';
    case -25: // INSTALL_FAILED_VERSION_DOWNGRADE
      return 'This phone already has a newer OpenGym than this release.';
    case -4: // INSTALL_FAILED_INSUFFICIENT_STORAGE
      return 'There is not enough free storage to install the update. Free '
          'up some space and try again.';
    default:
      return code == 0
          ? 'Android could not install the update. Try again.'
          : 'Android could not install the update (error $code). Try again.';
  }
}

/// Something Android told the updater without being asked.
sealed class UpdatePlatformEvent {
  const UpdatePlatformEvent();
}

/// The install session finished, one way or another.
class InstallResultEvent extends UpdatePlatformEvent {
  const InstallResultEvent(this.result);
  final InstallResult? result;
}

/// The app was brought to the front from the "Update ready" notification.
class OpenUpdateEvent extends UpdatePlatformEvent {
  const OpenUpdateEvent();
}

/// Runs the update download through Android's DownloadManager and installs it
/// through a PackageInstaller session. See `UpdateDownloads.kt` and
/// `UpdateInstaller.kt`.
///
/// The download is owned by the system, not by this process, which is the
/// point: it survives the screen turning off, a switch to another app, and the
/// app being killed. Tests replace this class to drive the provider.
class UpdateDownloader {
  /// `httpClient` is for tests; it checks where a download would come from.
  const UpdateDownloader({this._httpClient});

  final http.Client? _httpClient;

  bool get isSupported => UpdateService.isSupportedPlatform;

  Future<bool> hasInstallPermission() => UpdateService.hasInstallPermission();

  Future<bool> ensureInstallPermission() =>
      UpdateService.ensureInstallPermission();

  /// Starts a fresh download of [release], replacing any earlier one. A
  /// [background] download waits for Wi-Fi and shows no notification.
  Future<void> start(ReleaseInfo release, {bool background = false}) async {
    await UpdateService.verifyDownloadSource(release, client: _httpClient);
    return _installerChannel.invokeMethod<void>('startDownload', {
      'url': release.apkUrl,
      'tag': release.tagName,
      'fileName': updateFileName(release.tagName),
      'title': 'OpenGym ${release.version.displayLabel}',
      'label': release.version.displayLabel,
      'background': background,
    });
  }

  /// Re-labels the current download as the app's own or the user's, which
  /// decides whether its completion is announced.
  Future<void> setBackground(bool background) => _installerChannel
      .invokeMethod<void>('setDownloadBackground', {'background': background});

  Future<UpdateDownloadSnapshot> status() async {
    final map = await _installerChannel.invokeMapMethod<Object?, Object?>(
      'downloadStatus',
    );
    return UpdateDownloadSnapshot.fromMap(map);
  }

  /// Stops any download and deletes its file.
  Future<void> cancel() =>
      _installerChannel.invokeMethod<void>('cancelDownload');

  /// Starts installing the finished download, checking it against
  /// [release]'s checksum first. False when there is no finished file; the
  /// outcome otherwise arrives as an [InstallResultEvent].
  Future<bool> install(ReleaseInfo release) async {
    final checksum = release.sha256;
    if (checksum == null) {
      throw const UpdateRefusedException(kMissingChecksumMessage);
    }
    final launched = await _installerChannel.invokeMethod<bool>(
      'installDownload',
      {'sha256': checksum},
    );
    return launched ?? false;
  }

  /// An install result that arrived while Dart was not listening.
  Future<InstallResult?> takeInstallResult() async {
    final map = await _installerChannel.invokeMapMethod<Object?, Object?>(
      'takeInstallResult',
    );
    return InstallResult.fromMap(map);
  }

  /// Whether Android will probably install without a confirmation screen.
  Future<bool> canUpdateSilently() async {
    return await _installerChannel.invokeMethod<bool>('canUpdateSilently') ??
        false;
  }

  /// True once if the app was opened from the "Update ready" notification.
  Future<bool> takeOpenUpdateRequest() async {
    return await _installerChannel.invokeMethod<bool>(
          'takeOpenUpdateRequest',
        ) ??
        false;
  }

  /// Routes Android's unprompted messages to [onEvent].
  void listen(void Function(UpdatePlatformEvent event) onEvent) {
    _installerChannel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'installResult':
          final args = call.arguments;
          onEvent(
            InstallResultEvent(
              args is Map ? InstallResult.fromMap(args.cast()) : null,
            ),
          );
        case 'openUpdate':
          onEvent(const OpenUpdateEvent());
      }
      return null;
    });
  }
}

/// The APK's file name: the tag without characters a path should not carry.
String updateFileName(String tagName) =>
    'OpenGym-${tagName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')}.apk';
