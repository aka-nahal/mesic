// Sign out with a stale access token: the refresh token must be revoked on the server and
// no late token refresh may write the session back (apphunt R1/P1).
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/api/mesic_api.dart';
import 'package:mesic/core/auth/session.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers.dart';

/// A tiny token server: rotating refresh tokens, access tokens that can go stale.
class _TokenServer {
  final validAccess = <String>{};
  final validRefresh = <String>{'r1'};
  var _n = 1;

  bool _authed(RequestOptions r) {
    final h = (r.headers['authorization'] as String?)?.replaceFirst('Bearer ', '');
    return h != null && validAccess.contains(h);
  }

  FakeAdapter adapter() => FakeAdapter({
    'POST auth/login': (r) {
      validAccess.add('a9');
      validRefresh.add('r9');
      return (200, tokensJson(access: 'a9', refresh: 'r9'));
    },
    'GET me': (r) => _authed(r) ? (200, {'id': 1, 'username': 'admin', 'role': 'admin'}) : (401, {'error': 'stale'}),
    'POST auth/refresh': (r) async {
      // Slow enough that sign-out overlaps a refresh started by another request.
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final old = (r.data as Map)['refresh_token'] as String;
      if (!validRefresh.remove(old)) return (401, {'error': 'revoked'});
      _n++;
      validAccess.add('a$_n');
      validRefresh.add('r$_n');
      return (200, tokensJson(access: 'a$_n', refresh: 'r$_n'));
    },
    'POST auth/logout': (r) {
      if (!_authed(r)) return (401, {'error': 'stale'});
      validRefresh.remove((r.data as Map)['refresh_token']);
      return (204, null);
    },
  });
}

Future<(ProviderContainer, MemorySessionStore, _TokenServer)> _signedIn() async {
  SharedPreferences.setMockInitialValues({});
  final sp = await SharedPreferences.getInstance();
  final server = _TokenServer(); // a1 is already stale: only r1 is valid
  final adapter = server.adapter();
  final stored = StoredSession(server: Uri.parse('http://music.test/'), tokens: TokenPair.fromJson(tokensJson()));
  final store = MemorySessionStore(stored);
  final c = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(sp),
      sessionStoreProvider.overrideWithValue(store),
      initialSessionProvider.overrideWithValue(stored),
      apiFactoryProvider.overrideWithValue(
        ({required server, tokens, onTokens, onSessionExpired}) => MesicApi(
          server: server,
          tokens: tokens,
          onTokens: onTokens,
          onSessionExpired: onSessionExpired,
          adapter: adapter,
        ),
      ),
    ],
  );
  addTearDown(c.dispose);
  return (c, store, server);
}

void main() {
  test('stale access token: sign out revokes the rotated refresh token', () async {
    final (c, store, server) = await _signedIn();
    c.read(sessionProvider);
    await Future<void>.delayed(const Duration(milliseconds: 100)); // background me() refreshes: r1 -> r2
    expect(store.value?.tokens.refreshToken, 'r2');
    server.validAccess.clear(); // r2's access token goes stale too

    await c.read(sessionProvider.notifier).logout();
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(c.read(sessionProvider).isSignedIn, isFalse);
    expect(store.value, isNull);
    expect(server.validRefresh, isEmpty, reason: 'every refresh token of this device is revoked');
  });

  test('a refresh in flight when signing out never writes the session back', () async {
    final (c, store, server) = await _signedIn();
    final api = c.read(sessionProvider).api!;
    // A request hits 401 and starts refreshing; sign out while that refresh is running.
    final pending = api.me().then<Object?>((u) => u, onError: (Object e) => e);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await c.read(sessionProvider.notifier).logout();
    await pending;
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(c.read(sessionProvider).isSignedIn, isFalse);
    expect(store.value, isNull);
    expect(server.validRefresh, isEmpty);
    expect(api.hasSession, isFalse);
  });

  test('sign in again after sign out persists the new session', () async {
    final (c, store, _) = await _signedIn();
    await c.read(sessionProvider.notifier).logout();
    expect(store.value, isNull);
    await c.read(sessionProvider.notifier).login(Uri.parse('http://music.test/'), 'admin', 'pw');
    expect(c.read(sessionProvider).isSignedIn, isTrue);
    expect(store.value?.tokens.refreshToken, 'r9');
  });
}
