// On this device: the songs already stored on the phone (or computer), with their tags,
// covers and lyrics, playable next to the server's music.
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/local/local_library.dart';
import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/util/format.dart';
import '../../core/widgets/widgets.dart';
import '../collections/liked/liked_state.dart' show TrackSort, filterTracks, sortTracks;
import '../collections/playlist_screen.dart' show CollectionSkeleton;
import '../collections/widgets/collection_common.dart';
import '../collections/widgets/list_toolbar.dart';
import '../collections/widgets/track_row.dart';
import '../collections/widgets/track_selection.dart';

/// Sorts offered here ("recently added" means nothing for files: album order instead).
const _sorts = [TrackSort.album, TrackSort.artist, TrackSort.title, TrackSort.duration];

class DeviceMusicScreen extends ConsumerStatefulWidget {
  const DeviceMusicScreen({super.key});

  @override
  ConsumerState<DeviceMusicScreen> createState() => _DeviceMusicScreenState();
}

class _DeviceMusicScreenState extends ConsumerState<DeviceMusicScreen> {
  final _selection = TrackSelection();
  final _filter = TextEditingController();
  var _sort = TrackSort.album;

  @override
  void dispose() {
    _selection.dispose();
    _filter.dispose();
    super.dispose();
  }

  Future<void> _addFolder() async {
    final path = await getDirectoryPath(confirmButtonText: 'Add folder');
    if (path == null) return;
    await ref.read(localLibraryProvider.notifier).addFolder(path);
  }

  List<MenuAction> _moreActions(LocalLibraryState s, List<Track> list) {
    final lib = ref.read(localLibraryProvider.notifier);
    final player = ref.read(playerProvider.notifier);
    final desktop = ref.read(deviceMusicPlatformProvider).usesFolders;
    return [
      MenuAction(
        label: 'Look for new music',
        icon: Icons.refresh_rounded,
        enabled: !s.scanning,
        onSelected: () => lib.rescan(),
      ),
      if (desktop) MenuAction(label: 'Add a folder…', icon: Icons.create_new_folder_rounded, onSelected: _addFolder),
      MenuAction(
        label: 'Play next',
        icon: Icons.playlist_play_rounded,
        enabled: list.isNotEmpty,
        onSelected: () => player.playNext(list),
      ),
      MenuAction(
        label: 'Add to queue',
        icon: Icons.queue_music_rounded,
        enabled: list.isNotEmpty,
        onSelected: () => player.enqueue(list),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(localLibraryProvider);
    final all = ref.watch(localTracksProvider);
    final c = context.colors;
    final t = context.text;
    final g = Space.gutter(context);
    final desktop = Breakpoints.isDesktop(context);
    final width = MediaQuery.sizeOf(context).width;
    final list = filterTracks(sortTracks(all, _sort), _filter.text);
    final player = ref.read(playerProvider.notifier);
    final playing = ref.watch(playerProvider.select((p) => p.playing));
    final isThis = ref.watch(playingFromProvider(PlayContext.device));
    final total = all.fold(0, (a, tr) => a + tr.durationMs);
    final albums = all.map((tr) => tr.albumId).toSet().length;
    final platform = ref.watch(deviceMusicPlatformProvider);

    final hero = CollectionHero(
      coverId: null,
      overline: 'YOUR FILES',
      title: 'On this device',
      art: (size) => GradientArt(size: size, icon: desktop ? Icons.computer_rounded : Icons.phone_android_rounded),
      meta: Text(
        all.isEmpty
            ? (desktop ? 'Music in your folders' : 'Music stored on your phone')
            : dotJoin([
                plural(all.length, 'song'),
                plural(albums, 'album'),
                if (total > 0) formatLongDuration(Duration(milliseconds: total)),
              ]),
        style: t.body.copyWith(color: c.textPrimary.withValues(alpha: 0.78)),
      ),
    );

    final List<Widget> body;
    if (!s.loaded) {
      body = [const SliverToBoxAdapter(child: CollectionSkeleton())];
    } else if (s.access == LocalAccess.unsupported) {
      body = [
        const SliverToBoxAdapter(
          child: EmptyState(
            icon: Icons.phonelink_off_rounded,
            title: 'Not available here',
            message: 'Playing music stored on the device works on Android, Windows, macOS and Linux.',
          ),
        ),
      ];
    } else if (s.access != LocalAccess.granted && platform.usesMediaStore) {
      final denied = s.access == LocalAccess.denied;
      body = [
        SliverToBoxAdapter(
          child: EmptyState(
            icon: Icons.library_music_rounded,
            title: 'Play the music on your phone',
            message: denied
                ? 'Mesic needs permission to see your music. If the button does nothing, allow '
                      '“Music and audio” for Mesic in the system settings.'
                : 'Songs you already have on this phone show up here with their covers, details and '
                      'lyrics, next to your server’s music.',
            action: MesicButton.primary(
              label: 'Allow access',
              icon: Icons.lock_open_rounded,
              onPressed: () => ref.read(localLibraryProvider.notifier).requestAccess(),
            ),
          ),
        ),
      ];
    } else if (all.isEmpty) {
      body = [
        SliverToBoxAdapter(
          child: s.scanning
              ? _ScanProgress(state: s)
              : EmptyState(
                  icon: Icons.music_off_rounded,
                  title: 'No music found',
                  message: platform.usesFolders
                      ? 'Add a folder with songs (MP3, FLAC, M4A, OGG, Opus, WAV) and they show up here.'
                      : 'Songs you copy or download to this phone show up here.',
                  action: platform.usesFolders
                      ? MesicButton.tonal(
                          label: 'Add a folder',
                          icon: Icons.create_new_folder_rounded,
                          onPressed: _addFolder,
                        )
                      : MesicButton.tonal(
                          label: 'Look again',
                          icon: Icons.refresh_rounded,
                          onPressed: () => ref.read(localLibraryProvider.notifier).rescan(),
                        ),
                ),
        ),
        if (platform.usesFolders) SliverToBoxAdapter(child: _Folders(state: s)),
      ];
    } else {
      final toolbar = Padding(
        padding: EdgeInsets.fromLTRB(g, 0, g, Space.md),
        child: Row(
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: FilterField(
                  controller: _filter,
                  hint: 'Find on this device',
                  width: desktop ? 320 : null,
                  onChanged: (_) => setState(_selection.clear),
                ),
              ),
            ),
            const SizedBox(width: Space.sm),
            SortButton<TrackSort>(
              value: _sort,
              options: _sorts,
              label: (s) => s.label,
              onChanged: (v) => setState(() {
                _selection.clear();
                _sort = v;
              }),
            ),
          ],
        ),
      );
      body = [
        if (s.scanning) SliverToBoxAdapter(child: _ScanProgress(state: s, compact: true)),
        SliverToBoxAdapter(child: toolbar),
        if (list.isEmpty)
          SliverToBoxAdapter(
            child: EmptyState(
              compact: true,
              icon: Icons.search_off_rounded,
              title: 'No matches',
              message: 'Nothing on this device matches "${_filter.text.trim()}".',
            ),
          )
        else
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: g - Space.sm),
            sliver: SliverList.builder(
              itemCount: list.length,
              itemBuilder: (context, i) => CollectionTrackRow(
                track: list[i],
                index: i,
                selection: _selection,
                showAlbum: desktop,
                showArtwork: true,
                onPlay: () => player.playTracks(list, start: i, from: PlayContext.device),
              ),
            ),
          ),
        if (platform.usesFolders) SliverToBoxAdapter(child: _Folders(state: s)),
      ];
    }

    return SelectionScope(
      selection: _selection,
      length: list.length,
      // Playlists live on the server: only what works for files.
      actions: () => standardBulkActions(context, ref, list).where((a) => a.label != 'Add to playlist').toList(),
      child: ListenableBuilder(
        listenable: _selection,
        builder: (context, _) => MesicPage(
          title: 'On this device',
          revealAt: desktop ? 300 : (width * 0.56).clamp(150, 260) + 200,
          header: hero,
          onRefresh: desktop || s.access != LocalAccess.granted
              ? null
              : () => ref.read(localLibraryProvider.notifier).rescan(),
          slivers: [
            if (s.access == LocalAccess.granted || platform.usesFolders)
              SliverToBoxAdapter(
                child: CollectionActionRow(
                  playing: isThis && playing,
                  onPlay: list.isEmpty
                      ? null
                      : () => isThis ? player.toggle() : player.playTracks(list, from: PlayContext.device),
                  onShuffle: list.isEmpty
                      ? null
                      : () => player.playTracks(list, shuffle: true, from: PlayContext.device),
                  leading: [MoreButton(actions: () => _moreActions(s, list))],
                ),
              ),
            if (s.error != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(g, 0, g, Space.md),
                  child: Text(s.error!, style: t.bodySmall.copyWith(color: c.danger)),
                ),
              ),
            ...body,
          ],
        ),
      ),
    );
  }
}

class _ScanProgress extends StatelessWidget {
  const _ScanProgress({required this.state, this.compact = false});
  final LocalLibraryState state;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final g = Space.gutter(context);
    final label = state.scanTotal > 0
        ? 'Reading song details… ${state.scanDone} of ${state.scanTotal}'
        : 'Looking for music…';
    return Padding(
      padding: EdgeInsets.fromLTRB(g, compact ? 0 : Space.x4, g, Space.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: t.bodySmall.copyWith(color: c.textSecondary)),
          const SizedBox(height: Space.sm),
          ClipRRect(
            borderRadius: Radii.circular(4),
            child: LinearProgressIndicator(
              value: state.progress,
              minHeight: 4,
              color: c.accent,
              backgroundColor: c.textPrimary.withValues(alpha: 0.08),
            ),
          ),
        ],
      ),
    );
  }
}

/// Desktop: the folders scanned, with add and remove.
class _Folders extends ConsumerWidget {
  const _Folders({required this.state});
  final LocalLibraryState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final g = Space.gutter(context);
    final lib = ref.read(localLibraryProvider.notifier);
    return Padding(
      padding: EdgeInsets.fromLTRB(g, Space.x4, g, Space.x4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('FOLDERS', style: t.overline.copyWith(color: c.textTertiary)),
          const SizedBox(height: Space.sm),
          for (final f in state.folders)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  Icon(Icons.folder_rounded, size: 18, color: c.textSecondary),
                  const SizedBox(width: Space.sm),
                  Expanded(
                    child: Text(
                      f,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.bodySmall.copyWith(color: Directory(f).existsSync() ? c.textPrimary : c.textTertiary),
                    ),
                  ),
                  CircleIconButton(
                    icon: Icons.close_rounded,
                    tooltip: 'Stop scanning this folder',
                    size: 32,
                    iconSize: 16,
                    onPressed: () => lib.removeFolder(f),
                  ),
                ],
              ),
            ),
          const SizedBox(height: Space.sm),
          MesicButton.ghost(
            label: 'Add a folder',
            icon: Icons.create_new_folder_rounded,
            onPressed: () async {
              final path = await getDirectoryPath(confirmButtonText: 'Add folder');
              if (path != null) await lib.addFolder(path);
            },
          ),
        ],
      ),
    );
  }
}
