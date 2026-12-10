// Connect against a scripted server: a transfer away must stick (the old device must not
// republish after the server's Pause), and a takeover publishes only once its queue is loaded.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/api/mesic_api.dart';
import 'package:mesic/core/auth/session.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/realtime/connect.dart';
import 'package:mesic/core/realtime/realtime_providers.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers.dart';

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
  List<Map<String, dynamic>> of(String type) => [
    for (final m in sent)
      if (m['type'] == type) m,
  ];
}

int _now() => DateTime.now().millisecondsSinceEpoch;
Future<void> _wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

Map<String, Object?> _devices(String active) => {
  'type': 'devices',
  'devices': [
    {'id': 'A', 'name': 'Laptop', 'platform': 'linux', 'active': active == 'A'},
    {'id': 'B', 'name': 'Phone', 'platform': 'android', 'active': active == 'B'},
  ],
};

Map<String, Object?> _playback(String device, {String state = 'playing', int positionMs = 0}) => {
  'type': 'playback',
  'state': {
    'track_id': 1,
    'state': state,
    'position_ms': positionMs,
    'server_time_ms': _now(),
    'queue': [1, 2],
    'device_id': device,
    'volume': 1.0,
  },
};

class _Rig {
  late final ProviderContainer c;
  final engine = FakeEngine();
  final socket = _Socket();
  late final RealtimeClient client;

  Future<void> start() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final adapter = FakeAdapter({
      'GET me': (r) => (200, {'id': 1, 'username': 'admin', 'role': 'admin'}),
      'GET devices': (r) => (200, <Object>[]),
      for (final id in [1, 2]) ...{
        'GET tracks/$id': (r) => (200, trackJson(id)),
        'GET tracks/$id/stream-url': (r) => (200, {'url': '/api/v1/stream/$id?sig=x', 'expires_at': 4102444800}),
      },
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
    c.read(connectProvider);
    socket.serve({'type': 'welcome', 'version': 1, 'device_id': 'A', 'server_time_ms': _now()});
    await _wait(50);
    socket.serve(_devices('A'));
    await _wait(20);
  }

  Future<void> dispose() async {
    c.dispose();
    await client.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('after a transfer away the old device does not publish its pause', () async {
    final r = _Rig();
    await r.start();
    // A plays locally and publishes.
    await r.c.read(playerControllerProvider).playTracks([track(1), track(2)]);
    await _wait(700);
    expect(r.socket.of('update_playback'), isNotEmpty);
    final before = r.socket.of('update_playback').length;

    // Another device transfers playback to B: the server sends A a Pause, then the new state.
    r.socket.serve({
      'type': 'command',
      'from_device': 'B',
      'command': {'type': 'pause'},
    });
    await _wait(30);
    r.socket.serve(_playback('B'));
    r.socket.serve(_devices('B'));
    await _wait(1500);

    expect(r.c.read(playerControllerProvider).state.playing, isFalse);
    expect(r.socket.of('update_playback').length, before, reason: 'A must not take playback back');
    expect(r.c.read(connectProvider).isRemote, isTrue);
    await r.dispose();
  });

  test('a pause command while still the active device is published after the hold', () async {
    final r = _Rig();
    await r.start();
    await r.c.read(playerControllerProvider).playTracks([track(1), track(2)]);
    await _wait(700);
    final before = r.socket.of('update_playback').length;
    r.socket.serve({
      'type': 'command',
      'from_device': 'B',
      'command': {'type': 'pause'},
    });
    await _wait(1500);
    final ups = r.socket.of('update_playback');
    expect(ups.length, greaterThan(before));
    expect((ups.last['state'] as Map)['state'], 'paused');
    await r.dispose();
  });

  test('transferring away from this device does not take playback back', () async {
    final r = _Rig();
    await r.start();
    await r.c.read(playerControllerProvider).playTracks([track(1), track(2)]);
    await _wait(700);
    expect(r.c.read(connectProvider.notifier).transferTo('B'), isTrue);
    final afterTransfer = r.socket.sent.length;
    await _wait(30);
    r.socket.serve(_playback('B'));
    r.socket.serve(_devices('B'));
    await _wait(1500);
    expect(r.socket.sent.skip(afterTransfer).where((m) => m['type'] == 'update_playback'), isEmpty);
    await r.dispose();
  });

  test('while another device plays, the player shows its track, state and position', () async {
    final r = _Rig();
    await r.start();
    r.socket.serve(_playback('B', positionMs: 30000));
    r.socket.serve(_devices('B'));
    await _wait(300);
    final view = r.c.read(remoteNowPlayingProvider);
    expect(view, isNotNull);
    expect(view!.playing, isTrue);
    expect(r.c.read(currentTrackProvider)?.id, 1);
    expect(r.c.read(playbackRemoteProvider)?.label, 'Playing on Phone');
    final sub = r.c.listen(playerPositionProvider, (_, _) {});
    await _wait(300);
    expect(r.c.read(playerPositionProvider).position.inMilliseconds, closeTo(30600, 400));
    sub.close();
    // Paused there: shown paused. Back on this device: the local player again.
    r.socket.serve(_playback('B', state: 'paused', positionMs: 31000));
    await _wait(100);
    expect(r.c.read(remoteNowPlayingProvider)?.playing, isFalse);
    r.socket.serve(_playback('A', state: 'paused', positionMs: 31000));
    r.socket.serve(_devices('A'));
    await _wait(300);
    expect(r.c.read(remoteNowPlayingProvider), isNull);
    await r.dispose();
  });

  test('the sleep timer pauses the device this one controls', () async {
    final r = _Rig();
    await r.start();
    r.socket.serve(_playback('B'));
    r.socket.serve(_devices('B'));
    await _wait(200);
    expect(r.c.read(connectProvider).isRemote, isTrue);
    r.c.read(playerControllerProvider).sleepFade = Duration.zero;
    r.c.read(playerProvider.notifier).setSleepTimer(const Duration(milliseconds: 50));
    await _wait(200);
    final cmds = r.socket.of('command');
    expect(cmds, hasLength(1));
    expect(cmds.single['target_device'], 'B');
    expect((cmds.single['command'] as Map)['type'], 'pause');
    await r.dispose();
  });

  test('a takeover publishes only after loading, at the transferred position', () async {
    final r = _Rig();
    await r.start();
    r.socket.serve(_playback('B', positionMs: 42000));
    r.socket.serve(_devices('B'));
    await _wait(200);
    // B transfers playback to this device.
    r.socket.serve(_playback('A', positionMs: 42000));
    r.socket.serve(_devices('A'));
    await _wait(1500);
    final ups = r.socket.of('update_playback');
    expect(ups, isNotEmpty);
    for (final u in ups) {
      expect((u['state'] as Map)['position_ms'] as int, greaterThanOrEqualTo(42000));
    }
    await r.dispose();
  });
}
