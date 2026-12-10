// The real provider graph with the offline engine switched on (tests normally run without
// it): the player's stream resolver goes through the offline source without a dependency
// cycle between downloads, the player and the quality settings.
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/api/mesic_api.dart';
import 'package:mesic/core/auth/session.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/offline/download_manager.dart';
import 'package:mesic/core/offline/key_store.dart';
import 'package:mesic/core/offline/offline_providers.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../helpers.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  test('the player resolves stream URLs through the offline engine', () async {
    final dir = Directory.systemTemp.createTempSync('wiring');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final adapter = FakeAdapter({
      'GET version': (r) => (200, {'version': '0.1.6', 'commit': null}),
      'GET me': (r) => (200, {'id': 1, 'username': 'admin', 'role': 'admin', 'allow_original': false}),
      'POST devices/checkin': (r) => (
        200,
        {
          'device_id': 'd',
          'download_key': 'K',
          'downloads_allowed': true,
          'checkin_interval_days': 30,
          'server_time': 0,
        },
      ),
      'GET tracks/1/stream-url': (r) => (200, {'url': '/api/v1/stream/1?sig=x', 'expires_at': 4102444800}),
    });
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
        offlineEnvironmentProvider.overrideWithValue(
          OfflineEnvironment(
            dataDir: () async => dir,
            databaseFactory: databaseFactoryFfi,
            keyStore: (_) => MemoryKeyStore(),
          ),
        ),
      ],
      retry: (_, _) => null,
    );
    addTearDown(container.dispose);

    // The app builds the player (and its notifier) first, then plays.
    container.read(playerProvider);
    final c = container.read(playerControllerProvider);
    final url = await c.resolveStreamUrl(track(1), Tier.high).timeout(const Duration(seconds: 5));
    expect(url.url, contains('/stream/1'));
    expect(container.read(downloadManagerProvider), isNotNull);
  });
}
