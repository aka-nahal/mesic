// The real app against a fake server for browse widget tests (same setup as
// app_smoke_test.dart, with the browse endpoints).
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/app.dart';
import 'package:mesic/core/api/mesic_api.dart';
import 'package:mesic/core/auth/session.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/storage/cover_cache.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:mesic/features/browse/search_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers.dart';

final _server = Uri.parse('http://music.test/');

Json mixJson(String id, {String title = 'Daily Mix 1', List<int> tracks = const [1, 2]}) => {
  'id': id,
  'title': title,
  'description': 'Artist and more',
  'tracks': [for (final t in tracks) trackJson(t)],
  'cover_ids': ['c1'],
  'generated_at': 1700000000,
};

Map<String, Handler> browseRoutes() => {
  'GET version': (r) => (200, {'version': '0.1.6', 'commit': null}),
  'GET me': (r) => (200, {'id': 1, 'username': 'admin', 'role': 'admin'}),
  'GET home': (r) => (
    200,
    [
      {
        'id': 'jump_back_in',
        'title': 'Jump back in',
        'items': [
          {'kind': 'album', ...albumJson(1)},
        ],
      },
      {
        'id': 'recently_played',
        'title': 'Recently played',
        'items': [
          {'kind': 'track', ...trackJson(3)},
          {'kind': 'track', ...trackJson(4)},
        ],
      },
      {'id': 'forgotten_favorites', 'title': 'Forgotten favorites', 'items': <Object>[]},
      {
        'id': 'new_in_library',
        'title': 'New in library',
        'items': [
          {'kind': 'album', ...albumJson(1)},
          {'kind': 'album', ...albumJson(2)},
        ],
      },
      {
        'id': 'top_songs_month',
        'title': 'Top songs this month',
        'items': [
          {'kind': 'track', ...trackJson(5)},
        ],
      },
    ],
  ),
  'GET albums': (r) => (200, [albumJson(1), albumJson(2)]),
  'GET artists': (r) => (200, <Object>[]),
  'GET mixes': (r) => (200, [mixJson('daily-1')]),
  'GET mixes/daily-1': (r) => (200, mixJson('daily-1')),
  'GET mixes/discover-weekly': (r) => (404, {'error': 'none yet'}),
  'GET playlists': (r) => (200, <Object>[]),
  'GET friends/activity': (r) => (403, {'error': 'opt in first'}),
  'GET search/recent': (r) => (200, ['neon', 'neo', 'jazz']),
  'DELETE search/recent': (r) => (204, null),
  'GET search/lyrics': (r) => (200, <Object>[]),
  'GET albums/1': (r) => (
    200,
    {
      'album': albumJson(1),
      'tracks': [trackJson(1), trackJson(2)],
    },
  ),
  'GET albums/2': (r) => (
    200,
    {
      'album': albumJson(2),
      'tracks': [trackJson(6, albumId: 2)],
    },
  ),
  'GET artists/7': (r) => (404, {'error': 'not here'}),
  for (var i = 1; i <= 9; i++)
    'GET tracks/$i/stream-url': (r) => (200, {'url': '/api/v1/stream/$i?sig=x', 'expires_at': 4102444800}),
  'POST plays': (r) => (204, null),
};

class BrowseApp {
  BrowseApp(this.container, this.adapter, this.engine);
  final ProviderContainer container;
  final FakeAdapter adapter;
  final FakeEngine engine;
}

Future<BrowseApp> pumpBrowseApp(
  WidgetTester tester, {
  required Size size,
  Map<String, Handler> routes = const {},
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final adapter = FakeAdapter({...browseRoutes(), ...routes});
  final engine = FakeEngine();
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
      audioEngineProvider.overrideWithValue(engine),
      searchDebounceProvider.overrideWithValue(const Duration(milliseconds: 50)),
    ],
    retry: (_, _) => null,
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const MesicApp()));
  await pumpFor(tester, const Duration(milliseconds: 600));
  return BrowseApp(container, adapter, engine);
}

/// Lets the app's endless animations (shimmer, backdrops) tick without pumpAndSettle.
Future<void> pumpFor(WidgetTester tester, [Duration d = const Duration(milliseconds: 800)]) async {
  for (var t = Duration.zero; t < d; t += const Duration(milliseconds: 100)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}
