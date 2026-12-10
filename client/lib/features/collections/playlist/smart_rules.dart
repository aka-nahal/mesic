// Smart playlist rules, as the server's rule compiler accepts them
// (crates/server/src/social/smart.rs). Port of the old app's app/src/lib/smartrules.ts.

enum RuleKind { text, num, date, bool }

class RuleField {
  const RuleField(this.key, this.label, this.kind);
  final String key;
  final String label;
  final RuleKind kind;
}

class RuleOp {
  const RuleOp(this.key, this.label);
  final String key;
  final String label;
}

abstract final class SmartRules {
  static const fields = [
    RuleField('genre', 'Genre', RuleKind.text),
    RuleField('artist', 'Artist', RuleKind.text),
    RuleField('album', 'Album', RuleKind.text),
    RuleField('title', 'Title', RuleKind.text),
    RuleField('year', 'Year', RuleKind.num),
    RuleField('play_count', 'Play count', RuleKind.num),
    RuleField('rating', 'Rating', RuleKind.num),
    RuleField('added_at', 'Added', RuleKind.date),
    RuleField('last_played', 'Last played', RuleKind.date),
    RuleField('liked', 'Liked', RuleKind.bool),
  ];

  static const ops = <RuleKind, List<RuleOp>>{
    RuleKind.text: [RuleOp('contains', 'contains'), RuleOp('eq', 'is'), RuleOp('ne', 'is not')],
    RuleKind.num: [
      RuleOp('eq', '='),
      RuleOp('ne', '≠'),
      RuleOp('gt', '>'),
      RuleOp('lt', '<'),
      RuleOp('between', 'between'),
    ],
    RuleKind.date: [RuleOp('in_last_days', 'in the last (days)'), RuleOp('not_in_last_days', 'not in the last (days)')],
    RuleKind.bool: [RuleOp('eq', 'is')],
  };

  static const sorts = [
    RuleOp('added_at', 'Date added'),
    RuleOp('title', 'Title'),
    RuleOp('artist', 'Artist'),
    RuleOp('album', 'Album'),
    RuleOp('year', 'Year'),
    RuleOp('play_count', 'Play count'),
    RuleOp('last_played', 'Last played'),
    RuleOp('rating', 'Rating'),
    RuleOp('random', 'Random'),
  ];

  static const maxRules = 20;

  static RuleKind kindOf(String field) =>
      fields.firstWhere((f) => f.key == field, orElse: () => fields.first).kind;
}

/// One editor row; values stay strings while editing.
class RuleRow {
  RuleRow({required this.field, required this.op, this.value = '', this.value2 = ''});

  factory RuleRow.fresh([String field = 'genre']) {
    final kind = SmartRules.kindOf(field);
    return RuleRow(field: field, op: SmartRules.ops[kind]!.first.key, value: kind == RuleKind.bool ? 'true' : '');
  }

  String field;
  String op;
  String value;
  String value2;

  RuleKind get kind => SmartRules.kindOf(field);
}

class RulesForm {
  RulesForm({this.match = 'all', List<RuleRow>? rows, this.limit = '', this.sort = '', this.order = 'asc'})
    : rows = rows ?? [RuleRow.fresh()];

  String match;
  List<RuleRow> rows;
  String limit;

  /// '' = server default order.
  String sort;
  String order;

  /// Server JSON → form (unknown parts are dropped).
  factory RulesForm.fromJson(Object? v) {
    final f = RulesForm();
    if (v is! Map) return f;
    f.match = v['match'] == 'any' ? 'any' : 'all';
    final rules = v['rules'] is List ? v['rules'] as List : const [];
    f.rows = [
      for (final r in rules)
        if (r is Map && SmartRules.fields.any((x) => x.key == r['field']))
          RuleRow(
            field: r['field'] as String,
            op: '${r['op'] ?? ''}',
            value: r['value'] is List ? '${(r['value'] as List).elementAtOrNull(0) ?? ''}' : '${r['value'] ?? ''}',
            value2: r['value'] is List ? '${(r['value'] as List).elementAtOrNull(1) ?? ''}' : '',
          ),
    ];
    if (f.rows.isEmpty) f.rows = [RuleRow.fresh()];
    if (v['limit'] is num) f.limit = '${(v['limit'] as num).toInt()}';
    if (v['sort'] is String && SmartRules.sorts.any((s) => s.key == v['sort'])) f.sort = v['sort'] as String;
    f.order = v['order'] == 'desc' ? 'desc' : 'asc';
    return f;
  }

  /// Form → server JSON. Throws [FormatException] with a readable message for the first problem.
  Map<String, Object?> toJson() {
    if (rows.isEmpty) throw const FormatException('Add at least one rule');
    if (rows.length > SmartRules.maxRules) throw const FormatException('At most 20 rules');
    final out = <Map<String, Object?>>[];
    for (var i = 0; i < rows.length; i++) {
      final r = rows[i];
      final at = 'Rule ${i + 1}';
      final k = r.kind;
      if (!SmartRules.ops[k]!.any((o) => o.key == r.op)) throw FormatException('$at: pick an operator');
      final Object value;
      if (k == RuleKind.text) {
        if (r.value.trim().isEmpty) throw FormatException('$at: enter a value');
        value = r.value.trim();
      } else if (k == RuleKind.bool) {
        value = r.value != 'false';
      } else if (r.op == 'between') {
        final a = _int(r.value), b = _int(r.value2);
        if (a == null || b == null) throw FormatException('$at: enter two whole numbers');
        value = [a < b ? a : b, a < b ? b : a];
      } else {
        final n = _int(r.value);
        if (n == null || (k == RuleKind.date && n < 0)) throw FormatException('$at: enter a whole number');
        value = n;
      }
      out.add({'field': r.field, 'op': r.op, 'value': value});
    }
    final json = <String, Object?>{'match': match, 'rules': out};
    if (limit.trim().isNotEmpty) {
      final n = _int(limit);
      if (n == null || n < 1 || n > 5000) throw const FormatException('Limit must be 1-5000');
      json['limit'] = n;
    }
    if (sort.isNotEmpty) {
      json['sort'] = sort;
      json['order'] = order;
    }
    return json;
  }

  static int? _int(String s) => RegExp(r'^-?\d+$').hasMatch(s.trim()) ? int.parse(s.trim()) : null;
}

/// One-line description of a rule set ("Genre contains rock · Year > 2000").
String describeRules(Object? rules) {
  final f = RulesForm.fromJson(rules);
  final parts = <String>[];
  for (final r in f.rows) {
    final field = SmartRules.fields.firstWhere((x) => x.key == r.field);
    final op = SmartRules.ops[field.kind]!.where((o) => o.key == r.op).firstOrNull;
    final value = switch (field.kind) {
      RuleKind.bool => r.value == 'false' ? 'no' : 'yes',
      _ when r.op == 'between' => '${r.value}–${r.value2}',
      RuleKind.date => '${r.value} days',
      _ => r.value,
    };
    parts.add('${field.label} ${op?.label.replaceAll(' (days)', '') ?? r.op} $value');
  }
  return parts.join(f.match == 'any' ? ' or ' : ' · ');
}
