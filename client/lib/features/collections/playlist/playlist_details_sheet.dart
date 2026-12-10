// Playlist details: the edit dialog (name + description) and the cover image picker.
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/api/mesic_api.dart';
import '../../../core/models/models.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/widgets.dart';

/// What the edit dialog returns: the trimmed name and description ('' = none).
typedef PlaylistDetailsEdit = ({String name, String description});

/// Opens the "Edit details" dialog for [playlist]; null when cancelled.
Future<PlaylistDetailsEdit?> showEditPlaylistDetails(BuildContext context, Playlist playlist) =>
    showMesicSheet<PlaylistDetailsEdit>(
      context,
      title: 'Edit details',
      builder: (_) => PlaylistDetailsForm(playlist: playlist),
    );

class PlaylistDetailsForm extends StatefulWidget {
  const PlaylistDetailsForm({super.key, required this.playlist});
  final Playlist playlist;

  @override
  State<PlaylistDetailsForm> createState() => _PlaylistDetailsFormState();
}

class _PlaylistDetailsFormState extends State<PlaylistDetailsForm> {
  late final _name = TextEditingController(text: widget.playlist.name)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.playlist.name.length);
  late final _description = TextEditingController(text: widget.playlist.description ?? '');

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  bool get _valid => _name.text.trim().isNotEmpty && _description.text.trim().runes.length <= Playlist.maxDescription;

  void _submit() {
    if (!_valid) return;
    Navigator.of(context).pop((name: _name.text.trim(), description: _description.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return Padding(
      padding: EdgeInsets.fromLTRB(Space.xxl, 0, Space.xxl, Space.md + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('NAME', style: t.overline.copyWith(color: c.textTertiary)),
          const SizedBox(height: Space.xs),
          TextField(
            key: const ValueKey('playlist-name'),
            controller: _name,
            autofocus: true,
            maxLength: 200,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(hintText: 'Playlist name', counterText: ''),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: Space.lg),
          Text('DESCRIPTION', style: t.overline.copyWith(color: c.textTertiary)),
          const SizedBox(height: Space.xs),
          TextField(
            key: const ValueKey('playlist-description'),
            controller: _description,
            minLines: 3,
            maxLines: 5,
            maxLength: Playlist.maxDescription,
            keyboardType: TextInputType.multiline,
            decoration: const InputDecoration(hintText: 'Add an optional description'),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: Space.lg),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              MesicButton.ghost(label: 'Cancel', onPressed: () => Navigator.of(context).pop()),
              const SizedBox(width: Space.sm),
              MesicButton.primary(label: 'Save', onPressed: _valid ? _submit : null),
            ],
          ),
        ],
      ),
    );
  }
}

/// A picked cover image, read into memory.
typedef PickedCover = ({List<int> bytes, String name});

/// Why a picked file can't be used as a cover (the server checks again by decoding it).
class CoverPickException implements Exception {
  const CoverPickException(this.message);
  final String message;
  @override
  String toString() => message;
}

const _coverTypes = XTypeGroup(
  label: 'Images',
  extensions: ['jpg', 'jpeg', 'png', 'webp'],
  mimeTypes: ['image/jpeg', 'image/png', 'image/webp'],
  uniformTypeIdentifiers: ['public.jpeg', 'public.png', 'org.webmproject.webp'],
);

/// Replaces the system picker in tests.
@visibleForTesting
Future<XFile?> Function()? debugPickCoverFile;

/// Lets the user choose a JPEG, PNG or WebP with the system picker (Android document picker,
/// GTK / Windows / macOS file dialog). Null when cancelled; throws [CoverPickException] for a
/// file that is too large or not an image type the server takes.
Future<PickedCover?> pickCoverImage({Future<XFile?> Function()? picker}) async {
  final pick = picker ?? debugPickCoverFile ?? () => openFile(acceptedTypeGroups: const [_coverTypes]);
  final file = await pick();
  if (file == null) return null;
  final name = file.name.isNotEmpty ? file.name : file.path.split(RegExp(r'[/\\]')).last;
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  final mime = file.mimeType ?? '';
  // Only refuse what is known to be something else; the server decodes and checks anyway.
  final known = ext.isNotEmpty || mime.isNotEmpty;
  if (known && !_coverTypes.extensions!.contains(ext) && !_coverTypes.mimeTypes!.contains(mime)) {
    throw const CoverPickException('Pick a JPEG, PNG or WebP image');
  }
  if (await file.length() > MesicApi.maxCoverBytes) {
    throw const CoverPickException('That image is over 5 MB');
  }
  return (bytes: await file.readAsBytes(), name: name.isEmpty ? 'cover' : name);
}
