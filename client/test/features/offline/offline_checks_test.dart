// Pieces of the offline engine that sit outside the queue: the app-wide reachability signal
// that flips offline mode, and the container check that keeps spliced downloads out.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/api/api_error.dart';
import 'package:mesic/core/api/mesic_api.dart';
import 'package:mesic/core/offline/crypto_worker.dart';

import 'fake_server.dart';

void main() {
  group('reachability', () {
    test('a refused connection reports false, any answer reports true', () async {
      final seen = <bool>[];
      final sub = MesicApi.reachability.listen(seen.add);
      final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = closed.port;
      await closed.close();
      final down = MesicApi(server: Uri.parse('http://127.0.0.1:$port/'));
      await expectLater(down.version(), throwsA(isA<NetworkException>()));

      final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      http.listen((r) {
        r.response
          ..statusCode = 404
          ..headers.contentType = ContentType.json
          ..write('{"error":"nope"}');
        unawaited(r.response.close());
      });
      final up = MesicApi(server: Uri.parse('http://127.0.0.1:${http.port}/'));
      await expectLater(up.version(), throwsA(isNot(isA<NetworkException>())));
      await Future<void>.delayed(Duration.zero);
      expect(
        seen,
        [false],
        reason:
            'an HTTP error still means the server is there, but only '
            'successful answers report true',
      );
      await sub.cancel();
      await http.close(force: true);
    });
  });

  group('container check', () {
    String? check(Uint8List b, String mime, [int piece = 7000]) {
      final c = ContainerCheck(mime);
      for (var i = 0; i < b.length; i += piece) {
        c.add(b.sublist(i, i + piece > b.length ? b.length : i + piece));
      }
      return c.finish();
    }

    test('whole MP4s pass, faststart and fragmented', () {
      expect(check(sample(300000), 'audio/mp4'), isNull);
      expect(check(liveSample(300000), 'audio/mp4'), isNull);
    });

    test('a live head spliced onto a cached tail fails', () {
      final live = liveSample(300000), cached = sample(300000);
      final spliced = Uint8List.fromList([...live.sublist(0, 131072), ...cached.sublist(131072)]);
      expect(check(spliced, 'audio/mp4'), isNotNull);
    });

    test('truncated, empty and wrong-magic files fail', () {
      expect(check(sample(300000).sublist(0, 200000), 'audio/mp4'), 'incomplete audio file');
      expect(check(Uint8List(0), 'audio/mp4'), 'empty file');
      expect(check(Uint8List.fromList('fLaC....'.codeUnits), 'audio/flac'), isNull);
      expect(check(Uint8List.fromList('OggS....'.codeUnits), 'audio/flac'), isNotNull);
    });
  });
}
