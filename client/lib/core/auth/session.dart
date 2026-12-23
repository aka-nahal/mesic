// Sign-in state and the authenticated API client. Native clients use bearer tokens with
// refresh (crates/api-client), never the web player's cookie login.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_error.dart';
import '../api/mesic_api.dart';
import '../models/models.dart';
import '../storage/prefs.dart';
import '../storage/session_store.dart';

/// [deviceOnly]: no server; the app plays the music on this device ("Use without a server"
/// on the sign-in screen). Remembered across launches until a server is connected.
enum AuthStatus { signedOut, signedIn, guest, deviceOnly }

/// A guest pass for one group session (`POST group/{code}/guest`): no account, only the join
/// and group screens, gone when the session ends. Never stored: a restart signs the guest out.
@immutable
class GuestPass {
  const GuestPass({required this.code, required this.name, required this.memberId, required this.expiresAt});

  /// The session this pass is for.
  final String code;

  /// The name the guest gave (the server shows it as "name (guest)").
  final String name;
  final String memberId;

  /// Unix seconds.
  final int expiresAt;
}

@immutable
class AuthState {
  const AuthState._(this.status, {this.server, this.user, this.api, this.notice, this.guest});

  const AuthState.signedOut({Uri? lastServer, String? notice})
    : this._(AuthStatus.signedOut, server: lastServer, notice: notice);

  AuthState.signedIn(MesicApi api, User user) : this._(AuthStatus.signedIn, server: api.server, user: user, api: api);

  /// Using the app without a server: only the music on this device.
  const AuthState.deviceOnly({Uri? lastServer}) : this._(AuthStatus.deviceOnly, server: lastServer);

  /// A guest in one group session: [api] carries the guest pass as its bearer token and only
  /// works for that session's endpoints and socket. [user] stays null.
  AuthState.guest(MesicApi api, GuestPass pass) : this._(AuthStatus.guest, server: api.server, api: api, guest: pass);

  final AuthStatus status;

  /// Signed in: the server. Signed out: the last server used (to prefill the form).
  final Uri? server;
  final User? user;
  final MesicApi? api;

  /// Why we are signed out, when it wasn't the user's choice ("Your session has ended").
  final String? notice;

  /// The guest pass while in a group session as a guest.
  final GuestPass? guest;

  /// Signed in with an account (a guest is not).
  bool get isSignedIn => status == AuthStatus.signedIn;

  bool get isGuest => status == AuthStatus.guest;

  /// No server: the music on this device only.
  bool get isDeviceOnly => status == AuthStatus.deviceOnly;
}

/// The session restored from storage before the first frame (overridden in `main()`).
final initialSessionProvider = Provider<StoredSession?>((ref) => null);

final sessionStoreProvider = Provider<SessionStore>((ref) => SecureSessionStore());

/// Builds API clients; overridden in tests to inject a fake HTTP adapter.
final apiFactoryProvider = Provider<MesicApiFactory>((ref) => MesicApi.new);

typedef MesicApiFactory = MesicApi Function({
  required Uri server,
  TokenPair? tokens,
  TokensChanged? onTokens,
  void Function()? onSessionExpired,
});

final sessionProvider = NotifierProvider<SessionController, AuthState>(SessionController.new);

/// The signed-in API client. Only read it below the signed-in shell (the router guarantees
/// a session there); it throws [NoSessionException] otherwise.
final apiProvider = Provider<MesicApi>((ref) {
  final api = ref.watch(sessionProvider.select((s) => s.api));
  if (api == null) throw const NoSessionException();
  return api;
});

/// The signed-in user (null while signed out).
final currentUserProvider = Provider<User?>((ref) => ref.watch(sessionProvider.select((s) => s.user)));

class SessionController extends Notifier<AuthState> {
  @override
  AuthState build() {
    final stored = ref.read(initialSessionProvider);
    if (stored != null) {
      final api = _makeApi(stored.server, stored.tokens);
      // Refresh the user in the background (role changes); failures are fine offline.
      unawaited(
        api
            .me()
            .then((u) {
              if (state.api == api) state = AuthState.signedIn(api, u);
            })
            .catchError((_) {}),
      );
      return AuthState.signedIn(api, stored.tokens.user);
    }
    final prefs = ref.read(sharedPreferencesProvider);
    final last = prefs.getString(PrefKeys.lastServer);
    final lastServer = last == null ? null : Uri.tryParse(last);
    if (prefs.getBool(PrefKeys.deviceOnly) ?? false) return AuthState.deviceOnly(lastServer: lastServer);
    return AuthState.signedOut(lastServer: lastServer);
  }

  MesicApi _makeApi(Uri server, TokenPair? tokens) {
    late final MesicApi api;
    api = ref.read(apiFactoryProvider)(
      server: server,
      tokens: tokens,
      // Only the live client may persist: a refresh that lands after sign-out (or after a
      // newer login) must never write a session back.
      onTokens: (t) {
        if (state.api == api) unawaited(ref.read(sessionStoreProvider).write(StoredSession(server: server, tokens: t)));
      },
      onSessionExpired: () {
        if (state.api == api) unawaited(_expire());
      },
    );
    return api;
  }

  /// An API client without a session (public endpoints: version, group lookup, guest join).
  MesicApi publicApi(Uri server) => ref.read(apiFactoryProvider)(server: server);

  /// Enters [pass]'s group session as a guest (only while signed out). The pass is the bearer
  /// token; a refusal of it (expired, session over) ends guest mode like [endGuest].
  void startGuest(Uri server, String token, GuestPass pass) {
    if (state.isSignedIn) throw StateError('signed in');
    late final MesicApi api;
    api = ref.read(apiFactoryProvider)(
      server: server,
      tokens: TokenPair(
        accessToken: token,
        refreshToken: '',
        expiresIn: (pass.expiresAt - DateTime.now().millisecondsSinceEpoch ~/ 1000).clamp(0, 1 << 31),
        user: User(id: 0, username: '${pass.name} (guest)'),
      ),
      onSessionExpired: () {
        if (state.api == api) endGuest(notice: 'Your guest pass has ended.');
      },
    );
    state = AuthState.guest(api, pass);
  }

  /// Uses the app without a server (the music on this device), also after a restart.
  Future<void> useDeviceOnly() async {
    if (state.isSignedIn) return;
    endGuest();
    state = AuthState.deviceOnly(lastServer: state.server);
    await ref.read(sharedPreferencesProvider).setBool(PrefKeys.deviceOnly, true);
  }

  /// Leaves device-only use for the sign-in screen ("Connect a server"). Songs liked on this
  /// device, and the queue, stay.
  Future<void> connectServer() async {
    if (!state.isDeviceOnly) return;
    state = AuthState.signedOut(lastServer: state.server);
    await ref.read(sharedPreferencesProvider).remove(PrefKeys.deviceOnly);
  }

  /// Leaves guest mode (back to the sign-in screen, which shows [notice]).
  void endGuest({String? notice}) {
    if (!state.isGuest) return;
    state = AuthState.signedOut(lastServer: state.server, notice: notice);
  }

  /// Checks that [server] answers like a Mesic server (public `GET /api/v1/version`). Returns
  /// the address to sign in at: another one when the server redirected.
  Future<(Uri, VersionInfo)> probe(Uri server) => ref.read(apiFactoryProvider)(server: server).probe();

  /// Signs in; throws [ApiException] (e.g. [WrongCredentialsException]).
  Future<void> login(Uri server, String username, String password) async {
    endGuest();
    final api = _makeApi(server, null);
    final tokens = await api.login(username.trim(), password, deviceName: deviceName());
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setString(PrefKeys.lastServer, server.toString());
    await prefs.setString(PrefKeys.lastUsername, username.trim());
    await prefs.remove(PrefKeys.deviceOnly);
    state = AuthState.signedIn(api, tokens.user);
    // onTokens ignored the login pair (the client wasn't live yet): persist it now.
    await ref.read(sessionStoreProvider).write(StoredSession(server: server, tokens: api.tokens ?? tokens));
  }

  /// Signs out: forgets the session, then revokes the refresh token on the server (best
  /// effort; [MesicApi.logout] refreshes a stale access token first so the revoke lands).
  Future<void> logout() async {
    final api = state.api;
    state = AuthState.signedOut(lastServer: state.server);
    await ref.read(sessionStoreProvider).clear();
    await api?.logout();
    // Belt and braces: nothing written while the revoke ran may survive it (unless the
    // user has already signed in again).
    if (!state.isSignedIn) await ref.read(sessionStoreProvider).clear();
  }

  Future<void> _expire() async {
    state = AuthState.signedOut(lastServer: state.server, notice: const UnauthorizedException().message);
    await ref.read(sessionStoreProvider).clear();
  }

  /// "Mesic on Linux (hostname)": shown in the server's device list.
  static String deviceName() {
    final os = switch (defaultTargetPlatform) {
      TargetPlatform.android => 'Android',
      TargetPlatform.linux => 'Linux',
      TargetPlatform.windows => 'Windows',
      TargetPlatform.macOS => 'macOS',
      TargetPlatform.iOS => 'iOS',
      TargetPlatform.fuchsia => 'Fuchsia',
    };
    String? host;
    try {
      if (!kIsWeb) host = Platform.localHostname;
    } catch (_) {}
    return host == null || host.isEmpty || host == 'localhost' ? 'Mesic on $os' : 'Mesic on $os ($host)';
  }
}
