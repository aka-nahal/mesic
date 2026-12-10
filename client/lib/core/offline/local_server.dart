// Serves downloaded tracks to the audio engine over loopback HTTP, decrypting on the fly
// (port of app/src-tauri/src/localserver.rs). The URL carries a random per-process token, so
// other apps on the device can't read the files through it. Supports HEAD and Range, which
// the platform players need for seeking.
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../models/models.dart';
import 'download_manager.dart' show LocalTrackFile;
import 'mcache.dart';

typedef LocalFileResolver = Future<LocalTrackFile?> Function(Id trackId);

class LocalAudioServer {
  LocalAudioServer(this.resolve);

  final LocalFileResolver resolve;
  final String _token = hexOf(randomBytes(16));
  HttpServer? _server;
  Future<HttpServer>? _starting;

  /// `http://127.0.0.1:<port>/<token>/<id>` for [trackId].
  Future<Uri> urlFor(Id trackId) async {
    final s = await (_starting ??= _start());
    return Uri(scheme: 'http', host: s.address.address, port: s.port, path: '/$_token/$trackId');
  }

  Future<HttpServer> _start() async {
    final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    s.autoCompress = false;
    s.listen((r) => unawaited(_handle(r)), onError: (Object e) => debugPrint('Local audio server: $e'));
    return _server = s;
  }

  Future<void> close() async {
    await _server?.close(force: true);
    _server = null;
    _starting = null;
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    McacheReader? reader;
    try {
      final seg = req.uri.pathSegments;
      if ((req.method != 'GET' && req.method != 'HEAD') || seg.length != 2 || seg[0] != _token) {
        res.statusCode = HttpStatus.notFound;
        return;
      }
      final id = int.tryParse(seg[1].split('.').first);
      final file = id == null ? null : await resolve(id);
      if (file == null) {
        res.statusCode = HttpStatus.notFound;
        return;
      }
      try {
        reader = McacheReader.open(file.path, file.key);
      } on Object {
        res.statusCode = HttpStatus.notFound;
        return;
      }
      final len = reader.length;
      final range = parseRange(req.headers.value(HttpHeaders.rangeHeader), len);
      res.headers
        ..set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..set(HttpHeaders.contentTypeHeader, file.mime)
        ..set(HttpHeaders.cacheControlHeader, 'no-store');
      if (range == null && req.headers.value(HttpHeaders.rangeHeader) != null) {
        res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$len');
        return;
      }
      final (start, end) = range ?? (0, len); // end exclusive
      if (range != null) {
        res.statusCode = HttpStatus.partialContent;
        res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-${end - 1}/$len');
      }
      res.contentLength = end - start;
      if (req.method == 'HEAD') return;
      var sent = 0;
      for (final part in reader.range(start, end)) {
        res.add(part);
        sent += part.length;
        // Backpressure: let the socket drain every ~256 KiB.
        if (sent >= 4 * mcacheChunk) {
          sent = 0;
          await res.flush();
        }
      }
    } on McacheException catch (e) {
      // A tampered or truncated file: stop mid-stream rather than play garbage.
      debugPrint('Local audio server: ${e.message}');
      try {
        res.statusCode = HttpStatus.internalServerError;
      } catch (_) {}
    } catch (_) {
      // Client went away (seek, skip): nothing to do.
    } finally {
      reader?.close();
      try {
        await res.close();
      } catch (_) {}
    }
  }
}

/// Parses a single `bytes=a-b` / `bytes=a-` / `bytes=-n` range against [length].
/// Returns (start, endExclusive), or null when absent or unsatisfiable.
(int, int)? parseRange(String? header, int length) {
  if (header == null) return null;
  final m = RegExp(r'^\s*bytes\s*=\s*(\d*)\s*-\s*(\d*)\s*$').firstMatch(header);
  if (m == null) return null;
  final a = m.group(1)!, b = m.group(2)!;
  if (a.isEmpty && b.isEmpty) return null;
  if (a.isEmpty) {
    final n = int.parse(b);
    if (n == 0) return null;
    return (max(0, length - n), length);
  }
  final start = int.parse(a);
  if (start >= length) return null;
  final end = b.isEmpty ? length : min(length, int.parse(b) + 1);
  if (end <= start) return null;
  return (start, end);
}
