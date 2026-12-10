// Per-device output latency for group sync (old client: settings.latencyMs). The engine starts
// this many ms early so the sound comes out at the group's time. Shared so Settings can show
// the same slider as the group screen.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../storage/prefs.dart';

/// Slider range and step (ms).
const syncLatencyMax = 500;
const syncLatencyStep = 5;

final syncLatencyProvider = NotifierProvider<SyncLatencyNotifier, int>(SyncLatencyNotifier.new);

class SyncLatencyNotifier extends Notifier<int> {
  @override
  int build() =>
      (ref.read(sharedPreferencesProvider).getInt(PrefKeys.syncLatencyMs) ?? 0).clamp(0, syncLatencyMax).toInt();

  void set(int ms) {
    final v = ((ms / syncLatencyStep).round() * syncLatencyStep).clamp(0, syncLatencyMax).toInt();
    state = v;
    unawaited(ref.read(sharedPreferencesProvider).setInt(PrefKeys.syncLatencyMs, v));
  }
}
