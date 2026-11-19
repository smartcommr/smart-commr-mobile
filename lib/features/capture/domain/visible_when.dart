/// Declarative skip logic — `visible_when` (rendering contract v1 §6).
///
/// The contract forbids arbitrary code in documents (SAD §7.2): a condition
/// is a leaf `{field, op, value}` or a one-level `all`/`any` combinator.
/// Semantics are normative and shared with the backend evaluator
/// (`forms_engine.rendering.is_visible`) — `test/golden/rendering/`
/// `skip_logic_cases.json` is the truth both sides reproduce:
///
/// * a missing answer evaluates as null (so `eq` fails, `ne` succeeds),
/// * an unknown op fails closed (the field hides rather than showing wrongly),
/// * scope: a top-level field sees top-level answers; a group/repeatable
///   child sees its sibling children only.
library;

/// One `visible_when` node. Null means "no condition" → always visible.
sealed class Condition {
  const Condition();

  /// Parses a `visible_when` value; anything malformed yields null (no
  /// condition) except unknown ops, which stay and fail closed at eval.
  static Condition? parse(Object? raw) {
    if (raw is! Map) return null;
    final all = raw['all'];
    if (all is List) {
      return CompositeCondition(
        requireAll: true,
        parts: [for (final c in all) parse(c)].nonNulls.toList(),
      );
    }
    final any = raw['any'];
    if (any is List) {
      return CompositeCondition(
        requireAll: false,
        parts: [for (final c in any) parse(c)].nonNulls.toList(),
      );
    }
    final field = raw['field'];
    if (field is! String) return null;
    return LeafCondition(
      field: field,
      op: raw['op'] as String? ?? '',
      value: raw['value'],
    );
  }

  /// True when the field this condition guards should be shown.
  bool evaluate(Map<String, dynamic> answers);

  /// Field ids this condition reads — the renderer rebuilds on their change.
  Set<String> get watchedFields;
}

class CompositeCondition extends Condition {
  const CompositeCondition({required this.requireAll, required this.parts});

  final bool requireAll;
  final List<Condition> parts;

  @override
  bool evaluate(Map<String, dynamic> answers) => requireAll
      ? parts.every((p) => p.evaluate(answers))
      : parts.any((p) => p.evaluate(answers));

  @override
  Set<String> get watchedFields =>
      {for (final p in parts) ...p.watchedFields};
}

class LeafCondition extends Condition {
  const LeafCondition({
    required this.field,
    required this.op,
    required this.value,
  });

  final String field;
  final String op;
  final Object? value;

  @override
  Set<String> get watchedFields => {field};

  @override
  bool evaluate(Map<String, dynamic> answers) {
    final answer = answers[field];
    final target = value;
    final members = target is List ? target : const [];
    return switch (op) {
      'eq' => _equal(answer, target),
      'ne' => !_equal(answer, target),
      'in' => members.any((v) => _equal(answer, v)),
      'not_in' => !members.any((v) => _equal(answer, v)),
      'gte' => switch (_compare(answer, target)) {
        null => false,
        final c => c >= 0,
      },
      'lte' => switch (_compare(answer, target)) {
        null => false,
        final c => c <= 0,
      },
      'contains' => _contains(answer, target),
      'is_answered' => _isAnswered(answer),
      // Unknown op (a future additive v1.x): fail closed. The publish-time
      // validator rejects these, so this only guards forward-compat.
      _ => false,
    };
  }

  static bool _equal(Object? a, Object? b) {
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_equal(a[i], b[i])) return false;
      }
      return true;
    }
    if (a is num && b is num) return a == b;
    return a == b;
  }

  /// Null when the values aren't comparable (missing answer included) —
  /// both `gte` and `lte` then read false.
  static int? _compare(Object? a, Object? b) {
    if (a is num && b is num) return a.compareTo(b);
    // Dates travel as ISO strings, where lexical order is chronological.
    if (a is String && b is String) return a.compareTo(b);
    return null;
  }

  static bool _contains(Object? answer, Object? target) => switch (answer) {
    final List<dynamic> l => l.any((v) => _equal(v, target)),
    final String s => target is String && s.contains(target),
    _ => false,
  };

  static bool _isAnswered(Object? answer) => switch (answer) {
    null => false,
    final String s => s.isNotEmpty,
    final List<dynamic> l => l.isNotEmpty,
    // `false` is an answer (M-UI: a No is not a blank).
    _ => true,
  };
}

/// No condition → visible (contract §6).
bool isVisible(Condition? condition, Map<String, dynamic> answers) =>
    condition == null || condition.evaluate(answers);