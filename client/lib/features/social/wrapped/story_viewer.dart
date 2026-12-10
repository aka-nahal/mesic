// Story-style viewer for Wrapped: segmented progress, auto-advance, tap/swipe/arrows,
// hold (or the pause button) to pause, and "save as image" of the current card.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../../../core/auth/session.dart';
import '../../../core/models/models.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/widgets.dart';
import 'story_cards.dart';
import 'wrapped_state.dart';

/// How long each card stays before moving on.
const storyCardDuration = Duration(milliseconds: 6500);

class StoryViewer extends ConsumerStatefulWidget {
  const StoryViewer({super.key, required this.w, required this.period});
  final Wrapped w;
  final WrappedPeriod period;

  @override
  ConsumerState<StoryViewer> createState() => _StoryViewerState();
}

class _StoryViewerState extends ConsumerState<StoryViewer> with SingleTickerProviderStateMixin {
  final _pages = PageController();
  late final AnimationController _timer = AnimationController(vsync: this, duration: storyCardDuration)
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed) _next(auto: true);
    });
  final _keys = <int, GlobalKey>{};
  int _index = 0;
  bool _held = false;
  bool _saving = false;

  List<WrappedCard> get _cards => wrappedCards(widget.w);

  @override
  void initState() {
    super.initState();
    _timer.forward();
  }

  @override
  void didUpdateWidget(StoryViewer old) {
    super.didUpdateWidget(old);
    if (old.w != widget.w || old.period != widget.period) {
      _index = 0;
      if (_pages.hasClients) _pages.jumpToPage(0);
      _timer.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _timer.dispose();
    _pages.dispose();
    super.dispose();
  }

  void _go(int i) {
    if (i < 0 || i >= _cards.length) return;
    _pages.animateToPage(i, duration: Motion.medium, curve: Motion.emphasized);
  }

  void _next({bool auto = false}) {
    if (_index < _cards.length - 1) {
      _go(_index + 1);
    } else if (!auto) {
      _timer.value = 1;
    }
  }

  void _previous() {
    if (_index > 0) {
      _go(_index - 1);
    } else {
      _timer.forward(from: 0);
    }
  }

  void _onPage(int i) {
    setState(() => _index = i);
    _timer.forward(from: 0);
    if (_held) _timer.stop();
  }

  void _hold(bool held) {
    setState(() => _held = held);
    if (held) {
      _timer.stop();
    } else if (_timer.value < 1) {
      _timer.forward();
    }
  }

  Future<void> _save() async {
    final boundary = _keys[_index]?.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary || _saving) return;
    setState(() => _saving = true);
    final wasRunning = _timer.isAnimating;
    _timer.stop();
    try {
      final image = await boundary.toImage(pixelRatio: 3);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (bytes == null) throw StateError('no image');
      final dir = await _saveDir();
      final p = widget.period;
      final name =
          'mesic-wrapped-${p.year}${p.month == null ? '' : '-${p.month.toString().padLeft(2, '0')}'}'
          '-${_cards[_index].name}.png';
      final file = File('${dir.path}${Platform.pathSeparator}$name');
      await file.writeAsBytes(bytes.buffer.asUint8List(), flush: true);
      if (!mounted) return;
      showToast(
        context,
        'Saved to ${file.path}',
        icon: Icons.image_rounded,
        actionLabel: 'Copy path',
        onAction: () => Clipboard.setData(ClipboardData(text: file.path)),
      );
    } on Object {
      if (mounted) showToast(context, 'Couldn’t save the image', error: true);
    } finally {
      if (mounted) {
        setState(() => _saving = false);
        if (wasRunning) _timer.forward();
      }
    }
  }

  /// Downloads, else Documents, else ~/Downloads, else the app's own folder (Linux without
  /// xdg-user-dirs has no Downloads/Documents lookup; Android has no Downloads).
  static Future<Directory> _saveDir() async {
    Future<Directory?> attempt(Future<Directory?> Function() f) async {
      try {
        return await f();
      } on Object {
        return null;
      }
    }

    final home = Platform.environment['HOME'];
    final dir =
        await attempt(getDownloadsDirectory) ??
        await attempt(getApplicationDocumentsDirectory) ??
        (home != null && (Platform.isLinux || Platform.isMacOS) ? Directory('$home/Downloads') : null) ??
        await getApplicationSupportDirectory();
    if (!dir.existsSync()) await dir.create(recursive: true);
    return dir;
  }

  Widget _card(int i, WrappedCard card) {
    final active = i == _index;
    final w = widget.w;
    final p = widget.period;
    final child = switch (card) {
      WrappedCard.intro => IntroCard(w: w, period: p, active: active),
      WrappedCard.minutes => MinutesCard(w: w, active: active),
      WrappedCard.topArtist => TopArtistCard(w: w, active: active),
      WrappedCard.topSongs => TopSongsCard(w: w, active: active),
      WrappedCard.genres => GenresCard(w: w, active: active),
      WrappedCard.discovery => DiscoveryCard(w: w, active: active),
      WrappedCard.summary => SummaryCard(
        w: w,
        period: p,
        active: active,
        username: ref.watch(currentUserProvider)?.username,
      ),
    };
    return RepaintBoundary(key: _keys.putIfAbsent(i, GlobalKey.new), child: child);
  }

  @override
  Widget build(BuildContext context) {
    final cards = _cards;
    final desktop = Breakpoints.isDesktop(context);
    final story = ClipRRect(
      borderRadius: Radii.circular(Radii.xl),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Builder(
            builder: (inner) => GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTapUp: (d) {
                // Left third goes back, the rest goes forward.
                final width = inner.size?.width ?? 0;
                if (d.localPosition.dx < width * 0.3) {
                  _previous();
                } else {
                  _next();
                }
              },
              onLongPressStart: (_) => _hold(true),
              onLongPressEnd: (_) => _hold(false),
              child: PageView.builder(
                controller: _pages,
                itemCount: cards.length,
                onPageChanged: _onPage,
                itemBuilder: (context, i) => _card(i, cards[i]),
              ),
            ),
          ),
          Positioned(
            left: Space.md,
            right: Space.md,
            top: Space.md,
            child: _Progress(count: cards.length, index: _index, timer: _timer),
          ),
          Positioned(
            right: Space.sm,
            top: Space.xl,
            child: Row(
              children: [
                CircleIconButton(
                  icon: _held ? Icons.play_arrow_rounded : Icons.pause_rounded,
                  tooltip: _held ? 'Resume' : 'Pause',
                  onPressed: () => _hold(!_held),
                ),
                CircleIconButton(
                  icon: Icons.ios_share_rounded,
                  tooltip: 'Save this card as an image',
                  onPressed: _saving ? null : _save,
                ),
              ],
            ),
          ),
        ],
      ),
    );

    return LayoutBuilder(
      builder: (context, box) {
        // A 9:16 card, as large as fits (phones: the whole area).
        final side = desktop ? 2 * (Space.x4 + Space.xl) : 0.0;
        var h = box.maxHeight;
        var w = h * 9 / 16;
        if (w > box.maxWidth - side) {
          w = box.maxWidth - side;
          if (desktop) h = w * 16 / 9;
        }
        Widget arrow(IconData icon, String tip, VoidCallback? onPressed) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.xl),
          child: CircleIconButton(icon: icon, tooltip: tip, filled: true, onPressed: onPressed),
        );
        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (desktop) arrow(Icons.chevron_left_rounded, 'Previous', _index > 0 ? _previous : null),
            SizedBox(
              width: w,
              height: h,
              child: DecoratedBox(
                decoration: BoxDecoration(borderRadius: Radii.circular(Radii.xl), boxShadow: Elevation.floating),
                child: story,
              ),
            ),
            if (desktop) arrow(Icons.chevron_right_rounded, 'Next', _index < cards.length - 1 ? _next : null),
          ],
        );
      },
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress({required this.count, required this.index, required this.timer});
  final int count;
  final int index;
  final Animation<double> timer;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: timer,
    builder: (context, _) => Row(
      children: [
        for (var i = 0; i < count; i++) ...[
          if (i > 0) const SizedBox(width: Space.xs),
          Expanded(
            child: ClipRRect(
              borderRadius: Radii.circular(Radii.pill),
              child: LinearProgressIndicator(
                value: i < index ? 1 : (i == index ? timer.value : 0),
                minHeight: 3,
                color: Colors.white,
                backgroundColor: Colors.white.withValues(alpha: 0.28),
              ),
            ),
          ),
        ],
      ],
    ),
  );
}
