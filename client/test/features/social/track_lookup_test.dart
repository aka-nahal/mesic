// TrackLookup: shared, cached, failure-tolerant track metadata for Connect and group sessions.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/realtime/realtime_providers.dart';

import '../../helpers.dart';

void main() {
  test('completes, caches and shares one request per track', () async {
    var calls = 0;
    final gate = Completer<void>();
    final lookup = TrackLookup((id) async {
      calls++;
      await gate.future;
      return track(id);
    });
    final a = lookup.get(1);
    final b = lookup.get(1);
    gate.complete();
    expect((await a)?.id, 1);
    expect((await b)?.id, 1);
    expect(calls, 1);
    expect(lookup.peek(1)?.title, 'Track 1');
    expect((await lookup.get(1))?.id, 1);
    expect(calls, 1, reason: 'cached');
  });

  test('a failed fetch gives null and can be retried', () async {
    var fail = true;
    final lookup = TrackLookup((id) async {
      if (fail) throw StateError('403');
      return track(id);
    });
    expect(await lookup.get(5).timeout(const Duration(seconds: 2)), isNull);
    fail = false;
    expect((await lookup.get(5).timeout(const Duration(seconds: 2)))?.id, 5);
  });

  test('many keeps order, drops failures and uses the override', () async {
    final lookup = TrackLookup((id) async => throw StateError('use via'));
    final got = await lookup
        .many([3, 1, 2, 9], via: (id) async => id == 9 ? throw StateError('gone') : track(id))
        .timeout(const Duration(seconds: 2));
    expect(got.map((Track t) => t.id), [3, 1, 2]);
  });
}
