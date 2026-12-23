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
  group('AppVersion.tryParse', () {
    test('parses a tag with a leading v and a build number', () {
      final v = AppVersion.tryParse('v1.2.3+4')!;
      expect(v.parts, [1, 2, 3]);
      expect(v.build, 4);
    });

    test('parses a tag without a leading v', () {
      final v = AppVersion.tryParse('1.2.3+4')!;
      expect(v.parts, [1, 2, 3]);
      expect(v.build, 4);
    });

    test('parses a tag with no build number, leaving build null', () {
      final v = AppVersion.tryParse('v1.2.3')!;
      expect(v.parts, [1, 2, 3]);
      expect(v.build, isNull);
    });

    test('parses a short version name', () {
      expect(AppVersion.tryParse('v2.1')!.parts, [2, 1]);
    });

    test('tolerates surrounding whitespace', () {
      expect(AppVersion.tryParse('  v1.0.0+1  ')!.build, 1);
    });

    test('reads the build number package_info_plus reports separately', () {
      final v = AppVersion.of('1.0.0', '3')!;
      expect(v.parts, [1, 0, 0]);
      expect(v.build, 3);
    });

    test('treats an empty package_info_plus build number as absent', () {
      expect(AppVersion.of('1.0.0', '')!.build, isNull);
    });

    test('returns null for input it cannot parse', () {
      for (final bad in ['', '   ', 'v', 'latest', 'nightly-build', 'v+4']) {
        expect(AppVersion.tryParse(bad), isNull, reason: 'input was "$bad"');
      }
    });

    test('returns null rather than throwing on a non-numeric build', () {
      expect(AppVersion.tryParse('v1.2.3+abc'), isNull);
    });
  });

  group('UpdateService.isNewer — build number is authoritative', () {
    AppVersion v(String s) => AppVersion.tryParse(s)!;

    test('a higher build number is newer', () {
      expect(
        UpdateService.isNewer(installed: v('1.0.0+1'), candidate: v('1.0.1+2')),
        isTrue,
      );
    });

    test('an equal build number is not newer', () {
      expect(
        UpdateService.isNewer(installed: v('1.0.0+2'), candidate: v('1.0.1+2')),
        isFalse,
      );
    });

    test(
      'a lower build number is not newer, even with a higher version name',
      () {
        // Guards the exact trap the build number exists to avoid: Android would
        // reject this APK as a downgrade, so we must not offer it.
        expect(
          UpdateService.isNewer(
            installed: v('1.0.0+9'),
            candidate: v('2.0.0+3'),
          ),
          isFalse,
        );
      },
    );

    test('build numbers win over version names that sort the other way', () {
      expect(
        UpdateService.isNewer(
          installed: v('1.9.0+4'),
          candidate: v('1.10.0+5'),
        ),
        isTrue,
      );
    });
  });

  group('UpdateService.isNewer — numeric fallback when a build is absent', () {
    AppVersion v(String s) => AppVersion.tryParse(s)!;

    test('compares version names component-wise, not as strings', () {
      // String comparison would call "1.10.0" older than "1.9.0".
      expect(
        UpdateService.isNewer(installed: v('1.9.0'), candidate: v('1.10.0')),
        isTrue,
      );
      expect(
        UpdateService.isNewer(installed: v('1.10.0'), candidate: v('1.9.0')),
        isFalse,
      );
    });

    test('an identical version name is not newer', () {
      expect(
        UpdateService.isNewer(installed: v('1.2.3'), candidate: v('1.2.3')),
        isFalse,
      );
    });

    test('pads missing components with zero', () {
      expect(
        UpdateService.isNewer(installed: v('1.2'), candidate: v('1.2.1')),
        isTrue,
      );
      expect(
        UpdateService.isNewer(installed: v('1.2.0'), candidate: v('1.2')),
        isFalse,
      );
    });

    test('falls back when only one side carries a build number', () {
      expect(
        UpdateService.isNewer(installed: v('1.0.0+1'), candidate: v('1.0.1')),
        isTrue,
      );
      expect(
        UpdateService.isNewer(installed: v('1.0.0'), candidate: v('1.0.1+2')),
        isTrue,
      );
    });
  });

  group('ReleaseInfo.fromJson', () {
    test('reads every field the update prompt needs', () {
      final r =
          ReleaseInfo.fromJson(
            jsonDecode(_releaseJson) as Map<String, dynamic>,
          )!;
      expect(r.tagName, 'v1.2.0+7');
      expect(r.displayVersion, 'OpenGym v1.2.0');
      expect(r.changelog, contains('in-app updater'));
      expect(r.htmlUrl, contains('github.com'));
      expect(
        r.releasePageUri.toString(),
        'https://github.com/AalishMS/OpenGym/releases/tag/v1.2.0%2B7',
      );
      expect(r.version.build, 7);
    });

    test(
      'derives a safe release page when GitHub omits or changes the URL',
      () {
        final json = jsonDecode(_releaseJson) as Map<String, dynamic>;
        json['html_url'] = 'https://example.invalid/not-the-release';

        expect(
          ReleaseInfo.fromJson(json)!.releasePageUri.toString(),
          'https://github.com/AalishMS/OpenGym/releases/tag/v1.2.0%2B7',
        );
      },
    );

    test('finds the .apk asset by extension, not by position or name', () {
      final r =
          ReleaseInfo.fromJson(
            jsonDecode(_releaseJson) as Map<String, dynamic>,
          )!;
      expect(r.apkUrl, 'https://example.invalid/OpenGym.apk');
      expect(r.apkSize, 24117248);
    });

    test('is not fooled by an asset that merely contains .apk', () {
      final json = jsonDecode(_releaseJson) as Map<String, dynamic>;
      json['assets'] = [
        {
          'name': 'notes.apk.txt',
          'size': 1,
          'browser_download_url': 'https://x.invalid/a',
        },
      ];
      expect(ReleaseInfo.fromJson(json), isNull);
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
        final json = jsonDecode(_releaseJson) as Map<String, dynamic>;
        expect(
          ReleaseInfo.fromJson(json, arm64: true)!.apkUrl,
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

    test('returns null when the release carries no APK', () {
      final json = jsonDecode(_releaseJson) as Map<String, dynamic>;
      json['assets'] = <dynamic>[];
      expect(ReleaseInfo.fromJson(json), isNull);
    });

    test('returns null when the tag cannot be parsed', () {
      final json = jsonDecode(_releaseJson) as Map<String, dynamic>;
      json['tag_name'] = 'nightly';
      expect(ReleaseInfo.fromJson(json), isNull);
    });

    test('returns null on missing or malformed fields instead of throwing', () {
      expect(ReleaseInfo.fromJson(<String, dynamic>{}), isNull);
      expect(ReleaseInfo.fromJson({'tag_name': 'v1.0.0+1'}), isNull);
      expect(ReleaseInfo.fromJson({'assets': 'not-a-list'}), isNull);
    });

    test('falls back to the tag when the release has no name', () {
      final json = jsonDecode(_releaseJson) as Map<String, dynamic>;
      json['name'] = null;
      expect(ReleaseInfo.fromJson(json)!.displayVersion, 'v1.2.0+7');
    });

    test(
      'tolerates a null body, which GitHub sends for an empty changelog',
      () {
        final json = jsonDecode(_releaseJson) as Map<String, dynamic>;
        json['body'] = null;
        expect(ReleaseInfo.fromJson(json)!.changelog, isEmpty);
      },
    );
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

  group('UpdateDownloadSnapshot.fromMap', () {
    test('tells a background download from the user\'s', () {
      final snapshot = UpdateDownloadSnapshot.fromMap(const {
        'state': 'paused',
        'tag': 'v1',
        'reason': 3,
        'background': true,
      });
      expect(snapshot.background, isTrue);
      expect(snapshot.isWaitingForWifi, isTrue);
      expect(
        UpdateDownloadSnapshot.fromMap(const {
          'state': 'running',
          'tag': 'v1',
        }).background,
        isFalse,
      );
    });

    test('reads a running download and its progress', () {
      final snapshot = UpdateDownloadSnapshot.fromMap(const {
        'state': 'running',
        'tag': 'v1.0.1+2',
        'downloaded': 25,
        'total': 100,
        'reason': 0,
      });
      expect(snapshot.state, UpdateDownloadState.running);
      expect(snapshot.tag, 'v1.0.1+2');
      expect(snapshot.fraction, 0.25);
      expect(snapshot.isActive, isTrue);
      expect(snapshot.isWaitingForNetwork, isFalse);
    });

    test('leaves progress unknown until the size is known', () {
      final snapshot = UpdateDownloadSnapshot.fromMap(const {
        'state': 'pending',
        'tag': 'v1.0.1+2',
        'total': -1,
      });
      expect(snapshot.fraction, isNull);
    });

    test('recognises a pause that waits for the network', () {
      for (final reason in [1, 2, 3]) {
        final snapshot = UpdateDownloadSnapshot.fromMap({
          'state': 'paused',
          'tag': 'v1.0.1+2',
          'reason': reason,
        });
        expect(snapshot.isWaitingForNetwork, isTrue, reason: '$reason');
      }
    });

    test('treats missing or unknown data as no download', () {
      expect(
        UpdateDownloadSnapshot.fromMap(null).state,
        UpdateDownloadState.none,
      );
      expect(
        UpdateDownloadSnapshot.fromMap(const {'state': 'exploded'}).state,
        UpdateDownloadState.none,
      );
    });
  });

  group('InstallResult.fromMap', () {
    test('reads the installer outcome and failure code', () {
      final result = InstallResult.fromMap({'outcome': 'failed', 'code': -7})!;
      expect(result.outcome, InstallOutcome.failed);
      expect(result.code, -7);
    });

    test('returns null when the installer said nothing usable', () {
      expect(InstallResult.fromMap(null), isNull);
      expect(InstallResult.fromMap({'outcome': 'maybe'}), isNull);
    });
  });

  group('failure messages', () {
    test('name the fix for storage and signing problems', () {
      expect(downloadFailureMessage(1006), contains('free storage'));
      expect(downloadFailureMessage(404), contains('no longer on GitHub'));
      expect(downloadFailureMessage(1004), contains('connection'));
      expect(installFailureMessage(-7), contains('uninstall OpenGym'));
      expect(installFailureMessage(-4), contains('free storage'));
      expect(installFailureMessage(-110), contains('error -110'));
    });
  });

  test('update file names keep only path-safe characters', () {
    expect(updateFileName('v1.0.12+13'), 'OpenGym-v1.0.12_13.apk');
    expect(updateFileName('../evil'), 'OpenGym-.._evil.apk');
  });

  group('formatBytes', () {
    test('renders a download size the way a person reads it', () {
      expect(formatBytes(24117248), '23.0 MB');
      expect(formatBytes(1536), '1.5 KB');
      expect(formatBytes(512), '512 B');
    });

    test('does not claim a size it was never given', () {
      expect(formatBytes(0), isEmpty);
      expect(formatBytes(-1), isEmpty);
    });
  });

  group('update download source', () {
    const assetUrl =
        'https://github.com/AalishMS/OpenGym/releases/download/v1.2.0%2B7/OpenGym.apk';
    final sha = 'a' * 64;

    ReleaseInfo release({String url = assetUrl, String? checksum}) {
      return ReleaseInfo(
        tagName: 'v1.2.0+7',
        displayVersion: 'v1.2.0',
        changelog: '',
        htmlUrl: '',
        apkUrl: url,
        apkSize: 1,
        version: AppVersion.tryParse('v1.2.0+7')!,
        sha256: checksum ?? sha,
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

    test('refuses a redirect that leaves GitHub', () async {
      final asked = <Uri>[];
      await expectLater(
        UpdateService.verifyDownloadSource(
          release(),
          client: server({assetUrl: 'https://evil.example/OpenGym.apk'}, asked),
        ),
        throwsA(
          isA<UpdateRefusedException>().having(
            (e) => e.message,
            'message',
            kUntrustedSourceMessage,
          ),
        ),
      );
      expect(asked, hasLength(1), reason: 'the off-GitHub host is never asked');
    });

    test(
      'refuses a redirect down to plain HTTP, and a later bad hop',
      () async {
        await expectLater(
          UpdateService.verifyDownloadSource(
            release(),
            client: server({
              assetUrl: 'http://objects.githubusercontent.com/a',
            }, []),
          ),
          throwsA(isA<UpdateRefusedException>()),
        );
        const hop = 'https://objects.githubusercontent.com/a';
        await expectLater(
          UpdateService.verifyDownloadSource(
            release(),
            client: server({assetUrl: hop, hop: 'https://evil.example/b'}, []),
          ),
          throwsA(isA<UpdateRefusedException>()),
        );
      },
    );

    test('refuses a redirect loop', () async {
      await expectLater(
        UpdateService.verifyDownloadSource(
          release(),
          client: server({assetUrl: assetUrl}, []),
        ),
        throwsA(isA<UpdateRefusedException>()),
      );
    });

    test(
      'refuses an asset URL that is not on GitHub, without a request',
      () async {
        final asked = <Uri>[];
        await expectLater(
          UpdateService.verifyDownloadSource(
            release(url: 'https://example.invalid/OpenGym.apk'),
            client: server({}, asked),
          ),
          throwsA(isA<UpdateRefusedException>()),
        );
        expect(asked, isEmpty);
      },
    );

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

    ReleaseInfo release({String? checksum}) => ReleaseInfo(
      tagName: 'v1.2.0+7',
      displayVersion: 'v1.2.0',
      changelog: '',
      htmlUrl: '',
      apkUrl:
          'https://github.com/AalishMS/OpenGym/releases/download/v1.2.0%2B7/a.apk',
      apkSize: 1,
      version: AppVersion.tryParse('v1.2.0+7')!,
      sha256: checksum,
    );

    test('does not start a download for an off-GitHub link', () async {
      const downloader = UpdateDownloader();
      final bad = ReleaseInfo(
        tagName: 'v1.2.0+7',
        displayVersion: 'v1.2.0',
        changelog: '',
        htmlUrl: '',
        apkUrl: 'https://evil.example/a.apk',
        apkSize: 1,
        version: AppVersion.tryParse('v1.2.0+7')!,
        sha256: 'a' * 64,
      );
      await expectLater(
        downloader.start(bad),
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
