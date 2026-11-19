import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/constants/submission_state.dart';
import '../../../core/db/app_database.dart';
import '../domain/form_schema_doc.dart';
import '../domain/form_validation.dart';
import '../presentation/computed_rule.dart';

/// How far an open draft got — what a "Continue (4 of 9)" tile promises
/// (BUILD_PLAN 3.5, M-SYS-021).
class DraftProgress {
  const DraftProgress({
    required this.toolCode,
    required this.sectionsDone,
    required this.sectionsTotal,
  });

  final String toolCode;
  final int sectionsDone;
  final int sectionsTotal;

  /// Single-section tools (a `form` document) have no meaningful count — the
  /// tile just says Continue.
  bool get hasCount => sectionsTotal > 1;
}

/// Reads the open drafts and measures each against its schema, so the
/// capture grid can offer "Continue" instead of making the worker remember
/// which tool they were half-way through.
///
/// A draft whose document this build cannot render (unknown contract) still
/// counts as resumable — it simply has no progress to report.
class DraftProgressService {
  DraftProgressService(this._db, {this.computedRules = const []});

  final AppDatabase _db;

  /// The same rule objects the form uses. A section whose `computed` field
  /// still wants confirming is not finished, and the tile has to agree with
  /// the form about that — two numbers on screen that disagree about one fact
  /// is the failure mode that cost this project a day in Phase 5.
  ///
  /// Only the payload-visible half of a rule's requirement is checked here
  /// (`ComputedRule.isSatisfied`); a *stale* confirmation needs the weight-set
  /// and is caught in the form, where one is loaded.
  final List<ComputedRule> computedRules;

  Future<Map<String, DraftProgress>> openDrafts() async {
    final drafts = await (_db.select(_db.submissions)
          ..where((t) => t.state.equals(SubmissionState.draft.name))
          ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]))
        .get();
    if (drafts.isEmpty) return const {};

    final progress = <String, DraftProgress>{};
    for (final draft in drafts) {
      if (progress.containsKey(draft.toolCode)) continue;
      progress[draft.toolCode] = await _measure(draft);
    }
    return progress;
  }

  /// Mirrors `FormSession._ruleHandled`, so the resume tile and the hub agree
  /// about which `computed` fields carry a demand this build can enforce.
  bool _ruleHandled(FieldSpec field) {
    final id = field.rule;
    return id != null && computedRules.any((r) => r.handles(id));
  }

  bool _rulesSatisfied(
    SectionSpec section,
    FormSchemaDoc doc,
    Map<String, dynamic> payload,
  ) {
    if (computedRules.isEmpty) return true;
    for (final field in section.fields) {
      if (field.widget != FieldWidget.computed) continue;
      final id = field.rule;
      if (id == null) continue;
      for (final rule in computedRules) {
        if (rule.handles(id) && !rule.isSatisfied(field, doc, payload)) {
          return false;
        }
      }
    }
    return true;
  }

  Future<DraftProgress> _measure(Submission draft) async {
    final row = await (_db.select(_db.formSchemas)
          ..where((t) => t.code.equals(draft.toolCode))
          ..orderBy([(t) => OrderingTerm.desc(t.version)])
          ..limit(1))
        .getSingleOrNull();
    if (row == null) {
      return DraftProgress(
          toolCode: draft.toolCode, sectionsDone: 0, sectionsTotal: 0);
    }

    try {
      final doc = FormSchemaDoc.parse(
        jsonDecode(row.schemaJson) as Map<String, dynamic>,
      );
      final payload =
          (jsonDecode(draft.payloadJson) as Map<String, dynamic>?) ?? {};
      final validator = FormValidator(doc);
      return DraftProgress(
        toolCode: draft.toolCode,
        sectionsDone: doc.sections
            .where((s) =>
                validator.isComplete(s, payload, ruleHandled: _ruleHandled) &&
                _rulesSatisfied(s, doc, payload))
            .length,
        sectionsTotal: doc.sections.length,
      );
    } on UnsupportedRenderContract {
      return DraftProgress(
          toolCode: draft.toolCode, sectionsDone: 0, sectionsTotal: 0);
    } on FormatException {
      return DraftProgress(
          toolCode: draft.toolCode, sectionsDone: 0, sectionsTotal: 0);
    }
  }
}
