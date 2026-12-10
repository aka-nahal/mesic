// PLACEHOLDER: owned by features/social. Replace this file with the real screen, keeping the
// class name and constructor (the router builds it).
import 'package:material_ui/material_ui.dart';

import '../../core/widgets/widgets.dart';

class WrappedScreen extends StatelessWidget {
  const WrappedScreen({super.key});

  @override
  Widget build(BuildContext context) => const PlaceholderScreen(
    title: 'Wrapped',
    owner: 'features/social',
    icon: Icons.auto_graph_rounded,
    description: 'Your year (and month) in music.',
  );
}
