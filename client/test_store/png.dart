// Image helpers for the store screenshot generator: an opaque RGB PNG encoder (Google Play
// rejects alpha) and invented cover art painted with dart:ui.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

/// Encodes [rgba] (straight alpha, [width] x [height]) as an 8-bit RGB PNG, compositing every
/// pixel over [background] so the file has no alpha channel at all.
Uint8List encodeOpaquePng(Uint8List rgba, int width, int height, {int background = 0xFF000000}) {
  final br = (background >> 16) & 0xFF, bg = (background >> 8) & 0xFF, bb = background & 0xFF;
  final stride = width * 3 + 1;
  final raw = Uint8List(stride * height);
  for (var y = 0; y < height; y++) {
    raw[y * stride] = 0; // filter: none
    for (var x = 0; x < width; x++) {
      final s = (y * width + x) * 4;
      final a = rgba[s + 3];
      final d = y * stride + 1 + x * 3;
      if (a == 255) {
        raw[d] = rgba[s];
        raw[d + 1] = rgba[s + 1];
        raw[d + 2] = rgba[s + 2];
      } else {
        raw[d] = (rgba[s] * a + br * (255 - a)) ~/ 255;
        raw[d + 1] = (rgba[s + 1] * a + bg * (255 - a)) ~/ 255;
        raw[d + 2] = (rgba[s + 2] * a + bb * (255 - a)) ~/ 255;
      }
    }
  }
  final out = BytesBuilder();
  out.add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  final ihdr = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 2) // colour type: RGB
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);
  _chunk(out, 'IHDR', ihdr.buffer.asUint8List());
  _chunk(out, 'IDAT', Uint8List.fromList(ZLibEncoder(level: 9).convert(raw)));
  _chunk(out, 'IEND', Uint8List(0));
  return out.toBytes();
}

void _chunk(BytesBuilder out, String type, Uint8List data) {
  final len = ByteData(4)..setUint32(0, data.length);
  out.add(len.buffer.asUint8List());
  final body = Uint8List(4 + data.length)
    ..setRange(0, 4, type.codeUnits)
    ..setRange(4, 4 + data.length, data);
  out.add(body);
  final crc = ByteData(4)..setUint32(0, _crc32(body));
  out.add(crc.buffer.asUint8List());
}

final List<int> _crcTable = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

int _crc32(Uint8List b) {
  var c = 0xFFFFFFFF;
  for (final x in b) {
    c = _crcTable[(c ^ x) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}

/// Renders [image] to an opaque PNG file at [path].
Future<void> writeOpaquePng(ui.Image image, String path, {int background = 0xFF000000}) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
  final png = encodeOpaquePng(data!.buffer.asUint8List(), image.width, image.height, background: background);
  final f = File(path);
  await f.parent.create(recursive: true);
  await f.writeAsBytes(png);
}

/// A cover art recipe: two gradient colours, an accent and a motif.
class CoverStyle {
  const CoverStyle(this.a, this.b, this.accent, this.motif, {this.seed = 1});
  final int a, b, accent;
  final int motif;
  final int seed;
}

/// Paints a 512 px abstract cover and returns PNG bytes (alpha is fine here: covers are
/// decoded by the app and drawn inside the opaque screenshot).
Future<Uint8List> paintCover(CoverStyle s, {int size = 512}) async {
  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec);
  final sz = size.toDouble();
  final rect = ui.Rect.fromLTWH(0, 0, sz, sz);
  final rnd = math.Random(s.seed);
  c.drawRect(
    rect,
    ui.Paint()..shader = ui.Gradient.linear(ui.Offset.zero, ui.Offset(sz, sz), [ui.Color(s.a), ui.Color(s.b)]),
  );
  final accent = ui.Color(s.accent);
  switch (s.motif % 8) {
    case 0: // sun over horizon lines
      c.drawCircle(
        ui.Offset(sz * .5, sz * .52),
        sz * .26,
        ui.Paint()
          ..shader = ui.Gradient.linear(ui.Offset(0, sz * .26), ui.Offset(0, sz * .78), [
            accent,
            accent.withValues(alpha: .35),
          ]),
      );
      for (var i = 0; i < 7; i++) {
        final y = sz * .62 + i * sz * .045;
        c.drawRect(ui.Rect.fromLTWH(0, y, sz, sz * (.008 + i * .004)), ui.Paint()..color = ui.Color(s.b));
      }
    case 1: // concentric rings
      for (var i = 9; i > 0; i--) {
        c.drawCircle(
          ui.Offset(sz * .62, sz * .4),
          sz * .07 * i,
          ui.Paint()
            ..style = ui.PaintingStyle.stroke
            ..strokeWidth = sz * .018
            ..color = accent.withValues(alpha: .15 + .08 * (9 - i)),
        );
      }
    case 2: // soft blobs
      for (var i = 0; i < 6; i++) {
        final o = ui.Offset(rnd.nextDouble() * sz, rnd.nextDouble() * sz);
        final r = sz * (.15 + rnd.nextDouble() * .25);
        c.drawCircle(
          o,
          r,
          ui.Paint()
            ..shader = ui.Gradient.radial(o, r, [
              (i.isEven ? accent : ui.Color(s.a)).withValues(alpha: .85),
              (i.isEven ? accent : ui.Color(s.a)).withValues(alpha: 0),
            ]),
        );
      }
    case 3: // diagonal stripes
      c.save();
      c.translate(sz / 2, sz / 2);
      c.rotate(-math.pi / 5);
      for (var i = -8; i < 8; i++) {
        c.drawRect(
          ui.Rect.fromLTWH(i * sz * .11, -sz, sz * .045, sz * 2),
          ui.Paint()..color = accent.withValues(alpha: i.isEven ? .7 : .3),
        );
      }
      c.restore();
    case 4: // waves
      for (var k = 0; k < 9; k++) {
        final p = ui.Path();
        final base = sz * (.2 + k * .08);
        p.moveTo(0, base);
        for (var x = 0.0; x <= sz; x += 8) {
          p.lineTo(x, base + math.sin(x / sz * math.pi * 2 + k * .6) * sz * .05);
        }
        c.drawPath(
          p,
          ui.Paint()
            ..style = ui.PaintingStyle.stroke
            ..strokeWidth = sz * .012
            ..color = accent.withValues(alpha: .25 + k * .07),
        );
      }
    case 5: // dot grid with a big circle
      c.drawCircle(ui.Offset(sz * .35, sz * .62), sz * .3, ui.Paint()..color = accent.withValues(alpha: .9));
      for (var y = 0; y < 10; y++) {
        for (var x = 0; x < 10; x++) {
          c.drawCircle(
            ui.Offset(sz * (.08 + x * .094), sz * (.08 + y * .094)),
            sz * .009,
            ui.Paint()..color = const ui.Color(0xCCFFFFFF),
          );
        }
      }
    case 6: // stacked arches
      for (var i = 0; i < 5; i++) {
        final w = sz * (.8 - i * .14);
        final r = ui.Rect.fromLTWH((sz - w) / 2, sz * .3 + i * sz * .07, w, sz * 1.2);
        c.drawRRect(
          ui.RRect.fromRectAndRadius(r, ui.Radius.circular(w / 2)),
          ui.Paint()..color = ui.Color.lerp(accent, ui.Color(s.b), i / 5)!,
        );
      }
    case 7: // shards
      for (var i = 0; i < 9; i++) {
        final p = ui.Path()
          ..moveTo(rnd.nextDouble() * sz, rnd.nextDouble() * sz)
          ..lineTo(rnd.nextDouble() * sz, rnd.nextDouble() * sz)
          ..lineTo(rnd.nextDouble() * sz, rnd.nextDouble() * sz)
          ..close();
        c.drawPath(
          p,
          ui.Paint()
            ..color = (i.isEven ? accent : const ui.Color(0xFFFFFFFF)).withValues(alpha: .18 + rnd.nextDouble() * .3),
        );
      }
  }
  // Film grain-ish vignette for depth.
  c.drawRect(
    rect,
    ui.Paint()
      ..shader = ui.Gradient.radial(ui.Offset(sz / 2, sz / 2), sz * .75, [
        const ui.Color(0x00000000),
        const ui.Color(0x55000000),
      ]),
  );
  final img = await rec.endRecording().toImage(size, size);
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  return data!.buffer.asUint8List();
}
