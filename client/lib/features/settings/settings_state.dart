// Settings state: privacy, scrobbling, autoplay (with the server default), first-run setup
// flags. Group-play latency is core/realtime/sync_settings.dart. Device-local values live in SharedPreferences (PrefKeys).
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/api/api_error.dart';
import '../../core/auth/session.dart';
import '../../core/models/json.dart';
import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/storage/prefs.dart';

// ---------- account ----------

/// The server's version (Account & server card).
final serverVersionProvider = FutureProvider.autoDispose<VersionInfo>((ref) => ref.watch(apiProvider).version());

// ---------- privacy ----------

/// "Share what I'm playing with friends" (`me/privacy`).
final privacyProvider = AsyncNotifierProvider.autoDispose<PrivacyNotifier, PrivacySettings>(PrivacyNotifier.new);

class PrivacyNotifier extends AsyncNotifier<PrivacySettings> {
  @override
  Future<PrivacySettings> build() => ref.watch(apiProvider).privacy();

  /// Optimistic; reverts and rethrows on failure.
  Future<void> setShare(bool on) async {
    final before = state.value;
    state = AsyncData(PrivacySettings(shareActivity: on));
    try {
      state = AsyncData(await ref.read(apiProvider).setPrivacy(PrivacySettings(shareActivity: on)));
    } catch (_) {
      if (before != null) state = AsyncData(before);
      rethrow;
    }
  }
}

// ---------- scrobbling ----------

/// ListenBrainz / Last.fm link state (`me/scrobble`); null when the server has no scrobbling.
final scrobbleProvider = AsyncNotifierProvider.autoDispose<ScrobbleNotifier, ScrobbleStatus?>(ScrobbleNotifier.new);

class ScrobbleNotifier extends AsyncNotifier<ScrobbleStatus?> {
  @override
  Future<ScrobbleStatus?> build() async {
    try {
      return await ref.watch(apiProvider).scrobbleStatus();
    } on NotFoundException {
      return null;
    }
  }

  ScrobbleStatus _parse(Object? o) => ScrobbleStatus.fromJson(asJson(o));

  /// A token links ListenBrainz; an empty one unlinks it.
  Future<void> setListenBrainz(String token) async {
    final s = await ref
        .read(apiProvider)
        .request('PUT', 'me/scrobble', body: {'listenbrainz_token': token.trim()}, parse: _parse);
    state = AsyncData(s);
  }

  Future<void> unlinkLastfm() async {
    final s = await ref
        .read(apiProvider)
        .request('PUT', 'me/scrobble', body: {'lastfm_session_key': ''}, parse: _parse);
    state = AsyncData(s);
  }

  /// The Last.fm page to sign in at; it sends the browser back to `mesic://lastfm?token=`.
  /// Marks a link flow as started: only then is a callback accepted (see [completeLastfm]).
  Future<Uri> lastfmAuthUrl() async {
    final url = await ref
        .read(apiProvider)
        .request(
          'GET',
          'me/lastfm/auth-url',
          query: {'cb': 'mesic://lastfm'},
          parse: (o) => Uri.parse(asString(asJson(o)['url'])),
        );
    await LastfmLinkFlow.begin(ref.read(sharedPreferencesProvider), _account());
    return url;
  }

  String _account() {
    final s = ref.read(sessionProvider);
    return '${s.server}#${s.user?.id}';
  }

  /// Completes the Last.fm link from the callback token; returns the Last.fm user name, or
  /// null when this app didn't start a link flow for this account in the last
  /// [LastfmLinkFlow.ttl] (any web page can open a `mesic://lastfm` link: ignore those).
  Future<String?> completeLastfm(String token) async {
    if (!await LastfmLinkFlow.take(ref.read(sharedPreferencesProvider), _account())) return null;
    final name = await ref
        .read(apiProvider)
        .request('GET', 'me/lastfm/callback', query: {'token': token}, parse: (o) => asString(asJson(o)['name']));
    ref.invalidateSelf();
    return name;
  }
}

/// The one-shot "this device asked Last.fm to link" marker behind [ScrobbleNotifier.completeLastfm].
abstract final class LastfmLinkFlow {
  static const ttl = Duration(minutes: 15);

  static Future<void> begin(SharedPreferences prefs, String account, {DateTime? now}) =>
      prefs.setJson(PrefKeys.lastfmPending, {'account': account, 'at': (now ?? DateTime.now()).millisecondsSinceEpoch});

  /// True (once) when a flow for [account] started less than [ttl] ago. Always clears it.
  static Future<bool> take(SharedPreferences prefs, String account, {DateTime? now}) async {
    final j = prefs.getJson(PrefKeys.lastfmPending);
    await prefs.remove(PrefKeys.lastfmPending);
    if (j == null || j['account'] != account) return false;
    final at = DateTime.fromMillisecondsSinceEpoch((j['at'] as num?)?.toInt() ?? 0);
    final age = (now ?? DateTime.now()).difference(at);
    return !age.isNegative && age < ttl;
  }
}

// ---------- share links ----------

/// Public share links this user made (track, album, playlist), newest first.
final shareLinksProvider = FutureProvider.autoDispose<List<ShareLink>>((ref) => ref.watch(apiProvider).shares());

// ---------- autoplay ----------

/// "Keep playing similar songs when the queue ends". Until the user flips it, the server's
/// `autoplay_default` applies (fetched after sign-in).
final autoplaySettingProvider = NotifierProvider<AutoplaySetting, bool>(AutoplaySetting.new);

class AutoplaySetting extends Notifier<bool> {
  @override
  bool build() => ref.read(sharedPreferencesProvider).getBool(PrefKeys.autoplay) ?? true;

  bool get userChose => ref.read(sharedPreferencesProvider).getBool(PrefKeys.autoplaySet) ?? false;

  void set(bool on) {
    state = on;
    ref.read(playerProvider.notifier).setAutoplay(on);
    unawaited(ref.read(sharedPreferencesProvider).setBool(PrefKeys.autoplaySet, true));
  }

  /// Applies the server default unless the user chose. Only for a live session: the client
  /// comes from the session itself (the sign-in listener runs before [apiProvider] has
  /// rebuilt, so it could still hold the signed-out "Not signed in" error), and an answer
  /// that lands after a sign-out or account switch is dropped.
  Future<void> applyServerDefault() async {
    if (userChose) return;
    final api = ref.read(sessionProvider).api;
    if (api == null) return;
    bool live() => ref.read(sessionProvider).api == api;
    try {
      final on = await api.autoplayDefault();
      if (userChose || !live()) return;
      state = on;
      ref.read(playerProvider.notifier).setAutoplay(on);
    } catch (e) {
      if (live()) debugPrint('Autoplay default: $e');
    }
  }
}

// ---------- first-run setup ----------

/// Called before a sign-in from the login screen: a device that never finished setup owes it.
Future<void> markSetupPendingIfNew(SharedPreferences p) async {
  if (p.getBool(PrefKeys.onboarded) ?? false) return;
  await p.setBool(PrefKeys.setupPending, true);
}

/// A sign-in attempt failed: nothing is owed.
Future<void> clearSetupPending(SharedPreferences p) => p.remove(PrefKeys.setupPending);

/// Setup finished or skipped.
Future<void> markOnboarded(SharedPreferences p) async {
  await p.setBool(PrefKeys.onboarded, true);
  await p.remove(PrefKeys.setupPending);
}

/// Launch-time settings work: sessions that existed before this version count as onboarded
/// (setup is for new sign-ins only), and the server's autoplay default is applied after
/// every sign-in.
void settingsBootstrap(Ref ref) {
  final prefs = ref.read(sharedPreferencesProvider);
  final session = ref.read(sessionProvider);
  if (session.isSignedIn && !(prefs.getBool(PrefKeys.setupPending) ?? false)) {
    unawaited(prefs.setBool(PrefKeys.onboarded, true));
  }
  if (session.isSignedIn) unawaited(ref.read(autoplaySettingProvider.notifier).applyServerDefault());
  ref.listen(sessionProvider.select((s) => s.isSignedIn), (was, now) {
    if (now && was != true) unawaited(ref.read(autoplaySettingProvider.notifier).applyServerDefault());
  });
}
