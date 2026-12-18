// Desktop lyrics: the settings and messages, the overlay window's content, the app-side
// controller against a fake runner, the tray entry and the look editor.
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/core/lyrics/lyrics_prefs.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/platform/lyrics_overlay.dart';
import 'package:mesic/core/platform/tray.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/theme/app_theme.dart';
import 'package:mesic/features/lyrics_overlay/overlay_app.dart';
import 'package:mesic/features/settings/sections/desktop_lyrics_group.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers.dart';

void main() {
  group('settings and messages', () {
    test('the look survives a round trip; odd values are clamped, unknown ones fall back', () {
      const s = OverlayStyle(
        fontSize: 40,
        lines: 1,
        align: OverlayAlign.left,
        tint: OverlayTint.custom,
        customColor: 0xFFA7D8FF,
        backdrop: OverlayBackdrop.card,
        opacity: 0.6,
        fill: false,
        glow: false,
        bold: false,
        fallback: OverlayFallback.title,
        hideWhenPaused: false,
      );
      expect(OverlayStyle.fromJson(s.toJson()), s);
      expect(OverlayStyle.fromJson(null), const OverlayStyle());
      final odd = OverlayStyle.fromJson({'font_size': 500, 'lines': 7, 'opacity': 0, 'align': 'diagonal'});
      expect(odd.fontSize, OverlayStyle.maxFont);
      expect(odd.lines, 2);
      expect(odd.opacity, 0.2);
      expect(odd.align, OverlayAlign.center);
      expect(s.copyWith(fontSize: () => null).fontSize, isNull, reason: 'back to fitting the height');
    });

    test('the place and the on/off state survive a round trip', () {
      const p = LyricsOverlayPrefs(enabled: true, snapped: true, bounds: OverlayBounds(10, 20, 640, 120));
      expect(LyricsOverlayPrefs.fromJson(p.toJson().cast()), p);
      expect(LyricsOverlayPrefs.fromJson(null), const LyricsOverlayPrefs());
      expect(OverlayBounds.fromAny({'x': 1, 'y': 2, 'w': 3, 'h': 4}), const OverlayBounds(1, 2, 3, 4));
      expect(OverlayBounds.fromAny([1, 2, 3]), isNull);
    });

    test('the default place is a wide strip near the bottom of the usable screen', () {
      final b = OverlayBounds.defaultFor(const OverlayBounds(0, 0, 1920, 1040));
      expect(b.width, closeTo(1056, 0.01));
      expect(b.x + b.width / 2, closeTo(960, 0.01), reason: 'centred');
      expect(b.y + b.height, lessThan(1040));
      expect(b.y, greaterThan(1040 * 0.75));
      final small = OverlayBounds.defaultFor(const OverlayBounds(0, 0, 300, 500));
      expect(small.width, OverlayBounds.minWidth);
    });

    test('lines and word timings travel intact', () {
      final lines = [
        LyricLine.parse(1000, '<00:01.00>Hello <00:01.50>there'),
        const LyricLine(timeMs: 3000, text: ''),
        const LyricLine(text: 'unsynced'),
      ];
      final back = decodeLyricLines(encodeLyricLines(lines));
      expect([for (final l in back) (l.timeMs, l.text)], [for (final l in lines) (l.timeMs, l.text)]);
      expect([for (final w in back.first.words) (w.timeMs, w.text)], [(1000, 'Hello '), (1500, 'there')]);
      expect(decodeLyricLines('nonsense'), isEmpty);
    });

    test('dynamic lyrics are on unless turned off', () {
      expect(LyricsPrefs.fromJson(null).motion, isTrue);
      expect(LyricsPrefs.fromJson(const LyricsPrefs(motion: false).toJson()).motion, isFalse);
    });
  });

  group('the overlay window', () {
    Future<(GlobalKey<LyricsOverlayState>, List<Map<String, Object?>>)> pumpOverlay(WidgetTester tester) async {
      tester.view.physicalSize = const Size(900, 124);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final key = GlobalKey<LyricsOverlayState>();
      final sent = <Map<String, Object?>>[];
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: LyricsOverlay(key: key, channel: false, onSend: sent.add),
        ),
      );
      return (key, sent);
    }

    final song = {
      'type': 'track',
      'id': 7,
      'title': 'Loser',
      'artist': 'Beck',
      'synced': true,
      'lines': encodeLyricLines(const [
        LyricLine(timeMs: 1000, text: 'In the time of chimpanzees'),
        LyricLine(timeMs: 4000, text: 'I was a monkey'),
        LyricLine(timeMs: 7000, text: 'Butane in my veins'),
      ]),
    };

    double opacity(WidgetTester tester) => tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity).first).opacity;

    testWidgets('placing: the frame, Snap, and a preview of the lyrics', (tester) async {
      final (key, sent) = await pumpOverlay(tester);
      expect(sent.first, {'type': 'ready'});
      expect(find.text('Snap here'), findsOneWidget);
      expect(find.text('Your lyrics show up here'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.close_rounded));
      expect(sent.last, {'type': 'close'});
      key.currentState!.receive({'type': 'style', 'style': const OverlayStyle().toJson(), 'editing': false});
      await tester.pump();
      expect(find.text('Snap here'), findsNothing);
    });

    testWidgets('snapped: the line being sung pops up with the next one, then fades when paused', (tester) async {
      final (key, _) = await pumpOverlay(tester);
      final s = key.currentState!;
      s.receive({'type': 'style', 'style': const OverlayStyle().toJson(), 'editing': false, 'accent': 0xFF3366FF});
      s.receive(song);
      s.receive({'type': 'clock', 'pos': 1200, 'playing': true, 'dur': 200000});
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('In the time of chimpanzees'), findsWidgets);
      expect(find.text('I was a monkey'), findsOneWidget, reason: 'the next line, under it');
      expect(opacity(tester), 1);

      s.receive({'type': 'clock', 'pos': 4100, 'playing': true, 'dur': 200000});
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('In the time of chimpanzees'), findsNothing);
      expect(find.text('I was a monkey'), findsWidgets);
      expect(find.text('Butane in my veins'), findsOneWidget);

      s.receive({'type': 'clock', 'pos': 4500, 'playing': false, 'dur': 200000});
      await tester.pump(const Duration(seconds: 1));
      expect(opacity(tester), 1, reason: 'a short pause keeps the words up');
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 500));
      expect(opacity(tester), 0);
    });

    testWidgets('no synced lyrics: empty, or the song title when asked for', (tester) async {
      final (key, _) = await pumpOverlay(tester);
      final s = key.currentState!;
      s.receive({'type': 'style', 'style': const OverlayStyle().toJson(), 'editing': false});
      s.receive({'type': 'track', 'id': 8, 'title': 'Instrumental', 'artist': 'Band', 'synced': false, 'lines': null});
      s.receive({'type': 'clock', 'pos': 0, 'playing': true, 'dur': 1000});
      await tester.pump(const Duration(milliseconds: 500));
      expect(opacity(tester), 0);

      s.receive({
        'type': 'style',
        'style': const OverlayStyle(fallback: OverlayFallback.title).toJson(),
        'editing': false,
      });
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Instrumental · Band'), findsOneWidget);
      expect(opacity(tester), 1);
    });
  });

  group('the app side', () {
    testWidgets('opens at the default place, talks once the overlay is ready, snaps, turns off', (tester) async {
      debugLyricsOverlaySupported = true;
      addTearDown(() => debugLyricsOverlaySupported = null);
      final calls = <MethodCall>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(OverlayChannel.channel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'workArea' => {'x': 0.0, 'y': 0.0, 'w': 1920.0, 'h': 1040.0},
          _ => null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(OverlayChannel.channel, null));
      Future<void> fromRunner(String method, Object? args) => messenger.handlePlatformMessage(
        OverlayChannel.channel.name,
        const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
        (_) {},
      );

      SharedPreferences.setMockInitialValues({});
      final sp = await SharedPreferences.getInstance();
      final c = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(sp),
          audioEngineProvider.overrideWithValue(FakeEngine()),
        ],
      );
      addTearDown(c.dispose);
      expect(c.read(lyricsOverlayProvider).enabled, isFalse);

      await c.read(lyricsOverlayProvider.notifier).setEnabled(true);
      final open = calls.singleWhere((x) => x.method == 'open');
      final args = (open.arguments as Map).cast<String, Object?>();
      expect(args['clickThrough'], isFalse, reason: 'not placed yet: the frame takes the mouse');
      expect(args['w'], closeTo(1056, 0.01));
      expect(calls.where((x) => x.method == 'send'), isEmpty, reason: 'nothing until the overlay is ready');

      await fromRunner('overlayMessage', {'type': 'ready'});
      final sent = [for (final x in calls.where((x) => x.method == 'send')) (x.arguments as Map)['type']];
      expect(sent, containsAll(['style', 'track', 'clock']));
      final style = calls.lastWhere((x) => x.method == 'send' && (x.arguments as Map)['type'] == 'style');
      expect((style.arguments as Map)['editing'], isTrue);

      calls.clear();
      await fromRunner('overlayMessage', {
        'type': 'snap',
        'bounds': [40.0, 900.0, 700.0, 110.0],
      });
      expect(c.read(lyricsOverlayProvider).snapped, isTrue);
      expect(c.read(lyricsOverlayProvider).bounds, const OverlayBounds(40, 900, 700, 110));
      expect(
        calls.map((x) => '${x.method}(${x.arguments is bool ? x.arguments : ''})'),
        contains('setClickThrough(true)'),
      );
      expect(sp.getString(PrefKeys.lyricsOverlay), contains('"snapped":true'));

      calls.clear();
      await c.read(lyricsOverlayProvider.notifier).reposition();
      expect(c.read(lyricsOverlayProvider).snapped, isFalse);
      expect(calls.any((x) => x.method == 'setClickThrough' && x.arguments == false), isTrue);

      await fromRunner('overlayMessage', {'type': 'close'});
      expect(c.read(lyricsOverlayProvider).enabled, isFalse);
      expect(calls.any((x) => x.method == 'close'), isTrue);
    });

    test('the tray offers desktop lyrics where they exist', () {
      expect(trayMenuFor(playing: false, mini: false).any((e) => e.action == TrayAction.lyrics), isFalse);
      final on = trayMenuFor(
        playing: false,
        mini: false,
        lyrics: true,
      ).singleWhere((e) => e.action == TrayAction.lyrics);
      expect(on.label, 'Desktop lyrics');
      expect(on.checked, isTrue);
    });
  });

  testWidgets('the look editor changes one thing at a time', (tester) async {
    tester.view.physicalSize = const Size(700, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    OverlayStyle? got;
    await tester.pumpWidget(
      MaterialApp(
        theme: MesicTheme.dark(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: OverlayStyleEditor(style: const OverlayStyle(), onChanged: (s) => got = s),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Card'));
    expect(got, const OverlayStyle(backdrop: OverlayBackdrop.card));
    await tester.tap(find.text('Line being sung'));
    expect(got, const OverlayStyle(lines: 1));
    await tester.tap(find.widgetWithText(FilterChip, 'Auto'));
    expect(got?.fontSize, 32, reason: 'Auto off: a fixed size to start from');
    expect(find.text('Back to the default look'), findsNothing, reason: 'already the default');
  });
}
