// Lyrics: the provider, the synced-line logic, and the view used by the lyrics screen and the
// now-playing panels. Synced lyrics follow the song (the current line is lit and kept in
// view; tap a line to jump there); plain lyrics are shown as text; none gets a calm empty
// state.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api/api_error.dart';
import '../../core/auth/session.dart';
import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';

/// Lyrics of a track; null when there are none (404). Kept for a few minutes once loaded.
final lyricsProvider = FutureProvider.autoDispose.family<Lyrics?, Id>((ref, id) async {
  final api = ref.watch(apiProvider);
  Lyrics? l;
  try {
    l = await api.lyrics(id);
  } on NotFoundException {
    l = null;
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

class _SyncedLyricsState extends ConsumerState<_SyncedLyrics> {
  final _scroll = ScrollController();
  late final List<GlobalKey> _keys = [for (final _ in widget.lyrics.lines) GlobalKey()];

  /// The user scrolled by hand: stop following for a while.
  DateTime? _manualAt;
  bool _following = true;
  Timer? _resume;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _follow(animate: false));
  }

  @override
  void dispose() {
    _resume?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  int get _active => activeLineIndex(widget.lyrics.lines, ref.read(playerPositionProvider).position);

  void _follow({bool animate = true}) {
    if (!mounted || !_following) return;
    final i = _active;
    final ctx = _keys[i < 0 ? 0 : i].currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      alignment: 0.38,
      duration: animate && !MediaQuery.disableAnimationsOf(context)
          ? (widget.stage ? Motion.slow * 1.6 : Motion.slow)
          : Duration.zero,
      curve: Motion.emphasized,
    );
  }

  void _userScrolled() {
    _manualAt = DateTime.now();
    _resume?.cancel();
    if (_following) setState(() => _following = false);
    _resume = Timer(const Duration(seconds: 6), () {
      if (mounted && _manualAt != null) _resumeFollowing();
    });
  }

  void _resumeFollowing() {
    _resume?.cancel();
    _manualAt = null;
    setState(() => _following = true);
    _follow();
  }

  @override
  Widget build(BuildContext context) {
    final lines = widget.lyrics.lines;
    final active = ref.watch(playerPositionProvider.select((p) => activeLineIndex(lines, p.position)));
    ref.listen(playerPositionProvider.select((p) => activeLineIndex(lines, p.position)), (_, _) => _follow());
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
                      text: lines[i].text.trim().isEmpty ? '♪' : lines[i].text,
                      state: i == active ? _LineState.active : (i < active ? _LineState.past : _LineState.future),
                      style: base,
                      stage: widget.stage,
                      centered: widget.centered,
                      onTap: lines[i].timeMs == null
                          ? null
                          : () {
                              ref.read(playerProvider.notifier).seek(Duration(milliseconds: lines[i].timeMs!));
                              if (!_following) _resumeFollowing();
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
    required this.text,
    required this.state,
    required this.style,
    this.onTap,
    this.stage = false,
    this.centered = false,
  });
  final String text;
  final _LineState state;
  final TextStyle style;
  final VoidCallback? onTap;
  final bool stage;
  final bool centered;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final color = switch (state) {
      _LineState.active => c.textPrimary,
      _ when stage => c.textPrimary.withValues(alpha: 0.4),
      _LineState.past => c.textPrimary.withValues(alpha: 0.34),
      _LineState.future => c.textPrimary.withValues(alpha: 0.5),
    };
    return Pressable(
      onTap: onTap,
      scale: 0.98,
      borderRadius: Radii.circular(Radii.sm),
      semanticLabel: onTap == null ? null : 'Play from "$text"',
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.sm, horizontal: Space.xs),
        child: AnimatedScale(
          scale: state == _LineState.active ? 1 : 0.94,
          alignment: centered ? Alignment.center : Alignment.centerLeft,
          duration: Motion.medium,
          curve: Motion.emphasized,
          child: AnimatedDefaultTextStyle(
            duration: Motion.medium,
            curve: Motion.soft,
            style: style.copyWith(
              color: color,
              shadows: state != _LineState.active
                  ? const []
                  : stage
                  ? [Shadow(color: Colors.black.withValues(alpha: 0.5), blurRadius: 20)]
                  : [Shadow(color: c.accent.withValues(alpha: 0.45), blurRadius: 24)],
            ),
            child: Text(text, textAlign: centered ? TextAlign.center : TextAlign.start),
          ),
        ),
      ),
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

class _NoLyrics extends StatelessWidget {
  const _NoLyrics({super.key, required this.track});
  final Track track;

  @override
  Widget build(BuildContext context) {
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
                'There are no lyrics for “${track.title}” yet. Embed them in the file’s tags or put an '
                '.lrc file next to it and they show up here, line by line.',
                style: t.bodySmall,
                textAlign: TextAlign.center,
              ),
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
