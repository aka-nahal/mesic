// Lyrics: the provider, the synced-line logic, and the view used by the lyrics screen and the
// now-playing panels. Synced lyrics follow the song (the current line is lit and kept in
// view; tap a line to jump there); plain lyrics are shown as text; none gets a calm empty
// state.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api/api_error.dart';
import '../../core/auth/session.dart';
import '../../core/local/local_library.dart';
import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/visualizer/playback_clock.dart';
import '../../core/widgets/widgets.dart';
import '../local/local_actions.dart' show findLyricsOnline, importLyricsFile;

/// Lyrics of a track; null when there are none (404). Kept for a few minutes once loaded.
final lyricsProvider = FutureProvider.autoDispose.family<Lyrics?, Id>((ref, id) async {
  Lyrics? l;
  if (isLocalId(id)) {
    // A song on this device: its tags, an .lrc next to it, or lyrics imported for it.
    l = await ref.read(localLibraryProvider.notifier).lyrics(id);
  } else {
    final api = ref.watch(apiProvider);
    try {
      l = await api.lyrics(id);
    } on NotFoundException {
      l = null;
    }
  }
  final link = ref.keepAlive();
  final timer = Timer(const Duration(minutes: 5), link.close);
  ref.onDispose(timer.cancel);
  if (l == null || l.lines.every((x) => x.text.trim().isEmpty)) return null;
  return l;
});

/// True when [l] has timestamps to follow.
bool isSynced(Lyrics l) => l.synced && l.lines.any((x) => x.timeMs != null);

/// Index of the line being sung at [position] (-1 before the first line). [lead] lights a
/// line slightly early, which reads as on time.
int activeLineIndex(List<LyricLine> lines, Duration position, {Duration lead = const Duration(milliseconds: 250)}) {
  final at = position.inMilliseconds + lead.inMilliseconds;
  var lo = 0;
  var hi = lines.length - 1;
  var found = -1;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    final t = lines[mid].timeMs;
    if (t == null || t <= at) {
      found = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  // Lines without a time before the first timed one don't count as "being sung".
  while (found >= 0 && lines[found].timeMs == null) {
    found--;
  }
  return found;
}

/// The lyrics of [track]. [size] sets the line size; [padding] the scroll padding. [stage]: the
/// full-screen look (other lines at 40 %, a slow scroll, no coloured glow). [centered]: lines
/// centred in the view (the full-screen lyrics focus).
class LyricsView extends ConsumerWidget {
  const LyricsView({
    super.key,
    required this.track,
    this.fontSize = 26,
    this.padding = const EdgeInsets.symmetric(horizontal: Space.xxl, vertical: Space.x4),
    this.showSource = true,
    this.stage = false,
    this.centered = false,
  });

  final Track track;
  final double fontSize;
  final EdgeInsets padding;
  final bool showSource;
  final bool stage;
  final bool centered;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = ref.watch(lyricsProvider(track.id));
    return AnimatedSwitcher(
      duration: Motion.medium,
      child: value.when(
        skipLoadingOnRefresh: false,
        loading: () => _LyricsSkeleton(key: const ValueKey('loading'), fontSize: fontSize, padding: padding),
        error: (e, _) => Center(
          key: const ValueKey('error'),
          child: ErrorState(error: e, compact: true, onRetry: () => ref.invalidate(lyricsProvider(track.id))),
        ),
        data: (l) => l == null
            ? _NoLyrics(key: ValueKey('none${track.id}'), track: track)
            : isSynced(l)
            ? _SyncedLyrics(
                key: ValueKey('synced${track.id}'),
                lyrics: l,
                fontSize: fontSize,
                padding: padding,
                showSource: showSource,
                stage: stage,
                centered: centered,
              )
            : _PlainLyrics(
                key: ValueKey('plain${track.id}'),
                lyrics: l,
                fontSize: fontSize,
                padding: padding,
                showSource: showSource,
                centered: centered,
              ),
      ),
    );
  }
}

String _sourceLabel(String s) => switch (s) {
  'embedded' => 'Lyrics from the file’s tags',
  'imported' => 'Lyrics you imported',
  'sidecar' => 'Lyrics from an .lrc file next to the song',
  'lrclib' => 'Lyrics from LRCLIB',
  '' => 'Lyrics',
  _ => 'Lyrics from $s',
};

/// Fades the top and bottom edges of a scrolling column.
Widget _edgeFade(Widget child) => ShaderMask(
  blendMode: BlendMode.dstIn,
  shaderCallback: (r) => const LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Colors.transparent, Colors.black, Colors.black, Colors.transparent],
    stops: [0, 0.1, 0.88, 1],
  ).createShader(r),
  child: child,
);

/// When a synced line ends: where the next one starts (the last line holds for 6 s).
int _lineEndMs(List<LyricLine> lines, int i) {
  for (var j = i + 1; j < lines.length; j++) {
    final t = lines[j].timeMs;
    if (t != null) return t;
  }
  return (lines[i].timeMs ?? 0) + 6000;
}

/// How far (0..1) [position] ms is through the span from [start] to [end] ms.
double spanProgress(double position, int start, int end) =>
    end <= start ? (position >= start ? 1 : 0) : ((position - start) / (end - start)).clamp(0.0, 1.0);

/// A synced view's lines: a gap of more than [introGap] before the first line gets a leading
/// instrumental line (shown as dots filling up to the first words).
List<LyricLine> displayLines(List<LyricLine> lines, {int introGap = 4000}) {
  final first = lines.where((l) => l.timeMs != null).firstOrNull?.timeMs;
  if (first == null || first < introGap) return lines;
  return [const LyricLine(timeMs: 0, text: ''), ...lines];
}

class _SyncedLyrics extends ConsumerStatefulWidget {
  const _SyncedLyrics({
    super.key,
    required this.lyrics,
    required this.fontSize,
    required this.padding,
    required this.showSource,
    this.stage = false,
    this.centered = false,
  });
  final Lyrics lyrics;
  final double fontSize;
  final EdgeInsets padding;
  final bool showSource;
  final bool stage;
  final bool centered;

  @override
  ConsumerState<_SyncedLyrics> createState() => _SyncedLyricsState();
}

/// Follows the song frame by frame: the player's position reports (about 5 a second) go
/// through a [PlaybackClock] so the active line, the word fill and the scroll move smoothly
/// in between. The scroll is a critically damped spring towards the active line, so a new
/// target mid-glide bends the motion instead of restarting it.
class _SyncedLyricsState extends ConsumerState<_SyncedLyrics> with SingleTickerProviderStateMixin {
  final _scroll = ScrollController();
  late List<LyricLine> _lines = displayLines(widget.lyrics.lines);
  late List<GlobalKey> _keys = [for (final _ in _lines) GlobalKey()];
  final _clock = PlaybackClock();
  late final Ticker _ticker = createTicker(_tick);

  /// Song position in ms, every frame (the word fill and interlude dots listen to it).
  final _position = ValueNotifier<double>(0);
  int _active = -1;
  bool _playing = false;

  // The scroll spring.
  double _velocity = 0;
  Duration? _lastTick;
  bool _snapNext = true;

  /// The user scrolled by hand: stop following for a while.
  DateTime? _manualAt;
  bool _following = true;
  Timer? _resume;

  /// Lights a line slightly early, which reads as on time.
  static const _leadMs = 180;

  @override
  void initState() {
    super.initState();
    final p = ref.read(playerPositionProvider);
    _playing = ref.read(playerProvider).playing;
    _clock.update(p.position, playing: _playing, duration: p.duration);
    _advance();
    _ticker.start();
  }

  @override
  void didUpdateWidget(covariant _SyncedLyrics old) {
    super.didUpdateWidget(old);
    if (!identical(old.lyrics, widget.lyrics)) {
      _lines = displayLines(widget.lyrics.lines);
      _keys = [for (final _ in _lines) GlobalKey()];
      _snapNext = true;
      _advance();
    }
  }

  @override
  void dispose() {
    _resume?.cancel();
    _ticker.dispose();
    _position.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool get _reduceMotion => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  void _wake() {
    if (!_ticker.isActive) {
      _lastTick = null;
      _ticker.start();
    }
  }

  /// Moves [_position] and [_active] to the clock.
  void _advance() {
    final ms = _clock.now() * 1000;
    _position.value = ms;
    final i = activeLineIndex(
      _lines,
      Duration(milliseconds: ms.round()),
      lead: const Duration(milliseconds: _leadMs),
    );
    if (i != _active) {
      if (mounted) {
        setState(() => _active = i);
      } else {
        _active = i;
      }
    }
  }

  void _tick(Duration now) {
    final last = _lastTick;
    _lastTick = now;
    final dt = last == null ? 0.0 : ((now - last).inMicroseconds / 1e6).clamp(0.0, 0.1);
    _advance();
    final settled = _stepScroll(dt);
    // Paused with the lines at rest: nothing to draw until the player moves again.
    if (!_playing && settled) _ticker.stop();
  }

  /// One step of the scroll spring; true when it is at rest.
  bool _stepScroll(double dt) {
    if (!_following || !_scroll.hasClients) return true;
    final target = _targetOffset();
    if (target == null) return true;
    final pos = _scroll.position;
    var x = pos.pixels;
    if (_snapNext || _reduceMotion) {
      _snapNext = false;
      _velocity = 0;
      if ((target - x).abs() > 0.5) _scroll.jumpTo(target);
      return true;
    }
    // Critically damped: no overshoot; the stage drifts more slowly.
    final omega = widget.stage ? 5.0 : 7.0;
    var left = dt;
    while (left > 0) {
      final h = left > 1 / 120 ? 1 / 120 : left;
      final a = omega * omega * (target - x) - 2 * omega * _velocity;
      _velocity += a * h;
      x += _velocity * h;
      left -= h;
    }
    if ((target - x).abs() < 0.5 && _velocity.abs() < 4) {
      x = target;
      _velocity = 0;
    }
    x = x.clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if ((x - pos.pixels).abs() > 0.01) _scroll.jumpTo(x);
    return x == target && _velocity == 0;
  }

  /// The scroll offset that puts the active line a little above the middle.
  double? _targetOffset() {
    final ctx = _keys[_active < 0 ? 0 : _active].currentContext;
    final box = ctx?.findRenderObject();
    if (box == null || !box.attached) return null;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return null;
    final pos = _scroll.position;
    return viewport.getOffsetToReveal(box, 0.38).offset.clamp(pos.minScrollExtent, pos.maxScrollExtent);
  }

  void _userScrolled() {
    _manualAt = DateTime.now();
    _resume?.cancel();
    _velocity = 0;
    if (_following) setState(() => _following = false);
    _resume = Timer(const Duration(seconds: 6), () {
      if (mounted && _manualAt != null) _resumeFollowing();
    });
  }

  void _resumeFollowing() {
    _resume?.cancel();
    _manualAt = null;
    _velocity = 0;
    setState(() => _following = true);
    _wake();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(playerPositionProvider, (_, p) {
      _clock.update(p.position, playing: _playing, duration: p.duration);
      _wake();
    });
    ref.listen(playerProvider.select((s) => s.playing), (_, playing) {
      _playing = playing;
      final p = ref.read(playerPositionProvider);
      _clock.update(p.position, playing: playing, duration: p.duration);
      _wake();
    });
    final lines = _lines;
    final active = _active;
    final c = context.colors;
    final t = context.text;
    final base = t.headline.copyWith(fontSize: widget.fontSize, fontWeight: FontWeight.w800, height: 1.25);
    return Stack(
      fit: StackFit.expand,
      children: [
        NotificationListener<ScrollStartNotification>(
          onNotification: (n) {
            if (n.dragDetails != null) _userScrolled();
            return false;
          },
          child: _edgeFade(
            SingleChildScrollView(
              controller: _scroll,
              padding: widget.padding.copyWith(bottom: widget.padding.bottom + 160),
              child: Column(
                crossAxisAlignment: widget.centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < lines.length; i++)
                    _LyricLine(
                      key: _keys[i],
                      line: lines[i],
                      endMs: _lineEndMs(lines, i),
                      position: _position,
                      state: i == active ? _LineState.active : (i < active ? _LineState.past : _LineState.future),
                      distance: active < 0 ? i + 1 : (i - active).abs(),
                      style: base,
                      stage: widget.stage,
                      centered: widget.centered,
                      onTap: lines[i].timeMs == null
                          ? null
                          : () {
                              final at = Duration(milliseconds: lines[i].timeMs!);
                              ref.read(playerProvider.notifier).seek(at);
                              _clock.update(at, playing: _playing);
                              _advance();
                              if (!_following) _resumeFollowing();
                              _wake();
                            },
                    ),
                  if (widget.showSource) ...[
                    const SizedBox(height: Space.x4),
                    Text(_sourceLabel(widget.lyrics.source), style: t.caption.copyWith(color: c.textTertiary)),
                  ],
                ],
              ),
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: Space.lg,
          child: Center(
            child: AnimatedSlide(
              offset: _following ? const Offset(0, 2) : Offset.zero,
              duration: Motion.medium,
              curve: Motion.emphasized,
              child: AnimatedOpacity(
                opacity: _following ? 0 : 1,
                duration: Motion.fast,
                child: IgnorePointer(
                  ignoring: _following,
                  child: MesicButton.tonal(
                    label: 'Back to the current line',
                    icon: Icons.my_location_rounded,
                    onPressed: _resumeFollowing,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

enum _LineState { past, active, future }

class _LyricLine extends StatelessWidget {
  const _LyricLine({
    super.key,
    required this.line,
    required this.endMs,
    required this.position,
    required this.state,
    required this.distance,
    required this.style,
    this.onTap,
    this.stage = false,
    this.centered = false,
  });
  final LyricLine line;
  final int endMs;
  final ValueListenable<double> position;
  final _LineState state;

  /// Lines from the active one (it is 0): further lines fade a little more.
  final int distance;
  final TextStyle style;
  final VoidCallback? onTap;
  final bool stage;
  final bool centered;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final active = state == _LineState.active;
    // Lines further from the one being sung recede a little, so the eye stays on it.
    final depth = (1 - 0.08 * (distance - 1)).clamp(0.6, 1.0);
    final color = switch (state) {
      _LineState.active => c.textPrimary,
      _ when stage => c.textPrimary.withValues(alpha: 0.4 * depth),
      _LineState.past => c.textPrimary.withValues(alpha: 0.34 * depth),
      _LineState.future => c.textPrimary.withValues(alpha: 0.5 * depth),
    };
    final align = centered ? TextAlign.center : TextAlign.start;
    final instrumental = line.text.trim().isEmpty;
    Widget text;
    if (instrumental) {
      text = _InterludeDots(
        position: position,
        startMs: line.timeMs ?? 0,
        endMs: endMs,
        active: active,
        size: style.fontSize ?? 26,
        color: c.textPrimary,
      );
    } else if (active && line.wordSynced && !(MediaQuery.maybeDisableAnimationsOf(context) ?? false)) {
      text = _WordFill(
        line: line,
        endMs: endMs,
        position: position,
        dim: c.textPrimary.withValues(alpha: 0.42),
        align: align,
      );
    } else {
      text = Text(line.text, textAlign: align);
    }
    return Pressable(
      onTap: onTap,
      scale: 0.98,
      borderRadius: Radii.circular(Radii.sm),
      semanticLabel: onTap == null ? null : (instrumental ? 'Play from here' : 'Play from "${line.text}"'),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.sm, horizontal: Space.xs),
        child: AnimatedScale(
          scale: active ? 1 : 0.94,
          alignment: centered ? Alignment.center : Alignment.centerLeft,
          duration: Motion.slow,
          curve: Motion.soft,
          child: AnimatedDefaultTextStyle(
            duration: Motion.slow,
            curve: Motion.soft,
            style: style.copyWith(
              color: color,
              shadows: !active
                  ? const []
                  : stage
                  ? [Shadow(color: Colors.black.withValues(alpha: 0.5), blurRadius: 20)]
                  : [Shadow(color: c.accent.withValues(alpha: 0.45), blurRadius: 24)],
            ),
            child: text,
          ),
        ),
      ),
    );
  }
}

/// The line being sung, word by word: each word brightens from [dim] as it is sung.
class _WordFill extends StatelessWidget {
  const _WordFill({
    required this.line,
    required this.endMs,
    required this.position,
    required this.dim,
    required this.align,
  });
  final LyricLine line;
  final int endMs;
  final ValueListenable<double> position;
  final Color dim;
  final TextAlign align;

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style;
    final full = style.color ?? Colors.white;
    final words = line.words;
    return ValueListenableBuilder<double>(
      valueListenable: position,
      builder: (context, ms, _) {
        final at = ms + _SyncedLyricsState._leadMs;
        return Text.rich(
          TextSpan(
            children: [
              for (var i = 0; i < words.length; i++)
                TextSpan(
                  text: words[i].text,
                  style: TextStyle(
                    color: Color.lerp(
                      dim,
                      full,
                      Curves.easeOut.transform(
                        spanProgress(
                          at,
                          words[i].timeMs,
                          // A word lights up over its own length, at most 600 ms.
                          math.min(i + 1 < words.length ? words[i + 1].timeMs : endMs, words[i].timeMs + 600),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          textAlign: align,
        );
      },
    );
  }
}

/// An instrumental stretch: three dots that fill one after another until the next line, and
/// breathe while they wait.
class _InterludeDots extends StatelessWidget {
  const _InterludeDots({
    required this.position,
    required this.startMs,
    required this.endMs,
    required this.active,
    required this.size,
    required this.color,
  });
  final ValueListenable<double> position;
  final int startMs;
  final int endMs;
  final bool active;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final dot = size * 0.34;
    Widget dots(double progress, double breath) => SizedBox(
      height: size * 1.25,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < 3; i++)
            Padding(
              padding: EdgeInsets.only(right: i < 2 ? dot * 0.7 : 0),
              child: Transform.scale(
                scale: 1 + 0.12 * breath,
                child: Container(
                  width: dot,
                  height: dot,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: color.withValues(alpha: 0.25 + 0.75 * ((progress * 3 - i).clamp(0.0, 1.0))),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    if (!active) return Opacity(opacity: 0.5, child: dots(0, 0));
    return ValueListenableBuilder<double>(
      valueListenable: position,
      builder: (context, ms, _) {
        final p = spanProgress(ms, startMs, endMs);
        final breath = 0.5 + 0.5 * math.sin(ms / 1000 * math.pi * 1.2);
        return Semantics(label: 'Instrumental', child: dots(p, breath));
      },
    );
  }
}

class _PlainLyrics extends StatelessWidget {
  const _PlainLyrics({
    super.key,
    required this.lyrics,
    required this.fontSize,
    required this.padding,
    required this.showSource,
    this.centered = false,
  });
  final Lyrics lyrics;
  final double fontSize;
  final EdgeInsets padding;
  final bool showSource;
  final bool centered;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return _edgeFade(
      SingleChildScrollView(
        padding: padding.copyWith(bottom: padding.bottom + 80),
        child: Column(
          crossAxisAlignment: centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: centered ? MainAxisSize.min : MainAxisSize.max,
              children: [
                Icon(Icons.notes_rounded, size: 16, color: c.textTertiary),
                const SizedBox(width: Space.sm),
                Text("THESE LYRICS AREN'T SYNCED", style: t.overline.copyWith(color: c.textTertiary)),
              ],
            ),
            const SizedBox(height: Space.lg),
            for (final l in lyrics.lines)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Text(
                  l.text.trim().isEmpty ? ' ' : l.text,
                  textAlign: centered ? TextAlign.center : TextAlign.start,
                  style: t.titleLarge.copyWith(
                    fontSize: fontSize * 0.78,
                    fontWeight: FontWeight.w700,
                    height: 1.35,
                    color: c.textPrimary.withValues(alpha: 0.86),
                  ),
                ),
              ),
            if (showSource) ...[
              const SizedBox(height: Space.x4),
              Text(_sourceLabel(lyrics.source), style: t.caption.copyWith(color: c.textTertiary)),
            ],
          ],
        ),
      ),
    );
  }
}

class _NoLyrics extends ConsumerWidget {
  const _NoLyrics({super.key, required this.track});
  final Track track;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final local = isLocalId(track.id);
    final c = context.colors;
    final t = context.text;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(Space.xxl),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: Brand.signature,
                  boxShadow: Elevation.card(c.accent),
                ),
                child: const Icon(Icons.music_note_rounded, size: 34, color: Colors.white),
              ),
              const SizedBox(height: Space.xl),
              Text('Just listen to this one', style: t.titleLarge, textAlign: TextAlign.center),
              const SizedBox(height: Space.sm),
              Text(
                local
                    ? 'There are no lyrics in “${track.title}” yet. Import an .lrc file or look them up '
                          'online and they show up here, line by line.'
                    : 'There are no lyrics for “${track.title}” yet. Embed them in the file’s tags or put an '
                          '.lrc file next to it and they show up here, line by line.',
                style: t.bodySmall,
                textAlign: TextAlign.center,
              ),
              if (local) ...[
                const SizedBox(height: Space.lg),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: Space.sm,
                  runSpacing: Space.sm,
                  children: [
                    MesicButton.tonal(
                      label: 'Find online',
                      icon: Icons.travel_explore_rounded,
                      onPressed: () => findLyricsOnline(context, ref, track),
                    ),
                    MesicButton.ghost(
                      label: 'Import file',
                      icon: Icons.file_open_rounded,
                      onPressed: () => importLyricsFile(context, ref, track),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _LyricsSkeleton extends StatelessWidget {
  const _LyricsSkeleton({super.key, required this.fontSize, required this.padding});
  final double fontSize;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    const widths = [0.72, 0.55, 0.83, 0.6, 0.7, 0.45, 0.66];
    return Padding(
      padding: padding,
      child: Shimmer(
        child: LayoutBuilder(
          builder: (context, box) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final w in widths)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: Space.sm),
                  child: SkeletonBox(width: box.maxWidth * w, height: fontSize * 0.9, radius: Radii.sm),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
