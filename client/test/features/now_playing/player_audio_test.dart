// Player behaviour added for now playing: stream descriptions from the server, Auto stepping
// down on stalls, data saver, originals known from `me`, sleep timer, speed, swaps, queue ops.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/api/api_error.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/player/engine.dart';
import 'package:mesic/core/player/player_controller.dart';
import 'package:mesic/core/player/quality.dart';
import 'package:mesic/core/player/queue.dart';

import '../../helpers.dart';

/// An engine whose loads wait for [gate] (a load still running when the user acts again).
class GatedEngine extends FakeEngine {
  Completer<void>? gate;

  @override
  Future<void> load(EngineSource current, {Duration position = Duration.zero, EngineSource? next}) async {
    await super.load(current, position: position, next: next);
    final g = gate;
    if (g != null) await g.future;
  }

  void release() {
    gate?.complete();
    gate = null;
  }
}

class Rig {
  Rig({this.allowOriginal = true, this.describe = true, FakeEngine? engine, MemoryQueueStore? store})
    : engine = engine ?? FakeEngine(),
      store = store ?? MemoryQueueStore() {
    controller =
        PlayerController(
            engine: this.engine,
            resolveStreamUrl: (t, tier) async {
              signed.add((t.id, tier));
              if (tier == Tier.original && !allowOriginal) throw const ForbiddenException(serverMessage: 'disabled');
              final exp = now.millisecondsSinceEpoch ~/ 1000 + 600;
              final url = 'http://s/api/v1/stream/${t.id}?tier=${tier.wire}&exp=$exp';
              if (!describe) return StreamUrl(url: url, expiresAt: exp);
              return tier == Tier.original
                  ? StreamUrl(
                      url: url,
                      expiresAt: exp,
                      tier: tier,
                      codec: 'FLAC',
                      bitrateKbps: 912,
                      sampleRate: 44100,
                      lossless: true,
                    )
                  : StreamUrl(
                      url: url,
                      expiresAt: exp,
                      tier: tier,
                      codec: 'AAC',
                      bitrateKbps: tier.kbps,
                      sampleRate: 48000,
                    );
            },
            reportPlay: (r) async => reports.add(r),
            store: this.store,
            clock: () => now,
          )
          ..swapFade = Duration.zero
          ..sleepFade = Duration.zero;
  }

  final FakeEngine engine;
  final MemoryQueueStore store;
  final bool allowOriginal;
  final bool describe;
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

Future<void> settle() async {
  for (var i = 0; i < 4; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  final tracks = [for (var i = 1; i <= 4; i++) track(i, durationMs: 180000)];

  test('the server describes what plays: codec, bitrate and sample rate', () async {
    final r = Rig();
    await r.controller.setTier(TierChoice.original);
    await r.controller.playTracks(tracks);
    final q = r.controller.state.quality!;
    expect(q.tier, Tier.original);
    expect(q.codec, 'FLAC');
    expect(q.kbps, 912);
    expect(q.isLossless, isTrue);
    expect(q.detail, 'Original · FLAC 44.1 kHz · 912 kbps');
    expect(q.badge, 'LOSSLESS');

    await r.controller.setTier(TierChoice.high);
    expect(r.controller.state.quality!.detail, 'High · AAC 256 kbps · 48 kHz');
  });

  test('older servers: transcodes are labelled from the tier, originals wait for the probe', () async {
    final r = Rig(describe: false);
    await r.controller.playTracks(tracks);
    expect(r.controller.state.quality!.summary, 'AAC 256 kbps');
    await r.controller.setTier(TierChoice.original);
    expect(r.controller.state.quality!.probing, isTrue);
  });

  test('originals known to be off from `me` are never requested', () async {
    final r = Rig(allowOriginal: false);
    await r.controller.setOriginalAllowed(false);
    await r.controller.setTier(TierChoice.original);
    await r.controller.playTracks(tracks);
    expect(r.signedOf(1), [(1, Tier.high)], reason: 'no 403 round trip');
    expect(r.controller.state.originalAllowed, isFalse);
    expect(r.controller.state.quality!.fellBack, isTrue);
    expect(r.controller.state.quality!.reason, contains("isn't allowed"));

    await r.controller.setTier(TierChoice.auto);
    expect(r.signedOf(1), hasLength(1), reason: 'still High: nothing to reload');
    expect(r.controller.state.quality!.fellBack, isFalse);
    expect(r.controller.state.quality!.reason, isNot(contains("isn't allowed")));
  });

  test('allowing originals later upgrades the playing song in place', () async {
    final r = Rig();
    await r.controller.setOriginalAllowed(false);
    await r.controller.setTier(TierChoice.original);
    await r.controller.playTracks(tracks);
    r.engine.tick(const Duration(seconds: 30));
    await r.controller.setOriginalAllowed(true);
    expect(r.loadedTier, 'original');
    expect(r.engine.loads.last.position, const Duration(seconds: 30));
  });

  test('data saver caps mobile data at Low, whatever is picked', () async {
    final r = Rig();
    await r.controller.setQualityPrefs(const QualityPrefs(mobile: TierChoice.high, dataSaver: true));
    await r.controller.playTracks(tracks);
    expect(r.loadedTier, 'high', reason: 'Wi-Fi is not capped');
    await r.controller.setNetwork(NetworkKind.mobile);
    expect(r.loadedTier, 'low');
    expect(r.controller.state.quality!.dataSaver, isTrue);
    expect(r.controller.state.quality!.reason, contains('Data saver'));
  });

  test('Auto steps down a tier when the stream keeps stalling, keeping the position', () async {
    final r = Rig();
    r.controller
      ..stallLimit = 2
      ..stallTimeout = const Duration(hours: 1);
    await r.controller.playTracks(tracks);
    expect(r.loadedTier, 'high');
    r.now = r.now.add(const Duration(seconds: 20)); // past the post-load grace
    r.engine.tick(const Duration(seconds: 20));
    for (var i = 0; i < 2; i++) {
      r.engine.stateCtl.add(EngineState.buffering);
      await settle();
      r.engine.stateCtl.add(EngineState.ready);
      await settle();
    }
    expect(r.loadedTier, 'normal');
    expect(r.engine.loads.last.position, const Duration(seconds: 20));
    final q = r.controller.state.quality!;
    expect(q.lowered, isTrue);
    expect(q.badge, 'AUTO · NORMAL');
  });

  test('one long stall is enough; fixed choices never step down', () async {
    final auto = Rig();
    auto.controller.stallTimeout = const Duration(milliseconds: 10);
    await auto.controller.playTracks(tracks);
    auto.now = auto.now.add(const Duration(seconds: 20)); // past the post-load grace
    auto.engine.tick(const Duration(seconds: 5));
    auto.engine.stateCtl.add(EngineState.buffering);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await settle();
    expect(auto.loadedTier, 'normal');

    final fixed = Rig();
    fixed.controller.stallTimeout = const Duration(milliseconds: 10);
    await fixed.controller.setTier(TierChoice.high);
    await fixed.controller.playTracks(tracks);
    fixed.now = fixed.now.add(const Duration(seconds: 20)); // past the post-load grace
    fixed.engine.tick(const Duration(seconds: 5));
    fixed.engine.stateCtl.add(EngineState.buffering);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await settle();
    expect(fixed.loadedTier, 'high');
  });

  test('Auto tries its usual tier again on a later song after a calm while', () async {
    final r = Rig();
    r.controller.stallLimit = 1;
    await r.controller.playTracks(tracks);
    r.now = r.now.add(const Duration(seconds: 20)); // past the post-load grace
    r.engine.tick(const Duration(seconds: 20));
    r.engine.stateCtl.add(EngineState.buffering);
    await settle();
    expect(r.loadedTier, 'normal');
    await r.controller.next();
    expect(r.loadedTier, 'normal', reason: 'still recent');
    r.now = r.now.add(const Duration(minutes: 11));
    await r.controller.next();
    expect(r.loadedTier, 'high');
  });

  test('a mid-track switch is flagged while it runs', () async {
    final r = Rig();
    await r.controller.playTracks(tracks);
    final seen = <bool>[];
    final sub = r.controller.states.listen((s) => seen.add(s.switching));
    await r.controller.setTier(TierChoice.low);
    await settle();
    await sub.cancel();
    expect(seen, contains(true));
    expect(r.controller.state.switching, isFalse);
  });

  test('sleep timer pauses after the time; end-of-song pauses on the next song', () async {
    final r = Rig();
    await r.controller.playTracks(tracks);
    r.controller.setSleepTimer(const Duration(milliseconds: 20));
    expect(r.controller.state.sleepAt, isNotNull);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await settle();
    expect(r.controller.state.playing, isFalse);
    expect(r.controller.state.sleepTimerOn, isFalse);
    expect(r.engine.volume, closeTo(0.67, 0.01), reason: 'volume restored after the fade (ReplayGain -3.5 dB)');

    await r.controller.play();
    r.controller.setSleepAtEndOfTrack(true);
    r.engine.dur = const Duration(minutes: 3);
    r.engine.tick(const Duration(minutes: 2, seconds: 50));
    await settle();
    expect(r.engine.next, isNull, reason: 'no gapless preload while sleeping at the end');
    r.engine.completedCtl.add(null);
    await settle();
    expect(r.controller.state.playing, isFalse);
    expect(r.controller.state.track!.id, 2, reason: 'ready on the next song');
    expect(r.controller.state.sleepAtEndOfTrack, isFalse);
  });

  test('setting the timer again replaces it; null turns it off', () async {
    final r = Rig();
    await r.controller.playTracks(tracks);
    r.controller.setSleepTimer(const Duration(minutes: 30));
    expect(r.controller.state.sleepAt, r.now.add(const Duration(minutes: 30)));
    r.controller.setSleepAtEndOfTrack(true);
    expect(r.controller.state.sleepAt, isNull);
    r.controller.setSleepTimer(null);
    expect(r.controller.state.sleepTimerOn, isFalse);
  });

  test('speed reaches the engine and the snapshot', () async {
    final r = Rig();
    await r.controller.playTracks(tracks);
    await r.controller.setSpeed(1.25);
    expect(r.controller.state.speed, 1.25);
    await r.controller.setSpeed(9);
    expect(r.controller.state.speed, 2.0);
  });

  test('normalisation can be switched off', () async {
    final r = Rig();
    await r.controller.playTracks(tracks);
    expect(r.engine.volume, lessThan(1));
    await r.controller.setNormalize(false);
    expect(r.engine.volume, 1);
  });

  test('queue: add to queue lands before the rest of the album; clear and move', () async {
    final r = Rig();
    await r.controller.playTracks(tracks);
    await r.controller.enqueue([track(10)]);
    await r.controller.enqueue([track(11)]);
    expect([for (final e in r.controller.state.queue) e.track.id], [1, 10, 11, 2, 3, 4]);
    expect(r.controller.state.queue[1].origin, QueueOrigin.queued);
    r.controller.moveToNext(4); // track 3
    expect([for (final e in r.controller.state.queue) e.track.id], [1, 3, 10, 11, 2, 4]);
    r.controller.clearQueued();
    expect([for (final e in r.controller.state.queue) e.track.id], [1, 2, 4]);
    await r.controller.insertAt(1, [track(3)]);
    expect([for (final e in r.controller.state.queue) e.track.id], [1, 3, 2, 4]);
  });

  test('autoplay songs are marked as such', () async {
    final c = PlayerController(
      engine: FakeEngine(),
      resolveStreamUrl: (t, tier) async => StreamUrl(url: 'http://s/${t.id}', expiresAt: 4102444800),
      reportPlay: (_) async {},
      store: MemoryQueueStore(),
      autoplayResolver: (_) async => [track(50), track(51)],
    );
    await c.playTracks([track(1)]);
    await c.next();
    expect(c.state.track!.id, 50);
    expect(c.state.queue.last.origin, QueueOrigin.autoplay);
  });

  // ---------- faults found in testing ----------

  test('Q1: picking a second tier while the first switch is loading: the last pick streams', () async {
    final e = GatedEngine();
    final r = Rig(engine: e);
    await r.controller.playTracks(tracks);
    r.engine.tick(const Duration(seconds: 20));
    e.gate = Completer();
    final first = r.controller.setTier(TierChoice.normal);
    await settle();
    expect(r.loadedTier, 'normal', reason: 'the Normal load is under way');
    final second = r.controller.setTier(TierChoice.high);
    await settle();
    e.release();
    await first;
    await second;
    await settle();
    expect(r.loadedTier, 'high');
    expect(r.engine.loads.last.position, const Duration(seconds: 20));
    expect(r.controller.state.quality!.tier, Tier.high);
    expect(r.controller.state.quality!.choice, TierChoice.high);
    expect(r.controller.state.switching, isFalse);
  });

  test('Q1: a tier picked while a song is loading applies once it has loaded', () async {
    final e = GatedEngine()..gate = Completer();
    final r = Rig(engine: e);
    final play = r.controller.playTracks(tracks);
    await settle();
    await r.controller.setTier(TierChoice.low);
    e.release();
    await play;
    await settle();
    expect(r.loadedTier, 'low');
    expect(r.controller.state.quality!.tier, Tier.low);
  });

  test('Q2/S7: Next during a switch clears the switching flag; stall detection keeps working', () async {
    final e = GatedEngine();
    final r = Rig(engine: e);
    r.controller.stallLimit = 1;
    await r.controller.playTracks(tracks);
    r.engine.tick(const Duration(seconds: 20));
    e.gate = Completer();
    final swap = r.controller.setTier(TierChoice.normal);
    await settle();
    expect(r.controller.state.switching, isTrue);
    final next = r.controller.next();
    await settle();
    expect(r.controller.state.switching, isFalse);
    e.release();
    await swap;
    await next;
    await settle();
    expect(r.controller.state.switching, isFalse);
    expect(r.controller.state.track!.id, 2);

    // Back on Auto, a genuine stall is noticed again.
    await r.controller.setTier(TierChoice.auto);
    r.now = r.now.add(const Duration(seconds: 20));
    r.engine.tick(const Duration(seconds: 30));
    r.engine.stateCtl.add(EngineState.buffering);
    await settle();
    expect(r.controller.state.quality!.lowered, isTrue);

    // Signing out mid-switch doesn't leave it set either.
    e.gate = Completer();
    unawaited(r.controller.setTier(TierChoice.low));
    await settle();
    await r.controller.reset();
    expect(r.controller.state.switching, isFalse);
    e.release();
  });

  test('Q3: seeks, loads and track ends are not stalls; plenty buffered is not one either', () async {
    final r = Rig();
    r.controller.stallLimit = 1;
    await r.controller.playTracks(tracks);
    Future<void> stallAt(Duration p, {Duration? buffered}) async {
      r.engine.tick(p);
      if (buffered != null) r.engine.bufferedCtl.add(buffered);
      r.engine.stateCtl.add(EngineState.buffering);
      await settle();
      r.engine.stateCtl.add(EngineState.ready);
      await settle();
    }

    await stallAt(const Duration(seconds: 2));
    expect(r.loadedTier, 'high', reason: 'just loaded');
    r.now = r.now.add(const Duration(seconds: 30));
    await r.controller.seek(const Duration(seconds: 90));
    await stallAt(const Duration(seconds: 90));
    expect(r.loadedTier, 'high', reason: 'right after a seek');
    r.now = r.now.add(const Duration(seconds: 30));
    await stallAt(const Duration(seconds: 179));
    expect(r.loadedTier, 'high', reason: 'the end of the track');
    r.now = r.now.add(const Duration(seconds: 30));
    await stallAt(const Duration(seconds: 100), buffered: const Duration(seconds: 160));
    expect(r.loadedTier, 'high', reason: 'a minute is already downloaded ahead');
    r.engine.advancedCtl.add(r.controller.state.queue[1].key);
    await settle();
    await stallAt(const Duration(seconds: 1, milliseconds: 500));
    expect(r.loadedTier, 'high', reason: 'gapless move to the next song');

    r.now = r.now.add(const Duration(seconds: 30));
    await stallAt(const Duration(seconds: 40), buffered: const Duration(seconds: 41));
    expect(r.loadedTier, 'normal', reason: 'a real mid-song rebuffer');
  });

  test('Q3: Auto goes back up during gapless playback after a calm while', () async {
    final r = Rig();
    r.controller
      ..stallLimit = 1
      ..autoRecovery = const Duration(milliseconds: 30);
    await r.controller.playTracks(tracks);
    r.now = r.now.add(const Duration(seconds: 20));
    r.engine.tick(const Duration(seconds: 20));
    r.engine.stateCtl.add(EngineState.buffering);
    await settle();
    expect(r.controller.effectiveTier, Tier.normal);
    r.now = r.now.add(const Duration(minutes: 1));
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(r.controller.effectiveTier, Tier.high, reason: 'recovered on the timer, no new load needed');
  });

  test('Q5: a restored position is not shown for later loads; Previous during a load goes back', () async {
    final saved = PlayQueue()..setTracks(tracks, start: 1);
    final store = MemoryQueueStore()..data = {'queue': saved.toJson(), 'position': 50000};
    final e = GatedEngine();
    final r = Rig(engine: e, store: store);
    expect(r.controller.position, const Duration(seconds: 50));
    await r.controller.play();
    expect(r.engine.loads.last.position, const Duration(seconds: 50));
    e.gate = Completer();
    unawaited(r.controller.next());
    await settle();
    expect(r.controller.state.track!.id, 3);
    expect(r.controller.position, Duration.zero, reason: 'not the 50 s restored at launch');
    unawaited(r.controller.previous());
    await settle();
    expect(r.controller.state.track!.id, 2, reason: 'Previous goes back instead of restarting');
    e.release();
    await settle();
  });

  test('Q6: shuffle starts on a random song and still plays every song once', () {
    final many = [for (var i = 1; i <= 10; i++) track(i)];
    final starts = <int>{};
    for (var seed = 0; seed < 20; seed++) {
      final rng = math.Random(seed);
      final q = PlayQueue()..setTracks(many, shuffle: true, random: rng.nextDouble);
      starts.add(q.current!.id);
      expect([for (final e in q.items) e.track.id]..sort(), [for (var i = 1; i <= 10; i++) i]);
      expect(q.index, 0);
    }
    expect(starts.length, greaterThan(3));
    // An explicit start still wins.
    final q = PlayQueue()..setTracks(many, start: 4, shuffle: true);
    expect(q.current!.id, 5);
  });

  test('Q6: the player picks a random first song when shuffling', () async {
    final firsts = <int>{};
    for (var i = 0; i < 20; i++) {
      final r = Rig();
      await r.controller.playTracks(tracks, shuffle: true);
      firsts.add(r.controller.state.track!.id);
    }
    expect(firsts.length, greaterThan(1));
  });

  test('Q9: pausing while a song loads keeps it paused; playing again does not reload', () async {
    final e = GatedEngine()..gate = Completer();
    final r = Rig(engine: e);
    final play = r.controller.playTracks(tracks);
    await settle();
    await r.controller.pause();
    e.release();
    await play;
    expect(r.engine.isPlaying, isFalse);
    expect(r.controller.state.playing, isFalse);

    e.gate = Completer();
    final next = r.controller.next();
    await settle();
    await r.controller.pause();
    await r.controller.play();
    e.release();
    await next;
    expect(r.engine.isPlaying, isTrue);
    expect(r.engine.loads, hasLength(2), reason: 'one load per song');
  });

  test('Q7/P5: volume is saved while paused; Q8: unmute returns to the previous level', () async {
    final r = Rig();
    await r.controller.setVolume(0.35);
    await Future<void>.delayed(const Duration(milliseconds: 450));
    expect(r.store.data!['volume'], 0.35);
    await r.controller.toggleMute();
    expect(r.controller.state.volume, 0);
    await r.controller.toggleMute();
    expect(r.controller.state.volume, 0.35);
    await r.controller.setVolume(0);
    await Future<void>.delayed(const Duration(milliseconds: 450));
    final again = Rig(store: r.store);
    await again.controller.toggleMute();
    expect(again.controller.state.volume, 0.35, reason: 'the level before muting survives a restart');
  });

  test('an expired signed URL is re-signed before seeking, and after an engine error', () async {
    final r = Rig();
    r.engine.dur = const Duration(minutes: 3);
    await r.controller.playTracks(tracks);
    expect(r.signedOf(1), hasLength(1));
    r.now = r.now.add(const Duration(minutes: 30));
    await r.controller.seek(const Duration(seconds: 90));
    expect(r.signedOf(1), hasLength(2), reason: 'the old signature expired');
    expect(r.engine.loads.last.position, const Duration(seconds: 90));
    expect(r.engine.isPlaying, isTrue);

    r.engine.tick(const Duration(seconds: 100));
    r.engine.errorCtl.add('HTTP 403');
    await settle();
    expect(r.signedOf(1), hasLength(3));
    expect(r.engine.loads.last.position, const Duration(seconds: 100));
    expect(r.controller.state.error, isNull);
  });
}
