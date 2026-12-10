// Playback "remote": while a group session or another Connect device drives playback, the
// player controls everywhere in the app (player bar, mini player, now playing, keyboard,
// track taps) act on it instead of only the local engine. Port of the old client's
// `playback.remote` (app/src/lib/playback.svelte.ts). Installed by core/realtime (Connect)
// and features/social (group sessions); null means plain local playback.
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/models.dart';

abstract class PlaybackRemote {
  /// "Group session K7M2PQ", "Playing on Pixel 8".
  String get label;

  /// Where tapping the label goes (e.g. the group page); null for the device picker.
  String? get route => null;

  /// False when [PlaybackRemote] only adds a label and local transport stays local.
  bool get handlesTransport => true;

  Future<void> toggle();
  Future<void> play();
  Future<void> pause();
  Future<void> next();
  Future<void> previous();
  Future<void> seek(Duration position);

  /// Tracks picked anywhere in the app while the remote is active (group: added to the shared
  /// queue; Connect: started on the other device). Returns false to fall back to local play.
  Future<bool> playTracks(List<Track> tracks, {int start = 0, bool shuffle = false});

  /// "Add to queue" / "Play next" while the remote is active. False falls back to local.
  Future<bool> enqueue(List<Track> tracks);

  /// The sleep timer ran out: silence this device only (null = nothing to stop here).
  void Function()? get sleep => null;
}

final playbackRemoteProvider = NotifierProvider<PlaybackRemoteNotifier, PlaybackRemote?>(PlaybackRemoteNotifier.new);

class PlaybackRemoteNotifier extends Notifier<PlaybackRemote?> {
  @override
  PlaybackRemote? build() => null;

  void set(PlaybackRemote? remote) => state = remote;

  /// Clears [remote] only if it is still the installed one.
  void clear(PlaybackRemote remote) {
    if (identical(state, remote)) state = null;
  }
}

/// What another device plays while this one controls it (Connect), for the player bar, mini
/// player and seek bar; null = they show the local player.
@immutable
class RemoteNowPlaying {
  const RemoteNowPlaying({required this.track, required this.playing, required this.positionMs, required this.atMs});
  final Track? track;
  final bool playing;

  /// Position at local time [atMs] (ms since epoch).
  final int positionMs;
  final int atMs;

  Duration positionAt(int nowMs) {
    final p = playing ? positionMs + (nowMs - atMs).clamp(0, 1 << 31) : positionMs;
    final d = track?.durationMs ?? 0;
    return Duration(milliseconds: d > 0 && p > d ? d : p);
  }

  @override
  bool operator ==(Object other) =>
      other is RemoteNowPlaying &&
      other.track?.id == track?.id &&
      other.playing == playing &&
      other.positionMs == positionMs &&
      other.atMs == atMs;

  @override
  int get hashCode => Object.hash(track?.id, playing, positionMs, atMs);
}

final remoteNowPlayingProvider = NotifierProvider<RemoteNowPlayingNotifier, RemoteNowPlaying?>(
  RemoteNowPlayingNotifier.new,
);

class RemoteNowPlayingNotifier extends Notifier<RemoteNowPlaying?> {
  @override
  RemoteNowPlaying? build() => null;

  void set(RemoteNowPlaying? v) {
    if (v != state) state = v;
  }
}
