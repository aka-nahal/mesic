// Where the visualizer's data comes from: the server's spectrum timeline for a track (through
// the group session while in one, so guests get it too), and Android's battery saver.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/social/group/group_controller.dart' show groupProvider;
import '../auth/session.dart';
import '../models/models.dart';
import '../platform/window_mode.dart';
import 'spectrum.dart';
import 'spectrum_store.dart';

/// The spectrum timeline of a track; null when there is none (not analysed, offline without a
/// stored copy, network trouble). Never throws to the UI.
final spectrumProvider = FutureProvider.autoDispose.family<SpectrumData?, Id>((ref, id) async {
  final code = ref.watch(groupProvider.select((g) => g.code));
  final store = ref.watch(spectrumStoreProvider);
  final api = ref.watch(sessionProvider.select((s) => s.api));
  // Songs on this device have no server analysis: the ambient look.
  if (isLocalId(id)) return null;
  final hit = store.peek(id);
  if (hit != null) return hit;
  return store.load(id, () {
    if (api == null) throw StateError('signed out');
    return code != null ? api.groupSpectrum(code, id) : api.spectrum(id);
  });
});

/// Android battery saver (always false elsewhere). Checked when first read and every minute
/// while something listens.
final powerSaveProvider = NotifierProvider.autoDispose<PowerSaveNotifier, bool>(PowerSaveNotifier.new);

class PowerSaveNotifier extends Notifier<bool> {
  @override
  bool build() {
    if (kIsWeb || !Platform.isAndroid) return false;
    Future<void> check() async {
      final on = await WindowMode.isPowerSave();
      if (ref.mounted) state = on;
    }

    unawaited(check());
    final t = Timer.periodic(const Duration(seconds: 60), (_) => unawaited(check()));
    ref.onDispose(t.cancel);
    return false;
  }
}
