// The visualizer as a widget: one engine and one ticker, fed by the player through listeners
// (never by rebuilding the tree per frame). It only ticks while the visuals are on, visible
// (TickerMode), the app is in the foreground and something moves; otherwise it paints one still
// frame and stops. Battery saver halves the frame rate (the ticker sleeps between frames, so
// the engine draws no frames in between).
//
// MESIC_DEBUG_VISUALIZER=1 prints the average and p95 build/raster times every 5 s.
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import '../player/player_providers.dart';
import '../theme/palette.dart';
import '../theme/tokens.dart';
import 'playback_clock.dart';
import 'signal.dart';
import 'spectrum.dart';
import 'styles/aurora_painter.dart';
import 'styles/styles.dart';
import 'visualizer_providers.dart';
import 'visualizer_settings.dart';

/// Playing as the visuals see it: the local player (not while buffering) or a Connect device.
final visualPlayingProvider = Provider.autoDispose<bool>((ref) {
  final remote = ref.watch(remoteNowPlayingProvider);
  if (remote != null) return remote.playing && remote.track != null;
  return ref.watch(playerProvider.select((s) => s.playing && !s.buffering && s.hasTrack));
});

class VisualizerView extends ConsumerStatefulWidget {
  const VisualizerView({
    super.key,
    required this.style,
    this.focus,
    this.avoid,
    this.bounds,
    this.text = const [],
    this.intensity = 1,
    this.accent = false,
    this.engine,
  });

  final VisualizerStyle style;

  /// The artwork's rect in this widget's coordinates (Halo rings it).
  final Rect? focus;

  /// Text the Halo ring fades out above (the stage's title under the cover).
  final Rect? avoid;

  /// Where the visuals may reach (the stage: below its top bar, above its dock).
  final Rect? bounds;

  /// Where text sits (title, lyrics, up next): the visuals keep out of it or fade behind it.
  final List<Rect> text;
  final double intensity;

  /// The soft Now Playing halo: rays and glow only.
  final bool accent;

  /// Share an engine with the caller (the stage pulses the artwork with it).
  final VisualizerEngine? engine;

  @override
  ConsumerState<VisualizerView> createState() => _VisualizerViewState();
}

class _VisualizerViewState extends ConsumerState<VisualizerView>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final VisualizerEngine _engine = widget.engine ?? VisualizerEngine();
  final _colors = ValueNotifier<VisualColors>(VisualColors.brand);
  VisualColors _from = VisualColors.brand;
  VisualColors _to = VisualColors.brand;
  double _colorT = 1;
  final _clock = PlaybackClock();
  late final Ticker _ticker = createTicker(_tick);

  /// Frame time of the last frame; null: the next frame starts fresh (dt 0). Frame times, not
  /// the ticker's elapsed time, so the gaps while battery saver lets the ticker sleep count.
  Duration? _lastFrame;

  /// Battery saver: the ticker sleeps until this fires.
  Timer? _throttle;

  bool _playing = false;
  double _speed = 1;
  bool _on = true;
  bool _visible = true;
  bool _still = false;
  bool _settingsCalm = false;
  bool _osCalm = false;
  bool _powerSave = false;
  AppLifecycleState? _life;

  Track? _track;
  double _lastPos = 0;
  Duration _duration = Duration.zero;
  ProviderSubscription<AsyncValue<SpectrumData?>>? _spectrumSub;
  ProviderSubscription<AsyncValue<SpectrumData?>>? _nextSub;
  ProviderSubscription<AsyncValue<ArtworkPalette>>? _paletteSub;

  VisualizerPainter? _painter;
  Object? _painterKey;

  @override
  void initState() {
    super.initState();
    _DebugTimings.ensure();
    WidgetsBinding.instance.addObserver(this);
    _life = WidgetsBinding.instance.lifecycleState;
    ref.listenManual(visualizerSettingsProvider, (_, s) {
      _on = s.on || widget.accent;
      _settingsCalm = s.calm;
      _engine.calm = _settingsCalm || _osCalm;
      _sync();
    }, fireImmediately: true);
    ref.listenManual(powerSaveProvider, (_, on) {
      _powerSave = on;
      if (mounted) setState(() {});
    }, fireImmediately: true);
    ref.listenManual(playerProvider.select((s) => s.speed), (_, v) => _speed = v, fireImmediately: true);
    ref.listenManual(visualPlayingProvider, (_, playing) {
      _playing = playing;
      final p = ref.read(playerPositionProvider);
      _clock.update(p.position, playing: playing, speed: _speed, duration: p.duration);
      _sync(snap: true);
    }, fireImmediately: true);
    ref.listenManual(playerPositionProvider, (_, p) {
      _duration = p.duration;
      _clock.update(p.position, playing: _playing, speed: _speed, duration: p.duration);
    }, fireImmediately: true);
    ref.listenManual(currentTrackProvider, (_, t) => _onTrack(t), fireImmediately: true);
    ref.listenManual(playerProvider.select((s) => s.nextUp.firstOrNull?.track.id), (_, id) => _prefetch(id));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.valuesOf(context).enabled;
    _still = _osCalm = MediaQuery.disableAnimationsOf(context);
    _engine.calm = _settingsCalm || _osCalm;
    _sync(snap: true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _life = state;
    _sync();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _spectrumSub?.close();
    _nextSub?.close();
    _paletteSub?.close();
    _throttle?.cancel();
    _ticker.dispose();
    _painter?.dispose();
    _colors.dispose();
    if (widget.engine == null) _engine.dispose();
    super.dispose();
  }

  void _onTrack(Track? t) {
    final old = _track;
    if (t?.id == old?.id) return;
    // Out of a crossfade at the end of a song: blend for the crossfade's length.
    var blend = const Duration(milliseconds: 350);
    if (old != null) {
      final fade = ref.read(audioSettingsProvider).crossfade;
      final end = _duration.inMicroseconds / 1e6;
      if (end > 0 && _lastPos >= end - fade.inMicroseconds / 1e6 - 1 && fade > Duration.zero) blend = fade;
    }
    _track = t;
    _clock.reset();
    _engine.setTrack(t?.id, blend: blend);
    _spectrumSub?.close();
    _spectrumSub = null;
    if (t != null) {
      final id = t.id;
      _spectrumSub = ref.listenManual(spectrumProvider(id), (_, v) {
        if (v is AsyncData<SpectrumData?>) {
          _engine.setData(id, v.value);
          if (v.value != null) _prefetch(ref.read(playerProvider).nextUp.firstOrNull?.track.id);
          _sync(snap: true);
        }
      }, fireImmediately: true);
    }
    _paletteSub?.close();
    final cover = t?.coverId;
    final cached = cover == null ? ArtworkPalette.brand : PaletteExtractor.cached(cover);
    if (cached != null) _setColors(cached.visualColors(), immediate: old == null);
    _paletteSub = ref.listenManual(artworkPaletteProvider(cover), (_, v) {
      if (v.hasValue) _setColors(v.value!.visualColors(), immediate: old == null && _colorT >= 1);
    }, fireImmediately: true);
    _sync(snap: true);
  }

  /// Warms the next song's timeline once this one is in.
  void _prefetch(Id? next) {
    _nextSub?.close();
    _nextSub = null;
    if (next == null || _engine.trackId == null || !_engine.live) return;
    _nextSub = ref.listenManual(spectrumProvider(next), (_, _) {});
  }

  void _setColors(VisualColors c, {bool immediate = false}) {
    if (c == _to) return;
    if (immediate || _still) {
      _from = _to = c;
      _colorT = 1;
      _colors.value = c;
    } else {
      _from = _colors.value;
      _to = c;
      _colorT = 0;
    }
    _sync();
  }

  bool get _foreground => _life == null || _life == AppLifecycleState.resumed || _life == AppLifecycleState.inactive;

  /// Something still moves: the music, the engine's decay after a pause, a colour change, or
  /// the painter's own motion (peak caps still falling).
  bool get _moving => _playing || !_engine.idle || _colorT < 1 || !(_painter?.settled ?? true);

  bool get _shouldTick => _on && _visible && _foreground && !_still && _moving;

  void _sync({bool snap = false}) {
    if (!mounted) return;
    if (_shouldTick) {
      if (!_ticker.isActive && !(_throttle?.isActive ?? false)) {
        _lastFrame = null;
        _ticker.start();
      }
    } else {
      _throttle?.cancel();
      if (_ticker.isActive) _ticker.stop();
      // One still frame of where the song is.
      if (snap && _still) _engine.snapTo(_clock.now(), playing: _playing);
    }
  }

  void _tick(Duration _) {
    final now = SchedulerBinding.instance.currentFrameTimeStamp;
    final last = _lastFrame;
    final dt = last == null ? 0.0 : (now - last).inMicroseconds / 1e6;
    _lastFrame = now;
    if (_colorT < 1) {
      _colorT = math.min(1.0, _colorT + dt / (Motion.colour.inMicroseconds / 1e6));
      _colors.value = VisualColors.lerp(_from, _to, Curves.easeInOut.transform(_colorT));
    }
    _lastPos = _clock.now();
    _engine.tick(dt, position: _lastPos, playing: _playing && _track != null);
    if (!_shouldTick) {
      _ticker.stop();
    } else if (_powerSave) {
      // 30 fps: no frame is even scheduled until the next one is due.
      _ticker.stop();
      _throttle = Timer(const Duration(milliseconds: 33), () {
        if (mounted && _shouldTick && !_ticker.isActive) _ticker.start();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final aurora = widget.style == VisualizerStyle.aurora && !widget.accent
        ? ref.watch(auroraProgramProvider).value
        : null;
    // Only a new look makes a new painter; a new layout moves the current one.
    final key = (widget.style, widget.accent, _powerSave, aurora);
    if (_painter == null || _painterKey != key) {
      _painterKey = key;
      _painter?.dispose();
      _painter = createVisualizerPainter(
        widget.style,
        engine: _engine,
        colors: _colors,
        focus: widget.focus,
        avoid: widget.avoid,
        bounds: widget.bounds,
        text: widget.text,
        intensity: widget.intensity,
        accent: widget.accent,
        powerSave: _powerSave,
        aurora: aurora,
      );
    } else {
      _painter!.layout(
        focus: widget.focus,
        avoid: widget.accent ? null : widget.avoid,
        bounds: widget.bounds,
        text: widget.accent ? const [] : widget.text,
        intensity: widget.intensity,
      );
    }
    return RepaintBoundary(
      child: CustomPaint(painter: _painter, size: Size.infinite),
    );
  }
}

/// MESIC_DEBUG_VISUALIZER=1: frame timings while the visualizer runs.
abstract final class _DebugTimings {
  static bool _on = false;
  static final _build = <double>[];
  static final _raster = <double>[];
  static DateTime _since = DateTime.now();

  static void ensure() {
    if (_on || kIsWeb || kReleaseMode) return;
    if (Platform.environment['MESIC_DEBUG_VISUALIZER'] != '1') return;
    _on = true;
    SchedulerBinding.instance.addTimingsCallback((timings) {
      for (final t in timings) {
        _build.add(t.buildDuration.inMicroseconds / 1000);
        _raster.add(t.rasterDuration.inMicroseconds / 1000);
      }
      if (DateTime.now().difference(_since) < const Duration(seconds: 5) || _build.isEmpty) return;
      String stat(List<double> v) {
        v.sort();
        final avg = v.reduce((a, b) => a + b) / v.length;
        final p95 = v[math.min(v.length - 1, (v.length * 0.95).floor())];
        return 'avg ${avg.toStringAsFixed(2)} ms, p95 ${p95.toStringAsFixed(2)} ms';
      }

      debugPrint('visualizer: ${_build.length} frames · build ${stat(_build)} · raster ${stat(_raster)}');
      _build.clear();
      _raster.clear();
      _since = DateTime.now();
    });
  }
}
