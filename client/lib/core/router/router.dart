// The app's GoRouter: auth redirect, the shell, and every screen. Feature agents replace
// placeholder screens in place (same class name + constructor) so this file rarely changes;
// new routes go here and in routes.dart.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/ambient/ambient_screen.dart';
import '../../features/browse/home_screen.dart';
import '../../features/browse/mix_screen.dart';
import '../../features/browse/search_screen.dart';
import '../../features/collections/album_screen.dart';
import '../../features/collections/artist_screen.dart';
import '../../features/collections/downloads_screen.dart';
import '../../features/collections/history_screen.dart';
import '../../features/collections/library_screen.dart';
import '../../features/collections/liked_screen.dart';
import '../../features/collections/playlist_screen.dart';
import '../../features/local/device_music_screen.dart';
import '../../features/now_playing/lyrics_screen.dart';
import '../../features/now_playing/queue_screen.dart';
import '../../features/onboarding/login_screen.dart';
import '../../features/onboarding/setup_screen.dart';
import '../../features/settings/calibrate_screen.dart';
import '../../features/settings/settings_screen.dart';
import '../../features/social/friends_screen.dart';
import '../../features/social/group_screen.dart';
import '../../features/social/guest/guest_shell.dart';
import '../../features/social/join_screen.dart';
import '../../features/social/wrapped_screen.dart';
import '../auth/session.dart';
import '../shell/app_shell.dart';
import '../storage/prefs.dart';
import '../widgets/offline_banner.dart';
import 'routes.dart';
import 'transitions.dart';

final rootNavigatorKey = GlobalKey<NavigatorState>(debugLabel: 'root');
final shellNavigatorKey = GlobalKey<NavigatorState>(debugLabel: 'shell');

final routerProvider = Provider<GoRouter>((ref) {
  final signedIn = ValueNotifier<bool>(ref.read(sessionProvider).isSignedIn);
  ref.listen(sessionProvider.select((s) => s.isSignedIn), (_, v) => signedIn.value = v);
  ref.onDispose(signedIn.dispose);
  // Guests (one group session, no account): features/social/guest.
  final guest = ValueNotifier<bool>(ref.read(sessionProvider).isGuest);
  ref.listen(sessionProvider.select((s) => s.isGuest), (_, v) => guest.value = v);
  ref.onDispose(guest.dispose);
  // No server: only the music on this device (AuthStatus.deviceOnly).
  final deviceOnly = ValueNotifier<bool>(ref.read(sessionProvider).isDeviceOnly);
  ref.listen(sessionProvider.select((s) => s.isDeviceOnly), (_, v) => deviceOnly.value = v);
  ref.onDispose(deviceOnly.dispose);

  final router = GoRouter(
    navigatorKey: rootNavigatorKey,
    initialLocation: AppRoutes.home,
    refreshListenable: Listenable.merge([signedIn, guest, deviceOnly]),
    debugLogDiagnostics: false,
    redirect: (context, state) {
      final uri = state.uri;
      // mesic://join/CODE and friends: the host is the first path segment.
      if (uri.scheme == 'mesic') return '/${uri.host}${uri.path}${uri.hasQuery ? '?${uri.query}' : ''}';
      final atLogin = uri.path == AppRoutes.login;
      final atJoin = uri.path.startsWith('/join/');
      // A guest pass reaches only the join and group screens.
      if (guest.value) return atJoin || uri.path == AppRoutes.group ? null : AppRoutes.group;
      if (deviceOnly.value) return deviceOnlyPaths.contains(uri.path) ? null : AppRoutes.device;
      if (!signedIn.value) {
        // Invites open without an account too: join as a guest, or sign in from there.
        if (atLogin || atJoin) return null;
        final from = uri.path == AppRoutes.home ? null : uri.toString();
        return from == null ? AppRoutes.login : '${AppRoutes.login}?from=${Uri.encodeComponent(from)}';
      }
      if (atLogin) {
        final from = uri.queryParameters['from'];
        return (from != null && from.startsWith('/') && !from.startsWith(AppRoutes.login)) ? from : AppRoutes.home;
      }
      // First-run setup after a new sign-in on this device (features/onboarding/setup_screen.dart).
      if (uri.path != AppRoutes.setup &&
          (ref.read(sharedPreferencesProvider).getBool(PrefKeys.setupPending) ?? false)) {
        final from = uri.path == AppRoutes.home ? null : uri.toString();
        return from == null ? AppRoutes.setup : '${AppRoutes.setup}?from=${Uri.encodeComponent(from)}';
      }
      return null;
    },
    routes: [
      GoRoute(path: AppRoutes.login, pageBuilder: (context, state) => fadeThroughPage(state, const LoginScreen())),
      GoRoute(path: AppRoutes.setup, pageBuilder: (context, state) => fadeThroughPage(state, const SetupScreen())),
      GoRoute(
        path: AppRoutes.calibrate,
        pageBuilder: (context, state) => fadeThroughPage(state, const CalibrateScreen()),
      ),
      GoRoute(path: AppRoutes.ambient, pageBuilder: (context, state) => fadeThroughPage(state, const AmbientScreen())),
      ShellRoute(
        navigatorKey: shellNavigatorKey,
        builder: (context, state, child) => switch (ref.read(sessionProvider)) {
          AuthState(isSignedIn: true) => AppShell(
            location: state.uri.path,
            child: OfflineBanner(child: child),
          ),
          AuthState(isDeviceOnly: true) => AppShell(location: state.uri.path, child: child),
          _ => GuestShell(child: child),
        },
        routes: [
          _r(AppRoutes.home, (s) => const HomeScreen()),
          _r(AppRoutes.search, (s) => const SearchScreen()),
          _r(AppRoutes.library, (s) => const LibraryScreen()),
          _r(AppRoutes.liked, (s) => const LikedScreen()),
          _r(AppRoutes.history, (s) => const HistoryScreen()),
          _r(AppRoutes.downloads, (s) => const DownloadsScreen()),
          _r(AppRoutes.device, (s) => const DeviceMusicScreen()),
          _r(AppRoutes.queue, (s) => const QueueScreen()),
          _r(AppRoutes.lyrics, (s) => const LyricsScreen()),
          _r(AppRoutes.friends, (s) => const FriendsScreen()),
          _r(AppRoutes.group, (s) => const GroupScreen()),
          _r(AppRoutes.wrapped, (s) => const WrappedScreen()),
          _r(AppRoutes.settings, (s) => const SettingsScreen()),
          _r('/join/:code', (s) => JoinScreen(code: s.pathParameters['code']!)),
          _r('/album/:id', (s) => AlbumScreen(id: _id(s))),
          _r('/artist/:id', (s) => ArtistScreen(id: _id(s))),
          _r('/playlist/:id', (s) => PlaylistScreen(id: _id(s))),
          _r('/mix/:id', (s) => MixScreen(id: s.pathParameters['id']!)),
        ],
      ),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});

/// The screens without a server: the music on this device, the queue, lyrics and Settings.
const deviceOnlyPaths = {
  AppRoutes.device,
  AppRoutes.queue,
  AppRoutes.lyrics,
  AppRoutes.settings,
  AppRoutes.calibrate,
  AppRoutes.ambient,
};

int _id(GoRouterState s) => int.tryParse(s.pathParameters['id'] ?? '') ?? -1;

GoRoute _r(String path, Widget Function(GoRouterState) build) =>
    GoRoute(path: path, pageBuilder: (context, state) => fadeThroughPage(state, build(state)));
