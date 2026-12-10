// RealtimeClient against a scripted socket: hello, welcome, clock probes, forwarding,
// reconnect with backoff and the idle watchdog. Runs in the widget tester's fake time.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/realtime/protocol.dart';
import 'package:mesic/core/realtime/realtime_client.dart';

class FakeSocket implements WsSocket {
  final _in = StreamController<Object?>();
  final sent = <Map<String, dynamic>>[];
  bool closed = false;

  @override
  Stream<Object?> get frames => _in.stream;

  @override
  void send(String text) => sent.add(jsonDecode(text) as Map<String, dynamic>);

  @override
  Future<void> close() async {
    closed = true;
    if (!_in.isClosed) unawaited(_in.close());
  }

  void serve(Map<String, Object?> msg) => _in.add(jsonEncode(msg));

  /// The server hangs up.
  void drop() => _in.close();

  Iterable<String> get types => sent.map((m) => m['type'] as String);
}

void main() {
  test('reconnect delay doubles up to 30 s with ±20 % jitter', () {
    Duration d(int attempt, double r) => reconnectDelay(attempt, random: _Fixed(r));
    expect(d(1, 0.5), const Duration(seconds: 1));
    expect(d(2, 0.5), const Duration(seconds: 2));
    expect(d(3, 0.5), const Duration(seconds: 4));
    expect(d(10, 0.5), const Duration(seconds: 30));
    expect(d(1, 0), const Duration(milliseconds: 800));
    expect(d(1, 1), const Duration(milliseconds: 1200));
  });

  testWidgets('hello, welcome, probes, messages, reconnect', (tester) async {
    var now = 1000000;
    final sockets = <FakeSocket>[];
    final urls = <Uri>[];
    final client = RealtimeClient(
      url: () async => Uri.parse('ws://music.test/api/v1/ws?token=t'),
      connector: (u) async {
        urls.add(u);
        final s = FakeSocket();
        sockets.add(s);
        return s;
      },
      deviceName: 'Mesic on Linux',
      platform: 'linux',
      now: () => now,
      backoff: (attempt) => Duration(seconds: attempt),
    );
    final states = <RealtimeStatus>[];
    final msgs = <ServerMsg>[];
    final subs = [client.states.listen((s) => states.add(s.status)), client.messages.listen(msgs.add)];

    Future<void> advance(Duration d) async {
      now += d.inMilliseconds;
      await tester.pump(d);
    }

    client.start();
    await tester.pump();
    expect(sockets, hasLength(1));
    expect(urls.single.queryParameters['token'], 't');
    final s1 = sockets.single;
    expect(s1.sent.single, {'type': 'hello', 'version': 1, 'device_name': 'Mesic on Linux', 'platform': 'linux'});
    expect(client.connected, isFalse);
    expect(client.send(const GroupLeaveMsg()), isFalse, reason: 'nothing goes out before Welcome');

    s1.serve({'type': 'welcome', 'version': 1, 'device_id': 'dev1', 'server_time_ms': now + 5000});
    await tester.pump();
    expect(client.connected, isTrue);
    expect(client.deviceId, 'dev1');
    expect(msgs.single, isA<WelcomeMsg>());
    // The first clock probe goes out at once.
    expect(s1.types.last, 'time_sync');
    final t0 = s1.sent.last['t0'] as int;

    // The reply is consumed internally and moves the clock.
    now += 20;
    s1.serve({'type': 'time_sync', 't0': t0, 't1': t0 + 5010});
    await tester.pump();
    expect(client.state.clockKnown, isTrue);
    expect(client.state.offsetMs, 5000);
    expect(client.serverNow(), now + 5000);
    expect(msgs.whereType<TimeSyncReply>(), isEmpty);

    // A burst of probesUsed probes, then quiet until the next 30 s window.
    await advance(const Duration(seconds: 10));
    expect(s1.types.where((t) => t == 'time_sync'), hasLength(5));
    s1.serve({'type': 'devices', 'devices': <Object>[]}); // keeps the link alive
    await advance(const Duration(seconds: 21));
    expect(s1.types.where((t) => t == 'time_sync').length, greaterThan(5));

    expect(client.send(const GroupAddMsg(7)), isTrue);
    expect(s1.sent.last, {'type': 'group_add', 'track_id': 7});

    // The server hangs up: wait 1 s (attempt 1), reconnect, hello again.
    s1.drop();
    await tester.pump();
    expect(client.state.status, RealtimeStatus.waiting);
    expect(client.state.attempt, 1);
    expect(client.send(const GroupLeaveMsg()), isFalse);
    await advance(const Duration(milliseconds: 999));
    expect(sockets, hasLength(1));
    await advance(const Duration(milliseconds: 2));
    expect(sockets, hasLength(2));
    final s2 = sockets.last;
    expect(s2.types, ['hello']);
    s2.serve({'type': 'welcome', 'version': 1, 'device_id': 'dev1', 'server_time_ms': now});
    await tester.pump();
    expect(client.connected, isTrue);
    expect(client.state.attempt, 0, reason: 'backoff resets after a good connection');

    // Silence for longer than the idle timeout: the link is considered dead.
    s2.sent.clear();
    for (var i = 0; i < 47; i++) {
      await advance(const Duration(seconds: 1));
    }
    expect(s2.closed, isTrue);
    expect(states, contains(RealtimeStatus.waiting));
    await advance(const Duration(seconds: 2));
    expect(sockets, hasLength(3));

    for (final s in subs) {
      unawaited(s.cancel());
    }
    unawaited(client.dispose());
    await tester.pump(const Duration(seconds: 60));
    expect(sockets, hasLength(3), reason: 'no reconnects after dispose');
  });

  testWidgets('a failing connect backs off and retries', (tester) async {
    var calls = 0;
    final client = RealtimeClient(
      url: () async => Uri.parse('ws://x/ws'),
      connector: (u) async {
        calls++;
        throw const SocketExceptionLike();
      },
      deviceName: 'd',
      platform: 'linux',
      backoff: (attempt) => Duration(seconds: attempt),
    );
    client.start();
    await tester.pump();
    expect(calls, 1);
    expect(client.state.status, RealtimeStatus.waiting);
    await tester.pump(const Duration(seconds: 1));
    expect(calls, 2);
    expect(client.state.attempt, 2);
    await tester.pump(const Duration(seconds: 2));
    expect(calls, 3);
    client.reconnectNow();
    await tester.pump();
    expect(calls, 4, reason: 'reconnectNow skips the wait');
    unawaited(client.dispose());
    await tester.pump(const Duration(seconds: 30));
    expect(calls, 4);
  });
}

class SocketExceptionLike implements Exception {
  const SocketExceptionLike();
}

class _Fixed implements math.Random {
  _Fixed(this.v);
  final double v;
  @override
  double nextDouble() => v;
  @override
  int nextInt(int max) => 0;
  @override
  bool nextBool() => false;
}
