// Which server address the app ends up using: redirects, and filling the address in again.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/api/mesic_api.dart';
import 'package:mesic/core/api/server_url.dart';

/// A server on this machine that answers `version`, below [prefix].
Future<HttpServer> _mesic(List<String> log, {String prefix = ''}) async {
  final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  s.listen((r) async {
    log.add('${r.method} ${r.uri.path}');
    r.response.statusCode = r.uri.path == '$prefix/api/v1/version' ? 200 : 404;
    r.response.headers.contentType = ContentType.json;
    r.response.write(jsonEncode({'version': '0.3.10', 'commit': null}));
    await r.response.close();
  });
  addTearDown(() => s.close(force: true));
  return s;
}

/// A proxy that sends everything to [location].
Future<HttpServer> _redirect(String Function(Uri uri) location) async {
  final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  s.listen((r) async {
    r.response.statusCode = HttpStatus.permanentRedirect;
    r.response.headers.set(HttpHeaders.locationHeader, location(r.uri));
    await r.response.close();
  });
  addTearDown(() => s.close(force: true));
  return s;
}

void main() {
  group('probe follows a redirect to the address that answered', () {
    test('another origin (http to https on a proxy)', () async {
      final log = <String>[];
      final real = await _mesic(log);
      final front = await _redirect((u) => 'http://127.0.0.1:${real.port}$u');
      final (server, v) = await MesicApi(server: Uri.parse('http://127.0.0.1:${front.port}/')).probe();
      expect(server, Uri.parse('http://127.0.0.1:${real.port}/'));
      expect(v.version, '0.3.10');
      expect(log, ['GET /api/v1/version']);
    });

    test('a server below a path', () async {
      final real = await _mesic([], prefix: '/mesic');
      final front = await _redirect((u) => 'http://127.0.0.1:${real.port}/mesic$u');
      final (server, _) = await MesicApi(server: Uri.parse('http://127.0.0.1:${front.port}/')).probe();
      expect(server, Uri.parse('http://127.0.0.1:${real.port}/mesic/'));
    });

    test('no redirect: the address as given', () async {
      final real = await _mesic([], prefix: '/mesic');
      final given = Uri.parse('http://127.0.0.1:${real.port}/mesic/');
      expect((await MesicApi(server: given).probe()).$1, given);
    });
  });

  group('redirectedServer', () {
    final https = Uri.parse('https://music.test/');
    Uri to(Uri from, List<String> locations) => redirectedServer(from, [for (final l in locations) Uri.parse(l)]);

    test('follows relative and chained locations', () {
      expect(to(https, ['/mesic/api/v1/version']), Uri.parse('https://music.test/mesic/'));
      expect(
        to(Uri.parse('http://music.test/'), ['https://music.test/api/v1/version', '//www.music.test/api/v1/version']),
        Uri.parse('https://www.music.test/'),
      );
    });

    test('never from https to http, nor to something that is not the version endpoint', () {
      expect(to(https, ['http://music.test/api/v1/version']), https);
      expect(to(https, ['http://music.test/api/v1/version', 'https://other.test/api/v1/version']), https);
      expect(to(https, ['https://sso.test/login']), https);
    });
  });

  test('the address filled in again reads back as the same server', () {
    for (final s in [
      'https://music.example.com/',
      'http://music.example.com/',
      'http://192.168.1.5:8080/',
      'https://192.168.1.5:8443/',
      'https://nas.local/mesic/',
    ]) {
      final uri = Uri.parse(s);
      expect((parseServerUrl(editableServer(uri)) as ValidServerUrl).uri, uri, reason: s);
    }
    expect(editableServer(Uri.parse('https://music.example.com/')), 'music.example.com');
  });
}
