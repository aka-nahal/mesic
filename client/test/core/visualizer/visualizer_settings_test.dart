import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mesic/core/storage/prefs.dart';
import 'package:mesic/core/visualizer/visualizer_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('JSON round trip', () {
    const s = VisualizerSettings(
      on: false,
      style: VisualizerStyle.embers,
      accent: false,
      calm: true,
      osFullscreen: false,
    );
    expect(VisualizerSettings.fromJson(s.toJson()), s);
    expect(VisualizerSettings.fromJson(null), const VisualizerSettings());
  });

  test('an unknown style becomes halo', () {
    expect(VisualizerSettings.fromJson({'style': 'lasers'}).style, VisualizerStyle.halo);
  });

  test('the notifier persists to PrefKeys.visualizer', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final c = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
    addTearDown(c.dispose);
    c.read(visualizerSettingsProvider.notifier).setStyle(VisualizerStyle.bars);
    c.read(visualizerSettingsProvider.notifier).setCalm(true);
    expect(prefs.getJson(PrefKeys.visualizer)?['style'], 'bars');
    expect(prefs.getJson(PrefKeys.visualizer)?['calm'], true);
    c.read(visualizerSettingsProvider.notifier).cycle();
    expect(c.read(visualizerSettingsProvider).style, VisualizerStyle.ribbons);
    c.read(visualizerSettingsProvider.notifier).cycle(back: true);
    c.read(visualizerSettingsProvider.notifier).cycle(back: true);
    expect(c.read(visualizerSettingsProvider).style, VisualizerStyle.halo);

    final again = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
    addTearDown(again.dispose);
    expect(again.read(visualizerSettingsProvider).style, VisualizerStyle.halo);
    expect(again.read(visualizerSettingsProvider).calm, isTrue);
  });
}
