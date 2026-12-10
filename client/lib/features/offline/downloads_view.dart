// The Downloads screen: storage and licence at the top, what's downloading, then everything on
// this device grouped by album / playlist / mix, with single songs last. Works fully offline
// (everything comes from the local database and the cover cache).
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/models.dart';
import '../../core/offline/offline_providers.dart';
import '../../core/player/player_providers.dart';
import '../../core/router/routes.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';
import 'download_groups.dart';
import 'download_queue.dart';
import 'download_settings_sheet.dart';
import 'downloads_hero.dart';

enum DownloadsFilter {
  all('All'),
  albums('Albums'),
  playlists('Playlists'),
  mixes('Mixes'),
  songs('Songs');

  const DownloadsFilter(this.label);
  final String label;
}

/// The finished tracks of [ids] in that order.
List<Track> doneTracks(DownloadsSnapshot snap, Iterable<Id> ids) {
  final byId = {
    for (final i in snap.items)
      if (i.isDone) i.id: i.track,
  };
  return [for (final id in ids) ?byId[id]];
}

/// Plays [tracks] (downloaded copies play from this device).
void playDownloaded(BuildContext context, WidgetRef ref, List<Track> tracks, {int start = 0, bool shuffle = false}) {
  if (tracks.isEmpty) {
    showToast(context, 'Nothing here has finished downloading yet', icon: Icons.downloading_rounded);
    return;
  }
  ref.read(playerProvider.notifier).playTracks(tracks, start: shuffle ? null : start, shuffle: shuffle);
}

class DownloadsView extends ConsumerStatefulWidget {
  const DownloadsView({super.key});

  @override
  ConsumerState<DownloadsView> createState() => _DownloadsViewState();
}

class _DownloadsViewState extends ConsumerState<DownloadsView> {
  DownloadsFilter _filter = DownloadsFilter.all;
  final Set<String> _expanded = {};

  @override
  Widget build(BuildContext context) {
    final snap = ref.watch(downloadsProvider);
    final available = ref.watch(downloadManagerProvider) != null;
    final g = Space.gutter(context);
    final c = context.colors;

    if (!available) {
      return const MesicPage(
        title: 'Downloads',
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyState(
              icon: Icons.download_for_offline_outlined,
              title: "Downloads aren't available here",
              message: 'Download music in the Mesic app for Android, Windows, macOS or Linux.',
            ),
          ),
        ],
      );
    }

    final inCollections = {for (final col in snap.collections) ...col.trackIds};
    final singles = [
      for (final i in snap.items)
        if (!inCollections.contains(i.id) && i.isDone) i,
    ];
    final active = snap.inProgress.toList();
    final allDone = snap.done.map((i) => i.track).toList();
    final empty = snap.ready && snap.items.isEmpty && snap.collections.isEmpty;

    List<DownloadCollection> shown(DownloadKind? k) => [
      for (final col in snap.collections)
        if (k == null || col.kind == k) col,
    ];
    final groups = switch (_filter) {
      DownloadsFilter.all => shown(null),
      DownloadsFilter.albums => shown(DownloadKind.album),
      DownloadsFilter.playlists => shown(DownloadKind.playlist),
      DownloadsFilter.mixes => shown(DownloadKind.mix),
      DownloadsFilter.songs => <DownloadCollection>[],
    };
    final showSingles = _filter == DownloadsFilter.all || _filter == DownloadsFilter.songs;
    final counts = {
      DownloadsFilter.all: snap.collections.length + singles.length,
      DownloadsFilter.albums: shown(DownloadKind.album).length,
      DownloadsFilter.playlists: shown(DownloadKind.playlist).length,
      DownloadsFilter.mixes: shown(DownloadKind.mix).length,
      DownloadsFilter.songs: singles.length,
    };

    return MesicPage(
      title: 'Downloads',
      revealAt: 180,
      header: DownloadsHero(snap: snap),
      actions: [
        CircleIconButton(
          icon: Icons.tune_rounded,
          tooltip: 'Download settings',
          onPressed: () => showDownloadSettings(context),
        ),
      ],
      slivers: [
        if (!snap.ready)
          const SliverToBoxAdapter(child: SkeletonTrackList(count: 6))
        else if (empty) ...[
          SliverToBoxAdapter(
            child: _Toolbar(snap: snap, tracks: allDone),
          ),
          SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyState(
              icon: Icons.download_for_offline_rounded,
              title: 'Nothing downloaded yet',
              message:
                  'Tap the download button on any album, playlist or mix, or "Download" in a song\'s menu. '
                  'Downloads play without a connection and stay encrypted on this device.',
              action: MesicButton(
                label: 'Browse your library',
                icon: Icons.library_music_rounded,
                variant: ButtonVariant.tonal,
                onPressed: () => context.goTo(AppRoutes.library),
              ),
            ),
          ),
        ] else ...[
          SliverToBoxAdapter(
            child: _Toolbar(snap: snap, tracks: allDone),
          ),
          if (active.isNotEmpty)
            SliverToBoxAdapter(
              child: DownloadQueueSection(snap: snap, items: active),
            ),
          if (snap.items.isNotEmpty || snap.collections.isNotEmpty)
            SliverToBoxAdapter(
              child: SizedBox(
                height: 52,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: EdgeInsets.symmetric(horizontal: g, vertical: Space.sm),
                  children: [
                    for (final f in DownloadsFilter.values)
                      if (f == DownloadsFilter.all || counts[f]! > 0)
                        Padding(
                          padding: const EdgeInsets.only(right: Space.sm),
                          child: Pill(
                            label: '${f.label}  ${counts[f]}',
                            selected: _filter == f,
                            onTap: () => setState(() => _filter = f),
                          ),
                        ),
                  ],
                ),
              ),
            ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(g - Space.sm, Space.sm, g - Space.sm, 0),
            sliver: SliverList.builder(
              itemCount: groups.length,
              itemBuilder: (context, i) {
                final col = groups[i];
                return CollectionGroup(
                  key: ValueKey(col.key),
                  collection: col,
                  snap: snap,
                  expanded: _expanded.contains(col.key),
                  onToggle: () =>
                      setState(() => _expanded.contains(col.key) ? _expanded.remove(col.key) : _expanded.add(col.key)),
                );
              },
            ),
          ),
          if (showSingles && singles.isNotEmpty)
            SliverToBoxAdapter(
              child: SinglesSection(items: singles, snap: snap),
            ),
          if (groups.isEmpty && (!showSingles || singles.isEmpty))
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: Space.x4),
                child: EmptyState(
                  compact: true,
                  icon: Icons.filter_list_rounded,
                  title: 'No ${_filter.label.toLowerCase()} downloaded',
                  message: active.isEmpty ? null : 'Some are still downloading.',
                ),
              ),
            ),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(g, Space.x3, g, Space.lg),
              child: Row(
                children: [
                  Icon(Icons.lock_outline_rounded, size: 14, color: c.textTertiary),
                  const SizedBox(width: Space.sm),
                  Expanded(
                    child: Text(
                      'Encrypted with this device\'s key (AES-256). Downloads play only in Mesic on this device.',
                      style: context.text.caption,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Play all / shuffle / pause-resume everything.
class _Toolbar extends ConsumerWidget {
  const _Toolbar({required this.snap, required this.tracks});
  final DownloadsSnapshot snap;
  final List<Track> tracks;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final g = Space.gutter(context);
    final actions = ref.read(downloadActionsProvider);
    final paused = snap.settings.paused;
    final hasQueue = snap.inProgress.any((i) => i.state != DownloadState.failed);
    return Padding(
      padding: EdgeInsets.fromLTRB(g, Space.sm, g, Space.md),
      child: Row(
        children: [
          if (hasQueue || paused)
            MesicButton(
              label: paused ? 'Resume downloads' : 'Pause downloads',
              icon: paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
              variant: ButtonVariant.tonal,
              size: ButtonSize.small,
              onPressed: () => actions.setPaused(!paused),
            ),
          const Spacer(),
          // Nothing to play yet (empty, or everything still downloading): no dead buttons.
          if (tracks.isNotEmpty) ...[
            CircleIconButton(
              icon: Icons.shuffle_rounded,
              tooltip: 'Shuffle downloads',
              size: 44,
              iconColor: c.textSecondary,
              onPressed: () => playDownloaded(context, ref, tracks, shuffle: true),
            ),
            const SizedBox(width: Space.sm),
            PlayButton(
              playing: false,
              size: 56,
              tooltip: 'Play all downloads',
              onPressed: () => playDownloaded(context, ref, tracks),
            ),
          ] else
            const SizedBox(height: 56),
        ],
      ),
    );
  }
}
