// The line being sung, filling as it is sung: the text dim underneath, the sung part painted
// over it at full strength with a soft leading edge that moves with the music, across wrapped
// rows too. Used by the lyrics view, the desktop lyrics overlay and the ambient display.
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'lyrics_timing.dart';

/// [text] dimmed to [dim], with the part sung by [position] (song ms, every frame) painted
/// in the ambient [DefaultTextStyle]. [leadMs] fills slightly early, which reads as on time.
/// [glow]: a soft halo of that colour behind the sung part. The text underneath is a plain
/// [Text] (same layout, readable by tests and screen readers).
class SweepText extends StatelessWidget {
  const SweepText({
    super.key,
    required this.text,
    required this.spans,
    required this.position,
    required this.dim,
    this.align = TextAlign.start,
    this.leadMs = 0,
    this.glow,
    this.maxLines,
    this.dimShadows = const [],
  });
  final String text;
  final List<SweepSpan> spans;
  final ValueListenable<double> position;
  final Color dim;
  final TextAlign align;
  final int leadMs;
  final Color? glow;
  final int? maxLines;

  /// Shadows under the dim text (the sung part keeps the ambient style's own).
  final List<Shadow> dimShadows;

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style;
    return Stack(
      children: [
        Text(
          text,
          textAlign: align,
          maxLines: maxLines,
          overflow: maxLines == null ? null : TextOverflow.ellipsis,
          style: style.copyWith(color: dim, shadows: dimShadows),
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              painter: _SweepPainter(
                text: text,
                spans: spans,
                position: position,
                style: style,
                align: align,
                direction: Directionality.of(context),
                scaler: MediaQuery.textScalerOf(context),
                leadMs: leadMs,
                glow: glow,
                maxLines: maxLines,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _SweepPainter extends CustomPainter {
  _SweepPainter({
    required this.text,
    required this.spans,
    required this.position,
    required this.style,
    required this.align,
    required this.direction,
    required this.scaler,
    required this.leadMs,
    required this.glow,
    required this.maxLines,
  }) : super(repaint: position);

  final String text;
  final List<SweepSpan> spans;
  final ValueListenable<double> position;
  final TextStyle style;
  final TextAlign align;
  final TextDirection direction;
  final TextScaler scaler;
  final int leadMs;
  final Color? glow;
  final int? maxLines;

  TextPainter? _tp;
  TextPainter? _glowTp;
  double _laidOutWidth = -1;

  TextPainter _painter(TextStyle s) => TextPainter(
    text: TextSpan(text: text, style: s),
    textAlign: align,
    textDirection: direction,
    textScaler: scaler,
    maxLines: maxLines,
    ellipsis: maxLines == null ? null : '…',
  );

  TextPainter _layout(double width) {
    final tp = _tp ??= _painter(style);
    if (glow != null) {
      _glowTp ??= _painter(style.copyWith(color: glow, shadows: const [], foreground: null));
    }
    if (_laidOutWidth != width) {
      tp.layout(maxWidth: width);
      _glowTp?.layout(maxWidth: width);
      _laidOutWidth = width;
    }
    return tp;
  }

  void _paintText(Canvas canvas, Size size, TextPainter tp) {
    final g = _glowTp;
    if (g != null) {
      // The glow: the same glyphs, blurred, under the sharp ones.
      final sigma = (style.fontSize ?? 26) * 0.32;
      canvas.saveLayer(
        (Offset.zero & size).inflate(sigma * 3),
        Paint()..imageFilter = ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
      );
      g.paint(canvas, Offset.zero);
      canvas.restore();
    }
    tp.paint(canvas, Offset.zero);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final at = sweepPosition(spans, position.value + leadMs, text.length);
    if (at <= 0) return;
    final tp = _layout(size.width);
    if (at >= text.length) {
      _paintText(canvas, size, tp);
      return;
    }
    final i = at.floor();
    final frac = at - i;
    final pad = (style.fontSize ?? 26) * 0.35;
    final feather = (style.fontSize ?? 26) * 0.9;
    final done = tp.getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: i));
    final cur = tp.getBoxesForSelection(TextSelection(baseOffset: i, extentOffset: i + 1));
    // Room for the glow, but only past the paragraph's outer edges: inside, a row's padding
    // would reach into the row next to it and light the tops of letters not sung yet.
    double top(TextBox b) => b.top <= 0.5 ? b.top - pad * (glow == null ? 1 : 3) : b.top;
    double bottom(TextBox b) => b.bottom >= tp.height - 0.5 ? b.bottom + pad * (glow == null ? 1 : 3) : b.bottom;
    final side = glow == null ? pad : pad * 3;
    final clip = Path();
    for (final b in done) {
      clip.addRect(Rect.fromLTRB(b.left - side, top(b), b.right, bottom(b)));
    }
    Rect? edge;
    if (cur.isNotEmpty) {
      final b = cur.first;
      final x = b.left + (b.right - b.left) * frac;
      edge = Rect.fromLTRB(x - feather, top(b), x + feather * 0.25, bottom(b));
      clip.addRect(Rect.fromLTRB(b.left - side, top(b), edge.right, bottom(b)));
    }
    canvas.save();
    canvas.clipPath(clip);
    if (edge == null) {
      _paintText(canvas, size, tp);
    } else {
      // The leading edge fades out over a short gradient instead of a hard wipe.
      final bounds = (Offset.zero & size).inflate(glow == null ? 0 : pad * 3);
      canvas.saveLayer(bounds, Paint());
      _paintText(canvas, size, tp);
      canvas.drawRect(
        edge,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..shader = const LinearGradient(
            colors: [Color(0xFF000000), Color(0x00000000)],
            stops: [0.0, 1.0],
          ).createShader(edge),
      );
      canvas.restore();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SweepPainter old) =>
      old.text != text ||
      old.style != style ||
      old.align != align ||
      old.glow != glow ||
      old.leadMs != leadMs ||
      old.maxLines != maxLines ||
      !identical(old.spans, spans);
}
