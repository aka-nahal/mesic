// `/join/<code>` (invite links, `mesic://join/<code>`, codes typed in the lobby): who is in the
// session and whether there's room, then Join. Signed-out users reach it after signing in
// (the router keeps the target).
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api/api_error.dart';
import '../../core/auth/session.dart';
import '../../core/models/models.dart';
import '../../core/router/routes.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';
import 'group/group_api.dart';
import 'group/group_controller.dart';
import 'group/session_cards.dart';
import 'widgets/member_avatar.dart';

final groupLookupProvider = FutureProvider.autoDispose.family<GroupLookup, String>(
  (ref, code) => ref.watch(apiProvider).lookupGroup(code),
);

class JoinScreen extends ConsumerStatefulWidget {
  const JoinScreen({super.key, required this.code});

  final String code;

  @override
  ConsumerState<JoinScreen> createState() => _JoinScreenState();
}

class _JoinScreenState extends ConsumerState<JoinScreen> {
  String? _error;

  String get _code => widget.code.trim().toUpperCase();

  Future<void> _join() async {
    setState(() => _error = null);
    try {
      await ref.read(groupProvider.notifier).join(_code);
      if (mounted) context.goTo(AppRoutes.group);
    } catch (e) {
      if (mounted) setState(() => _error = groupErrorText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final lookup = ref.watch(groupLookupProvider(_code));
    final session = ref.watch(groupProvider);
    final server = ref.watch(sessionProvider.select((s) => s.server));
    String? inviteServer;
    try {
      inviteServer = GoRouterState.of(context).uri.queryParameters['server'];
    } catch (_) {}
    final otherServer =
        inviteServer != null && server != null && Uri.tryParse(inviteServer)?.authority != server.authority;
    return MesicPage(
      title: 'Join session',
      slivers: [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: Space.gutter(context), vertical: Space.xl),
                child: switch (lookup) {
                  AsyncValue(:final value?) => _Invite(
                    info: value,
                    inThis: session.active && session.code == value.code,
                    current: session.active ? session.code : null,
                    joining: session.joining,
                    error: _error,
                    otherServer: otherServer ? inviteServer : null,
                    onJoin: _join,
                  ),
                  AsyncValue(error: NotFoundException()) => EmptyState(
                    icon: Icons.event_busy_rounded,
                    title: 'This session isn’t on',
                    message: 'It ended, or the code $_code is wrong. Ask for a fresh invite.',
                    action: MesicButton.tonal(label: 'Start your own', onPressed: () => context.goTo(AppRoutes.group)),
                  ),
                  AsyncValue(:final error?) => ErrorState(
                    error: error,
                    onRetry: () => ref.invalidate(groupLookupProvider(_code)),
                  ),
                  _ => const Center(child: CircularProgressIndicator()),
                },
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _Invite extends StatelessWidget {
  const _Invite({
    required this.info,
    required this.inThis,
    required this.current,
    required this.joining,
    required this.error,
    required this.otherServer,
    required this.onJoin,
  });
  final GroupLookup info;
  final bool inThis;
  final String? current;
  final bool joining;
  final String? error;
  final String? otherServer;
  final VoidCallback onJoin;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    final c = context.colors;
    final host = info.host ?? 'Someone';
    final blocked = !inThis && (info.full || info.locked);
    return Container(
      padding: const EdgeInsets.all(Space.x3),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: Radii.circular(Radii.xl),
        border: Border.all(color: c.outline),
        boxShadow: Elevation.card(c.accent),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              Container(
                width: 96,
                height: 96,
                decoration: BoxDecoration(gradient: Brand.signature, borderRadius: Radii.circular(Radii.artHero)),
                child: Icon(
                  info.mode == GroupMode.jam ? Icons.speaker_group_rounded : Icons.headphones_rounded,
                  color: Colors.white,
                  size: 44,
                ),
              ),
              Positioned(right: -16, bottom: -12, child: MemberAvatar(name: host, size: 44, host: true)),
            ],
          ),
          const SizedBox(height: Space.xl),
          Text(
            '$host invited you',
            textAlign: TextAlign.center,
            style: t.headline.copyWith(fontWeight: FontWeight.w900, letterSpacing: -0.5),
          ),
          const SizedBox(height: Space.xs),
          Text(
            info.mode == GroupMode.jam
                ? 'A Jam: the music plays on $host’s device and everyone adds to the queue.'
                : 'Listen together: everyone hears the same song at the same moment, on their own device.',
            textAlign: TextAlign.center,
            style: t.body.copyWith(color: c.textSecondary),
          ),
          const SizedBox(height: Space.xl),
          SessionCode(code: info.code, size: 32),
          const SizedBox(height: Space.md),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var i = 0; i < info.maxMembers; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: AnimatedContainer(
                    duration: Motion.medium,
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: i < info.memberCount ? c.accent : c.surfaceHigh,
                    ),
                  ),
                ),
              const SizedBox(width: Space.sm),
              Text('${info.memberCount} of ${info.maxMembers} here', style: t.label.copyWith(color: c.textSecondary)),
            ],
          ),
          if (otherServer != null) ...[
            const SizedBox(height: Space.lg),
            _Note(icon: Icons.dns_rounded, text: 'This invite came from $otherServer, another server than yours.'),
          ],
          if (!inThis && current != null) ...[
            const SizedBox(height: Space.lg),
            _Note(icon: Icons.swap_horiz_rounded, text: 'Joining leaves your current session ($current).'),
          ],
          if (info.locked && !inThis) ...[
            const SizedBox(height: Space.lg),
            const _Note(icon: Icons.lock_rounded, text: 'The host locked this session: nobody new can join.'),
          ] else if (info.full && !inThis) ...[
            const SizedBox(height: Space.lg),
            const _Note(icon: Icons.group_off_rounded, text: 'This session is full.'),
          ],
          if (error != null) ...[
            const SizedBox(height: Space.lg),
            Text(
              error!,
              textAlign: TextAlign.center,
              style: t.bodySmall.copyWith(color: c.danger),
            ),
          ],
          const SizedBox(height: Space.xl),
          MesicButton.primary(
            label: inThis ? 'Open the session' : 'Join',
            icon: inThis ? Icons.arrow_forward_rounded : Icons.login_rounded,
            size: ButtonSize.large,
            expand: true,
            loading: joining,
            onPressed: inThis ? () => context.goTo(AppRoutes.group) : (blocked || joining ? null : onJoin),
          ),
          const SizedBox(height: Space.sm),
          MesicButton.ghost(label: 'Not now', expand: true, onPressed: () => context.goTo(AppRoutes.home)),
        ],
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.all(Space.md),
      decoration: BoxDecoration(color: c.surfaceRaised, borderRadius: Radii.circular(Radii.md)),
      child: Row(
        children: [
          Icon(icon, size: 18, color: c.textSecondary),
          const SizedBox(width: Space.sm),
          Expanded(child: Text(text, style: context.text.bodySmall)),
        ],
      ),
    );
  }
}
