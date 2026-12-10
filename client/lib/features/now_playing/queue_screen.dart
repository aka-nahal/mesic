// PLACEHOLDER: owned by features/now_playing. Replace this file with the real screen, keeping the
// class name and constructor (the router builds it).
import 'package:material_ui/material_ui.dart';

import '../../core/widgets/widgets.dart';

class QueueScreen extends StatelessWidget {
  const QueueScreen({super.key});

  @override
  Widget build(BuildContext context) => const PlaceholderScreen(
    title: 'Queue',
    owner: 'features/now_playing',
    icon: Icons.queue_music_rounded,
    description: 'Now playing, next up, reorder and remove.',
  );
}
