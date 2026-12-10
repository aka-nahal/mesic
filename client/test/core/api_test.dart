import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/api/api_error.dart';
import 'package:mesic/core/api/mesic_api.dart';
import 'package:mesic/core/models/models.dart';

import '../helpers.dart';

final server = Uri.parse('http://music.test:8080/');
const me = {'id': 1, 'username': 'admin', 'role': 'admin'};

String? bearer(RequestOptions r) => (r.headers['authorization'] as String?)?.replaceFirst('Bearer ', '');

void main() {
  test('login stores tokens and reports them; 401 means wrong credentials', () async {
    final adapter = FakeAdapter({
      'POST auth/login': (r) => (r.data as Map)['password'] == 'right' ? (200, tokensJson()) : (401, {'error': 'nope'}),
    });
    TokenPair? saved;
    final api = MesicApi(server: server, adapter: adapter, onTokens: (t) => saved = t);
    await expectLater(api.login('admin', 'wrong'), throwsA(isA<WrongCredentialsException>()));
    final t = await api.login('admin', 'right', deviceName: 'test');
    expect(t.accessToken, 'a1');
    expect(saved?.refreshToken, 'r1');
    expect(api.hasSession, isTrue);
  });

  test('an expired access token is refreshed once and the request retried', () async {
    var refreshes = 0;
    final adapter = FakeAdapter({
      'GET me': (r) => bearer(r) == 'a2' ? (200, me) : (401, {'error': 'expired'}),
      'POST auth/refresh': (r) {
        refreshes++;
        expect((r.data as Map)['refresh_token'], 'r1');
        return (200, tokensJson(access: 'a2', refresh: 'r2'));
      },
    });
    final rotated = <TokenPair>[];
    final api = MesicApi(
      server: server,
      tokens: TokenPair.fromJson(tokensJson()),
      adapter: adapter,
      onTokens: rotated.add,
    );

    final user = await api.me();
    expect(user.username, 'admin');
    expect(refreshes, 1);
    expect(rotated.single.refreshToken, 'r2');
    expect(api.tokens?.accessToken, 'a2');
  });

  test('concurrent 401s share a single refresh', () async {
    final gate = Completer<void>();
    var refreshes = 0;
    final adapter = FakeAdapter({
      'GET me': (r) => bearer(r) == 'a2' ? (200, me) : (401, {'error': 'expired'}),
      'POST auth/refresh': (r) async {
        refreshes++;
        await gate.future;
        return (200, tokensJson(access: 'a2', refresh: 'r2'));
      },
    });
    final api = MesicApi(server: server, tokens: TokenPair.fromJson(tokensJson()), adapter: adapter);
    final calls = [api.me(), api.me(), api.me()];
    await Future<void>.delayed(const Duration(milliseconds: 20));
    gate.complete();
    final users = await Future.wait(calls);
    expect(users, hasLength(3));
    expect(refreshes, 1);
    expect(adapter.count('GET me'), 6); // 3 rejected + 3 retried
  });

  test('a rejected refresh ends the session', () async {
    var expired = 0;
    final adapter = FakeAdapter({
      'GET me': (r) => (401, {'error': 'expired'}),
      'POST auth/refresh': (r) => (401, {'error': 'revoked'}),
    });
    final api = MesicApi(
      server: server,
      tokens: TokenPair.fromJson(tokensJson()),
      adapter: adapter,
      onSessionExpired: () => expired++,
    );
    await expectLater(api.me(), throwsA(isA<UnauthorizedException>()));
    expect(expired, 1);
    expect(api.hasSession, isFalse);
  });

  test('errors map to typed exceptions with the server message', () async {
    final adapter = FakeAdapter({
      'GET albums/1': (r) => (404, {'error': 'album not found'}),
      'GET albums/2': (r) => (500, {'error': 'boom'}),
      'GET tracks/1/stream-url': (r) => (403, {'error': 'original streaming is disabled'}),
    });
    final api = MesicApi(server: server, tokens: TokenPair.fromJson(tokensJson()), adapter: adapter);
    await expectLater(
      api.album(1),
      throwsA(isA<NotFoundException>().having((e) => e.serverMessage, 'serverMessage', 'album not found')),
    );
    await expectLater(api.album(2), throwsA(isA<ServerException>()));
    await expectLater(api.streamUrl(1, Tier.original), throwsA(isA<ForbiddenException>()));
  });

  test('stream URLs come back absolute, with the tier in the query', () async {
    final adapter = FakeAdapter({
      'GET tracks/4/stream-url': (r) {
        expect(r.uri.queryParameters['tier'], 'normal');
        return (200, {'url': '/api/v1/stream/4?tier=normal&exp=9&sig=abc', 'expires_at': 9});
      },
    });
    final api = MesicApi(server: server, tokens: TokenPair.fromJson(tokensJson()), adapter: adapter);
    final s = await api.streamUrl(4, Tier.normal);
    expect(s.url, 'http://music.test:8080/api/v1/stream/4?tier=normal&exp=9&sig=abc');
    expect(api.coverUrl('abc', size: 256).toString(), 'http://music.test:8080/api/v1/covers/abc?size=256');
  });

  test('home parses sections', () async {
    final adapter = FakeAdapter({
      'GET home': (r) => (
        200,
        [
          {
            'id': 'new_in_library',
            'title': 'New in library',
            'items': [
              {'kind': 'album', ...albumJson(1)},
            ],
          },
        ],
      ),
    });
    final api = MesicApi(server: server, tokens: TokenPair.fromJson(tokensJson()), adapter: adapter);
    final home = await api.home();
    expect(home.single.items.single, isA<AlbumItem>());
  });
}
