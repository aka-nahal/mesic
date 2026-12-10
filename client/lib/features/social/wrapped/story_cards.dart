// The Wrapped story cards. Each is a full-bleed, always-dark "moment" (brand gradient or the
// top artist's/song's artwork palette) whose content animates in when the card is shown.
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/models.dart';
import '../../../core/player/player_providers.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/palette.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/widgets.dart';
import 'wrapped_state.dart';

/// Text on the story cards (always on dark surfaces).
const _ink = Colors.white;
Color _inkSoft([double a = 0.78]) => Colors.white.withValues(alpha: a);

/// Fades and lifts [child] in once [active] turns true, after [delay].
class Reveal extends StatefulWidget {
  const Reveal({super.key, required this.active, required this.child, this.delay = Duration.zero, this.dy = 24});
  final bool active;
  final Widget child;
  final Duration delay;
  final double dy;

  @override
  State<Reveal> createState() => _RevealState();
}

class _RevealState extends State<Reveal> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: Motion.slow * 1.6);
  late final Animation<double> _a = CurvedAnimation(parent: _c, curve: Motion.soft);

  @override
  void initState() {
    super.initState();
    if (widget.active) _start();
  }

  @override
  void didUpdateWidget(Reveal old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) _start();
    if (!widget.active && old.active) _c.value = 0;
  }

  Future<void> _start() async {
    _c.value = 0;
    if (widget.delay > Duration.zero) await Future<void>.delayed(widget.delay);
    if (mounted && widget.active) await _c.forward();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _a,
    builder: (context, child) => Opacity(
      opacity: _a.value,
      child: Transform.translate(offset: Offset(0, (1 - _a.value) * widget.dy), child: child),
    ),
    child: widget.child,
  );
}

/// Counts from 0 to [value] when [active].
class CountUp extends StatelessWidget {
  const CountUp({super.key, required this.value, required this.active, required this.style});
  final int value;
  final bool active;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    key: ValueKey(active),
    tween: Tween(begin: 0, end: active ? value.toDouble() : 0),
    duration: const Duration(milliseconds: 1600),
    curve: Curves.easeOutCubic,
    builder: (context, v, _) => Text(_thousands(v.round()), style: style),
  );
}

/// "1 play", "12 plays", "1,204 plays".
String playsText(int n) => '${_thousands(n)} ${n == 1 ? 'play' : 'plays'}';

String _thousands(int n) {
  final s = n.toString();
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return b.toString();
}

/// A dark gradient surface; [coverId] tints it with the artwork's palette.
class StorySurface extends ConsumerWidget {
  const StorySurface({super.key, this.coverId, this.colors, required this.child});
  final String? coverId;
  final List<Color>? colors;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    var cs = colors;
    if (cs == null && coverId != null) {
      final p = ref.watch(artworkPaletteProvider(coverId)).value ?? ArtworkPalette.brand;
      cs = [p.glow(Brightness.dark), p.backdrop(Brightness.dark), p.backdropDeep(Brightness.dark)];
    }
    cs ??= Brand.signature.colors;
    return AnimatedContainer(
      duration: Motion.colour,
      decoration: BoxDecoration(
        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: cs),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Big soft shapes for depth.
          Positioned(right: -120, top: -80, child: _Blob(size: 320, color: _inkSoft(0.08))),
          Positioned(left: -100, bottom: -120, child: _Blob(size: 280, color: Colors.black.withValues(alpha: 0.18))),
          child,
        ],
      ),
    );
  }
}

class _Blob extends StatelessWidget {
  const _Blob({required this.size, required this.color});
  final double size;
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(shape: BoxShape.circle, color: color),
  );
}

class _CardBody extends StatelessWidget {
  const _CardBody({required this.children, this.center = false});
  final List<Widget> children;
  final bool center;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(Space.xxl, Space.x5, Space.xxl, Space.x3),
    child: Column(
      mainAxisAlignment: center ? MainAxisAlignment.center : MainAxisAlignment.start,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    ),
  );
}

Widget _overline(BuildContext context, String s) =>
    Text(s.toUpperCase(), style: context.text.overline.copyWith(color: _inkSoft(0.75), letterSpacing: 2));

TextStyle _big(BuildContext context, [double size = 44]) => context.text.display.copyWith(
  fontSize: size,
  color: _ink,
  fontWeight: FontWeight.w900,
  letterSpacing: -size * 0.03,
  height: 1.02,
);

// ---------------------------------------------------------------------------------------------

class IntroCard extends StatelessWidget {
  const IntroCard({super.key, required this.w, required this.period, required this.active});
  final Wrapped w;
  final WrappedPeriod period;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    return StorySurface(
      child: _CardBody(
        center: true,
        children: [
          Reveal(
            active: active,
            child: const MesicLogo(size: 40, color: _ink),
          ),
          const SizedBox(height: Space.x3),
          Reveal(
            active: active,
            delay: const Duration(milliseconds: 150),
            child: _overline(context, period.month == null ? 'Your year in music' : 'Your month in music'),
          ),
          const SizedBox(height: Space.sm),
          Reveal(
            active: active,
            delay: const Duration(milliseconds: 300),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                period.month == null ? '${period.year}' : monthNames[period.month! - 1],
                style: _big(context, 120),
              ),
            ),
          ),
          if (period.month != null)
            Reveal(
              active: active,
              delay: const Duration(milliseconds: 350),
              child: Text('${period.year}', style: _big(context, 40).copyWith(color: _inkSoft())),
            ),
          const SizedBox(height: Space.xl),
          Reveal(
            active: active,
            delay: const Duration(milliseconds: 600),
            child: Text(
              'Wrapped. Tap or swipe to see what you played.',
              style: t.body.copyWith(color: _inkSoft(), fontSize: 17),
            ),
          ),
        ],
      ),
    );
  }
}

class MinutesCard extends StatelessWidget {
  const MinutesCard({super.key, required this.w, required this.active});
  final Wrapped w;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    final time = listeningTime(w.minutesListened);
    return StorySurface(
      colors: [Brand.violet, Brand.signature.colors.last, Colors.black],
      child: _CardBody(
        center: true,
        children: [
          Reveal(active: active, child: _overline(context, 'You listened for')),
          const SizedBox(height: Space.sm),
          Reveal(
            active: active,
            delay: const Duration(milliseconds: 150),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: CountUp(value: int.parse(time.value), active: active, style: _big(context, 128)),
            ),
          ),
          Reveal(
            active: active,
            delay: const Duration(milliseconds: 250),
            child: Text(time.unit, style: _big(context, 40).copyWith(color: Brand.pinkSoft)),
          ),
          const SizedBox(height: Space.xl),
          Reveal(
            active: active,
            delay: const Duration(milliseconds: 900),
            child: Text(minutesQuip(w.minutesListened), style: t.title.copyWith(color: _ink, fontSize: 19)),
          ),
          const SizedBox(height: Space.x3),
          Reveal(
            active: active,
            delay: const Duration(milliseconds: 1100),
            child: Wrap(
              spacing: Space.x3,
              runSpacing: Space.lg,
              children: [
                _MiniStat(value: w.totalPlays, label: w.totalPlays == 1 ? 'play' : 'plays'),
                _MiniStat(value: w.daysActive, label: w.daysActive == 1 ? 'day with music' : 'days with music'),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniStat extends StatelessWidget {
  const _MiniStat({required this.value, required this.label});
  final int value;
  final String label;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(_thousands(value), style: _big(context, 36)),
      Text(label, style: context.text.label.copyWith(color: _inkSoft())),
    ],
  );
}

class TopArtistCard extends StatelessWidget {
  const TopArtistCard({super.key, required this.w, required this.active});
  final Wrapped w;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    final top = w.topArtists.first;
    final rest = w.topArtists.skip(1).take(4).toList();
    return LayoutBuilder(
      builder: (context, box) {
        final art = (box.maxHeight * 0.3).clamp(120.0, 240.0);
        return StorySurface(
          coverId: top.coverId,
          child: _CardBody(
            children: [
              Reveal(active: active, child: _overline(context, 'Your top artist')),
              const SizedBox(height: Space.xl),
              Center(
                child: Reveal(
                  active: active,
                  delay: const Duration(milliseconds: 150),
                  dy: 0,
                  child: _Spin(
                    active: active,
                    child: Artwork(coverId: top.coverId, size: art, circle: true, seed: top.name, shadow: true),
                  ),
                ),
              ),
              const SizedBox(height: Space.xl),
              Reveal(
                active: active,
                delay: const Duration(milliseconds: 350),
                child: Text(top.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: _big(context, 40)),
              ),
              const SizedBox(height: Space.xs),
              Reveal(
                active: active,
                delay: const Duration(milliseconds: 450),
                child: Text(
                  '${playsText(top.plays)} · ${listeningTime(top.minutes).value} ${listeningTime(top.minutes).unit}',
                  style: t.body.copyWith(color: _inkSoft()),
                ),
              ),
              const Spacer(),
              for (final (i, a) in rest.indexed)
                Reveal(
                  active: active,
                  delay: Duration(milliseconds: 700 + i * 120),
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: Space.sm),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 28,
                          child: Text(
                            '${i + 2}',
                            style: t.title.copyWith(color: _inkSoft(0.6), fontWeight: FontWeight.w900),
                          ),
                        ),
                        Artwork(coverId: a.coverId, size: 36, circle: true, seed: a.name),
                        const SizedBox(width: Space.md),
                        Expanded(
                          child: Text(
                            a.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.bodyStrong.copyWith(color: _ink),
                          ),
                        ),
                        Text(playsText(a.plays), style: t.label.copyWith(color: _inkSoft())),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// A slow record-like turn while the card is shown.
class _Spin extends StatefulWidget {
  const _Spin({required this.active, required this.child});
  final bool active;
  final Widget child;
  @override
  State<_Spin> createState() => _SpinState();
}

class _SpinState extends State<_Spin> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 6));

  @override
  void initState() {
    super.initState();
    if (widget.active) _c.forward(from: 0);
  }

  @override
  void didUpdateWidget(_Spin old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (context, child) => Transform.scale(
      scale: 0.9 + 0.1 * Curves.easeOutBack.transform(math.min(1, _c.value * 3)),
      child: Transform.rotate(angle: _c.value * 0.25, child: child),
    ),
    child: widget.child,
  );
}

class TopSongsCard extends ConsumerWidget {
  const TopSongsCard({super.key, required this.w, required this.active});
  final Wrapped w;
  final bool active;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.text;
    final songs = w.topTracks.take(5).toList();
    final first = songs.first.track;
    return StorySurface(
      coverId: first.coverId,
      child: _CardBody(
        children: [
          Reveal(active: active, child: _overline(context, 'Your top songs')),
          const SizedBox(height: Space.sm),
          Reveal(
            active: active,
            delay: const Duration(milliseconds: 100),
            child: Text('On repeat', style: _big(context, 44)),
          ),
          const SizedBox(height: Space.xl),
          for (final (i, s) in songs.indexed)
            Reveal(
              active: active,
              delay: Duration(milliseconds: 300 + i * 140),
              dy: 40,
              child: Padding(
                padding: const EdgeInsets.only(bottom: Space.md),
                child: Row(
                  children: [
                    SizedBox(
                      width: 34,
                      child: Text(
                        '${i + 1}',
                        style: _big(context, i == 0 ? 30 : 24).copyWith(color: i == 0 ? Brand.pinkSoft : _inkSoft(0.7)),
                      ),
                    ),
                    Artwork(
                      coverId: s.track.coverId,
                      size: i == 0 ? 64 : 48,
                      radius: Radii.artSmall,
                      seed: s.track.album,
                      shadow: i == 0,
                    ),
                    const SizedBox(width: Space.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            s.track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: (i == 0 ? t.title : t.bodyStrong).copyWith(color: _ink, fontWeight: FontWeight.w800),
                          ),
                          Text(
                            '${s.track.artist} · ${playsText(s.plays)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.caption.copyWith(color: _inkSoft()),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          const Spacer(),
          Reveal(
            active: active,
            delay: const Duration(milliseconds: 1200),
            child: MesicButton(
              label: 'Play your top songs',
              icon: Icons.play_arrow_rounded,
              variant: ButtonVariant.inverse,
              onPressed: () => ref.read(playerProvider.notifier).playTracks([for (final s in w.topTracks) s.track]),
            ),
          ),
        ],
      ),
    );
  }
}

class GenresCard extends StatelessWidget {
  const GenresCard({super.key, required this.w, required this.active});
  final Wrapped w;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    final genres = w.topGenres.take(5).toList();
    final max = genres.map((g) => g.plays).fold<int>(1, math.max);
    return StorySurface(
      colors: [Brand.pinkHot, Brand.pinkDeep, Brand.signature.colors.last],
      child: _CardBody(
        children: [
          Reveal(active: active, child: _overline(context, 'Your sound')),
          const SizedBox(height: Space.sm),
          Reveal(
            active: active,
            delay: const Duration(milliseconds: 100),
            child: Text(genres.first.genre, maxLines: 2, overflow: TextOverflow.ellipsis, style: _big(context, 52)),
          ),
          Reveal(
            active: active,
            delay: const Duration(milliseconds: 200),
            child: Text('was your top genre', style: t.title.copyWith(color: _inkSoft(), fontSize: 19)),
          ),
          const Spacer(),
          for (final (i, g) in genres.indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: Space.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          g.genre,
                          style: t.bodyStrong.copyWith(color: _ink),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text(playsText(g.plays), style: t.caption.copyWith(color: _inkSoft())),
                    ],
                  ),
                  const SizedBox(height: Space.xs),
                  TweenAnimationBuilder<double>(
                    key: ValueKey(active),
                    tween: Tween(begin: 0, end: active ? g.plays / max : 0),
                    duration: Duration(milliseconds: 900 + i * 180),
                    curve: Motion.soft,
                    builder: (context, v, _) => ClipRRect(
                      borderRadius: Radii.circular(Radii.pill),
                      child: LinearProgressIndicator(
                        value: v,
                        minHeight: 10,
                        color: _ink,
                        backgroundColor: _inkSoft(0.15),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class DiscoveryCard extends StatelessWidget {
  const DiscoveryCard({super.key, required this.w, required this.active});
  final Wrapped w;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    return StorySurface(
      colors: [Brand.signature.colors.last, Brand.violet, Brand.pink],
      child: _CardBody(
        center: true,
        children: [
          Reveal(active: active, child: _overline(context, 'You explored')),
          const SizedBox(height: Space.lg),
          Reveal(
            active: active,
            delay: const Duration(milliseconds: 150),
            child: CountUp(value: w.distinctTracks, active: active, style: _big(context, 96)),
          ),
          Reveal(
            active: active,
            delay: const Duration(milliseconds: 250),
            child: Text(w.distinctTracks == 1 ? 'different song' : 'different songs', style: _big(context, 30)),
          ),
          const SizedBox(height: Space.x3),
          Reveal(
            active: active,
            delay: const Duration(milliseconds: 600),
            child: CountUp(
              value: w.distinctArtists,
              active: active,
              style: _big(context, 72).copyWith(color: Brand.pinkSoft),
            ),
          ),
          Reveal(
            active: active,
            delay: const Duration(milliseconds: 700),
            child: Text(
              w.distinctArtists == 1 ? 'artist' : 'different artists',
              style: _big(context, 30).copyWith(color: Brand.pinkSoft),
            ),
          ),
          const SizedBox(height: Space.x3),
          Reveal(
            active: active,
            delay: const Duration(milliseconds: 1000),
            child: Text(
              w.distinctArtists >= 10 ? 'Curious ears. Keep digging.' : 'A loyal listener. Your favourites know it.',
              style: t.title.copyWith(color: _inkSoft(), fontSize: 19),
            ),
          ),
        ],
      ),
    );
  }
}

/// The shareable one-card summary.
class SummaryCard extends StatelessWidget {
  const SummaryCard({super.key, required this.w, required this.period, required this.active, this.username});
  final Wrapped w;
  final WrappedPeriod period;
  final bool active;
  final String? username;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    final artist = w.topArtists.firstOrNull;
    final song = w.topTracks.firstOrNull;
    final time = listeningTime(w.minutesListened);
    Widget block(String label, String value, {int delay = 0}) => Reveal(
      active: active,
      delay: Duration(milliseconds: delay),
      child: Padding(
        padding: const EdgeInsets.only(bottom: Space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _overline(context, label),
            const SizedBox(height: Space.xxs),
            Text(
              value,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: t.titleLarge.copyWith(color: _ink, fontWeight: FontWeight.w900),
            ),
          ],
        ),
      ),
    );
    return StorySurface(
      child: _CardBody(
        children: [
          Row(
            children: [
              const MesicLogo(size: 26, color: _ink),
              const SizedBox(width: Space.sm),
              Expanded(
                child: Text(
                  'WRAPPED ${period.label.toUpperCase()}',
                  style: t.overline.copyWith(color: _ink, letterSpacing: 2),
                ),
              ),
            ],
          ),
          const Spacer(),
          if (artist != null)
            Reveal(
              active: active,
              child: Row(
                children: [
                  Artwork(coverId: artist.coverId, size: 120, circle: true, seed: artist.name, shadow: true),
                  if (song != null) ...[
                    const SizedBox(width: Space.md),
                    Artwork(
                      coverId: song.track.coverId,
                      size: 120,
                      radius: Radii.artCard,
                      seed: song.track.album,
                      shadow: true,
                    ),
                  ],
                ],
              ),
            ),
          const SizedBox(height: Space.xl),
          if (artist != null) block('Top artist', artist.name, delay: 150),
          if (song != null) block('Top song', '${song.track.title} · ${song.track.artist}', delay: 250),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: block('Listened', '${time.value} ${time.unit}', delay: 350)),
              if (w.topGenres.isNotEmpty) Expanded(child: block('Top genre', w.topGenres.first.genre, delay: 450)),
            ],
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: block('Plays', _thousands(w.totalPlays), delay: 550)),
              Expanded(child: block('Artists', _thousands(w.distinctArtists), delay: 650)),
            ],
          ),
          const Spacer(flex: 2),
          if (username != null) Text('@$username', style: t.label.copyWith(color: _inkSoft(0.7))),
        ],
      ),
    );
  }
}
