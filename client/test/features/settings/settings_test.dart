// Settings, first-run setup and the update controller against a fake server.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/app.dart';
import 'package:mesic/core/api/mesic_api.dart';
import 'package:mesic/core/auth/session.dart';
import 'package:mesic/core/lights/lights.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/platform/platform_bootstrap.dart';
import 'package:mesic/core/platform/updates.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/router/router.dart';
import 'package:mesic/core/storage/cover_cache.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:mesic/core/theme/theme_settings.dart';
import 'package:mesic/core/visualizer/visualizer_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers.dart';

final _server = Uri.parse('http://music.test/');

FakeAdapter _fakeServer({bool share = false, bool autoplayDefault = true}) {
  var shareActivity = share;
  return FakeAdapter({
    'GET version': (r) => (200, {'version': '0.2.0', 'commit': 'abcdef123'}),
    'GET me': (r) => (200, {'id': 1, 'username': 'admin', 'role': 'admin'}),
    'POST auth/login': (r) => (200, tokensJson()),
    'GET home': (r) => (200, <Object>[]),
    'GET albums': (r) => (200, <Object>[]),
    'GET artists': (r) => (200, <Object>[]),
    'GET mixes': (r) => (200, <Object>[]),
    'GET playlists': (r) => (200, <Object>[]),
    'GET recommend/settings': (r) => (200, {'autoplay_default': autoplayDefault}),
    'GET me/privacy': (r) => (200, {'share_activity': shareActivity}),
    'PUT me/privacy': (r) {
      shareActivity = (r.data as Map)['share_activity'] as bool;
      return (200, {'share_activity': shareActivity});
    },
    'GET me/scrobble': (r) => (200, {'listenbrainz': true, 'lastfm': false, 'lastfm_available': true, 'pending': 3}),
    'GET me/lastfm/callback': (r) => (200, {'name': 'rj'}),
  });
}

class _Fakes {
  _Fakes(this.container, this.adapter);
  final ProviderContainer container;
  final FakeAdapter adapter;
}

Future<_Fakes> _pump(
  WidgetTester tester, {
  Size size = const Size(1440, 900),
  bool signedIn = true,
  Map<String, Object> prefs = const {},
  FakeAdapter? adapter,
  ReleaseInfo? latest,
  String? at,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues(prefs);
  final sp = await SharedPreferences.getInstance();
  final fake = adapter ?? _fakeServer();
  CoverImage.debugFetch = (_) async => Uint8List(0);
  addTearDown(() => CoverImage.debugFetch = null);
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(sp),
      sessionStoreProvider.overrideWithValue(MemorySessionStore()),
      initialSessionProvider.overrideWithValue(
        signedIn ? StoredSession(server: _server, tokens: TokenPair.fromJson(tokensJson())) : null,
      ),
      apiFactoryProvider.overrideWithValue(
        ({required server, tokens, onTokens, onSessionExpired}) => MesicApi(
          server: server,
          tokens: tokens,
          onTokens: onTokens,
          onSessionExpired: onSessionExpired,
          adapter: fake,
        ),
      ),
      audioEngineProvider.overrideWithValue(FakeEngine()),
      appInfoProvider.overrideWith(
        (ref) async => const AppInfo(version: '0.2.0', buildNumber: '20', platform: 'Linux'),
      ),
      installKindProvider.overrideWithValue(InstallKind.linuxPortable),
      releaseFetcherProvider.overrideWithValue(() async => latest),
    ],
    retry: (_, _) => null,
  );
  addTearDown(container.dispose);
  container.read(platformBootstrapProvider);
  await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const MesicApp()));
  if (at != null) container.read(routerProvider).go(at);
  await _settle(tester);
  return _Fakes(container, fake);
}

/// Pumps fixed steps (backdrops animate forever, so no pumpAndSettle).
Future<void> _settle(WidgetTester tester, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Scrolls [f] into view and lets the frame land.
Future<void> _reveal(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump(const Duration(milliseconds: 100));
}

/// Lets toast timers run out so no timer outlives the test.
Future<void> _toastsGone(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(seconds: 1));
  }
}

String _location(ProviderContainer c) => c.read(routerProvider).routerDelegate.currentConfiguration.uri.toString();

void main() {
  testWidgets('desktop: two panes, every category opens', (tester) async {
    await _pump(tester, at: '/settings');
    expect(find.text('Settings'), findsWidgets);
    expect(find.text('Account & server'), findsWidgets);
    expect(find.text('Signed in as admin'), findsOneWidget);
    expect(find.text('Mesic 0.2.0 · abcdef1'), findsOneWidget);

    for (final label in ['Playback', 'Audio quality', 'Downloads & storage', 'Appearance', 'Friends & privacy']) {
      await tester.tap(find.text(label).first);
      await _settle(tester, 5);
    }
    expect(find.text("Share what I'm playing"), findsOneWidget);
    expect(find.text('3 scrobbles waiting to be sent'), findsOneWidget);
    expect(find.text('LINKED'), findsOneWidget);

    await tester.tap(find.text('About & updates').first);
    await _settle(tester, 5);
    expect(find.textContaining('Version 0.2.0 (20) · Linux'), findsOneWidget);
  });

  testWidgets('phone: grouped list, a category opens as its own page', (tester) async {
    final f = await _pump(tester, size: const Size(400, 860), at: '/settings');
    expect(find.text('Listening'.toUpperCase()), findsOneWidget);
    expect(find.text('True black'), findsNothing);
    await _reveal(tester, find.text('Appearance'));
    await tester.tap(find.text('Appearance'));
    await _settle(tester);
    expect(find.text('True black'), findsOneWidget);
    await tester.tap(find.text('True black'));
    await _settle(tester, 3);
    expect(f.container.read(themeSettingsProvider).trueBlack, isTrue);
    expect(f.container.read(sharedPreferencesProvider).getBool(PrefKeys.trueBlack), isTrue);
  });

  testWidgets('privacy switch saves to the server', (tester) async {
    final f = await _pump(tester, at: '/settings?s=social');
    await tester.tap(find.text("Share what I'm playing"));
    await _settle(tester, 3);
    expect(f.adapter.count('PUT me/privacy'), 1);
  });

  testWidgets('autoplay: server default until the user chooses', (tester) async {
    final f = await _pump(tester, adapter: _fakeServer(autoplayDefault: false), at: '/settings?s=playback');
    expect(f.container.read(playerControllerProvider).autoplay, isFalse);
    await tester.tap(find.text('Autoplay'));
    await _settle(tester, 3);
    final p = f.container.read(sharedPreferencesProvider);
    expect(p.getBool(PrefKeys.autoplay), isTrue);
    expect(p.getBool(PrefKeys.autoplaySet), isTrue);

    // Loudness normalisation, sleep timer and speed come from the shared player settings.
    expect(f.container.read(audioSettingsProvider).normalize, isTrue);
    await tester.tap(find.text('Even out loudness'));
    await _settle(tester, 3);
    expect(f.container.read(audioSettingsProvider).normalize, isFalse);
    await _reveal(tester, find.text('End of song'));
    await tester.tap(find.text('End of song'));
    await _settle(tester, 3);
    expect(f.container.read(playerProvider).sleepAtEndOfTrack, isTrue);
    await _reveal(tester, find.text('1.25×'));
    await tester.tap(find.text('1.25×'));
    await _settle(tester, 3);
    expect(f.container.read(playerProvider).speed, 1.25);
  });

  testWidgets('mesic://lastfm callback completes a link this app started', (tester) async {
    final started = jsonEncode({'account': 'http://music.test/#1', 'at': DateTime.now().millisecondsSinceEpoch});
    final f = await _pump(tester, prefs: {PrefKeys.lastfmPending: started}, at: '/settings?lastfm_token=tok');
    expect(f.adapter.count('GET me/lastfm/callback'), 1);
    expect(find.text('Last.fm linked as rj'), findsOneWidget);
    await _toastsGone(tester);
  });

  testWidgets('an unsolicited mesic://lastfm link is ignored', (tester) async {
    final f = await _pump(tester, at: '/settings?lastfm_token=attacker');
    expect(f.adapter.count('GET me/lastfm/callback'), 0);
    expect(find.textContaining('Last.fm linked'), findsNothing);
  });

  testWidgets('existing sessions skip first-run setup', (tester) async {
    final f = await _pump(tester);
    expect(_location(f.container), '/');
    expect(f.container.read(sharedPreferencesProvider).getBool(PrefKeys.onboarded), isTrue);
  });

  testWidgets('a new sign-in goes through setup, then home', (tester) async {
    final f = await _pump(tester, size: const Size(400, 860), signedIn: false);
    await tester.enterText(find.byType(TextField).first, 'music.test');
    await tester.tap(find.text('Continue'));
    await _settle(tester);
    await tester.enterText(find.byType(TextField).at(0), 'admin');
    await tester.enterText(find.byType(TextField).at(1), 'secret');
    await tester.tap(find.text('Sign in').last);
    await _settle(tester, 10);
    expect(_location(f.container), '/setup');
    expect(find.text('Make it yours'), findsOneWidget);
    expect(find.text('STEP 3 OF 4'), findsOneWidget);

    await tester.tap(find.text('Low').first); // Wi-Fi quality
    await _settle(tester, 3);
    expect(f.container.read(qualityPrefsProvider).wifi, TierChoice.low);

    await _reveal(tester, find.text('Continue'));
    await tester.tap(find.text('Continue'));
    await _settle(tester);
    expect(find.text("You're all set, admin!"), findsOneWidget);
    await tester.tap(find.text('Start listening'));
    await _settle(tester);
    expect(_location(f.container), '/');
    final p = f.container.read(sharedPreferencesProvider);
    expect(p.getBool(PrefKeys.onboarded), isTrue);
    expect(p.getBool(PrefKeys.setupPending), isNull);
  });

  testWidgets('a device that already finished setup signs in straight to home', (tester) async {
    final f = await _pump(tester, size: const Size(400, 860), signedIn: false, prefs: {PrefKeys.onboarded: true});
    await tester.enterText(find.byType(TextField).first, 'music.test');
    await tester.tap(find.text('Continue'));
    await _settle(tester);
    await tester.enterText(find.byType(TextField).at(0), 'admin');
    await tester.enterText(find.byType(TextField).at(1), 'secret');
    await tester.tap(find.text('Sign in').last);
    await _settle(tester, 10);
    expect(_location(f.container), '/');
  });

  testWidgets('sign out, sign in again: the server autoplay default applies with no "Not signed in" error', (
    tester,
  ) async {
    final logs = <String>[];
    final print = debugPrint;
    debugPrint = (m, {wrapWidth}) => logs.add(m ?? '');
    addTearDown(() => debugPrint = print);
    final f = await _pump(
      tester,
      size: const Size(400, 860),
      adapter: _fakeServer(autoplayDefault: false),
      at: '/settings',
    );
    unawaited(f.container.read(sessionProvider.notifier).logout());
    await _settle(tester);
    expect(_location(f.container), startsWith('/login'));
    final asked = f.adapter.requests.where((r) => r.uri.path.endsWith('recommend/settings')).length;
    // Signed out, nothing asks for it.
    f.container.read(playerControllerProvider).autoplay = true;
    await _settle(tester);
    expect(f.adapter.requests.where((r) => r.uri.path.endsWith('recommend/settings')), hasLength(asked));
    unawaited(f.container.read(sessionProvider.notifier).login(_server, 'admin', 'secret'));
    await _settle(tester, 10);
    expect(logs.where((l) => l.contains('Autoplay default')), isEmpty);
    expect(f.adapter.requests.where((r) => r.uri.path.endsWith('recommend/settings')), hasLength(asked + 1));
    expect(f.container.read(playerControllerProvider).autoplay, isFalse);
  });

  testWidgets('the "session ended" notice stays on the sign-in step after Continue', (tester) async {
    final server = _fakeServer()
      ..routes['GET me'] = ((r) => (401, {'error': 'revoked'}))
      ..routes['POST auth/refresh'] = ((r) => (401, {'error': 'revoked'}));
    await _pump(tester, size: const Size(400, 860), adapter: server);
    await tester.tap(find.text('Continue'));
    await _settle(tester);
    expect(find.text('Sign in'), findsWidgets);
    expect(find.text('Your session has ended. Sign in again.'), findsOneWidget);
  });

  testWidgets('a session that ended shows why on the first login step', (tester) async {
    final server = _fakeServer()
      ..routes['GET me'] = ((r) => (401, {'error': 'revoked'}))
      ..routes['POST auth/refresh'] = ((r) => (401, {'error': 'revoked'}));
    await _pump(tester, size: const Size(400, 860), adapter: server);
    expect(find.text('Connect to your server'), findsOneWidget);
    expect(find.text('Your session has ended. Sign in again.'), findsOneWidget);
  });

  testWidgets('no scheme typed: a bad https certificate is reported, never retried over http', (tester) async {
    final server = FakeAdapter({
      'GET version': (r) => r.uri.scheme == 'https'
          ? throw const HandshakeException('CERTIFICATE_VERIFY_FAILED')
          : (200, {'version': '0.2.0'}),
    });
    await _pump(tester, size: const Size(400, 860), signedIn: false, adapter: server);
    await tester.enterText(find.byType(TextField).first, 'music.example.com');
    await tester.tap(find.text('Continue'));
    await _settle(tester);
    expect(server.requests.where((r) => r.uri.scheme == 'http'), isEmpty);
    expect(find.textContaining("certificate this device doesn't trust"), findsOneWidget);
    expect(find.text('Sign in'), findsNothing);
  });

  testWidgets('unreachable https falls back to http and says it is not encrypted', (tester) async {
    final server = FakeAdapter({
      'GET version': (r) => r.uri.scheme == 'https'
          ? throw const SocketException('Connection refused')
          : (200, {'version': '0.2.0', 'commit': null}),
    });
    await _pump(tester, size: const Size(400, 860), signedIn: false, adapter: server);
    await tester.enterText(find.byType(TextField).first, 'music.example.com');
    await tester.tap(find.text('Continue'));
    await _settle(tester);
    expect(find.textContaining('Not encrypted (http)'), findsOneWidget);
  });

  testWidgets('a host that answers JSON but is not Mesic is rejected', (tester) async {
    final server = FakeAdapter({
      'GET version': (r) => (200, {'name': 'some other app'}),
    });
    await _pump(tester, size: const Size(400, 860), signedIn: false, adapter: server);
    await tester.enterText(find.byType(TextField).first, 'http://10.0.0.5:8080/admin');
    await tester.tap(find.text('Continue'));
    await _settle(tester);
    expect(server.requests.single.uri.toString(), 'http://10.0.0.5:8080/api/v1/version');
    expect(find.textContaining("doesn't look like a Mesic server"), findsOneWidget);
  });

  group('updates', () {
    final newer = ReleaseInfo.fromJson({
      'tag_name': 'v0.3.0',
      'html_url': 'https://github.com/aka-nahal/mesic/releases/tag/v0.3.0',
      'body': '* Better',
      'assets': [
        {
          'name': 'mesic-linux-x64.tar.gz',
          'browser_download_url': 'https://github.com/aka-nahal/mesic/releases/download/v0.3.0/mesic-linux-x64.tar.gz',
          'size': 1000,
          'state': 'uploaded',
        },
      ],
    });

    testWidgets('a newer release without this install\'s download is not offered', (tester) async {
      final bare = ReleaseInfo.fromJson({'tag_name': 'v0.3.0', 'html_url': 'https://x.test/'});
      final f = await _pump(tester, latest: bare, at: '/settings?s=about');
      final found = await f.container.read(updateControllerProvider.notifier).check();
      await _settle(tester, 4);
      expect(found, isNull);
      expect(find.text('Mesic 0.3.0 is ready'), findsNothing);
    });

    testWidgets('a newer release shows the banner and the About entry', (tester) async {
      final f = await _pump(tester, latest: newer, at: '/settings?s=about');
      final found = await f.container.read(updateControllerProvider.notifier).check(now: DateTime(2026, 12, 10));
      await _settle(tester, 6);
      expect(found?.version, '0.3.0');
      expect(find.text('Mesic 0.3.0 is ready'), findsOneWidget);
      expect(find.text('Mesic 0.3.0 is available'), findsOneWidget);
      final saved = f.container.read(sharedPreferencesProvider).getJson(PrefKeys.updates)!;
      expect(saved['lastCheck'], DateTime(2026, 12, 10).millisecondsSinceEpoch);

      await tester.tap(find.bySemanticsLabel('Dismiss'));
      await _settle(tester, 6);
      expect(f.container.read(updateControllerProvider).showBanner, isFalse);
    });

    testWidgets('same version: up to date, no banner', (tester) async {
      final same = ReleaseInfo.fromJson({'tag_name': 'v0.2.0', 'html_url': 'https://x.test/'});
      final f = await _pump(tester, latest: same, at: '/settings?s=about');
      await tester.tap(find.text('Check for updates'));
      await _settle(tester, 4);
      expect(f.container.read(updateControllerProvider).available, isNull);
      expect(find.text('Mesic is up to date'), findsWidgets);
      await _toastsGone(tester);
    });

    test('automatic check respects the switch and the 24 h window', () async {
      SharedPreferences.setMockInitialValues({});
      final sp = await SharedPreferences.getInstance();
      var calls = 0;
      final c = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(sp),
          appInfoProvider.overrideWith(
            (ref) async => const AppInfo(version: '0.2.0', buildNumber: '20', platform: 'Android'),
          ),
          installKindProvider.overrideWithValue(InstallKind.windows),
          releaseFetcherProvider.overrideWithValue(() async {
            calls++;
            return null;
          }),
        ],
      );
      addTearDown(c.dispose);
      final ctl = c.read(updateControllerProvider.notifier);
      final now = DateTime(2026, 12, 10, 12);
      await ctl.maybeAutoCheck(now: now);
      await ctl.maybeAutoCheck(now: now.add(const Duration(hours: 2)));
      expect(calls, 1);
      await ctl.maybeAutoCheck(now: now.add(const Duration(hours: 25)));
      expect(calls, 2);
      ctl.setAuto(false);
      await ctl.maybeAutoCheck(now: now.add(const Duration(days: 3)));
      expect(calls, 2);
      expect(sp.getJson(PrefKeys.updates)!['auto'], isFalse);
    });
  });

  testWidgets('calibrate opens full screen from Playback', (tester) async {
    await _pump(tester, at: '/settings?s=playback');
    await _reveal(tester, find.text('Calibrate: tap on the beat'));
    await tester.tap(find.text('Calibrate: tap on the beat'));
    await _settle(tester);
    expect(find.text('Tap on the beat'), findsOneWidget);
    expect(GoRouter.of(tester.element(find.text('Tap on the beat'))).canPop(), isTrue);
  });

  testWidgets('visualizer settings: style, toggles and the whole-screen switch persist', (tester) async {
    final f = await _pump(tester, at: '/settings?s=appearance');
    await _reveal(tester, find.text('Full screen & visualizer'.toUpperCase()));
    final c = f.container;
    final sp = c.read(sharedPreferencesProvider);

    await _reveal(tester, find.text('Embers'));
    await tester.tap(find.text('Embers'));
    await _settle(tester, 3);
    expect(c.read(visualizerSettingsProvider).style, VisualizerStyle.embers);
    expect(sp.getString(PrefKeys.visualizer), contains('embers'));

    await _reveal(tester, find.text('Reduce motion'));
    await tester.tap(find.text('Reduce motion'));
    await _settle(tester, 3);
    expect(c.read(visualizerSettingsProvider).calm, isTrue);

    await _reveal(tester, find.text('Use the whole screen'));
    final before = c.read(visualizerSettingsProvider).osFullscreen;
    await tester.tap(find.text('Use the whole screen'));
    await _settle(tester, 3);
    expect(c.read(visualizerSettingsProvider).osFullscreen, !before);

    await _reveal(tester, find.text('Visualizer'));
    await tester.tap(find.text('Visualizer'));
    await _settle(tester, 3);
    expect(c.read(visualizerSettingsProvider).on, isFalse);
    expect(sp.getString(PrefKeys.visualizer), contains('"on":false'));
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('lights: OpenRGB server and WLED strips persist', (tester) async {
    final f = await _pump(tester, at: '/settings?s=appearance');
    final c = f.container;
    final sp = c.read(sharedPreferencesProvider);
    // No flash off Android.
    expect(find.text('Flash on the beat'), findsNothing);

    await _reveal(tester, find.text('OpenRGB'));
    await tester.tap(find.text('OpenRGB'));
    await _settle(tester, 3);
    expect(c.read(lightsSettingsProvider).openRgb, isTrue);
    await _reveal(tester, find.text('OpenRGB server'));
    await tester.tap(find.text('OpenRGB server'));
    await _settle(tester);
    await tester.enterText(find.byType(TextField), '192.168.1.20:6800');
    await tester.tap(find.text('Save'));
    await _settle(tester, 3);
    expect(c.read(lightsSettingsProvider).openRgbHost, '192.168.1.20');
    expect(c.read(lightsSettingsProvider).openRgbPort, 6800);

    await _reveal(tester, find.text('WLED'));
    await tester.tap(find.text('WLED'));
    await _settle(tester, 3);
    await _reveal(tester, find.text('Add a strip'));
    await tester.tap(find.text('Add a strip'));
    await _settle(tester);
    await tester.enterText(find.byType(TextField), '192.168.1.40');
    await tester.pump();
    await tester.tap(find.text('Add'));
    await _settle(tester, 3);
    expect(c.read(lightsSettingsProvider).wledAddresses, ['192.168.1.40']);
    expect(find.text('192.168.1.40'), findsOneWidget);
    expect(sp.getString(PrefKeys.lights), contains('192.168.1.40'));

    await tester.tap(find.byTooltip('Remove'));
    await _settle(tester, 3);
    expect(c.read(lightsSettingsProvider).wledAddresses, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('visualizer settings: the system asking for less motion shows reduce motion on and locked', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final f = await _pump(tester, size: const Size(400, 860), at: '/settings?s=appearance');
    await _reveal(tester, find.text('Reduce motion'));
    expect(find.text('Your system asks for less motion.'), findsOneWidget);
    expect(find.text('Use the whole screen'), findsNothing, reason: 'desktop only');
    await tester.tap(find.text('Reduce motion'));
    await _settle(tester, 3);
    expect(f.container.read(visualizerSettingsProvider).calm, isFalse, reason: 'locked by the system');
  });
}
