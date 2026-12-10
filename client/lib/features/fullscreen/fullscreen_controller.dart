// Full-screen player state and its side effects: OS full screen on desktop, immersive mode on
// Android, and keeping the screen awake while music plays on the stage. Widgets only call
// enter / exit / toggle; everything the window and the system need happens here.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/auth/session.dart';
import '../../core/platform/window_mode.dart';
import '../../core/player/player_providers.dart';
import '../../core/visualizer/visualizer_settings.dart';

@immutable
class FullscreenState {
  const FullscreenState({this.on = false, this.auto = false, this.lyrics = false, this.upNext = false});

  /// The stage is showing.
  final bool on;

  /// Entered by turning an Android phone to landscape (turning back leaves).
  final bool auto;

  /// Lyrics focus: big lyrics, small artwork.
  final bool lyrics;

  /// Up next instead of lyrics in the side panel.
  final bool upNext;

  FullscreenState copyWith({bool? on, bool? auto, bool? lyrics, bool? upNext}) => FullscreenState(
    on: on ?? this.on,
    auto: auto ?? this.auto,
    lyrics: lyrics ?? this.lyrics,
    upNext: upNext ?? this.upNext,
  );

  @override
  bool operator ==(Object other) =>
      other is FullscreenState &&
      other.on == on &&
      other.auto == auto &&
      other.lyrics == lyrics &&
      other.upNext == upNext;

  @override
  int get hashCode => Object.hash(on, auto, lyrics, upNext);
}

final fullscreenProvider = NotifierProvider<FullscreenController, FullscreenState>(FullscreenController.new);

/// True once the stage has finished fading in and fully covers the shell (which then stops
/// animating underneath).
final fullscreenCoversShellProvider = NotifierProvider<_Covers, bool>(_Covers.new);

class _Covers extends Notifier<bool> {
  @override
  bool build() => false;
  void set(bool v) => state = v;
}

bool get _isDesktop => switch (defaultTargetPlatform) {
  TargetPlatform.linux || TargetPlatform.windows || TargetPlatform.macOS => !kIsWeb,
  _ => false,
};

bool get _isAndroid => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

class FullscreenController extends Notifier<FullscreenState> {
  bool _osRequested = false;
  bool _osConfirmed = false;

  /// Left before the window manager confirmed entering: a late "entered" is undone.
  bool _osCancelled = false;

  /// setFullScreen calls not yet answered, and the latest one's value. A change reported
  /// meanwhile that disagrees with the latest request answers an earlier one (F pressed several
  /// times quickly) and is stale: acting on it would close the stage the newest request opened.
  int _osPending = 0;
  bool _osLatest = false;
  bool _immersive = false;
  bool? _awake;
  bool _foreground = true;

  @override
  FullscreenState build() {
    // Playing here, or on the Connect device the stage shows.
    ref.listen(playerProvider.select((s) => s.playing), (_, _) => _applyAwake());
    ref.listen(remoteNowPlayingProvider.select((r) => r?.playing), (_, _) => _applyAwake());
    // Signed out (or the session ended, or now a guest) with the stage up: the screens outside
    // the app shell have no way out of full screen, so leave it now and don't come back on the
    // next sign-in.
    ref.listen(sessionProvider.select((s) => s.isSignedIn), (_, signedIn) {
      if (!signedIn) exit(clear: true);
    });
    final sub = WindowMode.fullScreenChanges.listen(onOsFullscreenChanged);
    final life = AppLifecycleListener(
      onStateChange: (s) {
        _foreground = s == AppLifecycleState.resumed || s == AppLifecycleState.inactive;
        _applyAwake();
      },
    );
    ref.onDispose(() {
      unawaited(sub.cancel());
      life.dispose();
      // No reading state here: what the system was asked to do is tracked in fields.
      _undoSystem();
      if (_awake == true) unawaited(WindowMode.setKeepScreenOn(false));
    });
    return const FullscreenState();
  }

  void enter({bool auto = false, bool lyrics = false}) {
    if (state.on) {
      if (lyrics && !state.lyrics) state = state.copyWith(lyrics: true);
      return;
    }
    state = state.copyWith(on: true, auto: auto, lyrics: lyrics);
    if (_isDesktop && ref.read(visualizerSettingsProvider).osFullscreen) {
      _osRequested = true;
      _osConfirmed = false;
      _osCancelled = false;
      _setOs(true);
    }
    if (_isAndroid) {
      _immersive = true;
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
    }
    _applyAwake();
  }

  /// [clear] also forgets lyrics focus and up next (sign-out).
  void exit({bool clear = false}) {
    if (!state.on) {
      if (clear) state = const FullscreenState();
      return;
    }
    state = clear ? const FullscreenState() : state.copyWith(on: false, auto: false);
    _undoSystem();
    _applyAwake();
  }

  void toggle() => state.on ? exit() : enter();

  void toggleLyrics() => state = state.copyWith(lyrics: !state.lyrics, upNext: false);

  void toggleUpNext() => state = state.copyWith(upNext: !state.upNext, lyrics: false);

  /// The window entered or left OS full screen (our own request, or the window manager).
  void onOsFullscreenChanged(bool full) {
    if (_osPending > 0 && full != _osLatest) return;
    if (full) {
      if (_osRequested) {
        _osConfirmed = true;
      } else if (_osCancelled) {
        // Our own request, answered after the stage had already closed again (F, Esc quickly):
        // don't leave the plain app stuck in full screen.
        _osCancelled = false;
        _setOs(false);
      }
      return;
    }
    _osCancelled = false;
    // Left through the window manager (Esc in a WM, the green button, Super+Down...).
    if (state.on && _osConfirmed) {
      _osRequested = _osConfirmed = false;
      exit();
    }
  }

  void _undoSystem() {
    if (_osRequested) {
      _osCancelled = !_osConfirmed;
      _osRequested = _osConfirmed = false;
      _setOs(false);
    }
    if (_immersive) {
      _immersive = false;
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
  }

  void _setOs(bool on) {
    _osPending++;
    _osLatest = on;
    unawaited(WindowMode.setFullScreen(on).whenComplete(() => _osPending--));
  }

  void _applyAwake() {
    final remote = ref.read(remoteNowPlayingProvider);
    final playing = remote != null ? remote.playing : ref.read(playerProvider).playing;
    final want = state.on && _foreground && playing;
    if (want == (_awake ?? false)) return;
    _awake = want;
    unawaited(WindowMode.setKeepScreenOn(want));
  }
}
