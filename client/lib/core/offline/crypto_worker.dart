// Background isolates for the `.mcache` crypto (pure-Dart AES-GCM costs ~9 ms per 64 KiB on
// the UI isolate): downloads encrypt and verify here, and the loopback audio server
// (local_server.dart) decrypts in its own isolate. The UI isolate only moves bytes.
//
// [IsolateRpc] is a tiny request/response channel: the main side sends `[id, op, args]`, the
// worker answers `[id, true, result]` or `[id, false, kind, message]`; anything else the
// worker sends (`['ev', ...]`) is an event.
import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'mcache.dart';

/// A worker isolate answering [call]s. Spawned on first use; [close] kills it.
class IsolateRpc {
  IsolateRpc(this._entry, this.name);

  final void Function(SendPort main) _entry;
  final String name;

  Future<SendPort>? _port;
  RawReceivePort? _rx;
  Isolate? _isolate;
  final Map<int, Completer<Object?>> _calls = {};
  int _next = 0;
  final _events = StreamController<List<Object?>>.broadcast();
  bool _closed = false;

  /// Messages the worker sent on its own (`['ev', ...]`, without the tag).
  Stream<List<Object?>> get events => _events.stream;

  Future<SendPort> _start() {
    final ready = Completer<SendPort>();
    final rx = _rx = RawReceivePort();
    rx.handler = (Object? m) {
      if (m is SendPort) {
        if (!ready.isCompleted) ready.complete(m);
      } else if (m is List && m.isNotEmpty && m.first is int) {
        final c = _calls.remove(m[0]);
        if (c == null) return;
        if (m[1] == true) {
          c.complete(m[2]);
        } else {
          final msg = '${m[3]}';
          c.completeError(m[2] == 'mcache' ? McacheException(msg) : WorkerException(msg));
        }
      } else if (m is List && m.isNotEmpty && m.first == 'ev') {
        _events.add(m.sublist(1));
      } else if (m is List && m.length == 2 && m.first is String) {
        // Uncaught error in the worker (onError port): fail everything in flight.
        _failAll(WorkerException('${m.first}'));
      }
    };
    unawaited(() async {
      try {
        _isolate = await Isolate.spawn(
          _entry,
          rx.sendPort,
          debugName: name,
          errorsAreFatal: false,
          onError: rx.sendPort,
        );
      } catch (e) {
        if (!ready.isCompleted) ready.completeError(e);
      }
    }());
    return ready.future;
  }

  /// Runs [op] in the worker. Errors come back as [McacheException] or [WorkerException].
  Future<T> call<T>(String op, [List<Object?> args = const []]) async {
    if (_closed) throw WorkerException('$name is closed');
    final port = await (_port ??= _start());
    final id = ++_next;
    final c = Completer<Object?>();
    _calls[id] = c;
    port.send([id, op, args]);
    return await c.future as T;
  }

  void _failAll(Object e) {
    final calls = [..._calls.values];
    _calls.clear();
    for (final c in calls) {
      c.completeError(e);
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _isolate?.kill(priority: Isolate.immediate);
    _rx?.close();
    _failAll(WorkerException('$name is closed'));
    unawaited(_events.close());
  }
}

/// The worker isolate failed or was closed.
class WorkerException implements Exception {
  const WorkerException(this.message);
  final String message;
  @override
  String toString() => 'WorkerException: $message';
}

/// Worker side of [IsolateRpc]: answers calls with [handle]; returns a function that sends
/// an event to the main isolate.
void Function(List<Object?> event) serveRpc(
  SendPort main,
  FutureOr<Object?> Function(String op, List<Object?> args) handle,
) {
  final rx = RawReceivePort();
  rx.handler = (Object? m) async {
    if (m is! List || m.length != 3) return;
    final id = m[0] as int;
    try {
      final r = await handle(m[1] as String, (m[2] as List).cast<Object?>());
      main.send([id, true, r]);
    } on McacheException catch (e) {
      main.send([id, false, 'mcache', e.message]);
    } catch (e) {
      main.send([id, false, 'error', '$e']);
    }
  };
  main.send(rx.sendPort);
  return (event) => main.send(['ev', ...event]);
}

// ---------- downloads ----------

/// The download worker: one isolate shared by all downloads.
final IsolateRpc downloadCrypto = IsolateRpc(_downloadWorker, 'mesic-download-crypto');

void _downloadWorker(SendPort main) {
  final writers = <int, McacheWriter>{};
  var next = 0;
  serveRpc(main, (op, a) {
    switch (op) {
      case 'create':
        writers[++next] = McacheWriter.create(a[0] as String, a[1] as DownloadKey);
        return next;
      case 'resume':
        final (w, have) = McacheWriter.resume(a[0] as String, a[1] as DownloadKey);
        writers[++next] = w;
        return [next, have];
      case 'add':
        (writers[a[0]] ?? (throw const McacheException('writer closed'))).add(a[1] as Uint8List);
        return null;
      case 'finish':
        return (writers.remove(a[0]) ?? (throw const McacheException('writer closed'))).finish();
      case 'close':
        writers.remove(a[0])?.close();
        return null;
      case 'verify':
        return verifyMcache(a[0] as String, a[1] as DownloadKey, a[2] as String?);
    }
    throw StateError('unknown op $op');
  });
}

/// Encrypts a download into a `.part` file on the download worker. Buffers plaintext and
/// hands it over in large blocks; awaiting [add] is the backpressure.
class EncryptingWriter {
  EncryptingWriter._(this._rpc, this._handle);

  final IsolateRpc _rpc;
  final int _handle;
  final BytesBuilder _buf = BytesBuilder(copy: true);
  bool _closed = false;

  static const _block = 4 * mcacheChunk;

  /// A new file at [path] (truncating any old one).
  static Future<EncryptingWriter> create(String path, DownloadKey key, {IsolateRpc? rpc}) async {
    final r = rpc ?? downloadCrypto;
    return EncryptingWriter._(r, await r.call<int>('create', [path, key]));
  }

  /// Reopens a partial file; returns the writer and the plaintext bytes it already holds.
  static Future<(EncryptingWriter, int)> resume(String path, DownloadKey key, {IsolateRpc? rpc}) async {
    final r = rpc ?? downloadCrypto;
    final res = await r.call<List<Object?>>('resume', [path, key]);
    return (EncryptingWriter._(r, res[0]! as int), res[1]! as int);
  }

  Future<void> add(List<int> data) async {
    _buf.add(data);
    if (_buf.length >= _block) await _flush();
  }

  Future<void> _flush() async {
    if (_buf.isEmpty) return;
    await _rpc.call<void>('add', [_handle, _buf.takeBytes()]);
  }

  /// Seals the last chunk and closes; returns the plaintext length.
  Future<int> finish() async {
    await _flush();
    _closed = true;
    return _rpc.call<int>('finish', [_handle]);
  }

  /// Closes without sealing (keeps full chunks for a later resume).
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _flush();
    } catch (_) {}
    try {
      await _rpc.call<void>('close', [_handle]);
    } catch (_) {}
  }
}

/// Decrypts all of [path] (on the download worker) and checks the audio container is whole.
/// Returns the plaintext length; throws [McacheException] when the file is damaged.
Future<int> verifyDownload(String path, DownloadKey key, String? mime, {IsolateRpc? rpc}) =>
    (rpc ?? downloadCrypto).call<int>('verify', [path, key, mime]);

/// Synchronous body of [verifyDownload] (runs inside a worker).
int verifyMcache(String path, DownloadKey key, String? mime) {
  final r = McacheReader.open(path, key);
  try {
    final check = ContainerCheck(mime);
    for (var i = 0; i < r.chunkCount; i++) {
      check.add(r.chunk(i));
    }
    final problem = check.finish();
    if (problem != null) throw McacheException(problem);
    return r.length;
  } finally {
    r.close();
  }
}

/// Sanity check of a downloaded audio file fed in order: MP4 top-level boxes must tile the
/// file exactly (catches truncation and two representations spliced together); FLAC and Ogg
/// must start with their magic. Other formats only need to be non-empty.
class ContainerCheck {
  ContainerCheck(String? mime) : _kind = _kindOf(mime);

  final String _kind;
  int _pos = 0;

  // MP4 walk: absolute offset of the next box header; -1 once a box runs to the end.
  int _next = 0;
  final List<int> _head = [];
  final Set<String> _types = {};
  String? _first;
  String? _problem;
  final List<int> _magic = [];

  static String _kindOf(String? mime) {
    final m = (mime ?? '').toLowerCase().split(';').first.trim();
    if (m == 'audio/mp4' || m == 'audio/m4a' || m == 'audio/x-m4a' || m == 'audio/aac' || m == 'video/mp4') {
      return 'mp4';
    }
    if (m == 'audio/flac' || m == 'audio/x-flac') return 'flac';
    if (m == 'audio/ogg' || m == 'audio/opus') return 'ogg';
    return 'other';
  }

  void add(List<int> data) {
    if (_problem != null) return;
    if (_kind == 'mp4') _walk(data);
    if (_magic.length < 4) {
      _magic.addAll(data.take(4 - _magic.length));
    }
    _pos += data.length;
  }

  void _walk(List<int> data) {
    var i = 0;
    while (i < data.length && _problem == null) {
      if (_next < 0) return; // last box runs to the end
      final abs = _pos + i;
      if (abs < _next) {
        i += _next - abs; // skip box payload
        continue;
      }
      // Collect the header (8 bytes, 16 with a 64-bit size).
      _head.add(data[i]);
      i++;
      if (_head.length == 8) {
        final size = (_head[0] << 24) | (_head[1] << 16) | (_head[2] << 8) | _head[3];
        if (size == 1) continue; // 64-bit size follows
        _box(size);
      } else if (_head.length == 16) {
        var size = 0;
        for (var k = 8; k < 16; k++) {
          size = (size << 8) | _head[k];
        }
        _box(size);
      }
    }
  }

  void _box(int size) {
    final type = String.fromCharCodes(_head.sublist(4, 8));
    final start = _next;
    final headLen = _head.length;
    _head.clear();
    if (!RegExp(r'^[\x20-\x7e]{4}$').hasMatch(type)) {
      _problem = 'damaged audio container';
      return;
    }
    _first ??= type;
    _types.add(type);
    if (size == 0) {
      _next = -1;
    } else if (size < headLen) {
      _problem = 'damaged audio container';
    } else {
      _next = start + size;
    }
  }

  /// Null when the file looks whole, else what is wrong.
  String? finish() {
    if (_problem != null) return _problem;
    if (_pos == 0) return 'empty file';
    switch (_kind) {
      case 'mp4':
        if (_first != 'ftyp' || !_types.contains('moov')) return 'damaged audio container';
        if (_head.isNotEmpty || (_next >= 0 && _next != _pos)) return 'incomplete audio file';
      case 'flac':
        if (String.fromCharCodes(_magic) != 'fLaC') return 'damaged audio container';
      case 'ogg':
        if (String.fromCharCodes(_magic) != 'OggS') return 'damaged audio container';
    }
    return null;
  }
}
