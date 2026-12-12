// Desktop sidebar: brand, destinations, the user's playlists, account.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/social/friends/friend_requests.dart' show incomingFriendRequestsProvider;
import '../api/server_url.dart';
import '../auth/session.dart';
import '../models/models.dart';
import '../router/routes.dart';
import '../theme/app_theme.dart';
import '../theme/tokens.dart';
import '../widgets/widgets.dart';
import 'destinations.dart';

/// The user's playlists as listed in the sidebar. Invalidate after creating, renaming or
/// deleting a playlist: `ref.invalidate(sidebarPlaylistsProvider)`.
final sidebarPlaylistsProvider = FutureProvider<List<Playlist>>((ref) => ref.watch(apiProvider).playlists());

class Sidebar extends ConsumerWidget {
  const Sidebar({super.key, required this.location});
  final String location;

  static double widthFor(BuildContext context) => Breakpoints.isWide(context) ? 260 : 232;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    if (ref.watch(sessionProvider.select((s) => s.isDeviceOnly))) return _DeviceOnlySidebar(location: location);
    final playlists = ref.watch(sidebarPlaylistsProvider);
    final requests = ref.watch(incomingFriendRequestsProvider);
    return SizedBox(
      width: widthFor(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(Space.xl, Space.xl, Space.lg, Space.lg),
            child: Align(alignment: Alignment.centerLeft, child: MesicLogo(size: 26)),
          ),
          // Destinations and playlists scroll together, so a short window (900x700) never
          // pushes Settings and the account off the bottom.
          Expanded(
            child: CustomScrollView(
              slivers: [
                SliverList.list(
                  children: [
                    for (final d in Destinations.primary) _NavItem(d, location: location),
                    const _Section('Your music'),
                    for (final d in Destinations.yourMusic) _NavItem(d, location: location),
                    const _Section('Together'),
                    for (final d in Destinations.together)
                      _NavItem(d, location: location, badge: d == Destinations.friends ? requests : 0),
                    const _Section('Playlists'),
                  ],
                ),
                ...switch (playlists.value) {
                  null => const <Widget>[],
                  final list when list.isEmpty => [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(Space.xl, 0, Space.xl, Space.sm),
                      sliver: SliverToBoxAdapter(
                        child: Text(
                          'Playlists you make show up here.',
                          style: t.caption.copyWith(color: c.textTertiary),
                        ),
                      ),
                    ),
                  ],
                  final list => [
                    SliverPadding(
                      padding: const EdgeInsets.only(bottom: Space.sm),
                      sliver: SliverList.builder(
                        itemCount: list.length,
                        itemBuilder: (context, i) => _PlaylistItem(list[i], location: location),
                      ),
                    ),
                  ],
                },
              ],
            ),
          ),
          _NavItem(Destinations.settings, location: location),
          const _Account(),
        ],
      ),
    );
  }
}

/// Without a server: the music on this device and Settings, and a way to connect one.
class _DeviceOnlySidebar extends ConsumerWidget {
  const _DeviceOnlySidebar({required this.location});
  final String location;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.text;
    final c = context.colors;
    return SizedBox(
      width: Sidebar.widthFor(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(Space.xl, Space.xl, Space.lg, Space.lg),
            child: Align(alignment: Alignment.centerLeft, child: MesicLogo(size: 26)),
          ),
          _NavItem(Destinations.deviceMusic, location: location),
          const Spacer(),
          _NavItem(Destinations.settings, location: location),
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.md, Space.xs, Space.md, Space.md),
            child: _SideTile(
              selected: false,
              onTap: () => unawaited(ref.read(sessionProvider.notifier).connectServer()),
              leading: Icon(Icons.dns_rounded, size: 22, color: c.accentStrong),
              label: 'Connect a server',
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.xl, 0, Space.xl, Space.lg),
            child: Text('Playing the music on this computer', style: t.caption.copyWith(color: c.textTertiary)),
          ),
        ],
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.label);
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(Space.xl, Space.lg, Space.lg, Space.xs),
    child: Text(label.toUpperCase(), style: context.text.overline.copyWith(color: context.colors.textTertiary)),
  );
}

class _NavItem extends StatelessWidget {
  const _NavItem(this.d, {required this.location, this.badge = 0});
  final Destination d;
  final String location;

  /// Things waiting there (friend requests): a pink count after the label.
  final int badge;

  @override
  Widget build(BuildContext context) {
    final selected = d.matches(location);
    return _SideTile(
      selected: selected,
      onTap: () => context.goTo(d.route),
      leading: Icon(selected ? d.selectedIcon : d.icon, size: 22),
      label: d.label,
      badge: badge,
    );
  }
}

class _PlaylistItem extends StatelessWidget {
  const _PlaylistItem(this.p, {required this.location});
  final Playlist p;
  final String location;

  @override
  Widget build(BuildContext context) {
    final route = AppRoutes.playlist(p.id);
    return _SideTile(
      selected: location == route,
      onTap: () => context.open(route),
      leading: Artwork(coverId: p.coverId, size: 26, radius: 5, seed: p.name, icon: Icons.queue_music_rounded),
      label: p.name,
      dense: true,
    );
  }
}

class _SideTile extends StatelessWidget {
  const _SideTile({
    required this.selected,
    required this.onTap,
    required this.leading,
    required this.label,
    this.dense = false,
    this.badge = 0,
  });
  final bool selected;
  final VoidCallback onTap;
  final Widget leading;
  final String label;
  final bool dense;
  final int badge;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: 1),
      child: Pressable(
        onTap: onTap,
        scale: 1,
        child: const SizedBox.shrink(),
        builder: (context, hovered, _) => AnimatedContainer(
          duration: Motion.fast,
          height: dense ? 38 : 40,
          padding: const EdgeInsets.symmetric(horizontal: Space.md),
          decoration: BoxDecoration(
            // Mesic selection: a pink wash fading out to the right, with a pink edge.
            gradient: selected
                ? LinearGradient(colors: [c.accent.withValues(alpha: 0.22), c.accent.withValues(alpha: 0.04)])
                : null,
            color: selected ? null : (hovered ? c.surface : Colors.transparent),
            borderRadius: Radii.circular(Radii.sm),
          ),
          child: Row(
            children: [
              AnimatedContainer(
                duration: Motion.fast,
                width: 3,
                height: selected ? 18 : 0,
                margin: const EdgeInsets.only(right: Space.sm),
                decoration: BoxDecoration(color: c.accent, borderRadius: Radii.circular(Radii.pill)),
              ),
              IconTheme.merge(
                data: IconThemeData(color: selected ? c.accentStrong : (hovered ? c.textPrimary : c.textSecondary)),
                child: leading,
              ),
              const SizedBox(width: Space.md),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: (dense ? t.bodySmall : t.bodyStrong.copyWith(fontSize: 14)).copyWith(
                    color: selected || hovered ? c.textPrimary : c.textSecondary,
                    fontWeight: selected ? FontWeight.w700 : null,
                  ),
                ),
              ),
              if (badge > 0)
                Semantics(
                  label: '$badge waiting',
                  child: Container(
                    constraints: const BoxConstraints(minWidth: 20),
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    decoration: BoxDecoration(color: c.accent, borderRadius: Radii.circular(Radii.pill)),
                    child: Text(
                      badge > 99 ? '99+' : '$badge',
                      textAlign: TextAlign.center,
                      style: t.caption.copyWith(color: c.onAccent, fontWeight: FontWeight.w800),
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

class _Account extends ConsumerWidget {
  const _Account();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final session = ref.watch(sessionProvider);
    final user = session.user;
    if (user == null) return const SizedBox(height: Space.md);
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.md, Space.xs, Space.md, Space.md),
      child: Row(
        children: [
          CircleAvatar(
            radius: 16,
            backgroundColor: c.accentSoft,
            child: Text(
              user.username.isEmpty ? '?' : user.username[0].toUpperCase(),
              style: t.label.copyWith(color: c.accentStrong),
            ),
          ),
          const SizedBox(width: Space.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  user.username,
                  style: t.bodyStrong.copyWith(fontSize: 13),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (session.server != null)
                  Text(
                    displayServer(session.server!),
                    style: t.caption.copyWith(color: c.textTertiary),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
