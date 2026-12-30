import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/providers/update_provider.dart';
import 'package:gymapp/services/update_service.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final release = ReleaseInfo(
    tagName: 'v1.0.1+2',
    displayVersion: 'OpenGym v1.0.1',
    changelog: '- Faster workout startup',
    htmlUrl: 'https://github.com/AalishMS/OpenGym/releases/tag/v1.0.1%2B2',
    apkUrl: 'https://example.invalid/app.apk',
    apkSize: 100,
    version: AppVersion.tryParse('1.0.1+2')!,
  );

  /// Installs build [build] and caches [release] as already fetched, so the
  /// startup check offers it without touching the network.
  void seed({
    String build = '1',
    bool autoDownload = false,
    Map<String, Object> extra = const {},
  }) {
    PackageInfo.setMockInitialValues(
      appName: 'OpenGym',
      packageName: 'com.aalishms.opengym',
      version: '1.0.0',
      buildNumber: build,
      buildSignature: '',
    );
    SharedPreferences.setMockInitialValues({
      'update_cached_release': jsonEncode(release.toCache()),
      'update_last_check': DateTime.now().millisecondsSinceEpoch,
      'update_auto_download': autoDownload,
      ...extra,
    });
  }

  Future<void> lifecycle(WidgetTester tester, AppLifecycleState state) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/lifecycle',
      const StringCodec().encodeMessage(state.toString()),
      (_) {},
    );
    await tester.pump();
    await tester.pump();
  }

  UpdateDownloadSnapshot running(int downloaded) => UpdateDownloadSnapshot(
    state: UpdateDownloadState.running,
    tag: release.tagName,
    downloadedBytes: downloaded,
    totalBytes: 100,
  );

  final finished = UpdateDownloadSnapshot(
    state: UpdateDownloadState.successful,
    tag: release.tagName,
    downloadedBytes: 100,
    totalBytes: 100,
  );

  /// An offer on screen, ready for "Update now".
  Future<(UpdateProvider, _FakeDownloader)> offered(WidgetTester tester) async {
    seed();
    await lifecycle(tester, AppLifecycleState.resumed);
    final downloader = _FakeDownloader();
    final updates = UpdateProvider(downloader: downloader);
    await updates.checkOnStartup();
    expect(updates.status, UpdateStatus.available);
    return (updates, downloader);
  }

  /// "Update now" tapped and the download finished in front, so the
  /// installer is open.
  Future<(UpdateProvider, _FakeDownloader)> installing(
    WidgetTester tester,
  ) async {
    final (updates, downloader) = await offered(tester);
    await updates.startUpdate();
    downloader.snapshot = finished;
    await tester.pump(UpdateProvider.pollInterval);
    await tester.pump();
    expect(downloader.installs, 1);
    expect(updates.status, UpdateStatus.installing);
    return (updates, downloader);
  }

  /// The startup check with [downloader] holding what the system has.
  Future<UpdateProvider> started(
    WidgetTester tester,
    _FakeDownloader downloader,
  ) async {
    await lifecycle(tester, AppLifecycleState.resumed);
    final updates = UpdateProvider(downloader: downloader);
    await updates.checkOnStartup();
    return updates;
  }

  testWidgets('a download of the release\'s other build is not installed', (
    tester,
  ) async {
    final (updates, downloader) = await offered(tester);
    // The universal APK, fetched before the smaller build was published.
    downloader.snapshot = UpdateDownloadSnapshot(
      state: UpdateDownloadState.successful,
      tag: release.tagName,
      downloadedBytes: 180,
      totalBytes: 180,
    );

    await updates.startUpdate();
    expect(downloader.installs, 0);
    expect(downloader.starts, 1);
    expect(updates.status, UpdateStatus.downloading);
    updates.dispose();
  });

  testWidgets('a download finished in the background installs on return', (
    tester,
  ) async {
    final (updates, downloader) = await offered(tester);

    await updates.startUpdate();
    expect(downloader.starts, 1);
    expect(updates.status, UpdateStatus.downloading);

    // Screen off or another app: the system keeps downloading.
    await lifecycle(tester, AppLifecycleState.paused);
    downloader.snapshot = finished;
    await tester.pump(UpdateProvider.pollInterval);
    expect(updates.status, UpdateStatus.downloaded);
    expect(
      downloader.installs,
      0,
      reason: 'Android blocks this from the background',
    );

    await lifecycle(tester, AppLifecycleState.resumed);
    expect(downloader.installs, 1);
    expect(updates.status, UpdateStatus.installing);
    updates.dispose();
  });

  testWidgets(
    'backing out of the installer offers it again without a refetch',
    (tester) async {
      final (updates, downloader) = await installing(tester);
      downloader.onEvent!(
        const InstallResultEvent(InstallResult(InstallOutcome.confirming)),
      );
      downloader.installResult = const InstallResult(InstallOutcome.canceled);
      await lifecycle(tester, AppLifecycleState.paused);
      await lifecycle(tester, AppLifecycleState.resumed);
      expect(updates.status, UpdateStatus.downloaded);
      expect(updates.isUpdateAvailable, isTrue);
      expect(updates.isBusy, isFalse);

      await updates.startUpdate();
      expect(downloader.starts, 1, reason: 'the finished file is reused');
      expect(downloader.installs, 2);
      updates.dispose();
    },
  );

  testWidgets('a failed download says why and frees the space', (tester) async {
    final (updates, downloader) = await offered(tester);
    await updates.startUpdate();

    downloader.snapshot = UpdateDownloadSnapshot(
      state: UpdateDownloadState.failed,
      tag: release.tagName,
      reason: 1006,
    );
    await tester.pump(UpdateProvider.pollInterval);
    await tester.pump();

    expect(updates.status, UpdateStatus.failed);
    expect(updates.error, contains('free storage'));
    expect(downloader.cancels, 1);
    updates.dispose();
  });

  testWidgets('cancel stops the system download', (tester) async {
    final (updates, downloader) = await offered(tester);
    await updates.startUpdate();

    await updates.cancelUpdate();
    expect(downloader.cancels, 1);
    expect(updates.status, UpdateStatus.available);

    // Nothing left polling, and nothing will open the installer later.
    downloader.snapshot = finished;
    await tester.pump(UpdateProvider.pollInterval * 2);
    expect(downloader.installs, 0);
    updates.dispose();
  });

  testWidgets('a restart picks up a finished download', (tester) async {
    seed();
    final downloader = _FakeDownloader()..snapshot = finished;
    final updates = await started(tester, downloader);
    expect(updates.status, UpdateStatus.downloaded);
    expect(updates.release?.tagName, release.tagName);
    expect(downloader.installs, 0, reason: 'the user decides after a restart');
    updates.dispose();
  });

  testWidgets('a restart picks up a running download and keeps polling', (
    tester,
  ) async {
    seed();
    final downloader = _FakeDownloader()..snapshot = running(30);
    final updates = await started(tester, downloader);
    expect(updates.status, UpdateStatus.downloading);
    expect(updates.progress, 0.3);

    downloader.snapshot = finished;
    await tester.pump(UpdateProvider.pollInterval);
    await tester.pump();
    expect(downloader.installs, 1);
    updates.dispose();
  });

  testWidgets('the first launch after updating deletes the old APK', (
    tester,
  ) async {
    seed(build: '2');
    final downloader = _FakeDownloader()..snapshot = finished;
    final updates = await started(tester, downloader);
    expect(downloader.cancels, 1);
    expect(updates.status, UpdateStatus.idle);
    updates.dispose();
  });

  testWidgets('allowing installs in settings continues the update on return', (
    tester,
  ) async {
    final (updates, downloader) = await offered(tester);
    downloader.permission = false;

    await updates.startUpdate();
    expect(updates.status, UpdateStatus.failed);
    expect(downloader.starts, 0);

    downloader.permission = true;
    await lifecycle(tester, AppLifecycleState.paused);
    await lifecycle(tester, AppLifecycleState.resumed);
    expect(downloader.starts, 1);
    expect(updates.status, UpdateStatus.downloading);
    updates.dispose();
  });

  UpdateDownloadSnapshot background(
    UpdateDownloadState state, {
    int reason = 0,
  }) => UpdateDownloadSnapshot(
    state: state,
    tag: release.tagName,
    downloadedBytes: state == UpdateDownloadState.successful ? 100 : 0,
    totalBytes: 100,
    reason: reason,
    background: true,
  );

  group('background downloads', () {
    testWidgets('an offer starts a Wi-Fi-only download, a failed one is '
        'retried, and turning it off stops it', (tester) async {
      seed(autoDownload: true);
      final downloader = _FakeDownloader();
      final updates = await started(tester, downloader);
      expect(updates.status, UpdateStatus.available);
      expect(downloader.starts, 1);
      expect(downloader.lastStartBackground, isTrue);

      downloader.snapshot = background(UpdateDownloadState.failed);
      await updates.checkOnResume();
      expect(downloader.starts, 2);

      final cancelsBefore = downloader.cancels;
      await updates.setAutoDownload(false);
      expect(downloader.cancels, cancelsBefore + 1);
      expect(updates.autoDownload, isFalse);
      updates.dispose();
    });

    testWidgets('nothing downloads by itself when turned off, or after the '
        'release arrived damaged', (tester) async {
      for (final (autoDownload, extra) in [
        (false, <String, Object>{}),
        (true, <String, Object>{'update_corrupt_tag': 'v1.0.1+2'}),
      ]) {
        seed(autoDownload: autoDownload, extra: extra);
        final downloader = _FakeDownloader();
        final updates = await started(tester, downloader);
        expect(updates.status, UpdateStatus.available);
        expect(downloader.starts, 0, reason: 'enabled: $autoDownload');
        updates.dispose();
      }
    });

    testWidgets('a finished background download installs without refetching', (
      tester,
    ) async {
      seed(autoDownload: true);
      final downloader =
          _FakeDownloader()
            ..snapshot = background(UpdateDownloadState.successful);
      final updates = await started(tester, downloader);
      expect(updates.status, UpdateStatus.downloaded);
      expect(downloader.installs, 0, reason: 'the user has not asked yet');

      await updates.startUpdate();
      expect(downloader.starts, 0);
      expect(downloader.installs, 1);
      expect(downloader.backgroundMarks, [false]);
      updates.dispose();
    });

    testWidgets('Update now restarts a download held back for Wi-Fi', (
      tester,
    ) async {
      seed(autoDownload: true);
      final downloader =
          _FakeDownloader()
            ..snapshot = background(UpdateDownloadState.paused, reason: 3);
      final updates = await started(tester, downloader);
      expect(downloader.starts, 0, reason: 'the queued download is kept');

      await updates.startUpdate();
      expect(downloader.starts, 1);
      expect(downloader.lastStartBackground, isFalse);
      expect(updates.status, UpdateStatus.downloading);
      updates.dispose();
    });
  });

  group('when the prompt opens by itself', () {
    testWidgets('once per release, then again after the snooze', (
      tester,
    ) async {
      var now = DateTime.now();
      seed();
      await lifecycle(tester, AppLifecycleState.resumed);
      final updates = UpdateProvider(
        downloader: _FakeDownloader(),
        clock: () => now,
      );
      await updates.checkOnStartup();

      expect(await updates.shouldPromptAutomatically(), isTrue);
      await updates.markPrompted();
      expect(await updates.shouldPromptAutomatically(), isFalse);

      now = now.add(UpdateProvider.snooze);
      expect(await updates.shouldPromptAutomatically(), isTrue);
      updates.dispose();
    });

    testWidgets('a download the user started asks until put off', (
      tester,
    ) async {
      seed();
      final downloader = _FakeDownloader()..snapshot = finished;
      final updates = await started(tester, downloader);
      await updates.markPrompted();

      expect(await updates.shouldPromptAutomatically(), isTrue);
      updates.dismiss();
      await tester.pump(); // Lets the snooze record land.
      expect(await updates.shouldPromptAutomatically(), isFalse);
      expect(updates.hasPendingUpdate, isTrue);
      updates.dispose();
    });
  });

  testWidgets('a finished download waits out a workout', (tester) async {
    final (updates, downloader) = await offered(tester);
    var workoutLive = true;
    updates.canInterrupt = () async => !workoutLive;

    await updates.startUpdate();
    downloader.snapshot = finished;
    await tester.pump(UpdateProvider.pollInterval);
    await tester.pump();
    expect(updates.status, UpdateStatus.downloaded);
    expect(downloader.installs, 0);

    workoutLive = false;
    await lifecycle(tester, AppLifecycleState.paused);
    await lifecycle(tester, AppLifecycleState.resumed);
    expect(downloader.installs, 1);
    updates.dispose();
  });

  testWidgets('a refused file is never installed, and says why', (
    tester,
  ) async {
    for (final (result, message) in [
      (const InstallResult(InstallOutcome.corrupt), kCorruptDownloadMessage),
      (const InstallResult(InstallOutcome.untrusted), kWrongSignerMessage),
      (const InstallResult(InstallOutcome.unverified), kMissingChecksumMessage),
      (
        const InstallResult(InstallOutcome.failed, -7),
        installFailureMessage(-7),
      ),
    ]) {
      final (updates, downloader) = await installing(tester);
      downloader.onEvent!(InstallResultEvent(result));
      await tester.pump();
      expect(updates.status, UpdateStatus.failed, reason: '${result.outcome}');
      expect(updates.error, message);
      if (result.outcome != InstallOutcome.failed) {
        expect(downloader.cancels, 1, reason: 'the bad file is deleted');
      }
      if (result.outcome == InstallOutcome.corrupt) {
        await updates.startUpdate();
        expect(downloader.starts, 2, reason: 'Try again downloads it afresh');
      }
      updates.dispose();
    }
  });

  testWidgets('a release with no checksum is refused with a clear message', (
    tester,
  ) async {
    final (updates, downloader) = await offered(tester);
    downloader.startError = const UpdateRefusedException(
      kMissingChecksumMessage,
    );
    await updates.startUpdate();
    expect(updates.status, UpdateStatus.failed);
    expect(updates.error, kMissingChecksumMessage);
    updates.dispose();
  });

  testWidgets('the confirm screen is waited on, and a shade pull is ignored', (
    tester,
  ) async {
    final (updates, downloader) = await installing(tester);

    // Still staging: a notification shade pull is not the installer.
    await lifecycle(tester, AppLifecycleState.inactive);
    await lifecycle(tester, AppLifecycleState.resumed);
    await tester.pump(UpdateProvider.installResultGrace);
    expect(updates.status, UpdateStatus.installing);

    // The confirm screen is up; no timeout while the user reads it.
    downloader.onEvent!(
      const InstallResultEvent(InstallResult(InstallOutcome.confirming)),
    );
    await tester.pump(UpdateProvider.installTimeout * 2);
    expect(updates.status, UpdateStatus.installing);

    // Backing out of it without an answer hands the button back, after a
    // moment for an answer that trails the resume.
    await lifecycle(tester, AppLifecycleState.paused);
    await lifecycle(tester, AppLifecycleState.resumed);
    expect(updates.status, UpdateStatus.installing);
    await tester.pump(UpdateProvider.installResultGrace);
    await tester.pump();
    expect(updates.status, UpdateStatus.downloaded);
    updates.dispose();
  });

  testWidgets('an install that never answers hands the button back', (
    tester,
  ) async {
    final (updates, _) = await installing(tester);
    await tester.pump(UpdateProvider.installTimeout);
    expect(updates.status, UpdateStatus.downloaded);
    updates.dispose();
  });
  testWidgets("what's new shows once, on the first launch of a new build", (
    tester,
  ) async {
    seed(build: '2', extra: {'update_last_seen_build': 1});
    final updates = await started(tester, _FakeDownloader());
    expect(updates.takeWhatsNew()?.tagName, release.tagName);
    expect(updates.takeWhatsNew(), isNull);
    updates.dispose();

    final relaunched = await started(tester, _FakeDownloader());
    expect(relaunched.takeWhatsNew(), isNull);
    relaunched.dispose();

    // A fresh install has nothing new to show.
    seed(build: '2');
    final fresh = await started(tester, _FakeDownloader());
    expect(fresh.takeWhatsNew(), isNull);
    fresh.dispose();
  });
}

class _FakeDownloader extends UpdateDownloader {
  UpdateDownloadSnapshot snapshot = UpdateDownloadSnapshot.none;
  InstallResult? installResult;
  bool permission = true;
  int starts = 0;
  int installs = 0;
  int cancels = 0;
  bool? lastStartBackground;
  Object? startError;
  final List<bool> backgroundMarks = [];
  void Function(UpdatePlatformEvent event)? onEvent;

  @override
  bool get isSupported => true;

  @override
  Future<bool> hasInstallPermission() async => permission;

  @override
  Future<bool> ensureInstallPermission() async => permission;

  @override
  Future<void> start(ReleaseInfo release, {bool background = false}) async {
    starts++;
    lastStartBackground = background;
    if (startError != null) throw startError!;
    snapshot = UpdateDownloadSnapshot(
      state: UpdateDownloadState.pending,
      tag: release.tagName,
      background: background,
    );
  }

  @override
  Future<void> setBackground(bool background) async {
    backgroundMarks.add(background);
  }

  @override
  Future<UpdateDownloadSnapshot> status() async => snapshot;

  @override
  Future<void> cancel() async {
    cancels++;
    snapshot = UpdateDownloadSnapshot.none;
  }

  @override
  Future<bool> install(ReleaseInfo release) async {
    installs++;
    return true;
  }

  @override
  Future<InstallResult?> takeInstallResult() async {
    final result = installResult;
    installResult = null;
    return result;
  }

  @override
  Future<bool> canUpdateSilently() async => false;

  @override
  Future<bool> takeOpenUpdateRequest() async => false;

  @override
  void listen(void Function(UpdatePlatformEvent event) onEvent) {
    this.onEvent = onEvent;
  }
}
