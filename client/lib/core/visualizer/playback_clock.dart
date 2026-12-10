// Turns the player's ~5 position updates per second into a smooth position for every frame.
// Small disagreements are slewed away; jumps (seek, group resync, a new track) snap.
class PlaybackClock {
  PlaybackClock({double Function()? wallSeconds}) : _wall = wallSeconds ?? _stopwatchSeconds();

  static double Function() _stopwatchSeconds() {
    final sw = Stopwatch()..start();
    return () => sw.elapsedMicroseconds / 1e6;
  }

  /// Differences above this snap instead of slewing (seconds).
  static const snapAbove = 0.3;

  /// Share of a small error corrected per update.
  static const slew = 0.2;

  final double Function() _wall;
  double _anchorPos = 0;
  double _anchorWall = 0;
  bool _playing = false;
  double _speed = 1;
  double _duration = double.infinity;
  bool _started = false;

  bool get playing => _playing;

  /// A position report from the player.
  void update(Duration position, {required bool playing, double speed = 1, Duration? duration}) {
    final wall = _wall();
    final pos = position.inMicroseconds / 1e6;
    _duration = duration == null || duration <= Duration.zero ? double.infinity : duration.inMicroseconds / 1e6;
    final changed = playing != _playing || speed != _speed;
    if (!_started || changed || !playing) {
      // Fresh anchor: starting, pausing, resuming or a new speed.
      _anchorPos = pos;
      _anchorWall = wall;
    } else {
      final predicted = _at(wall);
      final err = pos - predicted;
      _anchorPos = err.abs() > snapAbove ? pos : predicted + err * slew;
      _anchorWall = wall;
    }
    _started = true;
    _playing = playing;
    _speed = speed <= 0 ? 1 : speed;
  }

  /// A new track: holds at its start until the player's first report for it (the old song's
  /// position must not run on into the new one), then snaps to that report.
  void reset() {
    _started = false;
    _anchorPos = 0;
    _anchorWall = _wall();
    _playing = false;
  }

  double _at(double wall) {
    final p = _playing ? _anchorPos + (wall - _anchorWall) * _speed : _anchorPos;
    if (p < 0) return 0;
    return p > _duration ? _duration : p;
  }

  /// The position now, in seconds.
  double now() => _at(_wall());
}
