// Reading song files' tags (title, artist, album, numbers, year, genre, length, cover art,
// lyrics) with audio_metadata_reader. Everything here is synchronous file I/O and runs in a
// background isolate (see LocalLibrary), never on the UI thread.
import 'dart:io';
import 'dart:typed_data';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';

import 'local_track.dart';

/// Picture files next to songs that count as the album's cover, best first.
const _folderCovers = ['cover', 'folder', 'front', 'album', 'albumart'];
const _imageExts = ['.jpg', '.jpeg', '.png', '.webp'];

String? _clean(String? s) {
  final t = s?.trim();
  if (t == null || t.isEmpty || t == '<unknown>') return null;
  return t;
}

String _codecOf(String path) {
  final dot = path.lastIndexOf('.');
  final ext = dot < 0 ? '' : path.substring(dot + 1).toLowerCase();
  return switch (ext) {
    'm4a' || 'mp4' || 'aac' => 'AAC',
    'aif' || 'aiff' => 'AIFF',
    'ogg' => 'Vorbis',
    _ => ext.toUpperCase(),
  };
}

/// Reads the tags of [files] and writes covers into [coverDir] (one per album, kept between
/// scans). A file whose tags can't be read still becomes a song (from [DeviceFile] hints and
/// its name). Returns [LocalTrack.toJson] maps (sendable between isolates).
List<Map<String, Object?>> readLocalTags(List<DeviceFile> files, String coverDir) {
  final out = <Map<String, Object?>>[];
  for (final f in files) {
    final t = readOne(f, coverDir);
    if (t != null) out.add(t.toJson());
  }
  return out;
}

/// One file (null when it is gone or unreadable altogether).
LocalTrack? readOne(DeviceFile f, String coverDir) {
  final file = File(f.path);
  final FileStat stat;
  try {
    stat = file.statSync();
    if (stat.type == FileSystemEntityType.notFound) return null;
  } catch (_) {
    return null;
  }
  AudioMetadata? m;
  try {
    m = readMetadata(file, getImage: true);
  } catch (_) {
    m = null; // unsupported or damaged tags: the system's hints and the file name
  }
  final title = _clean(m?.title) ?? _clean(f.title) ?? fileStem(f.path);
  final artist = _clean(m?.artist) ?? _clean(f.artist);
  final album = _clean(m?.album) ?? _clean(f.album);
  final albumArtist = _clean(m?.albumArtist);
  var trackNo = m?.trackNumber;
  var discNo = m?.discNumber;
  final hintTrack = f.trackNo;
  if (trackNo == null && hintTrack != null && hintTrack > 0) {
    // MediaStore packs the disc into the thousands.
    trackNo = hintTrack % 1000;
    if (hintTrack >= 1000) discNo ??= hintTrack ~/ 1000;
  }
  final year = m?.year?.year ?? ((f.year ?? 0) > 0 ? f.year : null);
  final genres = m?.genres ?? const <String>[];
  // MediaStore measured the file; the tag reader only estimates some formats (MP3 without a
  // Xing header).
  final hinted = f.durationMs;
  final duration = hinted != null && hinted > 0 ? hinted : (m?.duration?.inMilliseconds ?? 0);
  final lyrics = _bestLyrics(_clean(m?.lyrics), file);

  String? cover;
  try {
    cover = _cover(m?.pictures ?? const [], f.path, coverDir, '${albumArtist ?? artist ?? ''}|${album ?? f.path}');
  } catch (_) {
    cover = null;
  }

  final kbps = m?.bitrate;
  return LocalTrack(
    path: f.path,
    modifiedMs: stat.modified.millisecondsSinceEpoch,
    size: stat.size,
    title: title,
    artist: artist,
    album: album,
    albumArtist: albumArtist,
    trackNo: trackNo != null && trackNo > 0 ? trackNo : null,
    discNo: discNo != null && discNo > 0 ? discNo : null,
    year: year != null && year > 0 ? year : null,
    genre: genres.map((g) => g.trim()).where((g) => g.isNotEmpty).firstOrNull,
    durationMs: duration,
    cover: cover,
    hasLyrics: lyrics != null,
    codec: _codecOf(f.path),
    sampleRate: m?.sampleRate,
    // Some readers report bits per second, some kilobits.
    bitrateKbps: kbps == null || kbps <= 0 ? null : (kbps > 10000 ? (kbps / 1000).round() : kbps),
  );
}

/// The cover file for a song: its embedded front cover (written once per album), else an
/// image such as cover.jpg in its folder.
String? _cover(List<Picture> pictures, String songPath, String coverDir, String albumKey) {
  if (pictures.isNotEmpty) {
    final pic =
        pictures.where((p) => p.pictureType == PictureType.coverFront).firstOrNull ??
        pictures.firstWhere((p) => p.bytes.isNotEmpty, orElse: () => pictures.first);
    if (pic.bytes.isNotEmpty) {
      final ext = pic.mimetype.contains('png') ? 'png' : (pic.mimetype.contains('webp') ? 'webp' : 'jpg');
      final id = localIdFor(albumKey.toLowerCase()).abs().toRadixString(36);
      final out = File('$coverDir${Platform.pathSeparator}$id.$ext');
      if (!out.existsSync() || out.lengthSync() != pic.bytes.length) {
        _writeAtomically(out, pic.bytes);
      }
      return out.path;
    }
  }
  final sep = songPath.lastIndexOf(RegExp(r'[/\\]'));
  if (sep < 0) return null;
  final dir = songPath.substring(0, sep);
  for (final name in _folderCovers) {
    for (final ext in _imageExts) {
      for (final n in [name, name[0].toUpperCase() + name.substring(1)]) {
        final f = File('$dir${Platform.pathSeparator}$n$ext');
        try {
          if (f.existsSync()) return f.path;
        } catch (_) {
          return null; // no access to the folder's pictures (Android without image access)
        }
      }
    }
  }
  return null;
}

void _writeAtomically(File out, Uint8List bytes) {
  final tmp = File('${out.path}.part');
  tmp.writeAsBytesSync(bytes, flush: true);
  tmp.renameSync(out.path);
}

/// The lyrics in [path]'s tags (null when there are none or they can't be read).
String? readEmbeddedLyrics(String path) {
  final file = File(path);
  String? main;
  try {
    main = _clean(readMetadata(file).lyrics);
  } catch (_) {
    main = null;
  }
  return _bestLyrics(main, file);
}

final _lrcStamp = RegExp(r'\[\d{1,3}:\d{1,2}([.:]\d{1,3})?\]');

/// Tag names taggers use for lyrics besides the standard ones (ID3 USLT, Vorbis LYRICS, MP4
/// ©lyr): TXXX frames or Vorbis comments, synced ones first.
/// USLT is here too: on ID3v2.3 files the reader files it with the unknown frames.
const _extraLyricTags = ['SYNCEDLYRICS', 'SYNCED LYRICS', 'USLT', 'LYRICS', 'UNSYNCEDLYRICS', 'UNSYNCED LYRICS'];

/// Frame text with the descriptor's terminator and other control bytes trimmed off.
String? _cleanFrame(String? s) => _clean(s?.replaceAll(RegExp(r'^[\x00-\x08\x0b-\x1f]+|[\x00-\x08\x0b-\x1f]+$'), ''));

/// [main] (the standard lyrics tag) unless it is missing or unsynced and another lyrics tag
/// in [file] has something better.
String? _bestLyrics(String? main, File file) {
  if (main != null && _lrcStamp.hasMatch(main)) return main;
  Map<String, String> extra;
  try {
    extra = switch (readAllMetadata(file, getImage: false)) {
      final Mp3Metadata m => m.customMetadata,
      final VorbisMetadata v => v.unknowns,
      _ => const {},
    };
  } catch (_) {
    return main;
  }
  final upper = {for (final e in extra.entries) e.key.toUpperCase(): e.value};
  String? plain;
  for (final tag in _extraLyricTags) {
    final v = _cleanFrame(upper[tag]);
    if (v == null) continue;
    if (_lrcStamp.hasMatch(v)) return v;
    plain ??= v;
  }
  return main ?? plain;
}

/// Every song file under [roots] (hidden folders and Android's app data skipped).
List<DeviceFile> walkFolders(List<String> roots) {
  final out = <DeviceFile>[];
  final seen = <String>{};
  for (final root in roots) {
    final dir = Directory(root);
    if (!dir.existsSync()) continue;
    final stack = <Directory>[dir];
    while (stack.isNotEmpty) {
      final d = stack.removeLast();
      List<FileSystemEntity> children;
      try {
        children = d.listSync(followLinks: false);
      } catch (_) {
        continue;
      }
      for (final e in children) {
        final name = e.path.split(RegExp(r'[/\\]')).last;
        if (name.startsWith('.')) continue;
        if (e is Directory) {
          if (name == 'Android' && d.path == root) continue;
          stack.add(e);
        } else if (e is File && isLocalAudioPath(e.path) && seen.add(e.path)) {
          out.add(DeviceFile(path: e.path));
        }
      }
    }
  }
  return out;
}
