import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/features/fullscreen/stage_geometry.dart';

void main() {
  test('picks a mode per window shape', () {
    expect(StageGeometry.modeFor(const Size(1920, 1080)), StageMode.cinema);
    expect(StageGeometry.modeFor(const Size(3440, 1440)), StageMode.ultrawide);
    expect(StageGeometry.modeFor(const Size(800, 600)), StageMode.compact);
    expect(StageGeometry.modeFor(const Size(900, 700)), StageMode.cinema);
    expect(StageGeometry.modeFor(const Size(390, 844)), StageMode.phonePortrait);
    expect(StageGeometry.modeFor(const Size(844, 390)), StageMode.phoneLandscape);
  });

  const sizes = [Size(1920, 1080), Size(3440, 1440), Size(900, 700), Size(800, 600), Size(390, 844), Size(844, 390)];

  for (final size in sizes) {
    for (final focus in [false, true]) {
      for (final side in [false, true]) {
        test('$size focus=$focus side=$side: everything fits and nothing overlaps the dock', () {
          const safe = EdgeInsets.only(top: 24, bottom: 16);
          final g = StageGeometry.compute(size, safe, lyricsFocus: focus, hasSide: side);
          final screen = Offset.zero & size;
          expect(g.art.width, closeTo(g.art.height, 0.01), reason: 'the art is square');
          expect(g.art.width, greaterThanOrEqualTo(48), reason: 'phone focus shows a thumbnail');
          for (final r in [g.art, g.meta, g.dock, ?g.side, ?g.side2, ?g.topBar]) {
            expect(
              screen.contains(r.topLeft) && screen.contains(r.bottomRight - const Offset(0.01, 0.01)),
              isTrue,
              reason: '$r is on screen',
            );
          }
          expect(g.art.top, greaterThanOrEqualTo(safe.top));
          expect(g.dock.bottom, lessThanOrEqualTo(size.height - safe.bottom));
          expect(g.art.overlaps(g.dock), isFalse, reason: 'art ${g.art} vs dock ${g.dock}');
          if (g.side != null) expect(g.side!.overlaps(g.dock), isFalse);
          if (g.topBar != null) expect(g.art.top, greaterThanOrEqualTo(g.topBar!.bottom));
        });
      }
    }
  }

  test('lyrics focus shrinks the art', () {
    for (final size in sizes) {
      final normal = StageGeometry.compute(size, EdgeInsets.zero, lyricsFocus: false, hasSide: true);
      final focus = StageGeometry.compute(size, EdgeInsets.zero, lyricsFocus: true, hasSide: true);
      expect(focus.art.width, lessThanOrEqualTo(normal.art.width), reason: '$size');
      expect(focus.focus, isTrue);
    }
  });

  test('the art is capped on huge screens', () {
    final g = StageGeometry.compute(const Size(3840, 2160), EdgeInsets.zero, lyricsFocus: false, hasSide: false);
    expect(g.art.width, lessThanOrEqualTo(2160 * 0.7));
    expect(g.centered, isTrue);
  });

  test('the dock is as tall as the layout it gets (stacked below 600 px of dock width)', () {
    for (var w = 560.0; w <= 1000; w += 10) {
      for (final h in const [600.0, 700.0, 900.0]) {
        final g = StageGeometry.compute(Size(w, h), EdgeInsets.zero, lyricsFocus: false, hasSide: false);
        if (g.mode == StageMode.phoneLandscape) continue;
        expect(g.phoneDock, g.phone || g.dock.width < StageGeometry.desktopDockMinWidth);
        expect(g.dock.height, g.phoneDock ? greaterThanOrEqualTo(168) : 112, reason: '${Size(w, h)}');
      }
    }
  });

  test('room above the artwork for the Halo ring, below the top bar', () {
    for (final size in const [Size(1280, 720), Size(1920, 1080), Size(2560, 1440), Size(900, 700)]) {
      final g = StageGeometry.compute(size, EdgeInsets.zero, lyricsFocus: false, hasSide: true);
      expect(g.art.top - g.topBar!.bottom, greaterThanOrEqualTo(g.art.width * StageGeometry.ringRoom), reason: '$size');
    }
  });

  test('phone portrait: the title block has room for two lines at large text', () {
    for (final scale in const [1.0, 1.3, 1.6]) {
      final g = StageGeometry.compute(
        const Size(390, 844),
        const EdgeInsets.only(top: 24, bottom: 16),
        lyricsFocus: false,
        hasSide: false,
        textScale: scale,
      );
      final need = (g.titleSize * 1.08 * 2 + g.artistSize * 1.4) * scale + 6;
      expect(g.meta.height, greaterThanOrEqualTo(need), reason: 'x$scale');
      expect(g.meta.bottom, lessThanOrEqualTo(g.dock.top));
    }
  });

  test('phone portrait with visuals: a smaller cover leaves room around it and a stage under the title', () {
    const size = Size(390, 844);
    const safe = EdgeInsets.only(top: 24, bottom: 16);
    final plain = StageGeometry.compute(size, safe, lyricsFocus: false, hasSide: false);
    final vis = StageGeometry.compute(size, safe, lyricsFocus: false, hasSide: false, visuals: true);
    expect(vis.art.width, lessThanOrEqualTo(size.width * StageGeometry.phoneVisualArt + 0.5));
    expect(vis.art.width, lessThan(plain.art.width));
    expect(vis.art.left, greaterThanOrEqualTo(48), reason: 'room beside it for the Halo ring');
    expect(vis.dock.top - vis.meta.bottom, greaterThanOrEqualTo(StageGeometry.phoneVisualFloor));
    expect(vis.art.top, greaterThan(vis.topBar!.bottom));
  });
}
