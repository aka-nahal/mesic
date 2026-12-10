// "Tap on the beat": measures how late sound comes out of this device so Listen together
// stays in sync. Plays a click track through the same audio stack as music (just_audio:
// ExoPlayer, AVPlayer, or libmpv on Linux/Windows) and compares each tap with the player's
// reported position of the nearest click; the gap is the output latency the engine can't see
// (Bluetooth, DAC and OS mixer buffers). Full screen, no app chrome.
import 'dart:async';
import 'dart:io';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/player/player_providers.dart';
import '../../core/realtime/sync_settings.dart';
import '../../core/router/routes.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/palette.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';
import 'calibration.dart';

enum _Phase { idle, starting, running, done }

class CalibrateScreen extends ConsumerStatefulWidget {
  const CalibrateScreen({super.key});

  @override
  ConsumerState<CalibrateScreen> createState() => _CalibrateScreenState();
}

class _CalibrateScreenState extends ConsumerState<CalibrateScreen> with SingleTickerProviderStateMixin {
  AudioPlayer? _player;
  late final Ticker _ticker = createTicker(_onTick);
  StreamSubscription<PlayerState>? _stateSub;
  final _taps = <int>[];
  _Phase _phase = _Phase.idle;
  int _beat = -1;
  int _lastMs = -1;
  Duration _lastMove = Duration.zero;
  int? _result;
  String? _error;
  bool _pressed = false;

  @override
  void dispose() {
    _ticker.dispose();
    unawaited(_stop());
    super.dispose();
  }

  Future<void> _stop() async {
    await _stateSub?.cancel();
    _stateSub = null;
    final p = _player;
    _player = null;
    await p?.dispose();
  }

  Future<void> _start() async {
    await _stop();
    unawaited(ref.read(playerProvider.notifier).pause());
    setState(() {
      _phase = _Phase.starting;
      _taps.clear();
      _result = null;
      _error = null;
      _beat = -1;
      _lastMs = -1;
      _lastMove = Duration.zero;
    });
    try {
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/mesic-calibration.wav');
      if (!file.existsSync()) await file.writeAsBytes(clickTrackWav(), flush: true);
      final player = AudioPlayer();
      _player = player;
      await player.setFilePath(file.path);
      _stateSub = player.playerStateStream.listen((s) {
        if (s.processingState == ProcessingState.completed) _finish();
      });
      unawaited(player.play());
      if (!mounted) return;
      setState(() => _phase = _Phase.running);
      if (!_ticker.isActive) unawaited(_ticker.start());
    } catch (e) {
      debugPrint('Calibration: $e');
      await _fail();
    }
  }

  Future<void> _fail() async {
    _ticker.stop();
    await _stop();
    if (mounted) {
      setState(() {
        _phase = _Phase.idle;
        _error = "Couldn't play the clicks on this device. Check your speakers or headphones and try again.";
      });
    }
  }

  void _onTick(Duration elapsed) {
    final p = _player;
    if (p == null || _phase != _Phase.running) return;
    final ms = p.position.inMilliseconds;
    // No audio output (or a stuck decoder): the position never moves, so don't wait forever.
    if (ms != _lastMs) {
      _lastMs = ms;
      _lastMove = elapsed;
    } else if (elapsed - _lastMove > const Duration(seconds: 4)) {
      unawaited(_fail());
      return;
    }
    final beat = ms < leadInMs - beatMs ~/ 4 ? -1 : ((ms - leadInMs + beatMs ~/ 4) ~/ beatMs);
    if (beat != _beat) setState(() => _beat = beat.clamp(-1, countIn + tapBeats));
  }

  void _tap() {
    final p = _player;
    if (_phase != _Phase.running || p == null || _beat < countIn - 1) return;
    HapticFeedback.lightImpact();
    setState(() => _taps.add(p.position.inMilliseconds));
  }

  void _finish() {
    if (_phase != _Phase.running) return;
    _ticker.stop();
    setState(() {
      _result = tapOffset(tapBeatTimes, _taps);
      _phase = _Phase.done;
    });
    unawaited(_stop());
  }

  void _save() {
    final r = _result;
    if (r == null) return;
    ref.read(syncLatencyProvider.notifier).set(r);
    final saved = ref.read(syncLatencyProvider);
    showToast(context, 'Latency offset set to $saved ms');
    _close();
  }

  void _close() => context.canPop() ? context.pop() : context.go('${AppRoutes.settings}?s=playback');

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final current = ref.watch(syncLatencyProvider);
    final running = _phase == _Phase.running;
    final tapsLeft = (_beat - countIn + 1).clamp(0, tapBeats);
    final label = switch (_phase) {
      _Phase.running when _beat < countIn => _beat < 0 ? 'Listen…' : '${countIn - _beat}',
      _Phase.running => 'Tap',
      _Phase.starting => '…',
      _ => 'Tap',
    };
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.space): _tap,
        const SingleActivator(LogicalKeyboardKey.escape): _close,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: c.background,
          body: PaletteBackdrop(
            palette: ArtworkPalette.brand,
            intensity: 0.35,
            child: SafeArea(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(Space.xl, Space.md, Space.xl, Space.xxl),
                    children: [
                      Row(
                        children: [
                          CircleIconButton(icon: Icons.arrow_back_rounded, tooltip: 'Back', onPressed: _close),
                          const SizedBox(width: Space.sm),
                          Text('Calibrate', style: t.title),
                        ],
                      ),
                      const SizedBox(height: Space.xxl),
                      Text('LISTEN TOGETHER', style: t.overline.copyWith(color: c.accentStrong)),
                      const SizedBox(height: Space.sm),
                      Text('Tap on the beat', style: t.headlineLarge),
                      const SizedBox(height: Space.md),
                      Text(
                        "Use the speakers or headphones you'll listen with. After four count-in clicks, tap the "
                        'circle (or press Space) on every click. Mesic works out how late sound reaches you.',
                        style: t.body.copyWith(color: c.textSecondary, height: 1.45),
                      ),
                      const SizedBox(height: Space.x4),
                      Center(
                        child: GestureDetector(
                          onTapDown: (_) {
                            setState(() => _pressed = true);
                            _tap();
                          },
                          onTapUp: (_) => setState(() => _pressed = false),
                          onTapCancel: () => setState(() => _pressed = false),
                          child: AnimatedScale(
                            scale: _pressed ? 0.94 : 1,
                            duration: Motion.instant,
                            child: _Pad(label: label, active: running, pulse: running ? _beat : -1),
                          ),
                        ),
                      ),
                      const SizedBox(height: Space.xxl),
                      _BeatDots(done: running || _phase == _Phase.done ? tapsLeft : 0),
                      const SizedBox(height: Space.md),
                      Text(running ? '${_taps.length} taps' : ' ', textAlign: TextAlign.center, style: t.caption),
                      const SizedBox(height: Space.xl),
                      AnimatedSize(duration: Motion.medium, curve: Motion.emphasized, child: _resultView(context)),
                      if (_error != null) ...[
                        Text(
                          _error!,
                          textAlign: TextAlign.center,
                          style: t.bodySmall.copyWith(color: c.danger),
                        ),
                        const SizedBox(height: Space.md),
                      ],
                      if (!running)
                        MesicButton.tonal(
                          label: _phase == _Phase.idle ? 'Start' : 'Try again',
                          icon: _phase == _Phase.idle ? Icons.play_arrow_rounded : Icons.refresh_rounded,
                          size: ButtonSize.large,
                          expand: true,
                          onPressed: _phase == _Phase.starting ? null : _start,
                        ),
                      const SizedBox(height: Space.lg),
                      Text(
                        'Current offset: $current ms',
                        textAlign: TextAlign.center,
                        style: t.caption.copyWith(color: c.textTertiary),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _resultView(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    if (_phase != _Phase.done) return const SizedBox(width: double.infinity);
    final r = _result;
    if (r == null) {
      return Padding(
        padding: const EdgeInsets.only(bottom: Space.lg),
        child: Text(
          'Not enough taps landed near the clicks. Try again.',
          textAlign: TextAlign.center,
          style: t.body.copyWith(color: c.warning),
        ),
      );
    }
    final saved = r.clamp(0, syncLatencyMax);
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ShaderMask(
            shaderCallback: (b) => Brand.signature.createShader(b),
            child: Text(
              '$r ms',
              textAlign: TextAlign.center,
              style: t.display.copyWith(color: Colors.white),
            ),
          ),
          const SizedBox(height: Space.xs),
          Text(
            '${r >= 0 ? 'Sound reaches you late on this device' : 'You tapped ahead of the clicks'} '
            '(median of ${_taps.length} taps)',
            textAlign: TextAlign.center,
            style: t.bodySmall.copyWith(color: c.textSecondary),
          ),
          const SizedBox(height: Space.xl),
          MesicButton.primary(label: 'Use $saved ms', size: ButtonSize.large, expand: true, onPressed: _save),
        ],
      ),
    );
  }
}

/// The big round tap target; flashes on every click.
class _Pad extends StatelessWidget {
  const _Pad({required this.label, required this.active, required this.pulse});
  final String label;
  final bool active;
  final int pulse;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return TweenAnimationBuilder<double>(
      key: ValueKey(pulse),
      tween: Tween(begin: active && pulse >= 0 ? 1 : 0, end: 0),
      duration: const Duration(milliseconds: 380),
      curve: Curves.easeOut,
      builder: (context, flash, _) => Container(
        width: 240,
        height: 240,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: active ? Brand.signature : null,
          color: active ? null : c.surfaceHigh,
          boxShadow: active
              ? [
                  BoxShadow(
                    color: c.accent.withValues(alpha: 0.35 + flash * 0.4),
                    blurRadius: 40 + flash * 40,
                    spreadRadius: flash * 12,
                  ),
                ]
              : null,
        ),
        alignment: Alignment.center,
        child: Text(label, style: context.text.headlineLarge.copyWith(color: active ? Colors.white : c.textSecondary)),
      ),
    );
  }
}

class _BeatDots extends StatelessWidget {
  const _BeatDots({required this.done});
  final int done;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < tapBeats; i++)
          AnimatedContainer(
            duration: Motion.fast,
            margin: const EdgeInsets.symmetric(horizontal: 3),
            width: i < done ? 10 : 8,
            height: i < done ? 10 : 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: i < done ? c.accent : c.textPrimary.withValues(alpha: 0.14),
            ),
          ),
      ],
    );
  }
}
