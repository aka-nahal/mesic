// Star rating for the current song (GET/PUT tracks/{id}/rating). Optimistic; tap the lit
// star again to clear.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/auth/session.dart';
import '../../core/models/models.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/widgets.dart';

final trackRatingProvider = NotifierProvider.autoDispose.family<TrackRating, int, Id>(TrackRating.new);

class TrackRating extends Notifier<int> {
  TrackRating(this.id);
  final Id id;

  @override
  int build() {
    if (isLocalId(id)) return 0; // ratings live on the server
    ref.read(apiProvider).rating(id).then((r) {
      if (ref.mounted) state = r;
    }, onError: (_) {});
    return 0;
  }

  /// Sets 1-5 stars (the same value again clears). Reverts on failure.
  Future<void> rate(int stars) async {
    final before = state;
    final next = stars == state ? 0 : stars.clamp(0, 5);
    state = next;
    try {
      await ref.read(apiProvider).setRating(id, next);
    } catch (_) {
      if (ref.mounted) state = before;
      rethrow;
    }
  }
}

class StarRating extends ConsumerWidget {
  const StarRating({super.key, required this.track, this.size = 22});
  final Track track;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (isLocalId(track.id)) return const SizedBox.shrink();
    final c = context.colors;
    final r = ref.watch(trackRatingProvider(track.id));
    return Semantics(
      label: r == 0 ? 'Not rated' : '$r stars',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 1; i <= 5; i++)
            Tooltip(
              message: i == r ? 'Clear rating' : '$i star${i == 1 ? '' : 's'}',
              child: Pressable(
                onTap: () async {
                  try {
                    await ref.read(trackRatingProvider(track.id).notifier).rate(i);
                  } catch (_) {
                    if (context.mounted) showToast(context, "Couldn't save the rating", error: true);
                  }
                },
                scale: 0.85,
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: AnimatedSwitcher(
                    duration: Motion.fast,
                    transitionBuilder: (child, a) => ScaleTransition(scale: a, child: child),
                    child: Icon(
                      i <= r ? Icons.star_rounded : Icons.star_outline_rounded,
                      key: ValueKey(i <= r),
                      size: size,
                      color: i <= r ? c.accentStrong : c.textPrimary.withValues(alpha: 0.45),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

Future<void> showRatingSheet(BuildContext context, Track track) => showMesicSheet<void>(
  context,
  title: 'Rate “${track.title}”',
  builder: (_) => Padding(
    padding: const EdgeInsets.fromLTRB(Space.xxl, Space.sm, Space.xxl, Space.xxl),
    child: Center(child: StarRating(track: track, size: 40)),
  ),
);
