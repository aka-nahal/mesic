// Serves downloaded tracks to the audio engine over loopback HTTP, decrypting on the fly
// (port of app/src-tauri/src/localserver.rs). The server runs in its own isolate so AES never
// runs on the UI isolate. The URL carries a random per-process token, so other apps on the
// device can't read the files through it. Supports HEAD and Range (platform players need
// them for seeking).
//
// A file that fails authentication (tampered, disk error) is answered with an error before
// any audio is sent when the damage is in the first chunk asked for; later in the file the
// connection is cut (never a silent short read). Either way [LocalAudioServer.damaged]
// reports the track so the engine can mark it for downloading again.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import '../models/models.dart';
import 'crypto_worker.dart';
import 'download_manager.dart' show LocalTrackFile;
import 'mcache.dart';

class LocalAudioServer {
  LocalAudioServer() : _rpc = IsolateRpc(_serverMain, 'mesic-local-audio');

  final IsolateRpc _rpc;
  Future<(int, String)>? _starting;

  /// Track ids whose file failed authentication while being served.
  Stream<Id> get damaged => _rpc.events.where((e) => e.first == 'damaged').map((e) => e[1]! as int);

  /// `http://127.0.0.1:<port>/<token>/<id>` serving [file] (registered for this process).
  Future<Uri> urlFor(Id trackId, LocalTrackFile file) async {
    final (port, token) = await (_starting ??= _start());
    await _rpc.call<void>('register', [trackId, file.path, file.key, file.mime]);
    return Uri(scheme: 'http', host: InternetAddress.loopbackIPv4.address, port: port, path: '/$token/$trackId');
  }

  Future<(int, String)> _start() async {
    final r = await _rpc.call<List<Object?>>('start');
    return (r[0]! as int, r[1]! as String);
  }

  /// Stops serving [trackId] (deleted, locked).
  Future<void> forget([Id? trackId]) async {
    if (_starting == null) return;
    await _rpc.call<void>('forget', [trackId]);
  }

  /// Checks the start of [file] (header, size, first and last chunk) in the server isolate:
  /// a broken file is caught before the player gets a URL.
  Future<void> precheck(LocalTrackFile file) async {
    await (_starting ??= _start());
    await _rpc.call<void>('precheck', [file.path, file.key]);
  }

  Future<void> close() async {
    _rpc.close();
    _starting = null;
  }
}

class _Entry {
  _Entry(this.path, this.key, this.mime);
  final String path;
  final DownloadKey key;
  final String mime;
}

void _serverMain(SendPort main) {
  final files = <int, _Entry>{};
  final token = hexOf(randomBytes(16));
  HttpServer? server;
  late final void Function(List<Object?>) emit;

  Future<void> handle(HttpRequest req) async {
    final res = req.response;
    McacheReader? reader;
    int? id;
    try {
      final seg = req.uri.pathSegments;
      if ((req.method != 'GET' && req.method != 'HEAD') || seg.length != 2 || seg[0] != token) {
        res.statusCode = HttpStatus.notFound;
        return;
      }
      id = int.tryParse(seg[1].split('.').first);
      final file = id == null ? null : files[id];
      if (file == null) {
        res.statusCode = HttpStatus.notFound;
        return;
      }
      try {
        reader = McacheReader.open(file.path, file.key);
      } on McacheException {
        emit(['damaged', id]);
        res.statusCode = HttpStatus.internalServerError;
        return;
      } on Object {
        res.statusCode = HttpStatus.notFound;
        return;
      }
      final len = reader.length;
      final header = req.headers.value(HttpHeaders.rangeHeader);
      final range = parseRange(header, len);
      if (range == null && header != null) {
        res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$len');
        return;
      }
      final (start, end) = range ?? (0, len); // end exclusive
      // Decrypt the first piece before any header goes out: damage there becomes a clean error.
      final parts = reader.range(start, end).iterator;
      final first = start < end && parts.moveNext() ? parts.current : null;
      res.headers
        ..set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..set(HttpHeaders.contentTypeHeader, file.mime)
        ..set(HttpHeaders.cacheControlHeader, 'no-store');
      if (range != null) {
        res.statusCode = HttpStatus.partialContent;
        res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-${end - 1}/$len');
      }
      res.contentLength = end - start;
      if (req.method == 'HEAD') return;
      if (first == null) return;
      res.add(first);
      var sent = first.length;
      while (true) {
        final List<int> part;
        try {
          if (!parts.moveNext()) break;
          part = parts.current;
        } on McacheException {
          // Damage mid-file: report it and cut the connection (the length promised can't be met).
          emit(['damaged', id]);
          try {
            final s = await res.detachSocket(writeHeaders: false);
            s.destroy();
          } catch (_) {}
          return;
        }
        res.add(part);
        sent += part.length;
        // Backpressure: let the socket drain every ~256 KiB.
        if (sent >= 4 * mcacheChunk) {
          sent = 0;
          await res.flush();
        }
      }
    } on McacheException {
      if (id != null) emit(['damaged', id]);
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

  emit = serveRpc(main, (op, a) async {
    switch (op) {
      case 'start':
        final s = server ??= await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        s.autoCompress = false;
        s.listen((r) => unawaited(handle(r)), onError: (Object _) {});
        return [s.port, token];
      case 'register':
        files[a[0]! as int] = _Entry(a[1]! as String, a[2]! as DownloadKey, a[3]! as String);
        return null;
      case 'forget':
        if (a[0] == null) {
          files.clear();
        } else {
          files.remove(a[0]);
        }
        return null;
      case 'precheck':
        final r = McacheReader.open(a[0]! as String, a[1]! as DownloadKey);
        try {
          r.chunk(0);
          if (r.chunkCount > 1) r.chunk(r.chunkCount - 1);
        } finally {
          r.close();
        }
        return null;
    }
    throw StateError('unknown op $op');
  });
}

/// Parses a single `bytes=a-b` / `bytes=a-` / `bytes=-n` range against [length].
/// Returns (start, endExclusive), or null when absent or unsatisfiable.
(int, int)? parseRange(String? header, int length) {
  if (header == null) return null;
  final m = RegExp(r'^\s*bytes\s*=\s*(\d*)\s*-\s*(\d*)\s*$').firstMatch(header);
  if (m == null) return null;
  final a = m.group(1)!, b = m.group(2)!;
  if (a.isEmpty) {
    if (b.isEmpty) return null;
    final n = min(int.parse(b), length);
    return n <= 0 ? null : (length - n, length);
  }
  final start = int.parse(a);
  if (start >= length) return null;
  final end = b.isEmpty ? length : min(length, int.parse(b) + 1);
  return end <= start ? null : (start, end);
}
