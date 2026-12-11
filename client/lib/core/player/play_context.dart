// Where the current queue came from (an album, a playlist, Liked Songs, ...). Big Play
// buttons and "now playing" marks on collections compare against this, not against whether
// the current song happens to be in the list.
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/models.dart';
import 'player_providers.dart';

enum PlayContextKind { album, playlist, liked, artist, mix, downloads, device }

@immutable
class PlayContext {
  const PlayContext(this.kind, this.id);
  factory PlayContext.album(Id id) => PlayContext(PlayContextKind.album, '$id');
  factory PlayContext.playlist(Id id) => PlayContext(PlayContextKind.playlist, '$id');
  factory PlayContext.artist(Id id) => PlayContext(PlayContextKind.artist, '$id');
  const PlayContext.mix(String id) : this(PlayContextKind.mix, id);
  static const liked = PlayContext(PlayContextKind.liked, '');
  static const downloads = PlayContext(PlayContextKind.downloads, '');
  static const device = PlayContext(PlayContextKind.device, '');

  final PlayContextKind kind;
  final String id;

  @override
  bool operator ==(Object other) => other is PlayContext && other.kind == kind && other.id == id;

  @override
  int get hashCode => Object.hash(kind, id);

  @override
  String toString() => 'PlayContext(${kind.name}:$id)';
}

/// The source of the queue the player was last given (null: a queue without one, e.g. a
/// single song, a Connect hand-over or a group session). Set by `PlayerNotifier.playTracks`.
final playContextProvider = NotifierProvider<PlayContextNotifier, PlayContext?>(PlayContextNotifier.new);

class PlayContextNotifier extends Notifier<PlayContext?> {
  @override
  PlayContext? build() => null;

  void set(PlayContext? context) => state = context;
}

/// True while the queue loaded from [context] is the one in the player (playing or paused).
final playingFromProvider = Provider.family<bool, PlayContext>(
  (ref, context) => ref.watch(playContextProvider) == context && ref.watch(playerProvider.select((s) => s.hasTrack)),
);
