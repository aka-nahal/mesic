// Search screen: search-as-you-type, stale responses, keyboard navigation, recents, genres.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/player/player_providers.dart';

import '../../helpers.dart';
import 'browse_app.dart';

Json results({List<int> tracks = const [1, 2], bool empty = false}) => empty
    ? {'top': null, 'tracks': <Object>[], 'artists': <Object>[], 'albums': <Object>[], 'playlists': <Object>[]}
    : {
        'top': {'kind': 'track', ...trackJson(tracks.first)},
        'tracks': [for (final t in tracks) trackJson(t)],
        'artists': [
          {'id': 7, 'name': 'Artist', 'album_count': 2, 'cover_id': null},
        ],
        'albums': [albumJson(1)],
        'playlists': <Object>[],
      };

Future<void> openSearch(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.slash);
  await pumpFor(tester, const Duration(milliseconds: 500));
}

Future<void> type(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField), text);
  await tester.pump(const Duration(milliseconds: 10));
}

void main() {
  testWidgets('types fast: one debounced request, grouped results with filters', (tester) async {
    final app = await pumpBrowseApp(
      tester,
      size: const Size(1440, 900),
      routes: {'GET search': (r) => (200, results())},
    );
    await openSearch(tester);
    expect(find.text('Songs, artists, albums, playlists'), findsOneWidget);

    await type(tester, 'ne');
    await type(tester, 'neo');
    await type(tester, 'neon');
    await pumpFor(tester);

    final searches = app.adapter.requests.where((r) => r.path == 'search').toList();
    expect(searches, hasLength(1));
    expect(searches.single.queryParameters['q'], 'neon');
    expect(find.text('Top result'), findsOneWidget);
    expect(find.text('SONG'), findsOneWidget);
    expect(find.text('Artists'), findsWidgets);
    expect(find.text('Albums'), findsWidgets);
    expect(find.text('All'), findsOneWidget, reason: 'filter pills');

    await tester.tap(find.text('Songs').first);
    await pumpFor(tester, const Duration(milliseconds: 300));
    expect(find.text('Top result'), findsNothing);
    expect(find.text('Track 2'), findsOneWidget);
  });

  testWidgets('an outdated slow response never replaces newer results', (tester) async {
    final app = await pumpBrowseApp(
      tester,
      size: const Size(1440, 900),
      routes: {
        'GET search': (r) async {
          if (r.queryParameters['q'] == 'slow') {
            await Future<void>.delayed(const Duration(milliseconds: 400));
            return (200, results(tracks: [8]));
          }
          return (200, results(tracks: [9]));
        },
      },
    );
    await openSearch(tester);
    await type(tester, 'slow');
    await tester.pump(const Duration(milliseconds: 80)); // debounce over, request in flight
    await type(tester, 'fast');
    await pumpFor(tester, const Duration(milliseconds: 900));
    expect(app.adapter.requests.where((r) => r.path == 'search'), hasLength(2));
    expect(find.text('Track 9'), findsWidgets);
    expect(find.text('Track 8'), findsNothing);
  });

  testWidgets('arrows move through results and Enter plays the highlighted song', (tester) async {
    final app = await pumpBrowseApp(
      tester,
      size: const Size(1440, 900),
      routes: {'GET search': (r) => (200, results())},
    );
    await openSearch(tester);
    await type(tester, 'track');
    await pumpFor(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown); // top result
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown); // first song
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown); // second song
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpFor(tester);
    final s = app.container.read(playerProvider);
    expect(s.track?.id, 2);
    expect(s.queue.map((e) => e.track.id), [1, 2], reason: 'songs play within the result list');
  });

  testWidgets('no results, then Escape clears back to recents and genres', (tester) async {
    await pumpBrowseApp(
      tester,
      size: const Size(1440, 900),
      routes: {'GET search': (r) => (200, results(empty: true))},
    );
    await openSearch(tester);
    expect(find.text('neon'), findsOneWidget);
    expect(find.text('neo'), findsNothing, reason: 'partial queries are collapsed');
    expect(find.text('Browse by genre'), findsOneWidget);

    await type(tester, 'zzzz');
    await pumpFor(tester);
    expect(find.text('No results for “zzzz”'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await pumpFor(tester, const Duration(milliseconds: 400));
    expect(find.text('Recent searches'), findsOneWidget);
  });

  testWidgets('phone: a genre tile opens the genre and plays it', (tester) async {
    final app = await pumpBrowseApp(tester, size: const Size(400, 860));
    await tester.tap(find.text('Search').last);
    await pumpFor(tester);
    await tester.tap(find.text('Electronic'));
    await pumpFor(tester);
    expect(find.text('GENRE'), findsOneWidget);
    expect(find.text('Album 2'), findsWidgets);

    await tester.tap(find.byTooltip('Play Electronic'));
    await pumpFor(tester);
    expect(app.container.read(playerProvider).queue.map((e) => e.track.id), [1, 2, 6]);

    await tester.tap(find.byTooltip('All genres'));
    await pumpFor(tester, const Duration(milliseconds: 400));
    expect(find.text('Browse by genre'), findsOneWidget);
  });
}
