import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/services/scoring_service.dart';

/// Needs-scoring conformance harness (BUILD_PLAN 7.2, AC-M-MOB09-A).
///
/// `test/golden/needs_scoring/` is the backend's corpus, vendored verbatim by
/// `tool/sync_needs_scoring_corpus.sh` — one fixture set, two implementations.
/// The stakes are higher than usual for a golden test: the server re-scores
/// every assessment on approval and flags `score_mismatch` when the device's
/// numbers differ, so a failure here does not mean "our test drifted", it
/// means live records would be marked for review.
///
/// Never hand-edit a fixture. Re-vendor, then fix what this reports.
void main() {
  final dir = Directory('test/golden/needs_scoring');
  final files = dir
      .listSync()
      .whereType<File>()
      .where((f) => f.path.endsWith('.json'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));

  const service = ScoringService();

  test('the corpus is present', () {
    // A floor, not a fixed count — the backend adds fixtures for new edges.
    // A *shrinking* corpus means a vendored fixture was lost.
    expect(files, hasLength(greaterThanOrEqualTo(3)));
  });

  group('every fixture reproduces the backend exactly', () {
    for (final file in files) {
      final name = file.uri.pathSegments.last;

      test(name, () {
        final fixture =
            jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
        final sections = (fixture['sections'] as Map).cast<String, Object?>();
        final expected = (fixture['expected'] as Map).cast<String, Object?>();

        // `weights: null` means the v1 defaults; a fixture may also carry a
        // whole weight-set to pin a retuned instance.
        final rawWeights = fixture['weights'];
        final weightSet = rawWeights is Map
            ? WeightSet.fromJson({'version': 1, 'weights': rawWeights})
            : WeightSet.v1;

        final result = service.score(sections, weightSet: weightSet);

        void expectBlock(String key, Map<String, Ratio> actual) {
          final want = (expected[key] as Map).cast<String, Object?>();
          expect(actual.keys, unorderedEquals(want.keys),
              reason: '$key: sector set differs');
          for (final sector in want.keys) {
            expect(
              actual[sector]!.toDouble(),
              closeTo((want[sector]! as num).toDouble(), 1e-9),
              reason: '$key[$sector]',
            );
          }
        }

        expectBlock('sector_scores', result.sectorScores);
        expectBlock('max_possible', result.maxPossible);
        expectBlock('normalized', result.normalized);

        // Order is the contract, not just the set: this list decides which
        // need a community is told to fix first.
        expect(
          result.suggestedRanking,
          equals((expected['suggested_ranking'] as List).cast<String>()),
        );

        // The version travels with the score onto the submission, where the
        // server picks it up to re-score under the same numbers.
        expect(result.weightSetVersion, weightSet.version);
      });
    }
  });

  group('the edges the corpus pins in prose', () {
    test('a conditional indicator leaves the ceiling alone', () {
      // No facility → hf_functional applies to neither the score nor the
      // maximum, so Health tops out at 8 rather than 10. Without this the
      // percentages would be dishonest: a community with no clinic would look
      // *better* than one whose clinic is broken.
      final without = service.score({'hf_available': 'no'});
      final with_ = service.score({
        'hf_available': 'yes',
        'hf_functional': 'non_functional',
      });
      expect(without.maxPossible['health']!.toDouble(), 8.0);
      expect(with_.maxPossible['health']!.toDouble(), 10.0);
    });

    test('an unanswered Yes/No question is not a deficit', () {
      // The rule is `== "no"`, not `!= "yes"` — a half-filled form must not
      // read as a community in crisis.
      final score = service.score(const {'hf_available': 'yes'});
      expect(score.sectorScores['health']!.isZero, isTrue);
      expect(score.sectorScores['protection']!.isZero, isTrue);
    });

    test('a BLANK assessment already scores a WASH deficit', () {
      // Not a bug on either side, and deliberately pinned rather than fixed:
      // `water_sources` reads "no improved source selected" as the gap itself,
      // so an empty payload scores 2/10 for WASH and ranks it first. The
      // server does exactly the same, so the numbers agree — but a suggested
      // priority computed from nothing would still be a lie to the worker,
      // which is what `answeredIndicators` exists to catch.
      final blank = service.score(const {});
      expect(blank.normalized['wash']!, const Ratio.raw(1, 5));
      expect(blank.suggestedRanking.first, 'wash');
      expect(blank.isEmpty, isTrue, reason: 'nothing was answered');

      // One answer anywhere and the ranking is worth showing.
      expect(service.score(const {'gbv_present': 'yes'}).isEmpty, isFalse);
    });

    test('vulnerable households need a population to be a share', () {
      // >10% of the population is the gap; with no usable population figure
      // any positive count counts, because the worker still told us something.
      expect(
        service
            .score({'estimated_population': 100, 'vulnerable_households': 5})
            .breakdown['livelihood']!
            .firstWhere((i) => i.indicator == 'vulnerable_households')
            .deficit,
        Ratio.zero,
      );
      expect(
        service
            .score({'estimated_population': 100, 'vulnerable_households': 50})
            .breakdown['livelihood']!
            .firstWhere((i) => i.indicator == 'vulnerable_households')
            .deficit,
        Ratio.one,
      );
      expect(
        service
            .score({'vulnerable_households': 1})
            .breakdown['livelihood']!
            .firstWhere((i) => i.indicator == 'vulnerable_households')
            .deficit,
        Ratio.one,
      );
      // Exactly 10% is not "more than" 10%.
      expect(
        service
            .score({'estimated_population': 100, 'vulnerable_households': 10})
            .breakdown['livelihood']!
            .firstWhere((i) => i.indicator == 'vulnerable_households')
            .deficit,
        Ratio.zero,
      );
    });

    test('ties rank in canonical sector order on every device', () {
      // Dart's sort is not stable, so the comparator carries the tie-break
      // itself; without it two handsets could disagree about which of two
      // equally-deficient sectors a community should tackle first.
      // Education and Livelihood both come out at 3/8: same ceiling, and one
      // weight-3 gap each.
      final tied = service.score(const {
        'schools_available': 'no',
        'food_available': 'no',
      });
      expect(tied.normalized['education']!, const Ratio.raw(3, 8));
      expect(tied.normalized['livelihood']!, const Ratio.raw(3, 8));
      expect(
        tied.suggestedRanking,
        equals(['education', 'livelihood', 'wash', 'health', 'protection']),
      );
    });

    test('a weight-set naming an unknown indicator is ignored, not fatal', () {
      // The server ignores it too. Refusing to score would strand a handset
      // behind a server-side rename it cannot do anything about.
      final set = WeightSet.fromJson({
        'version': 9,
        'weights': {
          'health': {'hf_available': 3, 'invented_indicator': 5},
        },
      });
      final score = service.score({'hf_available': 'no'}, weightSet: set);
      expect(score.maxPossible['health']!.toDouble(), 3.0);
      expect(score.normalized['health']!, Ratio.one);
      expect(score.weightSetVersion, 9);
    });

    test('the baked-in constants know the codes the documents actually emit', () {
      // D1: these read `piped`/`sachet`/`bottled` until 2026-07-30 — codes the
      // published `water_sources` list never produces — so a community on piped
      // water scored a full deficit. The backend corrected the constant and this
      // is the faithful copy of the corrected one.
      Ratio waterDeficit(List<String> sources, {WeightSet? set}) =>
          service
              .score({'water_sources': sources},
                  weightSet: set ?? WeightSet.v1)
              .breakdown['wash']!
              .firstWhere((i) => i.indicator == 'water_sources')
              .deficit;

      for (final improved in const [
        'piped_water',
        'borehole',
        'protected_well',
        'rainwater',
        'sachet_water',
        'bottled_water',
      ]) {
        expect(waterDeficit([improved]), Ratio.zero, reason: improved);
      }
      for (final unimproved in const [
        'unprotected_well',
        'surface_water',
        // `spring` is undifferentiated in the published list, so counting it
        // would credit unprotected springs. Absent on both platforms by
        // agreement — an open question for eHA, not a local decision.
        'spring',
      ]) {
        expect(waterDeficit([unimproved]), Ratio.one, reason: unimproved);
      }
    });

    test('a corrected constant arrives from the reference stream', () {
      // The server ships its constants beside every weight-set, so a rule
      // correction reaches handsets over `/sync/reference` with **no app
      // release** — which is exactly how D1's fix travels, and why copying the
      // backend's constants verbatim rather than patching them locally is the
      // right call. Demonstrated with `spring`, the one genuinely open question
      // in this list: if eHA decides a spring counts, this is the whole of what
      // has to happen.
      expect(
        service
            .score({'water_sources': const ['spring']})
            .breakdown['wash']!
            .firstWhere((i) => i.indicator == 'water_sources')
            .deficit,
        Ratio.one,
      );

      final corrected = WeightSet.fromJson({
        'version': 2,
        'weights': kDefaultWeights,
        'constants': {
          'improved_water_sources': ['spring', 'borehole'],
        },
      });
      expect(
        service
            .score({'water_sources': const ['spring']}, weightSet: corrected)
            .breakdown['wash']!
            .firstWhere((i) => i.indicator == 'water_sources')
            .deficit,
        Ratio.zero,
      );
      // Overriding one constant must not blank the others out.
      expect(
        corrected.constants.sanitationDeficit['unimproved'],
        const Ratio.raw(3, 4),
      );
      expect(corrected.constants.commonDiseaseThreshold, 3);
    });
  });

  group('school_status, the one field that made the two platforms disagree', () {
    // D2, fixed on the backend 2026-07-30. `school_status` is multi-enum in both
    // SRDs and scored as the SHARE of statuses that are non-functional — but it
    // was published as `select_one`, so a device sent one code. Python iterating
    // a string yields its characters, none of which are functional statuses, so
    // the server scored `len/len == 1.0` for EVERY answer while this scorer read
    // the single code sanely. That disagreement is what fired `score_mismatch` on
    // healthy records, and it was the only one of the five cross-repo defects to
    // break M-NFR-007.
    //
    // The document now publishes `select_multi` + tiles, so a device sends a list.
    // These cases pin the numbers the SERVER now produces, on both shapes,
    // because the single-code shape still arrives: every assessment already
    // stored holds one, and a handset that has not pulled the new document yet
    // still sends one.
    double education(Object? value) =>
        service.score({'school_status': value}).normalized['education']!.toDouble();

    test('a working school is not a gap, whichever shape it arrives in', () {
      expect(education('functional'), 0.0);
      expect(education(['functional']), 0.0);
      expect(education('partially_functional'), 0.0);
    });

    test('a broken school is a gap, whichever shape it arrives in', () {
      // 2 of Education's 8 weight, so 0.25 — the figure the server now agrees on.
      expect(education('non_functional'), 0.25);
      expect(education(['non_functional']), 0.25);
    });

    test('the answer decides the score — the whole of what was broken', () {
      expect(education('functional'), isNot(education('non_functional')));
    });

    test('a mixed selection is a share, not a flag', () {
      expect(education(['functional', 'non_functional']), 0.125);
      expect(education(['non_functional', 'closed_permanently']), 0.25);
    });

    test('unanswered is not a gap', () {
      expect(education(null), 0.0);
      expect(education(<String>[]), 0.0);
      expect(education(''), 0.0);
    });
  });

  group('exact arithmetic', () {
    test('a school-status third does not drift', () {
      // 1/3 has no finite binary form. Accumulating it as a double and
      // comparing sectors afterwards is how a ranking silently reorders.
      final third = service.score({
        'school_status': ['functional', 'non_functional', 'non_functional'],
      });
      final indicator = third.breakdown['education']!
          .firstWhere((i) => i.indicator == 'school_status');
      expect(indicator.deficit, const Ratio.raw(2, 3));
      expect(third.sectorScores['education'], const Ratio.raw(4, 3));
    });

    test('the sanitation ladder sums exactly', () {
      // 0.25 + 0.5 + 0.75 in doubles happens to be exact; the ratio path is
      // what guarantees it stays that way when a weight-set retunes.
      expect(
        const Ratio.raw(1, 4) + const Ratio.raw(1, 2) + const Ratio.raw(3, 4),
        const Ratio.raw(3, 2),
      );
    });

    test('a fractional weight converts through its decimal digits', () {
      expect(Ratio.fromNum(2.5), const Ratio.raw(5, 2));
      expect(Ratio.fromNum(0.1) + Ratio.fromNum(0.2), Ratio.fromNum(0.3));
      expect(Ratio.fromNum(3), const Ratio.raw(3, 1));
    });

    test('percent rounds half-up for the bars', () {
      expect(const Ratio.raw(3, 8).percent, 38);
      expect(const Ratio.raw(1, 3).percent, 33);
      expect(Ratio.one.percent, 100);
      expect(Ratio.zero.percent, 0);
    });
  });
}
