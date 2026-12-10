// "Session over": why it ended, what was played, who added what, save as a playlist.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/models.dart';
import '../../../core/player/player_providers.dart';
import '../../../core/realtime/realtime_providers.dart' show stubTrack;
import '../../../core/router/routes.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/util/format.dart';
import '../../../core/widgets/widgets.dart';
import '../widgets/member_avatar.dart';
import 'group_api.dart';
import 'group_controller.dart';
import 'group_rules.dart';

class GroupRecapView extends ConsumerStatefulWidget {
  const GroupRecapView({super.key});

  @override
  ConsumerState<GroupRecapView> createState() => _GroupRecapViewState();
}

class _GroupRecapViewState extends ConsumerState<GroupRecapView> {
  late final TextEditingController _name;
  bool _saving = false;
  Id? _saved;

  @override
  void initState() {
    super.initState();
    // Made here, not lazily: a recap that closes before the field was shown must not read
    // providers in dispose.
    _name = TextEditingController(text: 'Group session ${ref.read(groupProvider).code ?? ''}');
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final id = await ref.read(groupProvider.notifier).saveRecap(_name.text.trim());
      if (mounted) setState(() => _saved = id);
    } catch (e) {
      if (mounted) showToast(context, groupErrorText(e), error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(groupProvider);
    final t = context.text;
    final c = context.colors;
    final recap = s.recap;
    final played = [for (final id in recap?.tracksPlayed ?? const <Id>[]) s.tracks[id] ?? stubTrack(id)];
    final minutes = played.fold<int>(0, (a, tr) => a + tr.durationMs) ~/ 60000;
    final gutter = Space.gutter(context);
    final desktop = Breakpoints.isDesktop(context);
    final length = recap == null ? null : Duration(seconds: (recap.endedAt - recap.startedAt).clamp(0, 1 << 31));

    void done() {
      ref.read(groupProvider.notifier).dismiss();
    }

    return MesicPage(
      title: 'Session over',
      slivers: [
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          sliver: SliverList.list(
            children: [
              Container(
                padding: EdgeInsets.all(desktop ? Space.x4 : Space.xxl),
                decoration: BoxDecoration(gradient: Brand.signature, borderRadius: Radii.circular(Radii.xl)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'GROUP SESSION ${s.code ?? ''}',
                      style: t.overline.copyWith(color: Colors.white.withValues(alpha: 0.8)),
                    ),
                    const SizedBox(height: Space.sm),
                    Text(
                      endedText(s.ended ?? ''),
                      style: t.headline.copyWith(color: Colors.white, fontWeight: FontWeight.w900),
                    ),
                    const SizedBox(height: Space.lg),
                    Wrap(
                      spacing: Space.x4,
                      runSpacing: Space.md,
                      children: [
                        _Stat(value: '${played.length}', label: played.length == 1 ? 'song played' : 'songs played'),
                        if (minutes > 0) _Stat(value: '$minutes', label: 'minutes of music'),
                        if (length != null && length.inMinutes > 0)
                          _Stat(value: formatLongDuration(length), label: 'together'),
                        if (recap != null) _Stat(value: '${recap.contributors.length}', label: 'people added songs'),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: Space.xl),
              if (recap == null)
                Text(
                  s.ended == 'left'
                      ? 'You left before the end. The session goes on for the others.'
                      : 'No recap for this session.',
                  style: t.body.copyWith(color: c.textSecondary),
                )
              else ...[
                if (recap.contributors.isNotEmpty) ...[
                  const SectionHeader(
                    title: 'Who added what',
                    padding: EdgeInsets.only(bottom: Space.md),
                  ),
                  Wrap(
                    spacing: Space.md,
                    runSpacing: Space.md,
                    children: [
                      for (final (i, p) in recap.contributors.indexed)
                        Container(
                          padding: const EdgeInsets.fromLTRB(Space.sm, Space.sm, Space.lg, Space.sm),
                          decoration: BoxDecoration(
                            color: c.surface,
                            borderRadius: Radii.circular(Radii.pill),
                            border: Border.all(color: i == 0 ? c.accent : c.outline),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              MemberAvatar(name: p.name, size: 32, host: false),
                              const SizedBox(width: Space.sm),
                              Text(p.name, style: t.bodyStrong.copyWith(fontSize: 14)),
                              const SizedBox(width: Space.sm),
                              Text(plural(p.tracksAdded, 'song'), style: t.caption.copyWith(color: c.textSecondary)),
                            ],
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: Space.xl),
                ],
                if (played.isNotEmpty) ...[
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _name,
                          maxLength: 200,
                          decoration: const InputDecoration(labelText: 'Playlist name', counterText: ''),
                        ),
                      ),
                      const SizedBox(width: Space.md),
                      if (_saved == null)
                        MesicButton.primary(
                          label: 'Save as playlist',
                          icon: Icons.playlist_add_rounded,
                          loading: _saving,
                          onPressed: _saving ? null : _save,
                        )
                      else
                        MesicButton.tonal(
                          label: 'Open the playlist',
                          icon: Icons.queue_music_rounded,
                          onPressed: () {
                            final id = _saved!;
                            done();
                            context.openPlaylist(id);
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: Space.lg),
                  const SectionHeader(
                    title: 'Played',
                    padding: EdgeInsets.only(bottom: Space.sm),
                  ),
                  for (final (i, tr) in played.indexed)
                    TrackTile(
                      track: tr,
                      number: i + 1,
                      onTap: () => ref.read(playerProvider.notifier).playTracks(played, start: i),
                    ),
                ],
              ],
              const SizedBox(height: Space.xl),
              Align(
                alignment: Alignment.centerLeft,
                child: MesicButton.ghost(label: 'Done', icon: Icons.check_rounded, onPressed: done),
              ),
              const SizedBox(height: Space.x4),
            ],
          ),
        ),
      ],
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.value, required this.label});
  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    final t = context.text;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          value,
          style: t.headlineLarge.copyWith(color: Colors.white, fontWeight: FontWeight.w900, height: 1),
        ),
        Text(label, style: t.label.copyWith(color: Colors.white.withValues(alpha: 0.85))),
      ],
    );
  }
}
