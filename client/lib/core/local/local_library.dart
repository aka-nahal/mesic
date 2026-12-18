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
import 'dart:math' as math;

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

  /// Songs on LRCLIB whose name is close to local song [id]'s, best first (see
  /// [LrclibClient.matches]).
  Future<List<LyricsMatch>> lyricsMatches(Id id, {LrclibClient? client}) async {
    final t = await lookup(id);
    if (t == null) return const [];
    return (client ?? LrclibClient()).matches(
      title: t.title,
      artist: t.artist,
      album: t.album,
      durationMs: t.durationMs,
    );
  }

  /// Keeps [m]'s lyrics for local song [id] (the user confirmed it is the same song).
  Future<Lyrics?> attachLyricsMatch(Id id, LyricsMatch m, {LrclibClient? client}) async {
    final text = m.text ?? await (client ?? LrclibClient()).lyricsOf(m.lrclibId);
    if (text == null || text.trim().isEmpty) return null;
    await importLyrics(id, text, lrclib: true);
    return Lyrics.parseLrc(text, source: 'lrclib');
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
  static const _timeout = Duration(seconds: 8);

  Future<Object?> _get(String path, Map<String, String> q) async {
    final req = await _http.getUrl(_base.resolve(path).replace(queryParameters: q)).timeout(_timeout);
    req.headers.set(HttpHeaders.userAgentHeader, _agent);
    final res = await req.close().timeout(_timeout);
    final body = await res.transform(utf8.decoder).join().timeout(_timeout);
    if (res.statusCode == 404) return null;
    if (res.statusCode != 200) throw HttpException('LRCLIB ${res.statusCode}');
    return jsonDecode(body);
  }

  /// Synced lyrics when LRCLIB has them, else plain ones; null for none.
  ///
  /// Tries [lrclibPlan] in order (exact lookups, then searches ranked by [lrclibRank]) and
  /// stops at the first synced hit; plain lyrics are kept as a fallback. Same rules as the
  /// server (crates/server/src/lyrics.rs).
  Future<String?> find({required String title, String? artist, String? album, int durationMs = 0}) async {
    final q = LrclibQuery(title: title, artist: artist ?? '', album: album ?? '', durationMs: durationMs);
    String? plain;
    for (final step in lrclibPlan(q)) {
      final LrclibRecord best;
      switch (step.kind) {
        case LrclibStepKind.get:
          final j = await _get('get', {
            'track_name': step.title,
            'artist_name': step.artist,
            if (step.album.isNotEmpty) 'album_name': step.album,
            'duration': '${(durationMs / 1000).round()}',
          });
          if (j is! Map) continue;
          best = LrclibRecord.fromJson(j);
          if (best.instrumental) return plain;
        case LrclibStepKind.search:
        case LrclibStepKind.free:
          final j = await _get(
            'search',
            step.kind == LrclibStepKind.free
                ? {'q': step.title}
                : {'track_name': step.title, if (step.artist.isNotEmpty) 'artist_name': step.artist},
          );
          if (j is! List) continue;
          final list = [
            for (final m in j)
              if (m is Map) LrclibRecord.fromJson(m),
          ];
          final i = lrclibRank(list, q);
          if (i == null) continue;
          best = list[i];
      }
      if (best.synced != null) return best.synced;
      plain ??= best.plain;
    }
    return plain;
  }
}

extension LrclibMatches on LrclibClient {
  /// Songs on LRCLIB whose name is close to this one (a typo, another spelling, another
  /// artist credit), best first, for the user to confirm. Same rules as the server.
  Future<List<LyricsMatch>> matches({
    required String title,
    String? artist,
    String? album,
    int durationMs = 0,
    int limit = 6,
  }) async {
    final q = LrclibQuery(title: title, artist: artist ?? '', album: album ?? '', durationMs: durationMs);
    final all = <LrclibRecord>[];
    Object? failed;
    for (final step in lrclibMatchPlan(q)) {
      try {
        final j = await _get(
          'search',
          step.kind == LrclibStepKind.free
              ? {'q': step.title}
              : {'track_name': step.title, if (step.artist.isNotEmpty) 'artist_name': step.artist},
        );
        if (j is List) {
          all.addAll([
            for (final m in j)
              if (m is Map) LrclibRecord.fromJson(m),
          ]);
        }
      } catch (e) {
        failed = e;
      }
      // Enough strong candidates: skip the broader searches.
      if (all.where((r) => (lrclibMatchScore(r, q) ?? 0) >= 0.85).length >= 3) break;
    }
    if (all.isEmpty && failed != null) throw failed;
    return lrclibRankMatches(all, q, limit: limit);
  }

  /// The lyrics (synced if any) of LRCLIB record [id]; null for none.
  Future<String?> lyricsOf(int id) async {
    final j = await _get('get/$id', const {});
    if (j is! Map) return null;
    final r = LrclibRecord.fromJson(j);
    return r.instrumental ? null : (r.synced ?? r.plain);
  }
}

// ---------- LRCLIB matching (the same rules as the server's crates/server/src/lyrics.rs) ----------

/// What we know about the song being looked up. [durationMs] 0 = unknown.
@immutable
class LrclibQuery {
  const LrclibQuery({required this.title, this.artist = '', this.album = '', this.durationMs = 0});
  final String title;
  final String artist;
  final String album;
  final int durationMs;
}

enum LrclibStepKind {
  /// `/api/get` (exact match).
  get,

  /// `/api/search?track_name=&artist_name=`
  search,

  /// `/api/search?q=` ([LrclibStep.title] holds the whole query).
  free,
}

/// One LRCLIB request.
@immutable
class LrclibStep {
  const LrclibStep(this.kind, this.title, [this.artist = '', this.album = '']);
  final LrclibStepKind kind;
  final String title;
  final String artist;
  final String album;

  @override
  bool operator ==(Object other) =>
      other is LrclibStep &&
      other.kind == kind &&
      other.title == title &&
      other.artist == artist &&
      other.album == album;

  @override
  int get hashCode => Object.hash(kind, title, artist, album);

  @override
  String toString() => 'LrclibStep(${kind.name}, $title, $artist, $album)';
}

/// A record from `/api/get` or `/api/search`.
@immutable
class LrclibRecord {
  const LrclibRecord({
    this.id,
    this.trackName = '',
    this.artistName = '',
    this.albumName = '',
    this.duration,
    this.instrumental = false,
    this.plainLyrics,
    this.syncedLyrics,
  });

  factory LrclibRecord.fromJson(Map<Object?, Object?> j) {
    String str(String k) => j[k] is String ? j[k]! as String : '';
    return LrclibRecord(
      id: j['id'] is int ? j['id']! as int : null,
      trackName: str('trackName'),
      artistName: str('artistName'),
      albumName: str('albumName'),
      duration: j['duration'] is num ? (j['duration']! as num).toDouble() : null,
      instrumental: j['instrumental'] == true,
      plainLyrics: j['plainLyrics'] is String ? j['plainLyrics']! as String : null,
      syncedLyrics: j['syncedLyrics'] is String ? j['syncedLyrics']! as String : null,
    );
  }

  final int? id;
  final String trackName;
  final String artistName;
  final String albumName;

  /// Seconds.
  final double? duration;
  final bool instrumental;
  final String? plainLyrics;
  final String? syncedLyrics;

  String? get synced => syncedLyrics != null && syncedLyrics!.trim().isNotEmpty ? syncedLyrics : null;
  String? get plain => plainLyrics != null && plainLyrics!.trim().isNotEmpty ? plainLyrics : null;
}

/// Words that mark a bracketed / dashed part of a title as a decoration, not the name.
const _decorations = {
  'remaster',
  'remastered',
  'remasterd',
  'live',
  'explicit',
  'clean',
  'edit',
  'version',
  'mono',
  'stereo',
  'deluxe',
  'bonus',
  'demo',
  'single',
  'mix',
  'remix',
  'edition',
  'anniversary',
  'extended',
  'acoustic',
  'unplugged',
  'session',
  'sessions',
  'radio',
  'original',
};

/// A bracketed part starting with one of these is a credit: "(feat. X)", "(with X)".
const _credits = {'feat', 'ft', 'featuring', 'with', 'prod'};

final _nonWord = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

List<String> _words(String s) => s.toLowerCase().split(_nonWord).where((w) => w.isNotEmpty).toList();

bool _isDecoration(String part) {
  final w = _words(part);
  return (w.isNotEmpty && _credits.contains(w.first)) || w.any(_decorations.contains);
}

/// Index of the first case-insensitive occurrence of any of [pats] in [s], or -1.
int _firstOf(String s, List<String> pats) {
  final lower = s.toLowerCase();
  var best = -1;
  for (final p in pats) {
    final i = lower.indexOf(p);
    if (i >= 0 && (best < 0 || i < best)) best = i;
  }
  return best;
}

/// Title without decorations: "(Remastered 2011)", "- 2011 Remaster", "[Explicit]",
/// "(Live at …)", "- Radio Edit", "(feat. X)", "(with X)", "ft. X".
@visibleForTesting
String lrclibNormalizeTitle(String title) {
  final out = StringBuffer();
  var rest = title;
  while (true) {
    final i = rest.indexOf(RegExp(r'[(\[]'));
    if (i < 0) break;
    out.write(rest.substring(0, i));
    final close = rest[i] == '(' ? ')' : ']';
    final j = rest.indexOf(close, i + 1);
    if (j < 0) {
      out.write(rest.substring(i));
      rest = '';
      break;
    }
    if (!_isDecoration(rest.substring(i + 1, j))) out.write(rest.substring(i, j + 1));
    rest = rest.substring(j + 1);
  }
  out.write(rest);
  var s = out.toString();
  while (true) {
    var at = -1, len = 0;
    for (final d in const [' - ', ' \u2013 ', ' \u2014 ']) {
      final i = s.lastIndexOf(d);
      if (i > at) (at, len) = (i, d.length);
    }
    if (at < 0 || !_isDecoration(s.substring(at + len))) break;
    s = s.substring(0, at);
  }
  final feat = _firstOf(s, const [' feat. ', ' feat ', ' ft. ', ' ft ', ' featuring ']);
  if (feat >= 0) s = s.substring(0, feat);
  s = s.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).join(' ');
  return s.isEmpty ? title.trim() : s;
}

/// The first artist of "A, B", "A & B", "A feat. B", "A ft. B", "A x B", "A; B", "A / B";
/// null when there is only one. Try the full name first ("Simon & Garfunkel").
@visibleForTesting
String? lrclibPrimaryArtist(String artist) {
  final i = _firstOf(artist, const [
    ', ',
    ' & ',
    ' feat. ',
    ' feat ',
    ' ft. ',
    ' ft ',
    ' featuring ',
    ' x ',
    '; ',
    ' / ',
  ]);
  if (i < 0) return null;
  final p = artist.substring(0, i).trim();
  return p.isEmpty ? null : p;
}

/// Comparison form: lowercase words, "&" = "and", punctuation ignored.
@visibleForTesting
String lrclibFold(String s) => _words(s.replaceAll('&', ' and ')).join(' ');

/// [a] equals [b] or contains it as whole words.
bool _containsWords(String a, String b) => b.isNotEmpty && ' $a '.contains(' $b ');

/// The requests to try, in order (duplicates removed).
@visibleForTesting
List<LrclibStep> lrclibPlan(LrclibQuery q) {
  final title = lrclibNormalizeTitle(q.title);
  final album = lrclibNormalizeTitle(q.album);
  final artist = q.artist.trim();
  final artists = [artist, ?lrclibPrimaryArtist(artist)];
  final steps = <LrclibStep>[];
  void push(LrclibStep s) {
    if (!steps.contains(s)) steps.add(s);
  }

  if (artist.isNotEmpty && q.durationMs > 0) {
    push(LrclibStep(LrclibStepKind.get, q.title.trim(), artist, q.album.trim()));
    for (final a in artists) {
      push(LrclibStep(LrclibStepKind.get, title, a, album));
    }
  }
  for (final a in artists) {
    push(LrclibStep(LrclibStepKind.search, title, a));
  }
  push(LrclibStep(LrclibStepKind.free, '$title ${artists.last}'.trim()));
  return steps;
}

/// Duration check: off by at most max(5 s, 4 %) when both are known.
@visibleForTesting
bool lrclibDurationOk(double? recordSecs, int durationMs) {
  if (recordSecs == null || recordSecs <= 0 || durationMs <= 0) return true;
  final want = durationMs / 1000;
  return (recordSecs - want).abs() <= math.max(5.0, want * 0.04);
}

/// Score of a search result (higher is better); null = not this song / no lyrics.
@visibleForTesting
int? lrclibScore(LrclibRecord r, LrclibQuery q) {
  if (r.instrumental || (r.synced == null && r.plain == null)) return null;
  if (!lrclibDurationOk(r.duration, q.durationMs)) return null;
  final wantTitle = lrclibFold(lrclibNormalizeTitle(q.title));
  final gotTitle = lrclibFold(lrclibNormalizeTitle(r.trackName));
  final int title;
  if (wantTitle == gotTitle && wantTitle.isNotEmpty) {
    title = 3;
  } else if (_containsWords(gotTitle, wantTitle) || _containsWords(wantTitle, gotTitle)) {
    title = 1;
  } else {
    return null;
  }
  final full = lrclibFold(q.artist);
  final primary = lrclibFold(lrclibPrimaryArtist(q.artist) ?? q.artist);
  final got = lrclibFold(r.artistName);
  final gotPrimary = lrclibFold(lrclibPrimaryArtist(r.artistName) ?? r.artistName);
  final int artist;
  if (full.isEmpty) {
    artist = 0;
  } else if (got == full || got == primary) {
    artist = 3;
  } else if (gotPrimary == primary) {
    artist = 2;
  } else if (_containsWords(got, primary) || _containsWords(primary, got)) {
    artist = 1;
  } else {
    return null;
  }
  final album =
      q.album.trim().isNotEmpty &&
          lrclibFold(lrclibNormalizeTitle(q.album)) == lrclibFold(lrclibNormalizeTitle(r.albumName))
      ? 1
      : 0;
  final close = r.duration != null && q.durationMs > 0 && (r.duration! - q.durationMs / 1000).abs() <= 2 ? 1 : 0;
  final synced = r.synced != null ? 1 : 0;
  return title * 10 + artist * 4 + synced * 3 + album + close;
}

/// Index of the best search result (the first among equals); null when none fits.
@visibleForTesting
int? lrclibRank(List<LrclibRecord> records, LrclibQuery q) {
  int? best;
  int? bestScore;
  for (var i = 0; i < records.length; i++) {
    final s = lrclibScore(records[i], q);
    if (s != null && (bestScore == null || s > bestScore)) (best, bestScore) = (i, s);
  }
  return best;
}

// ---------- close matches, confirmed by the user ----------

/// How alike two names are, 0..1: the Dice coefficient of the character pairs of their
/// comparison forms ([lrclibFold]), so a typo or a missing word still scores high.
@visibleForTesting
double lrclibSimilarity(String a, String b) {
  final fa = lrclibFold(a), fb = lrclibFold(b);
  if (fa.isEmpty || fb.isEmpty) return 0;
  if (fa == fb) return 1;
  List<String> pairs(String s) {
    final c = s.runes.map(String.fromCharCode).toList();
    return [for (var i = 0; i + 1 < c.length; i++) c[i] + c[i + 1]];
  }

  final pa = pairs(fa), pb = pairs(fb);
  if (pa.isEmpty || pb.isEmpty) return 0;
  final total = pa.length + pb.length;
  var common = 0;
  for (final p in pa) {
    final i = pb.indexOf(p);
    if (i >= 0) {
      pb.removeAt(i);
      common++;
    }
  }
  return 2 * common / total;
}

/// Smallest [lrclibMatchScore] worth asking the user about.
const lrclibMatchMin = 0.5;

/// How likely [r] is the song [q], 0..1 (null: no lyrics, instrumental, or the title is not
/// close). Unlike [lrclibScore] it forgives typos, other spellings, another artist credit and
/// another length; the user confirms the match.
@visibleForTesting
double? lrclibMatchScore(LrclibRecord r, LrclibQuery q) {
  if (r.instrumental || (r.synced == null && r.plain == null)) return null;
  final want = lrclibNormalizeTitle(q.title);
  final got = lrclibNormalizeTitle(r.trackName);
  var title = lrclibSimilarity(want, got);
  if (_containsWords(lrclibFold(got), lrclibFold(want)) || _containsWords(lrclibFold(want), lrclibFold(got))) {
    title = math.max(title, 0.8);
  }
  if (title < 0.45) return null;
  final double artist;
  if (q.artist.trim().isEmpty) {
    artist = 0.5;
  } else {
    final primary = lrclibPrimaryArtist(q.artist) ?? q.artist;
    final gotPrimary = lrclibPrimaryArtist(r.artistName) ?? r.artistName;
    artist = math.max(lrclibSimilarity(q.artist, r.artistName), lrclibSimilarity(primary, gotPrimary));
  }
  final d = r.duration;
  final length = d != null && d > 0 && q.durationMs > 0 ? 1 - math.min((d - q.durationMs / 1000).abs() / 30, 1.0) : 0.5;
  final synced = r.synced != null ? 0.04 : 0.0;
  return math.min(0.6 * title + 0.28 * artist + 0.08 * length + synced, 1.0);
}

/// The searches for close matches: looser than [lrclibPlan] (no artist, the artist's songs).
@visibleForTesting
List<LrclibStep> lrclibMatchPlan(LrclibQuery q) {
  final title = lrclibNormalizeTitle(q.title);
  final artist = q.artist.trim();
  final primary = lrclibPrimaryArtist(artist) ?? artist;
  final steps = <LrclibStep>[];
  void push(LrclibStep s) {
    if (!steps.contains(s)) steps.add(s);
  }

  push(LrclibStep(LrclibStepKind.search, title));
  if (primary.isNotEmpty) {
    push(LrclibStep(LrclibStepKind.free, '$title $primary'));
    push(LrclibStep(LrclibStepKind.free, primary));
  }
  push(LrclibStep(LrclibStepKind.free, title));
  return steps;
}

/// Ranks LRCLIB records as close matches of [q]: best first, at most [limit], one per id.
@visibleForTesting
List<LyricsMatch> lrclibRankMatches(List<LrclibRecord> records, LrclibQuery q, {int limit = 6}) {
  final scored = <(double, LrclibRecord)>[];
  for (final r in records) {
    final s = lrclibMatchScore(r, q);
    if (s == null || s < lrclibMatchMin || r.id == null) continue;
    if (scored.any((e) => e.$2.id == r.id)) continue;
    scored.add((s, r));
  }
  // Stable: equal scores keep LRCLIB's order.
  final order = [for (var i = 0; i < scored.length; i++) i]
    ..sort((a, b) {
      final c = scored[b].$1.compareTo(scored[a].$1);
      return c != 0 ? c : a.compareTo(b);
    });
  return [
    for (final i in order.take(limit))
      () {
        final (s, r) = scored[i];
        final text = r.synced ?? r.plain ?? '';
        return LyricsMatch(
          lrclibId: r.id!,
          title: r.trackName,
          artist: r.artistName,
          album: r.albumName,
          durationMs: r.duration != null && r.duration! > 0 ? (r.duration! * 1000).round() : null,
          synced: r.synced != null,
          preview: Lyrics.parseLrc(text).lines.map((l) => l.text).where((t) => t.trim().isNotEmpty).take(4).toList(),
          score: s,
          text: text,
        );
      }(),
  ];
}
