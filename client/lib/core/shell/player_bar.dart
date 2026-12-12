// Desktop player bar: now playing · transport + seek · quality, lyrics, queue, volume, mini
// player, full screen, expand.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/fullscreen/fullscreen_controller.dart';
import '../../features/now_playing/lyrics_view.dart';
import '../../features/now_playing/quality_chip.dart';
import '../../features/now_playing/quality_sheet.dart';
import '../../features/social/connect/device_picker.dart';
import '../auth/session.dart';
import '../platform/desktop_window.dart';
import '../player/player_providers.dart';
import '../router/routes.dart';
import '../theme/app_theme.dart';
import '../theme/tokens.dart';
import '../widgets/widgets.dart';

class PlayerBar extends ConsumerWidget {
  const PlayerBar({super.key});

  static const height = 88.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final wide = MediaQuery.sizeOf(context).width >= 1100;
    return Container(
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: Space.lg),
      decoration: BoxDecoration(color: c.background),
      child: Row(
        children: [
          const Expanded(flex: 3, child: _NowPlaying()),
          Expanded(flex: wide ? 4 : 5, child: const _Center()),
          const Expanded(flex: 3, child: _Right()),
        ],
      ),
    );
  }
}

class _NowPlaying extends ConsumerWidget {
  const _NowPlaying();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = ref.watch(currentTrackProvider);
    final t = context.text;
    final c = context.colors;
    if (track == null) {
      return Row(
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(color: c.surface, borderRadius: Radii.circular(Radii.artSmall)),
            child: Icon(Icons.music_note_rounded, color: c.textTertiary),
          ),
          const SizedBox(width: Space.md),
          Flexible(
            child: Text('Nothing playing', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall),
          ),
        ],
      );
    }
    final liked = watchLiked(ref, track);
    return Row(
      children: [
        Pressable(
          onTap: () => ref.read(nowPlayingPanelProvider.notifier).toggle(),
          child: Artwork(coverId: track.coverId, size: 56, radius: Radii.artSmall, seed: track.album),
        ),
        const SizedBox(width: Space.md),
        Flexible(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Pressable(
                onTap: () => context.openAlbum(track.albumId),
                child: Text(
                  track.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.bodyStrong.copyWith(fontSize: 14),
                ),
              ),
              const SizedBox(height: 2),
              Pressable(
                onTap: () => context.openArtist(track.artistId),
                child: Text(track.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall),
              ),
              const RemoteBadge(), // "Playing on …" / "Group session …"
            ],
          ),
        ),
        const SizedBox(width: Space.sm),
        CircleIconButton(
          icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
          iconColor: liked ? c.accentStrong : c.textSecondary,
          size: 34,
          iconSize: 19,
          tooltip: liked ? 'Remove from Liked Songs' : 'Add to Liked Songs',
          onPressed: () => toggleLike(context, ref, track),
        ),
      ],
    );
  }
}

class _Center extends ConsumerWidget {
  const _Center();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(playerProvider);
    final p = ref.read(playerProvider.notifier);
    final c = context.colors;
    // Another device plays (Connect): show its state, not the idle local player.
    final remote = ref.watch(remoteNowPlayingProvider);
    final has = remote != null ? remote.track != null : s.hasTrack;
    final playing = remote?.playing ?? s.playing;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircleIconButton(
              icon: Icons.shuffle_rounded,
              size: 34,
              iconSize: 19,
              active: s.shuffle,
              iconColor: s.shuffle ? null : c.textSecondary,
              tooltip: 'Shuffle',
              onPressed: has ? p.toggleShuffle : null,
            ),
            const SizedBox(width: Space.sm),
            CircleIconButton(
              icon: Icons.skip_previous_rounded,
              size: 38,
              iconSize: 26,
              tooltip: 'Previous',
              onPressed: has ? p.previous : null,
            ),
            const SizedBox(width: Space.sm),
            PlayButton(
              playing: playing,
              buffering: remote == null && s.buffering,
              size: 40,
              color: c.textPrimary,
              iconColor: c.background,
              onPressed: has ? p.toggle : null,
              tooltip: playing ? 'Pause (Space)' : 'Play (Space)',
            ),
            const SizedBox(width: Space.sm),
            CircleIconButton(
              icon: Icons.skip_next_rounded,
              size: 38,
              iconSize: 26,
              tooltip: 'Next',
              onPressed: has ? p.next : null,
            ),
            const SizedBox(width: Space.sm),
            CircleIconButton(
              icon: s.repeat == QueueRepeat.one ? Icons.repeat_one_rounded : Icons.repeat_rounded,
              size: 34,
              iconSize: 19,
              active: s.repeat != QueueRepeat.off,
              iconColor: s.repeat != QueueRepeat.off ? null : c.textSecondary,
              tooltip: 'Repeat',
              onPressed: has ? p.cycleRepeat : null,
            ),
          ],
        ),
        const SizedBox(height: 2),
        const SizedBox(height: 22, child: SeekBar(timesInline: true, height: 22)),
      ],
    );
  }
}

class _Right extends ConsumerWidget {
  const _Right();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final q = ref.watch(currentQualityProvider);
    final volume = ref.watch(playerProvider.select((s) => s.volume));
    final expanded = ref.watch(nowPlayingPanelProvider);
    final trackId = ref.watch(currentTrackProvider)?.id;
    final lyrics = trackId == null ? null : ref.watch(lyricsProvider(trackId));
    final noLyrics = lyrics != null && lyrics.hasValue && !lyrics.isLoading && lyrics.value == null;
    // Narrow windows (900-1100 px) leave this section ~240 px. Buttons go before the quality
    // chip shortens its label (measured, so large text counts): the volume slider first (the
    // mute button stays), then lyrics, full screen (F still works) and devices.
    return LayoutBuilder(builder: (context, box) => _row(context, ref, box.maxWidth, q, volume, expanded, noLyrics));
  }

  Widget _row(
    BuildContext context,
    WidgetRef ref,
    double width,
    StreamQuality? q,
    double volume,
    bool expanded,
    bool noLyrics,
  ) {
    final c = context.colors;
    final p = ref.read(playerProvider.notifier);
    final switching = ref.watch(playerProvider.select((s) => s.switching));
    final chip = q == null ? 0.0 : qualityChipWidth(context, qualityChipLabel(q, switching: switching), dense: true);
    const button = 34.0;
    // Queue, mute and expand always stay.
    var rest = width - chip - Space.xs - 3 * button;
    bool fits(double w) {
      if (rest < w) return false;
      rest -= w;
      return true;
    }

    final showDevices = !ref.watch(sessionProvider.select((s) => s.isDeviceOnly)) && fits(button);
    final showFullscreen = fits(button);
    final showLyrics = fits(button);
    final showSlider = fits(96);
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        if (q != null) Flexible(child: LiveQualityChip(dense: true, onTap: () => showQualitySheet(context))),
        const SizedBox(width: Space.xs),
        if (showLyrics)
          CircleIconButton(
            icon: Icons.lyrics_outlined,
            size: 34,
            iconSize: 19,
            iconColor: c.textSecondary,
            tooltip: noLyrics ? 'No lyrics for this song' : 'Lyrics',
            onPressed: noLyrics ? null : () => context.open(AppRoutes.lyrics),
          ),
        CircleIconButton(
          icon: Icons.queue_music_rounded,
          size: 34,
          iconSize: 19,
          iconColor: c.textSecondary,
          tooltip: 'Queue',
          onPressed: () => context.open(AppRoutes.queue),
        ),
        if (showDevices) const DevicesButton(),
        CircleIconButton(
          icon: volume == 0
              ? Icons.volume_off_rounded
              : (volume < 0.5 ? Icons.volume_down_rounded : Icons.volume_up_rounded),
          size: 34,
          iconSize: 19,
          iconColor: c.textSecondary,
          tooltip: volume == 0 ? 'Unmute' : 'Mute',
          onPressed: p.toggleMute,
        ),
        if (showSlider)
          SizedBox(
            width: 96,
            child: SliderTheme(
              data: SliderTheme.of(context)
                  .copyWith(trackHeight: 3, thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5)),
              child: Slider(value: volume, onChanged: p.setVolume),
            ),
          ),
        if (showFullscreen && isDesktopWindow)
          CircleIconButton(
            icon: Icons.picture_in_picture_alt_rounded,
            size: 34,
            iconSize: 18,
            iconColor: c.textSecondary,
            tooltip: 'Mini player',
            onPressed: () => ref.read(miniPlayerProvider.notifier).enter(),
          ),
        if (showFullscreen)
          CircleIconButton(
            icon: Icons.fullscreen_rounded,
            size: 34,
            iconSize: 21,
            iconColor: c.textSecondary,
            tooltip: 'Full screen (F)',
            onPressed: ref.read(currentTrackProvider) == null
                ? null
                : () => ref.read(fullscreenProvider.notifier).enter(),
          ),
        CircleIconButton(
          icon: expanded ? Icons.close_fullscreen_rounded : Icons.open_in_full_rounded,
          size: 34,
          iconSize: 17,
          iconColor: c.textSecondary,
          tooltip: expanded ? 'Close now playing (Esc)' : 'Now playing',
          onPressed: () => ref.read(nowPlayingPanelProvider.notifier).toggle(),
        ),
      ],
    );
  }
}
