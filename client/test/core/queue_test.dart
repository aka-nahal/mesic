import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/player/queue.dart';

import '../helpers.dart';

List<int> ids(PlayQueue q) => [for (final e in q.items) e.track.id];

void main() {
  PlayQueue queueOf(int n, {int start = 0}) =>
      PlayQueue()..setTracks([for (var i = 1; i <= n; i++) track(i)], start: start);

  test('advance honours repeat modes', () {
    final q = queueOf(3, start: 2);
    expect(q.advance(auto: true), isFalse);
    q.repeat = QueueRepeat.all;
    expect(q.advance(auto: true), isTrue);
    expect(q.current!.id, 1);
    q.repeat = QueueRepeat.one;
    expect(q.nextIndex(auto: true), 0, reason: 'repeat-one replays on natural end');
    expect(q.nextIndex(auto: false), 1, reason: 'Next still skips');
  });

  test('back wraps only with repeat all', () {
    final q = queueOf(3);
    q.back();
    expect(q.index, 0);
    q.repeat = QueueRepeat.all;
    q.back();
    expect(q.index, 2);
  });

  test('play next inserts after the current track, enqueue goes after the queued songs', () {
    final q = queueOf(3, start: 1);
    q.playNext([track(10), track(11)]);
    q.enqueue([track(20)]);
    expect(ids(q), [1, 2, 10, 11, 20, 3]);
    expect(q.current!.id, 2);
    expect(q.upcoming!.id, 10);
  });

  test('move and remove keep the current track', () {
    final q = queueOf(5, start: 2); // current = 3
    q.move(4, 0);
    expect(ids(q), [5, 1, 2, 3, 4]);
    expect(q.current!.id, 3);
    q.remove(0);
    expect(ids(q), [1, 2, 3, 4]);
    expect(q.current!.id, 3);
    q.remove(2); // removing the current track selects the one after it
    expect(q.current!.id, 4);
  });

  test('shuffle keeps the current track first and unshuffle restores the order', () {
    final q = queueOf(6, start: 3); // current = 4
    var n = 0;
    q.setShuffle(true, random: () => (n++ * 0.37) % 1);
    expect(q.shuffled, isTrue);
    expect(q.items.first.track.id, 4);
    expect(q.index, 0);
    expect(ids(q).toSet(), {1, 2, 3, 4, 5, 6});
    q.enqueue([track(7)]);
    q.setShuffle(false);
    expect(ids(q), [1, 2, 3, 4, 7, 5, 6], reason: 'queued songs stay right after the current track');
    expect(q.current!.id, 4);
  });

  test('play next while shuffled also lands next in the original order', () {
    final q = queueOf(4, start: 1); // current = 2
    q.setShuffle(true, random: () => 0.5);
    q.playNext([track(9)]);
    expect(q.upcoming!.id, 9);
    q.setShuffle(false);
    expect(ids(q), [1, 2, 9, 3, 4]);
  });

  test('json round trip keeps order, index, repeat and shuffle', () {
    final q = queueOf(4, start: 2)..repeat = QueueRepeat.all;
    q.setShuffle(true, random: () => 0.9);
    final r = PlayQueue.fromJson(q.toJson());
    expect(ids(r), ids(q));
    expect(r.index, q.index);
    expect(r.repeat, QueueRepeat.all);
    expect(r.shuffled, isTrue);
    r.setShuffle(false);
    expect(ids(r), [1, 2, 3, 4]);
    expect(r.current!.id, 3);
  });
}
