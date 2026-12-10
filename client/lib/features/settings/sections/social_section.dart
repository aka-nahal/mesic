// Friends & privacy: share what you play, your public share links, scrobbling to ListenBrainz
// and Last.fm.
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/api/api_error.dart';
import '../../../core/auth/session.dart';
import '../../../core/models/models.dart';
import '../../../core/router/routes.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/widgets.dart';
import '../settings_state.dart';
import '../settings_widgets.dart';

class SocialSection extends ConsumerWidget {
  const SocialSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final privacy = ref.watch(privacyProvider);
    final share = privacy.value?.shareActivity;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsGroup(
          title: 'Friends',
          footer: privacy.hasError ? "Couldn't load your sharing setting right now." : null,
          children: [
            SettingsSwitch(
              icon: Icons.podcasts_rounded,
              title: "Share what I'm playing",
              subtitle: 'People on this server who share too see it in Friends',
              value: share ?? false,
              onChanged: share == null
                  ? null
                  : (on) async {
                      try {
                        await ref.read(privacyProvider.notifier).setShare(on);
                      } catch (e) {
                        if (context.mounted) showToast(context, ApiException.from(e).message, error: true);
                      }
                    },
            ),
            SettingsTile(
              icon: Icons.group_rounded,
              title: 'Friends',
              subtitle: 'What people on this server are listening to',
              chevron: true,
              onTap: () => context.open(AppRoutes.friends),
            ),
            const _ShareLinksTile(),
          ],
        ),
        const _ScrobbleGroup(),
      ],
    );
  }
}

class _ScrobbleGroup extends ConsumerWidget {
  const _ScrobbleGroup();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scrobble = ref.watch(scrobbleProvider);
    return switch (scrobble) {
      AsyncValue(:final value?) => SettingsGroup(
        title: 'Scrobbling',
        footer: value.pending > 0
            ? '${value.pending} scrobble${value.pending == 1 ? '' : 's'} waiting to be sent'
            : 'Your server sends what you play; it keeps going when this device is offline.',
        children: [
          _ListenBrainzBlock(status: value),
          _LastfmTile(status: value),
        ],
      ),
      AsyncValue(hasValue: true) => const SettingsGroup(
        title: 'Scrobbling',
        children: [SettingsTile(icon: Icons.cloud_off_rounded, title: "Scrobbling isn't available on this server")],
      ),
      AsyncValue(:final error?) => SettingsGroup(
        title: 'Scrobbling',
        children: [
          SettingsTile(
            icon: Icons.error_outline_rounded,
            title: "Couldn't load scrobbling",
            subtitle: ApiException.from(error).message,
            trailing: MesicButton.ghost(
              label: 'Retry',
              size: ButtonSize.small,
              onPressed: () => ref.invalidate(scrobbleProvider),
            ),
          ),
        ],
      ),
      _ => const SettingsGroup(
        title: 'Scrobbling',
        children: [Padding(padding: EdgeInsets.all(Space.lg), child: SkeletonBox(height: 60))],
      ),
    };
  }
}

class _ListenBrainzBlock extends ConsumerStatefulWidget {
  const _ListenBrainzBlock({required this.status});
  final ScrobbleStatus status;

  @override
  ConsumerState<_ListenBrainzBlock> createState() => _ListenBrainzBlockState();
}

class _ListenBrainzBlockState extends ConsumerState<_ListenBrainzBlock> {
  final _token = TextEditingController();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _token.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _token.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final token = _token.text.trim();
    setState(() => _busy = true);
    try {
      await ref.read(scrobbleProvider.notifier).setListenBrainz(token);
      _token.clear();
      if (mounted) showToast(context, token.isEmpty ? 'ListenBrainz unlinked' : 'ListenBrainz linked');
    } catch (e) {
      if (mounted) showToast(context, ApiException.from(e).message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final linked = widget.status.listenbrainz;
    final typed = _token.text.trim().isNotEmpty;
    return SettingsBlock(
      icon: Icons.graphic_eq_rounded,
      title: 'ListenBrainz',
      subtitle: 'Paste your user token from listenbrainz.org/settings',
      trailing: StatusTag(linked ? 'Linked' : 'Not linked', on: linked),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _token,
              enabled: !_busy,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              style: context.text.body,
              onSubmitted: (_) => typed ? _save() : null,
              decoration: InputDecoration(
                isDense: true,
                hintText: linked ? 'New token' : 'User token',
                prefixIcon: Icon(Icons.key_rounded, color: context.colors.textSecondary, size: 20),
              ),
            ),
          ),
          const SizedBox(width: Space.sm),
          if (typed || !linked)
            MesicButton.primary(label: 'Save', loading: _busy, onPressed: typed ? _save : null)
          else
            MesicButton.ghost(label: 'Unlink', onPressed: _busy ? null : _save),
        ],
      ),
    );
  }
}

class _LastfmTile extends ConsumerStatefulWidget {
  const _LastfmTile({required this.status});
  final ScrobbleStatus status;

  @override
  ConsumerState<_LastfmTile> createState() => _LastfmTileState();
}

class _LastfmTileState extends ConsumerState<_LastfmTile> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } catch (e) {
      if (mounted) showToast(context, ApiException.from(e).message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.status;
    final ctl = ref.read(scrobbleProvider.notifier);
    return SettingsTile(
      icon: Icons.radio_rounded,
      iconColor: context.colors.danger,
      title: 'Last.fm',
      subtitle: s.lastfm
          ? 'Scrobbling to your Last.fm profile'
          : s.lastfmAvailable
          ? 'Sign in on last.fm, then come back to Mesic'
          : 'Not set up on this server',
      trailing: s.lastfm
          ? MesicButton.ghost(
              label: 'Disconnect',
              size: ButtonSize.small,
              onPressed: _busy ? null : () => _run(ctl.unlinkLastfm),
            )
          : s.lastfmAvailable
          ? MesicButton.tonal(
              label: 'Connect',
              size: ButtonSize.small,
              onPressed: _busy
                  ? null
                  : () => _run(() async {
                      final url = await ctl.lastfmAuthUrl();
                      await launchUrl(url, mode: LaunchMode.externalApplication);
                    }),
            )
          : const StatusTag('Unavailable'),
    );
  }
}

class _ShareLinksTile extends ConsumerWidget {
  const _ShareLinksTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final links = ref.watch(shareLinksProvider);
    final n = links.value?.length;
    return SettingsTile(
      icon: Icons.link_rounded,
      title: 'Share links',
      subtitle: switch (n) {
        null when links.hasError => "Couldn't load your share links",
        null => 'Links you shared to songs, albums and playlists',
        0 => 'You have no share links',
        1 => '1 link anyone can open',
        _ => '$n links anyone can open',
      },
      chevron: true,
      onTap: () => showMesicSheet<void>(context, title: 'Share links', builder: (_) => const ShareLinksList()),
    );
  }
}

/// Your share links: copy one, or delete it so it stops working.
class ShareLinksList extends ConsumerWidget {
  const ShareLinksList({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final links = ref.watch(shareLinksProvider);
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.lg),
      child: switch (links) {
        AsyncValue(:final value?) when value.isEmpty => Padding(
          padding: const EdgeInsets.symmetric(vertical: Space.xxl),
          child: Text(
            'Share a song, album or playlist from its menu to get a link anyone can open.',
            style: t.body.copyWith(color: c.textSecondary),
            textAlign: TextAlign.center,
          ),
        ),
        AsyncValue(:final value?) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [for (final l in value) _ShareLinkRow(link: l)],
        ),
        AsyncValue(:final error?) => Padding(
          padding: const EdgeInsets.symmetric(vertical: Space.xxl),
          child: Text(ApiException.from(error).message, style: t.body.copyWith(color: c.danger)),
        ),
        _ => const Padding(
          padding: EdgeInsets.all(Space.xxl),
          child: Center(child: CircularProgressIndicator()),
        ),
      },
    );
  }
}

class _ShareLinkRow extends ConsumerStatefulWidget {
  const _ShareLinkRow({required this.link});
  final ShareLink link;

  @override
  ConsumerState<_ShareLinkRow> createState() => _ShareLinkRowState();
}

class _ShareLinkRowState extends ConsumerState<_ShareLinkRow> {
  bool _busy = false;

  Future<void> _delete() async {
    setState(() => _busy = true);
    try {
      await ref.read(apiProvider).deleteShare(widget.link.token);
      ref.invalidate(shareLinksProvider);
      if (mounted) showToast(context, 'Link deleted. It no longer opens.');
    } catch (e) {
      if (mounted) showToast(context, ApiException.from(e).message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.link;
    final c = context.colors;
    final t = context.text;
    final url = ref.read(apiProvider).resolve(l.url).toString();
    final expires = l.expiresAt == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(l.expiresAt! * (l.expiresAt! < 100000000000 ? 1000 : 1));
    final kind = switch (l.kind) {
      ShareKind.track => 'Song',
      ShareKind.album => 'Album',
      ShareKind.playlist => 'Playlist',
      null => 'Link',
    };
    final details = [
      kind,
      '${l.views} ${l.views == 1 ? 'view' : 'views'}',
      if (expires != null) 'until ${MaterialLocalizations.of(context).formatMediumDate(expires)}',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.xs),
      child: Row(
        children: [
          SettingsIcon(switch (l.kind) {
            ShareKind.track => Icons.music_note_rounded,
            ShareKind.album => Icons.album_rounded,
            ShareKind.playlist => Icons.queue_music_rounded,
            null => Icons.link_rounded,
          }),
          const SizedBox(width: Space.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l.title.isEmpty ? url : l.title, style: t.bodyStrong, overflow: TextOverflow.ellipsis),
                Text(
                  details,
                  style: t.caption.copyWith(color: c.textSecondary),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          CircleIconButton(
            icon: Icons.copy_rounded,
            tooltip: 'Copy link',
            size: 36,
            onPressed: () {
              Clipboard.setData(ClipboardData(text: url));
              showToast(context, 'Link copied');
            },
          ),
          CircleIconButton(
            icon: Icons.delete_outline_rounded,
            tooltip: 'Delete link',
            size: 36,
            iconColor: c.danger,
            onPressed: _busy ? null : _delete,
          ),
        ],
      ),
    );
  }
}
