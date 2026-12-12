// Settings. Phone: account card and grouped rows; each category opens as its own page
// (`/settings?s=<id>`, back returns). Desktop: category list on the left, the category on the
// right. `?lastfm_token=` (from the mesic://lastfm callback) completes the Last.fm link.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api/api_error.dart';
import '../../core/auth/session.dart';
import '../../core/platform/updates.dart';
import '../../core/router/routes.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';
import 'sections/about_section.dart';
import 'sections/account_section.dart';
import 'sections/appearance_section.dart';
import 'sections/downloads_section.dart';
import 'sections/playback_section.dart';
import 'sections/quality_section.dart';
import 'sections/social_section.dart';
import 'settings_state.dart';
import 'settings_widgets.dart';

enum SettingsCategory {
  account('account', 'Account & server', Icons.account_circle_rounded, 'Your server and sign-in'),
  playback('playback', 'Playback', Icons.play_circle_rounded, 'Volume, autoplay, sleep timer, sync'),
  quality('quality', 'Audio quality', Icons.graphic_eq_rounded, 'Streaming on Wi-Fi and mobile data'),
  downloads('downloads', 'Downloads & storage', Icons.download_for_offline_rounded, 'Offline music on this device'),
  appearance('appearance', 'Appearance', Icons.palette_rounded, 'Theme, true black, dynamic colour'),
  social('social', 'Friends & privacy', Icons.people_alt_rounded, 'Sharing and scrobbling'),
  about('about', 'About & updates', Icons.info_rounded, 'Version, updates, licences');

  const SettingsCategory(this.id, this.label, this.icon, this.blurb);
  final String id;
  final String label;
  final IconData icon;
  final String blurb;

  static SettingsCategory? parse(String? id) {
    for (final c in values) {
      if (c.id == id) return c;
    }
    return null;
  }
}

/// The categories shown: without a server, only the ones that apply to this device.
List<SettingsCategory> settingsCategoriesFor({required bool deviceOnly}) => deviceOnly
    ? const [SettingsCategory.account, SettingsCategory.playback, SettingsCategory.appearance, SettingsCategory.about]
    : SettingsCategory.values;

/// Two panes once the content area is this wide.
const _twoPaneWidth = 760.0;

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  SettingsCategory? _selected;
  bool _handledToken = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final q = GoRouterState.of(context).uri.queryParameters;
    _selected ??= SettingsCategory.parse(q['s']);
    final token = q['lastfm_token'];
    if (token != null && !_handledToken) {
      _handledToken = true;
      _selected = SettingsCategory.social;
      WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_completeLastfm(token)));
    }
  }

  Future<void> _completeLastfm(String token) async {
    try {
      final name = await ref.read(scrobbleProvider.notifier).completeLastfm(token);
      // null: a link this app didn't ask for (e.g. from a web page). Ignored on purpose.
      if (name == null) return;
      if (mounted) showToast(context, name.isEmpty ? 'Last.fm linked' : 'Last.fm linked as $name');
    } catch (e) {
      if (mounted) showToast(context, ApiException.from(e).message, error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth >= _twoPaneWidth) {
          return _TwoPane(
            selected: _selected ?? SettingsCategory.account,
            onSelect: (c) => setState(() => _selected = c),
          );
        }
        final q = GoRouterState.of(context).uri.queryParameters;
        final page = SettingsCategory.parse(q['s']) ?? (q.containsKey('lastfm_token') ? SettingsCategory.social : null);
        return page == null ? const _PhoneIndex() : _PhonePage(category: page);
      },
    );
  }
}

/// The content of one category.
Widget sectionBody(SettingsCategory c, {void Function(SettingsCategory)? go}) => switch (c) {
  SettingsCategory.account => const AccountSection(),
  SettingsCategory.playback => const PlaybackSection(),
  SettingsCategory.quality => const QualitySection(),
  SettingsCategory.downloads => DownloadsSection(onQuality: go == null ? null : () => go(SettingsCategory.quality)),
  SettingsCategory.appearance => const AppearanceSection(),
  SettingsCategory.social => const SocialSection(),
  SettingsCategory.about => const AboutSection(),
};

// ---------- phone ----------

class _PhoneIndex extends ConsumerWidget {
  const _PhoneIndex();

  void _open(BuildContext context, SettingsCategory c) => context.push('${AppRoutes.settings}?s=${c.id}');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final g = Space.gutter(context);
    final update = ref.watch(updateControllerProvider);
    final deviceOnly = ref.watch(sessionProvider.select((s) => s.isDeviceOnly));
    SettingsTile row(SettingsCategory c, {Widget? trailing}) => SettingsTile(
      icon: c.icon,
      title: c.label,
      subtitle: c.blurb,
      chevron: true,
      trailing: trailing,
      onTap: () => _open(context, c),
    );
    return MesicPage(
      title: 'Settings',
      slivers: [
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: g),
          sliver: SliverList.list(
            children: [
              AccountCard(onTap: () => _open(context, SettingsCategory.account)),
              const SizedBox(height: Space.xxl),
              SettingsGroup(
                title: 'Listening',
                children: [
                  row(SettingsCategory.playback),
                  if (!deviceOnly) ...[row(SettingsCategory.quality), row(SettingsCategory.downloads)],
                ],
              ),
              SettingsGroup(
                title: 'You',
                children: [row(SettingsCategory.appearance), if (!deviceOnly) row(SettingsCategory.social)],
              ),
              SettingsGroup(
                title: 'App',
                children: [
                  row(
                    SettingsCategory.about,
                    trailing: update.available == null ? null : const Tag('UPDATE', filled: true),
                  ),
                ],
              ),
              const SignOutGroup(),
            ],
          ),
        ),
      ],
    );
  }
}

class _PhonePage extends StatelessWidget {
  const _PhonePage({required this.category});
  final SettingsCategory category;

  @override
  Widget build(BuildContext context) {
    final g = Space.gutter(context);
    return MesicPage(
      title: category.label,
      slivers: [
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: g),
          sliver: SliverToBoxAdapter(
            child: sectionBody(category, go: (c) => context.pushReplacement('${AppRoutes.settings}?s=${c.id}')),
          ),
        ),
      ],
    );
  }
}

// ---------- desktop ----------

class _TwoPane extends ConsumerWidget {
  const _TwoPane({required this.selected, required this.onSelect});
  final SettingsCategory selected;
  final ValueChanged<SettingsCategory> onSelect;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final top = MediaQuery.paddingOf(context).top;
    final bottom = context.shellBottomInset;
    final update = ref.watch(updateControllerProvider);
    final deviceOnly = ref.watch(sessionProvider.select((s) => s.isDeviceOnly));
    return Padding(
      padding: EdgeInsets.only(top: top),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 300,
            child: ListView(
              padding: EdgeInsets.fromLTRB(Space.xxl, Space.x3, Space.md, bottom + Space.xxl),
              children: [
                Text('Settings', style: t.headlineLarge),
                const SizedBox(height: Space.xxl),
                AccountCard(compact: true, onTap: () => onSelect(SettingsCategory.account)),
                const SizedBox(height: Space.lg),
                for (final cat in settingsCategoriesFor(deviceOnly: deviceOnly))
                  _NavRow(
                    category: cat,
                    selected: cat == selected,
                    badge: cat == SettingsCategory.about && update.available != null,
                    onTap: () => onSelect(cat),
                  ),
                const SizedBox(height: Space.lg),
                Divider(color: c.outline),
                const SizedBox(height: Space.sm),
                if (deviceOnly)
                  _NavButton(
                    icon: Icons.dns_rounded,
                    label: 'Connect a server',
                    color: c.accentStrong,
                    onTap: () => ref.read(sessionProvider.notifier).connectServer(),
                  )
                else
                  _NavButton(
                    icon: Icons.logout_rounded,
                    label: 'Sign out',
                    color: c.danger,
                    onTap: () => confirmSignOut(context, ref),
                  ),
              ],
            ),
          ),
          VerticalDivider(width: 1, color: c.outline),
          Expanded(
            child: AnimatedSwitcher(
              duration: Motion.medium,
              switchInCurve: Motion.emphasized,
              switchOutCurve: Curves.easeIn,
              transitionBuilder: (child, a) => FadeTransition(
                opacity: a,
                child: SlideTransition(
                  position: Tween(begin: const Offset(0, 0.012), end: Offset.zero).animate(a),
                  child: child,
                ),
              ),
              child: _DetailPane(key: ValueKey(selected), category: selected, onSelect: onSelect),
            ),
          ),
        ],
      ),
    );
  }
}

class _DetailPane extends StatelessWidget {
  const _DetailPane({super.key, required this.category, required this.onSelect});
  final SettingsCategory category;
  final ValueChanged<SettingsCategory> onSelect;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return Align(
      alignment: Alignment.topLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          padding: EdgeInsets.fromLTRB(Space.x4, Space.x3 + 6, Space.x4, context.shellBottomInset + Space.x4),
          children: [
            Row(
              children: [
                SettingsIcon(category.icon, size: 44),
                const SizedBox(width: Space.lg),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(category.label, style: t.headline),
                      Text(category.blurb, style: t.bodySmall.copyWith(color: c.textSecondary)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: Space.x3),
            sectionBody(category, go: onSelect),
          ],
        ),
      ),
    );
  }
}

class _NavRow extends StatelessWidget {
  const _NavRow({required this.category, required this.selected, required this.onTap, this.badge = false});
  final SettingsCategory category;
  final bool selected;
  final bool badge;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) =>
      _NavButton(icon: category.icon, label: category.label, selected: selected, badge: badge, onTap: onTap);
}

class _NavButton extends StatelessWidget {
  const _NavButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.selected = false,
    this.badge = false,
    this.color,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool selected;
  final bool badge;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final fg = color ?? (selected ? c.textPrimary : c.textSecondary);
    return Semantics(
      selected: selected,
      button: true,
      child: Pressable(
        onTap: onTap,
        borderRadius: Radii.circular(Radii.sm),
        scale: 0.98,
        builder: (context, hovered, child) => AnimatedContainer(
          duration: Motion.fast,
          margin: const EdgeInsets.only(bottom: 2),
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: Space.md),
          decoration: BoxDecoration(
            color: selected
                ? c.accent.withValues(alpha: 0.14)
                : hovered
                ? c.textPrimary.withValues(alpha: 0.06)
                : Colors.transparent,
            borderRadius: Radii.circular(Radii.sm),
          ),
          child: child,
        ),
        child: Row(
          children: [
            AnimatedContainer(
              duration: Motion.fast,
              width: 3,
              height: selected ? 18 : 0,
              margin: const EdgeInsets.only(right: Space.md),
              decoration: BoxDecoration(color: c.accent, borderRadius: Radii.circular(2)),
            ),
            Icon(icon, size: 20, color: selected ? c.accentStrong : fg),
            const SizedBox(width: Space.md),
            Expanded(
              child: Text(
                label,
                style: context.text.bodyStrong.copyWith(color: fg),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (badge)
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle),
              ),
          ],
        ),
      ),
    );
  }
}
