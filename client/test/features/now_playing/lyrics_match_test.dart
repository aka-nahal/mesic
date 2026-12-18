// No lyrics for a song: the closest name match on LRCLIB is offered, and a yes keeps it.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Size;
import 'package:mesic/core/router/router.dart';

import 'now_playing_screens_test.dart' show play, pump, pumpFor;

Map<String, Object?> match(int id, String title, {bool synced = true}) => {
  'lrclib_id': id,
  'title': title,
  'artist': 'Artist',
  'album': 'Album',
  'duration_ms': 201000,
  'synced': synced,
  'preview': ['A line from $title', 'Another line'],
  'score': 0.9,
};

void main() {
  testWidgets('no lyrics: the closest match is offered, "Not it" moves on, yes keeps it', (tester) async {
    int? attached;
    final c = await pump(
      tester,
      const Size(1440, 900),
      extra: {
        'GET tracks/2/lyrics': (r) => attached == null
            ? (404, {'error': 'not found'})
            : (
                200,
                {
                  'synced': true,
                  'source': 'matched',
                  'lines': [
                    {'time_ms': 0, 'text': 'The words we picked'},
                  ],
                },
              ),
        'GET tracks/2/lyrics/matches': (r) => (200, [match(11, 'Trak Two'), match(12, 'Track Too', synced: false)]),
        'PUT tracks/2/lyrics/match': (r) {
          attached = (r.data as Map)['lrclib_id'] as int;
          return (
            200,
            {
              'synced': true,
              'source': 'matched',
              'lines': [
                {'time_ms': 0, 'text': 'The words we picked'},
              ],
            },
          );
        },
      },
    );
    await play(tester, c, [2]);
    unawaited(c.read(routerProvider).push('/lyrics'));
    await pumpFor(tester);
    expect(find.text('Just listen to this one'), findsOneWidget);
    expect(find.text('IS THIS THE SONG?'), findsOneWidget);
    expect(find.text('Trak Two'), findsOneWidget);
    expect(find.text('A line from Trak Two'), findsOneWidget);
    expect(find.text('Synced'), findsOneWidget);

    await tester.tap(find.text('Not it'));
    await pumpFor(tester);
    expect(find.text('Track Too'), findsOneWidget);
    expect(find.text('Text only'), findsOneWidget);

    await tester.tap(find.text('Yes, use these'));
    await pumpFor(tester);
    expect(attached, 12);
    expect(find.text('The words we picked'), findsOneWidget);
    expect(find.text('Lyrics from LRCLIB, matched by you'), findsOneWidget);
    expect(find.text('Wrong lyrics?'), findsOneWidget);
    await pumpFor(tester, const Duration(seconds: 6)); // the toast goes away
  });

  testWidgets('no lyrics and no close match: just the calm empty state', (tester) async {
    final c = await pump(
      tester,
      const Size(1440, 900),
      extra: {'GET tracks/2/lyrics/matches': (r) => (200, <Object>[])},
    );
    await play(tester, c, [2]);
    unawaited(c.read(routerProvider).push('/lyrics'));
    await pumpFor(tester);
    expect(find.text('Just listen to this one'), findsOneWidget);
    expect(find.text('IS THIS THE SONG?'), findsNothing);
  });
  testWidgets('songs with lyrics: Choose lyrics lists close matches and picking one keeps it', (tester) async {
    int? attached;
    final c = await pump(
      tester,
      const Size(1440, 900),
      extra: {
        'GET tracks/1/lyrics/matches': (r) => (200, [match(21, 'Track One (Other Take)')]),
        'PUT tracks/1/lyrics/match': (r) {
          attached = (r.data as Map)['lrclib_id'] as int;
          return (
            200,
            {
              'synced': false,
              'source': 'matched',
              'lines': [
                {'time_ms': null, 'text': 'Other words'},
              ],
            },
          );
        },
      },
    );
    await play(tester, c, [1]);
    unawaited(c.read(routerProvider).push('/lyrics'));
    await pumpFor(tester);
    expect(find.text('First line of the song'), findsOneWidget);
    await tester.tap(find.byTooltip('Choose lyrics'));
    await pumpFor(tester);
    expect(find.text('Track One (Other Take)'), findsOneWidget);
    await tester.tap(find.text('Track One (Other Take)'));
    await pumpFor(tester);
    expect(attached, 21);
    await pumpFor(tester, const Duration(seconds: 6)); // the toast goes away
  });
}
