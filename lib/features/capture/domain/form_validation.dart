/// Client-side validation mirroring the server's rules (BUILD_PLAN 3.6,
/// M-MOB02-040): required answers, numeric bounds, text lengths and
/// repeatable minimums, evaluated over the same JSON Schema the server
/// validates against — so a queued submission is one the server accepts.
///
/// Two contract rules live here besides:
/// * §6 — a field hidden by its `visible_when` is **not** required, and its
///   value is cleared from the payload before submit ([FormValidator.prune]).
/// * scope — a top-level field's condition reads top-level answers; a group
///   or repeatable child reads its sibling children only.
library;

import '../../../core/utils/validators.dart';
import 'form_schema_doc.dart';
import 'visible_when.dart';

enum IssueKind {
  missing,
  belowMin,
  aboveMax,
  tooLong,
  tooFewItems,

  /// The answer is the right *type* but not the right shape: an 11-digit
  /// Nigerian number, an address with an `@`. The rule comes from the
  /// document's JSON-Schema `pattern` where it publishes one, and from the
  /// widget it chose where it does not — the render half carries no shape
  /// constraint of its own (widget matrix §4), and every field contract that
  /// publishes a `phone` or `email` widget says validated.
  badFormat,

  /// A requirement no JSON Schema can express, raised by a `computed` field's
  /// shared rule rather than by the schema — MOB-09's ranking that the worker
  /// has not confirmed, or an override with no justification. Such an issue
  /// carries its own already-localized [FieldIssue.message], because only the
  /// rule knows which of its conditions failed.
  ruleUnsatisfied,
}

/// One reason Submit is blocked, addressed to a specific field. Messages are
/// localized at the edge — the domain layer stays language-free.
class FieldIssue {
  const FieldIssue({
    required this.field,
    required this.sectionId,
    required this.kind,
    this.bound,
    this.itemIndex,
    this.parent,
    this.message,
  });

  final FieldSpec field;
  final String sectionId;
  final IssueKind kind;

  /// Already-localized text, set only for [IssueKind.ruleUnsatisfied]. Every
  /// other kind is a language-free kind that `FieldIssueL10n` translates —
  /// this is the one case where the text is produced where the condition is
  /// known and simply carried.
  final String? message;

  /// The violated bound (min / max / maxLength / minItems).
  final num? bound;

  /// Which card of a repeatable group the issue sits in.
  final int? itemIndex;

  /// The repeatable or group the field belongs to, when nested.
  final FieldSpec? parent;
}

/// Reads and writes a payload's answers by field, resolving the group and
/// repeatable nesting the contract's `property` binding creates.
class FormValidator {
  const FormValidator(this.doc);

  final FormSchemaDoc doc;

  /// Every blocking issue in the document, in render order.
  List<FieldIssue> issues(Map<String, dynamic> payload) => [
    for (final section in doc.sections) ...issuesIn(section, payload),
  ];

  /// Blocking issues within one section — what a Section Hub counts and an
  /// in-section wizard step gates on.
  List<FieldIssue> issuesIn(
    SectionSpec section,
    Map<String, dynamic> payload,
  ) {
    final found = <FieldIssue>[];
    for (final field in section.fields) {
      _collect(field, payload, section.id, found);
    }
    return found;
  }

  /// Issues raised by one field in one scope — what a field renders beneath
  /// itself once errors are revealed.
  List<FieldIssue> issuesForField(
    FieldSpec field,
    Map<String, dynamic> scope, {
    String sectionId = '',
  }) {
    final found = <FieldIssue>[];
    _collect(field, scope, sectionId, found);
    return found;
  }

  int missingCount(SectionSpec section, Map<String, dynamic> payload) =>
      issuesIn(section, payload).length;

  /// Whether this section is finished — and **not** merely unable to complain.
  ///
  /// "No issues" alone is the wrong test, because a section that demands nothing
  /// has no issues before the worker has seen it. MOB-04 is the extreme case:
  /// all six of its document's `required` properties sit in Section 1, so the
  /// other six sections are issue-free from the moment the draft exists and the
  /// hub reported **6 of 7 done** for an untouched capture. That is not a
  /// cosmetic slip — a supervisor reading a worker's progress, or the worker
  /// deciding what is left to do, is being told six sections of community
  /// mapping are handled when nothing has been entered in any of them.
  ///
  /// So a section with obligations is done when its obligations are met, and a
  /// section with none is done only once the worker has actually put something
  /// in it. [hasObligations] is what separates the two: it must be asked of the
  /// *section*, never of the payload, so that "is this finishable by ignoring
  /// it?" cannot change as answers arrive.
  bool isComplete(
    SectionSpec section,
    Map<String, dynamic> payload, {
    bool Function(FieldSpec)? ruleHandled,
  }) =>
      issuesIn(section, payload).isEmpty &&
      (hasObligations(section, ruleHandled: ruleHandled) ||
          isStarted(section, payload));

  /// Whether anything in this section could ever raise an issue: a required
  /// answer, a minimum number of items, or a `computed` field carrying a rule.
  ///
  /// The last one is why this is not simply "any required field". MOB-09's
  /// Section H asks the worker to read a derived ranking and confirm it, and a
  /// confirmation is not an *answer* — `computed` is not [FieldSpec.isAnswerable],
  /// so [isStarted] cannot see it. Left out, a confirmed ranking would report
  /// unfinished for ever, which is the same class of lie in the other direction.
  /// [ruleHandled] answers "does this build implement the rule this `computed`
  /// field names?", and callers that hold the [ComputedRules] must pass it.
  /// REP-07's Revisit summary names `rep07_revisit_summary_v1`, which nothing
  /// implements: the rule can never raise a blocker, so counting its id as an
  /// obligation made a display-only section report itself finished on an empty
  /// tally. Defaults to "assume handled" so a caller without the rules stays
  /// conservative rather than silently marking real work optional.
  bool hasObligations(
    SectionSpec section, {
    bool Function(FieldSpec)? ruleHandled,
  }) =>
      section.fields.any((f) => _demandsAnything(f, ruleHandled));

  /// An obligation is something [_collect] would actually complain about. Any
  /// other reading invents demands that can never be met, which is how the
  /// defect this guards against came back twice while being written.
  bool _demandsAnything(
    FieldSpec field,
    bool Function(FieldSpec)? ruleHandled,
  ) =>
      switch (field.widget) {
        // A `group`'s own `required` flag is **not** enforced: `_collect`
        // descends into the children and returns without ever testing the
        // object. MOB-09 is why this matters — its document requires
        // `["community", "sections"]`, and all six of its topic groups carry
        // `property: "sections"`, so every one of them parses as `required` and
        // none of them can raise an issue. Counting that flag reported Health,
        // WASH, Education, Livelihood and Protection done on an empty needs
        // assessment: the MOB-04 defect exactly, wearing a `required` flag.
        //
        // Not into a `repeatable_group` either (which falls to the default and
        // is judged on its own flag): the `name` a MOB-04 influencer card
        // requires is an obligation of a *card*, and an empty list with no
        // `min_items` demands nothing.
        FieldWidget.group =>
          field.children.any((c) => _demandsAnything(c, ruleHandled)),

        // The rule, not the field, and only a rule this build actually
        // implements. `computed` is never blank-checked, so a rule is the only
        // thing that can make such a field demand anything — and the rule is
        // evaluated a layer up, by whoever holds the ComputedRules.
        FieldWidget.computed =>
          field.rule != null && (ruleHandled?.call(field) ?? true),

        // Everything the validator does blank-check: a plain answer, a cascade
        // whose levels gate, a card list with a minimum.
        _ => field.required || (field.minItems ?? 0) > 0,
      };

  /// Sections whose answers are all in place — the Hub's completion ticks.
  bool isSubmittable(Map<String, dynamic> payload) => issues(payload).isEmpty;

  /// A section counts as started once any of its answerable fields holds a
  /// value — the difference between "not begun" and "in progress" on the Hub.
  bool isStarted(SectionSpec section, Map<String, dynamic> payload) {
    for (final field in section.fields) {
      if (_hasAnyAnswer(field, payload)) return true;
    }
    return false;
  }

  void _collect(
    FieldSpec field,
    Map<String, dynamic> scope,
    String sectionId,
    List<FieldIssue> found, {
    FieldSpec? parent,
    int? itemIndex,
  }) {
    if (!isVisible(field.visibleWhen, scope)) return;

    switch (field.widget) {
      case FieldWidget.group:
        final nested = _objectAt(scope, field.property);
        for (final child in field.children) {
          _collect(child, nested, sectionId, found, parent: field);
        }
        return;

      case FieldWidget.repeatableGroup:
        final items = _listAt(scope, field.property);
        final least = field.minItems ?? (field.required ? 1 : 0);
        if (items.length < least) {
          found.add(FieldIssue(
            field: field,
            sectionId: sectionId,
            kind: IssueKind.tooFewItems,
            bound: least,
          ));
        }
        for (var i = 0; i < items.length; i++) {
          final item = items[i];
          if (item is! Map<String, dynamic>) continue;
          for (final child in field.children) {
            _collect(child, item, sectionId, found,
                parent: field, itemIndex: i);
          }
        }
        return;

      case FieldWidget.geoCascade:
        // The cascade answers four properties; only the required levels gate.
        for (final member in field.children) {
          if (member.required && _isBlank(scope[member.property])) {
            found.add(FieldIssue(
              field: field,
              sectionId: sectionId,
              kind: IssueKind.missing,
              parent: parent,
              itemIndex: itemIndex,
            ));
            return;
          }
        }
        return;

      default:
        break;
    }

    // Fields this build cannot capture never block the queue (see
    // FieldSpec.isAnswerable).
    if (!field.isAnswerable) return;

    final value = scope[field.property];
    void add(IssueKind kind, [num? bound, String? message]) =>
        found.add(FieldIssue(
          field: field,
          sectionId: sectionId,
          kind: kind,
          bound: bound,
          message: message,
          parent: parent,
          itemIndex: itemIndex,
        ));

    if (field.required && _isBlank(value)) {
      add(IssueKind.missing);
      return;
    }
    if (_isBlank(value)) return;

    final constraints = field.constraints;
    if (value is num) {
      final min = constraints.min;
      final max = constraints.max;
      if (min != null && value < min) add(IssueKind.belowMin, min);
      if (max != null && value > max) add(IssueKind.aboveMax, max);
    }
    if (value is String) {
      final maxLength = constraints.maxLength;
      // Code points, matching JSON Schema `maxLength` and the server's
      // Python `len()` — not UTF-16 units.
      if (maxLength != null && value.runes.length > maxLength) {
        add(IssueKind.tooLong, maxLength);
      }
      _addShapeIssue(field, constraints, value, add);
    }
    if (value is List) {
      final least = field.minItems ?? 0;
      if (value.length < least) add(IssueKind.tooFewItems, least);
    }
  }

  /// Blocks Submit when a string is the right type but the wrong shape.
  ///
  /// The document's own `pattern` wins where it speaks — it is literally what
  /// the server enforces, so honouring it is how the two ends cannot drift.
  /// `mob02_screening` v2 was the first to publish one (the 11-digit Nigerian
  /// number its label always promised); before that the shape could only be
  /// inferred from the widget, which is why the widget rule is still the
  /// fallback rather than a legacy path — the `contact` fields on MOB-04,
  /// MOB-05 and MON-04 publish a `phone` widget and no `pattern`, and they
  /// would otherwise lose the rule they have today.
  ///
  /// Which issue is raised is a message question. `IssueKind.badFormat` reads
  /// as "Phone number needs 11 digits" for everything that is not an email
  /// widget (`issue_l10n.dart`), which is true for the widgets that imply a
  /// format and a lie on anything else. So a pattern on some other widget
  /// borrows the property's own `description` and reports itself as
  /// [IssueKind.ruleUnsatisfied]. With no description there is no sentence the
  /// device can honestly show, so it lets the record queue and the server
  /// states the rule on push — better a late accurate message than an
  /// immediate wrong one.
  static void _addShapeIssue(
    FieldSpec field,
    FieldConstraints constraints,
    String value,
    void Function(IssueKind kind, [num? bound, String? message]) add,
  ) {
    final pattern = constraints.pattern;
    if (pattern == null) {
      if (_widgetFormatError(field.widget, value) != null) {
        add(IssueKind.badFormat);
      }
      return;
    }
    if (_compiled(pattern).hasMatch(value)) return;

    final widgetSpeaks =
        field.widget == FieldWidget.phone || field.widget == FieldWidget.email;
    if (widgetSpeaks) {
      add(IssueKind.badFormat);
      return;
    }
    final described = constraints.description;
    if (described != null && described.trim().isNotEmpty) {
      add(IssueKind.ruleUnsatisfied, null, described);
    }
  }

  /// Patterns are compiled once. `issues()` runs on every revalidation, and a
  /// `RegExp` per keystroke is waste the wizard would feel on a cheap handset.
  static final Map<String, RegExp> _patternCache = {};

  static RegExp _compiled(String pattern) =>
      _patternCache.putIfAbsent(pattern, () => RegExp(pattern));

  /// The format a widget implies, or null when it implies none — the rule for
  /// documents that publish no `pattern` of their own.
  ///
  /// The control has always shown these (`AppTextInput.phone` carries
  /// `Validators.ngPhone`), but the **gate** did not, so a half-typed number
  /// drew a red line and was queued anyway — and the server took `phone` as a
  /// plain CharField, so it arrived and stayed wrong. Both ends are closed
  /// now: the server validates the pattern it publishes, and this gates on it.
  /// Checked here instead of in the field so every shell agrees.
  /// M-MOB02-040 asks for exactly this on the screening wizard.
  static ValidationError? _widgetFormatError(FieldWidget widget, String value) =>
      switch (widget) {
        FieldWidget.phone => Validators.ngPhone(value),
        FieldWidget.email => Validators.email(value),
        _ => null,
      };

  bool _hasAnyAnswer(FieldSpec field, Map<String, dynamic> scope) {
    switch (field.widget) {
      case FieldWidget.group:
        final nested = _objectAt(scope, field.property);
        return field.children.any((c) => _hasAnyAnswer(c, nested));
      case FieldWidget.repeatableGroup:
        return _listAt(scope, field.property).isNotEmpty;
      case FieldWidget.geoCascade:
        return field.children.any((m) => !_isBlank(scope[m.property]));
      case FieldWidget.computed:
        // Not answerable, so nobody *types* one — but a computed field that has
        // been populated (a confirmed MOB-09 ranking, a filled REP-07 revisit
        // summary) is work that has visibly happened, and a section holding one
        // is not "Not started". Without this, a section whose only field is
        // computed could never progress past not-started at all.
        return !_isBlank(scope[field.property]);
      default:
        return field.isAnswerable && !_isBlank(scope[field.property]);
    }
  }

  /// Clears values whose field is hidden by its condition, at every level
  /// (contract §6: a hidden answer must not reach the server). Returns a new
  /// payload — the caller decides when to persist it (at submit).
  Map<String, dynamic> prune(Map<String, dynamic> payload) {
    final pruned = _deepCopy(payload);
    pruneInPlace(pruned);
    return pruned;
  }

  /// The same, mutating the payload it is given.
  ///
  /// Called on every write, not only at submit, and that is the point: until it
  /// was, a hidden answer sat in the draft until Submit and the **device's own
  /// gate read it**. REP-06 is where that stops being harmless — a worker who
  /// answers "Revisited: yes", fills the date, then changes to "no" leaves a
  /// revisit date behind, `REVISIT_FIELDS_WITHOUT_REVISIT` refuses the record, and
  /// the sentence explaining it is attached to a field the condition has just
  /// hidden. Refused, with nothing on screen to fix: the Section-H shape from
  /// Phase 7, arrived at from a different direction.
  ///
  /// Cheap enough for the write path — no copy, and a write already costs a
  /// database round-trip through `_persist`.
  void pruneInPlace(Map<String, dynamic> payload) {
    for (final section in doc.sections) {
      for (final field in section.fields) {
        _pruneField(field, payload);
      }
    }
  }

  void _pruneField(FieldSpec field, Map<String, dynamic> scope) {
    if (!isVisible(field.visibleWhen, scope)) {
      switch (field.widget) {
        case FieldWidget.geoCascade:
          for (final member in field.children) {
            scope.remove(member.property);
          }
        default:
          scope.remove(field.property);
      }
      return;
    }

    switch (field.widget) {
      case FieldWidget.group:
        final nested = scope[field.property];
        if (nested is Map<String, dynamic>) {
          for (final child in field.children) {
            _pruneField(child, nested);
          }
        }
      case FieldWidget.repeatableGroup:
        final items = scope[field.property];
        if (items is List) {
          for (final item in items) {
            if (item is! Map<String, dynamic>) continue;
            for (final child in field.children) {
              _pruneField(child, item);
            }
          }
        }
      default:
        break;
    }
  }

  static Map<String, dynamic> _objectAt(
    Map<String, dynamic> scope,
    String key,
  ) {
    final value = scope[key];
    return value is Map<String, dynamic> ? value : const {};
  }

  static List<dynamic> _listAt(Map<String, dynamic> scope, String key) {
    final value = scope[key];
    return value is List ? value : const [];
  }

  static bool _isBlank(Object? value) => switch (value) {
    null => true,
    final String s => s.trim().isEmpty,
    final List<dynamic> l => l.isEmpty,
    final Map<dynamic, dynamic> m => m.isEmpty,
    _ => false,
  };

  static Map<String, dynamic> _deepCopy(Map<String, dynamic> source) => {
    for (final entry in source.entries) entry.key: _copyValue(entry.value),
  };

  static Object? _copyValue(Object? value) => switch (value) {
    final Map<String, dynamic> m => _deepCopy(m),
    final List<dynamic> l => [for (final v in l) _copyValue(v)],
    _ => value,
  };
}
