// Friends & privacy: share what you play; scrobbling to ListenBrainz and Last.fm.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/api/api_error.dart';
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
