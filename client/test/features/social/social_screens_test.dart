// Social screens in the real app shell against a fake server: group lobby, join invite,
// friends (sharing on and off) and the Wrapped story. Plus the pure helpers behind them.
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/app.dart';
import 'package:mesic/core/api/mesic_api.dart';
import 'package:mesic/core/auth/session.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/router/router.dart';
import 'package:mesic/core/router/routes.dart';
import 'package:mesic/core/storage/cover_cache.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:mesic/features/social/friends/friends_state.dart';
import 'package:mesic/features/social/wrapped/story_cards.dart';
import 'package:mesic/features/social/wrapped/story_viewer.dart';
import 'package:mesic/features/social/wrapped/wrapped_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers.dart';

final _server = Uri.parse('http://music.test/');

Json _wrappedJson({int plays = 31}) => {
  'year': 2026,
  'month': null,
  'from': 0,
  'to': 1,
  'minutes_listened': plays == 0 ? 0 : 14,
  'total_plays': plays,
  'days_active': plays == 0 ? 0 : 3,
  'distinct_tracks': plays == 0 ? 0 : 12,
  'distinct_artists': plays == 0 ? 0 : 4,
  'top_artists': [
    if (plays > 0) {'id': 7, 'name': 'Juniper Static', 'cover_id': 'c1', 'plays': 20, 'minutes': 9},
  ],
  'top_tracks': [
    if (plays > 0) {'track': trackJson(1), 'plays': 8, 'minutes': 3},
  ],
  'top_genres': [
    if (plays > 0) {'genre': 'Electronic', 'plays': 31, 'minutes': 14},
  ],
};

Json _activity(int user, String name, {required bool now, int at = 100}) => {
  'user_id': user,
  'username': name,
  'track': trackJson(user),
  'at': at,
  'playing_now': now,
  if (now) 'position_ms': 60000,
};

late FakeEngine _engine;

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  required Size size,
  bool sharing = true,
  int wrappedPlays = 31,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final adapter = FakeAdapter({
    'GET version': (r) => (200, {'version': '0.1.6', 'commit': null}),
    'GET me': (r) => (200, {'id': 1, 'username': 'admin', 'role': 'admin'}),
    'GET home': (r) => (200, <Object>[]),
    'GET albums': (r) => (200, <Object>[]),
    'GET artists': (r) => (200, <Object>[]),
    'GET mixes': (r) => (200, <Object>[]),
    'GET playlists': (r) => (200, <Object>[]),
    'GET me/wrapped': (r) => (200, _wrappedJson(plays: wrappedPlays)),
    for (final id in [2, 3])
      'GET tracks/$id/stream-url': (r) => (200, {'url': '/api/v1/stream/$id?sig=x', 'expires_at': 4102444800}),
    'GET me/privacy': (r) => (200, {'share_activity': sharing}),
    'GET friends/activity': (r) => sharing
        ? (200, [_activity(2, 'juniper', now: true, at: 300), _activity(3, 'robin', now: false, at: 200)])
        : (403, {'error': 'turn on sharing first', 'code': 'forbidden'}),
    'GET group/K7M2PQ': (r) => (
      200,
      {
        'code': 'K7M2PQ',
        'mode': 'jam',
        'host': 'juniper',
        'member_count': 2,
        'max_members': 5,
        'locked': false,
        'full': false,
        'guest_join_enabled': false,
      },
    ),
  });
  CoverImage.debugFetch = (_) async => Uint8List(0);
  addTearDown(() => CoverImage.debugFetch = null);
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
      audioEngineProvider.overrideWithValue(_engine = FakeEngine()),
    ],
    retry: (_, _) => null,
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const MesicApp()));
  await _settle(tester);
  return container;
}

Future<void> _settle(WidgetTester tester, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _go(WidgetTester tester, ProviderContainer c, String route) async {
  c.read(routerProvider).go(route);
  await _settle(tester, 12);
}

void main() {
  group('helpers', () {
    test('friends feed keeps each person once and splits now / recently', () {
      final feed = FriendsFeed.from([
        FriendActivity.fromJson(_activity(2, 'juniper', now: false, at: 100)),
        FriendActivity.fromJson(_activity(2, 'juniper', now: true, at: 300)),
        FriendActivity.fromJson(_activity(3, 'robin', now: false, at: 200)),
      ]);
      expect(feed.now.map((a) => a.username), ['juniper']);
      expect(feed.recent.map((a) => a.username), ['robin']);
      expect(feed.isEmpty, isFalse);
    });

    test('wrapped: time, quips and cards', () {
      expect(listeningTime(1), (value: '1', unit: 'minute'));
      expect(listeningTime(14), (value: '14', unit: 'minutes'));
      expect(listeningTime(150), (value: '3', unit: 'hours'));
      expect(minutesQuip(0), isNotEmpty);
      final w = Wrapped.fromJson(_wrappedJson());
      expect(wrappedCards(w), WrappedCard.values);
      expect(wrappedIsEmpty(w), isFalse);
      final empty = Wrapped.fromJson(_wrappedJson(plays: 0));
      expect(wrappedIsEmpty(empty), isTrue);
      expect(wrappedCards(empty), [WrappedCard.intro, WrappedCard.minutes, WrappedCard.summary]);
      expect(const WrappedPeriod(2026, 3).label, 'March 2026');
      expect(const WrappedPeriod(2026).label, '2026');
      expect(playsText(1), '1 play');
      expect(playsText(1200), '1,200 plays');
    });
  });

  testWidgets('desktop: group lobby, join invite, friends, wrapped', (tester) async {
    final c = await _pump(tester, size: const Size(1440, 900));

    await _go(tester, c, AppRoutes.group);
    expect(find.text('Start a session'), findsWidgets);

    await _go(tester, c, AppRoutes.join('K7M2PQ'));
    expect(find.textContaining('juniper'), findsWidgets);
    expect(find.text('K7M2PQ'), findsWidgets);

    await _go(tester, c, AppRoutes.friends);
    expect(find.text('JUNIPER'), findsWidgets);
    expect(find.textContaining('robin', findRichText: true), findsWidgets);
    expect(find.byTooltip('Play along'), findsWidgets);
    // Play along starts where the friend is (not at 0:00) and the card then shows it playing.
    await tester.tap(find.byTooltip('Play along').first);
    await _settle(tester);
    expect(_engine.loads.last.position.inMilliseconds, closeTo(60000, 3000));
    expect(find.byTooltip('Pause'), findsWidgets);

    // mesic://join/CODE?server=X keeps the server (the redirect used to drop the query).
    await _go(tester, c, 'mesic://join/K7M2PQ?server=http://other.test');
    expect(find.textContaining('another server than yours'), findsOneWidget);

    await _go(tester, c, AppRoutes.wrapped);
    expect(find.text('Wrapped'), findsWidgets);
    expect(find.text('YOUR YEAR IN MUSIC'), findsOneWidget);
    // Tap forward to the minutes card.
    await tester.tap(find.descendant(of: find.byType(StoryViewer), matching: find.byTooltip('Next')));
    await _settle(tester, 20);
    expect(find.text('YOU LISTENED FOR'), findsOneWidget);
    await tester.tap(find.descendant(of: find.byType(StoryViewer), matching: find.byTooltip('Next')));
    await _settle(tester, 20);
    expect(find.text('Juniper Static'), findsWidgets);
  });

  testWidgets('phone: friends with sharing off, empty wrapped', (tester) async {
    final c = await _pump(tester, size: const Size(400, 860), sharing: false, wrappedPlays: 0);
    await _go(tester, c, AppRoutes.friends);
    expect(find.text('Turn on sharing'), findsWidgets);
    await _go(tester, c, AppRoutes.wrapped);
    expect(find.text('Nothing to wrap yet'), findsOneWidget);
  });
}
