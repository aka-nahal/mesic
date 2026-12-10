// Small pieces shared by the now-playing view, the queue and the lyrics screen: where the
// music is playing from, the queue's sections, sharing, and the sleep timer label.
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/auth/session.dart';
import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/widgets/widgets.dart';

/// "PLAYING FROM ALBUM" + "Golden Rivers": guessed from the queue (the controller doesn't
/// know what was tapped). Album when every non-queued song shares one album, artist likewise.
({String overline, String name}) queueSource(List<QueueEntry> queue) {
  final ctx = [
    for (final e in queue)
      if (e.origin == QueueOrigin.context) e.track,
  ];
  if (ctx.isEmpty) return (overline: 'PLAYING FROM', name: 'Your queue');
  final album = ctx.first.albumId;
  if (ctx.every((t) => t.albumId == album)) return (overline: 'PLAYING FROM ALBUM', name: ctx.first.album);
  final artist = ctx.first.artistId;
  if (ctx.every((t) => t.artistId == artist)) return (overline: 'PLAYING FROM ARTIST', name: ctx.first.artist);
  return (overline: 'PLAYING FROM', name: 'Your queue');
}

/// The queue split the way it plays: the current slot, the songs the user queued right after
/// it ("Next up"), and everything after ("Later"). Indices are queue indices.
@immutable
class QueueSections {
  const QueueSections({required this.current, required this.nextUpStart, required this.laterStart, required this.end});

  /// -1 when nothing is playing.
  final int current;
  final int nextUpStart;
  final int laterStart;
  final int end;

  int get nextUpCount => laterStart - nextUpStart;
  int get laterCount => end - laterStart;
  bool get hasUpcoming => end > nextUpStart;

  factory QueueSections.of(List<QueueEntry> queue, int index) {
    if (index < 0 || index >= queue.length) {
      return const QueueSections(current: -1, nextUpStart: 0, laterStart: 0, end: 0);
    }
    var i = index + 1;
    while (i < queue.length && queue[i].isQueued) {
      i++;
    }
    return QueueSections(current: index, nextUpStart: index + 1, laterStart: i, end: queue.length);
  }
}

/// Creates a public link for [t] and copies it.
Future<void> shareTrack(BuildContext context, WidgetRef ref, Track t) async {
  try {
    final s = await ref.read(apiProvider).createShare(ShareKind.track, t.id);
    await Clipboard.setData(ClipboardData(text: s.url));
    if (context.mounted) showToast(context, 'Link to "${t.title}" copied', icon: Icons.link_rounded);
  } catch (e) {
    if (context.mounted) showToast(context, "Couldn't create a share link", error: true);
  }
}

/// "Stops in 23 min", "Stops after this song", or null when the timer is off.
String? sleepLabel(PlayerSnapshot s, DateTime now) {
  if (s.sleepAtEndOfTrack) return 'Stops after this song';
  final at = s.sleepAt;
  if (at == null) return null;
  final left = at.difference(now);
  if (left.inSeconds < 60) return 'Stops in under a minute';
  final m = (left.inSeconds / 60).ceil();
  return m >= 60 ? 'Stops in ${m ~/ 60} hr ${m % 60} min' : 'Stops in $m min';
}
