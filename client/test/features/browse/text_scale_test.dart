// Large text (1.3x): the home spotlight and the phone mini player grow to fit their text
// instead of overflowing. Narrow desktop windows: the player bar drops buttons before it
// cuts the quality label.
import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/core/player/player_providers.dart';
import 'package:mesic/core/shell/player_bar.dart';
import 'package:mesic/features/now_playing/quality_chip.dart';

import '../../helpers.dart';
import 'browse_app.dart';

void main() {
  for (final size in const [Size(400, 860), Size(360, 740), Size(1440, 900), Size(960, 700)]) {
    testWidgets('home and the mini player at text scale 1.3, $size', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final app = await pumpBrowseApp(tester, size: size);
      expect(find.text('NEW IN YOUR LIBRARY'), findsWidgets);
      unawaited(app.container.read(playerProvider.notifier).playTracks([track(1), track(2)]));
      await pumpFor(tester);
      expect(tester.takeException(), isNull);
    });
  }

  for (final scale in const [1.0, 1.3]) {
    for (final width in const [900.0, 960.0, 1024.0, 1100.0]) {
      testWidgets('the player bar keeps the quality label whole at $width px, text x$scale', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final app = await pumpBrowseApp(tester, size: Size(width, 700));
        unawaited(app.container.read(playerProvider.notifier).playTracks([track(1), track(2)]));
        await pumpFor(tester);
        expect(tester.takeException(), isNull);
        final labels = find.descendant(
          of: find.byType(PlayerBar),
          matching: find.descendant(of: find.byType(LiveQualityChip), matching: find.byType(RichText)),
        );
        expect(labels, findsWidgets);
        for (final e in labels.evaluate()) {
          final p = e.renderObject! as RenderParagraph;
          expect(
            p.size.width,
            greaterThanOrEqualTo(p.getMaxIntrinsicWidth(double.infinity) - 0.5),
            reason: '${p.text}',
          );
        }
      });
    }
  }
}
