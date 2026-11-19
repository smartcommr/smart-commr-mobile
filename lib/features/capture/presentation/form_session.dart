import 'package:flutter/foundation.dart';

import '../../../core/data/geo_repository.dart';
import '../../../core/services/location_service.dart';
import '../../../core/services/scoring_service.dart';
import '../../../core/widgets/fields/geo_picker_field.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../data/draft_repository.dart';
import '../data/option_catalog.dart';
import '../data/reference_repository.dart';
import '../domain/form_schema_doc.dart';
import '../domain/form_validation.dart';
import 'capture_augmentation.dart';
import 'computed_rule.dart';

/// The live state of one capture: the draft's payload, the answers' scopes,
/// and the autosave that makes a kill survivable (M-SYS-021).
///
/// Every write lands in the encrypted `submissions` row **before** anything
/// else happens — no debounce, no batching. A keystroke costs one small
/// UPDATE; a lost answer costs a field visit.
///
/// The Section Hub, the wizard and the flat form are three views over this
/// one session, so a section edited in one place is complete in the others.
class FormSession extends ChangeNotifier {
  FormSession({
    required this.doc,
    required this.draftId,
    required this.payload,
    required this.drafts,
    required this.catalog,
    required this.references,
    required this.locations,
    required this.projectId,
    this.toolCode = '',
    this.serverErrors = const {},
    this.augmentations = const [],
    this.computedRules = const [],
    this.weightSet = WeightSet.v1,
  }) : validator = FormValidator(doc);

  final FormSchemaDoc doc;
  final String draftId;

  /// The published schema code (`mob05_stakeholder`) — what the submission
  /// row stores, and what the seams register against.
  final String toolCode;

  /// Field-level errors the **server** returned when it refused this record
  /// (§7.4), keyed by the payload path it named — `households/22/children_immunized`.
  ///
  /// Carried on the session rather than looked up per field because a rejection is
  /// a fact about the whole record, decided once when the draft opened. Empty for
  /// a record that has never been refused, which is almost all of them.
  final Map<String, String> serverErrors;

  /// Tool-specific render-time behaviour, already filtered to this tool
  /// (see [CaptureAugmentation]). Empty for every tool that needs none,
  /// which is most of them.
  final List<CaptureAugmentation> augmentations;

  /// Shared rules behind this document's `computed` fields, resolved from the
  /// ids the document names (see [ComputedRule]). Empty for every tool with
  /// no computed field, which is most of them.
  final List<ComputedRule> computedRules;

  /// The versioned scoring weight-set this capture is scored under, resolved
  /// once when the draft opens. Held for the life of the form on purpose: an
  /// assessment keeps the numbers it was scored under, so a reference pull
  /// mid-capture must not re-score what the worker is looking at
  /// (M-MOB09-020).
  final WeightSet weightSet;

  /// The draft payload, shaped exactly as the JSON Schema describes it —
  /// this is what the outbox pushes.
  final Map<String, dynamic> payload;

  final DraftRepository drafts;
  final OptionCatalog catalog;
  final ReferenceRepository references;

  /// Position fixes for `geo_point` capture (M-SYS-030).
  final LocationService locations;

  /// The project the **draft** carries — the one this record will be filed
  /// under — and never whichever project the chip happens to show now. Every
  /// `reference` picker scopes to it, so the options a worker is offered are
  /// always the options their record can legally name.
  final String? projectId;
  final FormValidator validator;

  /// Validation messages stay quiet until the worker tries to move on —
  /// a form that scolds while you type is a form people avoid.
  var _showErrors = false;
  bool get showErrors => _showErrors;

  void revealErrors() {
    if (_showErrors) return;
    _showErrors = true;
    notifyListeners();
  }

  // ------------------------------------------------------------- validation

  /// Every reason Submit is blocked: the schema's, plus the requirements a
  /// `computed` field's rule carries that no schema can state.
  ///
  /// The three shells all gate here rather than on [validator] directly, so a
  /// rule cannot be enforced in one shell and forgotten in another — MOB-09 is
  /// `sectioned` today and a document may switch mode on any republish.
  List<FieldIssue> issues(AppLocalizations l10n) => [
        for (final section in doc.sections) ...issuesIn(section, l10n),
      ];

  /// The same, within one section — what a Hub tile counts and a wizard step
  /// gates on.
  List<FieldIssue> issuesIn(SectionSpec section, AppLocalizations l10n) => [
        ...validator.issuesIn(section, payload),
        ...ruleIssuesIn(section, l10n),
        ...toolIssuesIn(section, l10n),
        ...serverIssuesIn(section),
      ];

  bool isSubmittable(AppLocalizations l10n) => issues(l10n).isEmpty;

  int missingCount(SectionSpec section, AppLocalizations l10n) =>
      issuesIn(section, l10n).length;

  /// Finished, not merely uncomplaining — see [FormValidator.isComplete] for
  /// why "no issues" is not the test. The guard is repeated here rather than
  /// delegated because this override widens *issues* (rule, tool and server
  /// issues the validator cannot see), not the definition of done.
  bool isComplete(SectionSpec section, AppLocalizations l10n) =>
      issuesIn(section, l10n).isEmpty &&
      (validator.hasObligations(section, ruleHandled: _ruleHandled) ||
          isStarted(section, l10n));

  /// Whether this build implements the rule a `computed` field names — a rule it
  /// does not implement can raise no blocker and so demands nothing.
  bool _ruleHandled(FieldSpec field) => ruleFor(field) != null;

  /// Whether the Hub should show this section's outstanding count rather than
  /// "Not started".
  ///
  /// A section can hold work that is not *answering* anything — MOB-09's
  /// Section H asks the worker to read a derived ranking and confirm it, and
  /// its only other field is hidden until they override. Left to
  /// `FormValidator.isStarted`, which looks for answers, such a section reads
  /// "Not started" for ever while quietly refusing Submit: the worker is told
  /// no, and the one screen that could tell them why claims there is nothing
  /// there. A pending rule counts as work in progress.
  bool isStarted(SectionSpec section, AppLocalizations l10n) =>
      validator.isStarted(section, payload) ||
      ruleIssuesIn(section, l10n).isNotEmpty;

  /// Rule-raised issues against the `computed` fields of one section.
  List<FieldIssue> ruleIssuesIn(SectionSpec section, AppLocalizations l10n) {
    if (computedRules.isEmpty) return const [];
    final found = <FieldIssue>[];
    for (final field in section.fields) {
      if (field.widget != FieldWidget.computed) continue;
      final rule = ruleFor(field);
      final blocker = rule?.blocker(field, this, l10n);
      if (blocker == null) continue;
      found.add(FieldIssue(
        field: field,
        sectionId: section.id,
        kind: IssueKind.ruleUnsatisfied,
        message: blocker,
      ));
    }
    return found;
  }

  /// Issues raised by this tool's own rules (see [CaptureAugmentation.blocks]).
  ///
  /// Walks nested scopes as well as the top level, so a rule about a field
  /// inside a group or a repeatable card gates like any other. A rule that
  /// returned text nobody counted would be the worst of both worlds: a refusal
  /// with no reason on screen, which is precisely the Section-H bug Phase 7
  /// fixed.
  List<FieldIssue> toolIssuesIn(SectionSpec section, AppLocalizations l10n) {
    if (augmentations.isEmpty) return const [];
    final found = <FieldIssue>[];

    void visit(FieldSpec field, Map<String, dynamic> scope, int? itemIndex) {
      switch (field.widget) {
        case FieldWidget.group:
          final nested = scope[field.property];
          if (nested is Map<String, dynamic>) {
            for (final child in field.children) {
              visit(child, nested, itemIndex);
            }
          }
        case FieldWidget.repeatableGroup:
          final items = itemsOf(scope, field);
          for (var i = 0; i < items.length; i++) {
            for (final child in field.children) {
              visit(child, items[i], i);
            }
          }
        default:
          break;
      }
      for (final augmentation in augmentations) {
        final blocker = augmentation.blocks(field, scope, l10n);
        if (blocker == null) continue;
        found.add(FieldIssue(
          field: field,
          sectionId: section.id,
          kind: IssueKind.ruleUnsatisfied,
          itemIndex: itemIndex,
          message: blocker,
        ));
      }
    }

    for (final field in section.fields) {
      visit(field, payload, null);
    }
    return found;
  }

  /// The server's own refusal, put back on the field it named (BUILD_PLAN 10.8).
  ///
  /// **Why this exists even though the device checks the same rules.** A record
  /// that reaches the server and comes back `rejected` was, by definition, one the
  /// device let through — a schema this build does not know, a rule only the server
  /// has, or a drift in the shared cross-checks (which `PushService` reports as a
  /// bug rather than swallowing). Whatever the cause, the worker is reopening a
  /// finished record and needs to be shown *where*, not handed a list of paths.
  ///
  /// Matched on the **full path**, built as the walk descends, rather than on the
  /// property name plus an index: `children_immunized` occurs in two tools and
  /// under two containers, and a property-only match would put a household's error
  /// on a vaccine row.
  ///
  /// These block Submit like any other issue. That is the point of fix-and-resubmit
  /// — the record must not go back with the same fault — and it is safe because
  /// they are cleared when the record is re-queued rather than re-derived here.
  List<FieldIssue> serverIssuesIn(SectionSpec section) {
    if (serverErrors.isEmpty) return const [];
    final found = <FieldIssue>[];

    void visit(
      FieldSpec field,
      Map<String, dynamic> scope,
      String prefix,
      int? itemIndex,
    ) {
      final path = prefix.isEmpty
          ? field.property
          : '$prefix/${field.property}';
      switch (field.widget) {
        case FieldWidget.group:
          final nested = scope[field.property];
          if (nested is Map<String, dynamic>) {
            for (final child in field.children) {
              visit(child, nested, path, itemIndex);
            }
          }
        case FieldWidget.repeatableGroup:
          final items = itemsOf(scope, field);
          for (var i = 0; i < items.length; i++) {
            for (final child in field.children) {
              visit(child, items[i], '$path/$i', i);
            }
          }
        default:
          break;
      }
      final message = serverErrors[path];
      if (message != null) {
        found.add(FieldIssue(
          field: field,
          sectionId: section.id,
          kind: IssueKind.ruleUnsatisfied,
          itemIndex: itemIndex,
          message: message,
        ));
      }
    }

    for (final field in section.fields) {
      visit(field, payload, '', null);
    }
    return found;
  }

  /// The server's messages for one item of a repeatable, for the card to show.
  ///
  /// A card knows its field and its index but not its payload path, and the path
  /// is what a server error is keyed by — so the prefix is built here. Correct for
  /// a repeatable at the top of its section, which is what both campaign tools
  /// use; a nested one would need the walk in [serverIssuesIn], and there is no
  /// document with one.
  List<String> serverMessagesForItem(FieldSpec repeatable, int index) {
    if (serverErrors.isEmpty) return const [];
    final prefix = '${repeatable.property}/$index/';
    return [
      for (final entry in serverErrors.entries)
        if (entry.key.startsWith(prefix)) entry.value,
    ];
  }

  /// The values this tool offers for a field right now (see
  /// [CaptureAugmentation.suggest]) — read at build time by the field.
  List<FieldSuggestion> suggestionsFor(
    FieldSpec field,
    Map<String, dynamic> scope,
    AppLocalizations l10n,
  ) => [
        for (final augmentation in augmentations)
          ...augmentation.suggest(field, this, scope, l10n),
      ];

  /// The rule behind one `computed` field, or null when this build does not
  /// know the id the document names (an honest read-only tile, never a guess).
  ComputedRule? ruleFor(FieldSpec field) {
    final id = field.rule;
    if (id == null || id.isEmpty) return null;
    for (final rule in computedRules) {
      if (rule.handles(id)) return rule;
    }
    return null;
  }

  // ---------------------------------------------------------------- answers

  Object? valueOf(FieldSpec field, Map<String, dynamic> scope) =>
      scope[field.property];

  /// Writes one answer and autosaves.
  ///
  /// [silent] suppresses the rebuild while a text field is being typed into —
  /// it owns its controller, and a keystroke-rate rebuild would fight the
  /// cursor on numeric input. Once errors are on screen the rebuild happens
  /// anyway, so a message clears as soon as the answer arrives.
  void write(
    Map<String, dynamic> scope,
    FieldSpec field,
    Object? value, {
    bool silent = false,
  }) {
    if (value == null || (value is String && value.isEmpty)) {
      scope.remove(field.property);
    } else {
      scope[field.property] = value;
    }
    // An answer that hides another answer must clear it, here and not at submit
    // (contract §6). See `FormValidator.pruneInPlace` for why the timing matters:
    // the device's own gate reads this payload, so a value left behind by a
    // condition is a refusal whose explanation sits on an invisible field.
    validator.pruneInPlace(payload);
    _persist();
    if (!silent || _showErrors) notifyListeners();
  }

  /// Rebuilds the views without changing an answer — used when returning
  /// from a section or card screen, where silent writes may have happened.
  void touch() => notifyListeners();

  /// Tells the tool's augmentations that a section is finished (see
  /// [CaptureAugmentation.onSectionComplete]). Called at the moment the worker
  /// moves on, never from `build`.
  ///
  /// **One caller, on purpose: the `wizard` shell.** `sectioned` mode has no
  /// moment that means "finished and moving on" — the worker leaves a section by
  /// BACK and may reopen it any number of times — so it does not call this at
  /// all. That limit is documented at [CaptureAugmentation.onSectionComplete]
  /// and pinned by a test; read it before adding a second caller.
  void sectionComplete(SectionSpec section) {
    if (augmentations.isEmpty) return;
    for (final augmentation in augmentations) {
      augmentation.onSectionComplete(section, this);
    }
    notifyListeners();
  }

  /// The nested object a group's children write into, created on demand so
  /// an untouched group never adds an empty object to the payload.
  Map<String, dynamic> groupScope(
    Map<String, dynamic> parent,
    FieldSpec group,
  ) {
    final existing = parent[group.property];
    if (existing is Map<String, dynamic>) return existing;
    final created = <String, dynamic>{};
    parent[group.property] = created;
    return created;
  }

  // ------------------------------------------------------------ repeatables

  List<Map<String, dynamic>> itemsOf(
    Map<String, dynamic> scope,
    FieldSpec field,
  ) {
    final raw = scope[field.property];
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map<String, dynamic>) item,
    ];
  }

  void addItem(
    Map<String, dynamic> scope,
    FieldSpec field,
    Map<String, dynamic> item,
  ) {
    final list = (scope[field.property] as List?)?.toList() ?? <dynamic>[];
    list.add(item);
    scope[field.property] = list;
    _persist();
    notifyListeners();
  }

  void replaceItem(
    Map<String, dynamic> scope,
    FieldSpec field,
    int index,
    Map<String, dynamic> item,
  ) {
    final list = (scope[field.property] as List?)?.toList();
    if (list == null || index < 0 || index >= list.length) return;
    list[index] = item;
    scope[field.property] = list;
    _persist();
    notifyListeners();
  }

  void removeItem(Map<String, dynamic> scope, FieldSpec field, int index) {
    final list = (scope[field.property] as List?)?.toList();
    if (list == null || index < 0 || index >= list.length) return;
    list.removeAt(index);
    if (list.isEmpty) {
      scope.remove(field.property);
    } else {
      scope[field.property] = list;
    }
    _persist();
    notifyListeners();
  }

  /// Seeds a `preset_items` repeatable with one row per option code
  /// (contract §4 — MON-02's 13 focus areas arrive pre-created, the worker
  /// fills them in rather than adding them).
  void seedPresetItems(
    Map<String, dynamic> scope,
    FieldSpec field, {
    required bool hausa,
  }) {
    if (field.appearance != Appearance.presetItems) return;
    if (itemsOf(scope, field).isNotEmpty) return;
    final labelField = field.itemLabelField;
    final choices = catalog.itemsOf(field.options?.code, hausa: hausa);
    if (labelField == null || choices.isEmpty) return;
    scope[field.property] = [
      for (final choice in choices) <String, dynamic>{labelField: choice.code},
    ];
    _persist();
  }

  // ------------------------------------------------------- reference labels

  final Map<String, String> _referenceNames = {};

  /// Display name for a stored reference code, resolved at load and on pick.
  String? referenceName(String code) => _referenceNames[code];

  void rememberReferenceName(String code, String name) =>
      _referenceNames[code] = name;

  /// Resolves the names of reference answers already in the payload, so a
  /// resumed draft shows "Kano" and not `NG-KN` (M-SYS-021: resume exactly).
  Future<void> resolveReferenceNames() async {
    Future<void> walk(FieldSpec field, Map<String, dynamic> scope) async {
      switch (field.widget) {
        case FieldWidget.group:
          final nested = scope[field.property];
          if (nested is Map<String, dynamic>) {
            for (final child in field.children) {
              await walk(child, nested);
            }
          }
        case FieldWidget.repeatableGroup:
          for (final item in itemsOf(scope, field)) {
            for (final child in field.children) {
              await walk(child, item);
            }
          }
        case FieldWidget.reference:
          final code = scope[field.property];
          if (code is String && code.isNotEmpty) {
            final name =
                await references.nameFor(field.options?.entity, code);
            if (name != null) _referenceNames[code] = name;
          }
        default:
          break;
      }
    }

    for (final field in doc.fields) {
      await walk(field, payload);
    }
  }

  // ------------------------------------------------------------- geo picker

  final Map<String, GeoSelection> _geoSelections = {};

  GeoSelection geoSelection(FieldSpec cascade) =>
      _geoSelections[cascade.id] ?? const GeoSelection();

  /// The cascade writes four top-level properties at once; clearing a parent
  /// clears its children, matching what the picker shows.
  ///
  /// Each answer is the **server entity id** (rendering contract §4:
  /// `reference` is "string (entity id)"), which is what the server resolves
  /// into a foreign key when it materializes the record. A settlement added
  /// in the field has no server identity, so it is left out of the payload
  /// and travels by name instead — better an unset optional reference than a
  /// device-local id the server cannot resolve.
  void writeGeoSelection(FieldSpec cascade, GeoSelection selection) {
    _geoSelections[cascade.id] = selection;
    final chosen = [
      selection.state,
      selection.lga,
      selection.ward,
      selection.settlement,
    ];
    for (var i = 0; i < cascade.children.length && i < chosen.length; i++) {
      final property = cascade.children[i].property;
      final entityId = chosen[i]?.id;
      if (entityId == null || entityId.isEmpty) {
        payload.remove(property);
      } else {
        payload[property] = entityId;
      }
    }
    _persist();
    notifyListeners();
  }

  /// Rebuilds the picker's selection from the payload on resume.
  Future<void> restoreGeoSelections(GeoRepository geo) async {
    for (final field in doc.fields) {
      if (field.widget != FieldWidget.geoCascade) continue;
      final refs = [
        for (final member in field.children)
          payload[member.property] as String?,
      ];
      _geoSelections[field.id] = GeoSelection(
        state: await geo.stateByRef(refs.elementAtOrNull(0)),
        lga: await geo.lgaByRef(refs.elementAtOrNull(1)),
        ward: await geo.wardByRef(refs.elementAtOrNull(2)),
        settlement: await geo.settlementByRef(refs.elementAtOrNull(3)),
      );
    }
  }

  // ----------------------------------------------------------------- submit

  /// Clears answers hidden by their conditions (contract §6), persists the
  /// pruned payload, then hands the draft to the outbox.
  ///
  /// [context] carries pre-submit decisions (see `PreSubmitCheck`) to the
  /// materializers; it never becomes part of the payload the server sees.
  Future<void> submit({Map<String, dynamic> context = const {}}) async {
    final pruned = validator.prune(payload);
    payload
      ..clear()
      ..addAll(pruned);
    await drafts.savePayload(draftId, payload);
    await drafts.submit(draftId, context: context);
  }

  /// Saves the payload as it stands.
  ///
  /// Public for the one caller that writes payload properties no field owns —
  /// a `computed` field's rule recording what it derived (MOB-09's confirmed
  /// ranking). Answers still go through [write], which knows their scope.
  void persist() => _persist();

  void _persist() => drafts.savePayload(draftId, payload);
}
