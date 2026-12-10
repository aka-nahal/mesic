// What a mix page shows: a server mix (`daily-N`, `discover-weekly`) or a radio station
// built on the fly from a song, artist or album (`radio-<kind>-<id>`).
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_error.dart';
import '../../core/auth/session.dart';
import '../../core/models/models.dart';
import 'browse_cards.dart';

sealed class MixSource {
  const MixSource();

  static final _radio = RegExp(r'^radio-(track|artist|album)-(\d+)$');

  static MixSource parse(String id) {
    final m = _radio.firstMatch(id);
    if (m == null) return ServerMix(id);
    return RadioMix(RadioSeedKind.values.byName(m.group(1)!), int.parse(m.group(2)!));
  }
}

final class ServerMix extends MixSource {
  const ServerMix(this.id);
  final String id;
}

final class RadioMix extends MixSource {
  const RadioMix(this.kind, this.seed);
  final RadioSeedKind kind;
  final Id seed;
}

enum MixKind { daily, discover, radio }

@immutable
class MixPage {
  const MixPage({required this.mix, required this.kind});
  final Mix mix;
  final MixKind kind;

  String get overline => switch (kind) {
    MixKind.daily => 'MADE FOR YOU',
    MixKind.discover => 'DISCOVER WEEKLY',
    MixKind.radio => 'RADIO',
  };

  /// "Made for you" / "Radio" lead of the meta line.
  String get label => switch (kind) {
    MixKind.daily || MixKind.discover => 'Made for you',
    MixKind.radio => 'Radio',
  };

  Duration get duration => Duration(milliseconds: mix.tracks.fold(0, (n, t) => n + t.durationMs));
}

/// The first [max] distinct covers: [first] (if any), then the tracks' covers.
List<String> mixCovers(String? first, Iterable<Track> tracks, {int max = 4}) {
  final out = <String>[?first];
  for (final t in tracks) {
    final c = t.coverId;
    if (c != null && !out.contains(c)) out.add(c);
    if (out.length >= max) break;
  }
  return out;
}

final mixPageProvider = FutureProvider.autoDispose.family<MixPage, String>((ref, id) async {
  final api = ref.watch(apiProvider);
  switch (MixSource.parse(id)) {
    case ServerMix(:final id):
      Mix mix;
      try {
        mix = await api.mix(id);
      } on NotFoundException {
        // Older servers only list mixes (the old app fell back the same way).
        mix = (await api.mixes()).where((m) => m.id == id).firstOrNull ?? (throw const NotFoundException());
      }
      return MixPage(mix: mix, kind: id == 'discover-weekly' ? MixKind.discover : MixKind.daily);
    case RadioMix(:final kind, :final seed):
      final String name;
      final String description;
      final String? cover;
      var lead = <Track>[];
      switch (kind) {
        case RadioSeedKind.track:
          final t = await api.track(seed);
          name = t.title;
          description = 'Songs like “${t.title}” by ${t.artist}, picked from your library.';
          cover = t.coverId;
          lead = [t];
        case RadioSeedKind.artist:
          final a = (await api.artist(seed)).artist;
          name = a.name;
          description = 'Music from ${a.name} and artists that sound like them.';
          cover = a.coverId;
        case RadioSeedKind.album:
          final a = (await api.album(seed)).album;
          name = a.title;
          description = 'Songs in the spirit of ${a.title} by ${a.artist}.';
          cover = a.coverId;
      }
      final radio = await api.radio(
        seedTrack: kind == RadioSeedKind.track ? seed : null,
        seedArtist: kind == RadioSeedKind.artist ? seed : null,
        seedAlbum: kind == RadioSeedKind.album ? seed : null,
        limit: 50,
      );
      final tracks = [...lead, ...radio.where((t) => !lead.any((l) => l.id == t.id))];
      return MixPage(
        kind: MixKind.radio,
        mix: Mix(
          id: id,
          title: '$name Radio',
          description: description,
          tracks: tracks,
          coverIds: mixCovers(cover, tracks),
          generatedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        ),
      );
  }
});

/// The user's other mixes (for the "More made for you" shelf).
final allMixesProvider = FutureProvider.autoDispose<List<Mix>>((ref) async {
  final api = ref.watch(apiProvider);
  final daily = await api.mixes().catchError((Object _) => <Mix>[]);
  final weekly = await api.mix('discover-weekly').then<Mix?>((m) => m).catchError((Object _) => null);
  return [...daily, ?weekly].where((m) => m.tracks.isNotEmpty).toList();
});

/// Which mix page last started playback (so its play button shows pause while it plays).
final playingMixProvider = NotifierProvider<PlayingMix, String?>(PlayingMix.new);

class PlayingMix extends Notifier<String?> {
  @override
  String? build() => null;
  void set(String? id) => state = id;
}
