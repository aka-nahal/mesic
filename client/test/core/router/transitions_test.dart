import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesic/core/router/transitions.dart';
import 'package:mesic/core/theme/tokens.dart';

// Pages are transparent like the app's screens: the shell paints the surface.
Widget _page(String label) => Center(child: Text(label));

GoRouter _router() => GoRouter(
  initialLocation: '/home',
  routes: [
    ShellRoute(
      builder: (context, state, child) => ColoredBox(color: const Color(0xFF101010), child: child),
      routes: [
        for (final p in ['home', 'search', 'album'])
          GoRoute(path: '/$p', pageBuilder: (context, state) => fadeThroughPage(state, _page(p))),
      ],
    ),
  ],
);

/// Effective opacity of the page showing [label] (product of its FadeTransitions); 0 when
/// it is not on stage.
double _opacity(WidgetTester tester, String label) {
  final text = find.text(label);
  if (text.evaluate().isEmpty) return 0;
  var o = 1.0;
  for (final e in find.ancestor(of: text, matching: find.byType(FadeTransition)).evaluate()) {
    o *= (e.widget as FadeTransition).opacity.value;
  }
  return o;
}

/// Steps through a transition frame by frame and returns each page's opacity per frame.
Future<List<(double, double)>> _sample(WidgetTester tester, String from, String to) async {
  final frames = <(double, double)>[];
  const step = Duration(milliseconds: 10);
  for (var t = Duration.zero; t <= Motion.medium + step; t += step) {
    await tester.pump(step);
    frames.add((_opacity(tester, from), _opacity(tester, to)));
  }
  return frames;
}

void main() {
  late GoRouter router;

  Future<void> start(WidgetTester tester) async {
    router = _router();
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
  }

  testWidgets('push: the page underneath fades out before the new one fades in', (tester) async {
    await start(tester);
    unawaited(router.push('/album'));
    await tester.pump();
    final frames = await _sample(tester, 'home', 'album');

    for (final (home, album) in frames) {
      expect(home == 0 || album == 0, isTrue, reason: 'both pages drawn at once: home $home, album $album');
    }
    expect(frames.any((f) => f.$1 > 0 && f.$1 < 1), isTrue, reason: 'home should fade out, not cut');
    expect(frames.any((f) => f.$2 > 0 && f.$2 < 1), isTrue, reason: 'album should fade in, not cut');
    await tester.pumpAndSettle();
    expect(_opacity(tester, 'album'), 1);
  });

  testWidgets('pop: runs the same fade through backwards', (tester) async {
    await start(tester);
    unawaited(router.push('/album'));
    await tester.pumpAndSettle();
    router.pop();
    await tester.pump();
    final frames = await _sample(tester, 'album', 'home');

    for (final (album, home) in frames) {
      expect(album == 0 || home == 0, isTrue, reason: 'both pages drawn at once: album $album, home $home');
    }
    expect(frames.any((f) => f.$2 > 0 && f.$2 < 1), isTrue, reason: 'home should fade back in');
    await tester.pumpAndSettle();
    expect(_opacity(tester, 'home'), 1);
    expect(find.text('album'), findsNothing);
  });

  testWidgets('go (tab switch): the old page fades out before the new one fades in', (tester) async {
    await start(tester);
    router.go('/search');
    await tester.pump();
    final frames = await _sample(tester, 'home', 'search');

    for (final (home, search) in frames) {
      expect(home == 0 || search == 0, isTrue, reason: 'both pages drawn at once: home $home, search $search');
    }
    expect(frames.any((f) => f.$1 > 0 && f.$1 < 1), isTrue, reason: 'home should fade out, not cut');
    expect(frames.any((f) => f.$2 > 0 && f.$2 < 1), isTrue, reason: 'search should fade in, not cut');
    await tester.pumpAndSettle();
    expect(_opacity(tester, 'search'), 1);
    expect(find.text('home'), findsNothing);
  });

  testWidgets('a dialog over a page leaves the page visible', (tester) async {
    await start(tester);
    final context = tester.element(find.text('home'));
    showDialog<void>(
      context: context,
      builder: (_) => const AlertDialog(content: Text('dialog')),
    );
    await tester.pumpAndSettle();

    expect(find.text('dialog'), findsOneWidget);
    expect(_opacity(tester, 'home'), 1);
  });
}
