// Links opened into the app: `mesic://join/<code>` (group invites, also `?server=`),
// `<server>/join/<code>` share links, and the Last.fm sign-in callback
// (`mesic://lastfm?token=`). Same scheme and routes as the old app (app/src/lib/invite.ts).
// Android: intent filter in AndroidManifest.xml. Linux: GApplication command line (the
// runner is single-instance). Windows: registry handler + forwarding to the running window
// (windows/runner/main.cpp). macOS: CFBundleURLTypes in Info.plist.
import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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

/// Starts listening for links (the initial one included) and routes them. Idempotent.
final deepLinksProvider = Provider<DeepLinks>((ref) {
  final links = DeepLinks((route) => ref.read(routerProvider).go(route));
  ref.onDispose(links.dispose);
  return links;
});

class DeepLinks {
  DeepLinks(this._go);
  final void Function(String route) _go;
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
    final route = routeForLink(url);
    if (route == null) return false;
    _go(route);
    return true;
  }

  void dispose() => _sub?.cancel();
}
