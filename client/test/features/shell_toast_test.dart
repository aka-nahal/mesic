// Toasts raised by the shell's SocialHost (group and Connect notices) sit above the desktop
// player bar, never over its transport buttons.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/core/shell/player_bar.dart';
import 'package:mesic/core/widgets/widgets.dart';
import 'package:mesic/features/social/social_host.dart';

import 'app_smoke_test.dart' show pumpApp, pumpFor;

void main() {
  for (final width in [1280.0, 900.0]) {
    testWidgets('desktop ${width.toInt()} px: a SocialHost toast sits above the player bar', (tester) async {
      await pumpApp(tester, size: Size(width, 900));
      await pumpFor(tester);
      final bar = tester.getRect(find.byType(PlayerBar));
      showToast(tester.element(find.byType(SocialHost)), 'The host ended the session', icon: Icons.groups_rounded);
      await pumpFor(tester, const Duration(milliseconds: 600));
      final toast = tester.getRect(find.text('The host ended the session'));
      expect(toast.bottom, lessThanOrEqualTo(bar.top), reason: 'toast $toast overlaps the player bar $bar');
      // Transport buttons stay clickable: nothing of the toast is over them.
      final play = tester.getRect(find.descendant(of: find.byType(PlayerBar), matching: find.byType(PlayButton)));
      expect(toast.overlaps(play), isFalse);
      await pumpFor(tester, const Duration(seconds: 4));
    });
  }
}
