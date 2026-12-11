// Downloaded albums, playlists and mixes as expandable groups (art, meta, size, play), and the
// songs downloaded on their own. Everything plays from this device, offline included.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/models.dart';
import '../../core/offline/offline_providers.dart';
import '../../core/player/player_providers.dart';
import '../../core/router/routes.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/util/format.dart';
import '../../core/widgets/widgets.dart';
import 'downloads_view.dart';
import 'offline_format.dart';

class CollectionGroup extends ConsumerWidget {
  const CollectionGroup({
    super.key,
    required this.collection,
    required this.snap,
    required this.expanded,
    required this.onToggle,
  });

  final DownloadCollection collection;
  final DownloadsSnapshot snap;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final desktop = Breakpoints.isDesktop(context);
    final col = collection;
    final progress = progressOf(snap, col.trackIds);
    final tracks = doneTracks(snap, col.trackIds);
    final byId = {for (final i in snap.items) i.id: i};
    final bytes = col.trackIds.fold<int>(0, (s, id) => s + ((byId[id]?.isDone ?? false) ? byId[id]!.bytes : 0));
    final duration = tracks.fold<int>(0, (s, tr) => s + tr.durationMs);
    final current = ref.watch(currentTrackProvider);
    final playing = ref.watch(playerProvider.select((s) => s.playing));
    final isThis = current != null && col.trackIds.contains(current.id) && tracks.any((x) => x.id == current.id);
    final offline = ref.watch(offlineModeProvider);
    final artSize = desktop ? 72.0 : 60.0;
    final incomplete = progress.done < col.trackIds.length;
    // Nothing queued or running for it, yet songs are missing (removed to save space, damaged,
    // failed): offer to fetch them again right on the row.
    final idle =
        progress.status != CollectionStatus.downloading &&
        progress.status != CollectionStatus.queued &&
        progress.status != CollectionStatus.paused;
    final canRedownload = incomplete && idle && !offline;
    Future<void> redownload() async {
      try {
        final n = await ref.read(downloadActionsProvider).download(col.kind, _id(col));
        if (context.mounted) showToast(context, 'Downloading ${plural(n, 'song')} again');
      } catch (e) {
        if (context.mounted) showToast(context, "Couldn't download \"${col.title}\" again", error: true);
      }
    }

    final meta = dotJoin([
      col.subtitle,
      incomplete ? '${progress.done} of ${plural(col.trackIds.length, 'song')}' : plural(tracks.length, 'song'),
      if (desktop && duration > 0) formatLongDuration(Duration(milliseconds: duration)),
      if (bytes > 0) formatBytes(bytes),
    ]);

    List<MenuAction> menu() => [
      MenuAction(label: 'Play', icon: Icons.play_arrow_rounded, onSelected: () => playDownloaded(context, ref, tracks)),
      MenuAction(
        label: 'Shuffle',
        icon: Icons.shuffle_rounded,
        onSelected: () => playDownloaded(context, ref, tracks, shuffle: true),
      ),
      MenuAction(
        label: 'Add to queue',
        icon: Icons.queue_music_rounded,
        onSelected: () => ref.read(playerProvider.notifier).enqueue(tracks),
      ),
      if (!offline)
        MenuAction(
          label: switch (col.kind) {
            DownloadKind.album => 'Go to album',
            DownloadKind.playlist => 'Go to playlist',
            _ => 'Open mix',
          },
          icon: Icons.open_in_new_rounded,
          onSelected: () => switch (col.kind) {
            DownloadKind.album => context.openAlbum(int.parse(col.id)),
            DownloadKind.playlist => context.openPlaylist(int.parse(col.id)),
            _ => context.openMix(col.id),
          },
        ),
      if (!offline && incomplete)
        MenuAction(label: 'Download again', icon: Icons.download_rounded, onSelected: redownload),
      MenuAction(
        label: 'Remove download',
        icon: Icons.delete_outline_rounded,
        destructive: true,
        onSelected: () async {
          await ref.read(downloadActionsProvider).remove(col.kind, col.id);
          if (context.mounted) showToast(context, 'Removed "${col.title}" from this device');
        },
      ),
    ];

    final art = col.kind == DownloadKind.album || col.coverIds.length < 4
        ? Artwork(coverId: col.coverId, size: artSize, radius: Radii.artCard, seed: col.title, shadow: true)
        : MosaicArtwork(coverIds: col.coverIds, size: artSize, radius: Radii.artCard, seed: col.title);

    final header = ContextMenuRegion(
      actions: menu,
      child: Pressable(
        onTap: onToggle,
        scale: 0.99,
        borderRadius: Radii.circular(Radii.md),
        builder: (context, hovered, child) => AnimatedContainer(
          duration: Motion.fast,
          padding: const EdgeInsets.all(Space.sm),
          decoration: BoxDecoration(
            color: expanded
                ? c.surfaceRaised
                : hovered
                ? c.textPrimary.withValues(alpha: 0.05)
                : Colors.transparent,
            borderRadius: Radii.circular(Radii.md),
          ),
          child: child,
        ),
        child: Row(
          children: [
            art,
            const SizedBox(width: Space.lg),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(col.kind.label.toUpperCase(), style: t.overline.copyWith(color: c.textTertiary)),
                      if (progress.status != CollectionStatus.done || incomplete) ...[
                        const SizedBox(width: Space.sm),
                        _StatusChip(progress: progress, incomplete: incomplete),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    col.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.title.copyWith(color: isThis ? c.accentStrong : c.textPrimary),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.bodySmall.copyWith(color: c.textSecondary),
                  ),
                ],
              ),
            ),
            const SizedBox(width: Space.sm),
            if (desktop)
              Builder(
                builder: (ctx) => CircleIconButton(
                  icon: Icons.more_horiz_rounded,
                  tooltip: 'More',
                  iconColor: c.textSecondary,
                  onPressed: () {
                    final box = ctx.findRenderObject() as RenderBox?;
                    showContextMenu(
                      context,
                      actions: menu(),
                      position: box?.localToGlobal(box.size.bottomLeft(Offset.zero)),
                    );
                  },
                ),
              ),
            if (canRedownload)
              CircleIconButton(
                icon: Icons.download_rounded,
                tooltip: 'Download again',
                iconColor: c.accentStrong,
                onPressed: redownload,
              ),
            if (tracks.isNotEmpty)
              PlayButton(
                playing: isThis && playing,
                size: desktop ? 44 : 40,
                onPressed: () =>
                    isThis ? ref.read(playerProvider.notifier).toggle() : playDownloaded(context, ref, tracks),
              ),
            const SizedBox(width: Space.xs),
            AnimatedRotation(
              turns: expanded ? 0.5 : 0,
              duration: Motion.medium,
              curve: Motion.emphasized,
              child: Icon(Icons.expand_more_rounded, color: c.textTertiary),
            ),
          ],
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: Space.xs),
      child: Column(
        children: [
          header,
          AnimatedSize(
            duration: Motion.medium,
            curve: Motion.emphasized,
            alignment: Alignment.topCenter,
            child: expanded
                ? _GroupTracks(collection: col, snap: snap, playable: tracks)
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }

  static Object _id(DownloadCollection c) => c.kind == DownloadKind.mix ? c.id : int.parse(c.id);
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.progress, this.incomplete = false});
  final CollectionProgress progress;
  final bool incomplete;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (label, color) = switch (progress.status) {
      CollectionStatus.downloading => ('${(progress.fraction * 100).round()}%', c.accent),
      CollectionStatus.queued => ('QUEUED', c.textSecondary),
      CollectionStatus.paused => ('PAUSED', c.textSecondary),
      CollectionStatus.failed => ('INCOMPLETE', c.danger),
      _ when incomplete => ('INCOMPLETE', c.warning),
      _ => ('', c.textSecondary),
    };
    if (label.isEmpty) return const SizedBox.shrink();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (progress.status == CollectionStatus.downloading) ...[
          DownloadProgressRing(progress: progress.fraction, size: 12, stroke: 1.8),
          const SizedBox(width: 4),
        ],
        Text(label, style: context.text.overline.copyWith(color: color)),
      ],
    );
  }
}

/// The tracks of an expanded group, in collection order; unfinished ones show their state.
class _GroupTracks extends ConsumerWidget {
  const _GroupTracks({required this.collection, required this.snap, required this.playable});
  final DownloadCollection collection;
  final DownloadsSnapshot snap;
  final List<Track> playable;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final byId = {for (final i in snap.items) i.id: i};
    final album = collection.kind == DownloadKind.album;
    var n = 0;
    return Padding(
      padding: const EdgeInsets.only(top: Space.xs, bottom: Space.md),
      child: Column(
        children: [
          for (final id in collection.trackIds)
            if (byId[id] case final item?)
              Builder(
                builder: (context) {
                  n++;
                  if (!item.isDone) {
                    return Opacity(
                      opacity: 0.55,
                      child: TrackTile(
                        track: item.track,
                        number: album ? (item.track.trackNo ?? n) : null,
                        showArtwork: !album,
                        dense: true,
                        trailing: Padding(
                          padding: const EdgeInsets.only(right: Space.md),
                          child: DownloadedBadge(item.id, size: 18),
                        ),
                      ),
                    );
                  }
                  final idx = playable.indexWhere((t) => t.id == id);
                  return TrackTile(
                    track: item.track,
                    number: album ? (item.track.trackNo ?? n) : null,
                    showArtwork: !album,
                    dense: true,
                    onTap: () => playDownloaded(context, ref, playable, start: idx < 0 ? 0 : idx),
                  );
                },
              ),
          if (collection.trackIds.any((id) => byId[id] == null))
            Padding(
              padding: const EdgeInsets.all(Space.md),
              child: Text(
                'Some songs were removed from this device',
                style: context.text.caption.copyWith(color: c.textTertiary),
              ),
            ),
        ],
      ),
    );
  }
}

/// Songs downloaded on their own (a song's menu, Liked Songs auto-download, or kept because
/// they were played lately).
class SinglesSection extends ConsumerWidget {
  const SinglesSection({super.key, required this.items, required this.snap});
  final List<DownloadItem> items;
  final DownloadsSnapshot snap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final g = Space.gutter(context);
    final tracks = [for (final i in items) i.track];
    final liked = items.where((i) => i.source == DownloadSource.liked).length;
    final recent = items.where((i) => i.source == DownloadSource.recent).length;
    return Padding(
      padding: const EdgeInsets.only(top: Space.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: g),
            child: SectionHeader(
              title: 'Songs',
              subtitle: dotJoin([
                plural(items.length, 'song'),
                if (liked > 0) '$liked from Liked Songs',
                if (recent > 0) '$recent recently played',
                formatBytes(items.fold<int>(0, (s, i) => s + i.bytes)),
              ]),
            ),
          ),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: g - Space.sm),
            child: Column(
              children: [
                for (var i = 0; i < items.length; i++)
                  TrackTile(
                    track: items[i].track,
                    showAlbum: true,
                    onTap: () => playDownloaded(context, ref, tracks, start: i),
                    extraActions: [
                      if (items[i].source == DownloadSource.liked)
                        MenuAction(
                          label: 'Downloaded from Liked Songs',
                          icon: Icons.favorite_rounded,
                          enabled: false,
                          onSelected: () {},
                        ),
                      if (items[i].source == DownloadSource.recent)
                        MenuAction(
                          label: 'Kept because you played it lately',
                          icon: Icons.history_rounded,
                          enabled: false,
                          onSelected: () {},
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
