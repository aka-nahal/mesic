// Player behaviour added for now playing: stream descriptions from the server, Auto stepping
// down on stalls, data saver, originals known from `me`, sleep timer, speed, swaps, queue ops.
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/api/api_error.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/player/engine.dart';
import 'package:mesic/core/player/player_controller.dart';
import 'package:mesic/core/player/quality.dart';
import 'package:mesic/core/player/queue.dart';

import '../../helpers.dart';

class Rig {
  Rig({this.allowOriginal = true, this.describe = true}) {
    controller =
        PlayerController(
            engine: engine,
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
            store: MemoryQueueStore(),
            clock: () => now,
          )
          ..swapFade = Duration.zero
          ..sleepFade = Duration.zero;
  }

  final engine = FakeEngine();
  final bool allowOriginal;
  final bool describe;
  final signed = <(int, Tier)>[];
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
    expect(r.signed, [(1, Tier.high)], reason: 'no 403 round trip');
    expect(r.controller.state.originalAllowed, isFalse);
    expect(r.controller.state.quality!.fellBack, isTrue);
    expect(r.controller.state.quality!.reason, contains("isn't allowed"));

    await r.controller.setTier(TierChoice.auto);
    expect(r.signed, hasLength(1), reason: 'still High: nothing to reload');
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
    auto.engine.tick(const Duration(seconds: 5));
    auto.engine.stateCtl.add(EngineState.buffering);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await settle();
    expect(auto.loadedTier, 'normal');

    final fixed = Rig();
    fixed.controller.stallTimeout = const Duration(milliseconds: 10);
    await fixed.controller.setTier(TierChoice.high);
    await fixed.controller.playTracks(tracks);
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
}
