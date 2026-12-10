// The .mcache format: round trips, random access, tamper detection, resume, and byte
// compatibility with the old desktop client (fixture written by app/src-tauri/src/mcache.rs).
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/offline/mcache.dart';

Uint8List sample(int n) => Uint8List.fromList(List<int>.generate(n, (i) => i * 31 % 251));

const _nonceTag = 12 + 16;
const _sealed = mcacheChunk + _nonceTag;

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('mcache'));
  tearDown(() => dir.deleteSync(recursive: true));

  String path(String name) => '${dir.path}/$name';

  void encrypt(String p, DownloadKey key, Uint8List data) {
    final w = McacheWriter.create(p, key);
    for (var i = 0; i < data.length; i += 10000) {
      w.add(data.sublist(i, (i + 10000).clamp(0, data.length)));
    }
    expect(w.finish(), data.length);
  }

  group('key derivation (matches the Rust client)', () {
    test('fingerprint and licence HMAC', () {
      final k = DownloadKey.derive('test-download-key');
      expect(k.fingerprint, '5ba8325aaa26a382');
      expect(k.sign('hello'.codeUnits), 'ab2e6eb190e66db7dc84c6cf04e7cbb6559eb290ff95b41cee4f47f567be72eb');
      expect(k.verify('hello'.codeUnits, k.sign('hello'.codeUnits)), isTrue);
      expect(k.verify('hellO'.codeUnits, k.sign('hello'.codeUnits)), isFalse);
      expect(k.verify('hello'.codeUnits, 'zz'), isFalse);
    });

    test('decrypts a file written by the old client', () {
      final r = McacheReader.open(
        'test/features/offline/fixtures/rust_v1.mcache',
        DownloadKey.derive('test-download-key'),
      );
      expect(r.length, 66000);
      expect(r.readAll(), sample(66000));
      r.close();
    });
  });

  test('round trip at chunk boundaries', () {
    final key = DownloadKey.derive('k1');
    for (final n in [0, 1, mcacheChunk - 1, mcacheChunk, mcacheChunk + 1, 3 * mcacheChunk + 777]) {
      final p = path('a$n.mcache');
      final data = sample(n);
      encrypt(p, key, data);
      final r = McacheReader.open(p, key);
      expect(r.length, n);
      expect(r.readAll(), data, reason: 'size $n');
      r.close();
    }
  });

  test('random access across chunk boundaries', () {
    final key = DownloadKey.derive('k1');
    final p = path('b.mcache');
    final data = sample(5 * mcacheChunk + 123);
    encrypt(p, key, data);
    final r = McacheReader.open(p, key);
    for (final (s, e) in [
      (mcacheChunk - 10, mcacheChunk + 10),
      (100, 3 * mcacheChunk + 5),
      (5 * mcacheChunk, 5 * mcacheChunk + 123),
      (7, 8),
      (0, 1 << 40),
    ]) {
      final got = BytesBuilder()..add([for (final part in r.range(s, e)) ...part]);
      expect(got.takeBytes(), data.sublist(s, e.clamp(0, data.length)));
    }
    r.close();
  });

  test('wrong key, flipped bit, swapped chunks and truncation all fail', () {
    final key = DownloadKey.derive('k1');
    final p = path('c.mcache');
    encrypt(p, key, sample(3 * mcacheChunk + 50));
    final orig = File(p).readAsBytesSync();

    final wrong = McacheReader.open(p, DownloadKey.derive('other'));
    expect(() => wrong.chunk(0), throwsA(isA<McacheException>()));
    wrong.close();

    // One ciphertext bit in chunk 1.
    final flipped = Uint8List.fromList(orig);
    flipped[mcacheHeader + _sealed + 40] ^= 1;
    File(p).writeAsBytesSync(flipped);
    var r = McacheReader.open(p, key);
    expect(r.chunk(0), hasLength(mcacheChunk));
    expect(() => r.chunk(1), throwsA(isA<McacheException>()));
    r.close();

    // Chunks 0 and 1 swapped.
    final swapped = Uint8List.fromList(orig)
      ..setRange(mcacheHeader, mcacheHeader + _sealed, orig, mcacheHeader + _sealed)
      ..setRange(mcacheHeader + _sealed, mcacheHeader + 2 * _sealed, orig, mcacheHeader);
    File(p).writeAsBytesSync(swapped);
    r = McacheReader.open(p, key);
    expect(() => r.chunk(0), throwsA(isA<McacheException>()));
    expect(() => r.chunk(1), throwsA(isA<McacheException>()));
    r.close();

    // Last chunk dropped: the new last chunk was not sealed as last.
    File(p).writeAsBytesSync(orig.sublist(0, mcacheHeader + 3 * _sealed));
    r = McacheReader.open(p, key);
    expect(() => r.chunk(2), throwsA(isA<McacheException>()));
    r.close();

    // The file id is bound in: a chunk moved into another file fails.
    final p2 = path('c2.mcache');
    encrypt(p2, key, sample(3 * mcacheChunk + 50));
    final other = File(p2).readAsBytesSync()..setRange(mcacheHeader, mcacheHeader + _sealed, orig, mcacheHeader);
    File(p2).writeAsBytesSync(other);
    r = McacheReader.open(p2, key);
    expect(() => r.chunk(0), throwsA(isA<McacheException>()));
    r.close();

    // Not an mcache file at all.
    File(p).writeAsBytesSync([1, 2, 3]);
    expect(() => McacheReader.open(p, key), throwsA(isA<McacheException>()));
  });

  test('resume drops a half-written chunk and continues byte-identical', () {
    final key = DownloadKey.derive('k1');
    final p = path('d.mcache.part');
    final data = sample(4 * mcacheChunk + 999);
    final w = McacheWriter.create(p, key)..add(data.sublist(0, 2 * mcacheChunk + 500));
    w.close(); // interrupted: 2 sealed chunks on disk, 500 bytes lost
    File(p).writeAsBytesSync([1, 2, 3], mode: FileMode.append); // torn write
    final (w2, at) = McacheWriter.resume(p, key);
    expect(at, 2 * mcacheChunk);
    w2
      ..add(data.sublist(at))
      ..finish();
    final r = McacheReader.open(p, key);
    expect(r.readAll(), data);
    r.close();
  });

  test('ciphertext does not look like audio', () {
    final key = DownloadKey.derive('k1');
    final p = path('e.mcache');
    final fake = Uint8List.fromList([0, 0, 0, 0x20, ...'ftypM4A '.codeUnits, ...'moov'.codeUnits, ...sample(5000)]);
    encrypt(p, key, fake);
    final b = File(p).readAsBytesSync();
    bool has(String s) {
      final n = s.codeUnits;
      for (var i = 0; i + n.length <= b.length; i++) {
        var ok = true;
        for (var j = 0; j < n.length && ok; j++) {
          ok = b[i + j] == n[j];
        }
        if (ok) return true;
      }
      return false;
    }

    expect(has('ftyp') || has('moov') || has('mdat'), isFalse);
  });
}
