// Library DTOs, mirroring crates/core/src/lib.rs (the API contract).
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'json.dart';
import 'tier.dart';

typedef Id = int;

/// Songs from this device's own storage (core/local) have negative ids; the server's are
/// positive, so the two never collide and anything server-side can tell them apart.
bool isLocalId(Id id) => id < 0;

/// Cover ids of local songs: this prefix and the image file's path on this device.
const localCoverPrefix = 'local:';

/// The image file behind a local cover id (null for the server's covers).
String? localCoverPath(String? coverId) =>
    coverId != null && coverId.startsWith(localCoverPrefix) ? coverId.substring(localCoverPrefix.length) : null;

@immutable
class Artist {
  const Artist({required this.id, required this.name, this.albumCount = 0, this.coverId});

  final Id id;
  final String name;
  final int albumCount;
  final String? coverId;

  factory Artist.fromJson(Json j) => Artist(
    id: asInt(j['id']),
    name: asString(j['name']),
    albumCount: asInt(j['album_count']),
    coverId: asStringOrNull(j['cover_id']),
  );

  Json toJson() => {'id': id, 'name': name, 'album_count': albumCount, 'cover_id': coverId};
}

@immutable
class Album {
  const Album({
    required this.id,
    required this.title,
    required this.artistId,
    required this.artist,
    this.year,
    this.genre,
    this.trackCount = 0,
    this.durationMs = 0,
    this.coverId,
  });

  final Id id;
  final String title;
  final Id artistId;
  final String artist;
  final int? year;
  final String? genre;
  final int trackCount;
  final int durationMs;
  final String? coverId;

  Duration get duration => Duration(milliseconds: durationMs);

  factory Album.fromJson(Json j) => Album(
    id: asInt(j['id']),
    title: asString(j['title']),
    artistId: asInt(j['artist_id']),
    artist: asString(j['artist']),
    year: asIntOrNull(j['year']),
    genre: asStringOrNull(j['genre']),
    trackCount: asInt(j['track_count']),
    durationMs: asInt(j['duration_ms']),
    coverId: asStringOrNull(j['cover_id']),
  );

  Json toJson() => {
    'id': id,
    'title': title,
    'artist_id': artistId,
    'artist': artist,
    'year': year,
    'genre': genre,
    'track_count': trackCount,
    'duration_ms': durationMs,
    'cover_id': coverId,
  };
}

@immutable
class Track {
  const Track({
    required this.id,
    required this.title,
    required this.artistId,
    required this.artist,
    required this.albumId,
    required this.album,
    this.trackNo,
    this.discNo,
    this.year,
    this.genre,
    this.durationMs = 0,
    this.coverId,
    this.gainDb,
    this.liked = false,
  });

  final Id id;
  final String title;
  final Id artistId;
  final String artist;
  final Id albumId;
  final String album;
  final int? trackNo;
  final int? discNo;
  final int? year;
  final String? genre;
  final int durationMs;
  final String? coverId;

  /// dB adjustment to reach the reference loudness (ReplayGain or EBU R128).
  final double? gainDb;
  final bool liked;

  Duration get duration => Duration(milliseconds: durationMs);

  Track copyWith({bool? liked}) => Track(
    id: id,
    title: title,
    artistId: artistId,
    artist: artist,
    albumId: albumId,
    album: album,
    trackNo: trackNo,
    discNo: discNo,
    year: year,
    genre: genre,
    durationMs: durationMs,
    coverId: coverId,
    gainDb: gainDb,
    liked: liked ?? this.liked,
  );

  factory Track.fromJson(Json j) => Track(
    id: asInt(j['id']),
    title: asString(j['title']),
    artistId: asInt(j['artist_id']),
    artist: asString(j['artist']),
    albumId: asInt(j['album_id']),
    album: asString(j['album']),
    trackNo: asIntOrNull(j['track_no']),
    discNo: asIntOrNull(j['disc_no']),
    year: asIntOrNull(j['year']),
    genre: asStringOrNull(j['genre']),
    durationMs: asInt(j['duration_ms']),
    coverId: asStringOrNull(j['cover_id']),
    gainDb: asDoubleOrNull(j['gain_db']),
    liked: asBool(j['liked']),
  );

  Json toJson() => {
    'id': id,
    'title': title,
    'artist_id': artistId,
    'artist': artist,
    'album_id': albumId,
    'album': album,
    'track_no': trackNo,
    'disc_no': discNo,
    'year': year,
    'genre': genre,
    'duration_ms': durationMs,
    'cover_id': coverId,
    'gain_db': gainDb,
    'liked': liked,
  };
}

@immutable
class Playlist {
  const Playlist({
    required this.id,
    required this.name,
    required this.ownerId,
    required this.owner,
    this.trackCount = 0,
    this.durationMs = 0,
    this.collaborative = false,
    this.smartRules,
    this.coverId,
    this.description,
  });

  /// Longest description the server accepts, in characters.
  static const maxDescription = 300;

  final Id id;
  final String name;
  final Id ownerId;
  final String owner;
  final int trackCount;
  final int durationMs;
  final bool collaborative;

  /// Opaque smart-playlist rules (see app/src/lib/smartrules.ts); null for a normal playlist.
  final Object? smartRules;

  /// Custom uploaded cover (content-hash id, so a new upload is a new URL); null shows the collage.
  final String? coverId;

  /// Optional free text shown under the title; null when there is none.
  final String? description;

  bool get isSmart => smartRules != null;

  factory Playlist.fromJson(Json j) => Playlist(
    id: asInt(j['id']),
    name: asString(j['name']),
    ownerId: asInt(j['owner_id']),
    owner: asString(j['owner']),
    trackCount: asInt(j['track_count']),
    durationMs: asInt(j['duration_ms']),
    collaborative: asBool(j['collaborative']),
    smartRules: j['smart_rules'],
    coverId: asStringOrNull(j['cover_id']),
    description: _blankToNull(asStringOrNull(j['description'])),
  );
}

String? _blankToNull(String? s) => s == null || s.trim().isEmpty ? null : s;

/// A generated mix ("Daily Mix 1-6", "Discover Weekly").
@immutable
class Mix {
  const Mix({
    required this.id,
    required this.title,
    this.description = '',
    this.tracks = const [],
    this.coverIds = const [],
    this.generatedAt,
  });

  /// "daily-1".."daily-6" or "discover-weekly".
  final String id;
  final String title;
  final String description;
  final List<Track> tracks;

  /// Up to 4 distinct album covers (for a mosaic).
  final List<String> coverIds;
  final int? generatedAt;

  factory Mix.fromJson(Json j) => Mix(
    id: asString(j['id']),
    title: asString(j['title']),
    description: asString(j['description']),
    tracks: asList(j['tracks'], Track.fromJson),
    coverIds: asStringList(j['cover_ids']),
    generatedAt: asIntOrNull(j['generated_at']),
  );
}

/// A tagged item (`kind`) in home sections and the search "top" hit.
sealed class LibraryItem {
  const LibraryItem();

  /// Parses `{kind, ...fields}`; null for kinds this client doesn't know (newer servers).
  static LibraryItem? fromJson(Json j) => switch (j['kind']) {
    'track' => TrackItem(Track.fromJson(j)),
    'album' => AlbumItem(Album.fromJson(j)),
    'artist' => ArtistItem(Artist.fromJson(j)),
    'playlist' => PlaylistItem(Playlist.fromJson(j)),
    'mix' => MixItem(Mix.fromJson(j)),
    _ => null,
  };
}

final class TrackItem extends LibraryItem {
  const TrackItem(this.track);
  final Track track;
}

final class AlbumItem extends LibraryItem {
  const AlbumItem(this.album);
  final Album album;
}

final class ArtistItem extends LibraryItem {
  const ArtistItem(this.artist);
  final Artist artist;
}

final class PlaylistItem extends LibraryItem {
  const PlaylistItem(this.playlist);
  final Playlist playlist;
}

final class MixItem extends LibraryItem {
  const MixItem(this.mix);
  final Mix mix;
}

@immutable
class HomeSection {
  const HomeSection({required this.id, required this.title, required this.items});

  /// e.g. jump_back_in, recently_played, made_for_you, new_in_library, top_songs_month.
  final String id;
  final String title;
  final List<LibraryItem> items;

  factory HomeSection.fromJson(Json j) => HomeSection(
    id: asString(j['id']),
    title: asString(j['title']),
    items: [
      for (final e in (j['items'] as List? ?? const []))
        if (e is Map) ?LibraryItem.fromJson(e.cast<String, dynamic>()),
    ],
  );
}

@immutable
class SearchResults {
  const SearchResults({
    this.top,
    this.tracks = const [],
    this.artists = const [],
    this.albums = const [],
    this.playlists = const [],
  });

  final LibraryItem? top;
  final List<Track> tracks;
  final List<Artist> artists;
  final List<Album> albums;
  final List<Playlist> playlists;

  bool get isEmpty => top == null && tracks.isEmpty && artists.isEmpty && albums.isEmpty && playlists.isEmpty;

  factory SearchResults.fromJson(Json j) => SearchResults(
    top: j['top'] is Map ? LibraryItem.fromJson(asJson(j['top'])) : null,
    tracks: asList(j['tracks'], Track.fromJson),
    artists: asList(j['artists'], Artist.fromJson),
    albums: asList(j['albums'], Album.fromJson),
    playlists: asList(j['playlists'], Playlist.fromJson),
  );
}

@immutable
class ArtistDetail {
  const ArtistDetail({required this.artist, required this.albums});
  final Artist artist;
  final List<Album> albums;

  factory ArtistDetail.fromJson(Json j) =>
      ArtistDetail(artist: Artist.fromJson(asJson(j['artist'])), albums: asList(j['albums'], Album.fromJson));
}

@immutable
class AlbumDetail {
  const AlbumDetail({required this.album, required this.tracks});
  final Album album;
  final List<Track> tracks;

  factory AlbumDetail.fromJson(Json j) =>
      AlbumDetail(album: Album.fromJson(asJson(j['album'])), tracks: asList(j['tracks'], Track.fromJson));
}

@immutable
class PlaylistDetail {
  const PlaylistDetail({required this.playlist, required this.tracks});
  final Playlist playlist;
  final List<Track> tracks;

  factory PlaylistDetail.fromJson(Json j) =>
      PlaylistDetail(playlist: Playlist.fromJson(asJson(j['playlist'])), tracks: asList(j['tracks'], Track.fromJson));
}

/// One word (or syllable) of a word-synced line ("enhanced LRC": `<mm:ss.xx>word`).
@immutable
class LyricWord {
  const LyricWord({required this.timeMs, required this.text});
  final int timeMs;

  /// The word with the space that follows it, so joining [LyricLine.words] gives the line.
  final String text;
}

@immutable
class LyricLine {
  const LyricLine({this.timeMs, required this.text, this.words = const []});
  final int? timeMs;

  /// The text as shown (word stamps taken out).
  final String text;

  /// Word timings when the line has them; empty otherwise.
  final List<LyricWord> words;

  bool get wordSynced => words.isNotEmpty;

  /// Reads the server's line; word stamps it passes through in the text become [words].
  factory LyricLine.fromJson(Json j) => LyricLine.parse(asIntOrNull(j['time_ms']), asString(j['text']));

  /// A line from [raw] text that may carry `<mm:ss.xx>` word stamps.
  factory LyricLine.parse(int? timeMs, String raw) {
    final (text, words) = parseWordStamps(raw, timeMs);
    return LyricLine(timeMs: timeMs, text: text, words: words);
  }
}

final _wordStamp = RegExp(r'<(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)>');

/// Splits [raw] at its `<mm:ss.xx>` word stamps: the clean text and the words with their
/// start times (none when [raw] has no stamps). Text before the first stamp starts at [lineMs].
(String, List<LyricWord>) parseWordStamps(String raw, int? lineMs) {
  final matches = _wordStamp.allMatches(raw).toList();
  if (matches.isEmpty) return (raw, const []);
  final words = <LyricWord>[];
  final buf = StringBuffer();
  void add(int? at, String text) {
    if (text.isEmpty) return;
    buf.write(text);
    if (text.trim().isEmpty && words.isNotEmpty) {
      // Spacing between stamps belongs to the word before it.
      final last = words.removeLast();
      words.add(LyricWord(timeMs: last.timeMs, text: last.text + text));
      return;
    }
    words.add(LyricWord(timeMs: at ?? lineMs ?? 0, text: text));
  }

  add(lineMs, raw.substring(0, matches.first.start));
  for (var i = 0; i < matches.length; i++) {
    final m = matches[i];
    final end = i + 1 < matches.length ? matches[i + 1].start : raw.length;
    final secs = double.tryParse(m.group(2)!.replaceAll(':', '.')) ?? 0;
    final ms = int.parse(m.group(1)!) * 60000 + (secs * 1000).round();
    add(ms, raw.substring(m.end, end));
  }
  final text = buf.toString().trim();
  // Trailing stamps with no text (the end of the last word) leave nothing to show.
  return (text, words.where((w) => w.text.trim().isNotEmpty).toList());
}

@immutable
class Lyrics {
  const Lyrics({required this.synced, required this.lines, this.source = ''});
  final bool synced;
  final List<LyricLine> lines;
  final String source;

  /// Some lines carry word timings (sung word by word).
  bool get wordSynced => lines.any((l) => l.wordSynced);

  factory Lyrics.fromJson(Json j) =>
      Lyrics(synced: asBool(j['synced']), lines: asList(j['lines'], LyricLine.fromJson), source: asString(j['source']));

  /// Parses LRC like the server does (`[mm:ss.xx]` line stamps, several per line, `[offset:ms]`,
  /// `<mm:ss.xx>` word stamps); text without stamps gives unsynced lyrics.
  factory Lyrics.parseLrc(String src, {String source = ''}) {
    final lines = <LyricLine>[];
    final plain = <String>[];
    var offset = 0;
    final stamp = RegExp(r'^\[([^\]]*)\]');
    for (final raw in src.split(RegExp(r'\r?\n'))) {
      var rest = raw.trim();
      final stamps = <int>[];
      var tagged = false;
      for (var m = stamp.firstMatch(rest); m != null; m = stamp.firstMatch(rest)) {
        tagged = true;
        final tag = m.group(1)!;
        if (tag.startsWith('offset:')) {
          offset = int.tryParse(tag.substring(7).trim()) ?? 0;
        } else {
          final ms = _lineStamp(tag);
          if (ms != null) stamps.add(ms);
        }
        rest = rest.substring(m.end).trimLeft();
      }
      if (stamps.isEmpty) {
        if (!tagged && rest.isNotEmpty) plain.add(rest);
        continue;
      }
      for (final ms in stamps) {
        final at = math.max(0, ms - offset);
        final l = LyricLine.parse(at, rest);
        lines.add(
          offset == 0
              ? l
              : LyricLine(
                  timeMs: at,
                  text: l.text,
                  words: [for (final w in l.words) LyricWord(timeMs: math.max(0, w.timeMs - offset), text: w.text)],
                ),
        );
      }
    }
    if (lines.isEmpty) {
      return Lyrics(
        synced: false,
        lines: [for (final t in plain) LyricLine(text: t)],
        source: source,
      );
    }
    lines.sort((a, b) => a.timeMs!.compareTo(b.timeMs!));
    return Lyrics(synced: true, lines: lines, source: source);
  }
}

/// A song on LRCLIB whose name is close to the one asked about (not an exact match): offered
/// to the user, who confirms it before its lyrics are kept for the track.
@immutable
class LyricsMatch {
  const LyricsMatch({
    required this.lrclibId,
    required this.title,
    this.artist = '',
    this.album = '',
    this.durationMs,
    this.synced = false,
    this.preview = const [],
    this.score = 0,
    this.text,
  });

  final int lrclibId;
  final String title;
  final String artist;
  final String album;
  final int? durationMs;
  final bool synced;

  /// The first few lines, without timestamps.
  final List<String> preview;

  /// How close the match is, 0..1.
  final double score;

  /// The lyrics themselves, when already downloaded (songs on this device).
  final String? text;

  factory LyricsMatch.fromJson(Json j) => LyricsMatch(
    lrclibId: asIntOrNull(j['lrclib_id']) ?? 0,
    title: asString(j['title']),
    artist: asString(j['artist']),
    album: asString(j['album']),
    durationMs: asIntOrNull(j['duration_ms']),
    synced: asBool(j['synced']),
    preview: asStringList(j['preview']),
    score: j['score'] is num ? (j['score']! as num).toDouble() : 0,
  );
}

/// "mm:ss.xx" / "mm:ss" → ms (null for metadata tags such as "ar:Artist").
int? _lineStamp(String t) {
  final i = t.indexOf(':');
  if (i <= 0) return null;
  final m = int.tryParse(t.substring(0, i).trim());
  final s = double.tryParse(t.substring(i + 1).trim().replaceAll(':', '.'));
  if (m == null || s == null || s < 0) return null;
  return m * 60000 + (s * 1000).round();
}

/// A search hit inside song lyrics; `snippet` marks matches with `[` `]`.
@immutable
class LyricsHit {
  const LyricsHit({required this.track, required this.snippet});
  final Track track;
  final String snippet;

  factory LyricsHit.fromJson(Json j) =>
      LyricsHit(track: Track.fromJson(asJson(j['track'])), snippet: asString(j['snippet']));
}

/// `GET tracks/{id}/stream-url` → short-lived (10 min) signed URL, already absolute here.
/// Newer servers also say what the URL serves ([tier], [codec], [bitrateKbps], [sampleRate],
/// [lossless]); older ones leave those null.
@immutable
class StreamUrl {
  const StreamUrl({
    required this.url,
    required this.expiresAt,
    this.tier,
    this.codec,
    this.bitrateKbps,
    this.sampleRate,
    this.lossless = false,
    this.downloaded = false,
  });
  final String url;

  /// Unix seconds.
  final int expiresAt;
  final Tier? tier;

  /// "AAC" for transcoded tiers; the source codec ("FLAC", "MP3", "ALAC", ...) for originals.
  final String? codec;
  final int? bitrateKbps;

  /// Hz (44100, 48000, 96000, ...).
  final int? sampleRate;
  final bool lossless;

  /// Played from a download on this device (core/offline), not streamed.
  final bool downloaded;

  /// The same stream description with another (e.g. resolved absolute) [url].
  StreamUrl withUrl(String url) => StreamUrl(
    url: url,
    expiresAt: expiresAt,
    tier: tier,
    codec: codec,
    bitrateKbps: bitrateKbps,
    sampleRate: sampleRate,
    lossless: lossless,
    downloaded: downloaded,
  );

  DateTime get expires => DateTime.fromMillisecondsSinceEpoch(expiresAt * 1000);

  /// True when the URL expires within [margin] (default 30 s) of [now].
  bool expiresSoon({DateTime? now, Duration margin = const Duration(seconds: 30)}) =>
      expires.difference(now ?? DateTime.now()) < margin;

  factory StreamUrl.fromJson(Json j) => StreamUrl(
    url: asString(j['url']),
    expiresAt: asInt(j['expires_at']),
    tier: Tier.tryParse(j['tier']),
    codec: asStringOrNull(j['codec']),
    bitrateKbps: asIntOrNull(j['bitrate_kbps']),
    sampleRate: asIntOrNull(j['sample_rate']),
    lossless: asBool(j['lossless']),
  );
}

/// Report of a play, sent when a track ends or is skipped.
@immutable
class PlayReport {
  const PlayReport({required this.trackId, required this.listenedMs, required this.skipped, required this.playedAt});
  final Id trackId;
  final int listenedMs;
  final bool skipped;

  /// Unix seconds.
  final int playedAt;

  Json toJson() => {'track_id': trackId, 'listened_ms': listenedMs, 'skipped': skipped, 'played_at': playedAt};
}

/// A track in a smart-shuffled playlist; `recommended` marks songs mixed in from outside.
@immutable
class ShuffleItem {
  const ShuffleItem({required this.track, required this.recommended});
  final Track track;
  final bool recommended;

  factory ShuffleItem.fromJson(Json j) => ShuffleItem(track: Track.fromJson(j), recommended: asBool(j['recommended']));
}
