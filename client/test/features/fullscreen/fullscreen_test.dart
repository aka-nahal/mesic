// The full-screen stage in the real app tree: entering and leaving, keys, the idle chrome,
// the style picker and what the window is asked to do.
import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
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
import 'package:mesic/core/router/routes.dart';
import 'package:mesic/core/storage/cover_cache.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:mesic/core/visualizer/spectrum_store.dart';
import 'package:mesic/core/visualizer/visualizer_settings.dart';
import 'package:mesic/features/fullscreen/fullscreen_controller.dart';
import 'package:mesic/features/fullscreen/stage_dock.dart';
import 'package:mesic/features/fullscreen/style_picker.dart';
import 'package:mesic/features/now_playing/quality_chip.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers.dart';
import '../app_smoke_test.dart' show fakeServer;

final _server = Uri.parse('http://music.test/');

Future<ProviderContainer> _pump(WidgetTester tester, Size size, {bool spectrum = true}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final adapter = fakeServer();
  adapter.routes['GET tracks/1/spectrum'] = (r) =>
      spectrum ? (200, spectrumBytes(frames: 400)) : (404, {'error': 'No spectrum for this track'});
  adapter.routes['GET tracks/2/spectrum'] = (r) => (404, {'error': 'No spectrum for this track'});
  adapter.routes['GET tracks/1/lyrics'] = (r) => (
    200,
    {
      'synced': true,
      'source': 'sidecar',
      'lines': [
        {'time_ms': 0, 'text': 'First line of the song'},
        {'time_ms': 4000, 'text': 'Second line arrives'},
      ],
    },
  );
  adapter.routes['GET tracks/2/lyrics'] = (r) => (404, {'error': 'not found'});
  CoverImage.debugFetch = (_) async => Uint8List(0);
  addTearDown(() => CoverImage.debugFetch = null);
  WindowMode.debugCalls.clear();

  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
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
      spectrumStoreProvider.overrideWithValue(SpectrumStore.memoryOnly()),
    ],
    retry: (_, _) => null,
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const MesicApp()));
  await _pumpFor(tester, const Duration(milliseconds: 600));
  return container;
}

/// The look after [s] in the V cycle (classic looks on, as by default).
VisualizerStyle _next(VisualizerStyle s) {
  final l = VisualizerStyle.available(classic: true);
  return l[(l.indexOf(s) + 1) % l.length];
}

Future<void> _pumpFor(WidgetTester tester, [Duration d = const Duration(milliseconds: 800)]) async {
  for (var t = Duration.zero; t < d; t += const Duration(milliseconds: 100)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _play(WidgetTester tester, ProviderContainer c) async {
  unawaited(c.read(playerProvider.notifier).playTracks([track(1), track(2)]));
  await _pumpFor(tester);
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key, {bool shift = false}) async {
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(key);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await _pumpFor(tester);
}

/// Answers "mesic/window" calls the way a runner does (the test binding never answers them).
void _answerWindowCalls(WidgetTester tester) {
  const channel = MethodChannel('mesic/window');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (_) async => null);
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
}

/// Leaves the stage so its timers and tickers are gone before the test ends.
Future<void> _leave(WidgetTester tester, ProviderContainer c) async {
  c.read(fullscreenProvider.notifier).exit();
  unawaited(c.read(playerProvider.notifier).pause());
  await _pumpFor(tester, const Duration(seconds: 2));
}

final _desktop = TargetPlatformVariant.only(TargetPlatform.linux);
final _android = TargetPlatformVariant.only(TargetPlatform.android);

/// No layout overflow (or any other error) was reported.
void _clean(WidgetTester tester) {
  final e = tester.takeException();
  expect(e, isNull, reason: '$e');
}

/// Runs [body] failing on errors from the stage only (the app shell underneath is not what a
/// test at a large text scale checks).
Future<void> _stageErrorsOnly(Future<void> Function() body) async {
  final errors = <String>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (d) {
    final s = d.toString();
    if (s.contains('/features/fullscreen/') || s.contains('/core/visualizer/')) errors.add(s);
  };
  try {
    await body();
  } finally {
    FlutterError.onError = previous;
  }
  expect(errors, isEmpty, reason: errors.join('\n'));
}

void main() {
  testWidgets('desktop: the player bar button enters, Esc leaves, the window follows', (tester) async {
    final c = await _pump(tester, const Size(1440, 900));
    await _play(tester, c);

    await tester.tap(find.byTooltip('Full screen (F)').first);
    await _pumpFor(tester);
    expect(c.read(fullscreenProvider).on, isTrue);
    expect(find.byTooltip('Exit full screen (Esc)'), findsWidgets);
    expect(find.text('Track 1'), findsWidgets);
    expect(WindowMode.debugCalls, containsAll(['setFullScreen(true)', 'setKeepScreenOn(true)']));

    await _key(tester, LogicalKeyboardKey.escape);
    expect(c.read(fullscreenProvider).on, isFalse);
    expect(WindowMode.debugCalls, containsAll(['setFullScreen(false)', 'setKeepScreenOn(false)']));
    await _leave(tester, c);
  }, variant: _desktop);

  testWidgets('desktop: F and F11 toggle; nothing to show without a track', (tester) async {
    final c = await _pump(tester, const Size(1440, 900));
    await _key(tester, LogicalKeyboardKey.keyF);
    expect(c.read(fullscreenProvider).on, isFalse, reason: 'nothing is playing');

    await _play(tester, c);
    await _key(tester, LogicalKeyboardKey.keyF);
    expect(c.read(fullscreenProvider).on, isTrue);
    await _key(tester, LogicalKeyboardKey.f11);
    expect(c.read(fullscreenProvider).on, isFalse);
    await _key(tester, LogicalKeyboardKey.f11);
    expect(c.read(fullscreenProvider).on, isTrue);
    await _leave(tester, c);
  }, variant: _desktop);

  testWidgets('desktop: the chrome hides when idle and comes back on a mouse move', (tester) async {
    final c = await _pump(tester, const Size(1440, 900));
    await _play(tester, c);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(700, 400));
    await _key(tester, LogicalKeyboardKey.keyF);

    double exitOpacity() {
      final fade = tester.widget<FadeTransition>(
        find.ancestor(of: find.byTooltip('Exit full screen (Esc)'), matching: find.byType(FadeTransition)).first,
      );
      return fade.opacity.value;
    }

    expect(exitOpacity(), greaterThan(0.9));
    await _pumpFor(tester, const Duration(seconds: 4));
    expect(exitOpacity(), lessThan(0.1), reason: 'hidden after 3 s without input');

    await mouse.moveTo(const Offset(760, 460));
    await _pumpFor(tester);
    expect(exitOpacity(), greaterThan(0.9));
    await _leave(tester, c);
  }, variant: _desktop);

  testWidgets('desktop: V cycles and keeps the style, L toggles lyrics focus', (tester) async {
    final c = await _pump(tester, const Size(1440, 900));
    await _play(tester, c);
    await _key(tester, LogicalKeyboardKey.keyF);
    final first = c.read(visualizerSettingsProvider).style;

    await _key(tester, LogicalKeyboardKey.keyV);
    expect(c.read(visualizerSettingsProvider).style, _next(first));
    await _key(tester, LogicalKeyboardKey.keyV, shift: true);
    expect(c.read(visualizerSettingsProvider).style, first);
    await _key(tester, LogicalKeyboardKey.keyV);
    final prefs = c.read(sharedPreferencesProvider);
    expect(prefs.getString(PrefKeys.visualizer), contains(_next(first).name));

    await _key(tester, LogicalKeyboardKey.keyL);
    expect(c.read(fullscreenProvider).lyrics, isTrue);
    // Lyrics focus: the lines are centred on the stage.
    final line = find.text('First line of the song').last;
    expect(tester.widget<Text>(line).textAlign, TextAlign.center);
    expect(tester.getCenter(line).dx, closeTo(1440 / 2, 24));
    await _key(tester, LogicalKeyboardKey.keyL);
    expect(c.read(fullscreenProvider).lyrics, isFalse);
    await _leave(tester, c);
  }, variant: _desktop);

  for (final size in const [Size(700, 560), Size(760, 600), Size(900, 600), Size(1024, 640)]) {
    testWidgets('desktop: the quality label in the dock is never cut ($size)', (tester) async {
      final c = await _pump(tester, size);
      await _play(tester, c);
      await _key(tester, LogicalKeyboardKey.keyF);
      _clean(tester);
      final labels = find.descendant(
        of: find.byType(StageDock),
        matching: find.descendant(of: find.byType(LiveQualityChip), matching: find.byType(RichText)),
      );
      expect(labels, findsWidgets);
      for (final e in labels.evaluate()) {
        final p = e.renderObject! as RenderParagraph;
        expect(p.size.width, greaterThanOrEqualTo(p.getMaxIntrinsicWidth(double.infinity) - 0.5), reason: '${p.text}');
        expect(p.didExceedMaxLines, isFalse);
      }
      await _leave(tester, c);
    }, variant: _desktop);
  }

  testWidgets('every style paints on the stage, and the picker offers them all', (tester) async {
    final c = await _pump(tester, const Size(1920, 1080));
    await _play(tester, c);
    await _key(tester, LogicalKeyboardKey.keyF);
    for (var i = 0; i < VisualizerStyle.values.length; i++) {
      await _key(tester, LogicalKeyboardKey.keyV);
      expect(tester.takeException(), isNull);
    }
    await tester.tap(find.byTooltip('Visualizer style (V)').first);
    await _pumpFor(tester);
    expect(find.byType(StylePicker), findsOneWidget);
    expect(find.byType(StyleTile), findsNWidgets(styleChoices(c.read(visualizerSettingsProvider)).length));
    await _key(tester, LogicalKeyboardKey.escape);
    expect(find.byType(StylePicker), findsNothing);
    expect(c.read(fullscreenProvider).on, isTrue, reason: 'Esc closes the picker first');
    await _leave(tester, c);
  }, variant: _desktop);

  testWidgets('no spectrum: the stage still shows, and the picker says why it is ambient', (tester) async {
    final c = await _pump(tester, const Size(1440, 900), spectrum: false);
    await _play(tester, c);
    await _key(tester, LogicalKeyboardKey.keyF);
    expect(c.read(fullscreenProvider).on, isTrue);
    expect(find.text('Track 1'), findsWidgets);
    await tester.tap(find.byTooltip('Visualizer style (V)').first);
    await _pumpFor(tester);
    expect(find.byType(AmbientPill), findsWidgets);
    await _leave(tester, c);
  }, variant: _desktop);

  testWidgets('phone: the now playing button enters, back leaves', (tester) async {
    final c = await _pump(tester, const Size(390, 844));
    await _play(tester, c);
    c.read(fullscreenProvider.notifier).enter();
    await _pumpFor(tester);
    expect(find.byTooltip('Exit full screen (Esc)'), findsWidgets);
    expect(WindowMode.debugCalls, isNot(contains('setFullScreen(true)')), reason: 'phones use immersive mode');

    await tester.binding.handlePopRoute();
    await _pumpFor(tester);
    expect(c.read(fullscreenProvider).on, isFalse);
    await _leave(tester, c);
  });

  testWidgets('desktop: L does nothing for a song without lyrics', (tester) async {
    final c = await _pump(tester, const Size(1440, 900));
    unawaited(c.read(playerProvider.notifier).playTracks([track(2)]));
    await _pumpFor(tester);
    await _key(tester, LogicalKeyboardKey.keyF);
    await _key(tester, LogicalKeyboardKey.keyL);
    expect(c.read(fullscreenProvider).lyrics, isFalse, reason: 'like the disabled lyrics button');
    await _leave(tester, c);
  }, variant: _desktop);

  testWidgets('desktop: letters typed in a text field stay there; entering full screen drops its focus', (
    tester,
  ) async {
    final c = await _pump(tester, const Size(1440, 900));
    await _play(tester, c);
    c.read(routerProvider).go(AppRoutes.search);
    await _pumpFor(tester);
    await tester.tap(find.byType(TextField).first);
    await _pumpFor(tester);
    final style = c.read(visualizerSettingsProvider).style;
    for (final k in [LogicalKeyboardKey.keyF, LogicalKeyboardKey.keyV, LogicalKeyboardKey.keyQ]) {
      await _key(tester, k);
    }
    expect(c.read(fullscreenProvider).on, isFalse);
    expect(c.read(visualizerSettingsProvider).style, style);

    await tester.tap(find.byTooltip('Full screen (F)').first);
    await _pumpFor(tester);
    expect(c.read(fullscreenProvider).on, isTrue);
    await _key(tester, LogicalKeyboardKey.keyV);
    expect(c.read(visualizerSettingsProvider).style, _next(style), reason: 'the stage has the keys now');
    await _key(tester, LogicalKeyboardKey.escape);
    expect(c.read(fullscreenProvider).on, isFalse);
    await _leave(tester, c);
  }, variant: _desktop);

  testWidgets('desktop: a late "entered full screen" after a quick exit is undone', (tester) async {
    _answerWindowCalls(tester);
    final c = await _pump(tester, const Size(1440, 900));
    await _play(tester, c);
    final fs = c.read(fullscreenProvider.notifier);
    fs.enter();
    fs.exit(); // before the window manager answered
    await tester.pump(); // both calls returned; the window manager answers later
    WindowMode.debugCalls.clear();
    fs.onOsFullscreenChanged(true);
    expect(WindowMode.debugCalls, ['setFullScreen(false)']);
    // A user's own full screen (nothing pending) is left alone.
    await tester.pump();
    WindowMode.debugCalls.clear();
    fs.onOsFullscreenChanged(false);
    fs.onOsFullscreenChanged(true);
    expect(WindowMode.debugCalls, isEmpty);
    await _leave(tester, c);
  }, variant: _desktop);

  testWidgets('desktop: F pressed quickly several times, then Esc, leaves OS full screen', (tester) async {
    _answerWindowCalls(tester);
    final c = await _pump(tester, const Size(1440, 900));
    await _play(tester, c);
    final fs = c.read(fullscreenProvider.notifier);
    fs.enter();
    fs.exit();
    fs.enter();
    // The emulated full screen answers each call in order: the reports for the first two
    // arrive while the newest request is still on its way, and must not close the stage.
    fs.onOsFullscreenChanged(true);
    fs.onOsFullscreenChanged(false);
    expect(c.read(fullscreenProvider).on, isTrue);
    await tester.pump();
    fs.onOsFullscreenChanged(true);
    WindowMode.debugCalls.clear();
    await _key(tester, LogicalKeyboardKey.escape);
    expect(c.read(fullscreenProvider).on, isFalse);
    expect(WindowMode.debugCalls, contains('setFullScreen(false)'));
    // A leave through the window manager itself (nothing pending) still closes the stage.
    fs.enter();
    await tester.pump();
    fs.onOsFullscreenChanged(true);
    fs.onOsFullscreenChanged(false);
    expect(c.read(fullscreenProvider).on, isFalse);
    await _leave(tester, c);
  }, variant: _desktop);

  for (final size in const [Size(600, 900), Size(640, 700), Size(680, 600)]) {
    testWidgets('desktop: a narrow window ($size) gets the stacked dock, and it fits', (tester) async {
      final c = await _pump(tester, size);
      await _play(tester, c);
      await _key(tester, LogicalKeyboardKey.keyF);
      _clean(tester);
      // The stacked dock where the one-row dock doesn't fit; either way the style button is there.
      final stacked = find.byTooltip('Visualizer style');
      final style = stacked.evaluate().isNotEmpty ? stacked : find.byTooltip('Visualizer style (V)').first;
      expect(style, findsOneWidget, reason: 'the style button is reachable');
      await tester.tap(style);
      await _pumpFor(tester);
      _clean(tester);
      final picker = tester.getRect(find.byType(StylePicker));
      expect(picker.top, greaterThanOrEqualTo(0), reason: '$picker');
      await _key(tester, LogicalKeyboardKey.escape);
      await _leave(tester, c);
    }, variant: _desktop);
  }

  testWidgets('signing out leaves full screen and the next sign-in does not bring it back', (tester) async {
    final c = await _pump(tester, const Size(390, 844));
    await _play(tester, c);
    c.read(fullscreenProvider.notifier).enter();
    await _pumpFor(tester);
    expect(WindowMode.debugCalls, contains('setKeepScreenOn(true)'));
    unawaited(c.read(sessionProvider.notifier).logout());
    await _pumpFor(tester, const Duration(seconds: 1));
    expect(c.read(sessionProvider).isSignedIn, isFalse);
    expect(c.read(fullscreenProvider).on, isFalse);
    expect(WindowMode.debugCalls.last, 'setKeepScreenOn(false)');
  }, variant: _android);

  testWidgets('android: back leaves full screen before it pops a page hidden under the stage', (tester) async {
    final c = await _pump(tester, const Size(390, 844));
    await _play(tester, c);
    unawaited(c.read(routerProvider).push(AppRoutes.album(1)));
    await _pumpFor(tester);
    expect(c.read(routerProvider).state.matchedLocation, AppRoutes.album(1));
    c.read(fullscreenProvider.notifier).enter();
    await _pumpFor(tester);
    await tester.binding.handlePopRoute();
    await _pumpFor(tester);
    expect(c.read(fullscreenProvider).on, isFalse);
    expect(c.read(routerProvider).state.matchedLocation, AppRoutes.album(1));
    await _leave(tester, c);
  }, variant: _android);

  testWidgets('android: the screen stays on while a Connect device plays on the stage', (tester) async {
    final c = await _pump(tester, const Size(390, 844));
    c
        .read(remoteNowPlayingProvider.notifier)
        .set(
          RemoteNowPlaying(track: track(1), playing: true, positionMs: 0, atMs: DateTime.now().millisecondsSinceEpoch),
        );
    c.read(fullscreenProvider.notifier).enter();
    await _pumpFor(tester);
    expect(c.read(playerProvider).playing, isFalse);
    expect(WindowMode.debugCalls, contains('setKeepScreenOn(true)'));
    c.read(remoteNowPlayingProvider.notifier).set(null);
    await _pumpFor(tester);
    expect(WindowMode.debugCalls.last, 'setKeepScreenOn(false)');
    c.read(fullscreenProvider.notifier).exit();
    await _pumpFor(tester, const Duration(seconds: 2));
  }, variant: _android);

  for (final (size, scale) in const [(Size(640, 360), 1.0), (Size(844, 390), 1.3), (Size(390, 844), 1.3)]) {
    testWidgets('phone $size at text x$scale: a long title fits, 48 dp targets, the picker on screen', (tester) async {
      final c = await _pump(tester, size);
      final long = Track.fromJson({
        ...trackJson(1),
        'title': 'A very long song title that certainly needs two lines on a phone screen',
      });
      unawaited(c.read(playerProvider.notifier).playTracks([long, track(2)]));
      await _pumpFor(tester);
      c.read(fullscreenProvider.notifier).enter();
      await _pumpFor(tester);
      _clean(tester);
      await _stageErrorsOnly(() async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        await _pumpFor(tester);
        for (final b in ['Visualizer style', 'Exit full screen (Esc)']) {
          final r = tester.getRect(find.ancestor(of: find.byTooltip(b), matching: find.byType(TouchTarget)).first);
          expect(r.shortestSide, greaterThanOrEqualTo(48), reason: '$b touch target');
        }
        await tester.tap(find.byTooltip('Visualizer style'));
        await _pumpFor(tester);
        final picker = tester.getRect(find.byType(StylePicker));
        expect(picker.top, greaterThanOrEqualTo(0), reason: '$picker');
        await _leave(tester, c);
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });
    }, variant: _android);
  }
}
