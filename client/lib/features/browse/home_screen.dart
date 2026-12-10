// Home: a personal landing page. Time-of-day greeting, quick picks, a new-music hero and
// every GET /home section (server order) rendered for what it is: mixes as covers, a
// monthly chart, songs that keep playing in order. Library shelves and friends close it.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/models.dart';
import '../../core/router/routes.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/util/format.dart';
import '../../core/widgets/widgets.dart';
import 'browse_cards.dart';
import 'home_feed.dart';
import 'home_widgets.dart';

export 'home_feed.dart' show HomeFeed, homeFeedProvider;

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final feed = ref.watch(homeFeedProvider);
    final desktop = Breakpoints.isDesktop(context);
    return MesicPage(
      title: greeting(),
      showBack: false,
      header: const HomeHeader(),
      revealAt: 110,
      onRefresh: desktop ? null : () => ref.refresh(homeFeedProvider.future),
      actions: [
        if (desktop)
          CircleIconButton(
            icon: Icons.refresh_rounded,
            tooltip: 'Refresh',
            iconColor: context.colors.textSecondary,
            onPressed: () => ref.invalidate(homeFeedProvider),
          )
        else
          CircleIconButton(
            icon: Icons.settings_rounded,
            tooltip: 'Settings',
            onPressed: () => context.goTo(AppRoutes.settings),
          ),
      ],
      slivers: [
        switch (feed) {
          AsyncValue(:final value?, hasValue: true) => _FeedView(feed: value),
          AsyncValue(:final error?) => SliverFillRemaining(
            hasScrollBody: false,
            child: ErrorState(error: error, onRetry: () => ref.invalidate(homeFeedProvider)),
          ),
          _ => const SliverToBoxAdapter(child: HomeSkeleton()),
        },
      ],
    );
  }
}

class _FeedView extends StatelessWidget {
  const _FeedView({required this.feed});
  final HomeFeed feed;

  @override
  Widget build(BuildContext context) {
    if (feed.isEmpty) {
      return SliverFillRemaining(
        hasScrollBody: false,
        child: EmptyState(
          icon: Icons.library_music_rounded,
          title: 'Nothing here yet',
          message:
              'Add music to the server\'s library folder and run a scan from the admin panel. '
              'Your mixes and shelves fill in as you listen.',
          action: MesicButton.tonal(
            label: 'Search',
            icon: Icons.search_rounded,
            onPressed: () => context.goTo(AppRoutes.search),
          ),
        ),
      );
    }
    final desktop = Breakpoints.isDesktop(context);
    final spotlight = feed.spotlight();
    final children = <Widget>[QuickPicks(items: feed.quickPicks)];
    if (spotlight.isNotEmpty) children.add(Spotlight(albums: spotlight));

    for (final s in feed.sections) {
      final shelf = switch (s.id) {
        HomeSections.topSongsMonth => TopSongs(section: s),
        HomeSections.madeForYou => ItemShelf(
          title: s.title,
          subtitle: 'Mixed from your listening',
          items: s.items,
          itemWidth: desktop ? 208 : 164,
        ),
        HomeSections.recentlyPlayed => TrackColumns(section: s, subtitle: 'Pick up the thread'),
        HomeSections.forgottenFavorites => ItemShelf(
          title: s.title,
          subtitle: 'Liked, not played lately',
          items: s.items,
        ),
        HomeSections.newInLibrary => ItemShelf(title: s.title, subtitle: 'Fresh arrivals', items: s.items),
        HomeSections.jumpBackIn => ItemShelf(title: s.title, subtitle: 'Albums you were playing', items: s.items),
        _ => ItemShelf(title: s.title, items: s.items),
      };
      children.add(shelf);
    }
    if (feed.playlists.isNotEmpty) {
      children.add(
        ItemShelf(
          title: 'Your playlists',
          actionLabel: 'Library',
          onAction: () => context.goTo(AppRoutes.library),
          items: [for (final p in feed.playlists) PlaylistItem(p)],
        ),
      );
    }
    if (feed.artists.isNotEmpty) {
      children.add(ItemShelf(title: 'Artists in your library', items: [for (final a in feed.artists) ArtistItem(a)]));
    }
    if (feed.friends.isNotEmpty) children.add(FriendsStrip(friends: feed.friends));
    return SliverList.list(children: children);
  }
}
