// The join page for people who aren't signed in: which server the invite is on, the session,
// a name (up to 32 characters) and "Join as guest". A guest pass covers this one session: the
// guest sees only the join and group screens, streams with the pass, and is back at sign-in
// when the session ends (group_controller.dart). Servers that don't allow guests get a
// Sign in link instead.
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/api/api_error.dart';
import '../../../core/api/server_url.dart';
import '../../../core/auth/session.dart';
import '../../../core/router/routes.dart';
import '../../../core/storage/prefs.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/widgets.dart';
import '../group/group_api.dart';
import '../group/group_controller.dart';
import '../widgets/invite_summary.dart';

/// The session behind [code] on [server], asked without an account.
final guestLookupProvider = FutureProvider.autoDispose.family<GroupLookup, (Uri, String)>(
  (ref, key) => ref.read(sessionProvider.notifier).publicApi(key.$1).lookupGroup(key.$2),
);

class GuestJoinPage extends ConsumerStatefulWidget {
  const GuestJoinPage({super.key, required this.code, this.inviteServer});

  /// Upper case.
  final String code;

  /// The `?server=` of the invite link, if it had one.
  final String? inviteServer;

  @override
  ConsumerState<GuestJoinPage> createState() => _GuestJoinPageState();
}

class _GuestJoinPageState extends ConsumerState<GuestJoinPage> {
  final _serverText = TextEditingController();
  final _name = TextEditingController();
  Uri? _server;
  String? _serverError;
  String? _error;
  bool _joining = false;

  @override
  void initState() {
    super.initState();
    final invite = widget.inviteServer;
    final fromInvite = invite == null ? null : parseServerUrl(invite);
    final session = ref.read(sessionProvider);
    _server = fromInvite is ValidServerUrl ? fromInvite.uri : session.server;
    if (_server != null) _serverText.text = editableServer(_server!);
    _name.text = ref.read(sharedPreferencesProvider).getString(PrefKeys.guestName) ?? '';
  }

  @override
  void dispose() {
    _serverText.dispose();
    _name.dispose();
    super.dispose();
  }

  void _useServer() {
    switch (parseServerUrl(_serverText.text)) {
      case ValidServerUrl(:final uri):
        setState(() {
          _server = uri;
          _serverError = null;
          _error = null;
        });
      case InvalidServerUrl(:final reason):
        setState(() => _serverError = reason);
    }
  }

  void _changeServer() => setState(() {
    _server = null;
    _error = null;
  });

  Future<void> _join(Uri server) async {
    final name = _name.text.trim();
    if (name.isEmpty || _joining) return;
    setState(() {
      _joining = true;
      _error = null;
    });
    final session = ref.read(sessionProvider.notifier);
    try {
      final r = await session.publicApi(server).guestJoinGroup(widget.code, name);
      await ref.read(sharedPreferencesProvider).setString(PrefKeys.guestName, name);
      session.startGuest(
        server,
        r.token,
        GuestPass(code: widget.code, name: name, memberId: r.memberId, expiresAt: r.expiresAt),
      );
      // Rebuild the group controller on the guest's socket first, then enter.
      ref.read(groupProvider);
      await ref.read(groupProvider.notifier).enterAsGuest(widget.code, r.memberId, r.state);
      if (mounted) context.goTo(AppRoutes.group);
    } catch (e) {
      if (mounted) {
        setState(() => _error = groupErrorText(e));
        if (e is ForbiddenException) ref.invalidate(guestLookupProvider((server, widget.code)));
      }
    } finally {
      if (mounted) setState(() => _joining = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final guest = ref.watch(sessionProvider.select((s) => s.guest));
    final server = _server;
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
                child: switch (server) {
                  _ when guest != null => _AlreadyGuest(pass: guest, code: widget.code),
                  null => _ServerStep(
                    controller: _serverText,
                    error: _serverError,
                    code: widget.code,
                    onContinue: _useServer,
                  ),
                  final s => _lookupView(s),
                },
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _lookupView(Uri server) {
    final lookup = ref.watch(guestLookupProvider((server, widget.code)));
    return switch (lookup) {
      AsyncValue(:final value?) => _GuestInvite(
        info: value,
        server: server,
        name: _name,
        joining: _joining,
        error: _error,
        onJoin: () => _join(server),
        onChangeServer: _changeServer,
      ),
      AsyncValue(error: NotFoundException()) => InviteCard(
        children: [
          EmptyState(
            icon: Icons.event_busy_rounded,
            title: 'This session isn’t on',
            message: 'It ended, or the code ${widget.code} is wrong. Ask for a fresh invite.',
          ),
          _ServerLine(server: server, onChange: _changeServer),
          const SizedBox(height: Space.sm),
          const _NotNow(),
        ],
      ),
      AsyncValue(:final error?) => InviteCard(
        children: [
          ErrorState(error: error, onRetry: () => ref.invalidate(guestLookupProvider((server, widget.code)))),
          _ServerLine(server: server, onChange: _changeServer),
          const SizedBox(height: Space.sm),
          const _NotNow(),
        ],
      ),
      _ => const Center(child: CircularProgressIndicator()),
    };
  }
}

/// "Not now": back to the sign-in screen.
class _NotNow extends StatelessWidget {
  const _NotNow();

  @override
  Widget build(BuildContext context) =>
      MesicButton.ghost(label: 'Not now', expand: true, onPressed: () => context.go(AppRoutes.login));
}

/// Signs in, then comes back to this invite.
void _signIn(BuildContext context, String code) =>
    context.go('${AppRoutes.login}?from=${Uri.encodeComponent(AppRoutes.join(code))}');

class _ServerLine extends StatelessWidget {
  const _ServerLine({required this.server, required this.onChange});
  final Uri server;
  final VoidCallback onChange;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(Icons.dns_rounded, size: 16, color: c.textTertiary),
        const SizedBox(width: Space.xs),
        Flexible(
          child: Text(
            displayServer(server),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.text.caption.copyWith(color: c.textSecondary),
          ),
        ),
        TextButton(onPressed: onChange, child: const Text('Change')),
      ],
    );
  }
}

/// No server known yet (an invite without `?server=` and no earlier sign-in).
class _ServerStep extends StatelessWidget {
  const _ServerStep({required this.controller, required this.error, required this.code, required this.onContinue});
  final TextEditingController controller;
  final String? error;
  final String code;
  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    final c = context.colors;
    return InviteCard(
      children: [
        Text(
          'Join session $code',
          textAlign: TextAlign.center,
          style: t.headline.copyWith(fontWeight: FontWeight.w900, letterSpacing: -0.5),
        ),
        const SizedBox(height: Space.xs),
        Text(
          'Which Mesic server is the session on? It’s in the invite link.',
          textAlign: TextAlign.center,
          style: t.body.copyWith(color: c.textSecondary),
        ),
        const SizedBox(height: Space.xl),
        TextField(
          key: const ValueKey('guest-server'),
          controller: controller,
          autocorrect: false,
          keyboardType: TextInputType.url,
          textInputAction: TextInputAction.go,
          onSubmitted: (_) => onContinue(),
          decoration: InputDecoration(
            labelText: 'Server address',
            hintText: 'music.example.com',
            prefixIcon: const Icon(Icons.dns_rounded),
            errorText: error,
          ),
        ),
        const SizedBox(height: Space.xl),
        MesicButton.primary(label: 'Continue', size: ButtonSize.large, expand: true, onPressed: onContinue),
        const SizedBox(height: Space.sm),
        const _NotNow(),
      ],
    );
  }
}

class _GuestInvite extends StatelessWidget {
  const _GuestInvite({
    required this.info,
    required this.server,
    required this.name,
    required this.joining,
    required this.error,
    required this.onJoin,
    required this.onChangeServer,
  });
  final GroupLookup info;
  final Uri server;
  final TextEditingController name;
  final bool joining;
  final String? error;
  final VoidCallback onJoin;
  final VoidCallback onChangeServer;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    final c = context.colors;
    final blocked = info.full || info.locked;
    return InviteCard(
      children: [
        InviteSummary(info: info),
        const SizedBox(height: Space.sm),
        _ServerLine(server: server, onChange: onChangeServer),
        if (!info.guestJoinEnabled) ...[
          const SizedBox(height: Space.md),
          const InviteNote(icon: Icons.no_accounts_rounded, text: 'This server doesn’t allow guests. Sign in to join.'),
          const SizedBox(height: Space.xl),
          MesicButton.primary(
            label: 'Sign in',
            icon: Icons.login_rounded,
            size: ButtonSize.large,
            expand: true,
            onPressed: () => _signIn(context, info.code),
          ),
        ] else ...[
          if (info.locked) ...[
            const SizedBox(height: Space.md),
            const InviteNote(icon: Icons.lock_rounded, text: 'The host locked this session: nobody new can join.'),
          ] else if (info.full) ...[
            const SizedBox(height: Space.md),
            const InviteNote(icon: Icons.group_off_rounded, text: 'This session is full.'),
          ],
          const SizedBox(height: Space.lg),
          TextField(
            key: const ValueKey('guest-name'),
            controller: name,
            enabled: !blocked,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.go,
            maxLength: guestNameMax,
            maxLengthEnforcement: MaxLengthEnforcement.enforced,
            onSubmitted: (_) => onJoin(),
            decoration: const InputDecoration(
              labelText: 'Your name',
              hintText: 'What the others see',
              prefixIcon: Icon(Icons.badge_rounded),
            ),
          ),
          if (error != null) ...[
            const SizedBox(height: Space.sm),
            Text(
              error!,
              textAlign: TextAlign.center,
              style: t.bodySmall.copyWith(color: c.danger),
            ),
          ],
          const SizedBox(height: Space.lg),
          ValueListenableBuilder(
            valueListenable: name,
            builder: (context, v, _) => MesicButton.primary(
              label: 'Join as guest',
              icon: Icons.login_rounded,
              size: ButtonSize.large,
              expand: true,
              loading: joining,
              onPressed: blocked || joining || v.text.trim().isEmpty ? null : onJoin,
            ),
          ),
          const SizedBox(height: Space.xs),
          TextButton(onPressed: () => _signIn(context, info.code), child: const Text('I have an account: sign in')),
        ],
        const SizedBox(height: Space.xs),
        const _NotNow(),
      ],
    );
  }
}

/// A guest opened another invite: one session per guest pass.
class _AlreadyGuest extends StatelessWidget {
  const _AlreadyGuest({required this.pass, required this.code});
  final GuestPass pass;
  final String code;

  @override
  Widget build(BuildContext context) {
    final same = pass.code == code;
    return InviteCard(
      children: [
        InviteNote(
          icon: Icons.groups_rounded,
          text: same
              ? 'You’re in this session as ${pass.name}.'
              : 'You’re a guest in session ${pass.code}. Leave it first to join $code.',
        ),
        const SizedBox(height: Space.xl),
        MesicButton.primary(
          label: same ? 'Open the session' : 'Back to your session',
          icon: Icons.arrow_forward_rounded,
          expand: true,
          onPressed: () => context.goTo(AppRoutes.group),
        ),
      ],
    );
  }
}
