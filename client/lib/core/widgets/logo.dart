import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import '../theme/tokens.dart';

/// The Mesic mark (three rounded bars) with optional wordmark.
class MesicLogo extends StatelessWidget {
  const MesicLogo({super.key, this.size = 32, this.wordmark = true, this.color});
  final double size;
  final bool wordmark;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final mark = SizedBox.square(
      dimension: size,
      child: CustomPaint(painter: _MarkPainter(color ?? Brand.pink)),
    );
    if (!wordmark) return mark;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        mark,
        SizedBox(width: size * 0.3),
        Text(
          'Mesic',
          style: context.text.titleLarge.copyWith(
            fontSize: size * 0.78,
            fontWeight: FontWeight.w900,
            letterSpacing: -0.04 * size,
          ),
        ),
      ],
    );
  }
}

class _MarkPainter extends CustomPainter {
  _MarkPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size s) {
    final w = s.width * 0.19;
    final p = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color.lerp(color, Colors.white, 0.25)!, color],
      ).createShader(Offset.zero & s);
    void bar(double cx, double top, double bottom) => canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(cx - w / 2, s.height * top, cx + w / 2, s.height * bottom),
        Radius.circular(w / 2),
      ),
      p,
    );
    bar(s.width * 0.24, 0.28, 0.72);
    bar(s.width * 0.5, 0.12, 0.88);
    bar(s.width * 0.76, 0.34, 0.66);
  }

  @override
  bool shouldRepaint(_MarkPainter old) => old.color != color;
}
