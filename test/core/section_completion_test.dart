import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/features/capture/domain/form_schema_doc.dart';
import 'package:smart_commr/features/capture/domain/form_validation.dart';
import 'package:smart_commr/features/capture/presentation/computed_rule.dart';
import 'package:smart_commr/features/needs/presentation/needs_scoring_rule.dart';

/// What "this section is done" may and may not claim (M-SYS-021).
///
/// Against the **vendored** documents rather than a fixture written here, because
/// the defect was a property of the real MOB-04: the backend puts all six of its
/// `required` properties in Section 1, so Sections 2–7 raise no issue from the
/// moment a draft exists. A hand-written document would have had to reproduce
/// that on purpose, and the reason nobody caught this for twelve phases is that
/// nobody thought to.
///
/// Reported from a handset 2026-08-06: "the community mapping tool renders 6
/// section completed out of 7 when in actuality they have not."
FormSchemaDoc _golden(String name) => FormSchemaDoc.parse(
      jsonDecode(File('test/golden/rendering/documents/$name').readAsStringSync())
          as Map<String, dynamic>,
    );

void main() {
  group('MOB-04 — a section that demands nothing is not done by default', () {
    final doc = _golden('mob04_community.v1.json');
    final validator = FormValidator(doc);

    int doneIn(Map<String, dynamic> payload) =>
        doc.sections.where((s) => validator.isComplete(s, payload)).length;

    test('the document really does put every obligation in Section 1', () {
      // If this ever stops being true the defect below changes shape, and the
      // rest of this group would be testing a document that no longer exists.
      expect(doc.sections.length, 7);
      expect(
        doc.sections.where(validator.hasObligations).map((s) => s.id),
        ['profile'],
      );
    });

    test('an untouched draft is 0 of 7, not 6 of 7', () {
      expect(doneIn(const {}), 0);
    });

    test('filling only the profile is 1 of 7', () {
      expect(
        doneIn(const {
          'state': 'state-uuid',
          'lga': 'lga-uuid',
          'ward': 'ward-uuid',
          'settlement_name': 'Dawakin Kudu',
          'accessibility_status': 'hard_to_reach',
          'security_situation': 'Stable',
        }),
        1,
      );
    });

    test('an optional section counts once the worker puts something in it', () {
      final transport =
          doc.sections.firstWhere((s) => s.id == 'transport');
      expect(validator.isComplete(transport, const {}), isFalse);
      // An option code, not prose: both fields in this section became choices
      // on 2026-08-11, and the enum beside them would refuse free text.
      expect(
        validator.isComplete(
            transport, const {'road_accessibility': 'dry_season_only'}),
        isTrue,
      );
    });

    test('a card list counts once it holds a card, not before', () {
      final influencers =
          doc.sections.firstWhere((s) => s.id == 'influencers');
      expect(validator.isComplete(influencers, const {}), isFalse);
      expect(
        validator.isComplete(influencers, const {
          'influencers': [
            {'name': 'Sarki Aliyu', 'title_role': 'Village head'}
          ]
        }),
        isTrue,
      );
    });

    test('leaving optional sections empty still submits — the count is progress,'
        ' not a gate', () {
      const profileOnly = {
        'state': 'state-uuid',
        'lga': 'lga-uuid',
        'ward': 'ward-uuid',
        'settlement_name': 'Dawakin Kudu',
        'accessibility_status': 'hard_to_reach',
        'security_situation': 'Stable',
      };
      expect(validator.isSubmittable(profileOnly), isTrue);
      expect(doneIn(profileOnly), lessThan(doc.sections.length));
    });
  });

  // ---------------------------------------------------------------- the sweep --

  /// Every tool, not just the one that was reported. MOB-04 was found on a
  /// handset; MOB-09 was reported by the same person minutes later ("the needs
  /// assessment too has the same issue") and had a *different* cause — its
  /// document requires `["community", "sections"]` and all six topic groups
  /// carry `property: "sections"`, so each parsed as `required` while
  /// `_collect` never tests a group object, making the requirement unmeetable
  /// and the section born complete. REP-07 had a third cause. One example was
  /// never going to be enough, so this asks the question of all fourteen
  /// documents at once.
  group('no tool reports a section done on an empty payload', () {
    const rules = ComputedRules([NeedsScoringRule()]);

    bool ruleHandled(FieldSpec field) {
      final id = field.rule;
      return id != null && rules.all.any((r) => r.handles(id));
    }

    /// The conjunction the app applies: the validator's answer AND the rules,
    /// which is what `DraftProgressService` does for the resume tile and what
    /// `FormSession.issuesIn` folds in for the hub. The validator alone cannot
    /// see a rule, so asking it alone would let MOB-09's Section H through.
    bool done(FormSchemaDoc doc, SectionSpec section, Map<String, dynamic> p) {
      final v = FormValidator(doc);
      if (!v.isComplete(section, p, ruleHandled: ruleHandled)) return false;
      for (final field in section.fields) {
        final id = field.rule;
        if (field.widget != FieldWidget.computed || id == null) continue;
        for (final rule in rules.all) {
          if (rule.handles(id) && !rule.isSatisfied(field, doc, p)) return false;
        }
      }
      return true;
    }

    final documents = Directory('test/golden/rendering/documents')
        .listSync()
        .whereType<File>()
        .map((f) => f.uri.pathSegments.last)
        .toList()
      ..sort();

    test('the corpus is actually being read', () {
      // A sweep that silently iterates nothing passes for ever.
      expect(documents.length, greaterThanOrEqualTo(14));
    });

    for (final name in documents) {
      test(name, () {
        final doc = _golden(name);
        final claimed = doc.sections
            .where((s) => done(doc, s, const {}))
            .map((s) => s.id)
            .toList();
        expect(claimed, isEmpty,
            reason: '$name reports ${claimed.length} of ${doc.sections.length} '
                'sections done before anything has been entered');
      });
    }
  });

  test('REP-07: a rule this build does not implement demands nothing', () {
    // `rep07_revisit_summary_v1` has no ComputedRule (di.dart registers only
    // NeedsScoringRule), so it can never raise a blocker. Counting its id as an
    // obligation made a read-only summary section report itself finished on an
    // empty tally — the same lie as MOB-04's, arriving through the one door left
    // open after the group fix.
    final doc = _golden('rep07_tally.v1.json');
    final validator = FormValidator(doc);
    final revisits = doc.sections.firstWhere((s) => s.id == 'revisits');

    expect(
      validator.hasObligations(revisits, ruleHandled: (_) => false),
      isFalse,
    );
    // And it becomes started — so it can reach done — once the summary lands,
    // even though nobody types a computed field.
    expect(validator.isStarted(revisits, const {}), isFalse);
    expect(
      validator.isStarted(revisits, const {'revisit_summary': '3 of 5 resolved'}),
      isTrue,
    );
  });

  group('MOB-09 — the group fields that all write into one property', () {
    final doc = _golden('mob09_needs.v1.json');
    final validator = FormValidator(doc);
    final health = doc.sections.firstWhere((s) => s.id == 'health');

    test('an untouched topic section is not done', () {
      // It parses as `required` (the document requires "sections" and this group
      // targets that property), but a group object is never blank-checked, so
      // the requirement raises no issue and cannot be met by answering anything.
      expect(validator.hasObligations(health), isFalse);
      expect(validator.isComplete(health, const {}), isFalse);
    });

    test('it is done once an answer lands inside its group', () {
      expect(
        validator.isComplete(health, const {
          'sections': {'hf_available': 'yes'}
        }),
        isTrue,
      );
    });
  });

  test('MOB-09: a confirm-only section still has an obligation', () {
    // The other direction of the same lie. Section H asks the worker to read a
    // derived ranking and confirm it; `computed` is not answerable, so a rule
    // that has been satisfied leaves no *answer* behind. Were completion made
    // to depend on answers alone, a confirmed ranking would read unfinished for
    // ever — so the rule counts as an obligation and the section is judged on
    // its issues, exactly as before.
    final doc = _golden('mob09_needs.v1.json');
    final validator = FormValidator(doc);
    final priority = doc.sections.firstWhere((s) => s.id == 'priority');

    expect(validator.hasObligations(priority), isTrue);
  });
}
