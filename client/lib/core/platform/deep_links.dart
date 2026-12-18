// Links opened into the app: `mesic://join/<code>` (group invites, also `?server=`),
// `<server>/join/<code>` share links, and the Last.fm sign-in callback
// (`mesic://lastfm?token=`). Same scheme and routes as the old app (app/src/lib/invite.ts).
// Android: intent filter in AndroidManifest.xml. Linux: GApplication command line (the
// runner is single-instance). Windows: registry handler + forwarding to the running window
// (windows/runner/main.cpp). macOS: CFBundleURLTypes in Info.plist.
// Also `mesic://shortcut/<name>` from the Android launcher shortcuts.
import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/session.dart';
import '../offline/offline_source.dart';
import '../player/player_providers.dart';
import '../router/router.dart';
import '../router/routes.dart';

@immutable
class Invite {
  const Invite(this.code, {this.server});

  /// Six letters/digits, upper case.
  final String code;

  /// The inviting server's root (guests join through it), when the link carried one.
  final String? server;

  @override
  bool operator ==(Object other) => other is Invite && other.code == code && other.server == server;

  @override
  int get hashCode => Object.hash(code, server);

  @override
  String toString() => 'Invite($code, $server)';
}

final _code = RegExp(r'^[A-Za-z0-9]{6}$');

/// A bare code, a `mesic://join/<code>` link or an `http(s)://<server>/join/<code>` share link.
Invite? parseInvite(String input) {
  final s = input.trim();
  if (_code.hasMatch(s)) return Invite(s.toUpperCase());
  final app = RegExp(r'^mesic://join/([A-Za-z0-9]{6})/?(?:\?(.*))?$', caseSensitive: false).firstMatch(s);
  if (app != null) {
    final query = app[2] == null ? const <String, String>{} : Uri.splitQueryString(app[2]!);
    final server = query['server'];
    final ok = server != null && RegExp('^https?://').hasMatch(server);
    return Invite(app[1]!.toUpperCase(), server: ok ? server.replaceFirst(RegExp(r'/+$'), '') : null);
  }
  final u = Uri.tryParse(s);
  if (u == null || (u.scheme != 'http' && u.scheme != 'https') || u.host.isEmpty) return null;
  final j = RegExp(r'^(.*)/join/([A-Za-z0-9]{6})/?$').firstMatch(u.path);
  if (j == null) return null;
  return Invite(j[2]!.toUpperCase(), server: '${u.origin}${j[1]}');
}

/// The app route for an opened link, or null when it isn't one of ours.
String? routeForLink(String url) {
  final inv = parseInvite(url);
  if (inv != null) {
    final base = AppRoutes.join(inv.code);
    return inv.server == null ? base : '$base?server=${Uri.encodeQueryComponent(inv.server!)}';
  }
  final lf = RegExp(r'^mesic://lastfm/?\?(.*)$', caseSensitive: false).firstMatch(url.trim());
  if (lf != null) {
    final token = Uri.splitQueryString(lf[1]!)['token'];
    return token == null || token.isEmpty
        ? null
        : '${AppRoutes.settings}?lastfm_token=${Uri.encodeQueryComponent(token)}';
  }
  return null;
}

/// Long-press launcher shortcuts (android/app/src/main/res/xml/shortcuts.xml) and the Quick
/// actions widget (android/.../widgets/MediaWidgets.kt).
enum ShortcutAction { shuffleLiked, resume, device, search }

/// `mesic://shortcut/<name>` → its action; null for anything else.
ShortcutAction? parseShortcut(String url) {
  final m = RegExp(r'^mesic://shortcut/([a-z-]+)/?$', caseSensitive: false).firstMatch(url.trim());
  return switch (m?[1]?.toLowerCase()) {
    'shuffle-liked' => ShortcutAction.shuffleLiked,
    'resume' => ShortcutAction.resume,
    'device' => ShortcutAction.device,
    'search' => ShortcutAction.search,
    _ => null,
  };
}

/// Starts listening for links (the initial one included) and routes them. Idempotent.
final deepLinksProvider = Provider<DeepLinks>((ref) {
  final links = DeepLinks((route) => ref.read(routerProvider).go(route), onShortcut: (a) => runShortcut(ref, a));
  ref.onDispose(links.dispose);
  return links;
});

class DeepLinks {
  DeepLinks(this._go, {this.onShortcut});
  final void Function(String route) _go;
  final FutureOr<void> Function(ShortcutAction action)? onShortcut;
  StreamSubscription<Uri>? _sub;

  void start() {
    if (_sub != null) return;
    try {
      _sub = AppLinks().uriLinkStream.listen(
        (uri) => handle(uri.toString()),
        onError: (Object e) => debugPrint('Deep link: $e'),
      );
    } catch (e) {
      debugPrint('Deep links unavailable: $e');
    }
  }

  /// Routes [url] when it is ours; returns whether it was.
  bool handle(String url) {
    final shortcut = parseShortcut(url);
    if (shortcut != null && onShortcut != null) {
      unawaited(Future.sync(() => onShortcut!(shortcut)).catchError((Object e) => debugPrint('Shortcut: $e')));
      return true;
    }
    final route = routeForLink(url);
    if (route == null) return false;
    _go(route);
    return true;
  }

  void dispose() => _sub?.cancel();
}

/// Does what a launcher shortcut asks. Playing needs a session; without one the router is on
/// the sign-in screen anyway.
Future<void> runShortcut(Ref ref, ShortcutAction action) async {
  switch (action) {
    case ShortcutAction.device:
      ref.read(routerProvider).go(AppRoutes.device);
    case ShortcutAction.search:
      ref.read(routerProvider).go(AppRoutes.search);
    case ShortcutAction.resume:
      await ref.read(playerProvider.notifier).play();
    case ShortcutAction.shuffleLiked:
      if (ref.read(sessionProvider).api == null) return;
      final tracks = await ref.read(offlineSourceProvider).liked(); // the last list seen when offline
      if (tracks.isEmpty) return;
      ref.read(routerProvider).go(AppRoutes.liked);
      await ref.read(playerProvider.notifier).playTracks(tracks, shuffle: true, from: PlayContext.liked);
  }
}
