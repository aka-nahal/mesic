// A song stored on this device (not on the Mesic server), as read from its file's tags.
//
// Local songs play through the same player as everything else: they become [Track]s with
// negative ids (see `isLocalId`) and `local:<path>` cover ids, so the queue, Now Playing,
// lyrics and the visualizer treat them like any other song, while server-side features
// (likes on the server, play reports, Connect, sharing) leave them out.
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/models.dart';

/// File extensions the player and the tag reader both understand.
const localAudioExtensions = {'.mp3', '.flac', '.m4a', '.mp4', '.aac', '.ogg', '.opus', '.wav', '.aif', '.aiff'};

/// True when [path] looks like a song file.
bool isLocalAudioPath(String path) {
  final dot = path.lastIndexOf('.');
  if (dot < 0) return false;
  return localAudioExtensions.contains(path.substring(dot).toLowerCase());
}

/// A stable negative id for [key] (a file path, or an album / artist key): 52 bits of two
/// FNV-1a hashes, so ids survive restarts and rescans and fit in JSON numbers.
Id localIdFor(String key) {
  var a = 0x811c9dc5;
  var b = 0x01000193 ^ 0x5bd1e995;
  for (final c in key.codeUnits) {
    a = ((a ^ c) * 0x01000193) & 0xffffffff;
    b = ((b ^ (c + 0x9e37)) * 0x01000193) & 0xffffffff;
  }
  final h = ((a & 0xfffff) << 32) | b; // 52 bits
  return -(h + 1);
}

/// The file name without folder and extension ("01 Song.flac" → "01 Song").
String fileStem(String path) {
  final name = path.split(RegExp(r'[/\\]')).last;
  final dot = name.lastIndexOf('.');
  return dot > 0 ? name.substring(0, dot) : name;
}

@immutable
class LocalTrack {
  const LocalTrack({
    required this.path,
    required this.modifiedMs,
    required this.size,
    required this.title,
    this.artist,
    this.album,
    this.albumArtist,
    this.trackNo,
    this.discNo,
    this.year,
    this.genre,
    this.durationMs = 0,
    this.cover,
    this.hasLyrics = false,
    this.codec,
    this.sampleRate,
    this.bitrateKbps,
  });

  final String path;

  /// The file's last change and size when its tags were read (a rescan re-reads on change).
  final int modifiedMs;
  final int size;

  final String title;
  final String? artist;
  final String? album;
  final String? albumArtist;
  final int? trackNo;
  final int? discNo;
  final int? year;
  final String? genre;
  final int durationMs;

  /// The cover image file (from the tags or the folder); null for none.
  final String? cover;

  /// The tags hold lyrics (read again when they are shown).
  final bool hasLyrics;

  final String? codec;
  final int? sampleRate;
  final int? bitrateKbps;

  static const unknownArtist = 'Unknown artist';
  static const unknownAlbum = 'Unknown album';

  Id get id => localIdFor(path);
  String get artistName => (artist?.trim().isNotEmpty ?? false) ? artist!.trim() : unknownArtist;
  String get albumName => (album?.trim().isNotEmpty ?? false) ? album!.trim() : unknownAlbum;

  /// The track the rest of the app plays and shows.
  Track toTrack({bool liked = false}) => Track(
    id: id,
    title: title,
    artistId: localIdFor('artist:${artistName.toLowerCase()}'),
    artist: artistName,
    albumId: localIdFor('album:${(albumArtist ?? artistName).toLowerCase()}|${albumName.toLowerCase()}'),
    album: albumName,
    trackNo: trackNo,
    discNo: discNo,
    year: year,
    genre: genre,
    durationMs: durationMs,
    coverId: cover == null ? null : '$localCoverPrefix$cover',
    liked: liked,
  );

  bool sameFile(FileStat s) => s.modified.millisecondsSinceEpoch == modifiedMs && s.size == size;

  Map<String, Object?> toJson() => {
    'path': path,
    'mtime': modifiedMs,
    'size': size,
    'title': title,
    'artist': artist,
    'album': album,
    'albumArtist': albumArtist,
    'track': trackNo,
    'disc': discNo,
    'year': year,
    'genre': genre,
    'ms': durationMs,
    'cover': cover,
    'lyrics': hasLyrics,
    'codec': codec,
    'rate': sampleRate,
    'kbps': bitrateKbps,
  };

  static LocalTrack? fromJson(Object? o) {
    if (o is! Map) return null;
    final path = o['path'];
    if (path is! String) return null;
    int? i(Object? v) => v is num ? v.toInt() : null;
    String? s(Object? v) => v is String && v.isNotEmpty ? v : null;
    return LocalTrack(
      path: path,
      modifiedMs: i(o['mtime']) ?? 0,
      size: i(o['size']) ?? 0,
      title: s(o['title']) ?? fileStem(path),
      artist: s(o['artist']),
      album: s(o['album']),
      albumArtist: s(o['albumArtist']),
      trackNo: i(o['track']),
      discNo: i(o['disc']),
      year: i(o['year']),
      genre: s(o['genre']),
      durationMs: i(o['ms']) ?? 0,
      cover: s(o['cover']),
      hasLyrics: o['lyrics'] == true,
      codec: s(o['codec']),
      sampleRate: i(o['rate']),
      bitrateKbps: i(o['kbps']),
    );
  }
}

/// What the system already knows about a file before its tags are read (Android's
/// MediaStore); used when the tags can't be read.
@immutable
class DeviceFile {
  const DeviceFile({
    required this.path,
    this.modifiedMs,
    this.size,
    this.title,
    this.artist,
    this.album,
    this.durationMs,
    this.trackNo,
    this.year,
  });
  final String path;
  final int? modifiedMs;
  final int? size;
  final String? title;
  final String? artist;
  final String? album;
  final int? durationMs;
  final int? trackNo;
  final int? year;
}
