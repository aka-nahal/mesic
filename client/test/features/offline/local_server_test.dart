// The loopback server that feeds downloaded tracks to the audio engine: Range parsing and
// on-the-fly decryption across chunk boundaries.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/offline/download_manager.dart' show LocalTrackFile;
import 'package:mesic/core/offline/local_server.dart';
import 'package:mesic/core/offline/mcache.dart';

void main() {
  group('parseRange', () {
    test('forms', () {
      expect(parseRange(null, 100), isNull);
      expect(parseRange('bytes=0-', 100), (0, 100));
      expect(parseRange('bytes=10-19', 100), (10, 20));
      expect(parseRange('bytes=90-500', 100), (90, 100));
      expect(parseRange('bytes=-10', 100), (90, 100));
      expect(parseRange('bytes = 5 - 6', 100), (5, 7));
    });

    test('unsatisfiable or malformed', () {
      expect(parseRange('bytes=100-', 100), isNull);
      expect(parseRange('bytes=20-10', 100), isNull);
      expect(parseRange('bytes=-0', 100), isNull);
      expect(parseRange('items=0-1', 100), isNull);
      expect(parseRange('bytes=0-1,5-6', 100), isNull);
    });
  });

  group('serving', () {
    late Directory dir;
    late LocalAudioServer server;
    late Uint8List plain;
    late LocalTrackFile file;
    final key = DownloadKey.derive('local-server-key');
    final client = HttpClient();

    setUp(() {
      dir = Directory.systemTemp.createTempSync('localserver');
      plain = Uint8List.fromList([for (var i = 0; i < 2 * mcacheChunk + 777; i++) (i * 7) % 256]);
      final path = '${dir.path}/a.mcache';
      McacheWriter.create(path, key)
        ..add(plain)
        ..finish();
      file = LocalTrackFile(path: path, mime: 'audio/mp4', key: key);
      server = LocalAudioServer();
    });

    tearDown(() async {
      await server.close();
      dir.deleteSync(recursive: true);
    });

    Future<(HttpClientResponse, Uint8List)> get(Uri url, {String? range, String method = 'GET'}) async {
      final req = await client.openUrl(method, url);
      if (range != null) req.headers.set(HttpHeaders.rangeHeader, range);
      final res = await req.close();
      final body = BytesBuilder(copy: false);
      await res.forEach(body.add);
      return (res, body.takeBytes());
    }

    /// Flips one ciphertext byte inside chunk [i].
    void tamper(int i) {
      final f = File(file.path);
      final b = f.readAsBytesSync();
      b[mcacheHeader + i * (mcacheChunk + 28) + 100] ^= 0x40;
      f.writeAsBytesSync(b);
    }

    test('whole file, ranges across chunks, HEAD and 416', () async {
      final url = await server.urlFor(7, file);
      expect(url.host, '127.0.0.1');

      final (all, allBody) = await get(url);
      expect(all.statusCode, 200);
      expect(all.headers.value(HttpHeaders.acceptRangesHeader), 'bytes');
      expect(allBody, plain);

      final s = mcacheChunk - 5, e = mcacheChunk + 10;
      final (part, partBody) = await get(url, range: 'bytes=$s-$e');
      expect(part.statusCode, 206);
      expect(part.headers.value(HttpHeaders.contentRangeHeader), 'bytes $s-$e/${plain.length}');
      expect(partBody, plain.sublist(s, e + 1));

      final (tail, tailBody) = await get(url, range: 'bytes=-100');
      expect(tailBody, plain.sublist(plain.length - 100));
      expect(tail.statusCode, 206);

      final (head, headBody) = await get(url, method: 'HEAD');
      expect(head.contentLength, plain.length);
      expect(headBody, isEmpty);

      final (bad, _) = await get(url, range: 'bytes=${plain.length}-');
      expect(bad.statusCode, 416);
      expect(bad.headers.value(HttpHeaders.contentRangeHeader), 'bytes */${plain.length}');
    });

    test('wrong token or unknown track is 404', () async {
      final url = await server.urlFor(7, file);
      final (other, _) = await get(url.replace(path: url.path.replaceFirst(RegExp(r'/7$'), '/8')));
      expect(other.statusCode, 404);
      final (forged, _) = await get(url.replace(path: '/0000/7'));
      expect(forged.statusCode, 404);
      await server.forget(7);
      final (gone, _) = await get(url);
      expect(gone.statusCode, 404);
    });

    test('damage in the first chunk asked for is a clean error, reported once', () async {
      final url = await server.urlFor(7, file);
      final reports = <int>[];
      final sub = server.damaged.listen(reports.add);
      tamper(0);
      await expectLater(server.precheck(file), throwsA(isA<McacheException>()));
      final (res, body) = await get(url);
      expect(res.statusCode, 500, reason: 'no audio and no endless buffering');
      expect(body, isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(reports, [7]);
      await sub.cancel();
    });

    test('damage later in the file cuts the connection instead of a short silent read', () async {
      final url = await server.urlFor(7, file);
      final reports = <int>[];
      final sub = server.damaged.listen(reports.add);
      tamper(1);
      await server.precheck(file); // header, first and last chunk are fine
      Object? error;
      var got = 0;
      try {
        final (res, body) = await get(url);
        expect(res.statusCode, 200);
        got = body.length;
      } catch (e) {
        error = e;
      }
      expect(error != null || got < plain.length, isTrue, reason: 'never a complete-looking response');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(reports, [7]);
      // A range that starts in the damaged chunk is refused up front.
      final (ranged, _) = await get(url, range: 'bytes=${mcacheChunk + 10}-');
      expect(ranged.statusCode, 500);
      await sub.cancel();
    });
  });
}
