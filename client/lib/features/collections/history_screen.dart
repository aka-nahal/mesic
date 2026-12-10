// PLACEHOLDER: owned by features/collections. Replace this file with the real screen, keeping the
// class name and constructor (the router builds it).
import 'package:material_ui/material_ui.dart';

import '../../core/widgets/widgets.dart';

class HistoryScreen extends StatelessWidget {
  const HistoryScreen({super.key});

  @override
  Widget build(BuildContext context) => const PlaceholderScreen(
    title: 'History',
    owner: 'features/collections',
    icon: Icons.history_rounded,
    description: 'Everything you listened to, newest first.',
  );
}
