// The queue page: now playing, the songs you queued, what plays later. Shuffle and repeat in
// the header; save the whole queue as a playlist or clear it from the menu.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/auth/session.dart';
import '../../core/models/models.dart';
import '../../core/player/player_providers.dart';
import '../../core/router/routes.dart';
import '../../core/shell/sidebar.dart' show sidebarPlaylistsProvider;
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/util/format.dart';
import '../../core/widgets/widgets.dart';
import 'queue_list.dart';

class QueueScreen extends ConsumerWidget {
  const QueueScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(playerProvider);
    final p = ref.read(playerProvider.notifier);
    final upcoming = s.nextUp;
    final remaining = upcoming.fold<int>(0, (a, e) => a + e.track.durationMs);
    return MesicPage(
      title: 'Queue',
      actions: [
        CircleIconButton(
          icon: Icons.shuffle_rounded,
          active: s.shuffle,
          tooltip: s.shuffle ? 'Shuffle: on' : 'Shuffle: off',
          onPressed: s.hasTrack ? p.toggleShuffle : null,
        ),
        CircleIconButton(
          icon: s.repeat == QueueRepeat.one ? Icons.repeat_one_rounded : Icons.repeat_rounded,
          active: s.repeat != QueueRepeat.off,
          tooltip: switch (s.repeat) {
            QueueRepeat.off => 'Repeat: off',
            QueueRepeat.all => 'Repeat: all',
            QueueRepeat.one => 'Repeat: this song',
          },
          onPressed: s.hasTrack ? p.cycleRepeat : null,
        ),
        CircleIconButton(
          icon: Icons.more_horiz_rounded,
          tooltip: 'More',
          onPressed: s.hasTrack
              ? () => showContextMenu(
                  context,
                  actions: [
                    MenuAction(
                      label: 'Save queue as playlist',
                      icon: Icons.playlist_add_rounded,
                      onSelected: () => saveQueueAsPlaylist(context, ref),
                    ),
                    MenuAction(
                      label: 'Clear queue',
                      icon: Icons.clear_all_rounded,
                      destructive: true,
                      enabled: upcoming.isNotEmpty,
                      onSelected: () {
                        p.clearUpcoming();
                        showToast(context, 'Queue cleared', icon: Icons.clear_all_rounded);
                      },
                    ),
                  ],
                )
              : null,
        ),
      ],
      slivers: [
        if (s.hasTrack)
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: Space.gutter(context)),
            sliver: SliverToBoxAdapter(
              child: Text(
                upcoming.isEmpty
                    ? 'Just this song'
                    : dotJoin([
                        plural(upcoming.length, 'song'),
                        '${formatLongDuration(Duration(milliseconds: remaining))} to go',
                        if (s.shuffle) 'shuffled',
                        if (s.repeat == QueueRepeat.all) 'repeating',
                        if (s.repeat == QueueRepeat.one) 'repeating this song',
                      ]),
                style: context.text.bodySmall,
              ),
            ),
          ),
        QueueSliver(horizontalPadding: Space.gutter(context) - Space.sm),
      ],
    );
  }
}

/// Asks for a name and saves the current song plus everything after it as a new playlist.
Future<void> saveQueueAsPlaylist(BuildContext context, WidgetRef ref) async {
  final s = ref.read(playerProvider);
  final tracks = [
    for (final e in s.queue.skip(s.index < 0 ? 0 : s.index))
      if (!isLocalId(e.track.id)) e.track.id, // playlists live on the server
  ];
  if (tracks.isEmpty) return;
  final now = DateTime.now();
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final name = await showMesicSheet<String>(
    context,
    title: 'Save queue as playlist',
    builder: (_) => _NameField(initial: 'Queue · ${now.day} ${months[now.month - 1]}', count: tracks.length),
  );
  if (name == null || name.trim().isEmpty || !context.mounted) return;
  try {
    final api = ref.read(apiProvider);
    final pl = await api.createPlaylist(name.trim());
    await api.playlistAdd(pl.id, tracks);
    ref.invalidate(sidebarPlaylistsProvider);
    if (context.mounted) {
      showToast(
        context,
        'Saved ${plural(tracks.length, 'song')} to “${pl.name}”',
        icon: Icons.playlist_add_check_rounded,
        actionLabel: 'Open',
        onAction: () => context.openPlaylist(pl.id),
      );
    }
  } catch (e) {
    if (context.mounted) showToast(context, "Couldn't save the playlist", error: true);
  }
}

class _NameField extends StatefulWidget {
  const _NameField({required this.initial, required this.count});
  final String initial;
  final int count;

  @override
  State<_NameField> createState() => _NameFieldState();
}

class _NameFieldState extends State<_NameField> {
  late final _c = TextEditingController(text: widget.initial)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.initial.length);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(Space.xxl, Space.sm, Space.xxl, Space.lg),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '${plural(widget.count, 'song')}: the one playing and everything after it.',
          style: context.text.bodySmall,
        ),
        const SizedBox(height: Space.lg),
        TextField(
          controller: _c,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Playlist name'),
          onSubmitted: (v) => Navigator.of(context).pop(v),
        ),
        const SizedBox(height: Space.xl),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            MesicButton.ghost(label: 'Cancel', onPressed: () => Navigator.of(context).pop()),
            const SizedBox(width: Space.sm),
            MesicButton.primary(
              label: 'Save',
              icon: Icons.check_rounded,
              onPressed: () => Navigator.of(context).pop(_c.text),
            ),
          ],
        ),
      ],
    ),
  );
}
