// On this device: the music already stored on the phone or computer, next to the server's.
//
// Android lists songs through MediaStore (needs the "Music and audio" permission); desktops
// scan folders (the Music folder, plus any the user adds). Each file's tags are read in a
// background isolate: title, artist, album, numbers, year, genre, length, cover art and
// lyrics. The index lives in <support>/local_music/index.json so the list shows instantly at
// launch; a rescan only re-reads files that changed.
//
// Lyrics of a local song, best first: a file the user imported (or found on LRCLIB), synced
// lyrics in the tags, a synced .lrc next to the song, then unsynced ones from either.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../models/models.dart';
import 'local_tags.dart';
import 'local_track.dart';

export 'local_track.dart';

/// Whether the app may read the device's music.
enum LocalAccess {
  /// Not asked yet (or still checking).
  unknown,
  granted,
  denied,

  /// No device music on this platform.
  unsupported,
}

@immutable
class LocalLibraryState {
  const LocalLibraryState({
    this.loaded = false,
    this.tracks = const [],
    this.liked = const {},
    this.folders = const [],
    this.access = LocalAccess.unknown,
    this.scanning = false,
    this.scanDone = 0,
    this.scanTotal = 0,
    this.lastScan,
    this.error,
  });

  /// The saved index has been read (the list is what it was at the last scan).
  final bool loaded;
  final List<LocalTrack> tracks;

  /// Paths of the local songs liked on this device.
  final Set<String> liked;

  /// Desktop: the folders scanned.
  final List<String> folders;
  final LocalAccess access;
  final bool scanning;
  final int scanDone;
  final int scanTotal;
  final DateTime? lastScan;
  final String? error;

  double? get progress => scanTotal <= 0 ? null : (scanDone / scanTotal).clamp(0.0, 1.0);

  LocalLibraryState copyWith({
    bool? loaded,
    List<LocalTrack>? tracks,
    Set<String>? liked,
    List<String>? folders,
    LocalAccess? access,
    bool? scanning,
    int? scanDone,
    int? scanTotal,
    DateTime? lastScan,
    String? error,
    bool clearError = false,
  }) => LocalLibraryState(
    loaded: loaded ?? this.loaded,
    tracks: tracks ?? this.tracks,
    liked: liked ?? this.liked,
    folders: folders ?? this.folders,
    access: access ?? this.access,
    scanning: scanning ?? this.scanning,
    scanDone: scanDone ?? this.scanDone,
    scanTotal: scanTotal ?? this.scanTotal,
    lastScan: lastScan ?? this.lastScan,
    error: clearError ? null : (error ?? this.error),
  );
}

/// Talks to the platform: Android's MediaStore over a method channel, folders elsewhere.
class DeviceMusicPlatform {
  const DeviceMusicPlatform();

  static const _channel = MethodChannel('mesic/local_music');

  bool get usesMediaStore => !kIsWeb && Platform.isAndroid;
  bool get usesFolders => !kIsWeb && (Platform.isLinux || Platform.isWindows || Platform.isMacOS);
  bool get supported => usesMediaStore || usesFolders;

  Future<bool> hasPermission() async {
    if (!usesMediaStore) return supported;
    try {
      return await _channel.invokeMethod<bool>('hasPermission') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<bool> requestPermission() async {
    if (!usesMediaStore) return supported;
    try {
      return await _channel.invokeMethod<bool>('requestPermission') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Android: every song MediaStore knows about.
  Future<List<DeviceFile>> mediaStore() async {
    final rows = await _channel.invokeListMethod<Object?>('query') ?? const [];
    int? i(Object? v) => v is num ? v.toInt() : null;
    String? s(Object? v) => v is String ? v : null;
    return [
      for (final r in rows)
        if (r is Map && r['path'] is String && isLocalAudioPath(r['path'] as String))
          DeviceFile(
            path: r['path'] as String,
            modifiedMs: i(r['modified']) == null ? null : i(r['modified'])! * 1000,
            size: i(r['size']),
            title: s(r['title']),
            artist: s(r['artist']),
            album: s(r['album']),
            durationMs: i(r['durationMs']),
            trackNo: i(r['track']),
            year: i(r['year']),
          ),
    ];
  }

  /// Desktop: the folders scanned when the user hasn't picked any.
  List<String> defaultFolders() {
    if (!usesFolders) return const [];
    final env = Platform.environment;
    final home = env['HOME'] ?? env['USERPROFILE'];
    if (home == null) return const [];
    final sep = Platform.pathSeparator;
    var music = '$home${sep}Music';
    if (Platform.isLinux) {
      // XDG_MUSIC_DIR from user-dirs.dirs when it is set.
      try {
        final dirs = File('$home/.config/user-dirs.dirs').readAsLinesSync();
        for (final l in dirs) {
          final m = RegExp(r'^XDG_MUSIC_DIR="(.*)"').firstMatch(l.trim());
          if (m != null) music = m.group(1)!.replaceAll(r'$HOME', home);
        }
      } catch (_) {}
    }
    return [music];
  }
}

final deviceMusicPlatformProvider = Provider<DeviceMusicPlatform>((ref) => const DeviceMusicPlatform());

/// Where the index, covers and imported lyrics live; null without a disk (tests).
final localMusicDirProvider = Provider<Future<Directory?>>((ref) async {
  try {
    final base = await getApplicationSupportDirectory();
    final d = Directory('${base.path}${Platform.pathSeparator}local_music');
    await Directory('${d.path}${Platform.pathSeparator}covers').create(recursive: true);
    await Directory('${d.path}${Platform.pathSeparator}lyrics').create(recursive: true);
    return d;
  } catch (_) {
    return null;
  }
});

final localLibraryProvider = NotifierProvider<LocalLibrary, LocalLibraryState>(LocalLibrary.new);

/// The local songs as tracks (sorted by artist, album, disc and number).
final localTracksProvider = Provider<List<Track>>((ref) {
  final s = ref.watch(localLibraryProvider);
  return [for (final t in s.tracks) t.toTrack(liked: s.liked.contains(t.path))];
});

class LocalLibrary extends Notifier<LocalLibraryState> {
  static const _indexVersion = 1;
  static const _batch = 40;

  final _byId = <Id, LocalTrack>{};
  Completer<void>? _ready;
  Future<void>? _scan;
  bool _rescanAgain = false;

  /// Desktop: folder watchers, and the pause before a change triggers a rescan.
  final _watches = <StreamSubscription<FileSystemEvent>>[];
  Timer? _changed;
  static const watchSettle = Duration(seconds: 3);

  DeviceMusicPlatform get _platform => ref.read(deviceMusicPlatformProvider);

  @override
  LocalLibraryState build() {
    final p = _platform;
    _ready = Completer<void>();
    ref.onDispose(_unwatch);
    if (!p.supported) {
      _ready!.complete();
      return const LocalLibraryState(loaded: true, access: LocalAccess.unsupported);
    }
    unawaited(_load());
    return const LocalLibraryState();
  }

  /// Waits until the saved index is in.
  Future<void> get ready => _ready?.future ?? Future.value();

  /// The local song behind [id] (after [ready]).
  LocalTrack? byId(Id id) => _byId[id];

  Future<LocalTrack?> lookup(Id id) async {
    await ready;
    return _byId[id];
  }

  Future<Directory?> get _dir => ref.read(localMusicDirProvider);

  Future<File?> _indexFile() async {
    final d = await _dir;
    return d == null ? null : File('${d.path}${Platform.pathSeparator}index.json');
  }

  Future<void> _load() async {
    var tracks = <LocalTrack>[];
    var liked = <String>{};
    List<String>? folders;
    DateTime? last;
    try {
      final f = await _indexFile();
      if (f != null && await f.exists()) {
        final j = jsonDecode(await f.readAsString());
        if (j is Map && j['v'] == _indexVersion) {
          tracks = [for (final t in (j['tracks'] as List? ?? const [])) ?LocalTrack.fromJson(t)];
          liked = {
            for (final p in (j['liked'] as List? ?? const []))
              if (p is String) p,
          };
          folders = [
            for (final p in (j['folders'] as List? ?? const []))
              if (p is String) p,
          ];
          final at = j['scanned'];
          if (at is num) last = DateTime.fromMillisecondsSinceEpoch(at.toInt());
        }
      }
    } catch (e) {
      debugPrint('Local music index unreadable: $e');
    }
    final access = await _platform.hasPermission() ? LocalAccess.granted : LocalAccess.unknown;
    _setTracks(tracks);
    state = state.copyWith(
      loaded: true,
      tracks: _sorted(tracks),
      liked: liked,
      folders: folders ?? _platform.defaultFolders(),
      access: access,
      lastScan: last,
    );
    if (!_ready!.isCompleted) _ready!.complete();
    // Pick up new and changed songs in the background, at most once per launch on its own.
    if (access == LocalAccess.granted) unawaited(rescan());
    _watch();
  }

  void _setTracks(List<LocalTrack> tracks) {
    _byId
      ..clear()
      ..addEntries(tracks.map((t) => MapEntry(t.id, t)));
  }

  static List<LocalTrack> _sorted(List<LocalTrack> tracks) {
    int cmp(String a, String b) => a.toLowerCase().compareTo(b.toLowerCase());
    return [...tracks]..sort((a, b) {
      var r = cmp(a.albumArtist ?? a.artistName, b.albumArtist ?? b.artistName);
      if (r == 0) r = cmp(a.albumName, b.albumName);
      if (r == 0) r = (a.discNo ?? 1).compareTo(b.discNo ?? 1);
      if (r == 0) r = (a.trackNo ?? 0).compareTo(b.trackNo ?? 0);
      if (r == 0) r = cmp(a.title, b.title);
      return r;
    });
  }

  Future<void> _save() async {
    try {
      final f = await _indexFile();
      if (f == null) return;
      final body = jsonEncode({
        'v': _indexVersion,
        'scanned': state.lastScan?.millisecondsSinceEpoch,
        'folders': state.folders,
        'liked': state.liked.toList(),
        'tracks': [for (final t in state.tracks) t.toJson()],
      });
      final tmp = File('${f.path}.part');
      await tmp.writeAsString(body, flush: true);
      await tmp.rename(f.path);
    } catch (e) {
      debugPrint('Local music index not saved: $e');
    }
  }

  /// Asks for access to the device's music (Android); scans when it is given.
  Future<bool> requestAccess() async {
    final ok = await _platform.requestPermission();
    state = state.copyWith(access: ok ? LocalAccess.granted : LocalAccess.denied);
    if (ok) unawaited(rescan());
    return ok;
  }

  /// Looks for new, changed and removed songs (one scan at a time; asked again mid-scan, it
  /// runs once more after).
  Future<void> rescan() {
    if (_scan != null) {
      _rescanAgain = true;
      return _scan!;
    }
    return _scan = _rescan().whenComplete(() {
      _scan = null;
      if (_rescanAgain && ref.mounted) {
        _rescanAgain = false;
        unawaited(rescan());
      }
    });
  }

  // ---------- watching folders (desktop) ----------

  /// Rescans a few seconds after songs appear, change or go in the scanned folders. Windows
  /// and macOS watch whole trees; Linux only each folder's top level (subfolders are picked
  /// up by the scan at launch or by hand).
  void _watch() {
    _unwatch();
    if (!_platform.usesFolders) return;
    for (final f in state.folders) {
      try {
        final d = Directory(f);
        if (!d.existsSync()) continue;
        _watches.add(
          d.watch(recursive: !Platform.isLinux).listen((e) {
            final moved = e is FileSystemMoveEvent && isLocalAudioPath(e.destination ?? '');
            if (!e.isDirectory && !isLocalAudioPath(e.path) && !moved) return;
            _changed?.cancel();
            _changed = Timer(watchSettle, () {
              if (ref.mounted) unawaited(rescan());
            });
          }, onError: (Object e) => debugPrint('Watching $f stopped: $e')),
        );
      } catch (e) {
        debugPrint("Can't watch $f: $e");
      }
    }
  }

  void _unwatch() {
    _changed?.cancel();
    for (final w in _watches) {
      unawaited(w.cancel());
    }
    _watches.clear();
  }

  Future<void> _rescan() async {
    await ready;
    if (state.access == LocalAccess.unsupported) return;
    if (!await _platform.hasPermission()) {
      state = state.copyWith(access: LocalAccess.denied);
      return;
    }
    final dir = await _dir;
    final coverDir = dir == null
        ? Directory.systemTemp.createTempSync('mesic_covers').path
        : '${dir.path}${Platform.pathSeparator}covers';
    state = state.copyWith(access: LocalAccess.granted, scanning: true, scanDone: 0, scanTotal: 0, clearError: true);
    try {
      final List<DeviceFile> files;
      if (_platform.usesMediaStore) {
        files = await _platform.mediaStore();
      } else {
        final roots = state.folders;
        files = await Isolate.run(() => walkFolders(roots));
      }
      final known = {for (final t in state.tracks) t.path: t};
      final keep = <LocalTrack>[];
      final read = <DeviceFile>[];
      for (final f in files) {
        final k = known[f.path];
        // MediaStore's own date (seconds) and size tell an unchanged file without a stat.
        if (k != null && f.size != null && f.modifiedMs != null) {
          if (k.size == f.size && (k.modifiedMs ~/ 1000) == (f.modifiedMs! ~/ 1000)) {
            keep.add(k);
            continue;
          }
        }
        read.add(f);
      }
      // Folder scans have no dates: a stat in the isolate tells which files changed.
      final stale = <String, (int, int)>{
        for (final f in read)
          if (known[f.path] case final k?) f.path: (k.modifiedMs, k.size),
      };
      state = state.copyWith(scanTotal: read.length, scanDone: 0);
      final fresh = <LocalTrack>[];
      for (var i = 0; i < read.length; i += _batch) {
        final chunk = read.sublist(i, i + _batch > read.length ? read.length : i + _batch);
        final reuse = {for (final f in chunk) f.path: ?stale[f.path]};
        final rows = await Isolate.run(() => _readChunk(chunk, coverDir, reuse));
        for (final r in rows) {
          if (r == null) continue; // gone or unreadable
          if (r.length == 1) {
            // Unchanged since the last scan (the isolate only checked its date and size).
            final k = known[r['path']];
            if (k != null) fresh.add(k);
            continue;
          }
          final t = LocalTrack.fromJson(r);
          if (t != null) fresh.add(t);
        }
        if (!ref.mounted) return;
        state = state.copyWith(scanDone: i + chunk.length);
      }
      final all = _sorted([...keep, ...fresh]);
      _setTracks(all);
      final paths = {for (final t in all) t.path};
      state = state.copyWith(
        tracks: all,
        liked: state.liked.where(paths.contains).toSet(),
        scanning: false,
        lastScan: DateTime.now(),
      );
      await _save();
    } catch (e) {
      debugPrint('Local music scan failed: $e');
      if (!ref.mounted) return;
      state = state.copyWith(scanning: false, error: "Couldn't read the music on this device.");
    }
  }

  /// Reads [files]; one whose (mtime, size) still matches [reuse] comes back as `{path}` only.
  static List<Map<String, Object?>?> _readChunk(
    List<DeviceFile> files,
    String coverDir,
    Map<String, (int, int)> reuse,
  ) {
    return [
      for (final f in files)
        () {
          final was = reuse[f.path];
          if (was != null) {
            try {
              final s = File(f.path).statSync();
              if (s.modified.millisecondsSinceEpoch == was.$1 && s.size == was.$2) return {'path': f.path};
            } catch (_) {}
          }
          return readOne(f, coverDir)?.toJson();
        }(),
    ];
  }

  // ---------- folders (desktop) ----------

  Future<void> addFolder(String path) async {
    if (state.folders.contains(path)) return;
    state = state.copyWith(folders: [...state.folders, path]);
    _watch();
    await _save();
    await rescan();
  }

  Future<void> removeFolder(String path) async {
    state = state.copyWith(
      folders: [
        for (final f in state.folders)
          if (f != path) f,
      ],
    );
    _watch();
    final sep = Platform.pathSeparator;
    final left = [
      for (final t in state.tracks)
        if (state.folders.any((f) => t.path.startsWith(f.endsWith(sep) ? f : '$f$sep'))) t,
    ];
    _setTracks(left);
    state = state.copyWith(tracks: left);
    await _save();
  }

  // ---------- likes ----------

  bool isLiked(Id id) {
    final t = _byId[id];
    return t != null && state.liked.contains(t.path);
  }

  Future<void> setLiked(Id id, bool liked) async {
    await ready;
    final t = _byId[id];
    if (t == null) return;
    final next = {...state.liked};
    liked ? next.add(t.path) : next.remove(t.path);
    state = state.copyWith(liked: next);
    await _save();
  }

  // ---------- lyrics ----------

  Future<File?> _importedLyricsFile(Id id, {required bool lrclib}) async {
    final d = await _dir;
    if (d == null) return null;
    final sep = Platform.pathSeparator;
    return File('${d.path}${sep}lyrics$sep${id.abs().toRadixString(36)}${lrclib ? '.lrclib' : ''}.lrc');
  }

  /// The lyrics of local song [id] (null: none anywhere).
  Future<Lyrics?> lyrics(Id id) async {
    final t = await lookup(id);
    if (t == null) return null;
    for (final lrclib in [false, true]) {
      final f = await _importedLyricsFile(id, lrclib: lrclib);
      if (f != null && await f.exists()) {
        final l = Lyrics.parseLrc(await f.readAsString(), source: lrclib ? 'lrclib' : 'imported');
        if (l.lines.isNotEmpty) return l;
      }
    }
    Lyrics? embedded;
    if (t.hasLyrics) {
      final path = t.path;
      final raw = await Isolate.run(() => readEmbeddedLyrics(path));
      if (raw != null) embedded = Lyrics.parseLrc(raw, source: 'embedded');
    }
    if (embedded != null && embedded.synced) return embedded;
    Lyrics? sidecar;
    final dot = t.path.lastIndexOf('.');
    final lrc = File('${dot > 0 ? t.path.substring(0, dot) : t.path}.lrc');
    try {
      if (await lrc.exists()) sidecar = Lyrics.parseLrc(await _readText(lrc), source: 'sidecar');
    } catch (_) {}
    if (sidecar != null && sidecar.synced) return sidecar;
    if (embedded != null && embedded.lines.isNotEmpty) return embedded;
    if (sidecar != null && sidecar.lines.isNotEmpty) return sidecar;
    return null;
  }

  /// Saves [text] (LRC or plain) as the lyrics of local song [id], over any others.
  Future<void> importLyrics(Id id, String text, {bool lrclib = false}) async {
    final f = await _importedLyricsFile(id, lrclib: lrclib);
    if (f == null) throw const FileSystemException('No storage for lyrics');
    await f.writeAsString(text, flush: true);
    if (!lrclib) {
      // A file the user picked wins over one found online.
      final other = await _importedLyricsFile(id, lrclib: true);
      if (other != null && await other.exists()) await other.delete();
    }
  }

  /// Forgets imported or downloaded lyrics (the song's own show again).
  Future<void> clearImportedLyrics(Id id) async {
    for (final lrclib in [false, true]) {
      final f = await _importedLyricsFile(id, lrclib: lrclib);
      if (f != null && await f.exists()) await f.delete();
    }
  }

  /// Looks local song [id] up on LRCLIB and keeps what it finds. True when lyrics were found.
  Future<bool> fetchLrclib(Id id, {LrclibClient? client}) async {
    final t = await lookup(id);
    if (t == null) return false;
    final text = await (client ?? LrclibClient()).find(
      title: t.title,
      artist: t.artist,
      album: t.album,
      durationMs: t.durationMs,
    );
    if (text == null || text.trim().isEmpty) return false;
    await importLyrics(id, text, lrclib: true);
    return true;
  }
}

/// Reads a text file as UTF-8, falling back to Latin-1 for old .lrc files.
Future<String> _readText(File f) async {
  final bytes = await f.readAsBytes();
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return latin1.decode(bytes);
  }
}

/// Decodes picked lyrics files the same way.
String decodeLyricsBytes(List<int> bytes) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return latin1.decode(bytes);
  }
}

/// LRCLIB (lrclib.net), the open lyrics database the server uses too. Asked only when the user
/// taps "Find lyrics online" for a song on this device.
class LrclibClient {
  LrclibClient({HttpClient? http}) : _http = http ?? HttpClient();

  final HttpClient _http;
  static final _base = Uri.parse('https://lrclib.net/api/');
  static const _agent = 'Mesic (https://github.com/aka-nahal/mesic)';

  Future<Object?> _get(String path, Map<String, String> q) async {
    final req = await _http
        .getUrl(_base.resolve(path).replace(queryParameters: q))
        .timeout(const Duration(seconds: 10));
    req.headers.set(HttpHeaders.userAgentHeader, _agent);
    final res = await req.close().timeout(const Duration(seconds: 15));
    final body = await res.transform(utf8.decoder).join();
    if (res.statusCode == 404) return null;
    if (res.statusCode != 200) throw HttpException('LRCLIB ${res.statusCode}');
    return jsonDecode(body);
  }

  /// Synced lyrics when LRCLIB has them, else plain ones; null for none.
  Future<String?> find({required String title, String? artist, String? album, int durationMs = 0}) async {
    String? pick(Object? j) {
      if (j is! Map) return null;
      final s = j['syncedLyrics'];
      if (s is String && s.trim().isNotEmpty) return s;
      final p = j['plainLyrics'];
      return p is String && p.trim().isNotEmpty ? p : null;
    }

    if (artist != null && durationMs > 0) {
      final exact = await _get('get', {
        'track_name': title,
        'artist_name': artist,
        'album_name': ?album,
        'duration': '${(durationMs / 1000).round()}',
      });
      final hit = pick(exact);
      if (hit != null) return hit;
    }
    final found = await _get('search', {'track_name': title, 'artist_name': ?artist});
    if (found is! List || found.isEmpty) return null;
    // Closest length first, synced before plain.
    final secs = durationMs / 1000;
    final ranked = found.whereType<Map<String, Object?>>().toList()
      ..sort((a, b) {
        double off(Map<String, Object?> m) =>
            durationMs <= 0 || m['duration'] is! num ? 0 : ((m['duration'] as num) - secs).abs();
        final sa = a['syncedLyrics'] is String ? 0 : 1;
        final sb = b['syncedLyrics'] is String ? 0 : 1;
        final r = off(a).compareTo(off(b));
        return off(a) > 3 || off(b) > 3 ? r : (sa != sb ? sa.compareTo(sb) : r);
      });
    for (final m in ranked) {
      if (durationMs > 0 && m['duration'] is num && ((m['duration'] as num) - secs).abs() > 8) continue;
      final hit = pick(m);
      if (hit != null) return hit;
    }
    return null;
  }
}
