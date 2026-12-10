// History: every play, newest first, grouped by day with a per-day summary; listened time or
// "Skipped", device; endless paging (50 at a time) with an explicit "Show more"; Wrapped link.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/router/routes.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/util/format.dart';
import '../../core/widgets/widgets.dart';
import 'history/history_state.dart';
import 'widgets/track_selection.dart';

class HistoryScreen extends ConsumerStatefulWidget {
  const HistoryScreen({super.key});

  @override
  ConsumerState<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends ConsumerState<HistoryScreen> {
  final _selection = TrackSelection();

  @override
  void dispose() {
    _selection.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification n) {
    if (n.metrics.axis == Axis.vertical && n.metrics.extentAfter < 600) {
      final s = ref.read(historyProvider);
      if (!s.loading && !s.done && s.error == null && s.entries.isNotEmpty) {
        ref.read(historyProvider.notifier).more();
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final g = Space.gutter(context);
    final desktop = Breakpoints.isDesktop(context);
    final state = ref.watch(historyProvider);
    final pager = ref.read(historyProvider.notifier);
    final entries = state.entries;
    final days = groupByDay(entries);
    final tracks = [for (final e in entries) e.track];

    final header = Padding(
      padding: EdgeInsets.fromLTRB(g, MediaQuery.paddingOf(context).top + (desktop ? 64 : 56), g, Space.lg),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('RECENTLY PLAYED', style: t.overline.copyWith(color: c.accentStrong)),
                const SizedBox(height: Space.xs),
                Text('History', style: desktop ? t.headlineLarge : t.headline),
              ],
            ),
          ),
          MesicButton(
            label: 'Your Wrapped',
            icon: Icons.auto_graph_rounded,
            variant: ButtonVariant.tonal,
            size: ButtonSize.small,
            onPressed: () => context.goTo(AppRoutes.wrapped),
          ),
        ],
      ),
    );

    final slivers = <Widget>[];
    if (state.initialLoading) {
      slivers.add(const SliverToBoxAdapter(child: Shimmer(child: SkeletonTrackList(count: 10))));
    } else if (entries.isEmpty && state.error != null) {
      slivers.add(
        SliverFillRemaining(
          hasScrollBody: false,
          child: ErrorState(error: state.error!, onRetry: pager.refresh),
        ),
      );
    } else if (entries.isEmpty) {
      slivers.add(
        SliverFillRemaining(
          hasScrollBody: false,
          child: EmptyState(
            icon: Icons.history_rounded,
            title: 'Nothing played yet',
            message: 'Songs you play on any of your devices show up here.',
            action: MesicButton.tonal(
              label: 'Start listening',
              icon: Icons.play_arrow_rounded,
              onPressed: () => context.goTo(AppRoutes.home),
            ),
          ),
        ),
      );
    } else {
      for (final day in days) {
        slivers.add(SliverToBoxAdapter(child: _DayHeader(day: day, first: day == days.first)));
        slivers.add(
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: g - Space.sm),
            sliver: SliverList.builder(
              itemCount: day.entries.length,
              itemBuilder: (context, i) => _HistoryRow(
                entry: day.entries[i],
                index: day.start + i,
                selection: _selection,
              ),
            ),
          ),
        );
      }
      slivers.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(g, Space.xl, g, 0),
            child: Center(
              child: state.error != null
                  ? Column(
                      children: [
                        Text("Couldn't load older plays", style: t.bodySmall.copyWith(color: c.danger)),
                        const SizedBox(height: Space.sm),
                        MesicButton.tonal(label: 'Try again', icon: Icons.refresh_rounded, onPressed: pager.more),
                      ],
                    )
                  : state.done
                  ? Text(
                      'That’s everything · ${plural(entries.length, 'play')}',
                      style: t.caption.copyWith(color: c.textTertiary),
                    )
                  : MesicButton.tonal(
                      label: state.loading ? 'Loading…' : 'Show more',
                      onPressed: state.loading ? null : pager.more,
                    ),
            ),
          ),
        ),
      );
    }

    return SelectionScope(
      selection: _selection,
      length: entries.length,
      actions: () => standardBulkActions(context, ref, tracks),
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: ListenableBuilder(
          listenable: _selection,
          builder: (context, _) => MesicPage(
            title: 'History',
            header: header,
            revealAt: 90,
            onRefresh: desktop ? null : pager.refresh,
            slivers: slivers,
          ),
        ),
      ),
    );
  }
}

class _DayHeader extends StatelessWidget {
  const _DayHeader({required this.day, required this.first});
  final HistoryDay day;
  final bool first;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final g = Space.gutter(context);
    final minutes = (day.listenedMs / 60000).round();
    return Padding(
      padding: EdgeInsets.fromLTRB(g, first ? Space.sm : Space.x3, g, Space.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(child: Text(day.label, style: t.titleLarge)),
          Text(
            dotJoin([plural(day.plays, 'play'), if (minutes > 0) '$minutes min listened']),
            style: t.caption.copyWith(color: c.textSecondary),
          ),
        ],
      ),
    );
  }
}

class _HistoryRow extends ConsumerWidget {
  const _HistoryRow({required this.entry, required this.index, required this.selection});
  final HistoryEntry entry;
  final int index;
  final TrackSelection selection;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      ListenableBuilder(listenable: selection, builder: (context, _) => _build(context, ref));

  Widget _build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final desktop = Breakpoints.isDesktop(context);
    final played = localTime(entry.playedAt);
    final tr = entry.track;
    // The device name only fits beside the time on wide layouts.
    final device = desktop ? entry.deviceName?.trim() ?? '' : '';
    final trailing = Padding(
      padding: const EdgeInsets.only(left: Space.sm, right: Space.xs),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: desktop ? 220 : 120),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(clockTime(played), style: t.numeric),
            const SizedBox(height: 2),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (device.isNotEmpty) ...[
                  Icon(Icons.devices_rounded, size: 12, color: c.textTertiary),
                  const SizedBox(width: 3),
                  Flexible(
                    child: Text(
                      '$device · ',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.caption.copyWith(color: c.textTertiary),
                    ),
                  ),
                ],
                if (entry.skipped) ...[
                  Icon(Icons.skip_next_rounded, size: 14, color: c.textTertiary),
                  Text('Skipped', style: t.caption.copyWith(color: c.textTertiary)),
                ] else
                  Text(formatMs(entry.listenedMs), style: t.caption.copyWith(color: c.textSecondary)),
              ],
            ),
          ],
        ),
      ),
    );
    return SelectableRow(
      selected: selection.contains(index),
      child: Row(
        children: [
          if (selection.touchMode)
            Padding(
              padding: const EdgeInsets.only(left: Space.xs),
              child: Icon(
                selection.contains(index) ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                size: 22,
                color: selection.contains(index) ? c.accent : c.textTertiary,
              ),
            ),
          Expanded(
            child: Opacity(
              opacity: entry.skipped ? 0.72 : 1,
              child: TrackTile(
                track: tr,
                showAlbum: desktop,
                trailing: trailing,
                extraActions: [
                  MenuAction(
                    label: 'Select',
                    icon: Icons.check_circle_outline_rounded,
                    onSelected: () => selection.begin(index),
                  ),
                ],
                onTap: () {
                  if (selection.click(index, toggle: selectionToggleHeld, range: selectionRangeHeld)) return;
                  selection.clear();
                  ref.read(playerProvider.notifier).playTracks([tr]);
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

