import 'dart:async';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' show MPVLogLevel;
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'core/auth/session.dart';
import 'core/lights/flash_lights.dart';
import 'core/platform/android_widgets.dart';
import 'core/platform/desktop_window.dart';
import 'core/platform/discord_presence.dart';
import 'core/platform/global_hotkeys.dart';
import 'core/platform/lyrics_overlay.dart';
import 'core/platform/platform_bootstrap.dart';
import 'core/platform/tray.dart';
import 'core/player/engine.dart';
import 'core/player/media_art.dart';
import 'core/player/media_session.dart';
import 'core/player/player_providers.dart';
import 'core/storage/prefs.dart';
import 'core/storage/session_store.dart';
import 'core/widgets/track_actions.dart' show likeOverridesProvider;
import 'features/lyrics_overlay/overlay_app.dart';
import 'features/now_playing/lyrics_view.dart' show lyricsPrefetchProvider;

Future<void> main(List<String> args) async {
  // The desktop lyrics overlay: the runner starts a second engine with this argument, in its
  // own transparent window. It is only the lyrics: no player, no plugins.
  if (args.contains(lyricsOverlayArg)) {
    if (kReleaseMode) debugPrint = (String? message, {int? wrapWidth}) {};
    return runLyricsOverlay();
  }
  // Release builds keep quiet: nothing from the app goes to the system log (logcat, the
  // console). Android log calls are stripped by R8 too (android/app/proguard-rules.pro).
  if (kReleaseMode) debugPrint = (String? message, {int? wrapWidth}) {};
  WidgetsFlutterBinding.ensureInitialized();

  // Linux and Windows play through libmpv (media_kit); Android and macOS use just_audio's
  // native backends.
  if (!kIsWeb && (Platform.isLinux || Platform.isWindows)) {
    JustAudioMediaKit.ensureInitialized(linux: true, windows: true);
    JustAudioMediaKit.title = 'Mesic';
    JustAudioMediaKit.prefetchPlaylist = true;
    if (playerTraceEnabled) {
      JustAudioMediaKit.mpvLogLevel = MPVLogLevel.info;
      Logger.root.level = Level.ALL;
      Logger.root.onRecord.listen((r) => debugPrint('[${r.loggerName}] ${r.message}'));
    }
  }

  final prefs = await SharedPreferences.getInstance();
  final store = SecureSessionStore();
  final stored = await store.read();

  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      sessionStoreProvider.overrideWithValue(store),
      initialSessionProvider.overrideWithValue(stored),
    ],
    // Screens show errors with a retry button; no silent background retries.
    retry: (count, error) => null,
  );

  // The player lives for the whole process (queue and position are restored lazily).
  final controller = container.read(playerControllerProvider);
  final likeChanges = StreamController<void>.broadcast();
  container.listen(likeOverridesProvider, (_, _) => likeChanges.add(null));
  final handler = MesicAudioHandler(
    controller,
    art: MediaArtCache(coverUrl: (id, size) => container.read(sessionProvider).api?.coverUrl(id, size: size)),
    likes: MediaLikes(
      available: () => container.read(sessionProvider).isSignedIn,
      isLiked: (t) => container.read(likeOverridesProvider.notifier).isLiked(t),
      toggle: (t) => container.read(likeOverridesProvider.notifier).toggle(t),
      changes: likeChanges.stream,
    ),
  );
  unawaited(initMediaSession(handler));
  // Android home-screen widgets and the Quick Settings tile (core/platform/android_widgets.dart).
  if (!kIsWeb && Platform.isAndroid) AndroidWidgetSync(controller, art: handler.art, likes: handler.likes).start();
  unawaited(_configureAudioSession());
  // Desktop: tray icon, close to tray, global shortcuts and the Discord status. Listened to
  // (not just read) so they follow their settings for the whole run.
  if (isDesktopWindow) {
    container.read(trayProvider);
    container.listen(closeToTrayBindingProvider, (_, _) {});
    container.listen(globalHotkeysProvider, (_, _) {});
    container.listen(discordPresenceProvider, (_, _) {});
    // Desktop lyrics: opens the overlay again where it was snapped, if it was on.
    container.listen(lyricsOverlayProvider, (_, _) {});
  }
  // Android: the camera flash on the beat, when turned on (core/lights/flash_lights.dart).
  if (!kIsWeb && Platform.isAndroid) container.listen(flashLightsProvider, (_, _) {});
  // The next song's lyrics load while this one plays.
  container.listen(lyricsPrefetchProvider, (_, _) {});
  // Deep links, update checks, onboarding flags (core/platform/platform_bootstrap.dart).
  container.read(platformBootstrapProvider);

  runApp(UncontrolledProviderScope(container: container, child: const MesicApp()));
}

Future<void> _configureAudioSession() async {
  try {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());
  } catch (e) {
    debugPrint('Audio session: $e');
  }
}
