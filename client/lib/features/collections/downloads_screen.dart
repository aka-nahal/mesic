// PLACEHOLDER: owned by features/collections. Replace this file with the real screen, keeping the
// class name and constructor (the router builds it).
import 'package:material_ui/material_ui.dart';

import '../../core/widgets/widgets.dart';

class DownloadsScreen extends StatelessWidget {
  const DownloadsScreen({super.key});

  @override
  Widget build(BuildContext context) => const PlaceholderScreen(
    title: 'Downloads',
    owner: 'features/collections',
    icon: Icons.download_rounded,
    description: 'Offline music, encrypted on this device.',
  );
}
