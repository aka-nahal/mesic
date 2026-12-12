// Pure logic behind now playing: quality policy and labels, the server's new fields, queue
// sections and origins, where the music plays from, synced lyrics, the sleep label.
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/player/audio_settings.dart';
import 'package:mesic/core/player/player_controller.dart';
import 'package:mesic/core/player/quality.dart';
import 'package:mesic/core/player/queue.dart';
import 'package:mesic/features/now_playing/lyrics_view.dart';
import 'package:mesic/features/now_playing/np_common.dart';
import 'package:mesic/features/now_playing/quality_chip.dart';
import 'package:mesic/features/now_playing/quality_sheet.dart';

import '../../helpers.dart';

void main() {
  group('quality', () {
    test('data saver and Auto\'s stall cap', () {
      expect(resolveTier(TierChoice.high, NetworkKind.mobile, dataSaver: true), Tier.low);
      expect(resolveTier(TierChoice.high, NetworkKind.wifi, dataSaver: true), Tier.high);
      expect(resolveTier(TierChoice.auto, NetworkKind.wifi, autoCap: Tier.normal), Tier.normal);
      expect(resolveTier(TierChoice.high, NetworkKind.wifi, autoCap: Tier.low), Tier.high, reason: 'fixed wins');
      expect(
        resolveTier(TierChoice.auto, NetworkKind.mobile, autoCap: Tier.high),
        Tier.normal,
        reason: 'cap only lowers',
      );
      expect(lowerTier(Tier.high), Tier.normal);
      expect(lowerTier(Tier.low), isNull);
    });

    test('prefs keep the data saver and set per network', () {
      const p = QualityPrefs(dataSaver: true);
      expect(QualityPrefs.fromJson(p.toJson()), p);
      expect(QualityPrefs.fromJson(const {'wifi': 'low'}).dataSaver, isFalse);
      expect(p.withChoice(NetworkKind.mobile, TierChoice.low).mobile, TierChoice.low);
      expect(p.withChoice(NetworkKind.offline, TierChoice.low).wifi, TierChoice.low);
    });

    test('data per hour and labels', () {
      expect(megabytesPerHour(96), 43);
      expect(dataPerHourLabel(Tier.high), '≈ 115 MB per hour');
      expect(dataPerHourLabel(Tier.original, kbps: 2300), '≈ 1.0 GB per hour');
      expect(dataPerHourLabel(Tier.original), contains('MB per hour'));
      expect(sampleRateLabel(44100), '44.1 kHz');
      expect(sampleRateLabel(96000), '96 kHz');
      expect(choiceBitrateLabel(TierChoice.normal), '160 kbps');
      for (final c in TierChoice.values) {
        expect(choiceDescription(c), isNotEmpty);
      }
    });

    test('stream quality from a described URL, and chip details', () {
      const url = StreamUrl(url: 'u', expiresAt: 1, codec: 'ALAC', bitrateKbps: 1100, sampleRate: 48000);
      final q = StreamQuality.fromStream(url, Tier.original, TierChoice.original, NetworkKind.wifi);
      expect(q.isLossless, isTrue);
      expect(q.detail, 'Original · ALAC 48 kHz · 1100 kbps');
      expect(qualityChipDetail(q), 'ALAC · 48 kHz');
      final t = StreamQuality.fromStream(
        const StreamUrl(url: 'u', expiresAt: 1),
        Tier.low,
        TierChoice.auto,
        NetworkKind.mobile,
        lowered: true,
      );
      expect(t.detail, 'Low · AAC 96 kbps');
      expect(t.reason, contains('stepped down'));
      expect(qualityChipDetail(t), 'AAC 96 kbps');
    });

    test('quality targets resolve like the player', () {
      const p = QualityPrefs(dataSaver: true);
      expect(QualityTarget.mobile.resolve(TierChoice.auto, p, originalAllowed: true), Tier.low);
      expect(QualityTarget.wifi.resolve(TierChoice.auto, p, originalAllowed: true), Tier.high);
      expect(QualityTarget.download.resolve(TierChoice.original, p, originalAllowed: false), Tier.high);
      expect(QualityTarget.of(NetworkKind.offline), QualityTarget.wifi);
    });
  });

  group('server fields', () {
    test('stream URL description and allow_original are optional', () {
      final s = StreamUrl.fromJson(const {
        'url': '/x',
        'expires_at': 5,
        'tier': 'original',
        'codec': 'FLAC',
        'bitrate_kbps': 900,
        'sample_rate': 96000,
        'lossless': true,
      });
      expect((s.tier, s.codec, s.bitrateKbps, s.sampleRate, s.lossless), (Tier.original, 'FLAC', 900, 96000, true));
      final w = s.withUrl('http://h/x');
      expect((w.url, w.codec, w.sampleRate), ('http://h/x', 'FLAC', 96000));
      final old = StreamUrl.fromJson(const {'url': '/x', 'expires_at': 5});
      expect((old.codec, old.tier, old.lossless), (null, null, false));

      expect(
        User.fromJson(const {'id': 1, 'username': 'a', 'role': 'user', 'allow_original': true}).allowOriginal,
        isTrue,
      );
      expect(User.fromJson(const {'id': 1, 'username': 'a', 'role': 'user'}).allowOriginal, isNull);
    });

    test('audio settings round trip and clamp', () {
      const a = AudioSettings(crossfadeSeconds: 6, normalize: false);
      expect(AudioSettings.fromJson(a.toJson()), a);
      expect(AudioSettings.fromJson(const {'crossfade_s': 99}).crossfadeSeconds, AudioSettings.maxCrossfade);
      expect(AudioSettings.fromJson(null).normalize, isTrue);
      expect(a.copyWith(crossfadeSeconds: -3).crossfadeSeconds, 0);
    });
  });

  group('queue', () {
    PlayQueue q4() => PlayQueue()..setTracks([for (var i = 1; i <= 4; i++) track(i)]);
    List<int> ids(PlayQueue q) => [for (final e in q.items) e.track.id];

    test('sections: now playing, the queued block, then later', () {
      final q = q4();
      q.enqueue([track(10), track(11)]);
      final s = QueueSections.of(q.items, q.index);
      expect((s.current, s.nextUpStart, s.laterStart, s.end), (0, 1, 3, 6));
      expect((s.nextUpCount, s.laterCount, s.hasUpcoming), (2, 3, true));
      final none = QueueSections.of(const [], -1);
      expect((none.current, none.hasUpcoming), (-1, false));
    });

    test('shuffle keeps queued songs next; origins survive a restart', () {
      final q = q4();
      q.enqueue([track(10)]);
      q.setShuffle(true, random: () => 0.0);
      expect(q.items[1].track.id, 10);
      final r = PlayQueue.fromJson(q.toJson());
      expect(r.items[1].origin, QueueOrigin.queued);
      expect(ids(r), ids(q));
    });

    test('enqueue into an empty queue starts it; append marks autoplay; insertAt restores', () {
      final q = PlayQueue()..enqueue([track(1), track(2)]);
      expect(q.index, 0);
      expect(q.items.every((e) => e.origin == QueueOrigin.context), isTrue);
      q.append([track(9)]);
      expect(q.items.last.origin, QueueOrigin.autoplay);
      q.insertAt(1, [track(5)], origin: QueueOrigin.queued);
      expect(ids(q), [1, 5, 2, 9]);
      q.insertAt(0, [track(6)]);
      expect(ids(q).first, 1, reason: 'never before the current song');
      q.removeUpcoming((e) => e.origin == QueueOrigin.autoplay);
      expect(ids(q), [1, 6, 5, 2]);
    });

    test('where the music is playing from', () {
      final album = PlayQueue()..setTracks([track(1), track(2)]);
      expect(queueSource(album.items), (overline: 'PLAYING FROM ALBUM', name: 'Album 1'));
      final mixed = PlayQueue()..setTracks([track(1), Track.fromJson(trackJson(2, albumId: 2))]);
      expect(queueSource(mixed.items).overline, 'PLAYING FROM ARTIST');
      expect(queueSource(const []).name, 'Your queue');
    });
  });

  group('lyrics', () {
    const lines = [
      LyricLine(text: 'intro'),
      LyricLine(timeMs: 1000, text: 'one'),
      LyricLine(timeMs: 5000, text: 'two'),
      LyricLine(timeMs: 9000, text: ''),
      LyricLine(timeMs: 12000, text: 'three'),
    ];

    test('the active line follows the position, slightly early', () {
      expect(activeLineIndex(lines, Duration.zero), -1);
      expect(activeLineIndex(lines, const Duration(milliseconds: 800)), 1, reason: '250 ms lead');
      expect(activeLineIndex(lines, const Duration(milliseconds: 4000)), 1);
      expect(activeLineIndex(lines, const Duration(seconds: 6)), 2);
      expect(activeLineIndex(lines, const Duration(seconds: 10)), 3);
      expect(activeLineIndex(lines, const Duration(minutes: 5)), 4);
      expect(activeLineIndex(const [], const Duration(seconds: 5)), -1);
    });

    test('synced only with timestamps', () {
      expect(isSynced(const Lyrics(synced: true, lines: lines)), isTrue);
      expect(isSynced(const Lyrics(synced: true, lines: [LyricLine(text: 'a')])), isFalse);
      expect(isSynced(const Lyrics(synced: false, lines: lines)), isFalse);
    });

    test('a long intro gets an instrumental line; a short one does not', () {
      const late = [LyricLine(timeMs: 9000, text: 'late')];
      expect(displayLines(late).map((l) => (l.timeMs, l.text)), [(0, ''), (9000, 'late')]);
      const early = [LyricLine(timeMs: 1200, text: 'early')];
      expect(displayLines(early), early);
      expect(displayLines(const [LyricLine(text: 'plain')]).length, 1);
    });

    test('line-synced lines get word timings spread by syllables, at a natural pace', () {
      const line = LyricLine(timeMs: 10000, text: 'Hold on to me');
      final spans = sweepSpans(line, 30000);
      expect([for (final s in spans) 'Hold on to me'.substring(s.start, s.end)], ['Hold', 'on', 'to', 'me']);
      expect(spans.first.startMs, 10000);
      // Four syllables: about 1.4 s, not stretched over the 20 s before the next line.
      expect(spans.last.endMs, lessThan(12000));
      for (var i = 1; i < spans.length; i++) {
        expect(spans[i].startMs, spans[i - 1].endMs);
      }
      // A quick line never overruns the next one.
      final quick = sweepSpans(const LyricLine(timeMs: 0, text: 'many many syllables everywhere tonight'), 1000);
      expect(quick.last.endMs, lessThanOrEqualTo(920));
      expect(sweepSpans(const LyricLine(text: 'unsynced'), 1000), isEmpty);
    });

    test('word-synced lines keep their own timings', () {
      final line = LyricLine.parse(1000, '<00:01.00>Hey <00:01.80>you');
      final spans = sweepSpans(line, 9000);
      expect([for (final s in spans) (s.start, s.end, s.startMs)], [(0, 3, 1000), (4, 7, 1800)]);
      expect(spans.last.endMs, 3300, reason: 'a held last word fills over at most 1.5 s');
    });

    test('the fill moves through each word and waits between them', () {
      const spans = <SweepSpan>[
        (start: 0, end: 4, startMs: 1000, endMs: 2000),
        (start: 5, end: 7, startMs: 3000, endMs: 3500),
      ];
      expect(sweepPosition(spans, 0, 7), 0);
      expect(sweepPosition(spans, 1500, 7), 2);
      expect(sweepPosition(spans, 2500, 7), 5, reason: 'parked at the next word');
      expect(sweepPosition(spans, 3250, 7), 6);
      expect(sweepPosition(spans, 4000, 7), 7);
    });

    test('word and interlude progress', () {
      expect(spanProgress(500, 1000, 2000), 0);
      expect(spanProgress(1500, 1000, 2000), 0.5);
      expect(spanProgress(9000, 1000, 2000), 1);
      expect(spanProgress(1000, 1000, 1000), 1);
    });
  });

  test('sleep label', () {
    final now = DateTime(2026, 1, 1, 22);
    expect(sleepLabel(const PlayerSnapshot(), now), isNull);
    expect(sleepLabel(const PlayerSnapshot(sleepAtEndOfTrack: true), now), 'Stops after this song');
    expect(
      sleepLabel(PlayerSnapshot(sleepAt: now.add(const Duration(minutes: 14, seconds: 10))), now),
      'Stops in 15 min',
    );
    expect(sleepLabel(PlayerSnapshot(sleepAt: now.add(const Duration(minutes: 90))), now), 'Stops in 1 hr 30 min');
    expect(sleepLabel(PlayerSnapshot(sleepAt: now.add(const Duration(seconds: 20))), now), 'Stops in under a minute');
  });
}
