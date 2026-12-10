// The session's "stage": the playing song's artwork with everyone in the room seated around
// it (presence, host star, who picked this song), reactions floating up from whoever sent
// them, the group timeline, transport and the reaction bar.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/auth/session.dart';
import '../../../core/models/models.dart';
import '../../../core/realtime/realtime_providers.dart';
import '../../../core/router/routes.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/util/format.dart';
import '../../../core/widgets/widgets.dart';
import '../widgets/member_avatar.dart';
import 'group_controller.dart';
import 'group_rules.dart';

class GroupStage extends ConsumerStatefulWidget {
  const GroupStage({super.key, required this.size});
  final double size;

  @override
  ConsumerState<GroupStage> createState() => _GroupStageState();
}

class _GroupStageState extends ConsumerState<GroupStage> with TickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(vsync: this, duration: const Duration(seconds: 24))
    ..repeat();

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  /// Seat of member [i] of [n] around the art (0 = top centre, clockwise).
  Offset _seat(int i, int n, double radius) {
    final a = -math.pi / 2 + (n <= 1 ? 0 : 2 * math.pi * i / n) + (n == 2 ? math.pi / 2 : 0);
    return Offset(math.cos(a) * radius, math.sin(a) * radius);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(groupProvider);
    final st = s.st;
    final c = context.colors;
    final size = widget.size;
    final members = st?.members ?? const <GroupMember>[];
    final track = s.nowTrack;
    final playing = st?.state == PlayState.playing;
    final art = size * 0.58;
    final radius = size * 0.43;
    final avatar = (size * 0.13).clamp(34.0, 58.0);
    final adder = st?.nowPlaying?.addedBy;
    final center = Offset(size / 2, size / 2);
    final seats = {for (final (i, m) in members.indexed) m.id: center + _seat(i, members.length, radius)};

    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // Halo + slowly turning ring.
          Positioned.fill(
            child: AnimatedBuilder(
              animation: _spin,
              builder: (context, _) => CustomPaint(
                painter: _HaloPainter(
                  turn: _spin.value,
                  playing: playing,
                  accent: c.accent,
                  second: Brand.violet,
                  ringRadius: radius,
                  artRadius: art / 2,
                ),
              ),
            ),
          ),
          // The art.
          Center(
            child: AnimatedScale(
              scale: playing ? 1 : 0.94,
              duration: Motion.slow,
              curve: Motion.soft,
              child: track == null
                  ? _EmptyArt(size: art)
                  : Artwork(coverId: track.coverId, size: art, radius: Radii.artHero, seed: track.album, shadow: true),
            ),
          ),
          // Everyone in the room.
          for (final (i, m) in members.indexed)
            Positioned(
              left: seats[m.id]!.dx - avatar / 2,
              top: seats[m.id]!.dy - avatar / 2,
              child: _Seat(
                member: m,
                size: avatar,
                me: m.id == s.memberId,
                picked: m.id == adder,
                bob: playing,
                phase: i * 0.7,
              ),
            ),
          // Reactions float up from whoever sent them.
          for (final r in s.reactions)
            _FloatingEmoji(
              key: ValueKey(r.id),
              emoji: r.emoji,
              from: seats[r.memberId] ?? Offset(size * (0.3 + r.x * 0.4), size * 0.9),
            ),
        ],
      ),
    );
  }
}

class _EmptyArt extends StatelessWidget {
  const _EmptyArt({required this.size});
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: Radii.circular(Radii.artHero),
        gradient: Brand.signature,
        boxShadow: Elevation.art(c.accent),
      ),
      child: Icon(Icons.queue_music_rounded, size: size * 0.32, color: Colors.white.withValues(alpha: 0.9)),
    );
  }
}

class _Seat extends StatefulWidget {
  const _Seat({
    required this.member,
    required this.size,
    required this.me,
    required this.picked,
    required this.bob,
    required this.phase,
  });
  final GroupMember member;
  final double size;
  final bool me;
  final bool picked;
  final bool bob;
  final double phase;

  @override
  State<_Seat> createState() => _SeatState();
}

class _SeatState extends State<_Seat> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400));

  @override
  void initState() {
    super.initState();
    if (widget.bob) _c.repeat();
  }

  @override
  void didUpdateWidget(_Seat old) {
    super.didUpdateWidget(old);
    if (widget.bob && !_c.isAnimating) _c.repeat();
    if (!widget.bob && _c.isAnimating) _c.stop();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    final c = context.colors;
    final m = widget.member;
    final name = m.name.replaceAll(' (guest)', '');
    return AnimatedBuilder(
      animation: _c,
      builder: (context, child) {
        final y = widget.bob ? math.sin((_c.value + widget.phase) * 2 * math.pi) * widget.size * 0.06 : 0.0;
        return Transform.translate(offset: Offset(0, y), child: child);
      },
      child: Tooltip(
        message: dotJoin([
          m.name,
          if (m.isHost) 'host',
          if (widget.picked) 'picked this song',
          if (!m.connected) 'reconnecting',
        ]),
        child: SizedBox(
          width: widget.size,
          height: widget.size,
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              MemberAvatar(name: m.name, size: widget.size, online: m.connected, host: m.isHost, ring: widget.picked),
              Positioned(
                top: widget.size + Space.xs,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: widget.size * 2),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.xxs),
                    decoration: BoxDecoration(
                      color: widget.picked ? c.accent : c.background.withValues(alpha: 0.6),
                      borderRadius: Radii.circular(Radii.pill),
                    ),
                    child: Text(
                      widget.me ? 'You' : name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.caption.copyWith(
                        color: widget.picked ? c.onAccent : c.textPrimary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FloatingEmoji extends StatelessWidget {
  const _FloatingEmoji({super.key, required this.emoji, required this.from});
  final String emoji;
  final Offset from;

  @override
  Widget build(BuildContext context) {
    final drift = (emoji.hashCode % 40) - 20.0;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 2600),
      curve: Curves.easeOutCubic,
      builder: (context, v, child) {
        final opacity = v < 0.15 ? v / 0.15 : (1 - (v - 0.6).clamp(0.0, 0.4) / 0.4);
        return Positioned(
          left: from.dx - 18 + drift * v,
          top: from.dy - 18 - 140 * v,
          child: Opacity(
            opacity: opacity.clamp(0.0, 1.0),
            child: Transform.scale(scale: 0.6 + 0.9 * math.min(1, v * 3), child: child),
          ),
        );
      },
      child: Text(emoji, style: const TextStyle(fontSize: 32)),
    );
  }
}

class _HaloPainter extends CustomPainter {
  _HaloPainter({
    required this.turn,
    required this.playing,
    required this.accent,
    required this.second,
    required this.ringRadius,
    required this.artRadius,
  });
  final double turn;
  final bool playing;
  final Color accent;
  final Color second;
  final double ringRadius;
  final double artRadius;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final pulse = playing ? 0.5 + 0.5 * math.sin(turn * 2 * math.pi * 8) : 0.0;
    // Soft glow behind the art.
    canvas.drawCircle(
      center,
      artRadius * (1.25 + 0.05 * pulse),
      Paint()
        ..shader = RadialGradient(
          colors: [
            accent.withValues(alpha: playing ? 0.32 : 0.16),
            accent.withValues(alpha: 0),
          ],
        ).createShader(Rect.fromCircle(center: center, radius: artRadius * 1.3)),
    );
    // The ring the members sit on: a sweeping pink → violet arc over a faint full circle.
    final rect = Rect.fromCircle(center: center, radius: ringRadius);
    canvas.drawCircle(
      center,
      ringRadius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = accent.withValues(alpha: 0.14),
    );
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(turn * 2 * math.pi);
    canvas.translate(-center.dx, -center.dy);
    canvas.drawArc(
      rect,
      0,
      math.pi * 1.2,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 3
        ..shader = SweepGradient(
          colors: [accent.withValues(alpha: 0), accent.withValues(alpha: 0.7), second.withValues(alpha: 0.8)],
          stops: const [0, 0.25, 0.6],
        ).createShader(rect),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_HaloPainter old) => old.turn != turn || old.playing != playing || old.accent != accent;
}

// ---------------------------------------------------------------------------------------------
// Below the stage

/// Title, artist and who picked the song.
class StageTitle extends ConsumerWidget {
  const StageTitle({super.key, this.center = true});
  final bool center;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(groupProvider);
    final t = context.text;
    final c = context.colors;
    final track = s.nowTrack;
    final np = s.st?.nowPlaying;
    final align = center ? CrossAxisAlignment.center : CrossAxisAlignment.start;
    if (track == null || np == null) {
      return Column(
        crossAxisAlignment: align,
        children: [
          Text('The queue is empty', style: t.titleLarge, textAlign: center ? TextAlign.center : null),
          const SizedBox(height: Space.xs),
          Text(
            'Add songs to get the party started.',
            style: t.bodySmall.copyWith(color: c.textSecondary),
            textAlign: center ? TextAlign.center : null,
          ),
        ],
      );
    }
    final mine = np.addedBy == s.memberId;
    return Column(
      crossAxisAlignment: align,
      children: [
        Text(
          track.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: center ? TextAlign.center : null,
          style: t.headline.copyWith(fontWeight: FontWeight.w900, letterSpacing: -0.6),
        ),
        const SizedBox(height: Space.xs),
        Pressable(
          // Guests only reach the group screens.
          onTap: track.artistId > 0 && !ref.watch(sessionProvider.select((x) => x.isGuest))
              ? () => context.openArtist(track.artistId)
              : null,
          child: Text(
            track.artist,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.body.copyWith(color: c.textSecondary),
          ),
        ),
        const SizedBox(height: Space.sm),
        Tag(
          np.addedBy == autoplayMemberId
              ? 'AUTOPLAY'
              : mine
              ? 'YOUR PICK'
              : 'PICKED BY ${np.addedByName.toUpperCase()}',
          color: c.accent,
        ),
      ],
    );
  }
}

/// The group timeline (works without local audio, e.g. guests in a Jam). Drag to seek when allowed.
class GroupProgress extends ConsumerStatefulWidget {
  const GroupProgress({super.key});

  @override
  ConsumerState<GroupProgress> createState() => _GroupProgressState();
}

class _GroupProgressState extends ConsumerState<GroupProgress> {
  Timer? _tick;
  double? _drag;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (mounted && _drag == null) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(groupProvider);
    final g = ref.read(groupProvider.notifier);
    final c = context.colors;
    final t = context.text;
    final np = s.st?.nowPlaying;
    final dur = np == null ? 0 : (np.durationMs > 0 ? np.durationMs : s.nowTrack?.durationMs ?? 0);
    final pos = np == null ? 0 : g.positionNow();
    final canSeek = s.st != null && playPauseMode(s.me, s.st!.permissions) == Allow.direct;
    final value = _drag ?? (dur <= 0 ? 0.0 : (pos / dur).clamp(0.0, 1.0));
    return Column(
      children: [
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 4,
            activeTrackColor: c.accent,
            inactiveTrackColor: c.textPrimary.withValues(alpha: 0.14),
            thumbColor: c.textPrimary,
            overlayShape: SliderComponentShape.noOverlay,
            thumbShape: RoundSliderThumbShape(enabledThumbRadius: canSeek ? 6 : 0),
          ),
          child: Slider(
            value: value,
            onChanged: canSeek && dur > 0 ? (v) => setState(() => _drag = v) : null,
            onChangeEnd: canSeek && dur > 0
                ? (v) {
                    g.seek((v * dur).round());
                    setState(() => _drag = null);
                  }
                : null,
          ),
        ),
        Row(
          children: [
            Text(formatMs(_drag != null ? (_drag! * dur).round() : pos), style: t.numeric.copyWith(fontSize: 12)),
            const Spacer(),
            Text(dur > 0 ? formatMs(dur) : '–:––', style: t.numeric.copyWith(fontSize: 12, color: c.textSecondary)),
          ],
        ),
      ],
    );
  }
}

/// Restart · play/pause · skip (or vote to skip), as this member is allowed.
class GroupTransport extends ConsumerWidget {
  const GroupTransport({super.key, this.big = true});
  final bool big;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(groupProvider);
    final g = ref.read(groupProvider.notifier);
    final st = s.st;
    final c = context.colors;
    if (st == null) return const SizedBox.shrink();
    final pp = playPauseMode(s.me, st.permissions);
    final skip = skipMode(s.me, st.permissions);
    final playing = st.state == PlayState.playing && !s.localPaused;
    final hasTrack = st.nowPlaying != null;
    final needed = votesNeeded(st.members.length);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        CircleIconButton(
          icon: Icons.replay_rounded,
          tooltip: 'Restart song',
          size: big ? 52 : 44,
          onPressed: hasTrack && pp == Allow.direct ? () => g.seek(0) : null,
        ),
        const SizedBox(width: Space.lg),
        PlayButton(
          playing: playing,
          size: big ? 72 : 56,
          tooltip: s.localPaused
              ? 'Rejoin the music'
              : pp == Allow.vote
              ? (playing ? 'Vote to pause' : 'Vote to play')
              : (playing ? 'Pause for everyone' : 'Play for everyone'),
          onPressed: (hasTrack && pp != null) || s.localPaused ? g.togglePlay : null,
        ),
        const SizedBox(width: Space.lg),
        Stack(
          clipBehavior: Clip.none,
          children: [
            CircleIconButton(
              icon: Icons.skip_next_rounded,
              tooltip: skip == Allow.vote ? 'Vote to skip ($needed needed)' : 'Skip',
              size: big ? 52 : 44,
              iconSize: big ? 30 : 26,
              onPressed: hasTrack && skip != null ? g.skip : null,
            ),
            if (st.skipVotes > 0)
              Positioned(
                right: -4,
                top: -4,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: Space.sm - 2, vertical: Space.xxs),
                  decoration: BoxDecoration(color: c.accent, borderRadius: Radii.circular(Radii.pill)),
                  child: Text(
                    '${st.skipVotes}/$needed',
                    style: context.text.caption.copyWith(color: c.onAccent, fontWeight: FontWeight.w800),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// Emoji row: tap to send a reaction everyone sees.
class ReactionBar extends ConsumerWidget {
  const ReactionBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.xs),
      decoration: BoxDecoration(
        color: c.surfaceRaised.withValues(alpha: 0.7),
        borderRadius: Radii.circular(Radii.pill),
        border: Border.all(color: c.outline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final e in groupReactions)
            _ReactionButton(emoji: e, onTap: () => ref.read(groupProvider.notifier).react(e)),
        ],
      ),
    );
  }
}

class _ReactionButton extends StatefulWidget {
  const _ReactionButton({required this.emoji, required this.onTap});
  final String emoji;
  final VoidCallback onTap;

  @override
  State<_ReactionButton> createState() => _ReactionButtonState();
}

class _ReactionButtonState extends State<_ReactionButton> {
  int _pops = 0;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'React ${widget.emoji}',
      child: Pressable(
        onTap: () {
          setState(() => _pops++);
          widget.onTap();
        },
        child: Padding(
          padding: const EdgeInsets.all(Space.xs + 2),
          child: TweenAnimationBuilder<double>(
            key: ValueKey(_pops),
            tween: Tween(begin: _pops == 0 ? 1 : 1.45, end: 1),
            duration: Motion.slow,
            curve: Curves.elasticOut,
            builder: (context, v, child) => Transform.scale(scale: v, child: child),
            child: Text(widget.emoji, style: const TextStyle(fontSize: 24)),
          ),
        ),
      ),
    );
  }
}

/// "In sync", "Playing on the host's device", "Muted here by the sleep timer", a live vote.
class SyncStatus extends ConsumerWidget {
  const SyncStatus({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(groupProvider);
    // Idle = no socket at all (realtime off); only a lost link counts as offline.
    final online = ref.watch(
      realtimeStateProvider.select((r) => r.status != RealtimeStatus.waiting && r.status != RealtimeStatus.connecting),
    );
    final t = context.text;
    final c = context.colors;
    final st = s.st;
    if (st == null) return const SizedBox.shrink();
    final vote = s.vote;
    final (IconData icon, String text) = switch (st) {
      _ when vote != null => (
        Icons.how_to_vote_rounded,
        'Vote to ${vote.action.replaceAll('_', ' ')}: ${vote.votes} of ${vote.needed}',
      ),
      _ when !online => (Icons.wifi_off_rounded, 'Reconnecting…'),
      _ when s.localPaused => (Icons.bedtime_rounded, 'Muted on this device · tap play to rejoin'),
      GroupState(mode: GroupMode.jam) when !s.isHost => (
        Icons.speaker_group_rounded,
        'Jam · the music plays on ${s.host?.name ?? 'the host'}’s device',
      ),
      GroupState(nowPlaying: null) => (Icons.queue_music_rounded, 'Waiting for songs'),
      GroupState(state: PlayState.playing) => switch (syncPhase(online: online, drift: s.drift)) {
        SyncPhase.inSync => (Icons.graphic_eq_rounded, 'In sync with everyone'),
        SyncPhase.catchingUp => (Icons.sync_rounded, 'Catching up'),
        SyncPhase.reconnecting => (Icons.wifi_off_rounded, 'Reconnecting…'),
        SyncPhase.syncing => (Icons.sync_rounded, 'Syncing…'),
      },
      _ => (Icons.pause_circle_outline_rounded, 'Paused for everyone'),
    };
    // The number changes every correction tick: it is shown but doesn't re-key the switcher.
    final showDrift = icon == Icons.graphic_eq_rounded || text == 'Catching up';
    final detail = showDrift && s.drift != null ? ' · ${s.drift!.abs()} ms' : '';
    return AnimatedSwitcher(
      duration: Motion.medium,
      child: Row(
        key: ValueKey(text),
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: vote != null ? c.accent : c.textSecondary),
          const SizedBox(width: Space.xs + 2),
          Flexible(
            child: Text(
              '$text$detail',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.label.copyWith(color: vote != null ? c.accent : c.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

/// Opens Search to add songs (tracks tapped there join the group queue).
void openAddSongs(BuildContext context) => context.goTo(AppRoutes.search);
