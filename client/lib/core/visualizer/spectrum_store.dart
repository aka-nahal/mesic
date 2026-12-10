// Spectrum timelines on this device: a small memory LRU, a disk cache the OS may purge
// (<cache>/spectra/<server>, capped) and a pinned copy for downloaded songs
// (<support>/spectra/<server>), so the visualizer works offline too. Track ids are per server,
// so each server gets its own folders (and its own store). The data is a coarse loudness
// envelope that can't be turned back into audio, so it is stored as is, like covers.
//
// Pins (downloads) run one at a time; one that fails for lack of network is tried again when
// the server answers again.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../api/api_error.dart';
import '../api/mesic_api.dart';
import '../auth/session.dart';
import '../models/models.dart';
import 'spectrum.dart';

class SpectrumStore {
  /// [scope]: a folder name for the server (see [scopeOf]); null: the top folder.
  SpectrumStore({Future<Directory?> Function()? cacheDir, Future<Directory?> Function()? pinnedDir, String? scope})
    : _cacheDirFn = cacheDir ?? (() => _appDir(getApplicationCacheDirectory, scope)),
      _pinnedDirFn = pinnedDir ?? (() => _appDir(getApplicationSupportDirectory, scope));

  /// A short, stable folder name for [server] (FNV-1a of its URL).
  static String scopeOf(Uri server) {
    var h = 0x811c9dc5;
    for (final c in server.toString().codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0xffffffff;
    }
    return h.toRadixString(16).padLeft(8, '0');
  }

  /// Memory only (tests, platforms without a disk).
  SpectrumStore.memoryOnly() : _cacheDirFn = _none, _pinnedDirFn = _none;

  static const memoryEntries = 4;
  static const cacheCapBytes = 48 * 1024 * 1024;

  /// Songs the server has no analysis for are not asked again for this long.
  static const missingFor = Duration(minutes: 5);

  /// Failed pins are tried again at most this often.
  static const pinRetryEvery = Duration(minutes: 1);

  /// Overridden in tests: answers every fetch (no network).
  @visibleForTesting
  static Future<Uint8List> Function(Id id)? debugFetch;

  final Future<Directory?> Function() _cacheDirFn;
  final Future<Directory?> Function() _pinnedDirFn;
  Future<Directory?>? _cacheDir;
  Future<Directory?>? _pinnedDir;

  final _mem = <Id, SpectrumData>{};
  final _missing = <Id, DateTime>{};
  final _inflight = <Id, Future<SpectrumData?>>{};

  /// Pins waiting, or waiting for the network, with how to fetch them.
  final _pins = <Id, Future<Uint8List> Function()>{};
  Future<void>? _pinning;
  DateTime? _pinRetried;

  static Future<Directory?> _none() async => null;

  static Future<Directory?> _appDir(Future<Directory> Function() base, String? scope) async {
    try {
      final b = await base();
      final sep = Platform.pathSeparator;
      final d = Directory('${b.path}${sep}spectra${scope == null ? '' : '$sep$scope'}');
      await d.create(recursive: true);
      return d;
    } catch (_) {
      return null;
    }
  }

  Future<Directory?> get _cache => _cacheDir ??= _cacheDirFn();
  Future<Directory?> get _pinned => _pinnedDir ??= _pinnedDirFn();

  File _file(Directory d, Id id) => File('${d.path}${Platform.pathSeparator}$id.msp');

  /// In memory right now (no I/O).
  SpectrumData? peek(Id id) => _mem[id];

  /// The timeline of [id]: memory, then pinned, then cache, then [fetch] (written to the cache).
  /// Null when the server has none (404), on network errors, or for a damaged body.
  Future<SpectrumData?> load(Id id, Future<Uint8List> Function() fetch) {
    final hit = _mem.remove(id);
    if (hit != null) {
      _mem[id] = hit; // most recent last
      return SynchronousFuture(hit);
    }
    final miss = _missing[id];
    if (miss != null && DateTime.now().difference(miss) < missingFor) return SynchronousFuture(null);
    // The callback must not return the removed future: whenComplete would wait on itself.
    return _inflight[id] ??= _load(id, fetch).whenComplete(() {
      _inflight.remove(id);
    });
  }

  Future<SpectrumData?> _load(Id id, Future<Uint8List> Function() fetch) async {
    for (final dir in [await _pinned, await _cache]) {
      if (dir == null) continue;
      final data = await _read(_file(dir, id));
      if (data != null) {
        _remember(id, data);
        return data;
      }
    }
    final SpectrumData data;
    try {
      data = SpectrumData.parse(await (debugFetch != null ? debugFetch!(id) : fetch()));
    } on NotFoundException {
      _missing[id] = DateTime.now();
      return null;
    } on FormatException catch (e) {
      debugPrint('Spectrum $id: $e');
      _missing[id] = DateTime.now();
      return null;
    } catch (_) {
      return null; // offline, server away: try again next time
    }
    _remember(id, data);
    final dir = await _cache;
    if (dir != null) unawaited(_write(_file(dir, id), data.bytes).then((_) => _trim(dir)));
    return data;
  }

  /// Keeps a copy that the OS can't purge (downloaded songs). Pins run one at a time (a big
  /// download batch must not start a burst of server analyses); one that fails for lack of
  /// network stays queued for [retryPins].
  Future<void> pin(Id id, Future<Uint8List> Function() fetch) {
    _pins[id] = fetch;
    return _drainPins();
  }

  /// Tries the queued pins again (the server answers again); at most every [pinRetryEvery].
  void retryPins() {
    if (_pins.isEmpty || _pinning != null) return;
    final now = DateTime.now();
    final last = _pinRetried;
    if (last != null && now.difference(last) < pinRetryEvery) return;
    _pinRetried = now;
    unawaited(_drainPins());
  }

  /// Pins still waiting (tests).
  @visibleForTesting
  Iterable<Id> get pendingPins => _pins.keys;

  Future<void> _drainPins() => _pinning ??= () async {
    final tried = <Id>{};
    while (true) {
      final id = _pins.keys.where((id) => !tried.contains(id)).firstOrNull;
      if (id == null) return;
      tried.add(id);
      final fetch = _pins[id]!;
      if (await _pin(id, fetch) && identical(_pins[id], fetch)) _pins.remove(id);
    }
  }().whenComplete(() => _pinning = null);

  /// False: the network failed (keep it queued).
  Future<bool> _pin(Id id, Future<Uint8List> Function() fetch) async {
    final dir = await _pinned;
    if (dir == null) return true;
    final f = _file(dir, id);
    if (await f.exists()) return true;
    final cache = await _cache;
    final cached = cache == null ? null : _file(cache, id);
    var data = _mem[id] ?? (cached == null ? null : await _read(cached));
    if (data == null) {
      try {
        data = SpectrumData.parse(await (debugFetch != null ? debugFetch!(id) : fetch()));
      } on NotFoundException {
        return true; // nothing to keep
      } on FormatException {
        return true;
      } catch (_) {
        return false;
      }
      _remember(id, data);
    }
    // Only the pinned copy: a second one in the cache would just take space.
    await _write(f, data.bytes);
    if (cached != null) {
      try {
        if (await cached.exists()) await cached.delete();
      } catch (_) {}
    }
    return true;
  }

  /// Drops [id]'s pinned copy, or every pinned copy when [id] is null (sign-out).
  Future<void> forget(Id? id) async {
    if (id == null) {
      _pins.clear();
    } else {
      _pins.remove(id);
    }
    final dir = await _pinned;
    if (dir == null) return;
    try {
      if (id != null) {
        final f = _file(dir, id);
        if (await f.exists()) await f.delete();
      } else {
        await for (final e in dir.list()) {
          if (e is File) await e.delete();
        }
      }
    } catch (_) {}
  }

  /// Empties memory and the disk cache (pinned copies stay).
  @visibleForTesting
  Future<void> clearCache() async {
    _mem.clear();
    _missing.clear();
    final dir = await _cache;
    if (dir == null) return;
    await for (final e in dir.list()) {
      if (e is File) await e.delete();
    }
  }

  void _remember(Id id, SpectrumData data) {
    _missing.remove(id);
    _mem.remove(id);
    _mem[id] = data;
    while (_mem.length > memoryEntries) {
      _mem.remove(_mem.keys.first);
    }
  }

  static Future<SpectrumData?> _read(File f) async {
    try {
      if (!await f.exists()) return null;
      final data = SpectrumData.parse(await f.readAsBytes());
      unawaited(f.setLastModified(DateTime.now()).catchError((_) {}));
      return data;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _write(File f, Uint8List bytes) async {
    // Through a temp file so a crash never leaves a truncated timeline behind.
    final tmp = File('${f.path}.part');
    try {
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(f.path);
    } catch (_) {
      try {
        await tmp.delete();
      } catch (_) {}
    }
  }

  /// Least recently used first, until the cache is under its cap.
  static Future<void> _trim(Directory dir) async {
    try {
      final files = <(File, int, DateTime)>[];
      var total = 0;
      await for (final e in dir.list()) {
        if (e is! File || !e.path.endsWith('.msp')) continue;
        final s = await e.stat();
        files.add((e, s.size, s.modified));
        total += s.size;
      }
      if (total <= cacheCapBytes) return;
      files.sort((a, b) => a.$3.compareTo(b.$3));
      for (final (f, size, _) in files) {
        if (total <= cacheCapBytes * 0.9) break;
        await f.delete();
        total -= size;
      }
    } catch (_) {}
  }
}

/// One store per server (track ids are per server). Signing out keeps the server, so the store
/// (and the pinned copies it wipes then) stays the same.
final spectrumStoreProvider = Provider<SpectrumStore>((ref) {
  final server = ref.watch(sessionProvider.select((s) => s.server));
  final store = SpectrumStore(scope: server == null ? null : SpectrumStore.scopeOf(server));
  final sub = MesicApi.reachability.where((up) => up).listen((_) => store.retryPins());
  ref.onDispose(sub.cancel);
  return store;
});
