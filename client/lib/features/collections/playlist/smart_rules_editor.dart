// Rules builder for smart playlists (sheet on phones, dialog on desktop): field / operator /
// value rows, match all or any, sort, order and limit. Optionally asks for a name (create).
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/widgets.dart';
import 'smart_rules.dart';

/// Result of the editor: the name (when asked for) and the rules JSON.
typedef SmartRulesResult = ({String? name, Map<String, Object?> rules});

/// Opens the editor. [onSave] runs with the result and may throw (the editor stays open and
/// shows a toast); the sheet closes when it completes.
Future<bool> showSmartRulesEditor(
  BuildContext context, {
  Object? rules,
  bool askName = false,
  String title = 'Smart playlist rules',
  String saveLabel = 'Save',
  required Future<void> Function(SmartRulesResult result) onSave,
}) async {
  final ok = await showMesicSheet<bool>(
    context,
    title: title,
    builder: (_) => SmartRulesEditor(rules: rules, askName: askName, saveLabel: saveLabel, onSave: onSave),
  );
  return ok ?? false;
}

class SmartRulesEditor extends StatefulWidget {
  const SmartRulesEditor({super.key, this.rules, this.askName = false, this.saveLabel = 'Save', required this.onSave});
  final Object? rules;
  final bool askName;
  final String saveLabel;
  final Future<void> Function(SmartRulesResult result) onSave;

  @override
  State<SmartRulesEditor> createState() => _SmartRulesEditorState();
}

class _SmartRulesEditorState extends State<SmartRulesEditor> {
  late final RulesForm _form = RulesForm.fromJson(widget.rules);
  final _name = TextEditingController();
  late final _limit = TextEditingController(text: _form.limit);
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    _limit.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    _form.limit = _limit.text;
    final Map<String, Object?> json;
    try {
      json = _form.toJson();
    } on FormatException catch (e) {
      setState(() => _error = e.message);
      return;
    }
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      await widget.onSave((name: widget.askName ? _name.text.trim() : null, rules: json));
      if (mounted) Navigator.of(context).pop(true);
    } catch (_) {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.text;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.xxl, Space.xs, Space.xxl, Space.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.askName) ...[
            TextField(
              controller: _name,
              autofocus: true,
              maxLength: 200,
              decoration: const InputDecoration(hintText: 'Smart playlist name', counterText: ''),
            ),
            const SizedBox(height: Space.lg),
          ],
          Text(
            'Songs that match the rules are added automatically and kept up to date.',
            style: t.bodySmall.copyWith(color: c.textSecondary),
          ),
          const SizedBox(height: Space.md),
          Row(
            children: [
              Text('Match', style: t.label),
              const SizedBox(width: Space.sm),
              Pill(
                label: 'All rules',
                selected: _form.match == 'all',
                onTap: () => setState(() => _form.match = 'all'),
              ),
              const SizedBox(width: Space.sm),
              Pill(label: 'Any rule', selected: _form.match == 'any', onTap: () => setState(() => _form.match = 'any')),
            ],
          ),
          const SizedBox(height: Space.md),
          for (var i = 0; i < _form.rows.length; i++) _ruleRow(i),
          Align(
            alignment: Alignment.centerLeft,
            child: MesicButton.ghost(
              label: 'Add rule',
              icon: Icons.add_rounded,
              size: ButtonSize.small,
              onPressed: _form.rows.length >= SmartRules.maxRules
                  ? null
                  : () => setState(() => _form.rows.add(RuleRow.fresh())),
            ),
          ),
          const SizedBox(height: Space.lg),
          Wrap(
            spacing: Space.md,
            runSpacing: Space.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Sort', style: t.label),
              _Select(
                value: _form.sort,
                items: [('', 'Default'), for (final s in SmartRules.sorts) (s.key, s.label)],
                onChanged: (v) => setState(() => _form.sort = v),
              ),
              if (_form.sort.isNotEmpty && _form.sort != 'random')
                _Select(
                  value: _form.order,
                  items: const [('asc', 'Ascending'), ('desc', 'Descending')],
                  onChanged: (v) => setState(() => _form.order = v),
                ),
              Text('Limit', style: t.label),
              SizedBox(
                width: 84,
                child: TextField(
                  controller: _limit,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(hintText: '500', isDense: true),
                ),
              ),
            ],
          ),
          if (_error != null) ...[
            const SizedBox(height: Space.md),
            Text(_error!, style: t.bodySmall.copyWith(color: c.danger)),
          ],
          const SizedBox(height: Space.xl),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              MesicButton.ghost(label: 'Cancel', onPressed: () => Navigator.of(context).pop(false)),
              const SizedBox(width: Space.sm),
              MesicButton.primary(label: widget.saveLabel, loading: _busy, onPressed: _save),
            ],
          ),
        ],
      ),
    );
  }

  Widget _ruleRow(int i) {
    final r = _form.rows[i];
    final c = context.colors;
    final kind = r.kind;
    final hint = switch (kind) {
      RuleKind.date => 'days',
      RuleKind.num => r.field == 'rating' ? '0-5' : 'number',
      _ => 'text',
    };
    return Container(
      key: ObjectKey(r),
      margin: const EdgeInsets.only(bottom: Space.sm),
      padding: const EdgeInsets.all(Space.sm),
      decoration: BoxDecoration(color: c.textPrimary.withValues(alpha: 0.05), borderRadius: Radii.circular(Radii.md)),
      child: Wrap(
        spacing: Space.sm,
        runSpacing: Space.sm,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _Select(
            value: r.field,
            items: [for (final f in SmartRules.fields) (f.key, f.label)],
            onChanged: (v) => setState(() => _form.rows[i] = RuleRow.fresh(v)),
          ),
          _Select(
            value: r.op,
            items: [for (final o in SmartRules.ops[kind]!) (o.key, o.label)],
            onChanged: (v) => setState(() => r.op = v),
          ),
          if (kind == RuleKind.bool)
            _Select(
              value: r.value == 'false' ? 'false' : 'true',
              items: const [('true', 'yes'), ('false', 'no')],
              onChanged: (v) => setState(() => r.value = v),
            )
          else ...[
            SizedBox(
              width: kind == RuleKind.text ? 160 : 84,
              child: TextFormField(
                initialValue: r.value,
                keyboardType: kind == RuleKind.text ? TextInputType.text : TextInputType.number,
                decoration: InputDecoration(hintText: hint, isDense: true),
                onChanged: (v) => r.value = v,
              ),
            ),
            if (r.op == 'between') ...[
              Text('and', style: context.text.bodySmall),
              SizedBox(
                width: 84,
                child: TextFormField(
                  initialValue: r.value2,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(hintText: 'number', isDense: true),
                  onChanged: (v) => r.value2 = v,
                ),
              ),
            ],
          ],
          CircleIconButton(
            icon: Icons.close_rounded,
            tooltip: 'Remove rule ${i + 1}',
            size: 32,
            iconColor: c.textSecondary,
            onPressed: _form.rows.length == 1 ? null : () => setState(() => _form.rows.removeAt(i)),
          ),
        ],
      ),
    );
  }
}

class _Select extends StatelessWidget {
  const _Select({required this.value, required this.items, required this.onChanged});
  final String value;
  final List<(String, String)> items;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final valid = items.any((i) => i.$1 == value);
    return Container(
      height: 36,
      padding: const EdgeInsets.only(left: Space.md, right: Space.xs),
      decoration: BoxDecoration(color: c.textPrimary.withValues(alpha: 0.08), borderRadius: Radii.circular(Radii.pill)),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: valid ? value : items.first.$1,
          isDense: true,
          borderRadius: Radii.circular(Radii.md),
          dropdownColor: c.surfaceHigh,
          style: context.text.label.copyWith(color: c.textPrimary),
          icon: Icon(Icons.expand_more_rounded, size: 18, color: c.textSecondary),
          items: [for (final (k, l) in items) DropdownMenuItem(value: k, child: Text(l))],
          onChanged: (v) => v == null ? null : onChanged(v),
        ),
      ),
    );
  }
}
