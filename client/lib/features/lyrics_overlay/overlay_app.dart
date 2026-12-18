// The desktop lyrics overlay: what runs in the second Flutter engine inside the transparent,
// always-on-top strip (started by the runners with `--lyrics-overlay`). It knows nothing of
// the app: the song, its lyrics, the playback clock and the look arrive as messages
// (core/platform/lyrics_overlay.dart sends them), and placing it sends "snap" back.
//
// Placing: a framed strip with a preview of the lyrics; drag it anywhere, resize it from its
// right and bottom edges, then Snap. Snapped: no frame, clicks pass through, and the line
// being sung pops up while the music plays (with the next one under it), filling as it is sung.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/lyrics/lyrics_timing.dart';
import '../../core/lyrics/overlay_protocol.dart';
import '../../core/lyrics/sweep_text.dart';
import '../../core/models/models.dart';
import '../../core/visualizer/playback_clock.dart';

/// The overlay engine's `main`.
void runLyricsOverlay() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const LyricsOverlayApp());
}

class LyricsOverlayApp extends StatelessWidget {
  const LyricsOverlayApp({super.key});

  @override
  Widget build(BuildContext context) => const Directionality(
    textDirection: TextDirection.ltr,
    child: DefaultTextStyle(
      style: TextStyle(fontFamily: 'Figtree', color: Colors.white, decoration: TextDecoration.none),
      child: LyricsOverlay(),
    ),
  );
}

/// Everything the overlay shows, as the app last described it.
@visibleForTesting
class OverlayModel {
  OverlayStyle style = const OverlayStyle();
  bool editing = true;
  Color accent = const Color(0xFFFF4F8B);
  Object? trackId;
  String? title;
  String? artist;
  bool synced = false;
  List<LyricLine> lines = const [];
  bool playing = false;
}

class LyricsOverlay extends StatefulWidget {
  const LyricsOverlay({super.key, this.onSend, this.channel = true});

  /// Tests: messages to the app go here instead of the channel.
  final void Function(Map<String, Object?> message)? onSend;

  /// Listen on the real channel (off in tests, which call [LyricsOverlayState.receive]).
  final bool channel;

  @override
  State<LyricsOverlay> createState() => LyricsOverlayState();
}

class LyricsOverlayState extends State<LyricsOverlay> with SingleTickerProviderStateMixin {
  final m = OverlayModel();
  final _clock = PlaybackClock();
  final _position = ValueNotifier<double>(0);
  late final Ticker _ticker = createTicker((_) => _advance());
  int _active = -1;

  /// Paused long enough to fade out (with "hide when paused").
  bool _restful = false;
  Timer? _rest;

  /// The size when a resize drag started, and where the pointer was.
  Size? _resizeFrom;
  Offset? _resizeAt;

  static const _leadMs = 150;

  @override
  void initState() {
    super.initState();
    if (widget.channel) {
      OverlayChannel.channel.setMethodCallHandler((call) async {
        if (call.method == 'message' && call.arguments is Map) receive(call.arguments as Map);
        return null;
      });
    }
    _send({'type': 'ready'});
  }

  @override
  void dispose() {
    _rest?.cancel();
    _ticker.dispose();
    _position.dispose();
    super.dispose();
  }

  void _send(Map<String, Object?> message) {
    final hook = widget.onSend;
    if (hook != null) {
      hook(message);
    } else {
      unawaited(OverlayChannel.call<void>('send', message));
    }
  }

  /// A message from the app.
  void receive(Map<Object?, Object?> msg) {
    switch (msg['type']) {
      case 'style':
        setState(() {
          m.style = OverlayStyle.fromJson(msg['style'] is Map ? msg['style'] as Map : null);
          m.editing = msg['editing'] != false;
          if (msg['accent'] is int) m.accent = Color(msg['accent'] as int);
        });
      case 'track':
        final id = msg['id'];
        setState(() {
          if (id != m.trackId) {
            m.trackId = id;
            _clock.reset();
            _position.value = 0;
            _active = -1;
          }
          m.title = msg['title'] as String?;
          m.artist = msg['artist'] as String?;
          final lines = decodeLyricLines(msg['lines']);
          m.synced = msg['synced'] == true && lines.any((l) => l.timeMs != null);
          m.lines = m.synced ? displayLines(lines) : const [];
        });
      case 'clock':
        final playing = msg['playing'] == true;
        final pos = msg['pos'] is int ? msg['pos'] as int : 0;
        final dur = msg['dur'] is int ? msg['dur'] as int : 0;
        _clock.update(
          Duration(milliseconds: pos),
          playing: playing,
          duration: dur > 0 ? Duration(milliseconds: dur) : null,
        );
        if (playing != m.playing) {
          setState(() => m.playing = playing);
          _rest?.cancel();
          if (playing) {
            _restful = false;
          } else {
            _rest = Timer(const Duration(seconds: 4), () {
              if (mounted) setState(() => _restful = true);
            });
          }
        }
    }
    _advance();
    final run = m.playing && m.synced;
    if (run && !_ticker.isActive) _ticker.start();
    if (!run && _ticker.isActive) _ticker.stop();
  }

  void _advance() {
    final ms = _clock.now() * 1000;
    _position.value = ms;
    if (!m.synced) return;
    final i = activeLineIndex(
      m.lines,
      Duration(milliseconds: ms.round()),
      lead: const Duration(milliseconds: _leadMs),
    );
    if (i != _active && mounted) setState(() => _active = i);
  }

  // ---- Placing.

  Future<void> _snap() async {
    final b = await OverlayChannel.call<Object?>('getBounds');
    _send({'type': 'snap', 'bounds': OverlayBounds.fromAny(b)?.toList()});
  }

  Future<void> _reportPlace() async {
    final b = OverlayBounds.fromAny(await OverlayChannel.call<Object?>('getBounds'));
    if (b != null) _send({'type': 'moved', 'bounds': b.toList()});
  }

  void _resizeStart(DragStartDetails d) {
    _resizeFrom = MediaQuery.sizeOf(context);
    // The window's top-left stays put while resizing, so view coordinates are steady.
    _resizeAt = d.globalPosition;
  }

  void _resizeUpdate(DragUpdateDetails d, {required bool w, required bool h}) {
    final from = _resizeFrom, at = _resizeAt;
    if (from == null || at == null) return;
    final delta = d.globalPosition - at;
    final width = w ? math.max(OverlayBounds.minWidth, from.width + delta.dx) : from.width;
    final height = h ? math.max(OverlayBounds.minHeight, from.height + delta.dy) : from.height;
    unawaited(OverlayChannel.call<void>('setSize', {'w': width.roundToDouble(), 'h': height.roundToDouble()}));
  }

  void _resizeEnd() {
    _resizeFrom = null;
    _resizeAt = null;
    unawaited(_reportPlace());
  }

  // ---- Drawing.

  /// What the lyrics look like now: [base] for the sung words, [dim] for the rest, [glow]
  /// behind the sung ones. Over nothing at all the rest is see-through; with a shadow or card
  /// it is a solid muted tone (see-through text over its own shadow turns to grey haze).
  ({Color base, Color dim, Color glow}) _colors() {
    final s = m.style;
    final (base, glow) = switch (s.tint) {
      OverlayTint.album => (Color.lerp(m.accent, Colors.white, 0.6)!, m.accent),
      OverlayTint.white => (Colors.white, m.accent),
      OverlayTint.custom => (Color(s.customColor), Color(s.customColor)),
    };
    final dim = s.backdrop == OverlayBackdrop.none
        ? base.withValues(alpha: 0.5)
        : Color.lerp(base, const Color(0xFF8E8C99), 0.55)!;
    return (base: base, dim: dim, glow: glow);
  }

  /// The main line's size: the style's, or what fits the strip's height.
  double _fontSize(Size size) {
    final fixed = m.style.fontSize;
    if (fixed != null) return fixed;
    final rows = m.style.lines == 2 ? 1.25 + 0.62 * 1.25 + 0.1 : 1.25;
    final pad = m.style.backdrop == OverlayBackdrop.card ? 36.0 : 16.0;
    return ((size.height - pad) / rows).clamp(OverlayStyle.minFont, 46.0);
  }

  List<Shadow> get _shadows => m.style.backdrop == OverlayBackdrop.shadow
      ? const [
          // Tight and dark: an edge that reads on white windows without a grey haze.
          Shadow(color: Color(0xB3000000), blurRadius: 2.5, offset: Offset(0, 1)),
          Shadow(color: Color(0x4D000000), blurRadius: 8),
        ]
      : const [];

  TextAlign get _textAlign => switch (m.style.align) {
    OverlayAlign.left => TextAlign.left,
    OverlayAlign.center => TextAlign.center,
    OverlayAlign.right => TextAlign.right,
  };

  Alignment get _alignment => switch (m.style.align) {
    OverlayAlign.left => Alignment.centerLeft,
    OverlayAlign.center => Alignment.center,
    OverlayAlign.right => Alignment.centerRight,
  };

  /// The line (and the one after) to show; null for nothing.
  ({LyricLine? now, LyricLine? next, int key, int endMs})? _shown() {
    if (m.synced && m.lines.isNotEmpty) {
      final i = _active;
      final now = i >= 0 ? m.lines[i] : null;
      final next = i + 1 < m.lines.length ? m.lines[i + 1] : null;
      return (now: now, next: next, key: i, endMs: i >= 0 ? lineEndMs(m.lines, i) : 0);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final shown = _shown();
    final hasText = shown != null || (m.style.fallback == OverlayFallback.title && m.title != null);
    final resting = !m.playing && (m.style.hideWhenPaused ? _restful : false);
    final visible = m.editing || (hasText && m.trackId != null && !resting);
    final content = AnimatedOpacity(
      opacity: visible ? m.style.opacity : 0,
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: m.editing ? 22 : 8, vertical: m.editing ? 14 : 4),
        child: Align(alignment: _alignment, child: _lyrics(size, shown)),
      ),
    );
    if (!m.editing) return IgnorePointer(child: content);
    return _PlacingFrame(
      accent: m.accent,
      onDragStart: () async {
        await OverlayChannel.call<void>('startDrag');
        await _reportPlace();
      },
      onSnap: _snap,
      onClose: () => _send({'type': 'close'}),
      onResizeStart: _resizeStart,
      onResizeUpdate: _resizeUpdate,
      onResizeEnd: _resizeEnd,
      child: content,
    );
  }

  Widget _lyrics(Size size, ({LyricLine? now, LyricLine? next, int key, int endMs})? shown) {
    final fs = _fontSize(size);
    final colors = _colors();
    final style = TextStyle(
      fontFamily: 'Figtree',
      fontSize: fs,
      height: 1.2,
      fontWeight: m.style.bold ? FontWeight.w800 : FontWeight.w500,
      color: colors.base,
      shadows: _shadows,
      letterSpacing: -0.2,
    );
    Widget line(LyricLine? l, int endMs, {required bool main}) {
      if (l == null) return const SizedBox.shrink();
      final text = l.text.trim().isEmpty ? '♪' : l.text;
      final s = main ? style : style.copyWith(fontSize: fs * 0.62, fontWeight: FontWeight.w600);
      Widget w;
      if (main && m.style.fill && l.timeMs != null && l.text.trim().isNotEmpty) {
        w = DefaultTextStyle.merge(
          style: s,
          child: SweepText(
            text: text,
            spans: sweepSpans(l, endMs),
            position: _position,
            dim: colors.dim,
            dimShadows: _shadows,
            align: _textAlign,
            leadMs: _leadMs,
            glow: m.style.glow ? colors.glow.withValues(alpha: 0.85) : null,
            maxLines: 1,
          ),
        );
      } else {
        w = Text(
          text,
          maxLines: 1,
          textAlign: _textAlign,
          style: main ? s : s.copyWith(color: colors.dim),
        );
      }
      // A long line shrinks to fit the strip instead of wrapping out of it.
      return FittedBox(fit: BoxFit.scaleDown, alignment: _alignment, child: w);
    }

    Widget body;
    if (shown == null) {
      final fallback = m.style.fallback == OverlayFallback.title && m.title != null;
      body = line(
        LyricLine(
          text: m.editing && !fallback
              ? 'Your lyrics show up here'
              : [m.title ?? '', if ((m.artist ?? '').isNotEmpty) m.artist!].join(' · '),
        ),
        0,
        main: true,
      );
    } else {
      final now = shown.now ?? (m.editing ? const LyricLine(text: 'Your lyrics show up here') : null);
      body = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: switch (m.style.align) {
          OverlayAlign.left => CrossAxisAlignment.start,
          OverlayAlign.center => CrossAxisAlignment.center,
          OverlayAlign.right => CrossAxisAlignment.end,
        },
        children: [
          _LineSwitcher(lineKey: shown.key, child: line(now, shown.endMs, main: true)),
          if (m.style.lines == 2) ...[
            SizedBox(height: fs * 0.1),
            _LineSwitcher(lineKey: shown.key, child: line(shown.next, 0, main: false)),
          ],
        ],
      );
    }
    if (m.style.backdrop == OverlayBackdrop.card) {
      body = AnimatedSize(
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0x8C0B0B10),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
          ),
          child: body,
        ),
      );
    }
    return body;
  }
}

/// A new line pops in from below while the old one lifts away.
class _LineSwitcher extends StatelessWidget {
  const _LineSwitcher({required this.lineKey, required this.child});
  final int lineKey;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: const Duration(milliseconds: 460),
    switchInCurve: const Cubic(0.2, 0.9, 0.3, 1.0),
    switchOutCurve: Curves.easeInCubic,
    layoutBuilder: (current, previous) => Stack(alignment: Alignment.center, children: [...previous, ?current]),
    transitionBuilder: (child, anim) {
      final incoming = child.key == ValueKey(lineKey);
      return AnimatedBuilder(
        animation: anim,
        child: child,
        builder: (context, child) {
          final t = anim.value;
          final dy = incoming ? (1 - t) * 0.45 : -(1 - t) * 0.45;
          return FractionalTranslation(
            translation: Offset(0, dy),
            child: Opacity(
              opacity: t.clamp(0.0, 1.0),
              child: Transform.scale(scale: 0.94 + 0.06 * t, child: child),
            ),
          );
        },
      );
    },
    child: KeyedSubtree(key: ValueKey(lineKey), child: child),
  );
}

/// The strip while it is being placed: a soft frame, a hint, Snap and close, and grips on the
/// right and bottom edges. Dragging anywhere else moves the window.
class _PlacingFrame extends StatelessWidget {
  const _PlacingFrame({
    required this.accent,
    required this.onDragStart,
    required this.onSnap,
    required this.onClose,
    required this.onResizeStart,
    required this.onResizeUpdate,
    required this.onResizeEnd,
    required this.child,
  });
  final Color accent;
  final VoidCallback onDragStart;
  final VoidCallback onSnap;
  final VoidCallback onClose;
  final void Function(DragStartDetails) onResizeStart;
  final void Function(DragUpdateDetails, {required bool w, required bool h}) onResizeUpdate;
  final VoidCallback onResizeEnd;
  final Widget child;

  Widget _grip({required bool w, required bool h, required MouseCursor cursor, Widget? child}) => MouseRegion(
    cursor: cursor,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: onResizeStart,
      onPanUpdate: (d) => onResizeUpdate(d, w: w, h: h),
      onPanEnd: (_) => onResizeEnd(),
      child: child,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final frame = Color.lerp(accent, Colors.white, 0.35)!;
    return Stack(
      fit: StackFit.expand,
      children: [
        MouseRegion(
          cursor: SystemMouseCursors.move,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (_) => onDragStart(),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0x99101016),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: frame.withValues(alpha: 0.9), width: 1.5),
              ),
              child: child,
            ),
          ),
        ),
        Positioned(
          left: 10,
          top: 8,
          child: IgnorePointer(
            child: Text(
              'Drag to move · pull an edge to resize',
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: Colors.white.withValues(alpha: 0.7)),
            ),
          ),
        ),
        Positioned(
          right: 8,
          top: 6,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _Chip(label: 'Snap here', icon: Icons.push_pin_rounded, color: accent, onTap: onSnap),
              const SizedBox(width: 6),
              _Chip(icon: Icons.close_rounded, color: const Color(0x33FFFFFF), onTap: onClose, tooltip: 'Turn off'),
            ],
          ),
        ),
        Positioned(
          right: 0,
          top: 36,
          bottom: 18,
          width: 8,
          child: _grip(w: true, h: false, cursor: SystemMouseCursors.resizeLeftRight),
        ),
        Positioned(
          left: 0,
          right: 18,
          bottom: 0,
          height: 8,
          child: _grip(w: false, h: true, cursor: SystemMouseCursors.resizeUpDown),
        ),
        Positioned(
          right: 0,
          bottom: 0,
          width: 22,
          height: 22,
          child: _grip(
            w: true,
            h: true,
            cursor: SystemMouseCursors.resizeDownRight,
            child: Padding(
              padding: const EdgeInsets.all(5),
              child: CustomPaint(painter: _GripPainter(frame)),
            ),
          ),
        ),
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({this.label, required this.icon, required this.color, required this.onTap, this.tooltip});
  final String? label;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final onColor = color.computeLuminance() > 0.45 ? const Color(0xFF111111) : Colors.white;
    return Semantics(
      button: true,
      label: label ?? tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            height: 26,
            padding: EdgeInsets.symmetric(horizontal: label == null ? 5 : 10),
            decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(13)),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 15, color: onColor),
                if (label != null) ...[
                  const SizedBox(width: 5),
                  Text(
                    label!,
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: onColor),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _GripPainter extends CustomPainter {
  _GripPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    for (var i = 1; i <= 3; i++) {
      final d = size.width * i / 3;
      canvas.drawLine(Offset(size.width, size.height - d), Offset(size.width - d, size.height), p);
    }
  }

  @override
  bool shouldRepaint(covariant _GripPainter old) => old.color != color;
}
