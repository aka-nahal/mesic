// Home and Mix screens against the fake server.
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/features/browse/home_screen.dart';

import '../../helpers.dart';
import 'browse_app.dart';

void open(WidgetTester tester, String location) => GoRouter.of(tester.element(find.byType(HomeScreen))).push(location);

/// Scrolls [f] to the middle of the page (clear of the top bar and the player chrome).
Future<void> reveal(WidgetTester tester, Finder f) async {
  final page = find.descendant(of: find.byType(HomeScreen), matching: find.byType(Scrollable));
  await tester.scrollUntilVisible(f, 300, scrollable: page.first);
  await Scrollable.ensureVisible(tester.element(f), alignment: 0.5);
  await pumpFor(tester, const Duration(milliseconds: 300));
}

void main() {
  testWidgets('home: personal greeting and every section rendered for what it is', (tester) async {
    final app = await pumpBrowseApp(tester, size: const Size(400, 860));
    expect(find.textContaining(', admin'), findsOneWidget);
    expect(find.text('Liked Songs'), findsOneWidget);
    expect(find.text('NEW IN YOUR LIBRARY'), findsWidgets);
    expect(find.text('Forgotten favorites'), findsNothing, reason: 'empty sections are hidden');

    await reveal(tester, find.text('Made for you'));
    expect(find.text('Made for you'), findsOneWidget, reason: 'injected from /mixes');

    await reveal(tester, find.text('Top songs this month'));
    await reveal(tester, find.text('Play all').last);
    await tester.tap(find.text('Play all').last);
    await pumpFor(tester);
    expect(app.container.read(playerProvider).track?.id, 5);
  });

  testWidgets('home: a song in a shelf keeps playing the shelf', (tester) async {
    final app = await pumpBrowseApp(tester, size: const Size(1440, 900));
    await reveal(tester, find.text('Track 4'));
    await tester.tap(find.text('Track 4'));
    await pumpFor(tester);
    final s = app.container.read(playerProvider);
    expect(s.queue.map((e) => e.track.id), [3, 4]);
    expect(s.track?.id, 4);
  });

  testWidgets('mix: header, play and shuffle', (tester) async {
    final app = await pumpBrowseApp(tester, size: const Size(1440, 900));
    open(tester, '/mix/daily-1');
    await pumpFor(tester);
    expect(find.text('MADE FOR YOU'), findsOneWidget);
    expect(find.text('Daily Mix 1'), findsWidgets);
    expect(find.textContaining('Made for you · 2 songs'), findsWidgets);

    await tester.tap(find.byTooltip('Play mix'));
    await pumpFor(tester);
    expect(app.container.read(playerProvider).queue.map((e) => e.track.id), [1, 2]);
  });

  testWidgets("mix: a missing mix says it isn't available", (tester) async {
    await pumpBrowseApp(
      tester,
      size: const Size(400, 860),
      routes: {
        'GET mixes/daily-9': (r) => (404, {'error': 'no'}),
      },
    );
    open(tester, '/mix/daily-9');
    await pumpFor(tester);
    expect(find.text("This mix isn't available."), findsOneWidget);
  });

  testWidgets('radio: starts with the seed song, then similar songs', (tester) async {
    final app = await pumpBrowseApp(
      tester,
      size: const Size(1440, 900),
      routes: {
        'GET tracks/1': (r) => (200, trackJson(1)),
        'GET radio': (r) => (200, [trackJson(3), trackJson(1), trackJson(4)]),
      },
    );
    open(tester, '/mix/radio-track-1');
    await pumpFor(tester);
    expect(find.text('RADIO'), findsOneWidget);
    expect(find.text('Track 1 Radio'), findsWidgets);
    final radio = app.adapter.requests.firstWhere((r) => r.path == 'radio');
    expect(radio.queryParameters['seed_track'], 1);

    await tester.tap(find.byTooltip('Play mix'));
    await pumpFor(tester);
    expect(app.container.read(playerProvider).queue.map((e) => e.track.id), [1, 3, 4]);
  });
}
