// Desktop lyrics: a transparent strip you drag over an empty part of the screen and snap. Once
// snapped it has no frame and lets every click through; while a song with synced lyrics plays,
// its lines show up there. This side keeps the setting, opens and closes the window (through
// the runner) and streams the song, its lyrics, the playback clock and the look to it; the
// overlay itself is lib/features/lyrics_overlay/overlay_app.dart.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/now_playing/lyrics_view.dart' show lyricsProvider;
import '../lyrics/overlay_protocol.dart';
import '../models/models.dart';
import '../player/player_providers.dart';
import '../storage/prefs.dart';
import '../theme/palette.dart';
import 'desktop_window.dart';

export '../lyrics/overlay_protocol.dart';

/// Desktop lyrics exist on Linux, Windows and macOS.
bool get lyricsOverlaySupported => debugLyricsOverlaySupported ?? isDesktopWindow;

/// Tests: pretend to be (or not be) on the desktop.
@visibleForTesting
bool? debugLyricsOverlaySupported;

final lyricsOverlayProvider = NotifierProvider<LyricsOverlayController, LyricsOverlayPrefs>(
  LyricsOverlayController.new,
);

class LyricsOverlayController extends Notifier<LyricsOverlayPrefs> {
  /// The window has been asked to open (and not to close since).
  bool _open = false;

  /// The overlay engine said it is ready: messages reach it.
  bool _ready = false;

  ProviderSubscription<AsyncValue<Lyrics?>>? _lyricsSub;
  ProviderSubscription<AsyncValue<ArtworkPalette>>? _paletteSub;
  final _subs = <ProviderSubscription<Object?>>[];

  @override
  LyricsOverlayPrefs build() {
    final prefs = LyricsOverlayPrefs.fromJson(ref.read(sharedPreferencesProvider).getJson(PrefKeys.lyricsOverlay));
    if (!lyricsOverlaySupported) return prefs;
    OverlayChannel.channel.setMethodCallHandler(_onNative);
    ref.onDispose(() {
      OverlayChannel.channel.setMethodCallHandler(null);
      _stopFollowing();
      if (_open) unawaited(OverlayChannel.call<void>('close'));
    });
    if (prefs.enabled) scheduleMicrotask(() => _openWindow(prefs));
    return prefs;
  }

  void _save(LyricsOverlayPrefs next) {
    state = next;
    unawaited(ref.read(sharedPreferencesProvider).setJson(PrefKeys.lyricsOverlay, next.toJson()));
  }

  // ---- What the settings and the tray call.

  /// Turns desktop lyrics on (the strip comes up to be placed, or where it was snapped) or off.
  Future<void> setEnabled(bool on) async {
    if (on == state.enabled) return;
    _save(state.copyWith(enabled: on));
    if (on) {
      await _openWindow(state);
    } else {
      await _closeWindow();
    }
  }

  Future<void> toggle() => setEnabled(!state.enabled);

  /// Brings the frame back to move or resize the strip (turning it on if needed).
  Future<void> reposition() async {
    _save(state.copyWith(enabled: true, snapped: false));
    if (!_open) {
      await _openWindow(state);
    } else {
      await OverlayChannel.call<void>('setClickThrough', false);
      _sendStyle();
    }
  }

  /// Back to the default place (and to placing it).
  Future<void> resetPlace() async {
    _save(state.copyWith(bounds: () => null, snapped: false, enabled: true));
    final b = await _defaultBounds();
    if (_open) {
      await OverlayChannel.call<void>('setBounds', b.toMap());
      await OverlayChannel.call<void>('setClickThrough', false);
      _sendStyle();
    } else {
      await _openWindow(state);
    }
  }

  void setStyle(OverlayStyle style) {
    _save(state.copyWith(style: style));
    _sendStyle();
  }

  // ---- The window.

  Future<OverlayBounds> _defaultBounds() async {
    final work = OverlayBounds.fromAny(await OverlayChannel.call<Object?>('workArea'));
    return OverlayBounds.defaultFor(work ?? const OverlayBounds(0, 0, 1920, 1040));
  }

  Future<void> _openWindow(LyricsOverlayPrefs p) async {
    if (_open) return;
    _open = true;
    _ready = false;
    final bounds = p.bounds ?? await _defaultBounds();
    await OverlayChannel.call<void>('open', {...bounds.toMap(), 'clickThrough': p.snapped});
    _startFollowing();
  }

  Future<void> _closeWindow() async {
    _stopFollowing();
    if (!_open) return;
    _open = false;
    _ready = false;
    await OverlayChannel.call<void>('close');
  }

  Future<Object?> _onNative(MethodCall call) async {
    switch (call.method) {
      case 'overlayMessage':
        final m = call.arguments;
        if (m is Map) await _onOverlay(m);
      case 'overlayClosed':
        // Closed from outside (the window manager): that is turning it off.
        _open = false;
        _ready = false;
        _stopFollowing();
        if (state.enabled) _save(state.copyWith(enabled: false));
    }
    return null;
  }

  Future<void> _onOverlay(Map<Object?, Object?> m) async {
    switch (m['type']) {
      case 'ready':
        _ready = true;
        _sendAll();
      case 'snap':
        final b = OverlayBounds.fromAny(m['bounds']) ?? state.bounds;
        _save(state.copyWith(snapped: true, bounds: () => b));
        await OverlayChannel.call<void>('setClickThrough', true);
        _sendStyle();
      case 'moved':
        final b = OverlayBounds.fromAny(m['bounds']);
        if (b != null) _save(state.copyWith(bounds: () => b));
      case 'close':
        await setEnabled(false);
    }
  }

  // ---- Following the player.

  void _startFollowing() {
    _stopFollowing();
    _subs
      ..add(ref.listen(currentTrackProvider, (_, _) => _onTrack()))
      ..add(ref.listen(playerPositionProvider, (_, _) => _sendClock()))
      ..add(ref.listen(playerProvider.select((s) => s.playing), (_, _) => _sendClock()))
      ..add(ref.listen(remoteNowPlayingProvider.select((r) => r?.playing), (_, _) => _sendClock()));
    _onTrack();
  }

  void _stopFollowing() {
    for (final s in _subs) {
      s.close();
    }
    _subs.clear();
    _lyricsSub?.close();
    _lyricsSub = null;
    _paletteSub?.close();
    _paletteSub = null;
  }

  void _onTrack() {
    _lyricsSub?.close();
    _lyricsSub = null;
    _paletteSub?.close();
    _paletteSub = null;
    final t = ref.read(currentTrackProvider);
    if (t != null) {
      _lyricsSub = ref.listen(lyricsProvider(t.id), (_, _) => _sendTrack());
      // The cover's colour, once known.
      _paletteSub = ref.listen(artworkPaletteProvider(t.coverId), (_, _) => _sendStyle());
    }
    _sendTrack();
    _sendStyle();
    _sendClock();
  }

  void _send(Map<String, Object?> message) {
    if (_open && _ready) unawaited(OverlayChannel.call<void>('send', message));
  }

  void _sendAll() {
    _sendStyle();
    _sendTrack();
    _sendClock();
  }

  void _sendStyle() {
    final t = ref.read(currentTrackProvider);
    final palette = t == null ? null : _paletteSub?.read().value;
    _send({
      'type': 'style',
      'style': state.style.toJson(),
      'editing': !state.snapped,
      'accent': (palette ?? ArtworkPalette.brand).glow(Brightness.dark).toARGB32(),
    });
  }

  void _sendTrack() {
    final t = ref.read(currentTrackProvider);
    final lyrics = t == null ? null : _lyricsSub?.read().value;
    _send({
      'type': 'track',
      'id': t?.id,
      'title': t?.title,
      'artist': t?.artist,
      'synced': lyrics != null && lyrics.synced,
      'lines': lyrics == null ? null : encodeLyricLines(lyrics.lines),
    });
  }

  void _sendClock() {
    final p = ref.read(playerPositionProvider);
    final remote = ref.read(remoteNowPlayingProvider);
    _send({
      'type': 'clock',
      'pos': p.position.inMilliseconds,
      'dur': p.duration.inMilliseconds,
      'playing': remote?.playing ?? ref.read(playerProvider).playing,
    });
  }
}
