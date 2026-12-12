// An invented music library for the store screenshots: artists, albums, songs, playlists,
// mixes and lyrics. Every name and line here is made up.
import 'package:mesic/core/models/models.dart';

import 'png.dart';

class FakeArtist {
  const FakeArtist(this.id, this.name, this.cover);
  final int id;
  final String name;
  final CoverStyle cover;
}

class FakeAlbum {
  const FakeAlbum(this.id, this.title, this.artistId, this.year, this.genre, this.cover, this.songs);
  final int id;
  final String title;
  final int artistId;
  final int year;
  final String genre;
  final CoverStyle cover;

  /// (title, seconds)
  final List<(String, int)> songs;
}

const artists = [
  FakeArtist(1, 'Velvet Harbor', CoverStyle(0xFF2B1055, 0xFFD42A6C, 0xFFFFB199, 2, seed: 11)),
  FakeArtist(2, 'Nova Lune', CoverStyle(0xFF0F2027, 0xFF2C5364, 0xFF7FE3FF, 1, seed: 12)),
  FakeArtist(3, 'Kairo Fields', CoverStyle(0xFF3A1C71, 0xFFD76D77, 0xFFFFAF7B, 2, seed: 13)),
  FakeArtist(4, 'Solenne', CoverStyle(0xFF1D2B64, 0xFFF8CDDA, 0xFFFFFFFF, 2, seed: 14)),
  FakeArtist(5, 'Midnight Orchard', CoverStyle(0xFF0B3D2E, 0xFF184E3F, 0xFFA6E33F, 2, seed: 15)),
  FakeArtist(6, 'Saffron Static', CoverStyle(0xFF5A1F00, 0xFFF0B400, 0xFFFFE29A, 2, seed: 16)),
  FakeArtist(7, 'Tidewater Youth', CoverStyle(0xFF003049, 0xFF669BBC, 0xFFFDF0D5, 2, seed: 17)),
  FakeArtist(8, 'Marlow Vey', CoverStyle(0xFF232526, 0xFF414345, 0xFFE0558A, 2, seed: 18)),
  FakeArtist(9, 'Echo Atlas', CoverStyle(0xFF1F1C2C, 0xFF7B5CFF, 0xFFC9B8FF, 2, seed: 19)),
  FakeArtist(10, 'Juniper Coast', CoverStyle(0xFF134E5E, 0xFF71B280, 0xFFF4FFC3, 2, seed: 20)),
];

const albums = [
  FakeAlbum(1, 'Afterglow Avenue', 1, 2025, 'Synth-pop', CoverStyle(0xFF2B0F45, 0xFFE0558A, 0xFFFFB199, 0), [
    ('Neon Tides', 214),
    ('Afterglow Avenue', 238),
    ('Paper Satellites', 197),
    ('Slow Motion Heart', 251),
    ('City of Small Hours', 223),
    ('Chrome & Honey', 205),
    ('Lights Over Marlow Bay', 266),
    ('Static Kisses', 189),
    ('Somewhere Warm', 244),
    ('Last Train Home', 302),
  ]),
  FakeAlbum(2, 'Moon Garden', 2, 2024, 'Dream pop', CoverStyle(0xFF0B132B, 0xFF3A506B, 0xFF6FFFE9, 1), [
    ('Lunar Bloom', 231),
    ('Silver Water', 204),
    ('Glasshouse', 247),
    ('Quiet Orbit', 219),
    ('Moon Garden', 262),
    ('Halo Drift', 198),
    ('Night Swimmer', 236),
    ('Fold the Sky', 281),
  ]),
  FakeAlbum(3, 'Sunburnt Radio', 6, 2023, 'Indie rock', CoverStyle(0xFF9A031E, 0xFFFB8B24, 0xFFFFE29A, 3), [
    ('Sunburnt Radio', 192),
    ('Dust on the Dial', 215),
    ('Highway Prayer', 243),
    ('Copper Skies', 201),
    ('Late Summer Riot', 178),
    ('Golden Hour Again', 226),
    ('Rust & Rain', 254),
  ]),
  FakeAlbum(4, 'Low Tide Letters', 7, 2025, 'Folk', CoverStyle(0xFF003049, 0xFF669BBC, 0xFFFDF0D5, 4), [
    ('Low Tide Letters', 233),
    ('Salt in the Seams', 207),
    ('Harbour Lights', 244),
    ('The Long Way North', 268),
    ('Driftwood', 195),
    ('Lanterns', 221),
    ('Keep the Boat Afloat', 239),
    ('Northern Shore', 257),
  ]),
  FakeAlbum(5, 'Parallel Hearts', 9, 2024, 'Electronic', CoverStyle(0xFF10002B, 0xFF5A189A, 0xFFE0AAFF, 5), [
    ('Parallel Hearts', 246),
    ('Wireframe', 228),
    ('Signal & Noise', 263),
    ('Blue Hour Protocol', 301),
    ('Phase Shift', 214),
    ('Afterimage', 239),
    ('Zero Gravity Dance', 275),
    ('Satellite Lullaby', 288),
  ]),
  FakeAlbum(6, 'Wildflower Hours', 4, 2025, 'Singer-songwriter', CoverStyle(0xFFFFC8DD, 0xFFBDE0FE, 0xFFFF8FAB, 6), [
    ('Wildflower Hours', 212),
    ('Porcelain', 199),
    ('Kitchen Light', 224),
    ('Letters I Never Sent', 248),
    ('Small Brave Things', 205),
    ('Meadowsong', 231),
    ('Hold the Morning', 219),
  ]),
  FakeAlbum(7, 'Orchard Lights', 5, 2022, 'Ambient', CoverStyle(0xFF081C15, 0xFF2D6A4F, 0xFFB7E4C7, 2), [
    ('First Frost', 312),
    ('Orchard Lights', 287),
    ('Moss & Memory', 344),
    ('Canopy', 296),
    ('Evening Rain', 325),
    ('Slow Roots', 359),
  ]),
  FakeAlbum(8, 'Velour', 8, 2024, 'R&B', CoverStyle(0xFF1A1A1D, 0xFF4E0E2E, 0xFFE0558A, 7), [
    ('Velour', 221),
    ('Late Checkout', 236),
    ('Gold Teeth Smile', 198),
    ('Undertow', 249),
    ('Satin Phone Call', 213),
    ('After Midnight Blue', 257),
    ('Slow Burn', 232),
  ]),
  FakeAlbum(9, 'Paper Kingdoms', 3, 2023, 'Alternative', CoverStyle(0xFF3A1C71, 0xFFD76D77, 0xFFFFAF7B, 3), [
    ('Paper Kingdoms', 224),
    ('Glass Crowns', 207),
    ('Run the River', 239),
    ('Weather Vane', 216),
    ('The Cartographer', 268),
    ('Ember Season', 201),
    ('Folded Maps', 245),
  ]),
  FakeAlbum(10, 'Coastline Static', 10, 2025, 'Chillwave', CoverStyle(0xFF134E5E, 0xFF71B280, 0xFFF4FFC3, 0), [
    ('Coastline Static', 228),
    ('Palm Shadows', 214),
    ('Cassette Summer', 241),
    ('Sea Glass', 199),
    ('Pastel Highway', 233),
    ('Tidepool', 256),
  ]),
  FakeAlbum(11, 'Northern Static', 2, 2022, 'Dream pop', CoverStyle(0xFF0F0C29, 0xFF302B63, 0xFF8EC5FC, 4), [
    ('Aurora Line', 244),
    ('Cold Bloom', 219),
    ('Polar Hymn', 271),
    ('Snowblind', 205),
    ('White Noise Lullaby', 238),
  ]),
  FakeAlbum(12, 'Second Sunrise', 1, 2023, 'Synth-pop', CoverStyle(0xFFFF6A8E, 0xFF6B2BD9, 0xFFFFE29A, 5), [
    ('Second Sunrise', 219),
    ('Kaleidoscope Kids', 204),
    ('Heartbeat Arcade', 231),
    ('Velvet Hour', 247),
    ('Run to the Light', 222),
    ('Sugar Static', 193),
  ]),
];

FakeArtist artistById(int id) => artists.firstWhere((a) => a.id == id);
FakeAlbum albumById(int id) => albums.firstWhere((a) => a.id == id);

/// Song ids are album * 100 + track number.
int songId(int albumId, int trackNo) => albumId * 100 + trackNo;

/// Songs the listener has liked.
const likedIds = {101, 104, 107, 202, 205, 302, 403, 501, 504, 602, 604, 801, 806, 902, 1003, 1201};

Json albumJsonOf(FakeAlbum a) => {
  'id': a.id,
  'title': a.title,
  'artist_id': a.artistId,
  'artist': artistById(a.artistId).name,
  'year': a.year,
  'genre': a.genre,
  'track_count': a.songs.length,
  'duration_ms': a.songs.fold<int>(0, (s, e) => s + e.$2 * 1000),
  'cover_id': 'album${a.id}',
};

Json songJson(FakeAlbum a, int i) {
  final (title, secs) = a.songs[i];
  final id = songId(a.id, i + 1);
  return {
    'id': id,
    'title': title,
    'artist_id': a.artistId,
    'artist': artistById(a.artistId).name,
    'album_id': a.id,
    'album': a.title,
    'track_no': i + 1,
    'disc_no': 1,
    'year': a.year,
    'genre': a.genre,
    'duration_ms': secs * 1000,
    'cover_id': 'album${a.id}',
    'gain_db': -4.2,
    'liked': likedIds.contains(id),
  };
}

List<Json> songsOf(FakeAlbum a) => [for (var i = 0; i < a.songs.length; i++) songJson(a, i)];

Json? songById(int id) {
  final a = albums.where((a) => a.id == id ~/ 100).firstOrNull;
  if (a == null) return null;
  final i = id % 100 - 1;
  if (i < 0 || i >= a.songs.length) return null;
  return songJson(a, i);
}

Track songTrack(int id) => Track.fromJson(songById(id)!);

Json artistJsonOf(FakeArtist a) => {
  'id': a.id,
  'name': a.name,
  'album_count': albums.where((x) => x.artistId == a.id).length,
  'cover_id': 'artist${a.id}',
};

const playlists = [
  (1, 'Late Night Drive', 'City lights, open road, nowhere to be.', [101, 801, 504, 1003, 205, 806, 107, 503]),
  (2, 'Sunday Slow Morning', 'Coffee, sunlight and soft songs.', [602, 403, 701, 1002, 604, 401]),
  (3, 'Run Club', null, [301, 1202, 902, 305, 1203, 501]),
  (4, 'Rainy Window', 'For grey afternoons.', [705, 203, 1103, 404, 606]),
];

Json playlistJsonOf((int, String, String?, List<int>) p) => {
  'id': p.$1,
  'name': p.$2,
  'owner_id': 1,
  'owner': 'alex',
  'track_count': p.$4.length,
  'duration_ms': p.$4.fold<int>(0, (s, id) => s + (songById(id)!['duration_ms'] as int)),
  'collaborative': p.$1 == 3,
  'cover_id': null,
  'description': p.$3,
};

Json mixJson(String id, String title, String description, List<int> ids) => {
  'id': id,
  'title': title,
  'description': description,
  'tracks': [for (final i in ids) songById(i)],
  'cover_ids': {for (final i in ids) 'album${i ~/ 100}'}.take(4).toList(),
  'generated_at': 1765000000,
};

final mixes = [
  mixJson('daily-1', 'Daily Mix 1', 'Velvet Harbor, Marlow Vey and more', [101, 801, 1201, 104, 806, 1204]),
  mixJson('daily-2', 'Daily Mix 2', 'Nova Lune, Echo Atlas and more', [201, 501, 1101, 205, 504, 1103]),
  mixJson('daily-3', 'Daily Mix 3', 'Tidewater Youth, Solenne and more', [401, 601, 1001, 403, 604, 1003]),
  mixJson('discover-weekly', 'Discover Weekly', 'New to you, picked from your library', [
    302,
    902,
    702,
    1002,
    305,
    905,
  ]),
];

/// The song on stage in the player shots, and where it is.
const nowPlayingId = 102; // Afterglow Avenue - Velvet Harbor
const nowPlayingPosition = Duration(seconds: 71);

/// Synced lyrics for [nowPlayingId] (invented).
final List<(int, String)> lyrics = [
  (0, 'Streetlights hum a song we used to know'),
  (9500, 'Your jacket on my shoulders, walking slow'),
  (18200, 'Every window paints the night in gold'),
  (26800, 'And I am not afraid of getting old'),
  (35400, 'Down on Afterglow Avenue'),
  (40100, 'Every color looks like you'),
  (44800, 'Hold the moment, let it run'),
  (49600, 'We were chasing down the sun'),
  (56000, 'Down on Afterglow Avenue'),
  (60700, 'Even midnight shines right through'),
  (65400, 'Neon rivers in your eyes'),
  (70300, 'Turn the city into skies'),
  (77200, 'Radio static, a borrowed tune'),
  (82100, 'Dancing barefoot in a parked saloon'),
  (88600, 'You said forever like a little prayer'),
  (95400, 'And I believed it, we were almost there'),
  (103000, 'Down on Afterglow Avenue'),
  (107800, 'Every color looks like you'),
  (112500, 'Hold the moment, let it run'),
  (117300, 'We were chasing down the sun'),
];
