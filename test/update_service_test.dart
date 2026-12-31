import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/services/update_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// A trimmed but structurally faithful copy of what
/// GET /repos/AalishMS/OpenGym/releases/latest returns.
const _releaseJson = '''
{
  "tag_name": "v1.2.0+7",
  "name": "OpenGym v1.2.0",
  "body": "- Added the in-app updater\\n- Fixed a crash",
  "html_url": "https://github.com/AalishMS/OpenGym/releases/tag/v1.2.0%2B7",
  "draft": false,
  "prerelease": false,
  "assets": [
    {
      "name": "OpenGym-v1.2.0+7.apk.sha256",
      "size": 64,
      "browser_download_url": "https://example.invalid/checksum"
    },
    {
      "name": "OpenGym-v1.2.0+7.apk",
      "size": 24117248,
      "browser_download_url": "https://example.invalid/OpenGym.apk"
    }
  ]
}
''';

void main() {
  test('versions parse with or without a v and a build number', () {
    for (final (text, parts, build) in [
      ('v1.2.3+4', [1, 2, 3], 4),
      ('1.2.3+4', [1, 2, 3], 4),
      ('v1.2.3', [1, 2, 3], null),
      ('v2.1', [2, 1], null),
      ('  v1.0.0+1  ', [1, 0, 0], 1),
    ]) {
      final version = AppVersion.tryParse(text)!;
      expect(version.parts, parts, reason: text);
      expect(version.build, build, reason: text);
    }
    for (final bad in ['', '   ', 'v', 'latest', 'v+4', 'v1.2.3+abc']) {
      expect(AppVersion.tryParse(bad), isNull, reason: 'input was "$bad"');
    }
    // The installed app reports its build number separately, or empty.
    expect(AppVersion.of('1.0.0', '3')!.build, 3);
    expect(AppVersion.of('1.0.0', '')!.build, isNull);
  });

  test('build numbers decide what is newer, names only when one is absent', () {
    for (final (installed, candidate, newer) in [
      ('1.0.0+1', '1.0.1+2', true),
      ('1.0.0+2', '1.0.1+2', false),
      // Android would reject this APK as a downgrade, so it is never offered.
      ('1.0.0+9', '2.0.0+3', false),
      ('2.0.0+4', '1.9.0+5', true),
      // Compared by number: as text, "1.10.0" sorts before "1.9.0".
      ('1.9.0', '1.10.0', true),
      ('1.10.0', '1.9.0', false),
      ('1.2.3', '1.2.3', false),
      ('1.2', '1.2.1', true),
      ('1.2.0', '1.2', false),
      ('1.0.0+1', '1.0.1', true),
      ('1.0.0', '1.0.1+2', true),
    ]) {
      expect(
        UpdateService.isNewer(
          installed: AppVersion.tryParse(installed)!,
          candidate: AppVersion.tryParse(candidate)!,
        ),
        newer,
        reason: '$candidate over $installed',
      );
    }
  });

  group('ReleaseInfo.fromJson', () {
    Map<String, dynamic> json() =>
        jsonDecode(_releaseJson) as Map<String, dynamic>;

    test('reads what the prompt needs, and the APK by its extension', () {
      final r = ReleaseInfo.fromJson(json())!;
      expect(r.tagName, 'v1.2.0+7');
      expect(r.displayVersion, 'OpenGym v1.2.0');
      expect(r.changelog, contains('in-app updater'));
      expect(r.version.build, 7);
      expect(r.apkUrl, 'https://example.invalid/OpenGym.apk');
      expect(r.apkSize, 24117248);
    });

    test('the release page is always this repository\'s', () {
      for (final url in [
        'https://github.com/AalishMS/OpenGym/releases/tag/v1.2.0%2B7',
        'https://example.invalid/not-the-release',
      ]) {
        expect(
          ReleaseInfo.fromJson(
            json()..['html_url'] = url,
          )!.releasePageUri.toString(),
          'https://github.com/AalishMS/OpenGym/releases/tag/v1.2.0%2B7',
        );
      }
    });

    group('with a build for 64-bit ARM phones', () {
      Map<String, dynamic> release({bool withApk = true}) => {
        'tag_name': 'v1.0.31+32',
        'assets': [
          {
            'name': 'OpenGym-v1.0.31-32-arm64.update',
            'size': 11,
            'browser_download_url': 'https://example.invalid/arm64',
          },
          if (withApk)
            {
              'name': 'OpenGym-v1.0.31-32.apk',
              'size': 20,
              'browser_download_url': 'https://example.invalid/universal',
            },
        ],
      };

      test('such a phone takes it, and remembers it through the cache', () {
        final chosen = ReleaseInfo.fromJson(release(), arm64: true)!;
        expect(chosen.apkUrl, 'https://example.invalid/arm64');
        expect(chosen.apkSize, 11);
        expect(ReleaseInfo.fromJson(chosen.toCache())!.apkUrl, chosen.apkUrl);
      });

      test('every other phone takes the universal APK', () {
        expect(
          ReleaseInfo.fromJson(release())!.apkUrl,
          'https://example.invalid/universal',
        );
        expect(ReleaseInfo.fromJson(release(withApk: false)), isNull);
      });

      test('a release without one still updates such a phone', () {
        expect(
          ReleaseInfo.fromJson(json(), arm64: true)!.apkUrl,
          'https://example.invalid/OpenGym.apk',
        );
      });

      test('versions that look for .apk can never pick it', () {
        expect(kArm64UpdateSuffix.endsWith('.apk'), isFalse);
        expect(
          File('.github/workflows/release.yml').readAsStringSync(),
          contains(kArm64UpdateSuffix),
        );
      });
    });

    test('a release that is unusable is no release, and never throws', () {
      for (final bad in [
        json()..['assets'] = <dynamic>[],
        // Merely contains ".apk".
        json()
          ..['assets'] = [
            {
              'name': 'notes.apk.txt',
              'size': 1,
              'browser_download_url': 'https://x.invalid/a',
            },
          ],
        json()..['tag_name'] = 'nightly',
        <String, dynamic>{},
        {'tag_name': 'v1.0.0+1'},
        {'assets': 'not-a-list'},
      ]) {
        expect(ReleaseInfo.fromJson(bad), isNull, reason: '$bad');
      }
      // GitHub sends null for an empty changelog or name.
      final bare =
          ReleaseInfo.fromJson(
            json()
              ..['body'] = null
              ..['name'] = null,
          )!;
      expect(bare.changelog, isEmpty);
      expect(bare.displayVersion, 'v1.2.0+7');
    });
  });

  group('release checksum', () {
    const hex =
        '3205aafc534c7bda735ba603d845d1885a124938c7d36ae8c101728d2337a00a';

    test('reads GitHub\'s sha256 asset digest and survives the cache', () {
      final release =
          ReleaseInfo.fromJson({
            'tag_name': 'v1.0.16+17',
            'assets': [
              {
                'name': 'OpenGym.apk',
                'size': 10,
                'browser_download_url': 'https://example.invalid/a.apk',
                'digest': 'sha256:${hex.toUpperCase()}',
              },
            ],
          })!;
      expect(release.sha256, hex);
      expect(ReleaseInfo.fromJson(release.toCache())!.sha256, hex);
    });

    test('ignores digests it cannot trust', () {
      expect(parseSha256Digest('sha512:$hex'), isNull);
      expect(parseSha256Digest('sha256:abc'), isNull);
      expect(parseSha256Digest(hex), isNull);
    });
  });

  test('a download snapshot reads progress, waits and whose it is', () {
    final running = UpdateDownloadSnapshot.fromMap(const {
      'state': 'running',
      'tag': 'v1.0.1+2',
      'downloaded': 25,
      'total': 100,
    });
    expect(running.state, UpdateDownloadState.running);
    expect(running.tag, 'v1.0.1+2');
    expect(running.fraction, 0.25);
    expect(running.isActive, isTrue);
    expect(running.isWaitingForNetwork, isFalse);
    expect(running.background, isFalse);

    final waiting = UpdateDownloadSnapshot.fromMap(const {
      'state': 'paused',
      'tag': 'v1',
      'total': -1,
      'reason': 3,
      'background': true,
    });
    expect(waiting.fraction, isNull, reason: 'the size is not known yet');
    expect(waiting.isWaitingForNetwork, isTrue);
    expect(waiting.isWaitingForWifi, isTrue);
    expect(waiting.background, isTrue);

    for (final unusable in [
      null,
      const {'state': 'exploded'},
    ]) {
      expect(
        UpdateDownloadSnapshot.fromMap(unusable).state,
        UpdateDownloadState.none,
      );
    }
  });

  test('an install answer reads its outcome and code, or nothing', () {
    final result = InstallResult.fromMap({'outcome': 'failed', 'code': -7})!;
    expect(result.outcome, InstallOutcome.failed);
    expect(result.code, -7);
    expect(InstallResult.fromMap(null), isNull);
    expect(InstallResult.fromMap({'outcome': 'maybe'}), isNull);
  });

  test('failures name their fix', () {
    expect(downloadFailureMessage(1006), contains('free storage'));
    expect(installFailureMessage(-7), contains('uninstall OpenGym'));
  });

  test('update file names keep only path-safe characters', () {
    expect(updateFileName('v1.0.12+13'), 'OpenGym-v1.0.12_13.apk');
    expect(updateFileName('../evil'), 'OpenGym-.._evil.apk');
  });

  group('update download source', () {
    const assetUrl =
        'https://github.com/AalishMS/OpenGym/releases/download/v1.2.0%2B7/OpenGym.apk';
    final sha = 'a' * 64;

    ReleaseInfo release({String url = assetUrl}) {
      return ReleaseInfo(
        tagName: 'v1.2.0+7',
        displayVersion: 'v1.2.0',
        changelog: '',
        htmlUrl: '',
        apkUrl: url,
        apkSize: 1,
        version: AppVersion.tryParse('v1.2.0+7')!,
        sha256: sha,
      );
    }

    /// Answers each URL from [routes]: a `Location` string redirects, null
    /// serves the file. Records the URLs asked for.
    MockClient server(Map<String, String?> routes, List<Uri> asked) {
      return MockClient((request) async {
        asked.add(request.url);
        expect(request.followRedirects, isFalse);
        final key = request.url.toString();
        if (!routes.containsKey(key)) return http.Response('', 404);
        final location = routes[key];
        if (location == null) return http.Response('x', 206);
        return http.Response('', 302, headers: {'location': location});
      });
    }

    test('allows exactly GitHub hosts, over HTTPS', () {
      for (final host in [
        'github.com',
        'release-assets.githubusercontent.com',
        'objects.githubusercontent.com',
      ]) {
        expect(isTrustedUpdateHost(Uri.parse('https://$host/x')), isTrue);
      }
      for (final bad in [
        'http://github.com/x',
        'https://evil.example/x',
        'https://github.com.evil.example/x',
        'https://evilgithub.com/x',
        'https://githubusercontent.com/x',
        'https://raw.githubusercontent.com/x',
        'https://api.github.com/x',
        'https://github.com:8443/x',
        'https://user:pw@github.com/x',
      ]) {
        expect(isTrustedUpdateHost(Uri.parse(bad)), isFalse, reason: bad);
      }
    });

    test('the first URL must be this repository\'s release asset', () {
      expect(isTrustedUpdateAssetUrl(Uri.parse(assetUrl)), isTrue);
      for (final bad in [
        'https://github.com/someone/else/releases/download/v1/a.apk',
        'https://github.com/AalishMS/OpenGym/archive/main.zip',
        'https://release-assets.githubusercontent.com/a/b',
        'http://github.com/AalishMS/OpenGym/releases/download/v1/a.apk',
      ]) {
        expect(isTrustedUpdateAssetUrl(Uri.parse(bad)), isFalse, reason: bad);
      }
    });

    test('follows GitHub\'s real redirect to release-assets', () async {
      const storage = 'https://release-assets.githubusercontent.com/p?sig=1';
      final asked = <Uri>[];
      await UpdateService.verifyDownloadSource(
        release(),
        client: server({assetUrl: storage, storage: null}, asked),
      );
      expect(asked.map((u) => u.host), [
        'github.com',
        'release-assets.githubusercontent.com',
      ]);
    });

    test('refuses every hop that is not GitHub over HTTPS', () async {
      const hop = 'https://objects.githubusercontent.com/a';
      const evil = 'https://evil.example/OpenGym.apk';
      for (final (what, url, routes, requests) in [
        ('a link off GitHub', evil, <String, String?>{}, 0),
        ('a redirect off GitHub', assetUrl, {assetUrl: evil}, 1),
        (
          'a redirect to plain HTTP',
          assetUrl,
          {assetUrl: 'http://objects.githubusercontent.com/a'},
          1,
        ),
        ('a later bad hop', assetUrl, {assetUrl: hop, hop: evil}, 2),
      ]) {
        final asked = <Uri>[];
        await expectLater(
          UpdateService.verifyDownloadSource(
            release(url: url),
            client: server(routes, asked),
          ),
          throwsA(
            isA<UpdateRefusedException>().having(
              (e) => e.message,
              'message',
              kUntrustedSourceMessage,
            ),
          ),
          reason: what,
        );
        expect(asked, hasLength(requests), reason: '$what: never asked');
      }
      await expectLater(
        UpdateService.verifyDownloadSource(
          release(),
          client: server({assetUrl: assetUrl}, []),
        ),
        throwsA(isA<UpdateRefusedException>()),
        reason: 'a redirect loop',
      );
    });

    test('refuses a release with no checksum, with a clear message', () async {
      final noChecksum =
          ReleaseInfo.fromJson(
            jsonDecode(
                  _releaseJson.replaceAll(
                    'https://example.invalid/OpenGym.apk',
                    assetUrl,
                  ),
                )
                as Map<String, dynamic>,
          )!;
      expect(noChecksum.sha256, isNull);
      final asked = <Uri>[];
      await expectLater(
        UpdateService.verifyDownloadSource(
          noChecksum,
          client: server({assetUrl: null}, asked),
        ),
        throwsA(
          isA<UpdateRefusedException>().having(
            (e) => e.message,
            'message',
            kMissingChecksumMessage,
          ),
        ),
      );
      expect(asked, isEmpty);
    });

    test('an unreachable server is a network error, not a refusal', () async {
      final client = MockClient((_) async => http.Response('', 503));
      await expectLater(
        UpdateService.verifyDownloadSource(release(), client: client),
        throwsA(isA<http.ClientException>()),
      );
    });
  });

  group('UpdateDownloader', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('com.aalishms.opengym/installer');
    late List<MethodCall> calls;

    setUp(() {
      calls = [];
      TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return call.method == 'installDownload' ? true : null;
          });
    });

    tearDown(() {
      TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    ReleaseInfo release({
      String? checksum,
      String url =
          'https://github.com/AalishMS/OpenGym/releases/download/v1.2.0%2B7/a.apk',
    }) => ReleaseInfo(
      tagName: 'v1.2.0+7',
      displayVersion: 'v1.2.0',
      changelog: '',
      htmlUrl: '',
      apkUrl: url,
      apkSize: 1,
      version: AppVersion.tryParse('v1.2.0+7')!,
      sha256: checksum,
    );

    test('does not start a download for an off-GitHub link', () async {
      const downloader = UpdateDownloader();
      await expectLater(
        downloader.start(
          release(checksum: 'a' * 64, url: 'https://evil.example/a.apk'),
        ),
        throwsA(isA<UpdateRefusedException>()),
      );
      expect(calls, isEmpty);
    });

    test('does not install without a checksum', () async {
      const downloader = UpdateDownloader();
      await expectLater(
        downloader.install(release()),
        throwsA(isA<UpdateRefusedException>()),
      );
      expect(calls, isEmpty);
    });

    test(
      'hands the checksum to the platform, which checks the signer',
      () async {
        const downloader = UpdateDownloader();
        expect(await downloader.install(release(checksum: 'b' * 64)), isTrue);
        expect(calls.single.method, 'installDownload');
        expect(calls.single.arguments, {'sha256': 'b' * 64});
      },
    );

    test(
      'relays the platform refusing a wrong signer, or a bad checksum',
      () async {
        const downloader = UpdateDownloader();
        final events = <UpdatePlatformEvent>[];
        downloader.listen(events.add);
        for (final outcome in ['untrusted', 'corrupt', 'unverified']) {
          await TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
              .handlePlatformMessage(
                channel.name,
                channel.codec.encodeMethodCall(
                  MethodCall('installResult', {'outcome': outcome, 'code': 0}),
                ),
                (_) {},
              );
        }
        expect(
          events.cast<InstallResultEvent>().map((e) => e.result?.outcome),
          [
            InstallOutcome.untrusted,
            InstallOutcome.corrupt,
            InstallOutcome.unverified,
          ],
        );
      },
    );
  });
}
