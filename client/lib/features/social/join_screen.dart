// `/join/<code>` (invite links, `mesic://join/<code>`, codes typed in the lobby): who is in the
// session and whether there's room, then Join. Without an account the guest page shows
// instead (guest/guest_join.dart): join as a guest, or sign in.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api/api_error.dart';
import '../../core/auth/session.dart';
import '../../core/router/routes.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';
import 'group/group_api.dart';
import 'group/group_controller.dart';
import 'guest/guest_join.dart';
import 'widgets/invite_summary.dart';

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
    String? inviteServer;
    try {
      inviteServer = GoRouterState.of(context).uri.queryParameters['server'];
    } catch (_) {}
    if (!ref.watch(sessionProvider.select((s) => s.isSignedIn))) {
      return GuestJoinPage(code: _code, inviteServer: inviteServer);
    }
    final lookup = ref.watch(groupLookupProvider(_code));
    final session = ref.watch(groupProvider);
    final server = ref.watch(sessionProvider.select((s) => s.server));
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
    final blocked = !inThis && (info.full || info.locked);
    return InviteCard(
      children: [
        InviteSummary(info: info),
        if (otherServer != null) ...[
          const SizedBox(height: Space.lg),
          InviteNote(icon: Icons.dns_rounded, text: 'This invite came from $otherServer, another server than yours.'),
        ],
        if (!inThis && current != null) ...[
          const SizedBox(height: Space.lg),
          InviteNote(icon: Icons.swap_horiz_rounded, text: 'Joining leaves your current session ($current).'),
        ],
        if (info.locked && !inThis) ...[
          const SizedBox(height: Space.lg),
          const InviteNote(icon: Icons.lock_rounded, text: 'The host locked this session: nobody new can join.'),
        ] else if (info.full && !inThis) ...[
          const SizedBox(height: Space.lg),
          const InviteNote(icon: Icons.group_off_rounded, text: 'This session is full.'),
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
    );
  }
}
