// Not in a session yet: start one (mode + who decides) or join with a code / invite link.
// [showStartGroupSheet] starts a session seeded from an album, playlist, mix or track.
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/models.dart';
import '../../../core/router/routes.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/util/format.dart';
import '../../../core/widgets/widgets.dart';
import 'group_api.dart';
import 'group_controller.dart';
import 'group_rules.dart';

class GroupLobby extends ConsumerWidget {
  const GroupLobby({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final desktop = Breakpoints.isDesktop(context);
    final gutter = Space.gutter(context);
    final start = const _Panel(overline: 'HOST', title: 'Start a session', child: StartGroupForm());
    final join = const _Panel(overline: 'GUEST', title: 'Join with a code', child: JoinCodeForm());
    return MesicPage(
      title: 'Listen together',
      slivers: [
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          sliver: SliverList.list(
            children: [
              const _Hero(),
              const SizedBox(height: Space.xxl),
              if (desktop)
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(flex: 3, child: start),
                      const SizedBox(width: Space.xl),
                      Expanded(flex: 2, child: join),
                    ],
                  ),
                )
              else ...[
                join,
                const SizedBox(height: Space.lg),
                start,
              ],
              const SizedBox(height: Space.x4),
            ],
          ),
        ),
      ],
    );
  }
}

class _Hero extends StatelessWidget {
  const _Hero();

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    final desktop = Breakpoints.isDesktop(context);
    return Container(
      padding: EdgeInsets.all(desktop ? Space.x4 : Space.xxl),
      decoration: BoxDecoration(gradient: Brand.signature, borderRadius: Radii.circular(Radii.xl)),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('GROUP SESSION', style: t.overline.copyWith(color: Colors.white.withValues(alpha: 0.8))),
                const SizedBox(height: Space.sm),
                Text(
                  'One queue.\nEveryone’s picks.\nPerfectly in sync.',
                  style: (desktop ? t.headlineLarge : t.headline).copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -1,
                    height: 1.05,
                  ),
                ),
                const SizedBox(height: Space.md),
                Text(
                  'Up to $defaultMaxMembers people on this server. Play out loud on one device in a Jam, '
                  'or each on your own in Listen together.',
                  style: t.body.copyWith(color: Colors.white.withValues(alpha: 0.88)),
                ),
              ],
            ),
          ),
          if (desktop) ...[const SizedBox(width: Space.x4), const _HeroArt()],
        ],
      ),
    );
  }
}

class _HeroArt extends StatelessWidget {
  const _HeroArt();

  @override
  Widget build(BuildContext context) {
    const size = 200.0;
    final names = ['A', 'K', 'M', 'S', 'J'];
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        children: [
          Center(
            child: Container(
              width: size * 0.5,
              height: size * 0.5,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.18),
                borderRadius: Radii.circular(Radii.artHero),
                border: Border.all(color: Colors.white.withValues(alpha: 0.5), width: 2),
              ),
              child: const Icon(Icons.graphic_eq_rounded, color: Colors.white, size: 48),
            ),
          ),
          for (final (i, n) in names.indexed)
            Align(
              alignment: Alignment(
                0.92 * math.cos((-90 + i * 72) * math.pi / 180),
                0.92 * math.sin((-90 + i * 72) * math.pi / 180),
              ),
              child: Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(shape: BoxShape.circle, color: Colors.white.withValues(alpha: 0.95)),
                child: Text(
                  n,
                  style: TextStyle(color: Brand.signature.colors[i % 3], fontWeight: FontWeight.w900, fontSize: 16),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.overline, required this.title, required this.child});
  final String overline;
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return Container(
      padding: const EdgeInsets.all(Space.xxl),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: Radii.circular(Radii.lg),
        border: Border.all(color: c.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(overline, style: t.overline.copyWith(color: c.accent)),
          const SizedBox(height: Space.xs),
          Text(title, style: t.titleLarge.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: Space.lg),
          child,
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Start

class StartGroupForm extends ConsumerStatefulWidget {
  const StartGroupForm({super.key, this.tracks = const [], this.from, this.onStarted});

  /// Seed queue (album, playlist, mix or a track).
  final List<Track> tracks;

  /// "Kind of Blue" — shown as "Starts with …".
  final String? from;
  final VoidCallback? onStarted;

  @override
  ConsumerState<StartGroupForm> createState() => _StartGroupFormState();
}

class _StartGroupFormState extends ConsumerState<StartGroupForm> {
  GroupMode _mode = GroupMode.listenTogether;
  PermissionPreset _preset = PermissionPreset.democratic;
  String? _error;

  Future<void> _start() async {
    setState(() => _error = null);
    try {
      await ref.read(groupProvider.notifier).create(mode: _mode, tracks: widget.tracks, preset: _preset);
      widget.onStarted?.call();
      if (mounted) context.goTo(AppRoutes.group);
    } catch (e) {
      if (mounted) setState(() => _error = groupErrorText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(groupProvider);
    final t = context.text;
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.from != null) ...[
          Text(
            'Starts with ${widget.from} · ${plural(widget.tracks.length, 'song')}',
            style: t.bodySmall.copyWith(color: c.textSecondary),
          ),
          const SizedBox(height: Space.md),
        ],
        Text('How do you listen?', style: t.label),
        const SizedBox(height: Space.sm),
        Row(
          children: [
            Expanded(
              child: _Choice(
                icon: Icons.headphones_rounded,
                title: 'Listen together',
                body: 'Everyone hears it on their own device, in sync.',
                selected: _mode == GroupMode.listenTogether,
                onTap: () => setState(() => _mode = GroupMode.listenTogether),
              ),
            ),
            const SizedBox(width: Space.md),
            Expanded(
              child: _Choice(
                icon: Icons.speaker_rounded,
                title: 'Jam',
                body: 'Music plays on your device; friends add to the queue.',
                selected: _mode == GroupMode.jam,
                onTap: () => setState(() => _mode = GroupMode.jam),
              ),
            ),
          ],
        ),
        const SizedBox(height: Space.lg),
        Text('Who decides?', style: t.label),
        const SizedBox(height: Space.sm),
        Wrap(
          spacing: Space.sm,
          runSpacing: Space.sm,
          children: [
            for (final p in PermissionPreset.values)
              Pill(label: p.label, selected: _preset == p, onTap: () => setState(() => _preset = p)),
          ],
        ),
        const SizedBox(height: Space.xs),
        Text(_preset.description, style: t.caption.copyWith(color: c.textSecondary)),
        const SizedBox(height: Space.xl),
        if (_error != null) ...[
          Text(_error!, style: t.bodySmall.copyWith(color: c.danger)),
          const SizedBox(height: Space.sm),
        ],
        MesicButton.primary(
          label: s.active ? 'You’re already in a session' : 'Start session',
          icon: Icons.play_arrow_rounded,
          loading: s.joining,
          expand: true,
          onPressed: s.active || s.joining ? null : _start,
        ),
      ],
    );
  }
}

class _Choice extends StatelessWidget {
  const _Choice({
    required this.icon,
    required this.title,
    required this.body,
    required this.selected,
    required this.onTap,
  });
  final IconData icon;
  final String title;
  final String body;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return Semantics(
      selected: selected,
      button: true,
      child: Pressable(
        onTap: onTap,
        child: AnimatedContainer(
          duration: Motion.fast,
          padding: const EdgeInsets.all(Space.md),
          decoration: BoxDecoration(
            color: selected ? c.accentSoft : c.surfaceRaised,
            borderRadius: Radii.circular(Radii.md),
            border: Border.all(color: selected ? c.accent : c.outline, width: selected ? 2 : 1),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: selected ? c.accent : c.textSecondary),
              const SizedBox(height: Space.sm),
              Text(title, style: t.bodyStrong),
              const SizedBox(height: Space.xxs),
              Text(body, style: t.caption.copyWith(color: c.textSecondary)),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Join

class JoinCodeForm extends ConsumerStatefulWidget {
  const JoinCodeForm({super.key});

  @override
  ConsumerState<JoinCodeForm> createState() => _JoinCodeFormState();
}

class _JoinCodeFormState extends ConsumerState<JoinCodeForm> {
  final _text = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _go() {
    final inv = parseInvite(_text.text);
    if (inv == null) {
      setState(() => _error = 'Enter a 6-character code or an invite link');
      return;
    }
    setState(() => _error = null);
    context.open(AppRoutes.join(inv.code));
  }

  Future<void> _paste() async {
    final d = await Clipboard.getData(Clipboard.kTextPlain);
    final v = d?.text?.trim();
    if (v == null || v.isEmpty) return;
    _text.text = v;
    _go();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Got a code from a friend? It’s 6 letters and numbers.',
          style: t.bodySmall.copyWith(color: c.textSecondary),
        ),
        const SizedBox(height: Space.lg),
        TextField(
          controller: _text,
          textCapitalization: TextCapitalization.characters,
          textInputAction: TextInputAction.go,
          autocorrect: false,
          onSubmitted: (_) => _go(),
          style: t.numeric.copyWith(fontSize: 22, letterSpacing: 4, fontWeight: FontWeight.w800),
          decoration: InputDecoration(
            hintText: 'K7M2PQ',
            errorText: _error,
            suffixIcon: IconButton(tooltip: 'Paste', icon: const Icon(Icons.content_paste_rounded), onPressed: _paste),
          ),
        ),
        const SizedBox(height: Space.lg),
        MesicButton.tonal(label: 'Join', icon: Icons.login_rounded, expand: true, onPressed: _go),
      ],
    );
  }
}

/// Starts a group session seeded with [tracks] (album, playlist, mix or track pages call this).
Future<void> showStartGroupSheet(BuildContext context, {required List<Track> tracks, String? from}) {
  return showMesicSheet<void>(
    context,
    title: 'Start a group session',
    builder: (ctx) => Padding(
      padding: const EdgeInsets.fromLTRB(Space.xl, 0, Space.xl, Space.xl),
      child: StartGroupForm(tracks: tracks, from: from, onStarted: () => Navigator.of(ctx).pop()),
    ),
  );
}
