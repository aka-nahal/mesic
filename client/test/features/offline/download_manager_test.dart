// The download engine against a fake server and a real SQLite file: queue state machine,
// licence, resume with Range, backoff, limits, restarts and the offline action queue.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/api/api_error.dart';
import 'package:mesic/core/models/models.dart';
import 'package:mesic/core/offline/download_manager.dart';
import 'package:mesic/core/offline/download_models.dart';
import 'package:mesic/core/offline/key_store.dart';
import 'package:mesic/core/offline/licence.dart';
import 'package:mesic/core/offline/mcache.dart';
import 'package:mesic/core/player/quality.dart' show NetworkKind;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../helpers.dart';
import 'fake_server.dart';

const day = 86400;

void main() {
  late Directory dir;
  late FakeServer server;
  late MemoryKeyStore keys;
  late int now;
  final open = <DownloadManager>[];

  setUpAll(sqfliteFfiInit);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('offline');
    server = FakeServer();
    keys = MemoryKeyStore();
    now = 1700000000;
  });

  tearDown(() async {
    for (final m in open) {
      await m.dispose();
    }
    open.clear();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    dir.deleteSync(recursive: true);
  });

  OfflineEnvironment env() =>
      OfflineEnvironment(dataDir: () async => dir, databaseFactory: databaseFactoryFfi, keyStore: (_) => keys);

  Future<void> waitFor(DownloadManager m, bool Function(DownloadsSnapshot s) ok, [String? what]) async {
    if (ok(m.snapshot)) return;
    try {
      await m.changes.firstWhere(ok).timeout(const Duration(seconds: 10));
    } on TimeoutException {
      fail(
        'timed out waiting for ${what ?? 'state'}; items: '
        '${m.snapshot.items.map((i) => '${i.id}:${i.state.name}:${i.error}').join(', ')} lock ${m.snapshot.lock}',
      );
    }
  }

  Future<DownloadManager> start({bool waitUnlock = true}) async {
    final m = DownloadManager(env: env(), backend: () => server, clock: () => now);
    open.add(m);
    await m.start();
    if (waitUnlock) await waitFor(m, (s) => s.ready && s.lock == null, 'unlock');
    return m;
  }

  Uint8List decrypted(LocalTrackFile f) {
    final r = McacheReader.open(f.path, f.key);
    try {
      return r.readAll();
    } finally {
      r.close();
    }
  }

  DownloadState? stateOf(DownloadManager m, int id) => m.snapshot.item(id)?.state;

  test('checks in, downloads encrypted, plays back the exact bytes', () async {
    final t = server.add(5, 3 * mcacheChunk + 1234);
    final m = await start();
    expect(server.checkins, 1);
    expect(keys.value, 'KEY');
    m.setTier(Tier.normal);
    await m.addTracks([t]);
    await waitFor(m, (s) => s.item(5)?.isDone ?? false, 'done');
    final f = (await m.localFile(5))!;
    expect(f.mime, 'audio/mp4');
    expect(f.tier, Tier.normal);
    expect(server.tiers, ['normal']);
    expect(decrypted(f), server.audio[5]);
    // On disk it's ciphertext, a little bigger than the audio.
    final raw = File(f.path).readAsBytesSync();
    expect(raw.length, greaterThan(server.audio[5]!.length));
    expect(raw.sublist(100, 200), isNot(server.audio[5]!.sublist(76, 176)));
    expect(m.snapshot.usedBytes, raw.length);
  });

  test('locked until the first check-in, then disabled, then revoked', () async {
    server.checkinError = const NetworkException('down');
    final t = server.add(1, 5000);
    final m = await start(waitUnlock: false);
    await waitFor(m, (s) => s.ready, 'ready');
    expect(m.snapshot.lock, LockReason.checkin);
    await m.addTracks([t]);
    expect(stateOf(m, 1), DownloadState.queued);
    expect(m.snapshot.block, DownloadBlock.locked);

    server.checkinError = null;
    expect(await m.checkin(), isTrue);
    await waitFor(m, (s) => s.item(1)?.isDone ?? false, 'done after check-in');
    expect(await m.localFile(1), isNotNull);

    server.allowed = false;
    await m.checkin();
    expect(m.snapshot.lock, LockReason.disabled);
    expect(await m.localFile(1), isNull, reason: 'disabled downloads do not play');

    server.checkinError = const UnauthorizedException();
    await m.checkin();
    expect(m.snapshot.lock, LockReason.revoked);
    expect(keys.value, isNull, reason: 'the key is wiped');
    expect(await m.localFile(1), isNull);
  });

  test('a new key re-queues downloads made with the old one', () async {
    final t = server.add(1, 5000);
    final m = await start();
    await m.addTracks([t]);
    await waitFor(m, (s) => s.item(1)?.isDone ?? false);
    final oldFile = (await m.localFile(1))!.path;

    server.downloadKey = 'NEW';
    server.gate = Completer();
    await m.checkin();
    expect(File(oldFile).existsSync(), isFalse);
    expect(stateOf(m, 1), isNot(DownloadState.done));
    server.gate!.complete();
    server.gate = null;
    await waitFor(m, (s) => s.item(1)?.isDone ?? false, 're-downloaded');
    final f = (await m.localFile(1))!;
    expect(f.key.fingerprint, DownloadKey.derive('NEW').fingerprint);
    expect(decrypted(f), server.audio[1]);
  });

  test('clock rollback stays locked; an edited licence counts as none', () async {
    final m = await start();
    final t0 = now;
    expect(await m.lockNow(), isNull);
    now = t0 + 31 * day; // used a month without checking in
    expect(await m.lockNow(), LockReason.checkin);
    now = t0; // clock set back
    expect(await m.lockNow(), LockReason.clock, reason: 'rollback must not unlock');
    now = t0 + 10 * day;
    expect(await m.lockNow(), LockReason.clock);
    await m.checkin(); // the server vouches for the current time again
    expect(await m.lockNow(), isNull);

    // Admin disabled downloads; someone edits the local database to re-enable them.
    server.allowed = false;
    await m.checkin();
    expect(await m.lockNow(), LockReason.disabled);
    final db = m.debugDb;
    final body = (await db.get('license'))!;
    await db.set('license', body.replaceFirst('"allowed":false', '"allowed":true'));
    await m.dispose();
    open.remove(m);

    server.networkDown = true; // no check-in to paper over it
    final m2 = await start(waitUnlock: false);
    await waitFor(m2, (s) => s.ready);
    expect(await m2.lockNow(), LockReason.checkin);
  });

  test('a dropped connection resumes with a Range request, byte-identical', () async {
    final t = server.add(5, 3 * mcacheChunk + 1234);
    server.dropAt = 2 * mcacheChunk + 999;
    final m = await start();
    await m.addTracks([t]);
    await waitFor(m, (s) => s.item(5)?.waitingToRetry ?? false, 'retry scheduled');
    final item = m.snapshot.item(5)!;
    expect(item.attempts, 1);
    expect(item.retryAt, now + 30);
    expect(m.snapshot.online, isFalse, reason: 'a network error means offline until the next check-in');

    now += 31;
    await m.checkin(); // back online
    await waitFor(m, (s) => s.item(5)?.isDone ?? false, 'resumed');
    expect(server.ranges, [0, 2 * mcacheChunk - 1], reason: 'only sealed chunks count; resume one byte early');
    expect(decrypted((await m.localFile(5))!), server.audio[5]);
  });

  test('a .part holding the whole track still finishes', () async {
    final t = server.add(5, 2 * mcacheChunk);
    server.dropAt = 2 * mcacheChunk; // all bytes arrive, then the connection drops
    final m = await start();
    await m.addTracks([t]);
    await waitFor(m, (s) => s.item(5)?.waitingToRetry ?? false);
    now += 31;
    await m.checkin();
    await waitFor(m, (s) => s.item(5)?.isDone ?? false);
    expect(server.ranges, [0, 2 * mcacheChunk - 1]);
    expect(decrypted((await m.localFile(5))!), server.audio[5]);
  });

  test('a server that ignores Range starts over cleanly', () async {
    final t = server.add(5, 2 * mcacheChunk + 10);
    server
      ..dropAt = mcacheChunk + 5
      ..ignoreRange = true;
    final m = await start();
    await m.addTracks([t]);
    await waitFor(m, (s) => s.item(5)?.waitingToRetry ?? false);
    now += 31;
    await m.checkin();
    await waitFor(m, (s) => s.item(5)?.isDone ?? false);
    expect(decrypted((await m.localFile(5))!), server.audio[5]);
  });

  test('missing track fails at once; retry re-queues it', () async {
    final t = server.add(9, 1000);
    server.audio.remove(9);
    final m = await start();
    await m.addTracks([t]);
    await waitFor(m, (s) => s.item(9)?.state == DownloadState.failed, 'failed');
    expect(m.snapshot.item(9)!.error, isNotNull);
    server.audio[9] = sample(1000);
    await m.retry([9]);
    await waitFor(m, (s) => s.item(9)?.isDone ?? false);
  });

  test('server errors back off exponentially and give up after 8 attempts', () async {
    final t = server.add(3, 1000);
    server.failStatus = 503;
    final m = await start();
    await m.addTracks([t]);
    for (var attempt = 1; attempt < maxDownloadAttempts; attempt++) {
      await waitFor(m, (s) => s.item(3)?.attempts == attempt, 'attempt $attempt');
      final item = m.snapshot.item(3)!;
      expect(item.state, DownloadState.queued);
      expect(item.retryAt, now + retryDelay(attempt - 1).inSeconds);
      await m.kick();
      expect(m.snapshot.item(3)!.attempts, attempt, reason: 'not before the backoff is over');
      now = item.retryAt!;
      await m.kick();
    }
    await waitFor(m, (s) => s.item(3)?.state == DownloadState.failed, 'gave up');
  });

  test('runs at most `concurrency` downloads at once', () async {
    final tracks = [for (var i = 1; i <= 5; i++) server.add(i, 40000)];
    server.gate = Completer();
    final m = await start();
    await m.setSettings(m.settings.copyWith(concurrency: 2));
    await m.addTracks(tracks);
    await waitFor(m, (s) => s.items.where((i) => i.state == DownloadState.downloading).length == 2, 'two running');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(server.maxConcurrent, 2);
    expect(m.snapshot.items.where((i) => i.state == DownloadState.queued), hasLength(3));
    server.gate!.complete();
    server.gate = null;
    await waitFor(m, (s) => s.doneCount == 5, 'all done');
    expect(server.maxConcurrent, 2);
  });

  test('pause keeps the partial file and resume continues from it; cancel deletes everything', () async {
    final a = server.add(1, 3 * mcacheChunk);
    final b = server.add(2, 3 * mcacheChunk);
    server
      ..chunk = mcacheChunk
      ..gate = Completer();
    final m = await start();
    await m.setSettings(m.settings.copyWith(concurrency: 1));
    await m.addTracks([a, b]);
    await waitFor(m, (s) => s.item(1)?.state == DownloadState.downloading);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    await m.pause([1]);
    await waitFor(m, (s) => s.item(1)?.state == DownloadState.paused && s.item(2)?.state == DownloadState.downloading);
    await m.remove([2]);
    await waitFor(m, (s) => s.item(2) == null);

    server.gate!.complete();
    server.gate = null;
    await m.resume([1]);
    await waitFor(m, (s) => s.item(1)?.isDone ?? false, 'resumed');
    expect(server.ranges.last, greaterThan(0), reason: 'resumed with a Range request');
    expect(decrypted((await m.localFile(1))!), server.audio[1]);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final files = m.debugDir.listSync().map((e) => e.uri.pathSegments.last).toList();
    expect(files, hasLength(1), reason: 'the cancelled download left nothing behind: $files');
  });

  test('pausing everything stops the queue until resumed', () async {
    final t = server.add(1, 1000);
    final m = await start();
    await m.setPaused(true);
    await m.addTracks([t]);
    expect(m.snapshot.block, DownloadBlock.paused);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(stateOf(m, 1), DownloadState.queued);
    await m.setPaused(false);
    await waitFor(m, (s) => s.item(1)?.isDone ?? false);
  });

  test('Wi-Fi only waits on mobile data', () async {
    final t = server.add(1, 1000);
    final m = await start();
    m.setNetwork(NetworkKind.mobile);
    await m.addTracks([t]);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(stateOf(m, 1), DownloadState.queued);
    expect(m.snapshot.block, DownloadBlock.waitingForWifi);
    await m.setSettings(m.settings.copyWith(wifiOnly: false));
    await waitFor(m, (s) => s.item(1)?.isDone ?? false, 'allowed on mobile');

    final t2 = server.add(2, 1000);
    await m.setSettings(m.settings.copyWith(wifiOnly: true));
    await m.addTracks([t2]);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(stateOf(m, 2), DownloadState.queued);
    m.setNetwork(NetworkKind.wifi);
    await waitFor(m, (s) => s.item(2)?.isDone ?? false, 'on Wi-Fi');
  });

  test('over the storage limit the oldest downloads are evicted', () async {
    final tracks = [for (var i = 1; i <= 3; i++) server.add(i, 600 * 1024)];
    final m = await start();
    await m.setSettings(m.settings.copyWith(limitMb: 1, concurrency: 1));
    await m.addTracks([tracks[0]]);
    await waitFor(m, (s) => s.item(1)?.isDone ?? false);
    now += 10;
    await m.addTracks([tracks[1]]);
    await waitFor(m, (s) => s.item(2)?.isDone ?? false);
    expect(m.snapshot.item(1), isNull, reason: 'evicted (hidden from the list)');
    expect(await m.localFile(1), isNull);
    expect(m.snapshot.usedBytes, lessThanOrEqualTo(1024 * 1024));
  });

  test('survives a restart: partial downloads resume, stray files are cleaned up', () async {
    final t = server.add(1, 4 * mcacheChunk);
    server
      ..chunk = mcacheChunk
      ..gate = Completer();
    final m = await start();
    await m.addTracks([t]);
    await waitFor(m, (s) => s.item(1)?.state == DownloadState.downloading);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await m.dispose(); // app quit mid-download
    open.remove(m);
    File('${dir.path}/downloads/stray.mcache').writeAsBytesSync([1, 2, 3]);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    server.gate!.complete();
    server.gate = null;
    server.ranges.clear();
    final m2 = await start();
    await waitFor(m2, (s) => s.item(1)?.isDone ?? false, 'resumed after restart');
    expect(decrypted((await m2.localFile(1))!), server.audio[1]);
    expect(File('${dir.path}/downloads/stray.mcache').existsSync(), isFalse);
  });

  test('collections: removing one keeps tracks another download still needs', () async {
    final t1 = server.add(1, 1000), t2 = server.add(2, 1000), t3 = server.add(3, 1000);
    final m = await start();
    await m.addCollection(const DownloadCollection(kind: DownloadKind.album, id: '10', title: 'A', trackIds: [1, 2]), [
      t1,
      t2,
    ]);
    await m.addCollection(
      const DownloadCollection(kind: DownloadKind.playlist, id: '20', title: 'P', trackIds: [2, 3]),
      [t2, t3],
    );
    await m.addTracks([t3]); // also downloaded on its own
    await waitFor(m, (s) => s.doneCount == 3);
    expect(progressOf(m.snapshot, [1, 2]).status, CollectionStatus.done);

    await m.removeCollection(DownloadKind.playlist, '20');
    expect(m.snapshot.collection(DownloadKind.playlist, '20'), isNull);
    expect(m.snapshot.items.map((i) => i.id), [1, 2, 3], reason: '2 is in the album, 3 was added by hand');

    await m.removeCollection(DownloadKind.album, '10');
    expect(m.snapshot.items.map((i) => i.id), [3]);
  });

  test('offline likes and plays queue up, coalesce, and flush on check-in', () async {
    final m = await start();
    server.networkDown = true;
    await m.setLiked(3, true, () => server.setLiked(3, true));
    await m.reportPlay(
      const PlayReport(trackId: 3, listenedMs: 4000, skipped: false, playedAt: 1),
      () => server.reportPlay(const PlayReport(trackId: 3, listenedMs: 4000, skipped: false, playedAt: 1)),
    );
    await m.setLiked(3, false, () => server.setLiked(3, false)); // replaces the queued like
    await m.setLiked(4, true, () => server.setLiked(4, true));
    expect(m.snapshot.pendingSync, 3);
    expect(m.snapshot.online, isFalse);
    expect(server.received, isEmpty);

    // The server is back but refuses one action: it's dropped, the rest go out in order.
    server.networkDown = false;
    await m.checkin();
    expect(server.received, ['play 3 4000', 'like 3 false', 'like 4 true']);
    expect(m.snapshot.pendingSync, 0);
    expect(m.snapshot.online, isTrue);

    // Errors other than the network are not queued.
    server.actionError = const NotFoundException();
    expect(() => m.setLiked(5, true, () => server.setLiked(5, true)), throwsA(isA<NotFoundException>()));
  });

  test('a network error mid-flush keeps the rest queued', () async {
    final m = await start();
    server.networkDown = true;
    for (var i = 1; i <= 3; i++) {
      await m.setLiked(i, true, () => server.setLiked(i, true));
    }
    server.networkDown = false;
    var calls = 0;
    final flaky = _Flaky(server, () => ++calls == 2);
    final m2 = DownloadManager(env: env(), backend: () => flaky, clock: () => now);
    open.add(m2);
    await m.dispose();
    open.remove(m);
    await m2.start();
    await m2.flush();
    expect(server.received, ['like 1 true']);
    await waitFor(m2, (s) => s.pendingSync == 2);
  });

  test('auto-download Liked Songs follows likes', () async {
    final t1 = server.add(1, 1000), t2 = server.add(2, 1000);
    server.likedTracks = [t1, t2];
    final m = await start();
    await m.setSettings(m.settings.copyWith(autoLiked: true));
    await waitFor(m, (s) => s.doneCount == 2, 'liked downloaded');
    expect(m.snapshot.items.every((i) => i.source == DownloadSource.liked), isTrue);
    server.likedTracks = [t2];
    await m.syncLiked();
    expect(m.snapshot.items.map((i) => i.id), [2]);
  });

  group('keep recently played', () {
    test('off: plays keep nothing', () async {
      final t = server.add(1, 1000);
      final m = await start();
      await m.keepPlayed(t);
      expect(m.snapshot.items, isEmpty);
    });

    test('keeps played songs within their space, least recently played first', () async {
      final tracks = [for (var i = 1; i <= 3; i++) server.add(i, 400 * 1024)];
      final m = await start();
      await m.setSettings(m.settings.copyWith(autoRecent: true, recentMb: 1, concurrency: 1));
      await m.keepPlayed(tracks[0]);
      await waitFor(m, (s) => s.item(1)?.isDone ?? false);
      await m.keepPlayed(tracks[1]);
      await waitFor(m, (s) => s.item(2)?.isDone ?? false);
      expect(m.snapshot.items.every((i) => i.source == DownloadSource.recent), isTrue);
      await m.keepPlayed(tracks[0]); // played again: now the most recent
      await m.keepPlayed(tracks[2]);
      await waitFor(m, (s) => s.item(3)?.isDone ?? false);
      expect(m.snapshot.items.map((i) => i.id).toSet(), {1, 3}, reason: '2 was played least recently');
      expect(await m.localFile(2), isNull);
    });

    test('songs on this device are never downloaded', () async {
      final m = await start();
      await m.setSettings(m.settings.copyWith(autoRecent: true));
      await m.keepPlayed(Track.fromJson(trackJson(-5)));
      expect(m.snapshot.items, isEmpty);
    });

    test('under the storage limit, kept plays go before chosen downloads', () async {
      final a = server.add(1, 600 * 1024), b = server.add(2, 600 * 1024);
      final m = await start();
      await m.setSettings(m.settings.copyWith(autoRecent: true, limitMb: 1, concurrency: 1));
      await m.keepPlayed(a);
      await waitFor(m, (s) => s.item(1)?.isDone ?? false);
      now += 10;
      await m.addTracks([b]);
      await waitFor(m, (s) => s.item(2)?.isDone ?? false);
      expect(m.snapshot.items.map((i) => i.id), [2]);
    });

    test('a manual download outranks it; turning it off removes only kept plays', () async {
      final a = server.add(1, 1000), b = server.add(2, 1000);
      final m = await start();
      await m.setSettings(m.settings.copyWith(autoRecent: true));
      await m.keepPlayed(a);
      await m.keepPlayed(b);
      await waitFor(m, (s) => s.doneCount == 2);
      await m.addTracks([b]);
      expect(m.snapshot.item(2)!.source, DownloadSource.manual);
      await m.setSettings(m.settings.copyWith(autoRecent: false));
      expect(m.snapshot.items.map((i) => i.id), [2]);
    });
  });

  test('settings round-trip', () {
    const s = DownloadSettings(autoRecent: true, recentMb: 5120);
    expect(DownloadSettings.fromJson(s.toJson()), s);
    expect(DownloadSettings.fromJson(const {}).autoRecent, isFalse);
  });

  test('sign-out wipes downloads, the key and the queue', () async {
    final t = server.add(1, 1000);
    final m = await start();
    await m.addTracks([t]);
    await waitFor(m, (s) => s.item(1)?.isDone ?? false);
    await m.wipe();
    expect(m.snapshot.items, isEmpty);
    expect(keys.value, isNull);
    expect(m.debugDir.listSync(), isEmpty);
    expect(m.snapshot.lock, LockReason.checkin);
  });

  // ---------- regressions ----------

  group('resume validation', () {
    test('a cut-off live transcode is never resumed against the finished file', () async {
      final t = server.add(5, 3 * mcacheChunk + 1234);
      server.live[5] = liveSample(3 * mcacheChunk + 4321, 5);
      server.dropAt = 2 * mcacheChunk + 999;
      final m = await start();
      await m.addTracks([t]);
      await waitFor(m, (s) => s.item(5)?.waitingToRetry ?? false, 'retry scheduled');
      server.finishTranscode(5); // the cached faststart file now answers
      now += 31;
      await m.checkin();
      await waitFor(m, (s) => s.item(5)?.isDone ?? false, 'done');
      expect(server.ranges, [0, 0], reason: 'no validator, so no Range: start over');
      expect(server.ifRanges, [null, null]);
      expect(decrypted((await m.localFile(5))!), server.audio[5]);
    });

    test('a changed file (new ETag) restarts from byte 0 via If-Range', () async {
      final t = server.add(5, 3 * mcacheChunk + 1234);
      server.dropAt = 2 * mcacheChunk + 999;
      final m = await start();
      await m.addTracks([t]);
      await waitFor(m, (s) => s.item(5)?.waitingToRetry ?? false);
      final oldTag = server.etagOf(5);
      server
        ..audio[5] = sample(3 * mcacheChunk + 1234, 99)
        ..version[5] = 2;
      now += 31;
      await m.checkin();
      await waitFor(m, (s) => s.item(5)?.isDone ?? false);
      expect(server.ifRanges, [null, oldTag]);
      expect(decrypted((await m.localFile(5))!), server.audio[5], reason: 'never old + new bytes');
    });

    test('a 206 for a different representation is rejected and restarted', () async {
      final t = server.add(5, 3 * mcacheChunk + 1234);
      server
        ..dropAt = 2 * mcacheChunk + 999
        ..ignoreIfRange = true;
      final m = await start();
      await m.addTracks([t]);
      await waitFor(m, (s) => s.item(5)?.waitingToRetry ?? false);
      server
        ..audio[5] = sample(3 * mcacheChunk + 1234, 77)
        ..version[5] = 2;
      now += 31;
      await m.checkin();
      await waitFor(m, (s) => s.item(5)?.isDone ?? false);
      expect(server.ranges.first, 0);
      expect(server.ranges.last, 0, reason: 'the mismatching 206 is dropped, then a full fetch');
      expect(decrypted((await m.localFile(5))!), server.audio[5]);
    });

    test('a body that is not a whole audio file is not kept', () async {
      final t = server.add(5, 5000);
      server.audio[5] = Uint8List(5000); // no ftyp/moov
      final m = await start();
      await m.addTracks([t]);
      await waitFor(m, (s) => (s.item(5)?.attempts ?? 0) >= 1, 'rejected');
      expect(m.snapshot.item(5)!.isDone, isFalse);
      expect(m.snapshot.item(5)!.error, contains('damaged'));
      expect(await m.localFile(5), isNull);
    });
  });

  group('session end locks, never wipes', () {
    test('revoked: key wiped, files stay on disk', () async {
      final t = server.add(1, 5000);
      final m = await start();
      await m.addTracks([t]);
      await waitFor(m, (s) => s.item(1)?.isDone ?? false);
      server.checkinError = const UnauthorizedException();
      await m.checkin();
      expect(m.snapshot.lock, LockReason.revoked);
      expect(m.snapshot.items.map((i) => i.id), [1]);
      expect(m.debugDir.listSync(), isNotEmpty);
    });

    test('expiry locks as signed out; the same account unlocks, another wipes', () async {
      final t = server.add(1, 5000);
      final m = await start();
      await m.sessionStarted('srv#1');
      await m.addTracks([t]);
      await waitFor(m, (s) => s.item(1)?.isDone ?? false);

      await m.sessionEnded();
      await waitFor(m, (s) => s.lock == LockReason.signedOut, 'signed-out lock');
      expect(await m.lockNow(), LockReason.signedOut);
      expect(await m.localFile(1), isNull);
      expect(m.snapshot.items.single.isDone, isTrue, reason: 'kept');
      expect(m.debugDir.listSync(), isNotEmpty);

      await m.sessionStarted('srv#1');
      await waitFor(m, (s) => s.lock == null, 'unlocked again');
      expect(decrypted((await m.localFile(1))!), server.audio[1]);

      await m.sessionStarted('srv#2');
      expect(m.snapshot.items, isEmpty);
      expect(m.debugDir.listSync(), isEmpty);
    });
  });

  group('tampered downloads', () {
    test('a file that fails to decrypt is deleted, marked failed and reported', () async {
      final t = server.add(5, 3 * mcacheChunk + 10);
      final m = await start();
      await m.addTracks([t]);
      await waitFor(m, (s) => s.item(5)?.isDone ?? false);
      final f = (await m.localFile(5))!;
      final raw = File(f.path).readAsBytesSync();
      raw[mcacheHeader + mcacheChunk + 28 + 500] ^= 1; // inside chunk 1
      File(f.path).writeAsBytesSync(raw);

      final reported = m.damaged.first;
      await m.verifyOnce(5);
      expect((await reported.timeout(const Duration(seconds: 5))).id, 5);
      expect(stateOf(m, 5), DownloadState.failed);
      expect(File(f.path).existsSync(), isFalse);
      expect(await m.localFile(5), isNull);

      await m.retry([5]);
      await waitFor(m, (s) => s.item(5)?.isDone ?? false, 'downloaded again');
      expect(decrypted((await m.localFile(5))!), server.audio[5]);
    });
  });

  group('offline detection', () {
    test('a network error anywhere flips offline at once; the next answer flushes', () async {
      final m = await start();
      expect(m.snapshot.online, isTrue);
      m.reportReachable(false);
      await waitFor(m, (s) => !s.online, 'offline');
      await m.setLiked(3, true, () => server.setLiked(3, true));
      expect(server.received, isEmpty, reason: 'queued, not sent while offline');
      expect(m.snapshot.pendingSync, 1);

      final before = server.checkins;
      m.reportReachable(true);
      await waitFor(m, (s) => s.online && s.pendingSync == 0, 'back online');
      expect(server.checkins, before + 1);
      expect(server.received, ['like 3 true']);
    });

    test('Liked Songs offline falls back to the last list plus offline likes', () async {
      final t1 = server.add(1, 1000), t2 = server.add(2, 1000);
      server.likedTracks = [t1];
      final m = await start();
      await m.addTracks([t2]);
      expect((await m.liked(server.liked)).map((t) => t.id), [1]);
      server.networkDown = true;
      expect((await m.liked(server.liked)).map((t) => t.id), [1]);
      expect(m.snapshot.online, isFalse);
      await m.setLiked(2, true, () => server.setLiked(2, true));
      await m.setLiked(1, false, () => server.setLiked(1, false));
      expect((await m.liked(server.liked)).map((t) => t.id), [2]);
    });

    test('Liked Songs is remembered at check-in, without opening it online first', () async {
      final t1 = server.add(1, 1000);
      server.likedTracks = [t1];
      final m = await start();
      await m.checkin();
      server.networkDown = true;
      Future<List<Track>> never() => throw StateError('offline: no fetch');
      m.reportReachable(false);
      expect((await m.liked(never)).map((t) => t.id), [1]);
    });
  });
}

/// Fails with a network error when [failNow] says so.
class _Flaky implements OfflineBackend {
  _Flaky(this.inner, this.failNow);
  final FakeServer inner;
  final bool Function() failNow;

  @override
  Future<void> setLiked(Id trackId, bool liked) async {
    if (failNow()) throw const NetworkException('down');
    return inner.setLiked(trackId, liked);
  }

  @override
  Future<DeviceCheckin> checkin() => Completer<DeviceCheckin>().future; // never answers
  @override
  Future<FetchResponse> fetch(Uri url, {int from = 0, String? ifRange}) =>
      inner.fetch(url, from: from, ifRange: ifRange);
  @override
  Future<List<Track>> liked() => inner.liked();
  @override
  Future<void> reportPlay(PlayReport report) => inner.reportPlay(report);
  @override
  Future<StreamUrl> streamUrl(Id trackId, Tier tier) => inner.streamUrl(trackId, tier);
}
