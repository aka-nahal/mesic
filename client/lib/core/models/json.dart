// Small, forgiving JSON readers shared by the model parsers. The server is the contract
// (crates/core/src/lib.rs); these helpers only smooth over int/double and null quirks.

typedef Json = Map<String, dynamic>;

int asInt(Object? v, [int fallback = 0]) => switch (v) {
  int i => i,
  double d => d.round(),
  String s => int.tryParse(s) ?? fallback,
  _ => fallback,
};

int? asIntOrNull(Object? v) => switch (v) {
  int i => i,
  double d => d.round(),
  String s => int.tryParse(s),
  _ => null,
};

double? asDoubleOrNull(Object? v) => switch (v) {
  num n => n.toDouble(),
  String s => double.tryParse(s),
  _ => null,
};

String asString(Object? v, [String fallback = '']) => v is String ? v : (v?.toString() ?? fallback);

String? asStringOrNull(Object? v) => v is String ? v : v?.toString();

bool asBool(Object? v, [bool fallback = false]) => switch (v) {
  bool b => b,
  int i => i != 0,
  String s => s == 'true' || s == '1',
  _ => fallback,
};

Json asJson(Object? v) => v is Map ? v.cast<String, dynamic>() : const {};

List<T> asList<T>(Object? v, T Function(Json) parse) => v is List
    ? [
        for (final e in v)
          if (e is Map) parse(e.cast<String, dynamic>()),
      ]
    : <T>[];

List<String> asStringList(Object? v) => v is List
    ? [
        for (final e in v)
          if (e != null) e.toString(),
      ]
    : const [];

List<int> asIntList(Object? v) => v is List ? [for (final e in v) ?asIntOrNull(e)] : const [];
