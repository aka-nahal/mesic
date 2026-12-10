// The queue as slivers: Now playing, Next up (songs you queued) and Later (the rest of the
// album/playlist, then autoplay). Drag the handle to reorder, swipe a row away to remove it,
// tap to jump. Used by the queue screen and the now-playing panels.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/player/player_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';
import 'np_common.dart';
import 'quality_chip.dart';

/// All queue sections as one sliver. [compact] drops the big now-playing card (the
/// now-playing view already shows it) and tightens rows.
class QueueSliver extends ConsumerWidget {
  const QueueSliver({super.key, this.compact = false, this.horizontalPadding = Space.lg});
  final bool compact;
  final double horizontalPadding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(playerProvider);
    final sec = QueueSections.of(s.queue, s.index);
    final p = ref.read(playerProvider.notifier);
    final source = queueSource(s.queue);
    final pad = EdgeInsets.symmetric(horizontal: horizontalPadding);
    if (sec.current < 0) {
      return const SliverFillRemaining(
        hasScrollBody: false,
        child: EmptyState(
          title: 'Your queue is empty',
          message: 'Play an album, a playlist or a mix and it lines up here. Add songs with “Play next”.',
          icon: Icons.queue_music_rounded,
        ),
      );
    }
    return SliverMainAxisGroup(
      slivers: [
        if (!compact) ...[
          _Header(title: 'NOW PLAYING', padding: pad),
          SliverPadding(
            padding: pad,
            sliver: SliverToBoxAdapter(child: _NowPlayingCard(entry: s.queue[sec.current])),
          ),
        ],
        if (sec.nextUpCount > 0) ...[
          _Header(
            title: 'NEXT UP',
            subtitle: 'Songs you queued',
            padding: pad,
            action: MesicButton.ghost(label: 'Clear', size: ButtonSize.small, onPressed: p.clearQueued),
          ),
          _Section(start: sec.nextUpStart, count: sec.nextUpCount, compact: compact, padding: pad),
        ],
        if (sec.laterCount > 0) ...[
          _Header(
            title: sec.nextUpCount > 0 ? 'LATER' : 'NEXT UP',
            subtitle: source.name == 'Your queue' ? null : 'From ${source.name}',
            padding: pad,
            action: MesicButton.ghost(
              label: 'Clear',
              size: ButtonSize.small,
              onPressed: () {
                final keep = s.queue.sublist(sec.nextUpStart, sec.laterStart).map((e) => e.key).toSet();
                for (var i = sec.end - 1; i >= sec.laterStart; i--) {
                  if (!keep.contains(s.queue[i].key)) p.remove(i);
                }
              },
            ),
          ),
          _Section(start: sec.laterStart, count: sec.laterCount, compact: compact, padding: pad),
        ],
        if (!sec.hasUpcoming)
          SliverPadding(
            padding: pad.add(const EdgeInsets.only(top: Space.lg)),
            sliver: SliverToBoxAdapter(
              child: _Note(
                icon: Icons.playlist_add_rounded,
                text: p.autoplay
                    ? 'Nothing else is queued. Autoplay keeps going with similar songs when this one ends.'
                    : 'Nothing else is queued. Use “Play next” or “Add to queue” on any song.',
              ),
            ),
          )
        else if (p.autoplay)
          SliverPadding(
            padding: pad.add(const EdgeInsets.only(top: Space.lg)),
            sliver: const SliverToBoxAdapter(
              child: _Note(
                icon: Icons.all_inclusive_rounded,
                text: 'Autoplay is on: similar songs keep playing when the queue runs out.',
              ),
            ),
          ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.title, required this.padding, this.subtitle, this.action});
  final String title;
  final String? subtitle;
  final Widget? action;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    final c = context.colors;
    return SliverPadding(
      // The extra start inset lines the title up with the song titles' artwork edge.
      padding: padding.add(const EdgeInsets.only(left: Space.sm, top: Space.xl, bottom: Space.xs)),
      sliver: SliverToBoxAdapter(
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: t.overline.copyWith(color: c.accentStrong)),
                  if (subtitle != null) Text(subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                ],
              ),
            ),
            ?action,
          ],
        ),
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.all(Space.md),
      decoration: BoxDecoration(color: c.textPrimary.withValues(alpha: 0.05), borderRadius: Radii.circular(Radii.md)),
      child: Row(
        children: [
          Icon(icon, size: 20, color: c.textSecondary),
          const SizedBox(width: Space.md),
          Expanded(child: Text(text, style: context.text.bodySmall)),
        ],
      ),
    );
  }
}

class _NowPlayingCard extends ConsumerWidget {
  const _NowPlayingCard({required this.entry});
  final QueueEntry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final playing = ref.watch(playerProvider.select((s) => s.playing));
    final tr = entry.track;
    return Container(
      margin: const EdgeInsets.only(top: Space.xs),
      padding: const EdgeInsets.all(Space.md),
      decoration: BoxDecoration(
        borderRadius: Radii.circular(Radii.lg),
        color: c.accent.withValues(alpha: 0.1),
        border: Border.all(color: c.accent.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Artwork(coverId: tr.coverId, size: 64, radius: Radii.artCard, seed: tr.album, shadow: true),
          const SizedBox(width: Space.lg),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tr.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.title),
                const SizedBox(height: 2),
                Text('${tr.artist} · ${tr.album}', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall),
                const SizedBox(height: Space.sm),
                const LiveQualityChip(dense: true, detail: true),
              ],
            ),
          ),
          const SizedBox(width: Space.md),
          SizedBox(
            width: 20,
            height: 18,
            child: EqualizerBars(playing: playing, color: c.accentStrong),
          ),
          const SizedBox(width: Space.sm),
        ],
      ),
    );
  }
}

/// A contiguous run of queue slots (queue indices start..start+count) as a reorderable list.
class _Section extends ConsumerWidget {
  const _Section({required this.start, required this.count, required this.compact, required this.padding});
  final int start;
  final int count;
  final bool compact;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final queue = ref.watch(playerProvider.select((s) => s.queue));
    final p = ref.read(playerProvider.notifier);
    final c = context.colors;
    return SliverPadding(
      padding: padding,
      sliver: SliverReorderableList(
        itemCount: count,
        onReorderItem: (from, to) {
          if (from != to) p.move(start + from, start + to);
        },
        proxyDecorator: (child, i, anim) => AnimatedBuilder(
          animation: anim,
          builder: (context, child) => Material(
            color: c.surfaceHigh,
            elevation: 0,
            borderRadius: Radii.circular(Radii.md),
            shadowColor: Colors.transparent,
            child: DecoratedBox(
              decoration: BoxDecoration(borderRadius: Radii.circular(Radii.md), boxShadow: Elevation.floating),
              child: child,
            ),
          ),
          child: child,
        ),
        itemBuilder: (context, i) {
          final index = start + i;
          final e = queue[index];
          return _QueueRow(key: ValueKey(e.key), entry: e, index: index, listIndex: i, compact: compact);
        },
      ),
    );
  }
}

class _QueueRow extends ConsumerWidget {
  const _QueueRow({
    super.key,
    required this.entry,
    required this.index,
    required this.listIndex,
    required this.compact,
  });
  final QueueEntry entry;
  final int index;
  final int listIndex;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final p = ref.read(playerProvider.notifier);
    void remove() {
      final i = ref.read(playerProvider).queue.indexWhere((x) => x.key == entry.key);
      if (i < 0) return;
      p.remove(i);
      showToast(
        context,
        'Removed “${entry.track.title}”',
        icon: Icons.remove_circle_outline_rounded,
        actionLabel: 'Undo',
        onAction: () => p.insertAt(i, [entry.track], queued: entry.isQueued),
      );
    }

    return Dismissible(
      key: ValueKey('d${entry.key}'),
      direction: DismissDirection.horizontal,
      onDismissed: (_) => remove(),
      background: _SwipeBg(alignment: Alignment.centerLeft, color: c.danger),
      secondaryBackground: _SwipeBg(alignment: Alignment.centerRight, color: c.danger),
      child: TrackTile(
        track: entry.track,
        queueKey: entry.key,
        dense: compact,
        onTap: () {
          final i = ref.read(playerProvider).queue.indexWhere((x) => x.key == entry.key);
          if (i >= 0) p.jump(i);
        },
        extraActions: [
          if (!entry.isQueued || index != ref.read(playerProvider).index + 1)
            MenuAction(
              label: 'Move to play next',
              icon: Icons.vertical_align_top_rounded,
              onSelected: () {
                final i = ref.read(playerProvider).queue.indexWhere((x) => x.key == entry.key);
                if (i >= 0) p.moveToNext(i);
              },
            ),
          MenuAction(
            label: 'Remove from queue',
            icon: Icons.remove_circle_outline_rounded,
            destructive: true,
            onSelected: remove,
          ),
        ],
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (entry.origin == QueueOrigin.autoplay)
              Padding(
                padding: const EdgeInsets.only(right: Space.sm),
                child: Tooltip(
                  message: 'Added by autoplay',
                  child: Icon(Icons.all_inclusive_rounded, size: 16, color: c.textTertiary),
                ),
              ),
            ReorderableDragStartListener(
              index: listIndex,
              child: MouseRegion(
                cursor: SystemMouseCursors.grab,
                child: Padding(
                  padding: const EdgeInsets.all(Space.sm),
                  child: Icon(Icons.drag_indicator_rounded, color: c.textTertiary, semanticLabel: 'Reorder'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SwipeBg extends StatelessWidget {
  const _SwipeBg({required this.alignment, required this.color});
  final Alignment alignment;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    alignment: alignment,
    padding: const EdgeInsets.symmetric(horizontal: Space.xl),
    decoration: BoxDecoration(color: color.withValues(alpha: 0.18), borderRadius: Radii.circular(Radii.md)),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.remove_circle_outline_rounded, color: color),
        const SizedBox(width: Space.sm),
        Text('Remove', style: context.text.label.copyWith(color: color)),
      ],
    ),
  );
}
