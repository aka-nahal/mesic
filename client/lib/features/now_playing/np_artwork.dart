// The big artwork as a carousel: it follows the finger (or mouse), the previous and next covers
// slide in from the sides, and letting go past a third of the way skips. Tap toggles play;
// on desktop a double-click can open full screen ([SwipeArtwork.onDoubleTap]).
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/player/player_providers.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';

class SwipeArtwork extends ConsumerStatefulWidget {
  const SwipeArtwork({super.key, required this.size, this.onDoubleTap});
  final double size;

  /// Desktop only: a double-click (full screen). A single click still toggles play.
  final VoidCallback? onDoubleTap;

  @override
  ConsumerState<SwipeArtwork> createState() => _SwipeArtworkState();
}

class _SwipeArtworkState extends ConsumerState<SwipeArtwork> with SingleTickerProviderStateMixin {
  late final AnimationController _dx = AnimationController.unbounded(vsync: this);

  /// After a committed swipe: the queue key we expect to become current (then snap back).
  int? _awaiting;
  Timer? _fallback;

  /// The last click, for spotting a double-click by hand: a DoubleTapGestureRecognizer would
  /// hold every single click back for the double-tap timeout.
  DateTime? _lastClick;

  void _onTap() {
    final p = ref.read(playerProvider.notifier);
    final onDouble = widget.onDoubleTap;
    final now = DateTime.now();
    final last = _lastClick;
    if (_desktop && onDouble != null && last != null && now.difference(last) <= kDoubleTapTimeout) {
      // The first click already toggled: undo it, then open full screen.
      _lastClick = null;
      p.toggle();
      onDouble();
      return;
    }
    _lastClick = now;
    p.toggle();
  }

  double get _gap => widget.size * 0.08;

  static bool get _desktop =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.linux ||
          defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.macOS);
  double get _step => widget.size + _gap;

  @override
  void dispose() {
    _fallback?.cancel();
    _dx.dispose();
    super.dispose();
  }

  void _settle(double to, {VoidCallback? then}) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    _dx
        .animateTo(to, duration: reduce ? Duration.zero : Motion.medium, curve: Motion.emphasized)
        .whenCompleteOrCancel(() => then?.call());
  }

  void _end(DragEndDetails d, PlayerSnapshot s) {
    final v = d.primaryVelocity ?? 0;
    final x = _dx.value;
    final hasNext = s.index + 1 < s.queue.length || s.repeat == QueueRepeat.all;
    final hasPrev = s.index > 0;
    final p = ref.read(playerProvider.notifier);
    if ((x < -widget.size / 3 || v < -500) && hasNext) {
      final want = s.index + 1 < s.queue.length ? s.queue[s.index + 1].key : s.queue.first.key;
      HapticFeedback.selectionClick();
      _settle(
        -_step,
        then: () {
          _awaiting = want;
          p.next();
          _armFallback();
        },
      );
    } else if ((x > widget.size / 3 || v > 500) && hasPrev) {
      final want = s.queue[s.index - 1].key;
      HapticFeedback.selectionClick();
      _settle(
        _step,
        then: () {
          _awaiting = want;
          p.jump(s.index - 1);
          _armFallback();
        },
      );
    } else {
      _settle(0);
    }
  }

  /// The skip may not happen (remote session, error): don't leave the cover off-centre.
  void _armFallback() {
    _fallback?.cancel();
    _fallback = Timer(const Duration(milliseconds: 1200), () {
      if (!mounted || _awaiting == null) return;
      _awaiting = null;
      _settle(0);
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(playerProvider);
    final cur = s.currentEntry;
    if (cur == null) return SizedBox.square(dimension: widget.size);
    if (_awaiting != null && cur.key == _awaiting) {
      // The new track is current: it was drawn at ±step; recentre without animating.
      _awaiting = null;
      _fallback?.cancel();
      _dx.value = 0;
    }
    final prev = s.index > 0 ? s.queue[s.index - 1] : null;
    final next = s.index + 1 < s.queue.length
        ? s.queue[s.index + 1]
        : (s.repeat == QueueRepeat.all && s.queue.length > 1 ? s.queue.first : null);
    final size = widget.size;

    Widget cover(QueueEntry e, double base) => AnimatedBuilder(
      animation: _dx,
      builder: (context, child) {
        final x = base + _dx.value;
        final t = (x.abs() / _step).clamp(0.0, 1.0);
        // Neighbours only appear while the cover is being dragged (wide layouts have room
        // beside it, where a resting neighbour would sit on top of other content).
        final reveal = base == 0 ? 1.0 : (_dx.value.abs() / (size * 0.2)).clamp(0.0, 1.0);
        return Transform.translate(
          offset: Offset(x, 0),
          child: Transform.scale(
            scale: 1 - 0.14 * t,
            child: Opacity(opacity: ((1 - 0.65 * t) * reveal).clamp(0.0, 1.0), child: child),
          ),
        );
      },
      child: Artwork(
        key: ValueKey(e.key),
        coverId: e.track.coverId,
        size: size,
        radius: Radii.artHero,
        shadow: base == 0,
        seed: e.track.album,
      ),
    );

    return Semantics(
      label: 'Artwork for ${cur.track.title}. Swipe left for the next song, right for the previous one.',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _onTap,
        onHorizontalDragStart: (_) => _dx.stop(),
        onHorizontalDragUpdate: (d) {
          var x = _dx.value + d.delta.dx;
          // Resist at the ends of the queue.
          if ((x > 0 && prev == null) || (x < 0 && next == null)) x = _dx.value + d.delta.dx * 0.25;
          _dx.value = x;
        },
        onHorizontalDragEnd: (d) => _end(d, s),
        child: AnimatedScale(
          scale: s.playing ? 1 : 0.92,
          duration: Motion.slow,
          curve: Motion.soft,
          child: SizedBox.square(
            dimension: size,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                if (prev != null) cover(prev, -_step),
                if (next != null && next.key != prev?.key) cover(next, _step),
                cover(cur, 0),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
