// Playlist page state: the detail with optimistic edits (remove, reorder, rename), and the
// per-device smart shuffle preference with its shuffled list.
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_error.dart';
import '../../../core/auth/session.dart';
import '../../../core/models/models.dart';
import '../../../core/shell/sidebar.dart' show sidebarPlaylistsProvider;
import '../../../core/storage/prefs.dart';
import '../../../core/widgets/playlist_artwork.dart';

final playlistProvider = AsyncNotifierProvider.autoDispose.family<PlaylistController, PlaylistDetail, Id>(
  PlaylistController.new,
);

/// Copy of [p] with counts recomputed from [tracks] (and optionally a new name / flag, or the
/// cover of [coverFrom]).
Playlist playlistWith(
  Playlist p, {
  List<Track>? tracks,
  String? name,
  bool? collaborative,
  Object? smartRules,
  Playlist? coverFrom,
}) => Playlist(
  id: p.id,
  name: name ?? p.name,
  ownerId: p.ownerId,
  owner: p.owner,
  trackCount: tracks?.length ?? p.trackCount,
  durationMs: tracks == null ? p.durationMs : tracks.fold(0, (a, t) => a + t.durationMs),
  collaborative: collaborative ?? p.collaborative,
  smartRules: smartRules ?? p.smartRules,
  coverId: coverFrom == null ? p.coverId : coverFrom.coverId,
  description: p.description,
);

/// [list] with the item at [from] moved to [to] (server semantics: remove, then insert at
/// [to] in the shortened list).
List<T> moved<T>(List<T> list, int from, int to) {
  final out = [...list];
  final e = out.removeAt(from);
  out.insert(to, e);
  return out;
}

/// Puts [tracks] back at [positions] of playlist [id] (undo of [PlaylistController.remove]);
/// positions ascending. Works on the container: the Undo toast outlives the playlist page.
Future<void> restoreToPlaylist(ProviderContainer container, Id id, List<int> positions, List<Track> tracks) async {
  final api = container.read(apiProvider);
  try {
    for (var i = 0; i < positions.length; i++) {
      await api.playlistAdd(id, [tracks[i].id], position: positions[i]);
    }
  } finally {
    // Also when it stopped halfway: show what the playlist holds now.
    container.read(playlistRevisionProvider.notifier).bump(id);
    container.invalidate(sidebarPlaylistsProvider);
  }
}

class PlaylistController extends AsyncNotifier<PlaylistDetail> {
  PlaylistController(this.id);
  final Id id;

  @override
  Future<PlaylistDetail> build() {
    // Edits made elsewhere (add to playlist from any menu) refetch.
    ref.watch(playlistRevisionProvider.select((m) => m[id]));
    return ref.watch(apiProvider).playlist(id);
  }

  PlaylistDetail? get _now => state.value;

  void _set(PlaylistDetail d) => state = AsyncData(d);

  void _setTracks(List<Track> tracks) {
    final d = _now;
    if (d != null) {
      _set(
        PlaylistDetail(
          playlist: playlistWith(d.playlist, tracks: tracks),
          tracks: tracks,
        ),
      );
    }
  }

  /// Other views (collage, sidebar counts) refresh without refetching this page.
  void _notifyOthers() {
    ref.invalidate(playlistCoverIdsProvider(id));
    ref.invalidate(sidebarPlaylistsProvider);
  }

  /// Removes the entries at [positions] (optimistic; reverts and rethrows on failure).
  Future<void> remove(List<int> positions) async {
    final d = _now;
    if (d == null || positions.isEmpty) return;
    final drop = positions.toSet();
    _setTracks([
      for (var i = 0; i < d.tracks.length; i++)
        if (!drop.contains(i)) d.tracks[i],
    ]);
    try {
      await ref.read(apiProvider).playlistRemove(id, positions.toList()..sort());
      _notifyOthers();
    } catch (_) {
      _set(d);
      rethrow;
    }
  }

  /// Moves one entry (optimistic). [to] uses server semantics, see [moved].
  Future<void> reorder(int from, int to) async {
    final d = _now;
    if (d == null || from == to) return;
    _setTracks(moved(d.tracks, from, to));
    try {
      await ref.read(apiProvider).playlistReorder(id, from, to);
      if (from < 4 || to < 4) ref.invalidate(playlistCoverIdsProvider(id));
    } catch (_) {
      _set(d);
      rethrow;
    }
  }

  Future<void> rename(String name) async {
    final p = await ref.read(apiProvider).updatePlaylist(id, name: name);
    final d = _now;
    if (d != null) {
      _set(
        PlaylistDetail(
          playlist: playlistWith(d.playlist, name: p.name),
          tracks: d.tracks,
        ),
      );
    }
    ref.invalidate(sidebarPlaylistsProvider);
  }

  /// Saves the name and description from the edit dialog (only what changed is sent; an
  /// empty description clears it).
  Future<void> editDetails({required String name, required String description}) async {
    final d = _now;
    if (d == null) return;
    final before = d.playlist;
    final rename = name != before.name;
    final describe = description != (before.description ?? '');
    if (!rename && !describe) return;
    final p = await ref
        .read(apiProvider)
        .updatePlaylist(id, name: rename ? name : null, description: describe ? description : null);
    final now = _now ?? d;
    // The server's counts are stored ones (0 for smart playlists): keep the loaded tracks'.
    _set(
      PlaylistDetail(
        playlist: playlistWith(p, tracks: now.tracks),
        tracks: now.tracks,
      ),
    );
    if (rename) ref.invalidate(sidebarPlaylistsProvider);
  }

  /// Uploads a custom cover (owner only) and shows it everywhere.
  Future<void> setCover(List<int> bytes, {required String filename}) async {
    await ref.read(apiProvider).uploadPlaylistCover(id, bytes, filename: filename);
    await _reloadCover();
  }

  /// Drops the custom cover: back to the collage.
  Future<void> removeCover() async {
    await ref.read(apiProvider).deletePlaylistCover(id);
    await _reloadCover();
  }

  Future<void> _reloadCover() async {
    final fresh = await ref.read(apiProvider).playlist(id);
    final d = _now;
    _set(
      PlaylistDetail(
        playlist: playlistWith(d?.playlist ?? fresh.playlist, coverFrom: fresh.playlist),
        tracks: d?.tracks ?? fresh.tracks,
      ),
    );
    _notifyOthers();
  }

  Future<void> setCollaborative(bool on) async {
    final d = _now;
    if (d != null) {
      _set(
        PlaylistDetail(
          playlist: playlistWith(d.playlist, collaborative: on),
          tracks: d.tracks,
        ),
      );
    }
    try {
      await ref.read(apiProvider).updatePlaylist(id, collaborative: on);
      ref.invalidate(sidebarPlaylistsProvider);
    } catch (_) {
      if (d != null) _set(d);
      rethrow;
    }
  }

  Future<void> saveRules(Map<String, Object?> rules) async {
    await ref.read(apiProvider).updatePlaylist(id, smartRules: rules);
    ref.invalidate(playlistCoverIdsProvider(id));
    ref.invalidateSelf();
    await future;
  }

  Future<void> delete() async {
    await ref.read(apiProvider).deletePlaylist(id);
    ref.invalidate(sidebarPlaylistsProvider);
  }
}

// ---------- smart shuffle (per playlist, this device only) ----------

/// Smart shuffle on/off for one playlist, stored on this device under [PrefKeys.smartShuffle]
/// as `{"<id>": bool}` like the old app.
final smartShuffleProvider = NotifierProvider.autoDispose.family<SmartShuffleSetting, bool, Id>(
  SmartShuffleSetting.new,
);

class SmartShuffleSetting extends Notifier<bool> {
  SmartShuffleSetting(this.id);
  final Id id;

  @override
  bool build() => readSmartShuffle(ref.read(sharedPreferencesProvider).getJson(PrefKeys.smartShuffle), id);

  /// Turns it on/off and remembers the choice.
  Future<void> set(bool on) async {
    state = on;
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setJson(PrefKeys.smartShuffle, {...?prefs.getJson(PrefKeys.smartShuffle), '$id': on});
  }

  /// Turns it off for now without forgetting the saved choice (server can't smart shuffle).
  void suspend() => state = false;
}

bool readSmartShuffle(Map<String, dynamic>? stored, Id id) => stored?['$id'] == true;

/// The smart-shuffled order (recommendations mixed in). Null when the server has no smart
/// shuffle. Invalidate to reshuffle.
final smartShuffleListProvider = FutureProvider.autoDispose.family<List<ShuffleItem>?, Id>((ref, id) async {
  try {
    return await ref.watch(apiProvider).smartShuffle(id);
  } on NotFoundException {
    return null;
  }
});

/// People who may edit a playlist (collaborators sheet).
final playlistCollaboratorsProvider = FutureProvider.autoDispose.family<List<User>, Id>(
  (ref, id) => ref.watch(apiProvider).playlistCollaborators(id),
);
