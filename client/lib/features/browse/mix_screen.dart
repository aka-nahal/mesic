// Mix page: Daily Mixes, Discover Weekly and song/artist/album radio. Palette-lit header
// with the branded mix cover, play/shuffle, the songs, and more mixes to try.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api/api_error.dart';
import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/router/routes.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/palette.dart';
import '../../core/theme/tokens.dart';
import '../../core/util/format.dart';
import '../../core/widgets/widgets.dart';
import '../social/group/lobby.dart' show showStartGroupSheet;
import 'browse_cards.dart';
import 'mix_source.dart';

class MixScreen extends ConsumerWidget {
  const MixScreen({super.key, required this.id});

  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final page = ref.watch(mixPageProvider(id));
    return switch (page) {
      AsyncValue(:final value?, hasValue: true) when value.mix.tracks.isNotEmpty => _MixView(page: value),
      AsyncValue(:final value?, hasValue: true) => _Unavailable(radio: value.kind == MixKind.radio),
      AsyncValue(:final error?) when ApiException.from(error) is NotFoundException => const _Unavailable(),
      AsyncValue(:final error?) => MesicPage(
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: ErrorState(error: error, onRetry: () => ref.invalidate(mixPageProvider(id))),
          ),
        ],
      ),
      _ => const MesicPage(slivers: [SliverToBoxAdapter(child: _MixSkeleton())]),
    };
  }
}

class _Unavailable extends StatelessWidget {
  const _Unavailable({this.radio = false});
  final bool radio;

  @override
  Widget build(BuildContext context) => MesicPage(
    slivers: [
      SliverFillRemaining(
        hasScrollBody: false,
        child: EmptyState(
          icon: radio ? Icons.sensors_off_rounded : Icons.auto_awesome_rounded,
          title: radio ? 'No radio for this yet' : "This mix isn't available.",
          message: radio
              ? 'There aren\'t enough similar songs in your library to start a station.'
              : 'Mixes are rebuilt from your listening. Play some music and check back soon.',
          action: MesicButton.tonal(
            label: 'Back to Home',
            icon: Icons.home_rounded,
            onPressed: () => context.goTo(AppRoutes.home),
          ),
        ),
      ),
    ],
  );
}

class _MixView extends ConsumerWidget {
  const _MixView({required this.page});
  final MixPage page;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mix = page.mix;
    final tracks = mix.tracks;
    final c = context.colors;
    final g = Space.gutter(context);
    final desktop = Breakpoints.isDesktop(context);
    final width = MediaQuery.sizeOf(context).width;
    final palette = ref.watch(artworkPaletteProvider(mix.coverIds.firstOrNull)).value;
    final barColor = palette == null ? null : Color.lerp(context.pageColor, palette.backdrop(c.brightness), 0.9);
    void play(int i) {
      ref.read(playingMixProvider.notifier).set(mix.id);
      ref.read(playerProvider.notifier).playTracks(tracks, start: i);
    }

    return MesicPage(
      title: mix.title,
      barColor: barColor,
      revealAt: desktop ? 300 : (width * 0.62).clamp(0, 280) + 240,
      onRefresh: page.kind == MixKind.radio || desktop ? null : () => ref.refresh(mixPageProvider(mix.id).future),
      header: _MixHero(page: page),
      slivers: [
        SliverToBoxAdapter(child: _Actions(page: page)),
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: g - Space.sm),
          sliver: SliverList.builder(
            itemCount: tracks.length,
            itemBuilder: (context, i) => TrackTile(
              track: tracks[i],
              showAlbum: desktop,
              extraActions: radioExtra(context, ref, tracks[i]),
              onTap: () => play(i),
            ),
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(g, Space.xxl, g, 0),
            child: Text(
              dotJoin([
                page.label,
                plural(tracks.length, 'song'),
                formatLongDuration(page.duration),
                if (page.kind != MixKind.radio) _updated(mix),
              ]),
              style: context.text.caption,
            ),
          ),
        ),
        SliverToBoxAdapter(child: _MoreMixes(current: mix.id)),
      ],
    );
  }
}

String? _updated(Mix mix) {
  final at = mix.generatedAt;
  if (at == null || at <= 0) return null;
  return 'Updated ${timeAgo(DateTime.fromMillisecondsSinceEpoch(at * 1000))}';
}

class _MixHero extends StatelessWidget {
  const _MixHero({required this.page});
  final MixPage page;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final mix = page.mix;
    final desktop = Breakpoints.isDesktop(context);
    final top = MediaQuery.paddingOf(context).top + (desktop ? 64 : 56);
    final g = Space.gutter(context);
    final width = MediaQuery.sizeOf(context).width;
    final meta = dotJoin([
      page.label,
      plural(mix.tracks.length, 'song'),
      formatLongDuration(page.duration),
      if (desktop && page.kind != MixKind.radio) _updated(mix),
    ]);
    final overline = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          page.kind == MixKind.radio ? Icons.sensors_rounded : Icons.auto_awesome_rounded,
          size: 14,
          color: c.textPrimary.withValues(alpha: 0.85),
        ),
        const SizedBox(width: Space.xs),
        Text(page.overline, style: t.overline.copyWith(color: c.textPrimary.withValues(alpha: 0.85))),
      ],
    );
    final description = mix.description.isEmpty
        ? null
        : Text(
            mix.description,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: desktop ? TextAlign.start : TextAlign.center,
            style: t.body.copyWith(color: c.textPrimary.withValues(alpha: 0.82)),
          );
    final metaRow = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        MesicLogo(size: 16, wordmark: false, color: c.textPrimary),
        const SizedBox(width: Space.sm),
        Flexible(
          child: Text(
            meta,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.bodySmall.copyWith(color: c.textPrimary.withValues(alpha: 0.75)),
          ),
        ),
      ],
    );

    final Widget content;
    if (desktop) {
      content = Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: Radii.circular(Radii.artHero),
              boxShadow: Elevation.art(Brand.pink),
            ),
            child: MixArtwork(mix: mix, size: 232, radius: Radii.artHero),
          ),
          const SizedBox(width: Space.x3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                overline,
                const SizedBox(height: Space.sm),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    mix.title,
                    maxLines: 1,
                    style: t.display.copyWith(color: c.textPrimary, fontSize: mix.title.length > 22 ? 48 : 64),
                  ),
                ),
                if (description != null) ...[const SizedBox(height: Space.sm), description],
                const SizedBox(height: Space.md),
                metaRow,
              ],
            ),
          ),
        ],
      );
    } else {
      final art = (width * 0.62).clamp(160.0, 280.0);
      content = Column(
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: Radii.circular(Radii.artCard),
              boxShadow: Elevation.art(Brand.pink),
            ),
            child: MixArtwork(mix: mix, size: art, radius: Radii.artCard),
          ),
          const SizedBox(height: Space.xxl),
          overline,
          const SizedBox(height: Space.sm),
          Text(
            mix.title,
            textAlign: TextAlign.center,
            style: t.headline.copyWith(color: c.textPrimary),
          ),
          if (description != null) ...[const SizedBox(height: Space.sm), description],
          const SizedBox(height: Space.sm),
          metaRow,
        ],
      );
    }
    return ArtworkBackdrop(
      coverId: mix.coverIds.firstOrNull,
      fadeToBackground: true,
      child: Padding(padding: EdgeInsets.fromLTRB(g, top + Space.md, g, desktop ? Space.x3 : Space.xl), child: content),
    );
  }
}

class _Actions extends ConsumerWidget {
  const _Actions({required this.page});
  final MixPage page;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final g = Space.gutter(context);
    final mix = page.mix;
    final tracks = mix.tracks;
    final player = ref.read(playerProvider.notifier);
    final current = ref.watch(currentTrackProvider);
    final playing = ref.watch(playerProvider.select((s) => s.playing));
    final fromHere = ref.watch(playingMixProvider) == mix.id;
    final isThis = fromHere && current != null && tracks.any((t) => t.id == current.id);
    void start({bool shuffle = false}) {
      ref.read(playingMixProvider.notifier).set(mix.id);
      player.playTracks(tracks, shuffle: shuffle);
    }

    List<MenuAction> menu() => [
      MenuAction(
        label: 'Play next',
        icon: Icons.playlist_play_rounded,
        onSelected: () {
          player.playNext(tracks);
          showToast(context, 'Playing next', icon: Icons.playlist_play_rounded);
        },
      ),
      MenuAction(
        label: 'Add to queue',
        icon: Icons.queue_music_rounded,
        onSelected: () {
          player.enqueue(tracks);
          showToast(context, 'Added to queue', icon: Icons.queue_music_rounded);
        },
      ),
      MenuAction(
        label: 'Add to playlist',
        icon: Icons.playlist_add_rounded,
        onSelected: () => showAddToPlaylist(context, tracks),
      ),
      MenuAction(
        label: 'Start a group session',
        icon: Icons.groups_rounded,
        onSelected: () => showStartGroupSheet(context, tracks: tracks, from: mix.title),
      ),
      if (page.kind == MixKind.radio)
        MenuAction(
          label: 'New station',
          icon: Icons.refresh_rounded,
          onSelected: () => ref.invalidate(mixPageProvider(mix.id)),
        ),
    ];
    return Padding(
      padding: EdgeInsets.fromLTRB(g, Space.sm, g, Space.lg),
      child: Row(
        children: [
          DownloadButton(
            DownloadKind.mix,
            mix.id,
            tracks: tracks,
            title: mix.title,
            subtitle: page.label,
            coverId: mix.coverIds.firstOrNull,
            size: 44,
            color: c.textSecondary,
          ),
          Builder(
            builder: (ctx) => CircleIconButton(
              icon: Icons.more_horiz_rounded,
              iconColor: c.textSecondary,
              tooltip: 'More',
              size: 44,
              onPressed: () {
                final box = ctx.findRenderObject() as RenderBox?;
                final pos = Breakpoints.isDesktop(context) && box != null
                    ? box.localToGlobal(box.size.bottomLeft(Offset.zero))
                    : null;
                showContextMenu(context, actions: menu(), position: pos);
              },
            ),
          ),
          if (page.kind == MixKind.radio)
            CircleIconButton(
              icon: Icons.refresh_rounded,
              iconColor: c.textSecondary,
              tooltip: 'New station',
              size: 44,
              onPressed: () => ref.invalidate(mixPageProvider(mix.id)),
            ),
          const Spacer(),
          CircleIconButton(
            icon: Icons.shuffle_rounded,
            tooltip: 'Shuffle',
            size: 44,
            iconColor: c.textSecondary,
            onPressed: () => start(shuffle: true),
          ),
          const SizedBox(width: Space.sm),
          PlayButton(
            playing: isThis && playing,
            size: 56,
            tooltip: isThis && playing ? 'Pause' : 'Play mix',
            onPressed: () => isThis ? player.toggle() : start(),
          ),
        ],
      ),
    );
  }
}

class _MoreMixes extends ConsumerWidget {
  const _MoreMixes({required this.current});
  final String current;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final others = (ref.watch(allMixesProvider).value ?? const <Mix>[]).where((m) => m.id != current).toList();
    if (others.isEmpty) return const SizedBox.shrink();
    final desktop = Breakpoints.isDesktop(context);
    return Padding(
      padding: const EdgeInsets.only(top: Space.lg),
      child: ItemShelf(
        title: 'More made for you',
        items: [for (final m in others) MixItem(m)],
        itemWidth: desktop ? 192 : 156,
      ),
    );
  }
}

class _MixSkeleton extends StatelessWidget {
  const _MixSkeleton();

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top + 64;
    final desktop = Breakpoints.isDesktop(context);
    return Shimmer(
      child: Padding(
        padding: EdgeInsets.only(top: top),
        child: Column(
          children: [
            if (desktop)
              Padding(
                padding: EdgeInsets.symmetric(horizontal: Space.gutter(context)),
                child: const Row(
                  children: [
                    SkeletonBox(width: 232, height: 232, radius: Radii.artHero),
                    SizedBox(width: Space.x3),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SkeletonBox(width: 110, height: 12),
                          SizedBox(height: Space.md),
                          SkeletonBox(width: 380, height: 52),
                          SizedBox(height: Space.md),
                          SkeletonBox(width: 300, height: 14),
                        ],
                      ),
                    ),
                  ],
                ),
              )
            else ...[
              const SkeletonBox(width: 240, height: 240, radius: Radii.artCard),
              const SizedBox(height: Space.xxl),
              const SkeletonBox(width: 200, height: 26),
              const SizedBox(height: Space.sm),
              const SkeletonBox(width: 160, height: 14),
            ],
            const SizedBox(height: Space.x3),
            const SkeletonTrackList(count: 8),
          ],
        ),
      ),
    );
  }
}
