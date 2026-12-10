// PLACEHOLDER: owned by features/social. Replace this file with the real screen, keeping the
// class name and constructor (the router builds it).
import 'package:material_ui/material_ui.dart';

import '../../core/widgets/widgets.dart';

class FriendsScreen extends StatelessWidget {
  const FriendsScreen({super.key});

  @override
  Widget build(BuildContext context) => const PlaceholderScreen(
    title: 'Friends',
    owner: 'features/social',
    icon: Icons.people_alt_rounded,
    description: 'See what your friends are listening to.',
  );
}
