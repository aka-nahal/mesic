// Loading skeletons with a single travelling shimmer.
import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import '../theme/tokens.dart';

/// Paints a moving highlight over all [SkeletonBox]es below it.
class Shimmer extends StatefulWidget {
  const Shimmer({super.key, required this.child});
  final Widget child;

  @override
  State<Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<Shimmer> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, child) => ShaderMask(
        blendMode: BlendMode.srcATop,
        shaderCallback: (rect) {
          final dx = (_c.value * 2 - 0.5) * rect.width;
          return LinearGradient(
            colors: [c.shimmerBase, c.shimmerHighlight, c.shimmerBase],
            stops: const [0.35, 0.5, 0.65],
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            transform: _Slide(dx),
          ).createShader(rect);
        },
        child: child,
      ),
    );
  }
}

class _Slide extends GradientTransform {
  const _Slide(this.dx);
  final double dx;
  @override
  Matrix4 transform(Rect bounds, {TextDirection? textDirection}) => Matrix4.translationValues(dx, 0, 0);
}

class SkeletonBox extends StatelessWidget {
  const SkeletonBox({super.key, this.width, this.height = 14, this.radius = Radii.xs, this.circle = false});
  final double? width;
  final double height;
  final double radius;
  final bool circle;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(
      color: context.colors.shimmerBase,
      shape: circle ? BoxShape.circle : BoxShape.rectangle,
      borderRadius: circle ? null : Radii.circular(radius),
    ),
  );
}

/// A shelf of card skeletons (home, artist pages).
class SkeletonShelf extends StatelessWidget {
  const SkeletonShelf({super.key, this.cardWidth = 160, this.count = 6, this.circle = false});
  final double cardWidth;
  final int count;
  final bool circle;

  @override
  Widget build(BuildContext context) {
    final g = Space.gutter(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(g, Space.xxl, g, Space.md),
          child: const SkeletonBox(width: 180, height: 22),
        ),
        SizedBox(
          height: cardWidth + 52,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.symmetric(horizontal: g),
            itemCount: count,
            separatorBuilder: (_, _) => const SizedBox(width: Space.lg),
            itemBuilder: (_, _) => SizedBox(
              width: cardWidth,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SkeletonBox(width: cardWidth, height: cardWidth, radius: Radii.artCard, circle: circle),
                  const SizedBox(height: 10),
                  SkeletonBox(width: cardWidth * 0.8, height: 13),
                  const SizedBox(height: 6),
                  SkeletonBox(width: cardWidth * 0.5, height: 11),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Rows of track skeletons.
class SkeletonTrackList extends StatelessWidget {
  const SkeletonTrackList({super.key, this.count = 8, this.artwork = true});
  final int count;
  final bool artwork;

  @override
  Widget build(BuildContext context) {
    final g = Space.gutter(context);
    return Column(
      children: [
        for (var i = 0; i < count; i++)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: g, vertical: 8),
            child: Row(
              children: [
                if (artwork)
                  const SkeletonBox(width: 48, height: 48, radius: Radii.artSmall)
                else
                  const SkeletonBox(width: 20, height: 14),
                const SizedBox(width: Space.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SkeletonBox(width: 120.0 + (i * 37 % 90), height: 14),
                      const SizedBox(height: 7),
                      SkeletonBox(width: 70.0 + (i * 23 % 60), height: 11),
                    ],
                  ),
                ),
                const SkeletonBox(width: 32, height: 11),
              ],
            ),
          ),
      ],
    );
  }
}
