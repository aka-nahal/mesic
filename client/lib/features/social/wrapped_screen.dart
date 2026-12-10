// Wrapped: a story-style year (or month) in music. Pick a period, then swipe through animated
// cards (minutes, top artist, top songs, genres, discovery, summary); any card saves as an image.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/routes.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';
import 'wrapped/story_viewer.dart';
import 'wrapped/wrapped_state.dart';

class WrappedScreen extends ConsumerWidget {
  const WrappedScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final period = ref.watch(wrappedPeriodProvider);
    final data = ref.watch(wrappedProvider(period));
    final desktop = Breakpoints.isDesktop(context);
    final gutter = Space.gutter(context);

    // Always dark: the story cards are designed for it, like the full-screen player.
    return Theme(
      data: MesicTheme.dark(),
      child: Builder(
        builder: (context) {
          final c = context.colors;
          return ColoredBox(
            color: c.background,
            child: SafeArea(
              bottom: false,
              child: Column(
                children: [
                  Padding(
                    padding: EdgeInsets.fromLTRB(gutter, Space.md, gutter, Space.md),
                    child: _Header(period: period),
                  ),
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        desktop ? gutter : Space.sm,
                        0,
                        desktop ? gutter : Space.sm,
                        // Clear of the phone's bottom nav and mini player.
                        (desktop ? Space.xxl : Space.sm) + context.shellBottomInset,
                      ),
                      child: AnimatedSwitcher(
                        duration: Motion.medium,
                        child: switch (data) {
                          AsyncData(:final value) when wrappedIsEmpty(value) => EmptyState(
                            key: const ValueKey('empty'),
                            icon: Icons.auto_graph_rounded,
                            title: 'Nothing to wrap yet',
                            message: 'Play some music in ${period.label} and your Wrapped will build itself here.',
                            action: MesicButton(
                              label: 'Find something to play',
                              onPressed: () => context.goTo(AppRoutes.home),
                            ),
                          ),
                          AsyncData(:final value) => StoryViewer(key: ValueKey(period), w: value, period: period),
                          AsyncError(:final error) => ErrorState(
                            key: const ValueKey('error'),
                            error: error,
                            onRetry: () => ref.invalidate(wrappedProvider(period)),
                          ),
                          _ => const _Loading(key: ValueKey('loading')),
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _Header extends ConsumerWidget {
  const _Header({required this.period});
  final WrappedPeriod period;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.text;
    final now = DateTime.now().toUtc();
    final years = [for (var y = now.year; y > now.year - 5; y--) y];
    void set(WrappedPeriod p) => ref.read(wrappedPeriodProvider.notifier).set(p);

    void pickMonth() => showContextMenu(
      context,
      actions: [
        MenuAction(
          label: 'Whole year',
          icon: period.month == null ? Icons.check_rounded : Icons.calendar_today_rounded,
          onSelected: () => set(WrappedPeriod(period.year)),
        ),
        for (var m = 1; m <= (period.year == now.year ? now.month : 12); m++)
          MenuAction(
            label: monthNames[m - 1],
            icon: period.month == m ? Icons.check_rounded : Icons.calendar_view_month_rounded,
            onSelected: () => set(WrappedPeriod(period.year, m)),
          ),
      ],
    );

    final canPop = GoRouter.of(context).canPop();
    return Row(
      children: [
        if (canPop) ...[
          CircleIconButton(icon: Icons.arrow_back_rounded, tooltip: 'Back', onPressed: () => context.pop()),
          const SizedBox(width: Space.sm),
        ],
        Text('Wrapped', style: t.headline),
        const SizedBox(width: Space.lg),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final y in years) ...[
                  Pill(
                    label: '$y',
                    selected: period.year == y,
                    onTap: () => set(WrappedPeriod(y, period.year == y ? period.month : null)),
                  ),
                  const SizedBox(width: Space.sm),
                ],
                Pill(
                  label: period.month == null ? 'Whole year' : monthNames[period.month! - 1],
                  icon: Icons.expand_more_rounded,
                  selected: period.month != null,
                  onTap: pickMonth,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _Loading extends StatelessWidget {
  const _Loading({super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox.square(
            dimension: Space.x4,
            child: CircularProgressIndicator(strokeWidth: 3, color: c.accent),
          ),
          const SizedBox(height: Space.lg),
          Text('Wrapping up your music…', style: context.text.body.copyWith(color: c.textSecondary)),
        ],
      ),
    );
  }
}
