// The reusable "Add to playlist" flow: a sheet (dialog on desktop) listing the playlists the
// user can edit, with an inline "New playlist" and duplicate detection. Call it from any
// track menu or bulk action: `showAddToPlaylist(context, tracks)`.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../auth/session.dart';
import '../models/models.dart';
import '../router/routes.dart';
import '../shell/sidebar.dart' show sidebarPlaylistsProvider;
import '../theme/app_theme.dart';
import '../theme/tokens.dart';
import '../util/format.dart';
import 'artwork.dart';
import 'buttons.dart';
import 'playlist_artwork.dart';
import 'pressable.dart';
import 'sheet.dart';
import 'states.dart';
import 'toast.dart';

/// Opens the picker for [tracks]. Resolves to the playlist they were added to (null if cancelled).
Future<Playlist?> showAddToPlaylist(BuildContext context, List<Track> all) async {
  // Playlists live on the server: songs that are only on this device stay out.
  final tracks = [
    for (final t in all)
      if (!isLocalId(t.id)) t,
  ];
  if (tracks.isEmpty) {
    if (all.isNotEmpty) {
      showToast(context, 'Songs on this device can’t go in playlists', icon: Icons.info_outline_rounded);
    }
    return null;
  }
  final added = await showMesicSheet<_Added>(
    context,
    title: 'Add to playlist',
    builder: (_) => _AddToPlaylist(tracks: tracks),
  );
  if (added == null || !context.mounted) return added?.playlist;
  final p = added.playlist;
  final skipped = tracks.length - added.count;
  showToast(
    context,
    added.count == 0
        ? 'Already in ${p.name}'
        : skipped > 0
        ? 'Added ${plural(added.count, 'song')} to ${p.name} · ${plural(skipped, 'song')} already there'
        : 'Added to ${p.name}',
    icon: Icons.playlist_add_check_rounded,
    actionLabel: 'View',
    onAction: () => context.openPlaylist(p.id),
  );
  return p;
}

/// Playlists [me] may add songs to: own or collaborative, never smart (rules fill those).
List<Playlist> editablePlaylists(Iterable<Playlist> all, Id? me) => [
  for (final p in all)
    if (!p.isSmart && (p.ownerId == me || p.collaborative)) p,
];

/// Which of [tracks] are not in [existing] yet (by track id, keeping order and repeats).
List<Track> missingTracks(List<Track> tracks, Iterable<Track> existing) {
  final have = {for (final t in existing) t.id};
  return [
    for (final t in tracks)
      if (!have.contains(t.id)) t,
  ];
}

class _Added {
  const _Added(this.playlist, this.count);
  final Playlist playlist;
  final int count;
}

class _AddToPlaylist extends ConsumerStatefulWidget {
  const _AddToPlaylist({required this.tracks});
  final List<Track> tracks;

  @override
  ConsumerState<_AddToPlaylist> createState() => _AddToPlaylistState();
}

class _AddToPlaylistState extends ConsumerState<_AddToPlaylist> {
  final _name = TextEditingController();
  final _filter = TextEditingController();
  bool _creating = false;
  bool _busyCreate = false;
  Id? _busy;

  /// Created here, but adding the songs failed: "Create" again only adds them.
  Playlist? _made;

  /// Playlist that already holds every track: the next tap adds them again.
  Id? _confirm;

  @override
  void dispose() {
    _name.dispose();
    _filter.dispose();
    super.dispose();
  }

  List<Id> get _ids => [for (final t in widget.tracks) t.id];

  void _changed(Id id) {
    ref.read(playlistRevisionProvider.notifier).bump(id);
    ref.invalidate(sidebarPlaylistsProvider);
  }

  Future<void> _create() async {
    final name = _name.text.trim();
    if (name.isEmpty || _busyCreate) return;
    setState(() => _busyCreate = true);
    final api = ref.read(apiProvider);
    try {
      var p = _made ?? await api.createPlaylist(name);
      if (_made == null) {
        _made = p;
        ref.invalidate(sidebarPlaylistsProvider);
      } else if (p.name != name) {
        p = _made = await api.updatePlaylist(p.id, name: name);
      }
      await api.playlistAdd(p.id, _ids);
      _changed(p.id);
      if (mounted) Navigator.of(context).pop(_Added(p, widget.tracks.length));
    } catch (e) {
      if (mounted) {
        setState(() => _busyCreate = false);
        final made = _made;
        showToast(
          context,
          made == null ? "Couldn't create the playlist" : "Created ${made.name}, but couldn't add the songs",
          error: true,
        );
      }
    }
  }

  Future<void> _add(Playlist p) async {
    if (_busy != null) return;
    setState(() => _busy = p.id);
    final api = ref.read(apiProvider);
    try {
      var tracks = widget.tracks;
      if (_confirm != p.id) {
        final existing = (await api.playlist(p.id)).tracks;
        final missing = missingTracks(tracks, existing);
        if (missing.isEmpty) {
          if (mounted) {
            setState(() {
              _busy = null;
              _confirm = p.id;
            });
          }
          return;
        }
        tracks = missing;
      }
      await api.playlistAdd(p.id, [for (final t in tracks) t.id]);
      _changed(p.id);
      if (mounted) Navigator.of(context).pop(_Added(p, tracks.length));
    } catch (e) {
      if (mounted) {
        setState(() => _busy = null);
        showToast(context, "Couldn't add to ${p.name}", error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final me = ref.watch(currentUserProvider)?.id;
    final playlists = ref.watch(sidebarPlaylistsProvider);
    final all = editablePlaylists(playlists.value ?? const [], me);
    final q = _filter.text.trim().toLowerCase();
    final shown = q.isEmpty ? all : all.where((p) => p.name.toLowerCase().contains(q)).toList();
    final first = widget.tracks.first;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.xxl, 0, Space.xxl, Space.md),
          child: Row(
            children: [
              Artwork(coverId: first.coverId, size: 36, radius: Radii.artSmall, seed: first.album),
              const SizedBox(width: Space.md),
              Expanded(
                child: Text(
                  widget.tracks.length == 1
                      ? dotJoin([first.title, first.artist])
                      : '${plural(widget.tracks.length, 'song')} selected',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.bodySmall,
                ),
              ),
            ],
          ),
        ),
        AnimatedSize(
          duration: Motion.medium,
          curve: Motion.emphasized,
          alignment: Alignment.topCenter,
          child: _creating
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(Space.xxl, Space.xs, Space.xxl, Space.md),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _name,
                          autofocus: true,
                          textInputAction: TextInputAction.done,
                          maxLength: 200,
                          decoration: const InputDecoration(hintText: 'Playlist name', counterText: ''),
                          onChanged: (_) => setState(() {}),
                          onSubmitted: (_) => _create(),
                        ),
                      ),
                      const SizedBox(width: Space.md),
                      MesicButton.primary(
                        label: 'Create',
                        size: ButtonSize.small,
                        loading: _busyCreate,
                        onPressed: _name.text.trim().isEmpty ? null : _create,
                      ),
                    ],
                  ),
                )
              : _Row(
                  leading: Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(gradient: Brand.signature, borderRadius: Radii.circular(Radii.artSmall)),
                    child: const Icon(Icons.add_rounded, color: Colors.white),
                  ),
                  title: 'New playlist',
                  onTap: () => setState(() => _creating = true),
                ),
        ),
        if (all.length > 8)
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.xxl, Space.sm, Space.xxl, Space.sm),
            child: TextField(
              controller: _filter,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                hintText: 'Find a playlist',
                prefixIcon: Icon(Icons.search_rounded, size: 20),
                isDense: true,
              ),
            ),
          ),
        if (playlists.isLoading && !playlists.hasValue)
          const Padding(
            padding: EdgeInsets.all(Space.xl),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2.4)),
          )
        else if (playlists.hasError && !playlists.hasValue)
          ErrorState(error: playlists.error!, compact: true, onRetry: () => ref.invalidate(sidebarPlaylistsProvider))
        else if (all.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.xxl, Space.sm, Space.xxl, Space.lg),
            child: Text(
              'No playlists yet. Make one and these songs go straight in.',
              style: t.bodySmall.copyWith(color: c.textSecondary),
            ),
          )
        else
          for (final p in shown)
            _Row(
              leading: PlaylistArtwork(playlist: p, size: 44, radius: Radii.artSmall, badge: false),
              title: p.name,
              subtitle: _confirm == p.id
                  ? 'Already in this playlist · tap again to add anyway'
                  : dotJoin([
                      plural(p.trackCount, 'song'),
                      if (p.ownerId != me) 'by ${p.owner}',
                      if (p.collaborative) 'Collaborative',
                    ]),
              highlight: _confirm == p.id,
              busy: _busy == p.id,
              onTap: () => _add(p),
            ),
      ],
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.leading,
    required this.title,
    this.subtitle,
    this.onTap,
    this.busy = false,
    this.highlight = false,
  });
  final Widget leading;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  final bool busy;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return Pressable(
      onTap: onTap,
      scale: 0.985,
      hoverColor: c.textPrimary.withValues(alpha: 0.06),
      semanticLabel: title,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.xxl, vertical: Space.sm),
        child: Row(
          children: [
            leading,
            const SizedBox(width: Space.lg),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong),
                  if (subtitle != null)
                    Text(
                      subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.caption.copyWith(color: highlight ? c.accentStrong : null),
                    ),
                ],
              ),
            ),
            if (busy)
              const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2.2))
            else if (highlight)
              Icon(Icons.add_circle_outline_rounded, color: c.accentStrong, size: 22),
          ],
        ),
      ),
    );
  }
}
