// Cover art: disk-cached, fades in, hero-capable, with a deterministic gradient placeholder
// (so a missing cover still looks designed).
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../auth/session.dart';
import '../models/models.dart';
import '../storage/cover_cache.dart';
import '../theme/app_theme.dart';
import '../theme/tokens.dart';

class Artwork extends ConsumerWidget {
  const Artwork({
    super.key,
    required this.coverId,
    this.size,
    this.radius = Radii.artCard,
    this.heroTag,
    this.seed,
    this.shadow = false,
    this.circle = false,
    this.icon = Icons.music_note_rounded,
  });

  final String? coverId;

  /// Logical edge length. Null: fill the parent (square via AspectRatio).
  final double? size;
  final double radius;

  /// Wrap in a Hero with this tag (album card → album page).
  final Object? heroTag;

  /// Seeds the placeholder gradient (use the title) so it's stable per item.
  final String? seed;
  final bool shadow;

  /// Artists are round.
  final bool circle;
  final IconData icon;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Widget art = LayoutBuilder(
      builder: (context, c) {
        final edge = size ?? (c.maxWidth.isFinite ? c.maxWidth : 300);
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final api = ref.watch(sessionProvider.select((s) => s.api));
        final id = coverId;
        final placeholder = ArtworkPlaceholder(seed: seed ?? id ?? '', icon: icon, iconSize: edge * 0.32);
        if (id == null) return placeholder;
        final bucket = coverBucket(edge, dpr);
        final local = localCoverPath(id);
        if (local == null && api == null) return placeholder;
        return Image(
          image: local != null
              // A song on this device: its cover file, decoded at the size shown.
              ? ResizeImage(FileImage(File(local)), width: bucket, policy: ResizeImagePolicy.fit)
              : CoverImage(api!.coverUrl(id, size: bucket), cacheKey: '${id}_$bucket'),
          fit: BoxFit.cover,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
          frameBuilder: (context, child, frame, sync) {
            if (sync) return child;
            return Stack(
              fit: StackFit.passthrough,
              children: [
                placeholder,
                AnimatedOpacity(
                  opacity: frame == null ? 0 : 1,
                  duration: Motion.medium,
                  curve: Curves.easeOut,
                  child: child,
                ),
              ],
            );
          },
          errorBuilder: (_, _, _) => placeholder,
        );
      },
    );
    final shape = circle ? const CircleBorder() : RoundedRectangleBorder(borderRadius: Radii.circular(radius));
    art = ClipPath(
      clipper: ShapeBorderClipper(shape: shape),
      child: art,
    );
    if (shadow) {
      art = DecoratedBox(
        decoration: ShapeDecoration(shape: shape, shadows: Elevation.art(Colors.black)),
        child: art,
      );
    }
    art = size != null ? SizedBox.square(dimension: size, child: art) : AspectRatio(aspectRatio: 1, child: art);
    if (heroTag != null) art = Hero(tag: heroTag!, child: art);
    return art;
  }
}

/// Gradient tile used while a cover loads or when there is none.
class ArtworkPlaceholder extends StatelessWidget {
  const ArtworkPlaceholder({super.key, required this.seed, this.icon = Icons.music_note_rounded, this.iconSize = 32});
  final String seed;
  final IconData icon;
  final double iconSize;

  static const _pairs = [
    [Color(0xFF3A1C32), Color(0xFF1B1530)],
    [Color(0xFF14303A), Color(0xFF101A2C)],
    [Color(0xFF3A2A16), Color(0xFF2A1420)],
    [Color(0xFF1E3322), Color(0xFF12221F)],
    [Color(0xFF2B1D45), Color(0xFF14142A)],
    [Color(0xFF402033), Color(0xFF221022)],
  ];

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final h = seed.codeUnits.fold<int>(7, (a, b) => (a * 31 + b) & 0x7fffffff);
    final pair = _pairs[h % _pairs.length];
    final colors = c.isDark
        ? pair
        : [Color.lerp(pair[0], Colors.white, 0.75)!, Color.lerp(pair[1], Colors.white, 0.82)!];
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: colors),
      ),
      child: Center(
        child: Icon(icon, size: iconSize.clamp(14, 96), color: c.textPrimary.withValues(alpha: 0.28)),
      ),
    );
  }
}

/// 2x2 cover mosaic (playlists, mixes); falls back to one cover or a placeholder.
class MosaicArtwork extends StatelessWidget {
  const MosaicArtwork({super.key, required this.coverIds, this.size, this.radius = Radii.artCard, this.seed});
  final List<String> coverIds;
  final double? size;
  final double radius;
  final String? seed;

  @override
  Widget build(BuildContext context) {
    final ids = coverIds.toSet().toList();
    if (ids.length < 4) {
      return Artwork(coverId: ids.firstOrNull, size: size, radius: radius, seed: seed, icon: Icons.queue_music_rounded);
    }
    Widget grid = Column(
      children: [
        for (final row in [ids.sublist(0, 2), ids.sublist(2, 4)])
          Expanded(
            child: Row(
              children: [for (final id in row) Expanded(child: Artwork(coverId: id, radius: 0))],
            ),
          ),
      ],
    );
    grid = ClipRRect(borderRadius: Radii.circular(radius), child: grid);
    return size != null ? SizedBox.square(dimension: size, child: grid) : AspectRatio(aspectRatio: 1, child: grid);
  }
}
