// Widget tests of the collection screens in the real app shell against a fake server.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/core/router/router.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/widgets/widgets.dart' show MesicPage;

import '../../helpers.dart';
import 'collections_harness.dart';

Map<String, Handler> playlistRoutes({int smartStatus = 200}) => {
  'GET playlists/5': (r) => (
    200,
    {
      'playlist': playlistJson(5),
      'tracks': [trackJson(1), trackJson(2), trackJson(3)],
    },
  ),
  'POST playlists/5/smart-shuffle': (r) => smartStatus == 200
      ? (
          200,
          [
            {...trackJson(3), 'recommended': false},
            {...trackJson(4), 'recommended': true},
            {...trackJson(1), 'recommended': false},
          ],
        )
      : (smartStatus, {'error': 'nope'}),
  'DELETE playlists/5/tracks': (r) => (204, null),
  'POST playlists/5/tracks': (r) => (204, null),
};

void main() {
  testWidgets('playlist: smart shuffle is remembered per playlist and marks recommendations', (tester) async {
    final (container, adapter) = await pumpCollections(tester, routes: playlistRoutes());
    unawaited(container.read(routerProvider).push('/playlist/5'));
    await pumpFor(tester);
    expect(find.text('Road trip'), findsWidgets);
    expect(find.text('Track 2'), findsOneWidget);

    await tester.tap(find.text('Smart shuffle'));
    await pumpFor(tester);
    expect(adapter.count('POST playlists/5/smart-shuffle'), 1);
    expect(find.text('REC'), findsOneWidget);
    expect(find.text('Track 4'), findsOneWidget);
    final prefs = container.read(sharedPreferencesProvider);
    expect(jsonDecode(prefs.getString(PrefKeys.smartShuffle)!), {'5': true});

    await tester.tap(find.text('Smart shuffle'));
    await pumpFor(tester);
    expect(find.text('REC'), findsNothing);
    expect(jsonDecode(prefs.getString(PrefKeys.smartShuffle)!), {'5': false});
  });

  testWidgets('playlist: smart shuffle missing on the server turns off with a notice', (tester) async {
    final (container, _) = await pumpCollections(
      tester,
      routes: playlistRoutes(smartStatus: 404),
      prefs: {PrefKeys.smartShuffle: '{"5": true}'},
    );
    unawaited(container.read(routerProvider).push('/playlist/5'));
    await pumpFor(tester, const Duration(milliseconds: 1500));
    expect(find.text("Smart shuffle isn't available on this server"), findsOneWidget);
    expect(find.text('REC'), findsNothing);
    // The saved choice is kept (like the old app); it is only off for now.
    final prefs = container.read(sharedPreferencesProvider);
    expect(jsonDecode(prefs.getString(PrefKeys.smartShuffle)!), {'5': true});
    await pumpFor(tester, const Duration(seconds: 4)); // toast timer
  });

  testWidgets('playlist: edit mode removes by position with undo', (tester) async {
    final (container, adapter) = await pumpCollections(tester, routes: playlistRoutes());
    unawaited(container.read(routerProvider).push('/playlist/5'));
    await pumpFor(tester);
    await tester.tap(find.byTooltip('Edit songs'));
    await pumpFor(tester);
    expect(find.text('Done'), findsOneWidget);
    await tester.tap(find.byTooltip('Remove from playlist').at(1));
    await pumpFor(tester);
    expect(find.text('Track 2'), findsNothing);
    final del = adapter.requests.lastWhere((r) => r.method == 'DELETE');
    expect(del.data, {
      'positions': [1],
    });
    await tester.tap(find.text('Undo'));
    await pumpFor(tester);
    final add = adapter.requests.lastWhere((r) => r.method == 'POST' && r.path.endsWith('playlists/5/tracks'));
    expect(add.data, {
      'track_ids': [2],
      'position': 1,
    });
  });

  testWidgets('add to playlist from a track menu', (tester) async {
    final (container, adapter) = await pumpCollections(
      tester,
      size: const Size(400, 860),
      routes: {
        ...playlistRoutes(),
        'GET albums/1': (r) => (
          200,
          {
            'album': albumJson(1),
            'tracks': [trackJson(9), trackJson(2)],
          },
        ),
        'GET artists/7': (r) => (404, {'error': 'no'}),
      },
    );
    unawaited(container.read(routerProvider).push('/album/1'));
    await pumpFor(tester);
    await tester.tap(find.byTooltip('More').at(1)); // first track row's menu (0 is the album's)
    await pumpFor(tester, const Duration(milliseconds: 400));
    await tester.tap(find.text('Add to playlist').last);
    await pumpFor(tester);
    expect(find.text('Road trip'), findsWidgets);
    await tester.tap(find.text('Road trip').last);
    await pumpFor(tester);
    final add = adapter.requests.lastWhere((r) => r.method == 'POST' && r.path.endsWith('playlists/5/tracks'));
    expect((add.data as Map)['track_ids'], [9]);
    expect(find.text('Added to Road trip'), findsOneWidget);
    await pumpFor(tester, const Duration(seconds: 4)); // toast timer
  });

  testWidgets('liked songs: unliking removes the row optimistically', (tester) async {
    final (container, adapter) = await pumpCollections(
      tester,
      routes: {
        'GET me/liked': (r) => (
          200,
          [
            {...trackJson(1), 'liked': true},
            {...trackJson(2), 'liked': true},
          ],
        ),
        'DELETE tracks/1/like': (r) => (204, null),
      },
    );
    container.read(routerProvider).go('/liked');
    await pumpFor(tester);
    expect(find.text('Track 1'), findsOneWidget);
    expect(find.textContaining('2 songs'), findsWidgets);
    await tester.tap(find.byTooltip('Remove from Liked Songs').first);
    await pumpFor(tester);
    expect(find.text('Track 1'), findsNothing);
    expect(adapter.count('DELETE tracks/1/like'), 1);
    expect(find.text('Undo'), findsOneWidget);
    await pumpFor(tester, const Duration(seconds: 4)); // toast timer
  });

  testWidgets('history: grouped by day, pages with Show more', (tester) async {
    final now = DateTime.now();
    final page1 = [
      for (var i = 0; i < 50; i++)
        {
          'id': 100 - i,
          'played_at': now.subtract(Duration(minutes: i)).millisecondsSinceEpoch ~/ 1000,
          'listened_ms': 180000,
          'skipped': i == 1,
          'device_name': 'Desk',
          'track': trackJson(1 + i % 3),
        },
    ];
    final (container, adapter) = await pumpCollections(
      tester,
      routes: {
        'GET me/history': (r) => r.queryParameters['before'] == null
            ? (200, page1)
            : (
                200,
                [
                  {
                    'id': 1,
                    'played_at': DateTime(2020, 1, 1).millisecondsSinceEpoch ~/ 1000,
                    'listened_ms': 1000,
                    'skipped': false,
                    'track': trackJson(2),
                  },
                ],
              ),
      },
    );
    container.read(routerProvider).go('/history');
    await pumpFor(tester);
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('Skipped'), findsOneWidget);
    expect(find.text('Your Wrapped'), findsOneWidget);
    expect(adapter.count('GET me/history'), 1);
    // Scrolling near the end loads the next page by itself.
    final list = find.descendant(of: find.byType(MesicPage), matching: find.byType(Scrollable)).first;
    for (var i = 0; i < 8; i++) {
      await tester.drag(list, const Offset(0, -900));
      await pumpFor(tester, const Duration(milliseconds: 300));
    }
    expect(adapter.count('GET me/history'), 2);
    expect(find.textContaining('everything'), findsOneWidget);
  });

  testWidgets('library: tabs, sort and grid choice are remembered', (tester) async {
    final (container, _) = await pumpCollections(tester, routes: {});
    container.read(routerProvider).go('/library');
    await pumpFor(tester);
    expect(find.text('Road trip'), findsWidgets);
    expect(find.text('Liked Songs'), findsWidgets);

    await tester.tap(find.text('Albums').last);
    await pumpFor(tester);
    expect(find.text('Album 1'), findsWidgets);
    await tester.tap(find.byTooltip('Show as list'));
    await pumpFor(tester);
    final prefs = container.read(sharedPreferencesProvider);
    final saved = jsonDecode(prefs.getString(PrefKeys.libraryView)!) as Map;
    expect(saved['tab'], 'albums');
    expect(saved['grid'], isNot(contains('albums')));
  });
}
