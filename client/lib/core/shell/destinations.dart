import 'package:material_ui/material_ui.dart';

import '../router/routes.dart';

/// A navigation destination (sidebar / bottom nav).
class Destination {
  const Destination(this.label, this.icon, this.selectedIcon, this.route);
  final String label;
  final IconData icon;
  final IconData selectedIcon;
  final String route;

  /// Whether [path] belongs to this destination.
  bool matches(String path) => route == AppRoutes.home ? path == '/' : path == route || path.startsWith('$route/');
}

abstract final class Destinations {
  static const home = Destination('Home', Icons.home_outlined, Icons.home_rounded, AppRoutes.home);
  static const search = Destination('Search', Icons.search_rounded, Icons.manage_search_rounded, AppRoutes.search);
  static const library = Destination(
    'Library',
    Icons.library_music_outlined,
    Icons.library_music_rounded,
    AppRoutes.library,
  );

  /// Bottom navigation on phones.
  static const primary = [home, search, library];

  static const liked = Destination(
    'Liked Songs',
    Icons.favorite_border_rounded,
    Icons.favorite_rounded,
    AppRoutes.liked,
  );
  static const history = Destination('History', Icons.history_rounded, Icons.history_rounded, AppRoutes.history);
  static const downloads = Destination(
    'Downloads',
    Icons.download_outlined,
    Icons.download_rounded,
    AppRoutes.downloads,
  );
  static const device = Destination('On this device', Icons.devices_outlined, Icons.devices_rounded, AppRoutes.device);
  static const yourMusic = [liked, history, downloads, device];

  static const friends = Destination('Friends', Icons.people_alt_outlined, Icons.people_alt_rounded, AppRoutes.friends);
  static const group = Destination('Group session', Icons.groups_outlined, Icons.groups_rounded, AppRoutes.group);
  static const wrapped = Destination('Wrapped', Icons.auto_graph_rounded, Icons.auto_graph_rounded, AppRoutes.wrapped);
  static const together = [friends, group, wrapped];

  static const settings = Destination('Settings', Icons.settings_outlined, Icons.settings_rounded, AppRoutes.settings);

  /// Without a server (device-only use): the music on this device, and Settings.
  static const deviceMusic = Destination(
    'Music',
    Icons.library_music_outlined,
    Icons.library_music_rounded,
    AppRoutes.device,
  );
  static const deviceOnly = [deviceMusic, settings];
}
