/// Parsing of the server address a user types ("192.168.1.5:8080", "music.example.com/mesic",
/// "https://host/api/v1/") into the server root URL, always ending in `/`.
sealed class ServerUrlResult {
  const ServerUrlResult();
}

final class ValidServerUrl extends ServerUrlResult {
  const ValidServerUrl(this.uri);

  /// Server root, e.g. `http://192.168.1.5:8080/` or `https://host/mesic/`.
  final Uri uri;
}

final class InvalidServerUrl extends ServerUrlResult {
  const InvalidServerUrl(this.reason);
  final String reason;
}

ServerUrlResult parseServerUrl(String input) {
  var s = input.trim();
  if (s.isEmpty) return const InvalidServerUrl('Enter your server address.');
  if (s.contains(' ')) return const InvalidServerUrl('Addresses have no spaces.');
  final hasScheme = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://').hasMatch(s);
  if (hasScheme && !s.startsWith(RegExp('https?://', caseSensitive: false))) {
    return const InvalidServerUrl('Use an http:// or https:// address.');
  }
  // Without a scheme: LAN addresses are usually plain http, public hostnames https.
  if (!hasScheme) s = '${_looksLocal(s) ? 'http' : 'https'}://$s';
  final Uri uri;
  try {
    uri = Uri.parse(s);
  } on FormatException {
    return const InvalidServerUrl("That doesn't look like an address.");
  }
  if (uri.host.isEmpty) return const InvalidServerUrl("That doesn't look like an address.");
  var path = uri.path;
  // People paste the API or a page URL; keep the root.
  for (final suffix in ['/api/v1/', '/api/v1', '/api/', '/api', '/login', '/setup']) {
    if (path.toLowerCase().endsWith(suffix)) {
      path = path.substring(0, path.length - suffix.length);
      break;
    }
  }
  // The admin panel (`/admin`, `/admin/users`, ...) lives under the server root too.
  final admin = RegExp(r'/admin(/.*)?$', caseSensitive: false).firstMatch(path);
  if (admin != null) path = path.substring(0, admin.start);
  path = path.replaceAll(RegExp(r'/+$'), '');
  return ValidServerUrl(
    Uri(
      scheme: uri.scheme.toLowerCase(),
      host: uri.host.toLowerCase(),
      port: uri.hasPort ? uri.port : null,
      path: '$path/',
    ),
  );
}

bool _looksLocal(String hostish) {
  final host = hostish.split(RegExp('[:/]')).first.toLowerCase();
  if (host == 'localhost' || host.endsWith('.local') || host.endsWith('.lan') || host.endsWith('.home')) return true;
  if (!host.contains('.')) return true; // bare hostname
  final ip = RegExp(r'^(\d+)\.(\d+)\.(\d+)\.(\d+)$').firstMatch(host);
  if (ip == null) return false;
  final a = int.parse(ip[1]!), b = int.parse(ip[2]!);
  return a == 10 ||
      a == 127 ||
      (a == 192 && b == 168) ||
      (a == 172 && b >= 16 && b <= 31) ||
      (a == 100 && b >= 64 && b <= 127);
}

/// The server root that really answered `GET <server>api/v1/version` after following the
/// `Location`s of [redirects] (a proxy sending http to https, or the root to `/mesic`).
/// Later requests must go there: a redirected POST isn't followed, and it would already have
/// sent the password over http. A hop from https to http is never taken over, nor is an
/// address that isn't the version endpoint: then it stays [server].
Uri redirectedServer(Uri server, Iterable<Uri> redirects) {
  if (redirects.isEmpty) return server;
  const endpoint = '/api/v1/version';
  var at = server.resolve('api/v1/version');
  for (final location in redirects) {
    final next = at.resolveUri(location);
    if (at.scheme == 'https' && next.scheme != 'https') return server;
    at = next;
  }
  if (!at.path.endsWith(endpoint)) return server;
  return Uri(
    scheme: at.scheme,
    host: at.host,
    port: at.hasPort ? at.port : null,
    path: '${at.path.substring(0, at.path.length - endpoint.length)}/',
  );
}

/// [displayServer] for a text field: keeps the scheme when [parseServerUrl] would guess
/// another one (https on a LAN address).
String editableServer(Uri server) {
  final short = displayServer(server);
  final parsed = parseServerUrl(short);
  return parsed is ValidServerUrl && parsed.uri == server ? short : server.toString().replaceAll(RegExp(r'/+$'), '');
}

/// Human display form: no scheme for https, no trailing slash.
String displayServer(Uri server) {
  final s = server.toString().replaceAll(RegExp(r'/+$'), '');
  return s.startsWith('https://') ? s.substring(8) : s;
}
