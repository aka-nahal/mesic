// The Play Store feature graphic (1024x500): the Mesic mark and name on the signature
// gradient, with a fan of (invented) cover art on the right.
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:mesic/core/theme/app_theme.dart';
import 'package:mesic/core/theme/tokens.dart';
import 'package:mesic/core/widgets/logo.dart';

class FeatureGraphic extends StatelessWidget {
  const FeatureGraphic({super.key, required this.covers});

  /// Three cover images, back to front.
  final List<Uint8List> covers;

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: MesicTheme.dark(),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 1024,
          height: 500,
          child: Stack(
            children: [
              const Positioned.fill(
                child: DecoratedBox(decoration: BoxDecoration(gradient: Brand.signature)),
              ),
              // Soft light blooms for depth.
              const Positioned(left: -160, top: -220, child: _Glow(560, Color(0x55FFB199))),
              const Positioned(right: -120, bottom: -260, child: _Glow(620, Color(0x663A0CA3))),
              for (var i = 0; i < covers.length; i++)
                Positioned(
                  right: 70.0 + (covers.length - 1 - i) * 118,
                  top: 92.0 + (covers.length - 1 - i) * 16,
                  child: Transform.rotate(
                    angle: (i - 1) * 7 * math.pi / 180,
                    child: Container(
                      width: 250,
                      height: 250,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(22),
                        boxShadow: const [
                          BoxShadow(color: Color(0x40000000), blurRadius: 32, spreadRadius: -6, offset: Offset(0, 14)),
                        ],
                        image: DecorationImage(image: MemoryImage(covers[i]), fit: BoxFit.cover),
                      ),
                    ),
                  ),
                ),
              Positioned(
                left: 72,
                top: 0,
                bottom: 0,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const MesicLogo(size: 92, wordmark: false, color: Colors.white),
                        const SizedBox(width: 18),
                        Text(
                          'Mesic',
                          style: TextStyle(
                            fontFamily: kFontFamily,
                            fontSize: 96,
                            fontWeight: FontWeight.w900,
                            letterSpacing: -3.5,
                            height: 1,
                            color: Colors.white,
                            shadows: [Shadow(color: Colors.black.withValues(alpha: .18), blurRadius: 24)],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 22),
                    const Text(
                      'Your music. Your server.\nEverywhere you listen.',
                      style: TextStyle(
                        fontFamily: kFontFamily,
                        fontSize: 32,
                        fontWeight: FontWeight.w600,
                        height: 1.2,
                        letterSpacing: -.4,
                        color: Color(0xF2FFFFFF),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Glow extends StatelessWidget {
  const _Glow(this.size, this.color);
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      gradient: RadialGradient(colors: [color, color.withValues(alpha: 0)]),
    ),
  );
}
