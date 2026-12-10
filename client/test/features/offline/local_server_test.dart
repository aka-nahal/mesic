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
    final key = DownloadKey.derive('local-server-key');
    final client = HttpClient();

    setUp(() {
      dir = Directory.systemTemp.createTempSync('localserver');
      plain = Uint8List.fromList([for (var i = 0; i < 2 * mcacheChunk + 777; i++) (i * 7) % 256]);
      final path = '${dir.path}/a.mcache';
      McacheWriter.create(path, key)
        ..add(plain)
        ..finish();
      server = LocalAudioServer((id) async => id == 7 ? LocalTrackFile(path: path, mime: 'audio/mp4', key: key) : null);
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

    test('whole file, ranges across chunks, HEAD and 416', () async {
      final url = await server.urlFor(7);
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
      final url = await server.urlFor(7);
      final (other, _) = await get(await server.urlFor(8));
      expect(other.statusCode, 404);
      final (forged, _) = await get(url.replace(path: '/0000/7'));
      expect(forged.statusCode, 404);
    });
  });
}
