// Route paths and navigation helpers. Screens never hard-code paths: use these.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../shell/shell_state.dart';

abstract final class AppRoutes {
  static const login = '/login';

  /// First-run setup after a new sign-in (full screen, outside the shell).
  static const setup = '/setup';

  /// "Tap on the beat" latency calibration (full screen, outside the shell).
  static const calibrate = '/settings/calibrate';

  /// The ambient display: lyrics and cover on true black for a phone on the table (Android).
  static const ambient = '/ambient';

  // Top-level destinations (sidebar / bottom nav): reached with `go`.
  static const home = '/';
  static const search = '/search';
  static const library = '/library';
  static const liked = '/liked';
  static const history = '/history';
  static const downloads = '/downloads';

  /// Music stored on this device itself (not on the server).
  static const device = '/device';
  static const friends = '/friends';
  static const group = '/group';
  static const wrapped = '/wrapped';
  static const settings = '/settings';

  // Player companions.
  static const queue = '/queue';
  static const lyrics = '/lyrics';

  // Detail pages: reached with `push` (back returns).
  static String album(Id id) => '/album/$id';
  static String artist(Id id) => '/artist/$id';
  static String playlist(Id id) => '/playlist/$id';
  static String mix(String id) => '/mix/${Uri.encodeComponent(id)}';
  static String join(String code) => '/join/${Uri.encodeComponent(code)}';
}

/// Navigation from anywhere (also collapses the full-screen player first).
extension MesicNavigation on BuildContext {
  void _collapsePlayer() {
    try {
      ProviderScope.containerOf(this, listen: false).read(nowPlayingPanelProvider.notifier).collapse();
    } catch (_) {}
  }

  /// Switch to a top-level destination (replaces the stack).
  void goTo(String location) {
    _collapsePlayer();
    go(location);
  }

  /// Open a detail page on top of the current one. Opening the page that is already on top
  /// (a double click) does nothing instead of stacking a copy.
  void open(String location) {
    _collapsePlayer();
    final router = GoRouter.of(this);
    if (router.routerDelegate.currentConfiguration.uri.toString() == location) return;
    router.push(location);
  }

  // Songs on this device have no album or artist page on the server: their list instead.
  void openAlbum(Id id) => open(isLocalId(id) ? AppRoutes.device : AppRoutes.album(id));
  void openArtist(Id id) => open(isLocalId(id) ? AppRoutes.device : AppRoutes.artist(id));
  void openPlaylist(Id id) => open(AppRoutes.playlist(id));
  void openMix(String id) => open(AppRoutes.mix(id));

  /// Opens whatever a [LibraryItem] points at (tracks open their album).
  void openItem(LibraryItem item) => switch (item) {
    AlbumItem(:final album) => openAlbum(album.id),
    ArtistItem(:final artist) => openArtist(artist.id),
    PlaylistItem(:final playlist) => openPlaylist(playlist.id),
    MixItem(:final mix) => openMix(mix.id),
    TrackItem(:final track) => openAlbum(track.albumId),
  };
}
