// What Search shows before you type: recent searches, then the library's genres as tiles.
// A genre opens in place (albums, artists, play and shuffle).
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/auth/session.dart';
import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/router/routes.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/palette.dart';
import '../../core/theme/tokens.dart';
import '../../core/util/format.dart';
import '../../core/widgets/widgets.dart';
import '../collections/library/library_state.dart' show libraryAlbumsProvider;
import 'search_results.dart';
import 'search_state.dart';

/// Slivers for the idle screen. [onRecent] runs a recent search.
List<Widget> searchIdleSlivers(BuildContext context, WidgetRef ref, {required ValueChanged<String> onRecent}) {
  final s = ref.watch(searchProvider);
  if (s.genre != null) return genreSlivers(context, ref, s.genre!);
  final recents = ref.watch(recentSearchesProvider).value ?? const <String>[];
  final genres = ref.watch(genresProvider);
  final desktop = Breakpoints.isDesktop(context);
  final g = Space.gutter(context);
  final c = context.colors;
  final list = genres.value ?? const <Genre>[];
  final nothing = recents.isEmpty && genres.hasValue && list.isEmpty;
  return [
    if (recents.isNotEmpty)
      SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SectionHeader(
              title: 'Recent searches',
              padding: EdgeInsets.fromLTRB(g, Space.lg, g, Space.md),
              actionLabel: 'Clear',
              onAction: () async {
                try {
                  await ref.read(apiProvider).clearRecentSearches();
                } catch (_) {
                  if (context.mounted) showToast(context, "Couldn't clear recent searches", error: true);
                }
                ref.invalidate(recentSearchesProvider);
              },
            ),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: g),
              child: Wrap(
                spacing: Space.sm,
                runSpacing: Space.sm,
                children: [
                  for (final r in recents) Pill(label: r, icon: Icons.history_rounded, onTap: () => onRecent(r)),
                ],
              ),
            ),
          ],
        ),
      ),
    if (list.isNotEmpty) ...[
      SliverToBoxAdapter(
        child: SectionHeader(
          title: 'Browse by genre',
          subtitle: 'From your library',
          padding: EdgeInsets.fromLTRB(g, recents.isEmpty ? Space.lg : Space.x3, g, Space.md),
        ),
      ),
      SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: g),
        sliver: SliverLayoutBuilder(
          builder: (context, box) {
            final cols = (box.crossAxisExtent / (desktop ? 260 : 200)).ceil().clamp(2, 6);
            return SliverGrid.builder(
              itemCount: list.length,
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: cols,
                crossAxisSpacing: Space.md,
                mainAxisSpacing: Space.md,
                childAspectRatio: desktop ? 1.7 : 1.45,
              ),
              itemBuilder: (context, i) => GenreTile(genre: list[i]),
            );
          },
        ),
      ),
    ] else if (genres.isLoading)
      SliverToBoxAdapter(child: _GenreSkeleton(desktop: desktop))
    else if (genres.hasError)
      SliverToBoxAdapter(
        child: ErrorState(error: genres.error!, compact: true, onRetry: () => ref.invalidate(libraryAlbumsProvider)),
      ),
    if (nothing)
      const SliverFillRemaining(
        hasScrollBody: false,
        child: EmptyState(
          icon: Icons.manage_search_rounded,
          title: 'Search your library',
          message: 'Find songs, artists, albums and playlists, or a line you remember from the lyrics.',
        ),
      ),
    if (desktop && !nothing)
      SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.fromLTRB(g, Space.x3, g, 0),
          child: Wrap(
            spacing: Space.lg,
            runSpacing: Space.sm,
            children: [
              _KeyHint(keys: const ['/', 'Ctrl K'], label: 'search from anywhere', color: c.textTertiary),
              _KeyHint(keys: const ['↑', '↓'], label: 'move through results', color: c.textTertiary),
              _KeyHint(keys: const ['Enter'], label: 'play or open', color: c.textTertiary),
              _KeyHint(keys: const ['Esc'], label: 'clear', color: c.textTertiary),
            ],
          ),
        ),
      ),
  ];
}

class _KeyHint extends StatelessWidget {
  const _KeyHint({required this.keys, required this.label, required this.color});
  final List<String> keys;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final k in keys) ...[KeyCap(k), const SizedBox(width: Space.xs)],
      const SizedBox(width: Space.xxs),
      Text(label, style: context.text.caption.copyWith(color: color)),
    ],
  );
}

/// A small keyboard key ("Ctrl K").
class KeyCap extends StatelessWidget {
  const KeyCap(this.label, {super.key});
  final String label;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        borderRadius: Radii.circular(Radii.xs),
        border: Border.all(color: c.textPrimary.withValues(alpha: 0.2)),
        color: c.textPrimary.withValues(alpha: 0.05),
      ),
      child: Text(
        label,
        style: context.text.caption.copyWith(color: c.textSecondary, fontWeight: FontWeight.w700),
      ),
    );
  }
}

/// Two-tone colours for a genre: from its newest cover's palette, else brand hues by name.
(Color, Color) genreColors(BuildContext context, ArtworkPalette? palette, String name) {
  final b = context.colors.brightness;
  if (palette != null && !palette.fallback) return (palette.backdrop(b), palette.backdropDeep(b));
  const hues = [Brand.pink, Brand.violet, Brand.pinkDeep, Brand.peach, Brand.pinkHot];
  final h = name.codeUnits.fold<int>(3, (a, x) => (a * 31 + x) & 0x7fffffff);
  final base = context.pageColor;
  return (Color.lerp(base, hues[h % hues.length], 0.55)!, Color.lerp(base, hues[(h ~/ 7 + 1) % hues.length], 0.3)!);
}

class GenreTile extends ConsumerWidget {
  const GenreTile({super.key, required this.genre});
  final Genre genre;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final covers = genre.coverIds();
    final palette = ref.watch(artworkPaletteProvider(covers.firstOrNull)).value;
    final (a, b) = genreColors(context, palette, genre.name);
    return Pressable(
      onTap: () => ref.read(searchProvider.notifier).openGenre(genre.key),
      scale: 0.97,
      borderRadius: Radii.circular(Radii.md),
      semanticLabel: genre.name,
      builder: (context, hovered, child) => AnimatedContainer(
        duration: Motion.medium,
        curve: Motion.soft,
        decoration: BoxDecoration(
          borderRadius: Radii.circular(Radii.md),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: hovered ? [Color.lerp(a, c.textPrimary, 0.08)!, b] : [a, b],
          ),
          boxShadow: hovered ? Elevation.card(a) : const [],
        ),
        clipBehavior: Clip.antiAlias,
        child: child,
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          final art = box.maxHeight * 0.52;
          return Stack(
            children: [
              Positioned(
                left: Space.lg,
                top: Space.md,
                right: Space.lg,
                child: Text(
                  genre.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: t.titleLarge.copyWith(fontWeight: FontWeight.w900, letterSpacing: -0.5, color: c.textPrimary),
                ),
              ),
              Positioned(
                left: Space.lg,
                bottom: Space.md,
                child: Text(
                  plural(genre.albums.length, 'album'),
                  style: t.caption.copyWith(color: c.textPrimary.withValues(alpha: 0.75)),
                ),
              ),
              Positioned(
                right: -art * 0.12,
                bottom: -art * 0.12,
                child: CoverDeck(coverIds: covers, size: art, seed: genre.name),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Up to three covers fanned out like a hand of records.
class CoverDeck extends StatelessWidget {
  const CoverDeck({super.key, required this.coverIds, required this.size, this.seed});
  final List<String> coverIds;
  final double size;
  final String? seed;

  @override
  Widget build(BuildContext context) {
    final ids = coverIds.isEmpty ? <String?>[null] : coverIds.take(3).toList().reversed.toList();
    final step = size * 0.28;
    return SizedBox(
      width: size + step * (ids.length - 1),
      height: size,
      child: Stack(
        children: [
          for (var i = 0; i < ids.length; i++)
            Positioned(
              left: step * i,
              top: (ids.length - 1 - i) * size * 0.06,
              child: Opacity(
                opacity: i == ids.length - 1 ? 1 : 0.85,
                child: Artwork(
                  coverId: ids[i],
                  size: size * (1 - (ids.length - 1 - i) * 0.1),
                  radius: Radii.artSmall,
                  shadow: true,
                  seed: seed,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _GenreSkeleton extends StatelessWidget {
  const _GenreSkeleton({required this.desktop});
  final bool desktop;

  @override
  Widget build(BuildContext context) {
    final g = Space.gutter(context);
    return Shimmer(
      child: Padding(
        padding: EdgeInsets.fromLTRB(g, Space.lg, g, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SkeletonBox(width: 180, height: 22),
            const SizedBox(height: Space.md),
            LayoutBuilder(
              builder: (context, box) {
                final cols = (box.maxWidth / (desktop ? 260 : 200)).ceil().clamp(2, 6);
                final w = (box.maxWidth - Space.md * (cols - 1)) / cols;
                return Wrap(
                  spacing: Space.md,
                  runSpacing: Space.md,
                  children: [
                    for (var i = 0; i < cols * 2; i++)
                      SkeletonBox(width: w, height: w / (desktop ? 1.7 : 1.45), radius: Radii.md),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

// ---------- one genre ----------

/// The genre page shown in place of the grid.
List<Widget> genreSlivers(BuildContext context, WidgetRef ref, String key) {
  final genres = ref.watch(genresProvider).value ?? const <Genre>[];
  final genre = genres.where((x) => x.key == key).firstOrNull;
  if (genre == null) {
    return [
      SliverToBoxAdapter(
        child: EmptyState(
          compact: true,
          icon: Icons.category_rounded,
          title: 'Genre not found',
          action: MesicButton.tonal(
            label: 'All genres',
            onPressed: () => ref.read(searchProvider.notifier).openGenre(null),
          ),
        ),
      ),
    ];
  }
  final g = Space.gutter(context);
  final artists = genre.artists;
  return [
    SliverToBoxAdapter(child: _GenreHeader(genre: genre)),
    if (artists.length > 1)
      SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.fromLTRB(g, Space.xl, g, 0),
          child: Wrap(
            spacing: Space.sm,
            runSpacing: Space.sm,
            children: [
              for (final a in artists.take(16))
                Pill(label: a.name, icon: Icons.person_rounded, onTap: () => context.openArtist(a.id)),
            ],
          ),
        ),
      ),
    SliverToBoxAdapter(
      child: SectionHeader(title: 'Albums', padding: EdgeInsets.fromLTRB(g, Space.xxl, g, Space.sm)),
    ),
    ItemGrid(items: [for (final a in genre.albums) AlbumItem(a)]),
  ];
}

class _GenreHeader extends ConsumerStatefulWidget {
  const _GenreHeader({required this.genre});
  final Genre genre;

  @override
  ConsumerState<_GenreHeader> createState() => _GenreHeaderState();
}

class _GenreHeaderState extends ConsumerState<_GenreHeader> {
  bool _loading = false;

  /// All songs of the genre (album by album; capped so a huge genre still starts quickly).
  Future<void> _play({required bool shuffle}) async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final api = ref.read(apiProvider);
      final details = await Future.wait(widget.genre.albums.take(40).map((a) => api.album(a.id)));
      final tracks = [for (final d in details) ...d.tracks];
      if (!mounted) return;
      if (tracks.isEmpty) {
        showToast(context, 'Nothing to play here');
      } else {
        await ref.read(playerProvider.notifier).playTracks(tracks, shuffle: shuffle);
      }
    } catch (_) {
      if (mounted) showToast(context, "Couldn't start playback", error: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final g = Space.gutter(context);
    final desktop = Breakpoints.isDesktop(context);
    final genre = widget.genre;
    final covers = genre.coverIds();
    final palette = ref.watch(artworkPaletteProvider(covers.firstOrNull)).value;
    final (a, b) = genreColors(context, palette, genre.name);
    final deck = desktop ? 180.0 : 104.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(g, Space.sm, g, 0),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: Radii.circular(Radii.lg),
          gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [a, b]),
        ),
        clipBehavior: Clip.antiAlias,
        padding: EdgeInsets.all(desktop ? Space.x3 : Space.xl),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      CircleIconButton(
                        icon: Icons.arrow_back_rounded,
                        tooltip: 'All genres',
                        size: 36,
                        filled: true,
                        color: Colors.black.withValues(alpha: 0.25),
                        onPressed: () => ref.read(searchProvider.notifier).openGenre(null),
                      ),
                      const SizedBox(width: Space.md),
                      Text('GENRE', style: t.overline.copyWith(color: c.textPrimary.withValues(alpha: 0.8))),
                    ],
                  ),
                  SizedBox(height: desktop ? Space.xl : Space.md),
                  Text(
                    genre.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: (desktop ? t.display : t.headline).copyWith(
                      color: c.textPrimary,
                      fontSize: desktop ? 56 : null,
                      letterSpacing: desktop ? -2 : -0.8,
                    ),
                  ),
                  const SizedBox(height: Space.xs),
                  Text(
                    dotJoin([
                      plural(genre.albums.length, 'album'),
                      plural(genre.artists.length, 'artist'),
                      plural(genre.trackCount, 'song'),
                    ]),
                    style: t.bodySmall.copyWith(color: c.textPrimary.withValues(alpha: 0.8)),
                  ),
                  SizedBox(height: desktop ? Space.xl : Space.lg),
                  Row(
                    children: [
                      PlayButton(
                        playing: false,
                        buffering: _loading,
                        size: desktop ? 52 : 46,
                        tooltip: 'Play ${genre.name}',
                        onPressed: () => _play(shuffle: false),
                      ),
                      const SizedBox(width: Space.sm),
                      CircleIconButton(
                        icon: Icons.shuffle_rounded,
                        tooltip: 'Shuffle',
                        size: 44,
                        iconColor: c.textPrimary,
                        onPressed: () => _play(shuffle: true),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            CoverDeck(coverIds: covers, size: deck, seed: genre.name),
          ],
        ),
      ),
    );
  }
}
