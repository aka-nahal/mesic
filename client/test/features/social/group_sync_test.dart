// Group playback sync against a scripted server: scheduled start (kept across repeated
// states), late join at the group's position, and the ±3 % drift-rate correction.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/api/mesic_api.dart';
import 'package:mesic/core/auth/session.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/realtime/realtime_providers.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:mesic/features/social/group/group_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers.dart';

class SpeedEngine extends FakeEngine {
  final speeds = <double>[];
  @override
  Future<void> setSpeed(double speed) async => speeds.add(speed);
}

class _Socket implements WsSocket {
  final _in = StreamController<Object?>();
  final sent = <Map<String, dynamic>>[];
  @override
  Stream<Object?> get frames => _in.stream;
  @override
  void send(String text) => sent.add(jsonDecode(text) as Map<String, dynamic>);
  @override
  Future<void> close() async {
    if (!_in.isClosed) unawaited(_in.close());
  }

  void serve(Map<String, Object?> m) => _in.add(jsonEncode(m));
}

int _now() => DateTime.now().millisecondsSinceEpoch;

Json _state({required int positionMs, required int serverTimeMs, String state = 'playing'}) => {
  'code': 'ABC123',
  'mode': 'listen_together',
  'locked': false,
  'members': [
    {'id': 'u1', 'name': 'admin', 'user_id': 1, 'is_host': true, 'is_guest': false, 'joined_at': 1, 'connected': true},
    {'id': 'u2', 'name': 'robin', 'user_id': 2, 'is_host': false, 'is_guest': false, 'joined_at': 2, 'connected': true},
  ],
  'permissions': {
    'add': 'everyone',
    'skip': 'vote',
    'reorder': 'vote',
    'play_pause': 'vote',
    'max_queued_per_member': 10,
    'fair_queue': true,
    'guests_can_control': false,
  },
  'now_playing': {
    'item_id': 'i1',
    'track_id': 1,
    'added_by': 'u2',
    'added_by_name': 'robin',
    'votes': 0,
    'duration_ms': 180000,
  },
  'state': state,
  'position_ms': positionMs,
  'server_time_ms': serverTimeMs,
  'queue': <Object>[],
  'skip_votes': 0,
};

class Rig {
  late final ProviderContainer c;
  final engine = SpeedEngine();
  final socket = _Socket();
  late final RealtimeClient client;
  Json joinState = const {};

  Future<void> start() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final adapter = FakeAdapter({
      'GET me': (r) => (200, {'id': 1, 'username': 'admin', 'role': 'admin'}),
      'POST group/ABC123/join': (r) =>
          (200, {'code': 'ABC123', 'share_url': '/join/ABC123', 'member_id': 'u1', 'state': joinState}),
      'GET group/ABC123/tracks/1': (r) => (200, trackJson(1, durationMs: 180000)),
      'GET group/ABC123/stream-url/1': (r) => (200, {'url': '/api/v1/stream/1?sig=g', 'expires_at': 4102444800}),
      'POST plays': (r) => (204, null),
    });
    client = RealtimeClient(
      url: () async => Uri.parse('ws://music.test/api/v1/ws?token=t'),
      connector: (_) async => socket,
      deviceName: 'test',
      platform: 'linux',
    );
    c = ProviderContainer(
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
        audioEngineProvider.overrideWithValue(engine),
        realtimeClientProvider.overrideWithValue(client),
      ],
      retry: (_, _) => null,
    );
    client.start();
    await _wait(50);
    socket.serve({'type': 'welcome', 'version': 1, 'device_id': 'dev1', 'server_time_ms': _now()});
    await _wait(50);
    c.read(groupProvider);
  }

  Future<void> join() => c.read(groupProvider.notifier).join('ABC123');

  Future<void> dispose() async {
    c.dispose();
    await client.dispose();
  }
}

Future<void> _wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a scheduled start survives the repeated state that follows it', () async {
    final r = Rig();
    await r.start();
    final at = _now() + 600;
    r.joinState = _state(positionMs: 0, serverTimeMs: at);
    await r.join();
    await _wait(100);
    expect(r.socket.sent.map((m) => m['type']), contains('group_join'));
    expect(r.engine.isPlaying, isFalse, reason: 'waits for the scheduled time');
    // The server's group_scheduled and the state broadcast both arrive before the start.
    r.socket.serve({'type': 'group_scheduled', 'track_id': 1, 'position_ms': 0, 'at_server_ms': at});
    r.socket.serve({'type': 'group', 'state': _state(positionMs: 0, serverTimeMs: at)});
    await _wait(150);
    expect(r.engine.isPlaying, isFalse);
    await _wait(600);
    expect(r.engine.isPlaying, isTrue);
    expect(r.engine.current?.url.path, '/api/v1/stream/1', reason: 'group stream URL');
    expect(r.c.read(playerProvider).track?.id, 1);
    await r.dispose();
  });

  test('joining mid-track starts at the group position', () async {
    final r = Rig();
    await r.start();
    r.joinState = _state(positionMs: 10000, serverTimeMs: _now() - 5000);
    await r.join();
    await _wait(200);
    expect(r.engine.isPlaying, isTrue);
    expect(r.engine.pos.inMilliseconds, closeTo(15000, 400));
    await r.dispose();
  });

  test('drift nudges the playback rate within ±3 %, then back to 1.0', () async {
    final r = Rig();
    await r.start();
    final anchor = _now() - 5000;
    r.joinState = _state(positionMs: 10000, serverTimeMs: anchor);
    await r.join();
    // The engine runs at real speed, [ahead] ms off the group.
    var ahead = 0;
    final clock = Timer.periodic(
      const Duration(milliseconds: 10),
      (_) => r.engine.tick(Duration(milliseconds: 10000 + (_now() - anchor) + ahead)),
    );
    await _wait(1200); // past the post-start settle window
    r.engine.speeds.clear();
    ahead = 150; // ahead of the group: slow down (clamped to 0.97)
    await _wait(2100);
    expect(r.engine.speeds, contains(0.97));
    ahead = 10; // back in step (inside the 40 ms deadband): normal speed
    await _wait(2100);
    expect(r.engine.speeds.last, 1.0);
    clock.cancel();
    expect(r.c.read(groupProvider).drift, isNotNull);
    await r.dispose();
  });
}
