// Pure logic behind updates, deep links, the Last.fm link flow and latency calibration.
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/api/server_url.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/platform/deep_links.dart';
import 'package:mesic/core/platform/desktop_integration.dart';
import 'package:mesic/core/platform/updates.dart';
import 'package:mesic/core/player/quality.dart';
import 'package:mesic/features/settings/calibration.dart';
import 'package:mesic/features/settings/settings_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('versions', () {
    test('parses tags and plain versions, rejects pre-releases', () {
      expect(SemVer.tryParse('v1.2.3'), const SemVer(1, 2, 3));
      expect(SemVer.tryParse('0.2.0'), const SemVer(0, 2, 0));
      expect(SemVer.tryParse('0.2.0+20'), const SemVer(0, 2, 0));
      expect(SemVer.tryParse('1.2.0-rc1'), isNull);
      expect(SemVer.tryParse('latest'), isNull);
    });

    test('newer compares numerically, not as text', () {
      expect(isNewerVersion('v0.10.0', '0.9.9'), isTrue);
      expect(isNewerVersion('v0.2.1', '0.2.0'), isTrue);
      expect(isNewerVersion('v1.0.0', '0.99.99'), isTrue);
      expect(isNewerVersion('v0.2.0', '0.2.0'), isFalse);
      expect(isNewerVersion('v0.1.6', '0.2.0'), isFalse);
      expect(isNewerVersion('v0.3.0-beta', '0.2.0'), isFalse);
      expect(isNewerVersion('v0.3.0', ''), isFalse);
    });
  });

  group('releases', () {
    final release = ReleaseInfo.fromJson({
      'tag_name': 'v0.3.0',
      'body': '## What changed\n* Faster',
      'html_url': 'https://github.com/aka-nahal/mesic/releases/tag/v0.3.0',
      'assets': [
        for (final n in [
          ReleaseAssets.androidApk,
          ReleaseAssets.linuxDeb,
          ReleaseAssets.linuxTarball,
          ReleaseAssets.windowsZip,
          ReleaseAssets.macosDmg,
        ])
          {'name': n, 'browser_download_url': 'https://dl.test/$n', 'size': 10},
      ],
    });

    test('parses the GitHub release', () {
      expect(release.version, '0.3.0');
      expect(release.assets, hasLength(5));
      expect(release.page.path, endsWith('/v0.3.0'));
    });

    test('install kind from platform and executable path', () {
      expect(installKindFor(TargetPlatform.android), InstallKind.unsupported, reason: 'Google Play updates it');
      expect(installKindFor(TargetPlatform.linux, executable: '/opt/mesic/mesic'), InstallKind.linuxPackage);
      expect(installKindFor(TargetPlatform.linux, executable: '/home/me/mesic/mesic'), InstallKind.linuxPortable);
      expect(installKindFor(TargetPlatform.windows), InstallKind.windows);
      expect(installKindFor(TargetPlatform.macOS), InstallKind.macos);
      expect(installKindFor(TargetPlatform.iOS), InstallKind.unsupported);
    });

    test('offers the matching uploaded asset, else nothing', () {
      expect(downloadUrlFor(release, InstallKind.linuxPackage)!.path, '/${ReleaseAssets.linuxDeb}');
      expect(downloadUrlFor(release, InstallKind.linuxPortable)!.path, '/${ReleaseAssets.linuxTarball}');
      expect(downloadUrlFor(release, InstallKind.windows)!.path, '/${ReleaseAssets.windowsZip}');
      expect(downloadUrlFor(release, InstallKind.macos)!.path, '/${ReleaseAssets.macosDmg}');
      final bare = ReleaseInfo.fromJson({'tag_name': 'v0.3.0', 'html_url': 'https://github.com/x/y/releases/v0.3.0'});
      expect(downloadUrlFor(bare, InstallKind.windows), isNull);
      expect(downloadUrlFor(bare, InstallKind.macos), isNull, reason: 'no blind releases/latest/download link');
      final uploading = ReleaseInfo.fromJson({
        'tag_name': 'v0.3.0',
        'assets': [
          {'name': ReleaseAssets.windowsZip, 'browser_download_url': 'https://x.test/a.zip', 'state': 'starter'},
        ],
      });
      expect(downloadUrlFor(uploading, InstallKind.windows), isNull);
    });

    test('the APK link the old app uses stays the same', () {
      expect(latestApkUrl.toString(), 'https://github.com/aka-nahal/mesic/releases/latest/download/mesic-android.apk');
    });
  });

  group('update prefs', () {
    test('old-app JSON shape and defaults', () {
      expect(UpdatePrefs.fromJson(null).auto, isTrue);
      final p = UpdatePrefs.fromJson({'auto': false, 'lastCheck': 1700000000000});
      expect(p.auto, isFalse);
      expect(p.lastCheck, DateTime.fromMillisecondsSinceEpoch(1700000000000));
      expect(p.toJson(), {'auto': false, 'lastCheck': 1700000000000});
    });

    test('due once 24 h have passed, never when off', () {
      final now = DateTime(2026, 12, 10, 12);
      expect(const UpdatePrefs().dueAt(now), isTrue);
      expect(UpdatePrefs(lastCheck: now.subtract(const Duration(hours: 23))).dueAt(now), isFalse);
      expect(UpdatePrefs(lastCheck: now.subtract(const Duration(hours: 24))).dueAt(now), isTrue);
      expect(UpdatePrefs(auto: false, lastCheck: DateTime(2000)).dueAt(now), isFalse);
    });
  });

  group('deep links', () {
    test('invites: bare codes, app links, share links', () {
      expect(parseInvite('k7m2pq'), const Invite('K7M2PQ'));
      expect(parseInvite('mesic://join/K7M2PQ'), const Invite('K7M2PQ'));
      expect(
        parseInvite('mesic://join/k7m2pq?server=https%3A%2F%2Fmusic.example.com%2F'),
        const Invite('K7M2PQ', server: 'https://music.example.com'),
      );
      expect(parseInvite('mesic://join/K7M2PQ?server=javascript:alert(1)'), const Invite('K7M2PQ'));
      expect(
        parseInvite('https://music.example.com/mesic/join/K7M2PQ'),
        const Invite('K7M2PQ', server: 'https://music.example.com/mesic'),
      );
      expect(
        parseInvite('http://192.168.1.5:8080/join/ABC123/'),
        const Invite('ABC123', server: 'http://192.168.1.5:8080'),
      );
      expect(parseInvite('mesic://join/TOOLONG1'), isNull);
      expect(parseInvite('ftp://x/join/ABC123'), isNull);
      expect(parseInvite('hello'), isNull);
    });

    test('routes', () {
      expect(routeForLink('mesic://join/K7M2PQ'), '/join/K7M2PQ');
      expect(
        routeForLink('mesic://join/K7M2PQ?server=http://10.0.0.2:8080'),
        '/join/K7M2PQ?server=http%3A%2F%2F10.0.0.2%3A8080',
      );
      expect(routeForLink('mesic://lastfm?token=abc%2B1'), '/settings?lastfm_token=abc%2B1');
      expect(routeForLink('mesic://lastfm/?token='), isNull);
      expect(routeForLink('mesic://settings'), isNull);
      expect(routeForLink('https://example.com/'), isNull);
    });

    test('DeepLinks.handle routes ours and ignores the rest', () {
      final went = <String>[];
      final links = DeepLinks(went.add);
      expect(links.handle('mesic://join/ABC123'), isTrue);
      expect(links.handle('mesic://nope'), isFalse);
      expect(went, ['/join/ABC123']);
    });
  });

  test('Linux desktop entry registers the scheme for the running bundle', () {
    final e = desktopEntryFor('/home/me/apps/mesic/mesic');
    expect(e, contains('Exec="/home/me/apps/mesic/mesic" %u'));
    expect(e, contains('MimeType=x-scheme-handler/mesic;'));
    expect(e, contains('Icon=/home/me/apps/mesic/data/flutter_assets/assets/brand/icon.png'));
  });

  group('calibration', () {
    test('median', () {
      expect(median([]), isNull);
      expect(median([3, 1, 2]), 2);
      expect(median([4, 1, 3, 2]), 2.5);
    });

    test('offset is the median error to the nearest beat; misses ignored', () {
      final beats = tapBeatTimes;
      expect(beats, hasLength(tapBeats));
      expect(beats.first, beatAt(countIn));
      // Heard ~120 ms late, with jitter and one wild tap.
      final taps = [for (var i = 0; i < 8; i++) beats[i] + 120 + (i.isEven ? 6 : -6), beats[9] + 240];
      expect(tapOffset(beats, taps), 120);
      // Early taps give a negative offset.
      expect(tapOffset(beats, [for (var i = 0; i < 6; i++) beats[i] - 80]), -80);
      expect(tapOffset(beats, [for (var i = 0; i < 6; i++) beats[i] - 40]), -40);
    });

    test('too few usable taps gives null', () {
      final beats = tapBeatTimes;
      expect(tapOffset(beats, [beats[0] + 10, beats[1] + 10, beats[2] + 10]), isNull);
      expect(tapOffset(beats, [for (var i = 0; i < 8; i++) beats[i] + beatMs ~/ 2]), isNull);
      expect(tapOffset(const [], const [1, 2, 3, 4]), isNull);
    });

    test('click track is a valid mono 16-bit WAV with a click on each beat', () {
      final wav = clickTrackWav(sampleRate: 8000);
      final b = ByteData.sublistView(wav);
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
      expect(b.getUint16(22, Endian.little), 1); // mono
      expect(b.getUint32(24, Endian.little), 8000);
      final dataLen = b.getUint32(40, Endian.little);
      expect(wav.length, 44 + dataLen);
      int sampleAt(int ms) => b.getInt16(44 + (8000 * ms ~/ 1000) * 2, Endian.little);
      expect(sampleAt(beatAt(0) - 50), 0); // silence before the first click
      final start = 8000 * beatAt(5) ~/ 1000;
      var peak = 0;
      for (var i = start; i < start + 80; i++) {
        final v = b.getInt16(44 + i * 2, Endian.little).abs();
        if (v > peak) peak = v;
      }
      expect(peak, greaterThan(10000));
    });
  });

  group('Last.fm link flow', () {
    test('accepts one callback for the same account within 15 minutes', () async {
      SharedPreferences.setMockInitialValues({});
      final p = await SharedPreferences.getInstance();
      final t0 = DateTime(2026, 12, 10, 12);
      expect(await LastfmLinkFlow.take(p, 'srv#1', now: t0), isFalse, reason: 'nothing started');
      await LastfmLinkFlow.begin(p, 'srv#1', now: t0);
      expect(await LastfmLinkFlow.take(p, 'srv#2', now: t0), isFalse, reason: 'other account');
      await LastfmLinkFlow.begin(p, 'srv#1', now: t0);
      expect(await LastfmLinkFlow.take(p, 'srv#1', now: t0.add(const Duration(minutes: 16))), isFalse);
      await LastfmLinkFlow.begin(p, 'srv#1', now: t0);
      expect(await LastfmLinkFlow.take(p, 'srv#1', now: t0.add(const Duration(minutes: 2))), isTrue);
      expect(
        await LastfmLinkFlow.take(p, 'srv#1', now: t0.add(const Duration(minutes: 3))),
        isFalse,
        reason: 'one-shot',
      );
    });
  });

  group('sign-in checks', () {
    Uri root(String s) => (parseServerUrl(s) as ValidServerUrl).uri;

    test('pasted admin panel URLs resolve to the server root', () {
      expect(root('http://localhost:8080/admin'), Uri.parse('http://localhost:8080/'));
      expect(root('http://localhost:8080/admin/users/3'), Uri.parse('http://localhost:8080/'));
      expect(root('https://music.example.com/mesic/admin/'), Uri.parse('https://music.example.com/mesic/'));
      expect(root('https://music.example.com/administrator'), Uri.parse('https://music.example.com/administrator/'));
    });

    test('only a real version answer counts as a Mesic server', () {
      expect(VersionInfo.fromJson({'version': '0.1.6', 'commit': null}).version, '0.1.6');
      expect(VersionInfo.fromJson({'version': '1.2.3-rc1', 'commit': 'abc'}).commit, 'abc');
      for (final bad in <Map<String, dynamic>>[
        {},
        {'name': 'other'},
        {'version': 'nginx'},
        {'version': 3},
        {'version': '1.2.3', 'commit': 7},
      ]) {
        expect(() => VersionInfo.fromJson(bad), throwsFormatException, reason: '$bad');
      }
    });
  });

  test('download quality defaults to Normal, as in the old app', () {
    expect(const QualityPrefs().download, TierChoice.normal);
    expect(QualityPrefs.fromJson(const {}).download, TierChoice.normal);
  });
}
