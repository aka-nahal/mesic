// Group playback sync against a scripted server: scheduled start (kept across repeated
// states), late join at the group's position, and the ±3 % drift-rate correction.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/api/mesic_api.dart';
import 'package:mesic/core/auth/session.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/player/engine.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/realtime/realtime_providers.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/storage/session_store.dart';
import 'package:mesic/features/social/group/group_controller.dart';
import 'package:mesic/features/social/group/group_rules.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers.dart';

class SpeedEngine extends FakeEngine {
  final speeds = <double>[];
  @override
  Future<void> setSpeed(double speed) async => speeds.add(speed);
}

/// Logs loads, seeks and plays in order; a seek before the first play after a load would
/// make mpv reload the stream from the start.
class LogEngine extends SpeedEngine {
  final log = <String>[];
  @override
  Future<void> load(EngineSource current, {Duration position = Duration.zero, EngineSource? next}) async {
    log.add('load');
    await super.load(current, position: position, next: next);
  }

  @override
  Future<void> seek(Duration position) async {
    log.add('seek');
    await super.seek(position);
  }

  @override
  Future<void> play() async {
    log.add('play');
    await super.play();
  }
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

const _recap = {
  'code': 'ABC123',
  'tracks_played': [1],
  'contributors': <Object>[],
  'started_at': 1,
  'ended_at': 2,
};

class Rig {
  Rig([SpeedEngine? engine]) : engine = engine ?? SpeedEngine();
  late final ProviderContainer c;
  final SpeedEngine engine;
  final socket = _Socket();
  late final RealtimeClient client;
  late final FakeAdapter adapter;
  Json joinState = const {};

  Future<void> start({Map<String, Object> prefsValues = const {}}) async {
    SharedPreferences.setMockInitialValues(prefsValues);
    final prefs = await SharedPreferences.getInstance();
    adapter = FakeAdapter({
      'POST auth/login': (r) => (
        200,
        {
          ...tokensJson(access: 'a2', refresh: 'r2'),
          'user': {'id': 2, 'username': 'robin', 'role': 'user'},
        },
      ),
      'POST auth/logout': (r) => (204, null),
      'POST group/ABC123/leave': (r) => (200, {'ok': true}),
      'GET group/ABC123/recap': (r) => (200, _recap),
      'POST group/ABC123/end': (r) => (200, _recap),
      'GET tracks/1': (r) => (200, trackJson(1, durationMs: 180000)),
      for (final id in [5, 6])
        'GET tracks/$id/stream-url': (r) => (200, {'url': '/api/v1/stream/$id?sig=x', 'expires_at': 4102444800}),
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
        // One socket per signed-in session, as in the app.
        realtimeClientProvider.overrideWith(
          (ref) => ref.watch(sessionProvider.select((s) => s.api)) == null ? null : client,
        ),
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

  test('a late join loads at the group offset and does not seek before the source plays', () async {
    final engine = LogEngine();
    final r = Rig(engine);
    await r.start();
    r.joinState = _state(positionMs: 10000, serverTimeMs: _now() - 5000);
    await r.join();
    await _wait(200);
    expect(engine.isPlaying, isTrue);
    expect(engine.loads.single.position.inMilliseconds, closeTo(15000, 400));
    final first = engine.log.indexOf('load');
    expect(engine.log.sublist(first, engine.log.indexOf('play', first)), isNot(contains('seek')));
    // The source came up 3 s behind (slow open): the follow-up check catches it quickly.
    engine.tick(Duration(milliseconds: engine.pos.inMilliseconds - 3000));
    await _wait(lateSettleMs + 300);
    expect(engine.log.last, 'seek');
    expect(engine.pos.inMilliseconds, closeTo(15000 + lateSettleMs + 300, 400));
    await r.dispose();
  });

  test('drift is measured on the live engine position, not the 200 ms player copy', () async {
    final r = Rig();
    await r.start();
    final anchor = _now() - 5000;
    r.joinState = _state(positionMs: 10000, serverTimeMs: anchor);
    await r.join();
    // The engine is exactly in step; its position stream only reports every 200 ms.
    final exact = Timer.periodic(
      const Duration(milliseconds: 5),
      (_) => r.engine.pos = Duration(milliseconds: 10000 + (_now() - anchor)),
    );
    final coarse = Timer.periodic(const Duration(milliseconds: 200), (_) => r.engine.positionCtl.add(r.engine.pos));
    await _wait(1200);
    r.engine.speeds.clear();
    await _wait(4300);
    exact.cancel();
    coarse.cancel();
    expect(r.engine.speeds.where((s) => s != 1.0), isEmpty);
    expect(r.c.read(groupProvider).drift!.abs(), lessThan(deadbandMs));
    await r.dispose();
  });

  test('sign-out drops the session: no rejoin, no saved code, no queue put back', () async {
    final r = Rig();
    await r.start();
    final player = r.c.read(playerControllerProvider);
    await player.playTracks([track(5), track(6)]);
    r.joinState = _state(positionMs: 0, serverTimeMs: _now(), state: 'paused');
    await r.join();
    await _wait(100);
    final prefs = r.c.read(sharedPreferencesProvider);
    expect(prefs.getJson(PrefKeys.groupSession)?['code'], 'ABC123');
    expect(r.c.read(playbackRemoteProvider), isNotNull);

    await r.c.read(sessionProvider.notifier).logout();
    await _wait(100);
    expect(r.c.read(groupProvider).inSession, isFalse);
    expect(prefs.getJson(PrefKeys.groupSession), isNull);
    expect(r.c.read(playbackRemoteProvider), isNull);

    // The next account signs in: it doesn't join the old code, and the first user's queue
    // never shows up in its player.
    await r.c.read(sessionProvider.notifier).login(Uri.parse('http://music.test/'), 'robin', 'pw');
    await _wait(200);
    expect(r.adapter.count('POST group/ABC123/join'), 1);
    expect(r.c.read(groupProvider).inSession, isFalse);
    expect(r.c.read(playerProvider).queue.map((e) => e.track.id), isNot(contains(5)));
    await r.dispose();
  });

  test("another account's saved session code is not rejoined after a restart", () async {
    final r = Rig();
    await r.start(
      prefsValues: {
        PrefKeys.groupSession: jsonEncode({'code': 'ABC123', 'account': 'http://music.test/#2'}),
      },
    );
    r.joinState = _state(positionMs: 0, serverTimeMs: _now(), state: 'paused');
    await _wait(200);
    expect(r.adapter.count('POST group/ABC123/join'), 0);
    expect(r.c.read(sharedPreferencesProvider).getJson(PrefKeys.groupSession), isNull);
    await r.dispose();
  });

  test('the sleep timer silences this device in a group, and the next state does not resume it', () async {
    final r = Rig();
    await r.start();
    r.joinState = _state(positionMs: 10000, serverTimeMs: _now() - 1000);
    await r.join();
    await _wait(200);
    expect(r.engine.isPlaying, isTrue);
    r.c.read(playerControllerProvider).sleepFade = Duration.zero;
    r.c.read(playerProvider.notifier).setSleepTimer(const Duration(milliseconds: 100));
    await _wait(300);
    expect(r.c.read(groupProvider).localPaused, isTrue);
    expect(r.engine.isPlaying, isFalse);
    // The group goes on: a new state (e.g. the next song) must not start this device again.
    r.socket.serve({'type': 'group', 'state': _state(positionMs: 0, serverTimeMs: _now())});
    await _wait(300);
    expect(r.engine.isPlaying, isFalse);
    await r.dispose();
  });

  test('a host who leaves still gets the recap; a host who ends reads "You ended…"', () async {
    final r = Rig();
    await r.start();
    r.joinState = _state(positionMs: 0, serverTimeMs: _now(), state: 'paused');
    await r.join();
    await _wait(100);
    await r.c.read(groupProvider.notifier).leave();
    expect(r.adapter.count('GET group/ABC123/recap'), 1);
    expect(r.c.read(groupProvider).recap?.tracksPlayed, [1]);
    r.c.read(groupProvider.notifier).dismiss();

    await r.join();
    await _wait(100);
    await r.c.read(groupProvider.notifier).endForEveryone();
    expect(r.c.read(groupProvider).ended, 'ended_by_you');
    expect(endedText(r.c.read(groupProvider).ended!), 'You ended the session');
    await r.dispose();
  });

  test('playing a list in a session queues it from the picked track on, paced, up to the limit', () async {
    final r = Rig();
    await r.start();
    r.joinState = _state(positionMs: 0, serverTimeMs: _now(), state: 'paused');
    await r.join();
    await _wait(100);
    final tracks = [for (var i = 1; i <= 12; i++) track(100 + i)];
    final ok = await r.c.read(playbackRemoteProvider)!.playTracks(tracks, start: 2);
    expect(ok, isTrue);
    List<Object?> adds() => [
      for (final m in r.socket.sent)
        if (m['type'] == 'group_add') m['track_id'],
    ];
    await _wait(50);
    expect(adds(), hasLength(groupAddBurst), reason: 'a burst, then paced under the rate limit');
    await _wait(700);
    expect(adds(), [for (var i = 3; i <= 12; i++) 100 + i]);

    // A member (not the host) with 9 of 10 songs queued gets one more in, and is told.
    final notices = <String>[];
    final sub = r.c.read(groupProvider.notifier).notices.listen(notices.add);
    final st = _state(positionMs: 0, serverTimeMs: _now(), state: 'paused');
    st['members'] = [
      for (final m in (st['members'] as List).cast<Map<String, Object?>>()) {...m, 'is_host': m['id'] != 'u1'},
    ];
    st['queue'] = [
      for (var i = 0; i < 9; i++)
        {'item_id': 'q$i', 'track_id': 1, 'added_by': 'u1', 'added_by_name': 'admin', 'votes': 0, 'duration_ms': 1000},
    ];
    r.socket.serve({'type': 'group', 'state': st});
    await _wait(100);
    expect(r.c.read(groupProvider.notifier).queueRoom(), 1);
    final before = adds().length;
    r.c.read(groupProvider.notifier).addAll(tracks);
    await _wait(50);
    expect(adds().length, before + 1);
    expect(notices.last, 'Added 1 of 12 songs to the group queue');
    await sub.cancel();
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
