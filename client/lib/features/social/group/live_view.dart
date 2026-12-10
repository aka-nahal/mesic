// The live session: a party stage (art + everyone around it + reactions) over the song's
// palette, then the queue, the people, the chat and (for the host) the controls.
// Desktop: stage beside the title/transport and panels in two columns when the page is wide
// enough, stacked when it is not. Phone: stacked, with tabs.
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/models.dart';
import '../../../core/realtime/realtime_providers.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/widgets.dart';
import 'group_controller.dart';
import 'panels.dart';
import 'session_cards.dart';
import 'stage.dart';

class GroupLiveView extends ConsumerWidget {
  const GroupLiveView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final desktop = Breakpoints.isDesktop(context);
    final code = ref.watch(groupProvider.select((s) => s.code)) ?? '';
    final cover = ref.watch(groupProvider.select((s) => s.nowTrack?.coverId));
    return MesicPage(
      title: 'Group session $code',
      revealAt: desktop ? 420 : 640,
      actions: [
        CircleIconButton(
          icon: Icons.logout_rounded,
          tooltip: 'Leave session',
          onPressed: () => confirmLeave(context, ref),
        ),
      ],
      header: ArtworkBackdrop(
        coverId: cover,
        intensity: 0.9,
        child: _UnderBarFade(
          barHeight: desktop ? 64 : 56,
          child: SafeArea(bottom: false, child: _Header(desktop: desktop)),
        ),
      ),
      slivers: [desktop ? const _DesktopPanels() : const _PhonePanels()],
    );
  }
}

/// Fades the header's content out where it scrolls under the page's (still see-through)
/// title bar, so the stage, labels and buttons don't draw over the bar's buttons and title.
class _UnderBarFade extends StatelessWidget {
  const _UnderBarFade({required this.barHeight, required this.child});
  final double barHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final position = Scrollable.maybeOf(context)?.position;
    if (position == null) return child;
    final barBottom = MediaQuery.paddingOf(context).top + barHeight;
    return AnimatedBuilder(
      animation: position,
      child: child,
      builder: (context, child) {
        final off = position.hasPixels ? position.pixels : 0.0;
        if (off <= 0) return child!;
        return ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (bounds) {
            final h = bounds.height <= 0 ? 1.0 : bounds.height;
            final cut = ((off + barBottom) / h).clamp(0.0, 1.0);
            final soft = ((off + barBottom + Space.xxl) / h).clamp(0.0, 1.0);
            return LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: const [Colors.transparent, Colors.transparent, Colors.black, Colors.black],
              stops: [0, cut, soft, 1],
            ).createShader(bounds);
          },
          child: child,
        );
      },
    );
  }
}

Future<void> confirmLeave(BuildContext context, WidgetRef ref) async {
  final host = ref.read(groupProvider).isHost;
  final ok = await showMesicSheet<bool>(
    context,
    title: 'Leave the session?',
    builder: (ctx) => Padding(
      padding: const EdgeInsets.fromLTRB(Space.xl, 0, Space.xl, Space.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            host
                ? 'The session goes on without you and someone else becomes the host. '
                      'To stop it for everyone, use End session in Host controls.'
                : 'The session goes on for the others. You can rejoin with the code.',
            style: ctx.text.body,
          ),
          const SizedBox(height: Space.xl),
          MesicButton.primary(label: 'Leave', onPressed: () => Navigator.of(ctx).pop(true), expand: true),
          const SizedBox(height: Space.sm),
          MesicButton.ghost(label: 'Stay', onPressed: () => Navigator.of(ctx).pop(false), expand: true),
        ],
      ),
    ),
  );
  if (ok ?? false) await ref.read(groupProvider.notifier).leave();
}

/// "LISTEN TOGETHER · 3 LISTENING" + an offline notice.
class _Overline extends ConsumerWidget {
  const _Overline({this.center = false});
  final bool center;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(groupProvider);
    final online = ref.watch(realtimeStateProvider.select((r) => r.connected));
    final t = context.text;
    final c = context.colors;
    final st = s.st;
    final live = st?.members.where((m) => m.connected).length ?? 0;
    return Row(
      mainAxisAlignment: center ? MainAxisAlignment.center : MainAxisAlignment.start,
      children: [
        if (online) ...[
          _LiveDot(color: c.accent),
          const SizedBox(width: Space.sm),
          Flexible(
            child: Text(
              '${st?.mode == GroupMode.jam ? 'JAM' : 'LISTEN TOGETHER'} · $live LISTENING',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.overline.copyWith(color: c.textPrimary.withValues(alpha: 0.85)),
            ),
          ),
        ] else ...[
          Icon(Icons.cloud_off_rounded, size: 14, color: c.warning),
          const SizedBox(width: Space.sm),
          Text('RECONNECTING…', style: t.overline.copyWith(color: c.warning)),
        ],
      ],
    );
  }
}

class _LiveDot extends StatefulWidget {
  const _LiveDot({required this.color});
  final Color color;

  @override
  State<_LiveDot> createState() => _LiveDotState();
}

class _LiveDotState extends State<_LiveDot> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600))
    ..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 10,
    height: 10,
    child: AnimatedBuilder(
      animation: _c,
      builder: (context, _) => Stack(
        alignment: Alignment.center,
        children: [
          Transform.scale(
            scale: 1 + _c.value * 1.4,
            child: Container(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: widget.color.withValues(alpha: (1 - _c.value) * 0.5),
              ),
            ),
          ),
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(shape: BoxShape.circle, color: widget.color),
          ),
        ],
      ),
    ),
  );
}

/// The stage and the title/transport. Laid out from the width the page actually gets (the
/// window minus the sidebar), not the window: beside each other when the info column keeps
/// [_infoMin], otherwise stacked and centred, as on a phone.
class _Header extends StatelessWidget {
  const _Header({required this.desktop});
  final bool desktop;

  static const _stageMin = 240.0;
  static const _stageMax = 460.0;
  static const _stagePad = Space.xxl;
  static const _gap = Space.x3;
  static const _infoMin = 300.0;

  @override
  Widget build(BuildContext context) {
    final gutter = desktop ? Space.gutter(context) : Space.xl;
    final height = MediaQuery.sizeOf(context).height;
    return LayoutBuilder(
      builder: (context, box) {
        final inner = box.maxWidth - gutter * 2;
        // Never taller than half the window, never so wide the info column drops below its minimum.
        final byHeight = (height * 0.5).clamp(_stageMin, _stageMax);
        final byWidth = inner - _stagePad * 2 - _gap - _infoMin;
        if (desktop && byWidth >= _stageMin) {
          return _side(gutter, math.min(byHeight, byWidth));
        }
        return _stacked(gutter, math.min((inner - Space.x5 - Space.lg).clamp(220.0, 360.0), byHeight), inner);
      },
    );
  }

  Widget _side(double gutter, double stage) => Padding(
    padding: EdgeInsets.fromLTRB(gutter, Space.x5 + Space.md, gutter, Space.xxl),
    child: Row(
      children: [
        Padding(
          padding: const EdgeInsets.all(_stagePad),
          child: GroupStage(size: stage),
        ),
        const SizedBox(width: _gap),
        Expanded(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: const Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _Overline(),
                SizedBox(height: Space.md),
                StageTitle(center: false),
                SizedBox(height: Space.xl),
                GroupProgress(),
                SizedBox(height: Space.md),
                Align(alignment: Alignment.centerLeft, child: GroupTransport()),
                SizedBox(height: Space.xl),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FittedBox(fit: BoxFit.scaleDown, child: ReactionBar()),
                ),
                SizedBox(height: Space.md),
                SyncStatus(),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  Widget _stacked(double gutter, double stage, double inner) => Padding(
    padding: EdgeInsets.fromLTRB(gutter, Space.x5 + (desktop ? Space.md : Space.sm), gutter, Space.lg),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Column(
          children: [
            const _Overline(center: true),
            const SizedBox(height: Space.x3),
            GroupStage(size: math.min(stage, inner)),
            const SizedBox(height: Space.x3),
            const StageTitle(),
            const SizedBox(height: Space.md),
            const GroupProgress(),
            const SizedBox(height: Space.xs),
            const FittedBox(fit: BoxFit.scaleDown, child: GroupTransport()),
            const SizedBox(height: Space.lg),
            const FittedBox(fit: BoxFit.scaleDown, child: ReactionBar()),
            const SizedBox(height: Space.md),
            const SyncStatus(),
          ],
        ),
      ),
    ),
  );
}

/// Queue and chat beside the invite, people and host cards; one column when the page is too
/// narrow for two (a 900 px window leaves about 600 px beside the sidebar).
class _DesktopPanels extends StatelessWidget {
  const _DesktopPanels();

  static const _twoColumnsMin = 720.0;

  @override
  Widget build(BuildContext context) {
    final gutter = Space.gutter(context);
    const main = [GroupQueuePanel(), SizedBox(height: Space.lg), GroupChatPanel()];
    const side = [
      InviteCard(),
      SizedBox(height: Space.lg),
      GroupPeoplePanel(),
      SizedBox(height: Space.lg),
      HostControls(),
      _Gap(),
      SyncDelayCard(),
    ];
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(gutter, Space.lg, gutter, Space.x4),
      sliver: SliverLayoutBuilder(
        builder: (context, box) {
          final width = box.crossAxisExtent;
          final wide = width >= 900;
          if (width < _twoColumnsMin) {
            return const SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ...main,
                  SizedBox(height: Space.lg),
                  ...side,
                ],
              ),
            );
          }
          return SliverToBoxAdapter(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: wide ? 3 : 1,
                  child: const Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: main),
                ),
                const SizedBox(width: Space.lg),
                Expanded(
                  flex: wide ? 2 : 1,
                  child: const Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: side),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// A gap only when the host card above is shown.
class _Gap extends ConsumerWidget {
  const _Gap();
  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      SizedBox(height: ref.watch(groupProvider.select((s) => s.isHost)) ? Space.lg : 0);
}

enum _Tab { queue, people, chat, settings }

class _PhonePanels extends ConsumerStatefulWidget {
  const _PhonePanels();

  @override
  ConsumerState<_PhonePanels> createState() => _PhonePanelsState();
}

class _PhonePanelsState extends ConsumerState<_PhonePanels> {
  _Tab _tab = _Tab.queue;

  @override
  Widget build(BuildContext context) {
    final unread = ref.watch(groupProvider.select((s) => s.unread));
    final people = ref.watch(groupProvider.select((s) => s.st?.members.length ?? 0));
    final queued = ref.watch(groupProvider.select((s) => s.st?.queue.length ?? 0));
    final panel = switch (_tab) {
      _Tab.queue => const GroupQueuePanel(),
      _Tab.people => const Column(
        children: [
          InviteCard(),
          SizedBox(height: Space.lg),
          GroupPeoplePanel(),
        ],
      ),
      _Tab.chat => const GroupChatPanel(),
      _Tab.settings => const Column(children: [HostControls(), _Gap(), SyncDelayCard()]),
    };
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.lg, Space.x4),
      sliver: SliverList.list(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                Pill(
                  label: queued == 0 ? 'Queue' : 'Queue · $queued',
                  icon: Icons.queue_music_rounded,
                  selected: _tab == _Tab.queue,
                  onTap: () => setState(() => _tab = _Tab.queue),
                ),
                const SizedBox(width: Space.sm),
                Pill(
                  label: 'People · $people',
                  icon: Icons.group_rounded,
                  selected: _tab == _Tab.people,
                  onTap: () => setState(() => _tab = _Tab.people),
                ),
                const SizedBox(width: Space.sm),
                Badge(
                  isLabelVisible: unread > 0 && _tab != _Tab.chat,
                  label: Text('$unread'),
                  backgroundColor: context.colors.accent,
                  child: Pill(
                    label: 'Chat',
                    icon: Icons.chat_bubble_rounded,
                    selected: _tab == _Tab.chat,
                    onTap: () => setState(() => _tab = _Tab.chat),
                  ),
                ),
                const SizedBox(width: Space.sm),
                Pill(
                  label: 'Settings',
                  icon: Icons.tune_rounded,
                  selected: _tab == _Tab.settings,
                  onTap: () => setState(() => _tab = _Tab.settings),
                ),
              ],
            ),
          ),
          const SizedBox(height: Space.lg),
          AnimatedSwitcher(
            duration: Motion.fast,
            child: KeyedSubtree(key: ValueKey(_tab), child: panel),
          ),
        ],
      ),
    );
  }
}
