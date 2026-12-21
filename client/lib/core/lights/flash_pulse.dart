// What the flash does with the visualizer's beats: a short pulse per beat that fades out, as a
// brightness the torch can show. Pure, so it is tested without a phone.
//
// Photosensitivity: the flash is a bright light that fills a room, so it is stricter than the
// on-screen beat (3.5 a second, small areas): at most three pulses in any second (WCAG 2.3.1),
// each one brief. Calm mode has no beats, so the flash stays dark.
import 'dart:math' as math;

class FlashPulse {
  /// Shortest time between pulses (seconds): never more than three a second.
  static const minGap = 0.34;

  /// How fast a pulse fades (τ, seconds) on flashes that dim.
  static const fade = 0.11;

  /// How long a pulse stays on (seconds) on flashes that only switch on and off.
  static const onFor = 0.08;

  /// Below this the flash is off.
  static const floor = 0.04;

  /// 0..1: how bright the flash is now.
  double level = 0;

  double _since = 10;

  /// Advances by [dt] seconds. [beat]: a beat landed in this step; [strength] 0..1 is how hard
  /// (the song's loudness there).
  void tick(double dt, {required bool beat, double strength = 1}) {
    if (!dt.isFinite || dt < 0) dt = 0;
    _since += dt;
    if (beat && _since >= minGap) {
      level = strength.clamp(0.25, 1.0);
      _since = 0;
    } else {
      level *= math.exp(-dt / fade);
      if (level < floor) level = 0;
    }
  }

  /// The torch level for a flash with [levels] brightness steps (1: on/off only), 0 = off.
  int output(int levels) {
    if (levels <= 0 || level <= 0) return 0;
    if (levels == 1) return _since < onFor ? 1 : 0;
    return (level * levels).ceil().clamp(1, levels);
  }

  /// Dark at once (pause, seek, a new song).
  void reset() {
    level = 0;
    _since = 10;
  }
}
