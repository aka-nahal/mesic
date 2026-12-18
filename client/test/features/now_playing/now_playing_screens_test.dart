// Now playing, quality sheet, queue and lyrics in the real app against a fake server.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/app.dart';
import 'package:mesic/core/api/mesic_api.dart';
import 'package:mesic/core/auth/session.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/platform/window_mode.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/router/router.dart';
import 'package:mesic/core/shell/shell_state.dart';
import 'package:mesic/core/storage/cover_cache.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:mesic/core/theme/app_theme.dart';
import 'package:mesic/features/ambient/ambient_prefs.dart';
import 'package:mesic/features/now_playing/quality_settings_panel.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers.dart';

final _server = Uri.parse('http://music.test/');

Map<String, Handler> routes() => {
  'GET version': (r) => (200, {'version': '0.2.0', 'commit': null}),
  'GET me': (r) => (200, {'id': 1, 'username': 'admin', 'role': 'admin', 'allow_original': false}),
  'GET home': (r) => (200, <Object>[]),
  'GET albums': (r) => (200, [albumJson(1)]),
  'GET artists': (r) => (200, <Object>[]),
  'GET mixes': (r) => (200, <Object>[]),
  'GET playlists': (r) => (200, <Object>[]),
  'POST plays': (r) => (204, null),
  'GET tracks/1/rating': (r) => (200, {'rating': 4}),
  'GET tracks/1/lyrics': (r) => (
    200,
    {
      'synced': true,
      'source': 'sidecar',
      'lines': [
        {'time_ms': 0, 'text': 'First line of the song'},
        {'time_ms': 4000, 'text': 'Second line arrives'},
      ],
    },
  ),
  'GET tracks/2/lyrics': (r) => (404, {'error': 'not found'}),
  for (final id in [1, 2, 3])
    'GET tracks/$id/stream-url': (r) => (
      200,
      {
        'url': '/api/v1/stream/$id?sig=x',
        'expires_at': 4102444800,
        'tier': r.uri.queryParameters['tier'],
        'codec': 'AAC',
        'bitrate_kbps': 256,
        'sample_rate': 44100,
      },
    ),
};

Future<ProviderContainer> pump(WidgetTester tester, Size size, {Map<String, Handler> extra = const {}}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final sp = await SharedPreferences.getInstance();
  final adapter = FakeAdapter({...routes(), ...extra});
  CoverImage.debugFetch = (_) async => Uint8List(0);
  addTearDown(() => CoverImage.debugFetch = null);
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(sp),
      sessionStoreProvider.overrideWithValue(MemorySessionStore()),
      initialSessionProvider.overrideWithValue(
        StoredSession(server: _server, tokens: TokenPair.fromJson(tokensJson())),
      ),
      apiFactoryProvider.overrideWithValue(
        ({required server, tokens, onTokens, onSessionExpired}) => MesicApi(
          server: server,
          tokens: tokens,
          onTokens: onTokens,
          onSessionExpired: onSessionExpired,
          adapter: adapter,
        ),
      ),
      audioEngineProvider.overrideWithValue(FakeEngine()),
    ],
    retry: (_, _) => null,
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const MesicApp()));
  await pumpFor(tester, const Duration(milliseconds: 600));
  return container;
}

Future<void> pumpFor(WidgetTester tester, [Duration d = const Duration(milliseconds: 800)]) async {
  for (var t = Duration.zero; t < d; t += const Duration(milliseconds: 100)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Starts [tracks] and pumps until the player has settled (the load is real async work).
Future<void> play(WidgetTester tester, ProviderContainer c, [List<int> ids = const [1, 2, 3]]) async {
  final done = c.read(playerProvider.notifier).playTracks([for (final id in ids) track(id)]);
  await pumpFor(tester);
  await done;
}

/// The designs were already shown side by side, so the display opens straight onto one.
void seenDesigns(ProviderContainer c) =>
    c.read(ambientPrefsProvider.notifier).set(c.read(ambientPrefsProvider).copyWith(introduced: true));

void main() {
  testWidgets('desktop: now playing shows the live quality and the sheet changes it', (tester) async {
    final c = await pump(tester, const Size(1440, 900));
    await play(tester, c);
    c.read(nowPlayingPanelProvider.notifier).expand();
    await pumpFor(tester);
    expect(find.text('Track 1'), findsWidgets);
    expect(find.text('Up next'), findsWidgets, reason: 'side panel tab');
    expect(find.text('AUTO · HIGH'), findsWidgets);
    expect(c.read(playerProvider).originalAllowed, isFalse, reason: 'from GET me');

    await tester.tap(find.text('AUTO · HIGH').first);
    await pumpFor(tester);
    expect(find.text('Sound quality'), findsOneWidget);
    expect(find.text('High · AAC 256 kbps · 44.1 kHz'), findsWidgets);
    expect(find.text('NOT ON THIS SERVER'), findsOneWidget);
    expect(find.text('Data saver'), findsOneWidget);

    await tester.tap(find.text('Low').last);
    await pumpFor(tester);
    expect(c.read(qualityPrefsProvider).wifi, TierChoice.low);
    expect(c.read(playerProvider).quality!.tier, Tier.low);

    await tester.tap(find.text('Mobile data'));
    await pumpFor(tester, const Duration(milliseconds: 300));
    await tester.tap(find.text('Normal').last);
    await pumpFor(tester, const Duration(milliseconds: 300));
    expect(c.read(qualityPrefsProvider).mobile, TierChoice.normal);
    expect(c.read(qualityPrefsProvider).wifi, TierChoice.low, reason: 'each network keeps its own');
  });

  testWidgets('phone: tabs switch between the cover, synced lyrics and up next', (tester) async {
    final c = await pump(tester, const Size(400, 860));
    await play(tester, c);
    c.read(nowPlayingPanelProvider.notifier).expand();
    await pumpFor(tester);
    expect(find.text('PLAYING FROM ALBUM'), findsOneWidget);

    await tester.tap(find.text('Lyrics'));
    await pumpFor(tester);
    expect(find.text('First line of the song'), findsOneWidget);

    await tester.tap(find.text('Up next'));
    await pumpFor(tester);
    expect(find.text('Track 2'), findsWidgets);
    expect(find.text('Track 3'), findsWidgets);
  });

  testWidgets('queue page: sections, clear the queued songs', (tester) async {
    final c = await pump(tester, const Size(1440, 900));
    await play(tester, c);
    final queued = c.read(playerProvider.notifier).enqueue([track(3)]);
    await pumpFor(tester, const Duration(milliseconds: 300));
    await queued;
    unawaited(c.read(routerProvider).push('/queue'));
    await pumpFor(tester);
    expect(find.text('NOW PLAYING'), findsOneWidget);
    expect(find.text('NEXT UP'), findsOneWidget);
    expect(find.text('LATER'), findsOneWidget);
    expect(find.text('From Album 1'), findsOneWidget);

    await tester.tap(find.text('Clear').first);
    await pumpFor(tester);
    expect([for (final e in c.read(playerProvider).queue) e.track.id], [1, 2, 3]);
    expect(find.text('LATER'), findsNothing);
  });

  testWidgets('lyrics page: none for this song gets a calm empty state', (tester) async {
    final c = await pump(tester, const Size(1440, 900));
    await play(tester, c, [2]);
    unawaited(c.read(routerProvider).push('/lyrics'));
    await pumpFor(tester);
    expect(find.text('Just listen to this one'), findsOneWidget);
  });

  testWidgets('lyrics page: search again finds lyrics the server did not have before', (tester) async {
    var refreshed = 0;
    final lyrics = {
      'synced': true,
      'source': 'lrclib',
      'lines': [
        {'time_ms': 0, 'text': 'Found on the second try'},
      ],
    };
    final c = await pump(
      tester,
      const Size(1440, 900),
      extra: {
        'GET tracks/2/lyrics': (r) => refreshed > 0 ? (200, lyrics) : (404, {'error': 'not found'}),
        'POST tracks/2/lyrics/refresh': (r) {
          refreshed++;
          return (200, lyrics);
        },
      },
    );
    await play(tester, c, [2]);
    unawaited(c.read(routerProvider).push('/lyrics'));
    await pumpFor(tester);
    expect(find.text('Just listen to this one'), findsOneWidget);

    await tester.tap(find.text('Search again'));
    await pumpFor(tester);
    expect(refreshed, 1);
    expect(find.text('Found on the second try'), findsOneWidget);
    await pumpFor(tester, const Duration(seconds: 6)); // the toast goes away
  });

  testWidgets('ambient display: lyrics and the song on black; dims, then gives everything back', (tester) async {
    final c = await pump(tester, const Size(400, 860));
    await play(tester, c);
    seenDesigns(c);
    WindowMode.debugCalls.clear();
    unawaited(c.read(routerProvider).push('/ambient'));
    await pumpFor(tester);
    expect(find.text('First line of the song'), findsOneWidget);
    expect(find.text('Track 1'), findsOneWidget);
    expect(WindowMode.debugCalls, containsAll(['setKeepScreenOn(true)', 'setShowWhenLocked(true)']));

    // Left alone, the screen turns down; a touch brings it back.
    await pumpFor(tester, const Duration(seconds: 21));
    expect(WindowMode.debugCalls, contains('setScreenBrightness(0.04)'));
    WindowMode.debugCalls.clear();
    await tester.tapAt(const Offset(200, 500));
    await pumpFor(tester, const Duration(milliseconds: 300));
    expect(WindowMode.debugCalls, contains('setScreenBrightness(-1.0)'));

    await tester.tap(find.byTooltip('Leave'));
    await pumpFor(tester);
    expect(find.text('First line of the song'), findsNothing);
    expect(
      WindowMode.debugCalls,
      containsAll(['setKeepScreenOn(false)', 'setShowWhenLocked(false)', 'setScreenBrightness(-1.0)']),
    );
  });

  testWidgets('ambient display: designs change with a swipe or the arrows, and the choice is kept', (tester) async {
    final c = await pump(tester, const Size(400, 860));
    await play(tester, c);
    seenDesigns(c);
    expect(c.read(ambientPrefsProvider).design, AmbientDesign.lyrics);
    unawaited(c.read(routerProvider).push('/ambient'));
    await pumpFor(tester);

    // A swipe to the left: the next design (clouds of colour, the line over them).
    await tester.fling(find.byType(Scaffold).last, const Offset(-300, 0), 1200);
    await pumpFor(tester);
    expect(c.read(ambientPrefsProvider).design, AmbientDesign.aura);
    expect(find.text('Aura'), findsOneWidget);
    expect(find.text('First line of the song'), findsWidgets);

    // The arrows go on through every design and back round to the first.
    for (final d in [...AmbientDesign.values.skip(2), AmbientDesign.lyrics]) {
      await tester.tap(find.byTooltip('Next design'));
      await pumpFor(tester);
      expect(c.read(ambientPrefsProvider).design, d);
      expect(find.text('First line of the song'), findsWidgets, reason: d.name);
      expect(tester.takeException(), isNull);
    }
    await tester.tap(find.byTooltip('Previous design'));
    await pumpFor(tester);
    expect(c.read(ambientPrefsProvider).design, AmbientDesign.minimal);
    final sp = await SharedPreferences.getInstance();
    expect(sp.getString(PrefKeys.ambient), contains('"design":"minimal"'));
    await tester.tap(find.byTooltip('Leave'));
    await pumpFor(tester);
  });

  testWidgets('ambient display: the first time, every design plays side by side to pick from', (tester) async {
    final c = await pump(tester, const Size(400, 860));
    await play(tester, c);
    unawaited(c.read(routerProvider).push('/ambient'));
    await pumpFor(tester);
    expect(find.text('Pick a look'), findsOneWidget);
    expect(find.text('Use Lyrics'), findsOneWidget);
    // Live: the song's lyrics play inside the frames.
    expect(find.text('First line of the song'), findsWidgets);

    await tester.fling(find.byType(PageView), const Offset(-250, 0), 1000);
    await pumpFor(tester);
    expect(find.text('Use Aura'), findsOneWidget);
    await tester.tap(find.text('Use Aura'));
    await pumpFor(tester);
    expect(find.text('Pick a look'), findsNothing);
    expect(c.read(ambientPrefsProvider).design, AmbientDesign.aura);
    expect(c.read(ambientPrefsProvider).introduced, isTrue);

    // From the switcher, again; "Not now" keeps the design there was.
    await tester.tapAt(const Offset(200, 400));
    await pumpFor(tester, const Duration(milliseconds: 300));
    await tester.tap(find.byTooltip('All designs'));
    await pumpFor(tester);
    expect(find.text('Use Aura'), findsOneWidget);
    await tester.tap(find.text('Not now'));
    await pumpFor(tester);
    expect(find.text('Pick a look'), findsNothing);
    expect(c.read(ambientPrefsProvider).design, AmbientDesign.aura);
    await tester.tap(find.byTooltip('Leave'));
    await pumpFor(tester);

    // Seen once: it opens straight onto the design.
    unawaited(c.read(routerProvider).push('/ambient'));
    await pumpFor(tester);
    expect(find.text('Pick a look'), findsNothing);
    await tester.tap(find.byTooltip('Leave'));
    await pumpFor(tester);
  });

  for (final size in const [Size(860, 400), Size(320, 568), Size(800, 1280)]) {
    testWidgets('ambient display: every design and the gallery fit at $size', (tester) async {
      final c = await pump(tester, size);
      await play(tester, c);
      unawaited(c.read(routerProvider).push('/ambient'));
      await pumpFor(tester);
      expect(find.text('Pick a look'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Not now'));
      await pumpFor(tester);
      for (final d in AmbientDesign.values) {
        c.read(ambientPrefsProvider.notifier).set(c.read(ambientPrefsProvider).copyWith(design: d));
        await pumpFor(tester);
        expect(tester.takeException(), isNull, reason: d.name);
      }
      // Paused: the turntable's arm swings away, nothing breaks.
      c.read(ambientPrefsProvider.notifier).set(c.read(ambientPrefsProvider).copyWith(design: AmbientDesign.disc));
      await c.read(playerProvider.notifier).toggle();
      await pumpFor(tester, const Duration(seconds: 2));
      expect(tester.takeException(), isNull);
      await tester.tapAt(Offset(size.width / 2, size.height / 2));
      await pumpFor(tester, const Duration(milliseconds: 300));
      await tester.tap(find.byTooltip('Leave'));
      await pumpFor(tester);
    });
  }

  test('ambient prefs: an unknown or missing design is the lyrics one', () {
    expect(AmbientPrefs.fromJson(null).design, AmbientDesign.lyrics);
    expect(AmbientPrefs.fromJson({'design': 'nope'}).design, AmbientDesign.lyrics);
    final p = AmbientPrefs.fromJson({'design': 'disc', 'dim': false});
    expect((p.design, p.dim, p.clock, p.introduced), (AmbientDesign.disc, false, true, false));
    expect(AmbientPrefs.fromJson(p.copyWith(introduced: true).toJson()).introduced, isTrue);
    expect(AmbientPrefs.fromJson(p.toJson()), p);
  });

  testWidgets('the settings panel stands alone', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final sp = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(sp),
          audioEngineProvider.overrideWithValue(FakeEngine()),
        ],
        child: MaterialApp(
          theme: MesicTheme.dark(),
          home: const Scaffold(body: SingleChildScrollView(child: QualitySettingsPanel())),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Wi-Fi'), findsOneWidget);
    expect(find.text('Mobile data'), findsOneWidget);
    expect(find.text('Downloads'), findsOneWidget);
    expect(find.text('IN USE'), findsOneWidget);
    final chip = find.ancestor(of: find.text('Low').first, matching: find.byType(AnimatedContainer)).first;
    expect(tester.getSize(chip).width, lessThan(120), reason: 'chips hug their label, not the full width');
    await tester.ensureVisible(find.text('Original').last);
    await tester.pump();
    await tester.tap(find.text('Original').last);
    await tester.pump();
    final container = ProviderScope.containerOf(tester.element(find.byType(QualitySettingsPanel)));
    expect(container.read(qualityPrefsProvider).download, TierChoice.original);
  });
}
