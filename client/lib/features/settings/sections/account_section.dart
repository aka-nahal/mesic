// Account & server: who is signed in, where, the server's version, admin panel, sign out.
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/api/server_url.dart';
import '../../../core/auth/session.dart';
import '../../../core/offline/offline_providers.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/util/format.dart';
import '../../../core/widgets/widgets.dart';
import '../settings_state.dart';
import '../settings_widgets.dart';

/// Gradient avatar with the user's initial.
class AccountAvatar extends StatelessWidget {
  const AccountAvatar({super.key, required this.name, this.size = 56});
  final String name;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: const BoxDecoration(shape: BoxShape.circle, gradient: Brand.signature),
    alignment: Alignment.center,
    child: Text(
      name.isEmpty ? '?' : name.characters.first.toUpperCase(),
      style: (size >= 56 ? context.text.titleLarge : context.text.title).copyWith(color: Colors.white),
    ),
  );
}

/// The account card at the top of Settings (phone list and desktop sidebar).
class AccountCard extends ConsumerWidget {
  const AccountCard({super.key, this.onTap, this.compact = false});
  final VoidCallback? onTap;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final session = ref.watch(sessionProvider);
    final user = session.user;
    final name = user?.username ?? '';
    final deviceOnly = session.isDeviceOnly;
    return Pressable(
      onTap: onTap,
      borderRadius: Radii.circular(Radii.lg),
      scale: 0.98,
      child: Container(
        padding: EdgeInsets.all(compact ? Space.md : Space.xl),
        decoration: BoxDecoration(
          borderRadius: Radii.circular(Radii.lg),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [c.accent.withValues(alpha: 0.22), Brand.violet.withValues(alpha: 0.12), c.surface],
            stops: const [0, 0.45, 1],
          ),
          border: Border.all(color: c.outline),
        ),
        child: Row(
          children: [
            if (deviceOnly)
              Container(
                width: compact ? 44 : 56,
                height: compact ? 44 : 56,
                decoration: BoxDecoration(shape: BoxShape.circle, color: c.accentSoft),
                child: Icon(Icons.library_music_rounded, color: c.accentStrong, size: compact ? 22 : 28),
              )
            else
              AccountAvatar(name: name, size: compact ? 44 : 56),
            SizedBox(width: compact ? Space.md : Space.lg),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(deviceOnly ? 'No server' : name, style: t.title, overflow: TextOverflow.ellipsis),
                      ),
                      if (user?.isAdmin ?? false) ...[const SizedBox(width: Space.sm), const Tag('ADMIN')],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    deviceOnly
                        ? 'Playing the music on this device'
                        : session.server == null
                        ? ''
                        : displayServer(session.server!),
                    style: t.bodySmall.copyWith(color: c.textSecondary),
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            if (onTap != null) Icon(Icons.chevron_right_rounded, color: c.textTertiary),
          ],
        ),
      ),
    );
  }
}

class AccountSection extends ConsumerWidget {
  const AccountSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    if (session.isDeviceOnly) return const _ConnectServer();
    final user = session.user;
    final server = session.server;
    final version = ref.watch(serverVersionProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const AccountCard(),
        const SizedBox(height: Space.xxl),
        SettingsGroup(
          title: 'Server',
          children: [
            SettingsTile(
              icon: Icons.dns_rounded,
              title: server == null ? 'No server' : displayServer(server),
              subtitle: switch (version) {
                AsyncValue(:final value?) =>
                  'Mesic ${value.version}${value.commit == null ? '' : ' · ${value.commit!.substring(0, value.commit!.length.clamp(0, 7))}'}',
                AsyncValue(hasError: true) => 'Unreachable right now',
                _ => 'Checking…',
              },
              trailing: CircleIconButton(
                icon: Icons.copy_rounded,
                tooltip: 'Copy address',
                size: 36,
                onPressed: server == null
                    ? null
                    : () {
                        Clipboard.setData(ClipboardData(text: server.toString()));
                        showToast(context, 'Server address copied');
                      },
              ),
            ),
            SettingsTile(
              icon: Icons.person_rounded,
              title: 'Signed in as ${user?.username ?? ''}',
              subtitle: (user?.isAdmin ?? false) ? 'Administrator' : 'Listener',
            ),
            if ((user?.isAdmin ?? false) && server != null)
              SettingsTile(
                icon: Icons.admin_panel_settings_rounded,
                title: 'Server admin',
                subtitle: 'Users, library scans, transcoding (opens in your browser)',
                chevron: true,
                onTap: () => launchUrl(server.resolve('admin'), mode: LaunchMode.externalApplication),
              ),
          ],
        ),
        const SignOutGroup(),
      ],
    );
  }
}

class SignOutGroup extends ConsumerWidget {
  const SignOutGroup({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => ref.watch(sessionProvider.select((s) => s.isDeviceOnly))
      ? const _ConnectServer(card: false)
      : SettingsGroup(
          children: [
            SettingsTile(
              icon: Icons.logout_rounded,
              title: 'Sign out',
              destructive: true,
              onTap: () => confirmSignOut(context, ref),
            ),
          ],
        );
}

Future<void> confirmSignOut(BuildContext context, WidgetRef ref) async {
  final c = context.colors;
  final server = ref.read(sessionProvider).server;
  final downloads = ref.read(downloadsProvider);
  final where = server == null ? '' : ' on ${displayServer(server)}';
  final ok = await showDialog<bool>(
    context: context,
    barrierColor: c.overlay,
    builder: (ctx) => AlertDialog(
      backgroundColor: c.surfaceRaised,
      shape: RoundedRectangleBorder(borderRadius: Radii.circular(Radii.xl)),
      title: Text('Sign out?', style: ctx.text.titleLarge),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Playback stops and this device forgets your session$where.',
            style: ctx.text.body.copyWith(color: c.textSecondary),
          ),
          // Signing out wipes downloads (they are encrypted for this account and device).
          if (downloads.items.isNotEmpty || !downloads.ready) ...[
            const SizedBox(height: Space.md),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.download_for_offline_rounded, size: 18, color: c.warning),
                const SizedBox(width: Space.sm),
                Expanded(
                  child: Text(
                    downloads.items.isEmpty
                        // Not loaded yet: there may be some.
                        ? 'Any downloads on this device will be deleted too.'
                        : 'All ${plural(downloads.items.length, 'download')} on this device '
                              '(${_megabytes(downloads.usedBytes)}) will be deleted. Download them again after '
                              'signing back in.',
                    style: ctx.text.body.copyWith(color: c.textPrimary),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
      actions: [
        MesicButton.ghost(label: 'Cancel', onPressed: () => Navigator.of(ctx).pop(false)),
        MesicButton.primary(label: 'Sign out', onPressed: () => Navigator.of(ctx).pop(true)),
      ],
    ),
  );
  if (ok ?? false) await ref.read(sessionProvider.notifier).logout();
}

String _megabytes(int bytes) {
  final mb = bytes / (1024 * 1024);
  return mb >= 1024 ? '${(mb / 1024).toStringAsFixed(1)} GB' : '${mb < 10 ? mb.toStringAsFixed(1) : mb.round()} MB';
}

/// Without a server: what that means, and connecting one.
class _ConnectServer extends ConsumerWidget {
  const _ConnectServer({this.card = true});
  final bool card;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (card) ...[const AccountCard(), const SizedBox(height: Space.xxl)],
      SettingsGroup(
        title: card ? 'Server' : null,
        footer: card
            ? 'With a Mesic server you get your whole library on every device, downloads, playlists, '
                  'mixes and friends. Songs you liked on this device stay.'
            : null,
        children: [
          SettingsTile(
            icon: Icons.dns_rounded,
            title: 'Connect a server',
            subtitle: 'Sign in to your Mesic server',
            chevron: true,
            onTap: () => ref.read(sessionProvider.notifier).connectServer(),
          ),
        ],
      ),
    ],
  );
}
