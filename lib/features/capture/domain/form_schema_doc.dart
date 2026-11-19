/// Render plan for a published form schema — the whole of rendering
/// contract v1 (`docs/rendering-contract-v1.md` in the backend repo,
/// P-ADR-004, SAD §7.2).
///
/// A published document is two halves in one object: **JSON Schema** is
/// validation truth (types, `required`, bounds, enums) and the **`render`**
/// block is presentation truth (mode, sections, widgets, bilingual labels,
/// option sources, skip logic). This parser reads both and produces the
/// field tree the renderer walks — new tools become configuration, not code.
///
/// Two contract rules shape this file:
/// * §2 — a renderer **must refuse an unknown contract id** rather than
///   guess. [UnsupportedRenderContract] is that refusal; the screen asks the
///   worker to update the app instead of mis-rendering production data.
/// * §4 — an unknown *widget* from a future additive v1.x degrades: scalars
///   render as text, structured fields are skipped. Never crash capture.
library;

import 'visible_when.dart';

/// The only contract id this build renders (contract §2).
const kRenderingContract = 'rendering-v1';

/// Reference entities the device mirrors locally today. Others (stakeholder,
/// organization, health_facility, submission) arrive with their owning
/// phases; their pickers render as honest "available soon" tiles rather than
/// free text — submissions store ids, and typed prose would corrupt them.
const kMirroredEntities = {
  'state',
  'lga',
  'ward',
  'settlement',
  'community',
  // Phase 10: the inbox's `dip_schedule` stream mirrors approved plan days.
  'dip_day',
  // Phase 23: the inbox's `dip_plans` key mirrors plan headers, every status.
  'dip',
};

/// The reference cascade the design system folds into a single control.
const kGeoEntities = ['state', 'lga', 'ward', 'settlement'];

/// Thrown when a document is not `rendering-v1` (contract §2).
class UnsupportedRenderContract implements Exception {
  const UnsupportedRenderContract(this.found);

  /// The contract id the document declared, or null when it declared none.
  final String? found;

  @override
  String toString() =>
      'Unsupported rendering contract: ${found ?? '(none declared)'}';
}

enum RenderMode { wizard, sectioned, form, system }

/// Contract §4 widget vocabulary, plus one mobile-only composite.
enum FieldWidget {
  text,
  longText,
  integer,
  decimal,
  phone,
  email,
  date,
  dateTime,
  dateRange,
  selectOne,
  selectMulti,
  yesNo,
  geoPoint,
  photo,
  voiceNote,
  signature,
  reference,
  group,
  repeatableGroup,
  computed,

  /// Mobile-only: the state→LGA→ward→settlement reference quartet folded
  /// into one cascading picker (M-SYS-041 — one control, not four). Its
  /// [FieldSpec.children] are the four member reference fields, which stay
  /// top-level payload properties.
  geoCascade,
}

/// Widget-specific layout variant (contract §4 "Appearances").
enum Appearance {
  none,
  segmented,
  tiles,
  dropdown,
  cardList,
  stepPerItem,
  presetItems,

  /// `integer` as a two-button counter instead of a keypad — for counts made
  /// while standing in a doorway (REP-07's household tallies).
  stepper,

  /// `repeatable_group` as a swipe-advance sequence of auto-numbered cards
  /// (REP-07); renders as a card list until Phase 10 builds the sequence.
  counterSequence,

  /// `date_range` at month granularity — `YYYY-MM` (MOB-18's timeline). A
  /// transition roadmap plans in months and its grid renders two `month` inputs, so
  /// a day picker would invite a precision the plan does not carry.
  ///
  /// Also `date` at month granularity (REP-02's reporting month): one `YYYY-MM`
  /// value, not a range.
  month,

  /// `date_range` as one ISO week (REP-01's period). The control picks a week in
  /// one tap and writes its **Monday and Sunday as full dates**, so the stored
  /// payload is indistinguishable from an unadorned range — the server, the facts
  /// builders and the review screen never parse a `YYYY-Www`.
  week,
}

/// Keyboard hint (contract §3). The widget usually implies it; this only
/// overrides text-ish fields.
enum FieldKeyboard { text, numeric, phone, email }

enum OptionSourceKind { optionList, reference, inline }

/// A bilingual contract string. Hausa currently ships empty pending eHA
/// translation, so every read falls back per-label (contract §8, M-SYS-040).
class Bilingual {
  const Bilingual({this.en = '', this.ha = ''});

  factory Bilingual.parse(Object? raw) {
    if (raw is! Map) return const Bilingual();
    return Bilingual(
      en: raw['en'] as String? ?? '',
      ha: raw['ha'] as String? ?? '',
    );
  }

  final String en;
  final String ha;

  bool get isEmpty => en.isEmpty && ha.isEmpty;

  String resolve({required bool hausa}) =>
      hausa && ha.isNotEmpty ? ha : (en.isNotEmpty ? en : ha);
}

class InlineOption {
  const InlineOption({required this.code, required this.label});

  final String code;
  final Bilingual label;
}

/// Where a choice field's options come from (contract §5). Labels are never
/// duplicated into documents — codes resolve against synced reference data.
class OptionSource {
  const OptionSource({
    required this.kind,
    this.code,
    this.entity,
    this.parentField,
    this.tool,
    this.items = const [],
  });

  static OptionSource? parse(Object? raw) {
    if (raw is! Map) return null;
    return switch (raw['source']) {
      'option_list' => OptionSource(
        kind: OptionSourceKind.optionList,
        code: raw['code'] as String?,
      ),
      'reference' => OptionSource(
        kind: OptionSourceKind.reference,
        entity: raw['entity'] as String?,
        parentField: raw['parent_field'] as String?,
        tool: raw['tool'] as String?,
      ),
      'inline' => OptionSource(
        kind: OptionSourceKind.inline,
        items: [
          for (final i in (raw['items'] as List? ?? const []))
            if (i is Map && i['code'] is String)
              InlineOption(
                code: i['code'] as String,
                label: Bilingual.parse(i['label']),
              ),
        ],
      ),
      _ => null,
    };
  }

  final OptionSourceKind kind;

  /// `option_list` code in the synced refdata.
  final String? code;

  /// `reference` entity, e.g. `settlement`.
  final String? entity;

  /// `reference`: sibling field whose answer filters this one.
  final String? parentField;

  /// `reference` with `entity: submission`: the source tool code.
  final String? tool;

  final List<InlineOption> items;

  bool get isMirrored => switch (kind) {
        // `submission` is not a mirror of anything the server sent — it points
        // at a record captured on **this device**, which may never have been
        // pushed. MOB-10 links to the MOB-09 assessment it prioritizes, and
        // the field is only servable when the document names which tool's
        // submissions to offer; without that the picker would have to guess
        // and would list every capture on the handset.
        OptionSourceKind.reference when entity == 'submission' =>
          tool != null && tool!.isNotEmpty,
        OptionSourceKind.reference => kMirroredEntities.contains(entity),
        _ => true,
      };
}

/// Widget-scoped constraints (contract §7) merged with the JSON-Schema
/// bounds that are the actual validation truth.
class FieldConstraints {
  const FieldConstraints({
    this.min,
    this.max,
    this.maxLength,
    this.minLength,
    this.pattern,
    this.description,
    this.accuracyM,
    this.maxSeconds,
    this.maxField,
  });

  static const none = FieldConstraints();

  /// [render] is the field's `constraints` block, [node] its JSON-Schema
  /// node. The schema wins where both speak — it is what the server enforces.
  factory FieldConstraints.merge(
    Map<String, dynamic> render,
    Map<String, dynamic> node,
  ) {
    num? pick(Object? schema, Object? hint) =>
        (schema as num?) ?? (hint as num?);
    return FieldConstraints(
      min: pick(node['minimum'], render['min']),
      max: pick(node['maximum'], render['max']),
      maxLength: pick(node['maxLength'], render['max_length'])?.toInt(),
      minLength: (node['minLength'] as num?)?.toInt(),
      pattern: node['pattern'] as String?,
      description: node['description'] as String?,
      accuracyM: (render['accuracy_m'] as num?)?.toInt(),
      maxSeconds: (render['max_seconds'] as num?)?.toInt(),
      maxField: render['max_field'] as String?,
    );
  }

  final num? min;
  final num? max;
  final int? maxLength;
  final int? minLength;

  /// JSON-Schema `pattern` (ECMA-262), when the document publishes one — the
  /// shape rule, straight from the contract. Kept as the source string rather
  /// than a compiled `RegExp` so this class stays const-constructible; the
  /// validator compiles it once and memoizes.
  ///
  /// The render half has no equivalent: `constraints` covers min/max/
  /// max_length/accuracy_m/max_seconds and nothing about shape (widget matrix
  /// §4). So a shape rule can only ever come from here.
  final String? pattern;

  /// The property's own `description` — the rule in the author's words, which
  /// the server also returns as its rejection message. It rides next to
  /// [pattern] because that is the only thing it is used for here: a widget
  /// with no format line of its own borrows this sentence rather than showing
  /// a message about phone numbers. English-only, so it is a fallback for
  /// widgets the l10n does not already cover, never a replacement for one.
  final String? description;

  /// geo_point: accept threshold in metres (default 50, contract §7).
  final int? accuracyM;

  /// voice_note cap in seconds.
  final int? maxSeconds;

  /// integer/decimal: the id of a **sibling** field whose current value caps this
  /// one (contract §7, phase 47) — REP-07 v2's `children_immunized` may not exceed
  /// the same card's `children_u5`. The stepper stops at the source; the
  /// cross-check still refuses the record at submit if the cap was worked around.
  final String? maxField;
}

/// One rendered field. Groups and repeatables carry [children]; the geo
/// cascade carries its four member fields there too.
class FieldSpec {
  const FieldSpec({
    required this.id,
    required this.property,
    required this.widget,
    required this.required,
    this.appearance = Appearance.none,
    this.label = const Bilingual(),
    this.help = const Bilingual(),
    this.pictogram,
    this.voiceHelp,
    this.keyboard = FieldKeyboard.text,
    this.options,
    this.enumCodes = const [],
    this.constraints = FieldConstraints.none,
    this.visibleWhen,
    this.children = const [],
    this.itemLabelField,
    this.rule,
    this.minItems,
    this.jsonType,
    this.hiddenByTool = false,
    this.groupThousands = false,
  });

  /// Render-layer id — the scope key skip logic references.
  final String id;

  /// JSON-Schema property this field writes to (contract §3 `property`:
  /// several groups may share one object property, as MOB-09's A–G do).
  final String property;

  final FieldWidget widget;
  final Appearance appearance;
  final bool required;
  final Bilingual label;
  final Bilingual help;
  final String? pictogram;
  final String? voiceHelp;
  final FieldKeyboard keyboard;
  final OptionSource? options;

  /// Option codes from the JSON-Schema `enum` — the validation truth for
  /// which codes may be stored (labels come from [options]).
  final List<String> enumCodes;

  final FieldConstraints constraints;
  final Condition? visibleWhen;
  /// Set by a **tool** through `adapt`, never by the document: this answer
  /// belongs to something other than the worker, so the field is not rendered.
  ///
  /// Named apart from [FormSchemaDoc.hidden] on purpose — that is the document's
  /// own `render.hidden` list (contract §2), filtered out at parse time and gone
  /// before any of this runs. This one arrives later, from code, and is therefore
  /// the only kind a tool can decide. Also distinct from `visible_when` (skip
  /// logic driven by other answers) and from [isAnswerable] (a widget this build
  /// cannot render yet).
  /// The case it exists for is REP-07: state/LGA/ward/settlement/team are the
  /// DIP plan's, re-derived server-side on approval (§7.4 note a), so a text box
  /// inviting a worker to type over them is an invitation to be overwritten.
  /// The value is still written to the payload — from the plan — and shown
  /// read-only beside the day that determines it.
  ///
  /// A **rendering** decision only: a hidden field is still validated, so a tool
  /// cannot use this to smuggle a required answer past the gate.
  final bool hiddenByTool;

  /// Set by a **tool** through `adapt` (Phase 27): show this integer with thousands
  /// separators as it is typed (`1,250,000`). Per tool, not global — a year or a
  /// house number with a comma in it would be wrong, so REP-05 turns it on for its
  /// amounts and counts and nothing else does. Rendering only: the stored answer is
  /// the plain integer.
  final bool groupThousands;

  final List<FieldSpec> children;

  /// repeatable_group: the child field whose answer titles each card.
  final String? itemLabelField;

  /// computed: the shared rule id that fills this field on device.
  final String? rule;

  final int? minItems;

  /// JSON-Schema `type` — distinguishes a boolean yes_no from an enum one.
  final String? jsonType;

  /// True when [children] live *inside* this field's payload property
  /// (object for a group, array of objects for a repeatable). The geo
  /// cascade's children stay top-level, so it answers false.
  bool get childrenAreNested =>
      widget == FieldWidget.group || widget == FieldWidget.repeatableGroup;

  bool get isRepeatable => widget == FieldWidget.repeatableGroup;

  /// Whether a worker can answer this field in this build.
  ///
  /// False for read-only `computed` fields (a shared rule fills them) and
  /// for widgets this build cannot capture: photo / voice_note / signature,
  /// `date_range` (reserved, no tool uses it), and `reference` pickers over
  /// entities the device does not mirror yet. Such a field renders an honest
  /// tile and never blocks Submit — a dead-end form is worse than a partial
  /// one, and wiring the real renderer later is a registry swap.
  ///
  /// **The three media widgets are not simply "a later phase", and the note
  /// that said so was misleading.** No published document uses any of them, so
  /// there is nothing for a renderer to render; the server rejects audio
  /// outright (`MediaKind` has no AUDIO); and a sync record has no media key,
  /// so an answer cannot carry a media id at all (contract §7.7). Those are
  /// three cross-repo gates, not mobile work waiting its turn — the full
  /// hand-over is `docs/FUTURE_VOICE_NOTES.md`, which covers `photo` and
  /// `signature` too. Voice notes were dropped from Phase 11 on 2026-08-03.
  ///
  /// MON-04's camera path is **not** the `photo` widget: it is an evidence
  /// path that happens to use a camera, and it ships.
  ///
  /// `geo_point` is answerable as of Phase 4.2, but a missing fix never
  /// blocks either (M-SYS-030) — see `FormValidator`.
  bool get isAnswerable => switch (widget) {
    FieldWidget.photo ||
    FieldWidget.voiceNote ||
    FieldWidget.signature ||
    FieldWidget.computed => false,
    FieldWidget.reference => options?.isMirrored ?? false,
    _ => true,
  };

  /// Properties this field (and its top-level members) covers — the
  /// conformance check mirrors the backend's coverage rule (contract §3).
  Iterable<String> get coveredProperties => widget == FieldWidget.geoCascade
      ? children.map((c) => c.property)
      : [property];

  /// This field with a different label, for a `CaptureAugmentation` whose
  /// wording depends on other answers (MOB-05's reason prompt).
  ///
  /// [text] is already localized — it comes from the app's own ARB rather
  /// than from the document, so both languages get the same string and the
  /// bilingual resolve below is a no-op.
  FieldSpec withLabelText(String text) => FieldSpec(
        id: id,
        property: property,
        widget: widget,
        required: required,
        appearance: appearance,
        label: Bilingual(en: text, ha: text),
        help: help,
        pictogram: pictogram,
        voiceHelp: voiceHelp,
        keyboard: keyboard,
        options: options,
        enumCodes: enumCodes,
        constraints: constraints,
        visibleWhen: visibleWhen,
        children: children,
        itemLabelField: itemLabelField,
        rule: rule,
        minItems: minItems,
        jsonType: jsonType,
        hiddenByTool: hiddenByTool,
        groupThousands: groupThousands,
      );

  /// The same field, not rendered — a tool's statement that this answer belongs
  /// to something other than the worker. See [hiddenByTool].
  FieldSpec asHiddenByTool() => FieldSpec(
        id: id,
        property: property,
        widget: widget,
        required: required,
        appearance: appearance,
        label: label,
        help: help,
        pictogram: pictogram,
        voiceHelp: voiceHelp,
        keyboard: keyboard,
        options: options,
        enumCodes: enumCodes,
        constraints: constraints,
        visibleWhen: visibleWhen,
        children: children,
        itemLabelField: itemLabelField,
        rule: rule,
        minItems: minItems,
        jsonType: jsonType,
        hiddenByTool: true,
        groupThousands: groupThousands,
      );

  /// The same field, its digits grouped with commas as typed. See [groupThousands].
  FieldSpec asGroupedByTool() => FieldSpec(
        id: id,
        property: property,
        widget: widget,
        required: required,
        appearance: appearance,
        label: label,
        help: help,
        pictogram: pictogram,
        voiceHelp: voiceHelp,
        keyboard: keyboard,
        options: options,
        enumCodes: enumCodes,
        constraints: constraints,
        visibleWhen: visibleWhen,
        children: children,
        itemLabelField: itemLabelField,
        rule: rule,
        minItems: minItems,
        jsonType: jsonType,
        hiddenByTool: hiddenByTool,
        groupThousands: true,
      );

  String labelFor({required bool hausa}) {
    final resolved = label.resolve(hausa: hausa);
    if (resolved.isNotEmpty) return resolved;
    final words = id.replaceAll('_', ' ').trim();
    return words.isEmpty ? id : words[0].toUpperCase() + words.substring(1);
  }

  String? helpFor({required bool hausa}) {
    final resolved = help.resolve(hausa: hausa);
    return resolved.isEmpty ? null : resolved;
  }
}

class SectionSpec {
  const SectionSpec({
    required this.id,
    required this.label,
    required this.fields,
    this.pictogram,
    this.voiceHelp,
  });

  final String id;
  final Bilingual label;
  final String? pictogram;
  final String? voiceHelp;
  final List<FieldSpec> fields;

  String labelFor({required bool hausa}) => label.resolve(hausa: hausa);
}

class FormSchemaDoc {
  const FormSchemaDoc({
    required this.title,
    required this.mode,
    required this.sections,
    required this.hidden,
    this.tool,
  });

  final Bilingual title;
  final RenderMode mode;
  final List<SectionSpec> sections;

  /// Properties deliberately not human-rendered (contract §2).
  final Set<String> hidden;

  /// Display tool code, e.g. `MOB-02`.
  final String? tool;

  /// Machine-composed documents are never rendered (contract §2).
  bool get isSystem => mode == RenderMode.system;

  List<FieldSpec> get fields => [for (final s in sections) ...s.fields];

  /// Whether any field is filled by a shared rule (`computed`) — what tells
  /// the renderer to resolve the rule registry and the scoring weight-set,
  /// which most documents never need.
  /// Whether any field, at any depth, is `computed`.
  ///
  /// Recursive since phase 19: REP-05's GESI total is a `computed` child of a
  /// `group`, and a top-level scan left it an honest-but-useless tile because the
  /// renderer skips loading rules for a document it believes has none.
  bool get hasComputedFields => _anyComputed(fields);

  static bool _anyComputed(List<FieldSpec> specs) => specs.any(
      (f) => f.widget == FieldWidget.computed || _anyComputed(f.children));

  String titleFor({required bool hausa}) => title.resolve(hausa: hausa);

  /// Every property the render block covers, mirroring the backend's
  /// coverage counter (top-level fields only, `property ?? id`).
  Iterable<String> get coveredProperties =>
      [for (final f in fields) ...f.coveredProperties];

  /// Parses a published document.
  ///
  /// Throws [UnsupportedRenderContract] when the document declares no
  /// `render` block or an id this build does not implement (contract §2).
  static FormSchemaDoc parse(Map<String, dynamic> document) {
    final render = document['render'];
    if (render is! Map<String, dynamic>) {
      throw const UnsupportedRenderContract(null);
    }
    final contract = render['contract'] as String?;
    if (contract != kRenderingContract) {
      throw UnsupportedRenderContract(contract);
    }

    final mode = switch (render['mode']) {
      'wizard' => RenderMode.wizard,
      'sectioned' => RenderMode.sectioned,
      'system' => RenderMode.system,
      _ => RenderMode.form,
    };
    final properties =
        document['properties'] as Map<String, dynamic>? ?? const {};
    final required =
        ((document['required'] as List?) ?? const []).cast<String>().toSet();
    final hidden =
        ((render['hidden'] as List?) ?? const []).cast<String>().toSet();

    final sections = <SectionSpec>[];
    for (final raw in ((render['sections'] as List?) ?? const [])) {
      if (raw is! Map<String, dynamic>) continue;
      final section = _section(raw, properties, required, hidden);
      if (section.fields.isNotEmpty) sections.add(section);
    }

    return FormSchemaDoc(
      title: Bilingual.parse(render['title']),
      mode: mode,
      sections: sections,
      hidden: hidden,
      tool: render['tool'] as String?,
    );
  }

  static SectionSpec _section(
    Map<String, dynamic> raw,
    Map<String, dynamic> properties,
    Set<String> required,
    Set<String> hidden,
  ) {
    final fields = <FieldSpec>[];
    for (final f in ((raw['fields'] as List?) ?? const [])) {
      if (f is! Map<String, dynamic>) continue;
      if (hidden.contains(f['property'] ?? f['id'])) continue;
      final spec = _field(f, properties, required);
      if (spec != null) fields.add(spec);
    }

    return SectionSpec(
      id: raw['id'] as String? ?? '',
      label: Bilingual.parse(raw['label']),
      pictogram: raw['pictogram'] as String?,
      voiceHelp: raw['voice_help'] as String?,
      fields: _foldGeoCascade(fields),
    );
  }

  /// Replaces a complete state→LGA→ward→settlement reference quartet with
  /// one cascading picker, at the position of its first member.
  static List<FieldSpec> _foldGeoCascade(List<FieldSpec> fields) {
    final members = <String, FieldSpec>{};
    for (final f in fields) {
      final entity = f.options?.entity;
      if (f.widget == FieldWidget.reference &&
          entity != null &&
          kGeoEntities.contains(entity) &&
          !members.containsKey(entity)) {
        members[entity] = f;
      }
    }
    if (!kGeoEntities.every(members.containsKey)) return fields;

    final ordered = [for (final e in kGeoEntities) members[e]!];
    final cascade = FieldSpec(
      id: '__geo__',
      property: ordered.first.property,
      widget: FieldWidget.geoCascade,
      required: ordered.any((m) => m.required),
      children: ordered,
    );

    final folded = <FieldSpec>[];
    for (final f in fields) {
      if (!ordered.contains(f)) {
        folded.add(f);
      } else if (identical(f, ordered.first)) {
        folded.add(cascade);
      }
    }
    return folded;
  }

  /// Parses one field entry against its scope's JSON-Schema properties.
  /// Returns null when the field must be skipped (structured unknown
  /// widget, or a malformed entry) — contract §4 degradation.
  static FieldSpec? _field(
    Map<String, dynamic> raw,
    Map<String, dynamic> properties,
    Set<String> required,
  ) {
    final id = raw['id'] as String?;
    if (id == null) return null;
    final property = raw['property'] as String? ?? id;
    final node = properties[property] as Map<String, dynamic>? ?? const {};
    final hasChildren = raw['fields'] is List;

    final widget = _widget(raw['widget'] as String?, hasChildren: hasChildren);
    if (widget == null) return null; // structured unknown → skipped

    final items = node['items'] as Map<String, dynamic>?;
    final enumCodes =
        ((node['enum'] ?? items?['enum']) as List?)?.cast<String>() ??
        const <String>[];

    // Children are validated by the schema node they live in: a group's
    // object property, a repeatable's array item schema.
    final childScope = switch (widget) {
      FieldWidget.group => node,
      FieldWidget.repeatableGroup => items ?? const {},
      _ => const <String, dynamic>{},
    };
    final children = <FieldSpec>[];
    if (widget == FieldWidget.group || widget == FieldWidget.repeatableGroup) {
      final childProps =
          childScope['properties'] as Map<String, dynamic>? ?? const {};
      final childRequired = ((childScope['required'] as List?) ?? const [])
          .cast<String>()
          .toSet();
      for (final c in ((raw['fields'] as List?) ?? const [])) {
        if (c is! Map<String, dynamic>) continue;
        final spec = _field(c, childProps, childRequired);
        if (spec != null) children.add(spec);
      }
    }

    final minItems = (node['minItems'] as num?)?.toInt();

    return FieldSpec(
      id: id,
      property: property,
      widget: widget,
      appearance: _appearance(raw['appearance'] as String?),
      required: required.contains(property) || (minItems ?? 0) > 0,
      label: Bilingual.parse(raw['label']),
      help: Bilingual.parse(raw['help']),
      pictogram: raw['pictogram'] as String?,
      voiceHelp: raw['voice_help'] as String?,
      keyboard: _keyboard(raw['keyboard'] as String?),
      options: OptionSource.parse(raw['options']),
      enumCodes: enumCodes,
      constraints: FieldConstraints.merge(
        raw['constraints'] as Map<String, dynamic>? ?? const {},
        node,
      ),
      visibleWhen: Condition.parse(raw['visible_when']),
      children: children,
      itemLabelField: raw['item_label_field'] as String?,
      rule: raw['rule'] as String?,
      minItems: minItems,
      jsonType: _jsonType(node['type']),
    );
  }

  /// JSON Schema allows a type union (`["string","null"]`); the meaningful
  /// member is the non-null one.
  static String? _jsonType(Object? raw) => switch (raw) {
    final String s => s,
    final List<dynamic> l => l.cast<String?>().firstWhere(
      (t) => t != null && t != 'null',
      orElse: () => null,
    ),
    _ => null,
  };

  /// Contract §4 vocabulary. An unrecognised widget degrades to text when
  /// scalar; null asks the caller to skip it (structured).
  static FieldWidget? _widget(String? name, {required bool hasChildren}) =>
      switch (name) {
        'text' => FieldWidget.text,
        'longtext' => FieldWidget.longText,
        'integer' => FieldWidget.integer,
        'decimal' => FieldWidget.decimal,
        'phone' => FieldWidget.phone,
        'email' => FieldWidget.email,
        'date' => FieldWidget.date,
        'datetime' => FieldWidget.dateTime,
        'date_range' => FieldWidget.dateRange,
        'select_one' => FieldWidget.selectOne,
        'select_multi' => FieldWidget.selectMulti,
        'yes_no' => FieldWidget.yesNo,
        'geo_point' => FieldWidget.geoPoint,
        'photo' => FieldWidget.photo,
        'voice_note' => FieldWidget.voiceNote,
        'signature' => FieldWidget.signature,
        'reference' => FieldWidget.reference,
        'group' => FieldWidget.group,
        'repeatable_group' => FieldWidget.repeatableGroup,
        'computed' => FieldWidget.computed,
        _ => hasChildren ? null : FieldWidget.text,
      };

  static Appearance _appearance(String? name) => switch (name) {
    'segmented' => Appearance.segmented,
    'tiles' => Appearance.tiles,
    'dropdown' => Appearance.dropdown,
    'card_list' => Appearance.cardList,
    'step_per_item' => Appearance.stepPerItem,
    'preset_items' => Appearance.presetItems,
    'stepper' => Appearance.stepper,
    'counter_sequence' => Appearance.counterSequence,
    'month' => Appearance.month,
    'week' => Appearance.week,
    _ => Appearance.none,
  };

  static FieldKeyboard _keyboard(String? name) => switch (name) {
    'numeric' => FieldKeyboard.numeric,
    'phone' => FieldKeyboard.phone,
    'email' => FieldKeyboard.email,
    _ => FieldKeyboard.text,
  };
}
