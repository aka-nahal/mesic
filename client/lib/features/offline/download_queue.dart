// "Downloading" section: every unfinished download with live progress, why the queue waits
// (Wi-Fi only, offline, paused, locked), and pause / resume / retry / cancel per row.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/offline/offline_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/util/format.dart';
import '../../core/widgets/widgets.dart';
import 'offline_format.dart';

class DownloadQueueSection extends ConsumerStatefulWidget {
  const DownloadQueueSection({super.key, required this.snap, required this.items});
  final DownloadsSnapshot snap;
  final List<DownloadItem> items;

  @override
  ConsumerState<DownloadQueueSection> createState() => _DownloadQueueSectionState();
}

class _DownloadQueueSectionState extends ConsumerState<DownloadQueueSection> {
  static const _collapsedCount = 4;
  bool _showAll = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final g = Space.gutter(context);
    final snap = widget.snap;
    final items = widget.items;
    final actions = ref.read(downloadActionsProvider);
    final failed = items.where((i) => i.state == DownloadState.failed).map((i) => i.id).toList();
    final running = items.where((i) => i.state == DownloadState.downloading).length;
    final shown = _showAll ? items : items.take(_collapsedCount).toList();
    final waiting = snap.block != DownloadBlock.none ? snap.block.label : null;
    final remaining = items.where((i) => i.state != DownloadState.failed).length;

    return Padding(
      padding: EdgeInsets.fromLTRB(g, Space.sm, g, Space.lg),
      child: Container(
        decoration: BoxDecoration(
          color: c.surfaceRaised,
          borderRadius: Radii.circular(Radii.lg),
          border: Border.all(color: c.outline),
        ),
        padding: const EdgeInsets.fromLTRB(Space.lg, Space.lg, Space.sm, Space.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                if (running > 0)
                  const DownloadProgressRing(progress: null, size: 18)
                else
                  Icon(
                    waiting != null ? Icons.schedule_rounded : Icons.downloading_rounded,
                    size: 18,
                    color: c.textSecondary,
                  ),
                const SizedBox(width: Space.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        remaining > 0
                            ? 'DOWNLOADING · ${plural(remaining, 'song')} left'.toUpperCase()
                            : 'NEEDS ATTENTION',
                        style: t.overline.copyWith(color: c.textPrimary),
                      ),
                      if (waiting != null || failed.isNotEmpty)
                        Text(
                          dotJoin([waiting, if (failed.isNotEmpty) '${failed.length} failed']),
                          style: t.caption.copyWith(color: failed.isNotEmpty ? c.danger : c.textSecondary),
                        ),
                    ],
                  ),
                ),
                if (failed.isNotEmpty)
                  TextButton.icon(
                    onPressed: () => actions.retry(failed),
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Retry failed'),
                    style: TextButton.styleFrom(foregroundColor: c.accentStrong, textStyle: t.label),
                  ),
              ],
            ),
            const SizedBox(height: Space.sm),
            AnimatedSize(
              duration: Motion.medium,
              curve: Motion.emphasized,
              alignment: Alignment.topCenter,
              child: Column(
                children: [for (final i in shown) DownloadRow(key: ValueKey(i.id), item: i, block: snap.block)],
              ),
            ),
            if (items.length > _collapsedCount)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => setState(() => _showAll = !_showAll),
                  style: TextButton.styleFrom(foregroundColor: c.textSecondary, textStyle: t.label),
                  child: Text(_showAll ? 'Show less' : 'Show all ${items.length}'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One unfinished download: art, title, status line, progress, actions.
class DownloadRow extends ConsumerWidget {
  const DownloadRow({super.key, required this.item, this.block = DownloadBlock.none});
  final DownloadItem item;
  final DownloadBlock block;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final actions = ref.read(downloadActionsProvider);
    final i = item;
    final failed = i.state == DownloadState.failed;
    final paused = i.state == DownloadState.paused;
    final downloading = i.state == DownloadState.downloading;
    final status = downloadStatusLine(i, block: block);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.xs),
      child: Row(
        children: [
          Stack(
            alignment: Alignment.center,
            children: [
              Artwork(coverId: i.track.coverId, size: 44, radius: Radii.artSmall, seed: i.track.album),
              if (downloading || paused)
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: c.background.withValues(alpha: 0.6),
                    borderRadius: Radii.circular(Radii.artSmall),
                  ),
                  alignment: Alignment.center,
                  child: DownloadProgressRing(
                    progress: i.progress,
                    size: 26,
                    color: paused ? c.textSecondary : c.accent,
                    trackColor: c.textPrimary.withValues(alpha: 0.2),
                  ),
                ),
            ],
          ),
          const SizedBox(width: Space.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(i.track.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong),
                const SizedBox(height: 2),
                Text(
                  dotJoin([i.track.artist, status]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.bodySmall.copyWith(color: failed ? c.danger : c.textSecondary),
                ),
                if (downloading && i.progress != null) ...[
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: Radii.circular(Radii.pill),
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(end: i.progress!),
                      duration: Motion.medium,
                      builder: (_, v, _) => LinearProgressIndicator(
                        value: v,
                        minHeight: 3,
                        color: c.accent,
                        backgroundColor: c.textPrimary.withValues(alpha: 0.1),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: Space.sm),
          if (failed)
            CircleIconButton(
              icon: Icons.refresh_rounded,
              tooltip: 'Try again',
              size: 36,
              iconColor: c.accentStrong,
              onPressed: () => actions.retry([i.id]),
            )
          else if (paused)
            CircleIconButton(
              icon: Icons.play_arrow_rounded,
              tooltip: 'Resume',
              size: 36,
              onPressed: () => actions.resume([i.id]),
            )
          else
            CircleIconButton(
              icon: Icons.pause_rounded,
              tooltip: 'Pause',
              size: 36,
              iconColor: c.textSecondary,
              onPressed: () => actions.pause([i.id]),
            ),
          CircleIconButton(
            icon: Icons.close_rounded,
            tooltip: 'Cancel download',
            size: 36,
            iconColor: c.textTertiary,
            onPressed: () => actions.removeTracks([i.id]),
          ),
        ],
      ),
    );
  }
}
