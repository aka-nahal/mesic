// The music as lights see it: one visualizer engine (the server's analysis, read at the
// playback position) ticked about 33 times a second while something moves, and handed to every
// light that is on (the camera flash, OpenRGB devices, WLED strips) with the song's colours.
// It needs no microphone, keeps going with the screen off, and reads the song a little ahead
// to make up for the lights' own delay and the output latency group sync measured.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/animation.dart' show Curves;
import 'package:flutter/foundation.dart';

import '../models/models.dart';
import '../player/player_controller.dart' show PositionState;
import '../theme/palette.dart';
import '../visualizer/playback_clock.dart';
import '../visualizer/signal.dart';
import '../visualizer/spectrum.dart';

/// One frame for the lights.
class LightFrame {
  LightFrame(this.engine);

  /// Bands, level, glow and beat, as the visualizer has them (calm mode included).
  final VisualizerEngine engine;

  /// The song's colours (cross-faded on a new song).
  VisualColors colors = VisualColors.brand;

  /// Seconds since the last frame.
  double dt = 0;

  /// A beat landed in this frame (never in calm mode).
  bool beat = false;
}

/// A light that follows the music.
abstract class LightSink {
  /// Draw [f]. Called while the music plays and while it fades out after a pause.
  void frame(LightFrame f);

  /// Nothing moves any more (paused and faded out, or no song): give the light back (its own
  /// look, or dark).
  void rest();

  void dispose();
}

class LightSignal {
  LightSignal({
    required this.sinks,
    bool Function()? osCalm,
    this.tickEvery = const Duration(milliseconds: 30),
    double Function()? wallSeconds,
  }) : _osCalm = osCalm ?? (() => false),
       _clock = PlaybackClock(wallSeconds: wallSeconds);

  /// How much earlier than the sound the lights are told (they take a moment to change).
  static const lead = 0.05;

  /// How long the colours take to follow a new song (seconds).
  static const colourFade = 1.0;

  final List<LightSink> sinks;
  final bool Function() _osCalm;
  final Duration tickEvery;

  final _engine = VisualizerEngine();
  late final _frame = LightFrame(_engine);
  final PlaybackClock _clock;
  final _watch = Stopwatch();
  Timer? _timer;
  bool _playing = false;
  bool _calm = false;
  bool _resting = true;
  bool _disposed = false;

  VisualColors _from = VisualColors.brand;
  VisualColors _to = VisualColors.brand;
  double _colourT = 1;

  /// Output latency (seconds): the sound is heard this long after the player's position.
  double latency = 0;
  double speed = 1;

  set calm(bool on) {
    _calm = on;
    _sync();
  }

  void setPlaying(bool playing, PositionState p) {
    _playing = playing;
    _clock.update(p.position, playing: playing, speed: speed, duration: p.duration);
    _sync();
  }

  void position(PositionState p) => _clock.update(p.position, playing: _playing, speed: speed, duration: p.duration);

  void setTrack(Id? id) {
    _clock.reset();
    _engine.setTrack(id);
    _sync();
  }

  void setData(Id id, SpectrumData? data) => _engine.setData(id, data);

  /// The song's colours ([immediate]: no fade, e.g. the first song).
  void setColors(VisualColors c, {bool immediate = false}) {
    if (c == _to) return;
    if (immediate) {
      _from = _to = _frame.colors = c;
      _colourT = 1;
    } else {
      _from = _frame.colors;
      _to = c;
      _colourT = 0;
    }
  }

  /// Ticking while the music plays or the lights still fade out after it.
  void _sync() {
    if (_disposed) return;
    _engine.calm = _calm || _osCalm();
    final moving = _playing || !_engine.idle;
    if (moving) {
      if (_timer != null) return;
      _watch
        ..reset()
        ..start();
      _timer = Timer.periodic(tickEvery, (_) => tick());
    } else {
      _stop();
    }
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    if (_resting) return;
    _resting = true;
    for (final s in sinks) {
      s.rest();
    }
  }

  /// One frame: where the listener is in the song, what the engine makes of it, every light.
  @visibleForTesting
  void tick([double? dtOverride]) {
    if (_disposed) return;
    final dt = dtOverride ?? _watch.elapsedMicroseconds / 1e6;
    _watch
      ..reset()
      ..start();
    final heard = _clock.now() - latency + lead;
    _engine.tick(dt, position: math.max(0, heard), playing: _playing && _engine.trackId != null);
    if (_colourT < 1) {
      _colourT = math.min(1.0, _colourT + dt / colourFade);
      _frame.colors = VisualColors.lerp(_from, _to, Curves.easeInOut.transform(_colourT));
    }
    _frame
      ..dt = dt
      ..beat = _engine.beat >= 1;
    if (!_playing && _engine.idle) {
      _stop();
      return;
    }
    _resting = false;
    for (final s in sinks) {
      s.frame(_frame);
    }
  }

  void dispose() {
    _stop();
    _disposed = true;
    for (final s in sinks) {
      s.dispose();
    }
    _engine.dispose();
  }
}
