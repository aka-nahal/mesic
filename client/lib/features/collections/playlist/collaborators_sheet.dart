// Owner-only: the collaborative switch and who may edit the playlist.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/auth/session.dart';
import '../../../core/models/models.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/widgets.dart';
import 'playlist_state.dart';

Future<void> showCollaborators(BuildContext context, Id playlistId) => showMesicSheet<void>(
  context,
  title: 'Collaborators',
  builder: (_) => _Collaborators(id: playlistId),
);

class _Collaborators extends ConsumerStatefulWidget {
  const _Collaborators({required this.id});
  final Id id;

  @override
  ConsumerState<_Collaborators> createState() => _CollaboratorsState();
}

class _CollaboratorsState extends ConsumerState<_Collaborators> {
  final _name = TextEditingController();
  bool _adding = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final u = _name.text.trim();
    if (u.isEmpty || _adding) return;
    setState(() => _adding = true);
    try {
      await ref.read(apiProvider).addPlaylistCollaborator(widget.id, u);
      _name.clear();
      ref.invalidate(playlistCollaboratorsProvider(widget.id));
    } catch (e) {
      if (mounted) showToast(context, "Couldn't add $u. Check the username.", error: true);
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<void> _remove(User u) async {
    try {
      await ref.read(apiProvider).removePlaylistCollaborator(widget.id, u.id);
      ref.invalidate(playlistCollaboratorsProvider(widget.id));
    } catch (e) {
      if (mounted) showToast(context, "Couldn't remove ${u.username}", error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    final collaborative = ref.watch(playlistProvider(widget.id)).value?.playlist.collaborative ?? false;
    final people = ref.watch(playlistCollaboratorsProvider(widget.id));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SwitchListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: Space.xxl),
          activeThumbColor: c.accent,
          title: Text('Collaborative playlist', style: t.bodyStrong),
          subtitle: Text('Collaborators can add, remove and reorder songs.', style: t.caption),
          value: collaborative,
          onChanged: (on) async {
            try {
              await ref.read(playlistProvider(widget.id).notifier).setCollaborative(on);
            } catch (_) {
              if (context.mounted) showToast(context, "Couldn't change the playlist", error: true);
            }
          },
        ),
        const SizedBox(height: Space.sm),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.xxl),
          child: Text('PEOPLE', style: t.overline),
        ),
        const SizedBox(height: Space.xs),
        switch (people) {
          AsyncValue(:final value?) when value.isEmpty => Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.xxl, vertical: Space.md),
            child: Text('No collaborators yet.', style: t.bodySmall.copyWith(color: c.textSecondary)),
          ),
          AsyncValue(:final value?) => Column(
            children: [
              for (final u in value)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Space.xxl, vertical: Space.xs),
                  child: Row(
                    children: [
                      CircleAvatar(
                        radius: 16,
                        backgroundColor: c.accentSoft,
                        child: Text(
                          u.username.isEmpty ? '?' : u.username[0].toUpperCase(),
                          style: t.label.copyWith(color: c.accentStrong),
                        ),
                      ),
                      const SizedBox(width: Space.md),
                      Expanded(child: Text(u.username, style: t.body)),
                      CircleIconButton(
                        icon: Icons.close_rounded,
                        tooltip: 'Remove ${u.username}',
                        size: 36,
                        iconColor: c.textSecondary,
                        onPressed: () => _remove(u),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          AsyncValue(:final error?) => ErrorState(
            error: error,
            compact: true,
            onRetry: () => ref.invalidate(playlistCollaboratorsProvider(widget.id)),
          ),
          _ => const Padding(
            padding: EdgeInsets.all(Space.lg),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2.4)),
          ),
        },
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.xxl, Space.md, Space.xxl, Space.md),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _name,
                  autocorrect: false,
                  textInputAction: TextInputAction.done,
                  decoration: const InputDecoration(
                    hintText: 'Username',
                    prefixIcon: Icon(Icons.person_add_alt_rounded),
                  ),
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _add(),
                ),
              ),
              const SizedBox(width: Space.md),
              MesicButton.tonal(label: 'Add', onPressed: _name.text.trim().isEmpty ? null : _add),
            ],
          ),
        ),
      ],
    );
  }
}
