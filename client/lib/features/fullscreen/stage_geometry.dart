// Where everything sits on the full-screen stage, for every window shape. Pure: the painter
// (the Halo ring, the Embers' origin) and the content read the same rects, no measuring.
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

enum StageMode { phonePortrait, phoneLandscape, compact, cinema, ultrawide }

@immutable
class StageGeometry {
  const StageGeometry({
    required this.mode,
    required this.size,
    required this.art,
    required this.meta,
    required this.dock,
    required this.titleSize,
    required this.artistSize,
    required this.lyricSize,
    this.topBar,
    this.side,
    this.side2,
    this.centered = false,
    this.focus = false,
  });

  final StageMode mode;
  final Size size;

  /// The artwork (a square).
  final Rect art;

  /// Title, artist and album.
  final Rect meta;

  /// Lyrics or up next (lyrics focus: the lyrics).
  final Rect? side;

  /// Ultrawide's third column (up next).
  final Rect? side2;

  /// Progress and transport.
  final Rect dock;

  /// "Playing from" and the stage buttons (none in phone landscape).
  final Rect? topBar;

  final double titleSize;
  final double artistSize;
  final double lyricSize;

  /// The meta text is centred under the art (no side panel).
  final bool centered;

  /// Lyrics (or up next) focus: small art, big panel.
  final bool focus;

  bool get phone => mode == StageMode.phonePortrait || mode == StageMode.phoneLandscape;

  /// The dock stacks its controls in rows (phones, and any window too narrow for the one-row
  /// desktop dock). [compute] sizes the dock with the same test.
  bool get phoneDock => phone || dock.width < desktopDockMinWidth;

  static const topBarHeight = 56.0;

  /// Narrower than this, the dock uses the stacked phone layout.
  static const desktopDockMinWidth = 600.0;

  /// Room kept above the artwork for the Halo ring, as a part of the artwork's side.
  static const ringRoom = 0.1;

  /// Phone portrait with visuals on: the cover's width as a part of the screen's, and the
  /// height kept free between the title and the controls for the visuals.
  static const phoneVisualArt = 0.72;
  static const phoneVisualFloor = 150.0;

  static StageMode modeFor(Size size) {
    final w = size.width;
    final h = size.height;
    if (w < 600 && h >= w) return StageMode.phonePortrait;
    if (h < 500 && w > h) return StageMode.phoneLandscape;
    if (w < 900 || h < 600) return StageMode.compact;
    if (w / h >= 2.0) return StageMode.ultrawide;
    return StageMode.cinema;
  }

  /// [hasSide]: there is a side panel to show (the song has lyrics, or up next is on).
  /// [twoPanels]: ultrawide shows lyrics and up next side by side.
  /// [textScale]: the text scale factor, so the title block is tall enough for its text.
  static StageGeometry compute(
    Size size,
    EdgeInsets safe, {
    required bool lyricsFocus,
    required bool hasSide,
    bool twoPanels = false,
    double textScale = 1,
    bool visuals = false,
  }) {
    final w = size.width;
    final h = size.height;
    final mode = modeFor(size);
    final short = math.min(w, h);
    final pad = (short * 0.05).clamp(16.0, 64.0);
    final title = (w * 0.028).clamp(28.0, 64.0);
    final artist = math.max(18.0, title * 0.5);
    final lyric = (w * 0.022).clamp(22.0, 44.0);
    final left = safe.left + pad;
    final right = w - safe.right - pad;
    final top = safe.top;
    final bottom = h - safe.bottom;

    if (mode == StageMode.phoneLandscape) {
      final side = math.max(80.0, h - 2 * pad - safe.vertical);
      final art = Rect.fromLTWH(left, top + pad, side, side);
      final colL = art.right + pad * 1.2;
      const dockH = 120.0;
      final dock = Rect.fromLTRB(colL, bottom - pad - dockH, right, bottom - pad);
      final t = math.min(title, 30.0);
      final a = math.min(artist, 17.0);
      if (lyricsFocus) {
        final meta = Rect.fromLTRB(colL, top + pad, right - 48, top + pad + t * 1.2 + a * 1.4);
        final strip = Rect.fromLTRB(colL, meta.bottom + 8, right, dock.top - 8);
        return StageGeometry(
          mode: mode,
          size: size,
          art: art,
          meta: meta,
          side: strip,
          dock: dock,
          titleSize: t * 0.75,
          artistSize: a * 0.85,
          lyricSize: math.min(lyric, 22),
          focus: true,
        );
      }
      final meta = Rect.fromLTRB(colL, top + pad, right - 48, dock.top - 8);
      return StageGeometry(
        mode: mode,
        size: size,
        art: art,
        meta: meta,
        dock: dock,
        titleSize: t,
        artistSize: a,
        lyricSize: math.min(lyric, 22),
      );
    }

    final phone = mode == StageMode.phonePortrait;
    final topBar = Rect.fromLTRB(left, top, right, top + topBarHeight);
    final dockH = phone || right - left < desktopDockMinWidth ? 176.0 : 112.0;
    final dockBottom = bottom - math.max(8.0, pad * 0.4);
    final dock = Rect.fromLTRB(left, dockBottom - dockH, right, dockBottom);
    final content = Rect.fromLTRB(left, topBar.bottom + 8, right, dock.top - 16);
    final metaH = (title * 1.12 * 2 + artist * 1.5) * textScale + 6;

    if (phone) {
      final t = math.min(title, 32.0);
      final a = math.min(artist, 18.0);
      // Two title lines (height 1.08), the gap, one artist line.
      final phoneMetaH = (t * 1.08 * 2 + a * 1.5) * textScale + 8;
      if (lyricsFocus) {
        final art = Rect.fromLTWH(left, content.top + 4, 56, 56);
        final meta = Rect.fromLTRB(art.right + 12, art.top, right, art.top + math.max(56.0, 44 * textScale + 4));
        return StageGeometry(
          mode: mode,
          size: size,
          art: art,
          meta: meta,
          side: Rect.fromLTRB(left - pad + 8, meta.bottom + 16, right + pad - 8, content.bottom),
          dock: dock,
          topBar: topBar,
          titleSize: 20,
          artistSize: 15,
          lyricSize: lyric,
          focus: true,
        );
      }
      // With visuals on, the cover gives up some width so the Halo ring fits around it on
      // the screen, and sits higher so the styles under the title get a real stage.
      final widest = visuals ? w * phoneVisualArt : w - 48;
      final floor = visuals ? phoneVisualFloor : 0.0;
      final side = math.max(80.0, math.min(math.min(widest, h * 0.48), content.height - phoneMetaH - 24 - floor));
      final slack = content.height - side - phoneMetaH - 24 - floor;
      final art = Rect.fromLTWH(
        (w - side) / 2,
        content.top + math.max(4.0, slack * (visuals ? 0.5 : 0.35)),
        side,
        side,
      );
      final meta = Rect.fromLTRB(art.left, art.bottom + 24, art.right, art.bottom + 24 + phoneMetaH);
      return StageGeometry(
        mode: mode,
        size: size,
        art: art,
        meta: meta,
        dock: dock,
        topBar: topBar,
        titleSize: t,
        artistSize: a,
        lyricSize: lyric,
      );
    }

    // Lyrics focus on larger stages: a small artwork top-left, the lyrics in the middle.
    if (lyricsFocus) {
      final maxW = mode == StageMode.ultrawide ? math.min(right - left, 2400.0) : right - left;
      final x0 = (w - maxW) / 2;
      final compact = mode == StageMode.compact;
      final artSide = compact ? 72.0 : 120.0;
      final art = Rect.fromLTWH(math.max(left, x0), content.top + 8, artSide, artSide);
      final t = compact ? 22.0 : (title * 0.6).clamp(22.0, 36.0);
      final a = compact ? 16.0 : math.max(16.0, t * 0.55);
      if (compact) {
        final meta = Rect.fromLTRB(art.right + 16, art.top, right, art.bottom);
        return StageGeometry(
          mode: mode,
          size: size,
          art: art,
          meta: meta,
          side: Rect.fromLTRB(left, art.bottom + 16, right, content.bottom),
          dock: dock,
          topBar: topBar,
          titleSize: t,
          artistSize: a,
          lyricSize: lyric,
          focus: true,
        );
      }
      final lyricsL = x0 + maxW * 0.2;
      final meta = Rect.fromLTRB(
        art.left,
        art.bottom + 16,
        math.max(art.right, lyricsL - pad),
        art.bottom + 16 + t * 1.15 * 3 + a * 1.5 * 2,
      );
      return StageGeometry(
        mode: mode,
        size: size,
        art: art,
        meta: meta,
        side: Rect.fromLTRB(lyricsL, content.top, x0 + maxW * 0.8, content.bottom),
        dock: dock,
        topBar: topBar,
        titleSize: t,
        artistSize: a,
        lyricSize: lyric * 1.15,
        focus: true,
      );
    }

    // The artwork with the meta under it, as one block centred vertically in [col].
    StageGeometry block(Rect col, double cap, {Rect? side, Rect? side2, required bool centered}) {
      final s = math.max(80.0, math.min(cap, (content.height - 24 - metaH) / (1 + ringRoom)));
      final blockH = s * (1 + ringRoom) + 24 + metaH;
      final y = content.top + s * ringRoom + math.max(0.0, (content.height - blockH) / 2);
      final art = Rect.fromLTWH(col.center.dx - s / 2, y, s, s);
      final metaW = centered ? math.min(col.width, math.max(s * 1.4, 520.0)) : math.min(col.width, math.max(s, 360.0));
      final metaL = centered ? col.center.dx - metaW / 2 : art.left;
      final meta = Rect.fromLTWH(metaL, art.bottom + 24, math.min(metaW, col.right - metaL), metaH);
      return StageGeometry(
        mode: mode,
        size: size,
        art: art,
        meta: meta,
        side: side,
        side2: side2,
        dock: dock,
        topBar: topBar,
        titleSize: title,
        artistSize: artist,
        lyricSize: lyric,
        centered: centered,
      );
    }

    switch (mode) {
      case StageMode.compact:
        final col = Rect.fromLTRB(
          math.max(left, w / 2 - 360),
          content.top,
          math.min(right, w / 2 + 360),
          content.bottom,
        );
        return block(col, math.min(math.min(col.width * 0.7, content.height - 140), 480), centered: true);
      case StageMode.ultrawide:
        final maxW = math.min(right - left, 2400.0);
        final x0 = (w - maxW) / 2;
        if (hasSide && twoPanels) {
          final c1 = Rect.fromLTRB(x0, content.top, x0 + maxW * 0.3, content.bottom);
          final c2 = Rect.fromLTRB(c1.right + pad * 0.5, content.top, x0 + maxW * 0.7, content.bottom);
          final c3 = Rect.fromLTRB(c2.right + pad * 0.5, content.top, x0 + maxW, content.bottom);
          return block(
            c1,
            math.min(math.min(c1.width * 0.85, content.height - 150), 720),
            side: c2,
            side2: c3,
            centered: false,
          );
        }
        if (hasSide) {
          final c1 = Rect.fromLTRB(x0, content.top, x0 + maxW * 0.5, content.bottom);
          final c2 = Rect.fromLTRB(c1.right + pad, content.top, x0 + maxW * 0.92, content.bottom);
          return block(c1, math.min(math.min(c1.width * 0.8, content.height - 150), 720), side: c2, centered: false);
        }
        final col = Rect.fromLTRB(x0, content.top, x0 + maxW, content.bottom);
        return block(col, math.min(content.height - 150, 720), centered: true);
      default:
        final half = (right - left) / 2;
        if (hasSide) {
          final c1 = Rect.fromLTRB(left, content.top, left + half, content.bottom);
          final c2 = Rect.fromLTRB(left + half + pad * 0.5, content.top + 8, right, content.bottom);
          return block(c1, math.min(math.min(content.height - 150, half * 0.8), 720), side: c2, centered: false);
        }
        final col = Rect.fromLTRB(left, content.top, right, content.bottom);
        return block(col, math.min(math.min(content.height - 150, half * 0.8), 720), centered: true);
    }
  }
}
