import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/api/api_error.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/player/player_controller.dart';
import 'package:mesic/core/player/quality.dart';

import '../helpers.dart';

class Rig {
  Rig({this.allowOriginal = true, MemoryQueueStore? store}) : store = store ?? MemoryQueueStore() {
    controller = PlayerController(
      engine: engine,
      resolveStreamUrl: (t, tier) async {
        signed.add((t.id, tier));
        if (tier == Tier.original && !allowOriginal) throw const ForbiddenException(serverMessage: 'disabled');
        final exp = now.millisecondsSinceEpoch ~/ 1000 + 600;
        return StreamUrl(url: 'http://s/api/v1/stream/${t.id}?tier=${tier.wire}&exp=$exp', expiresAt: exp);
      },
      reportPlay: (r) async => reports.add(r),
      store: this.store,
      clock: () => now,
    );
  }

  final engine = FakeEngine();
  final MemoryQueueStore store;
  final bool allowOriginal;
  final signed = <(int, Tier)>[];

  /// What was signed for track [id] (the player also signs its neighbours ahead).
  List<(int, Tier)> signedOf(int id) => [
    for (final x in signed)
      if (x.$1 == id) x,
  ];
  final reports = <PlayReport>[];
  DateTime now = DateTime(2026, 1, 1, 12);
  late final PlayerController controller;

  String get loadedTier => engine.loads.last.source.url.queryParameters['tier']!;
}

Future<void> settle() => Future<void>.delayed(Duration.zero).then((_) => Future<void>.delayed(Duration.zero));

void main() {
  final tracks = [for (var i = 1; i <= 3; i++) track(i, durationMs: 180000)];

  test('playTracks signs the chosen tier and starts playing', () async {
    final r = Rig();
    await r.controller.playTracks(tracks, start: 1);
    expect(r.signed.first, (2, Tier.high));
    expect(r.engine.loads.single.position, Duration.zero);
    expect(r.engine.isPlaying, isTrue);
    final s = r.controller.state;
    expect(s.track!.id, 2);
    expect(s.playing, isTrue);
    expect(s.quality!.tier, Tier.high);
    expect(s.quality!.badge, 'AUTO · HIGH');
  });

  test('changing the tier mid-track swaps the stream at the same position', () async {
    final r = Rig();
    await r.controller.playTracks(tracks);
    r.engine.tick(const Duration(seconds: 42));
    await r.controller.setTier(TierChoice.normal);
    expect(r.engine.loads, hasLength(2));
    expect(r.loadedTier, 'normal');
    expect(r.engine.loads.last.position, const Duration(seconds: 42));
    expect(r.engine.isPlaying, isTrue);
    expect(r.controller.state.quality!.tier, Tier.normal);
    expect(r.controller.state.quality!.kbps, 160);
    expect(r.reports, isEmpty, reason: 'a quality swap is not a new play');
  });

  test('mobile data uses its own preference', () async {
    final r = Rig();
    await r.controller.setQualityPrefs(const QualityPrefs(wifi: TierChoice.high, mobile: TierChoice.low));
    await r.controller.playTracks(tracks);
    r.engine.tick(const Duration(seconds: 10));
    await r.controller.setNetwork(NetworkKind.mobile);
    expect(r.loadedTier, 'low');
    expect(r.engine.loads.last.position, const Duration(seconds: 10));
  });

  test('original refused by the server falls back to High and is remembered', () async {
    final r = Rig(allowOriginal: false);
    await r.controller.setTier(TierChoice.original);
    await r.controller.playTracks(tracks);
    expect(r.signedOf(1), [(1, Tier.original), (1, Tier.high)]);
    expect(r.loadedTier, 'high');
    final s = r.controller.state;
    expect(s.originalAllowed, isFalse);
    expect(s.quality!.fellBack, isTrue);
    await r.controller.next();
    expect(r.signedOf(2), [(2, Tier.high)], reason: 'no second attempt at original');
  });

  test('resuming after the signed URL expired re-signs and resumes in place', () async {
    final r = Rig();
    await r.controller.playTracks(tracks);
    r.engine.tick(const Duration(seconds: 70));
    await r.controller.pause();
    r.now = r.now.add(const Duration(minutes: 11));
    await r.controller.play();
    expect(r.signedOf(1), hasLength(2));
    expect(r.engine.loads.last.position, const Duration(seconds: 70));
    expect(r.engine.isPlaying, isTrue);
  });

  test('a still-valid URL resumes without re-signing', () async {
    final r = Rig();
    await r.controller.playTracks(tracks);
    await r.controller.pause();
    r.now = r.now.add(const Duration(minutes: 2));
    await r.controller.play();
    expect(r.signedOf(1), hasLength(1));
    expect(r.engine.loads, hasLength(1));
  });

  test('the next track is preloaded near the end and taken over gaplessly', () async {
    final r = Rig();
    await r.controller.playTracks(tracks);
    r.engine.dur = const Duration(minutes: 3);
    r.engine.tick(const Duration(seconds: 150));
    await settle();
    expect(r.engine.next, isNotNull);
    final nextKey = r.engine.next!.key;
    // Listened long enough to count as a play.
    for (var s = 151; s <= 180; s++) {
      r.engine.tick(Duration(seconds: s));
    }
    r.engine.advancedCtl.add(nextKey);
    await settle();
    expect(r.controller.state.track!.id, 2);
    expect(r.engine.loads, hasLength(1), reason: 'the engine moved on by itself');
    expect(r.reports.single.skipped, isFalse);
  });

  test('previous restarts the track after 3 seconds, otherwise goes back', () async {
    final r = Rig();
    await r.controller.playTracks(tracks, start: 1);
    r.engine.tick(const Duration(seconds: 20));
    await settle();
    await r.controller.previous();
    expect(r.controller.state.track!.id, 2);
    expect(r.engine.pos, Duration.zero);
    r.engine.tick(const Duration(seconds: 1));
    await settle();
    await r.controller.previous();
    expect(r.controller.state.track!.id, 1);
  });

  test('when the queue ends without autoplay, playback stops on the last track', () async {
    final r = Rig();
    r.controller.autoplay = false;
    await r.controller.playTracks(tracks, start: 2);
    r.engine.completedCtl.add(null);
    await settle();
    expect(r.controller.state.playing, isFalse);
    expect(r.controller.state.ended, isTrue);
    expect(r.controller.state.track!.id, 3);
  });

  test('queue and position survive a restart; play resumes there', () async {
    final store = MemoryQueueStore();
    final a = Rig(store: store);
    await a.controller.playTracks(tracks, start: 1);
    a.engine.tick(const Duration(seconds: 33));
    await a.controller.pause();
    await a.controller.dispose();

    final b = Rig(store: store);
    expect(b.controller.state.track!.id, 2);
    expect(b.controller.position, const Duration(seconds: 33));
    expect(b.engine.loads, isEmpty, reason: 'nothing loads until the user presses play');
    await b.controller.play();
    expect(b.engine.loads.single.position, const Duration(seconds: 33));
  });

  test('ReplayGain attenuates the engine volume', () async {
    final r = Rig();
    await r.controller.playTracks(tracks); // gain -3.5 dB
    expect(r.engine.volume, closeTo(0.668, 0.01));
    r.controller.normalize = false;
    await r.controller.setVolume(0.5);
    expect(r.engine.volume, 0.5);
  });

  test('engine errors re-sign twice, then surface', () async {
    final r = Rig();
    await r.controller.playTracks(tracks);
    for (var i = 0; i < 2; i++) {
      r.engine.errorCtl.add('403');
      await settle();
    }
    expect(r.engine.loads, hasLength(3));
    expect(r.controller.state.error, isNull);
    r.engine.errorCtl.add('still broken');
    await settle();
    expect(r.controller.state.error, 'still broken');
    expect(r.controller.state.playing, isFalse);
  });

  group('quick skips and swaps', () {
    test('the next song is signed ahead, so a skip asks the server nothing', () async {
      final r = Rig();
      await r.controller.playTracks(tracks);
      await settle();
      expect(r.signedOf(2), [(2, Tier.high)], reason: 'signed in the background');
      await r.controller.next();
      expect(r.signedOf(2), hasLength(1));
      expect(r.engine.loads.last.source.url.path, '/api/v1/stream/2');
    });

    test('a skip near the end goes straight into the preloaded song', () async {
      final r = Rig();
      r.engine.dur = const Duration(minutes: 3);
      await r.controller.playTracks(tracks);
      for (var sec = 0; sec <= 150; sec++) {
        r.engine.tick(Duration(seconds: sec));
      }
      await settle();
      expect(r.engine.next?.key, isNotNull, reason: 'preloaded within the last 45 s');
      await r.controller.next();
      await settle();
      expect(r.engine.skips, hasLength(1));
      expect(r.engine.loads, hasLength(1), reason: 'no reload');
      expect(r.controller.state.track!.id, 2);
      expect(r.reports.single.trackId, 1);
      expect(r.reports.single.skipped, isFalse, reason: '150 s heard is a play');
    });

    test('a stored URL that has run out is signed again', () async {
      final r = Rig();
      await r.controller.playTracks(tracks);
      await settle();
      r.now = r.now.add(const Duration(minutes: 9, seconds: 40));
      await r.controller.next();
      expect(r.signedOf(2), hasLength(2));
    });

    test('a quality change swaps seamlessly when the engine can', () async {
      final r = Rig();
      r.engine.canSwap = true;
      await r.controller.playTracks(tracks);
      r.engine.tick(const Duration(seconds: 42));
      await r.controller.setTier(TierChoice.normal);
      await settle();
      expect(r.engine.swaps.single.url.queryParameters['tier'], 'normal');
      expect(r.engine.loads, hasLength(1), reason: 'no reload, no gap');
      expect(r.controller.state.quality!.tier, Tier.normal);
      expect(r.controller.state.buffering, isFalse);
      expect(r.controller.state.switching, isFalse);
    });
  });
}
