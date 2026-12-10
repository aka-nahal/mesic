// Home building blocks: time-of-day header, quick picks, the new-music hero carousel, the
// monthly top songs chart, friend activity and the loading skeleton.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/auth/session.dart';
import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/router/routes.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/util/format.dart';
import '../../core/widgets/widgets.dart';
import 'browse_cards.dart';

// ---------- time of day ----------

enum DayPart { morning, afternoon, evening, night }

DayPart dayPart(DateTime now) => switch (now.hour) {
  < 5 => DayPart.night,
  < 12 => DayPart.morning,
  < 18 => DayPart.afternoon,
  < 22 => DayPart.evening,
  _ => DayPart.night,
};

const _weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const _months = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

/// "Thursday 10 December".
String homeDate(DateTime d) => '${_weekdays[d.weekday - 1]} ${d.day} ${_months[d.month - 1]}';

/// "Good evening, sam" (or just the greeting without a name).
String homeGreeting(DateTime now, String? name) {
  final g = greeting(now);
  return name == null || name.isEmpty ? g : '$g, $name';
}

/// Greeting, date and (desktop) a shortcut into group sessions, over a soft glow whose
/// colours follow the time of day.
class HomeHeader extends ConsumerWidget {
  const HomeHeader({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final desktop = Breakpoints.isDesktop(context);
    final g = Space.gutter(context);
    final now = DateTime.now();
    final user = ref.watch(currentUserProvider);
    final top = MediaQuery.paddingOf(context).top + (desktop ? Space.x4 : 56);
    return Stack(
      children: [
        Positioned.fill(child: _DayGlow(part: dayPart(now))),
        Padding(
          padding: EdgeInsets.fromLTRB(g, top, g, desktop ? Space.xl : Space.lg),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(homeDate(now).toUpperCase(), style: t.overline.copyWith(color: c.textSecondary)),
                    const SizedBox(height: Space.xs),
                    Text(
                      homeGreeting(now, user?.username),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: (desktop ? t.headlineLarge : t.headline).copyWith(letterSpacing: -0.8),
                    ),
                  ],
                ),
              ),
              if (desktop) ...[
                const SizedBox(width: Space.lg),
                Pill(label: 'Join a session', icon: Icons.groups_rounded, onTap: () => context.goTo(AppRoutes.group)),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _DayGlow extends StatelessWidget {
  const _DayGlow({required this.part});
  final DayPart part;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (a, b) = switch (part) {
      DayPart.morning => (Brand.peach, Brand.pinkSoft),
      DayPart.afternoon => (Brand.pinkHot, Brand.peach),
      DayPart.evening => (Brand.pink, Brand.violet),
      DayPart.night => (Brand.violet, Brand.pinkDeep),
    };
    final alpha = c.isDark ? 0.2 : 0.14;
    Widget blob(Alignment at, Color col, double radius) => DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: at,
          radius: radius,
          colors: [
            col.withValues(alpha: alpha),
            col.withValues(alpha: 0),
          ],
        ),
      ),
    );
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [blob(const Alignment(-0.85, -1.1), a, 1.1), blob(const Alignment(0.9, -1.3), b, 0.9)],
      ),
    );
  }
}

// ---------- quick picks ----------

/// Grid of compact tiles: Liked Songs, then what you were playing, mixes and playlists.
class QuickPicks extends StatelessWidget {
  const QuickPicks({super.key, required this.items});

  /// Builds the items for a given tile count (the grid decides how many fit).
  final List<LibraryItem> Function(int count) items;

  @override
  Widget build(BuildContext context) {
    final g = Space.gutter(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(g, Space.xs, g, Space.sm),
      child: LayoutBuilder(
        builder: (context, box) {
          final cols = box.maxWidth >= 1000 ? 4 : (box.maxWidth >= 560 ? 3 : 2);
          final rows = cols == 2 ? 3 : 2;
          const gap = Space.sm;
          final w = (box.maxWidth - gap * (cols - 1)) / cols;
          final picks = items(cols * rows - 1);
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [
              SizedBox(width: w, child: const QuickPick()),
              for (final i in picks)
                SizedBox(
                  width: w,
                  child: QuickPick(item: i),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// One quick-pick tile; [item] null is the Liked Songs tile.
class QuickPick extends ConsumerWidget {
  const QuickPick({super.key, this.item});
  final LibraryItem? item;

  static const double height = 64;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final desktop = Breakpoints.isDesktop(context);
    final item = this.item;
    final current = ref.watch(currentTrackProvider);
    final playing = ref.watch(playerProvider.select((s) => s.playing));
    // "Playing" means the queue came from this pick, not that it holds the current song.
    final from = switch (item) {
      null => PlayContext.liked,
      AlbumItem(:final album) => PlayContext.album(album.id),
      PlaylistItem(:final playlist) => PlayContext.playlist(playlist.id),
      ArtistItem(:final artist) => PlayContext.artist(artist.id),
      MixItem(:final mix) => PlayContext.mix(mix.id),
      TrackItem() => null,
    };
    final fromHere = from != null && ref.watch(playingFromProvider(from));
    final isCurrent = current != null && (fromHere || (item is TrackItem && current.id == item.track.id));
    final Widget art = item == null
        ? DecoratedBox(
            decoration: const BoxDecoration(gradient: Brand.signature),
            child: Icon(Icons.favorite_rounded, color: c.onAccent, size: 26),
          )
        : ItemArtwork(item: item, radius: 0, showTitle: false);
    final title = item == null ? 'Liked Songs' : itemTitle(item);
    List<MenuAction> menu() => item == null
        ? [
            MenuAction(
              label: 'Open Liked Songs',
              icon: Icons.favorite_rounded,
              onSelected: () => context.goTo(AppRoutes.liked),
            ),
          ]
        : itemMenu(context, ref, item);
    return Pressable(
      onTap: () => item == null ? context.goTo(AppRoutes.liked) : activateItem(context, ref, item),
      onLongPress: () => showContextMenu(context, actions: menu()),
      onSecondaryTapUp: (d) => showContextMenu(context, actions: menu(), position: d.globalPosition),
      scale: 0.97,
      borderRadius: Radii.circular(Radii.sm),
      semanticLabel: title,
      builder: (context, hovered, _) => AnimatedContainer(
        duration: Motion.fast,
        height: height,
        decoration: BoxDecoration(
          color: c.textPrimary.withValues(alpha: hovered ? 0.14 : 0.075),
          borderRadius: Radii.circular(Radii.sm),
        ),
        clipBehavior: Clip.antiAlias,
        child: Row(
          children: [
            SizedBox.square(dimension: height, child: art),
            const SizedBox(width: Space.md),
            Expanded(
              child: Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: context.text.label.copyWith(
                  fontSize: 13.5,
                  height: 1.2,
                  color: isCurrent ? c.accentStrong : c.textPrimary,
                ),
              ),
            ),
            if (isCurrent)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Space.md),
                child: EqualizerBars(playing: playing, size: 14),
              )
            else if (item != null && desktop)
              AnimatedOpacity(
                opacity: hovered ? 1 : 0,
                duration: Motion.fast,
                child: Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: PlayButton(playing: false, onPressed: () => playItem(context, ref, item), size: 36),
                ),
              )
            else
              const SizedBox(width: Space.sm),
          ],
        ),
      ),
      child: const SizedBox.shrink(),
    );
  }
}

// ---------- hero carousel ----------

/// "New in your library": a palette-lit carousel of the newest albums.
class Spotlight extends StatefulWidget {
  const Spotlight({super.key, required this.albums, this.interval = const Duration(seconds: 8)});
  final List<Album> albums;
  final Duration interval;

  @override
  State<Spotlight> createState() => _SpotlightState();
}

class _SpotlightState extends State<Spotlight> {
  final _pages = PageController();
  Timer? _timer;
  int _index = 0;
  bool _hover = false;

  @override
  void initState() {
    super.initState();
    _restart();
  }

  @override
  void didUpdateWidget(Spotlight old) {
    super.didUpdateWidget(old);
    if (old.albums.length != widget.albums.length) {
      _index = 0;
      if (_pages.hasClients) _pages.jumpToPage(0);
      _restart();
    }
  }

  void _restart() {
    _timer?.cancel();
    if (widget.albums.length < 2) return;
    _timer = Timer.periodic(widget.interval, (_) {
      if (!mounted || _hover || !_pages.hasClients) return;
      if (MediaQuery.disableAnimationsOf(context)) return;
      _go((_index + 1) % widget.albums.length);
    });
  }

  void _go(int i) {
    if (!_pages.hasClients) return;
    _pages.animateToPage(i, duration: Motion.slow, curve: Motion.emphasized);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final g = Space.gutter(context);
    final desktop = Breakpoints.isDesktop(context);
    final n = widget.albums.length;
    return Padding(
      padding: EdgeInsets.fromLTRB(g, Space.xxl, g, 0),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: _SpotlightBox(
          desktop: desktop,
          child: ClipRRect(
            borderRadius: Radii.circular(Radii.lg),
            child: Stack(
              children: [
                PageView.builder(
                  controller: _pages,
                  itemCount: n,
                  onPageChanged: (i) {
                    setState(() => _index = i);
                    _restart();
                  },
                  itemBuilder: (context, i) => _SpotlightPage(album: widget.albums[i]),
                ),
                if (n > 1)
                  Positioned(
                    right: desktop ? Space.xxl : Space.lg,
                    bottom: desktop ? Space.xl : Space.md,
                    child: _Dots(count: n, index: _index, onTap: _go),
                  ),
                if (n > 1 && desktop)
                  Positioned(
                    right: Space.lg,
                    top: Space.lg,
                    child: AnimatedOpacity(
                      opacity: _hover ? 1 : 0,
                      duration: Motion.fast,
                      child: Row(
                        children: [
                          CircleIconButton(
                            icon: Icons.chevron_left_rounded,
                            tooltip: 'Previous',
                            size: 32,
                            filled: true,
                            onPressed: () => _go((_index - 1 + n) % n),
                          ),
                          const SizedBox(width: 6),
                          CircleIconButton(
                            icon: Icons.chevron_right_rounded,
                            tooltip: 'Next',
                            size: 32,
                            filled: true,
                            onPressed: () => _go((_index + 1) % n),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Dots extends StatelessWidget {
  const _Dots({required this.count, required this.index, required this.onTap});
  final int count;
  final int index;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      children: [
        for (var i = 0; i < count; i++)
          Pressable(
            onTap: () => onTap(i),
            semanticLabel: 'Show ${i + 1} of $count',
            child: Padding(
              padding: const EdgeInsets.all(3),
              child: AnimatedContainer(
                duration: Motion.medium,
                curve: Motion.emphasized,
                width: i == index ? 20 : 7,
                height: 7,
                decoration: BoxDecoration(
                  color: i == index ? c.textPrimary : c.textPrimary.withValues(alpha: 0.35),
                  borderRadius: Radii.circular(Radii.pill),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// The spotlight's height for a [width] wide card: 264 (desktop) or 196, taller when large text
/// needs it (padding, the overline, the title, the details line, the gaps and the play button,
/// laid out at the width the text column gets).
double _spotlightHeight(BuildContext context, bool desktop, double width) {
  final scaler = MediaQuery.textScalerOf(context);
  final t = context.text;
  final pad = desktop ? Space.x3 : Space.xl;
  final textW = math.max(40.0, width - pad * 2 - (desktop ? 200.0 : 132.0) - (desktop ? Space.x3 : Space.xl));
  double height(String text, TextStyle style, int lines) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: lines,
    )..layout(maxWidth: textW);
    final h = tp.height;
    tp.dispose();
    return h;
  }

  // The title at its worst: two full lines.
  final title = height('M\nM', (desktop ? t.headlineLarge : t.titleLarge).copyWith(fontWeight: FontWeight.w900), 2);
  final column =
      height(_spotlightOverline, t.overline, 3) +
      Space.sm +
      title +
      Space.xs +
      height('Mg', desktop ? t.body : t.bodySmall, 1) +
      (desktop ? Space.xl : Space.md) +
      (desktop ? 52 : 40);
  return math.max(desktop ? 264.0 : 196.0, (column + pad * 2).ceilToDouble());
}

const _spotlightOverline = 'NEW IN YOUR LIBRARY';

/// The spotlight's small ghost "Go to album" button: its label, padding and border.
double _goToAlbumWidth(BuildContext context) {
  final tp = TextPainter(
    text: TextSpan(
      text: 'Go to album',
      style: context.text.label.copyWith(fontSize: 13, fontWeight: FontWeight.w700),
    ),
    textDirection: TextDirection.ltr,
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  final w = tp.width;
  tp.dispose();
  return (w + 14 * 2 + 2).ceilToDouble();
}

/// Sizes the spotlight for its width and the text size.
class _SpotlightBox extends StatelessWidget {
  const _SpotlightBox({required this.desktop, required this.child});
  final bool desktop;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => SizedBox(height: _spotlightHeight(context, desktop, box.maxWidth), child: child),
  );
}

class _SpotlightPage extends ConsumerWidget {
  const _SpotlightPage({required this.album});
  final Album album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final desktop = Breakpoints.isDesktop(context);
    final artSize = desktop ? 200.0 : 132.0;
    final isThis = ref.watch(playingFromProvider(PlayContext.album(album.id)));
    final playing = isThis && ref.watch(playerProvider.select((s) => s.playing));
    final player = ref.read(playerProvider.notifier);
    return Pressable(
      onTap: () => context.openAlbum(album.id),
      onLongPress: () => showContextMenu(context, actions: albumMenu(context, ref, album)),
      onSecondaryTapUp: (d) =>
          showContextMenu(context, actions: albumMenu(context, ref, album), position: d.globalPosition),
      scale: 0.99,
      semanticLabel: album.title,
      child: ArtworkBackdrop(
        coverId: album.coverId,
        child: Padding(
          padding: EdgeInsets.all(desktop ? Space.x3 : Space.xl),
          child: Row(
            children: [
              Artwork(coverId: album.coverId, size: artSize, radius: Radii.artCard, shadow: true, seed: album.title),
              SizedBox(width: desktop ? Space.x3 : Space.xl),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_spotlightOverline, style: t.overline.copyWith(color: c.textPrimary.withValues(alpha: 0.75))),
                    const SizedBox(height: Space.sm),
                    Text(
                      album.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: (desktop ? t.headlineLarge : t.titleLarge).copyWith(
                        color: c.textPrimary,
                        fontWeight: FontWeight.w900,
                        letterSpacing: desktop ? -1.2 : -0.4,
                      ),
                    ),
                    const SizedBox(height: Space.xs),
                    Text(
                      dotJoin([
                        album.artist,
                        album.year?.toString(),
                        if (desktop) album.genre,
                        plural(album.trackCount, 'song'),
                      ]),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: (desktop ? t.body : t.bodySmall).copyWith(color: c.textPrimary.withValues(alpha: 0.8)),
                    ),
                    SizedBox(height: desktop ? Space.xl : Space.md),
                    // "Go to album" only where it fits whole (large text, narrow window): the
                    // spotlight itself opens the album too.
                    LayoutBuilder(
                      builder: (context, box) => Row(
                        children: [
                          PlayButton(
                            playing: playing,
                            size: desktop ? 52 : 40,
                            onPressed: () => isThis ? player.toggle() : playAlbum(context, ref, album.id),
                          ),
                          const SizedBox(width: Space.sm),
                          CircleIconButton(
                            icon: Icons.shuffle_rounded,
                            tooltip: 'Shuffle',
                            size: desktop ? 44 : 38,
                            iconColor: c.textPrimary,
                            onPressed: () => playAlbum(context, ref, album.id, shuffle: true),
                          ),
                          if (desktop && box.maxWidth >= 52 + 44 + Space.sm * 2 + _goToAlbumWidth(context)) ...[
                            const SizedBox(width: Space.sm),
                            MesicButton.ghost(
                              label: 'Go to album',
                              size: ButtonSize.small,
                              onPressed: () => context.openAlbum(album.id),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------- song columns ----------

/// Songs in pages of four rows that scroll sideways: dense, and clearly not albums.
class TrackColumns extends ConsumerWidget {
  const TrackColumns({super.key, required this.section, this.subtitle});
  final HomeSection section;
  final String? subtitle;

  static const _rows = 4;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final g = Space.gutter(context);
    final desktop = Breakpoints.isDesktop(context);
    final tracks = [
      for (final i in section.items)
        if (i is TrackItem) i.track,
    ];
    if (tracks.isEmpty) return const SizedBox.shrink();
    final cols = (tracks.length / _rows).ceil();
    final width = desktop ? 380.0 : MediaQuery.sizeOf(context).width - g * 2 - Space.x4;
    final player = ref.read(playerProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: section.title,
          subtitle: subtitle,
          trailing: MesicButton.tonal(
            label: 'Play all',
            icon: Icons.play_arrow_rounded,
            size: ButtonSize.small,
            onPressed: () => player.playTracks(tracks),
          ),
        ),
        SizedBox(
          height: _rows * 54.0,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: g - Space.sm),
            itemCount: cols,
            separatorBuilder: (_, _) => const SizedBox(width: Space.md),
            itemBuilder: (context, col) => SizedBox(
              width: width,
              child: Column(
                children: [
                  for (var i = col * _rows; i < tracks.length && i < (col + 1) * _rows; i++)
                    TrackTile(
                      track: tracks[i],
                      dense: true,
                      showAlbum: desktop,
                      extraActions: radioExtra(context, ref, tracks[i]),
                      onTap: () => player.playTracks(tracks, start: i),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ---------- top songs chart ----------

/// Numbered chart of the month's most played songs (two columns on desktop).
class TopSongs extends ConsumerWidget {
  const TopSongs({super.key, required this.section});
  final HomeSection section;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final g = Space.gutter(context);
    final desktop = Breakpoints.isDesktop(context);
    final tracks = [
      for (final i in section.items)
        if (i is TrackItem) i.track,
    ];
    if (tracks.isEmpty) return const SizedBox.shrink();
    final shown = tracks.take(desktop ? 10 : 5).toList();
    final player = ref.read(playerProvider.notifier);
    Widget row(int i) => Row(
      children: [
        SizedBox(
          width: 30,
          child: Text(
            '${i + 1}',
            textAlign: TextAlign.center,
            style: t.titleLarge.copyWith(
              fontWeight: FontWeight.w900,
              color: i < 3 ? c.accentStrong : c.textTertiary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        const SizedBox(width: Space.xs),
        Expanded(
          child: TrackTile(
            track: shown[i],
            dense: true,
            extraActions: radioExtra(context, ref, shown[i]),
            onTap: () => player.playTracks(tracks, start: i),
          ),
        ),
      ],
    );
    final half = (shown.length / 2).ceil();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: section.title,
          subtitle: 'Your month in music',
          trailing: MesicButton.tonal(
            label: 'Play all',
            icon: Icons.play_arrow_rounded,
            size: ButtonSize.small,
            onPressed: () => player.playTracks(tracks),
          ),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: g - Space.sm),
          child: desktop && shown.length > 4
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: Column(children: [for (var i = 0; i < half; i++) row(i)])),
                    const SizedBox(width: Space.xxl),
                    Expanded(child: Column(children: [for (var i = half; i < shown.length; i++) row(i)])),
                  ],
                )
              : Column(children: [for (var i = 0; i < shown.length; i++) row(i)]),
        ),
      ],
    );
  }
}

// ---------- friends ----------

/// What friends are listening to (only when the server shares it with this user).
class FriendsStrip extends ConsumerWidget {
  const FriendsStrip({super.key, required this.friends});
  final List<FriendActivity> friends;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final g = Space.gutter(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: 'Friend activity',
          subtitle: 'Listening together',
          actionLabel: 'See all',
          onAction: () => context.goTo(AppRoutes.friends),
        ),
        SizedBox(
          height: 76,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: g),
            itemCount: friends.length,
            separatorBuilder: (_, _) => const SizedBox(width: Space.md),
            itemBuilder: (context, i) => _FriendCard(activity: friends[i]),
          ),
        ),
      ],
    );
  }
}

class _FriendCard extends ConsumerWidget {
  const _FriendCard({required this.activity});
  final FriendActivity activity;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.text;
    final a = activity;
    final when = a.playingNow ? 'Listening now' : timeAgo(DateTime.fromMillisecondsSinceEpoch(a.at * 1000));
    return Pressable(
      onTap: () => ref.read(playerProvider.notifier).playTracks([a.track]),
      onLongPress: () => showContextMenu(context, actions: browseTrackMenu(context, ref, a.track)),
      onSecondaryTapUp: (d) =>
          showContextMenu(context, actions: browseTrackMenu(context, ref, a.track), position: d.globalPosition),
      scale: 0.97,
      borderRadius: Radii.circular(Radii.md),
      semanticLabel: '${a.username}: ${a.track.title}',
      builder: (context, hovered, child) => AnimatedContainer(
        duration: Motion.fast,
        width: 280,
        padding: const EdgeInsets.all(Space.sm),
        decoration: BoxDecoration(
          color: c.textPrimary.withValues(alpha: hovered ? 0.12 : 0.06),
          borderRadius: Radii.circular(Radii.md),
        ),
        child: child,
      ),
      child: Row(
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              Artwork(coverId: a.track.coverId, size: 60, radius: Radii.sm, seed: a.track.album),
              Positioned(
                right: -6,
                bottom: -6,
                child: Container(
                  width: 28,
                  height: 28,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    gradient: Brand.signature,
                    shape: BoxShape.circle,
                    border: Border.all(color: context.pageColor, width: 2),
                  ),
                  child: Text(
                    a.username.isEmpty ? '?' : a.username.characters.first.toUpperCase(),
                    style: t.label.copyWith(color: c.onAccent, fontWeight: FontWeight.w800),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(width: Space.lg),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(a.username, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong),
                Text(
                  dotJoin([a.track.title, a.track.artist]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.bodySmall.copyWith(color: c.textSecondary),
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    if (a.playingNow) ...[
                      const EqualizerBars(playing: true, size: 10),
                      const SizedBox(width: Space.xs),
                    ],
                    Text(when, style: t.caption.copyWith(color: a.playingNow ? c.accentStrong : c.textTertiary)),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ---------- skeleton ----------

class HomeSkeleton extends StatelessWidget {
  const HomeSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final g = Space.gutter(context);
    final desktop = Breakpoints.isDesktop(context);
    return Shimmer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(g, Space.xs, g, 0),
            child: LayoutBuilder(
              builder: (context, box) {
                final cols = box.maxWidth >= 1000 ? 4 : (box.maxWidth >= 560 ? 3 : 2);
                final rows = cols == 2 ? 3 : 2;
                final w = (box.maxWidth - Space.sm * (cols - 1)) / cols;
                return Wrap(
                  spacing: Space.sm,
                  runSpacing: Space.sm,
                  children: [
                    for (var i = 0; i < cols * rows; i++)
                      SkeletonBox(width: w, height: QuickPick.height, radius: Radii.sm),
                  ],
                );
              },
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(g, Space.xxl, g, 0),
            child: SkeletonBox(height: desktop ? 264 : 196, radius: Radii.lg),
          ),
          SkeletonShelf(cardWidth: desktop ? 176 : 148),
          SkeletonShelf(cardWidth: desktop ? 176 : 148),
        ],
      ),
    );
  }
}
