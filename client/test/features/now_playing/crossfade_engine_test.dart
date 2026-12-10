// The two-deck engine: plain gapless pass-through with crossfade off; with it on, the next
// song is preloaded silently on the other deck and blended in before the end.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/player/engine.dart';

import '../../helpers.dart';

EngineSource src(int key) => EngineSource(key: key, url: Uri.parse('http://s/$key'));

Future<void> settle() async {
  for (var i = 0; i < 4; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late FakeEngine a;
  late FakeEngine b;
  late CrossfadeEngine e;
  var created = 0;

  setUp(() {
    a = FakeEngine();
    b = FakeEngine();
    created = 0;
    e = CrossfadeEngine(
      a,
      createDeck: () {
        created++;
        return b;
      },
      tick: const Duration(milliseconds: 5),
    );
  });

  test('crossfade off: one deck, gapless next goes to its playlist', () async {
    await e.load(src(1));
    await e.setNext(src(2));
    expect(a.next?.key, 2);
    expect(created, 0, reason: 'the second deck is only made when needed');
  });

  test('crossfade on: the next song waits silently on the other deck, then blends in', () async {
    e.crossfade = const Duration(seconds: 6);
    final advanced = <int>[];
    final sub = e.advancedStream.listen(advanced.add);
    await e.load(src(1));
    await e.setVolume(0.8);
    await e.setNext(src(2));
    expect(a.next, isNull, reason: 'no gapless join while crossfading');
    expect(b.current?.key, 2);
    expect(b.volume, 0);
    expect(b.isPlaying, isFalse);

    a.dur = const Duration(minutes: 3);
    await a.play();
    a.tick(const Duration(minutes: 2, seconds: 50)); // 10 s left: not yet
    await settle();
    expect(e.fading, isFalse);
    a.tick(const Duration(minutes: 2, seconds: 55)); // 5 s left
    await settle();
    expect(e.fading, isTrue);
    expect(b.isPlaying, isTrue);
    expect(advanced, [2]);

    // Only the new (active) deck's events reach the controller now.
    final ticks = <Duration>[];
    final psub = e.positionStream.listen(ticks.add);
    a.tick(const Duration(minutes: 2, seconds: 56));
    b.tick(const Duration(seconds: 1));
    await settle();
    expect(ticks, [const Duration(seconds: 1)]);

    // Pausing ends the overlap at once: the old deck stops, the new one is at full volume.
    await e.pause();
    expect(e.fading, isFalse);
    expect(a.current, isNull);
    expect(b.volume, 0.8);
    await sub.cancel();
    await psub.cancel();
  });

  test('the old deck completing during a fade is not reported', () async {
    e.crossfade = const Duration(seconds: 6);
    var completed = 0;
    final sub = e.completedStream.listen((_) => completed++);
    await e.load(src(1));
    await e.setNext(src(2));
    a.dur = const Duration(minutes: 3);
    await a.play();
    a.tick(const Duration(minutes: 2, seconds: 57));
    await settle();
    a.completedCtl.add(null);
    await settle();
    expect(completed, 0);
    await sub.cancel();
  });

  test('the ramp finishes with the incoming deck at full volume', () async {
    e.crossfade = const Duration(seconds: 1);
    await e.load(src(1));
    await e.setNext(src(2));
    a.dur = const Duration(seconds: 10);
    await a.play();
    a.tick(const Duration(milliseconds: 9600)); // 400 ms left: a short fade
    await Future<void>.delayed(const Duration(milliseconds: 600));
    await settle();
    expect(e.fading, isFalse);
    expect(b.volume, 1);
    expect(a.current, isNull);
  });

  test('turning crossfade off hands the waiting song back to gapless', () async {
    e.crossfade = const Duration(seconds: 4);
    await e.load(src(1));
    await e.setNext(src(2));
    expect(b.current?.key, 2);
    e.crossfade = Duration.zero;
    await settle();
    expect(a.next?.key, 2);
    expect(b.current, isNull);
  });

  test('a new load cancels everything pending', () async {
    e.crossfade = const Duration(seconds: 4);
    await e.load(src(1));
    await e.setNext(src(2));
    await e.load(src(3));
    expect(a.current?.key, 3);
    expect(b.current, isNull);
    unawaited(e.dispose());
  });
}
