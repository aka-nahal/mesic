import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/api/api_error.dart';
import 'package:mesic/core/visualizer/spectrum_store.dart';

import '../../helpers.dart';

void main() {
  test('keeps the last four timelines in memory', () async {
    final store = SpectrumStore.memoryOnly();
    var fetches = 0;
    Future<Uint8List> fetch() async {
      fetches++;
      return spectrumBytes(frames: 5);
    }

    for (var id = 1; id <= 5; id++) {
      await store.load(id, fetch);
    }
    expect(fetches, 5);
    expect(store.peek(1), isNull, reason: 'the oldest is gone');
    expect(store.peek(5), isNotNull);
    await store.load(2, fetch);
    expect(fetches, 5, reason: 'still in memory');
    await store.load(1, fetch);
    expect(fetches, 6);
  });

  test('a 404 gives null, not a throw (and is not asked again right away)', () async {
    final store = SpectrumStore.memoryOnly();
    var fetches = 0;
    Future<Uint8List> missing() async {
      fetches++;
      throw const NotFoundException();
    }

    expect(await store.load(9, missing), isNull);
    expect(await store.load(9, missing), isNull);
    expect(fetches, 1);
    expect(await store.load(10, () async => throw const NetworkException('down')), isNull);
    expect(await store.load(11, () async => Uint8List.fromList([1, 2, 3])), isNull, reason: 'damaged body');
  });

  test('a pinned copy survives a cache clear, and forget deletes it', () async {
    final tmp = await Directory.systemTemp.createTemp('spectra');
    addTearDown(() => tmp.delete(recursive: true));
    final cache = Directory('${tmp.path}/cache')..createSync();
    final pinned = Directory('${tmp.path}/pinned')..createSync();
    final store = SpectrumStore(cacheDir: () async => cache, pinnedDir: () async => pinned);
    await store.pin(3, () async => spectrumBytes(frames: 8));
    expect(File('${pinned.path}/3.msp').existsSync(), isTrue);

    await store.clearCache();
    final again = await store.load(3, () async => throw const NetworkException('offline'));
    expect(again?.frameCount, 8, reason: 'read back from the pinned copy, offline');

    await store.forget(3);
    expect(File('${pinned.path}/3.msp').existsSync(), isFalse);

    // The cache gets a copy of what was fetched.
    await store.load(4, () async => spectrumBytes(frames: 6));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(File('${cache.path}/4.msp').existsSync(), isTrue);
    await store.forget(null);
  });

  test('a timeout is not remembered as "no analysis": the next play asks again', () async {
    final store = SpectrumStore.memoryOnly();
    var fetches = 0;
    expect(
      await store.load(5, () async {
        fetches++;
        throw const NetworkException('timed out');
      }),
      isNull,
    );
    expect(await store.load(5, () async => spectrumBytes(frames: 4)), isNotNull);
    expect(fetches, 1);
  });

  test('pins run one at a time, keep only the pinned copy, and retry after a network failure', () async {
    final tmp = await Directory.systemTemp.createTemp('spectra');
    addTearDown(() => tmp.delete(recursive: true));
    final cache = Directory('${tmp.path}/cache')..createSync();
    final pinned = Directory('${tmp.path}/pinned')..createSync();
    final store = SpectrumStore(cacheDir: () async => cache, pinnedDir: () async => pinned);
    var running = 0;
    var most = 0;
    var offline = true;
    Future<Uint8List> fetch() async {
      running++;
      most = running > most ? running : most;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      running--;
      if (offline) throw const NetworkException('offline');
      return spectrumBytes(frames: 3);
    }

    // A burst, as a finished download batch sends.
    await Future.wait([for (var id = 1; id <= 6; id++) store.pin(id, fetch)]);
    expect(most, 1, reason: 'one analysis at a time');
    expect(store.pendingPins, hasLength(6), reason: 'kept for later');

    offline = false;
    store.retryPins();
    for (var i = 0; i < 100 && store.pendingPins.isNotEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(store.pendingPins, isEmpty);
    for (var id = 1; id <= 6; id++) {
      expect(File('${pinned.path}/$id.msp').existsSync(), isTrue);
      expect(File('${cache.path}/$id.msp').existsSync(), isFalse, reason: 'not stored twice');
    }
    await store.forget(null);
  });

  test('each server gets its own folder', () {
    final a = SpectrumStore.scopeOf(Uri.parse('https://music.home/'));
    final b = SpectrumStore.scopeOf(Uri.parse('https://friend.example/'));
    expect(a, isNot(b));
    expect(a, SpectrumStore.scopeOf(Uri.parse('https://music.home/')));
    expect(a, matches(RegExp(r'^[0-9a-f]{8}$')));
  });
}
