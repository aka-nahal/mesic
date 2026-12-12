// The painters draw at any size without throwing, and the view only ticks while there is
// something to show.
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/core/api/mesic_api.dart';
import 'package:mesic/core/auth/session.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/storage/cover_cache.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:mesic/core/theme/palette.dart';
import 'package:mesic/core/visualizer/signal.dart';
import 'package:mesic/core/visualizer/spectrum.dart';
import 'package:mesic/core/visualizer/spectrum_store.dart';
import 'package:mesic/core/visualizer/styles/bars_painter.dart';
import 'package:mesic/core/visualizer/styles/embers_painter.dart';
import 'package:mesic/core/visualizer/styles/halo_painter.dart';
import 'package:mesic/core/visualizer/styles/ribbons_painter.dart';
import 'package:mesic/core/visualizer/styles/styles.dart';
import 'package:mesic/core/visualizer/visualizer_providers.dart';
import 'package:mesic/core/visualizer/visualizer_settings.dart';
import 'package:mesic/core/visualizer/visualizer_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers.dart';

Future<ProviderContainer> _pump(WidgetTester tester, Widget Function() child, {bool powerSave = false}) async {
  tester.view.physicalSize = const Size(800, 600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final adapter = FakeAdapter({
    'GET tracks/1/stream-url': (r) => (200, {'url': '/api/v1/stream/1?sig=x', 'expires_at': 4102444800}),
    'GET tracks/1/spectrum': (r) => (200, spectrumBytes(frames: 2000)),
    'POST plays': (r) => (204, null),
  });
  CoverImage.debugFetch = (_) async => Uint8List(0);
  addTearDown(() => CoverImage.debugFetch = null);
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      sessionStoreProvider.overrideWithValue(MemorySessionStore()),
      initialSessionProvider.overrideWithValue(
        StoredSession(server: Uri.parse('http://music.test/'), tokens: TokenPair.fromJson(tokensJson())),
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
      if (powerSave) powerSaveProvider.overrideWithBuild((_, _) => true),
    ],
    retry: (_, _) => null,
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Scaffold(body: Builder(builder: (_) => child())),
      ),
    ),
  );
  return container;
}

Future<void> _pumpFor(WidgetTester tester, Duration d) async {
  for (var t = Duration.zero; t < d; t += const Duration(milliseconds: 50)) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  test('embers rise from the top of the controls, never through them', () {
    final engine = VisualizerEngine();
    engine.setTrack(1, data: SpectrumData.parse(spectrumBytes(frames: 400)), blend: Duration.zero);
    final painter = createVisualizerPainter(
      VisualizerStyle.embers,
      engine: engine,
      colors: ValueNotifier(VisualColors.brand),
      focus: const Rect.fromLTWH(55, 80, 280, 280),
      bounds: const Rect.fromLTRB(0, 56, 390, 660),
    );
    for (var i = 0; i < 120; i++) {
      engine.tick(1 / 30, position: i / 30, playing: true);
      final rec = ui.PictureRecorder();
      painter.paint(Canvas(rec), const Size(390, 844));
      rec.endRecording().dispose();
    }
    final ys = (painter as EmbersPainter).debugYs;
    expect(ys, isNotEmpty);
    expect(ys.every((y) => y <= 660), isTrue, reason: 'below the dock top: none');
    engine.dispose();
  });

  test('every style paints at phone, desktop and 4K sizes', () {
    final engine = VisualizerEngine();
    engine.setTrack(1, data: SpectrumData.parse(spectrumBytes(frames: 400)), blend: Duration.zero);
    for (var i = 0; i < 30; i++) {
      engine.tick(1 / 60, position: i / 60, playing: true);
    }
    final colors = ValueNotifier(VisualColors.brand);
    for (final size in const [Size(390, 844), Size(1920, 1080), Size(3840, 2160)]) {
      for (final style in VisualizerStyle.values) {
        for (final accent in [false, true]) {
          final painter = createVisualizerPainter(
            style,
            engine: engine,
            colors: colors,
            accent: accent,
            focus: Rect.fromCenter(center: size.center(Offset.zero), width: 300, height: 300),
          );
          for (var frame = 0; frame < 2; frame++) {
            final rec = ui.PictureRecorder();
            painter.paint(Canvas(rec), size);
            rec.endRecording().dispose();
          }
        }
      }
    }
    engine.dispose();
  });

  testWidgets('ticks while playing, and stops once a pause has decayed', (tester) async {
    final engine = VisualizerEngine();
    addTearDown(engine.dispose);
    final c = await _pump(tester, () => VisualizerView(style: VisualizerStyle.bars, engine: engine));
    unawaited(c.read(playerProvider.notifier).playTracks([track(1)]));
    await _pumpFor(tester, const Duration(seconds: 1));
    final t0 = engine.time;
    await _pumpFor(tester, const Duration(milliseconds: 500));
    expect(engine.time, greaterThan(t0), reason: 'the ticker runs while playing');
    expect(engine.idle, isFalse);
    expect(engine.missing, isFalse, reason: 'the spectrum loaded');

    unawaited(c.read(playerProvider.notifier).pause());
    await _pumpFor(tester, const Duration(seconds: 2));
    expect(engine.idle, isTrue);
    final t1 = engine.time;
    await _pumpFor(tester, const Duration(milliseconds: 500));
    expect(engine.time, t1, reason: 'paused and settled: no more frames');
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('no frames under TickerMode(false)', (tester) async {
    final engine = VisualizerEngine();
    addTearDown(engine.dispose);
    final c = await _pump(
      tester,
      () => TickerMode(
        enabled: false,
        child: VisualizerView(style: VisualizerStyle.halo, engine: engine),
      ),
    );
    unawaited(c.read(playerProvider.notifier).playTracks([track(1)]));
    await _pumpFor(tester, const Duration(seconds: 1));
    final t0 = engine.time;
    await _pumpFor(tester, const Duration(milliseconds: 500));
    expect(engine.time, t0);
    unawaited(c.read(playerProvider.notifier).pause());
    await _pumpFor(tester, const Duration(milliseconds: 300));
  });

  testWidgets('visuals off: nothing ticks', (tester) async {
    final engine = VisualizerEngine();
    addTearDown(engine.dispose);
    final c = await _pump(tester, () => VisualizerView(style: VisualizerStyle.embers, engine: engine));
    c.read(visualizerSettingsProvider.notifier).setOn(false);
    unawaited(c.read(playerProvider.notifier).playTracks([track(1)]));
    await _pumpFor(tester, const Duration(seconds: 1));
    final t0 = engine.time;
    await _pumpFor(tester, const Duration(milliseconds: 500));
    expect(engine.time, t0);
    unawaited(c.read(playerProvider.notifier).pause());
    await _pumpFor(tester, const Duration(milliseconds: 300));
  });

  testWidgets('reduced motion paints still frames instead of animating', (tester) async {
    final engine = VisualizerEngine();
    addTearDown(engine.dispose);
    final c = await _pump(
      tester,
      () => MediaQuery(
        data: const MediaQueryData(disableAnimations: true, size: Size(800, 600)),
        child: VisualizerView(style: VisualizerStyle.ribbons, engine: engine),
      ),
    );
    unawaited(c.read(playerProvider.notifier).playTracks([track(1)]));
    await _pumpFor(tester, const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
    expect(find.byType(CustomPaint), findsWidgets);
    final t0 = engine.time;
    await _pumpFor(tester, const Duration(milliseconds: 500));
    expect(engine.time, t0, reason: 'no ticker under reduced motion');
    unawaited(c.read(playerProvider.notifier).pause());
    await _pumpFor(tester, const Duration(milliseconds: 300));
  });

  /// An engine with every band loud (the worst case for reach).
  VisualizerEngine loud() {
    final engine = VisualizerEngine.preview();
    engine.bands.fillRange(0, engine.bands.length, 1);
    engine.glow = 1;
    return engine;
  }

  void paintOnce(VisualizerPainter p, Size size) {
    final rec = ui.PictureRecorder();
    p.paint(Canvas(rec), size);
    rec.endRecording().dispose();
  }

  test('bars never stand behind the cover: they split around it', () {
    const size = Size(1920, 1080);
    final engine = loud();
    final colors = ValueNotifier(VisualColors.brand);
    for (final focus in [
      const Rect.fromLTWH(660, 150, 600, 600), // centred
      const Rect.fromLTWH(160, 150, 600, 600), // left, beside a side panel
    ]) {
      final p = createVisualizerPainter(
        VisualizerStyle.bars,
        engine: engine,
        colors: colors,
        focus: focus,
        avoid: Rect.fromLTWH(focus.left, focus.bottom + 24, focus.width, 160),
      ) as BarsPainter;
      paintOnce(p, size);
      final lefts = p.debugBarLefts;
      final bw = (lefts[1] - lefts[0]) * 0.78;
      for (final x in lefts) {
        expect(x + bw <= focus.left || x >= focus.right, isTrue, reason: 'bar at $x is behind $focus');
      }
      expect(lefts, orderedEquals([...lefts]..sort()), reason: 'lows left, highs right');
      p.dispose();
    }
    engine.dispose();
  });

  test('bars in lyrics focus stay low, under the top bar', () {
    const size = Size(1280, 720);
    final engine = loud();
    final p = createVisualizerPainter(
      VisualizerStyle.bars,
      engine: engine,
      colors: ValueNotifier(VisualColors.brand),
      focus: const Rect.fromLTWH(40, 72, 120, 120),
      avoid: const Rect.fromLTWH(40, 208, 200, 120),
      bounds: const Rect.fromLTWH(0, 56, 1280, 664),
      intensity: 0.55,
    ) as BarsPainter;
    paintOnce(p, size);
    final (baseline, top) = p.debugSpan;
    expect(baseline, closeTo(720 * BarsPainter.baselineAt, 0.1));
    expect(top, greaterThan(56));
    p.dispose();
    engine.dispose();
  });

  test('the Halo ring stays below the top bar, even when loud', () {
    const size = Size(1280, 720);
    final engine = loud();
    final p = createVisualizerPainter(
      VisualizerStyle.halo,
      engine: engine,
      colors: ValueNotifier(VisualColors.brand),
      focus: const Rect.fromLTWH(160, 98, 342, 342),
      avoid: const Rect.fromLTWH(160, 464, 480, 110),
      bounds: const Rect.fromLTWH(0, 56, 1280, 664),
    ) as HaloPainter;
    paintOnce(p, size);
    expect(p.debugHighestTip, greaterThanOrEqualTo(56));
    p.dispose();
    engine.dispose();
  });

  testWidgets('after a pause the bar caps land on the floor before the frames stop', (tester) async {
    final engine = VisualizerEngine();
    addTearDown(engine.dispose);
    final c = await _pump(
      tester,
      () => VisualizerView(style: VisualizerStyle.bars, engine: engine, focus: const Rect.fromLTWH(300, 200, 200, 200)),
    );
    BarsPainter painter() =>
        tester
                .widget<CustomPaint>(
                  find.descendant(of: find.byType(VisualizerView), matching: find.byType(CustomPaint)),
                )
                .painter!
            as BarsPainter;
    unawaited(c.read(playerProvider.notifier).playTracks([track(1)]));
    await _pumpFor(tester, const Duration(seconds: 1));
    expect(painter().debugPeaks.reduce(math.max), greaterThan(0.05), reason: 'caps are up while playing');
    unawaited(c.read(playerProvider.notifier).pause());
    await _pumpFor(tester, const Duration(seconds: 4));
    expect(painter().debugPeaks.reduce(math.max), lessThan(0.01), reason: 'no cap left in mid-air');
    expect(painter().settled, isTrue);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  test('bars and ribbons dim behind text and stay bright beside it', () {
    const size = Size(1920, 1080);
    final engine = loud();
    final colors = ValueNotifier(VisualColors.brand);
    const art = Rect.fromLTWH(96, 200, 520, 520);
    const lyrics = Rect.fromLTWH(760, 120, 1060, 780);
    final bars = createVisualizerPainter(
      VisualizerStyle.bars,
      engine: engine,
      colors: colors,
      focus: art,
      avoid: const Rect.fromLTWH(96, 744, 520, 120),
      bounds: const Rect.fromLTWH(0, 64, 1920, 880),
      text: const [lyrics],
    ) as BarsPainter;
    paintOnce(bars, size);
    final lefts = bars.debugBarLefts;
    final fades = bars.debugFades;
    final bw = (lefts[1] - lefts[0]) * 0.78;
    for (var i = 0; i < lefts.length; i++) {
      if (lefts[i] >= lyrics.left && lefts[i] + bw <= lyrics.right) {
        expect(fades[i], closeTo(VisualizerPainter.textDim, 0.01), reason: 'bar at ${lefts[i]} under the lyrics');
      }
      if (lefts[i] + bw <= lyrics.left - VisualizerPainter.textFeather) {
        expect(fades[i], 1, reason: 'bar at ${lefts[i]} is clear of the lyrics');
      }
    }
    expect(fades.where((f) => f == 1), isNotEmpty);
    bars.dispose();

    // A phone: the cover spans the width, so the ribbons run in the strip under the title.
    const phone = Size(400, 860);
    final ribbons = createVisualizerPainter(
      VisualizerStyle.ribbons,
      engine: engine,
      colors: colors,
      focus: const Rect.fromLTWH(24, 108, 352, 352),
      avoid: const Rect.fromLTWH(24, 480, 352, 70),
      bounds: const Rect.fromLTWH(0, 56, 400, 624),
      text: const [Rect.fromLTWH(24, 480, 352, 70)],
    ) as RibbonsPainter;
    paintOnce(ribbons, phone);
    final (top, bottom) = ribbons.debugLane!;
    expect(top, greaterThanOrEqualTo(550), reason: 'below the title');
    expect(bottom, lessThanOrEqualTo(680), reason: 'above the controls');
    ribbons.dispose();
    engine.dispose();
  });

  test('phone portrait: the bars stand in the free strip under the title, not behind the cover', () {
    const size = Size(400, 860);
    final engine = loud();
    const art = Rect.fromLTWH(24, 108, 352, 352);
    final p = createVisualizerPainter(
      VisualizerStyle.bars,
      engine: engine,
      colors: ValueNotifier(VisualColors.brand),
      focus: art,
      avoid: const Rect.fromLTWH(24, 480, 352, 70),
      bounds: const Rect.fromLTWH(0, 56, 400, 624),
      text: const [Rect.fromLTWH(24, 480, 352, 70)],
    ) as BarsPainter;
    paintOnce(p, size);
    final (baseline, top) = p.debugSpan;
    expect(top, greaterThanOrEqualTo(550));
    expect(baseline, lessThanOrEqualTo(680));
    expect(baseline - top, greaterThan(56), reason: 'tall enough to read');
    expect(p.debugFades.every((f) => f == 1), isTrue, reason: 'nothing to dim in the strip');
    p.dispose();
    engine.dispose();
  });

  testWidgets('a new layout moves the painter instead of replacing it', (tester) async {
    final engine = VisualizerEngine();
    addTearDown(engine.dispose);
    var focus = const Rect.fromLTWH(100, 100, 200, 200);
    late StateSetter set;
    await _pump(
      tester,
      () => StatefulBuilder(
        builder: (context, s) {
          set = s;
          return VisualizerView(style: VisualizerStyle.bars, engine: engine, focus: focus);
        },
      ),
    );
    CustomPainter? painter() => tester
        .widget<CustomPaint>(find.descendant(of: find.byType(VisualizerView), matching: find.byType(CustomPaint)))
        .painter;
    final before = painter();
    set(() => focus = const Rect.fromLTWH(40, 40, 120, 120));
    await tester.pump();
    expect(identical(painter(), before), isTrue);
    expect((painter()! as VisualizerPainter).focus, focus);
    await _pumpFor(tester, const Duration(seconds: 1));
  });

  testWidgets('battery saver: about 30 frames a second, none scheduled in between', (tester) async {
    final engine = VisualizerEngine();
    addTearDown(engine.dispose);
    final c = await _pump(tester, () => VisualizerView(style: VisualizerStyle.bars, engine: engine), powerSave: true);
    unawaited(c.read(playerProvider.notifier).playTracks([track(1)]));
    await _pumpFor(tester, const Duration(seconds: 1));
    var ticks = 0;
    void count() => ticks++;
    engine.addListener(count);
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 1000 ~/ 60));
    }
    engine.removeListener(count);
    expect(ticks, inInclusiveRange(20, 34), reason: '$ticks frames in one second');
    unawaited(c.read(playerProvider.notifier).pause());
    await _pumpFor(tester, const Duration(seconds: 2));
  });
}
