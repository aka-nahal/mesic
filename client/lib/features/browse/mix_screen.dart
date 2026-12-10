// PLACEHOLDER: owned by features/browse. Replace this file with the real screen, keeping the
// class name and constructor (the router builds it).
import 'package:material_ui/material_ui.dart';

import '../../core/widgets/widgets.dart';

class MixScreen extends StatelessWidget {
  const MixScreen({super.key, required this.id});

  final String id;

  @override
  Widget build(BuildContext context) => PlaceholderScreen(
    title: 'Mix',
    owner: 'features/browse',
    icon: Icons.auto_awesome_rounded,
    description: 'Daily mixes and Discover Weekly.',
    detail: 'Mix $id',
  );
}
