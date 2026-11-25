/// On-device needs-assessment deficit scoring (MOB-09 §H — M-MOB09-020).
///
/// A **pure port** of the backend's `modules/mobilization/scoring.py`. The two
/// implementations share one golden corpus (`test/golden/needs_scoring/`,
/// vendored by `tool/sync_needs_scoring_corpus.sh`) and must agree on every
/// fixture, because the server does not trust either side blindly: on approval
/// it re-scores the assessment and compares its `normalized` map with the one
/// the device sent, flagging `score_mismatch` when they differ (M-NFR-007).
/// A divergence therefore does not show up as a rounding curiosity — it marks
/// a worker's record for human review.
///
/// So the rule for changing this file is the same as for the corpus: don't,
/// unless the backend changed first. Structure (which indicator belongs to
/// which sector, how each deficit is read) is fixed on both platforms; only
/// the numeric **weights** are tunable, versioned, and delivered per instance
/// — see [WeightSet] and `PullService._applyWeightSets`.
///
/// Arithmetic is exact. The spec's deficits are quarters (the sanitation
/// ladder) and arbitrary fractions (a school-status share of k/n), and the
/// ranking is decided by comparing sector deficits — so accumulating
/// `0.1 + 0.2` style error could reorder two sectors and change which need a
/// community is told to fix first. Every score is carried as a reduced
/// [Ratio] and only becomes a `double` at the payload edge.
library;

/// The canonical sector order — also the deterministic tie-break when two
/// sectors normalize to the same deficit (`SECTORS` in scoring.py).
const kSectors = <String>[
  'health',
  'wash',
  'education',
  'livelihood',
  'protection',
];

/// Captured sector codes that mean a canonical sector under another spelling
/// (`SECTOR_ALIASES` in scoring.py).
///
/// MOB-10's sector field is bound to the `priority_sectors` option list, which
/// is a user-facing picker rather than a mirror of [kSectors]: it publishes
/// `livelihoods` and carries an `others` escape. The translation therefore lives
/// here, not in the published codes, which submissions store verbatim.
///
/// Both spellings genuinely occur in one payload set — a seeded item takes its
/// sector from the assessment's own ranking (canonical), while a worker choosing
/// from the dropdown by hand gets the published code.
const kSectorAliases = <String, String>{'livelihoods': 'livelihood'};

/// The `priority_sectors` code to **store** for a canonical sector — the inverse
/// of [kSectorAliases].
///
/// A seeded MOB-10 item takes its sector from the assessment's ranking, which
/// speaks the canonical vocabulary. Stored verbatim, `livelihood` is not a code
/// in `priority_sectors`, and the server refuses the whole capture with
/// UNKNOWN_OPTION_CODE (found on a handset, 2026-11-23). Scoring is unaffected:
/// [canonicalSector] reads the published spelling back to the canonical one.
String publishedSectorCode(String sector) {
  for (final entry in kSectorAliases.entries) {
    if (entry.value == sector) return entry.key;
  }
  return sector;
}

/// The canonical sector key for a captured sector code, or null.
///
/// Null for anything that is not a sector — `others`, free text, a missing value
/// — because those have no deficit to look up and must not silently borrow one.
String? canonicalSector(Object? value) {
  if (value is! String) return null;
  final key = kSectorAliases[value] ?? value;
  return kSectors.contains(key) ? key : null;
}

/// The shared rule constants. The server ships its own copy beside every
/// weight-set (`WeightSetService.reference_payload`), so a corrected constant
/// reaches handsets over `/sync/reference` with no app release; these are the
/// v1 values a device that has never synced one falls back to.
class ScoringConstants {
  const ScoringConstants({
    this.sanitationDeficit = _v1Sanitation,
    this.improvedWaterSources = _v1ImprovedWater,
    this.schoolFunctionalStatuses = _v1SchoolFunctional,
    this.commonDiseaseThreshold = 3,
    this.vulnerableHhPopShare = 0.10,
  });

  /// Reads the `constants` block the reference stream delivers, falling back
  /// per key — a server that adds a constant we do not know about, or omits
  /// one, must not blank out the rest.
  factory ScoringConstants.fromJson(Map<String, Object?> json) {
    final ladder = json['sanitation_deficit'];
    final improved = json['improved_water_sources'];
    final functional = json['school_functional_statuses'];
    final threshold = json['common_disease_threshold'];
    final share = json['vulnerable_hh_pop_share'];
    return ScoringConstants(
      sanitationDeficit: ladder is Map
          ? {
              for (final entry in ladder.entries)
                if (entry.key is String && entry.value is num)
                  entry.key as String: Ratio.fromNum(entry.value as num),
            }
          : _v1Sanitation,
      improvedWaterSources:
          improved is List ? {...improved.whereType<String>()} : _v1ImprovedWater,
      schoolFunctionalStatuses: functional is List
          ? {...functional.whereType<String>()}
          : _v1SchoolFunctional,
      commonDiseaseThreshold:
          threshold is num ? threshold.toInt() : 3,
      vulnerableHhPopShare: share is num ? share.toDouble() : 0.10,
    );
  }

  static const _v1Sanitation = <String, Ratio>{
    'improved': Ratio.zero,
    'basic': Ratio.raw(1, 4),
    'limited': Ratio.raw(1, 2),
    'unimproved': Ratio.raw(3, 4),
    'open_defecation': Ratio.one,
  };

  /// The six sources the SRD names as improved, spelled as the published
  /// `water_sources` option list actually emits them.
  ///
  /// These read `piped`, `sachet` and `bottled` until 2026-07-30 — codes that
  /// list never produces, so a community on piped, sachet or bottled water
  /// scored a full water deficit however good its supply was. Copying the
  /// backend's mistake was deliberate at the time: a device that "fixed" it
  /// locally would have disagreed with the server on every WASH score and
  /// flagged the record. The backend corrected the constant (D1), so the
  /// faithful copy is now the correct one.
  ///
  /// `spring` is absent on purpose, matching the server: the JMP ladder counts a
  /// *protected* spring as improved, but the published list offers one
  /// undifferentiated `spring`, so counting it would credit unprotected springs
  /// too. Open question for eHA, not a decision either side should quietly make.
  static const _v1ImprovedWater = <String>{
    'piped_water',
    'borehole',
    'protected_well',
    'rainwater',
    'sachet_water',
    'bottled_water',
  };

  static const _v1SchoolFunctional = <String>{
    'functional',
    'partially_functional',
  };

  /// Sanitation code → deficit on the ladder.
  final Map<String, Ratio> sanitationDeficit;

  /// Water-source codes that count as improved; selecting none is the gap.
  final Set<String> improvedWaterSources;

  /// School statuses that count as a school still working.
  final Set<String> schoolFunctionalStatuses;

  /// Reporting this many diseases or more is the gap.
  final int commonDiseaseThreshold;

  /// Vulnerable households above this share of the population is the gap.
  final double vulnerableHhPopShare;
}

/// v1 default weights (SRD "MOB-09 Appendix"). Sector membership lives here:
/// an indicator counts toward a sector because this map says so, exactly as
/// `DEFAULT_WEIGHTS` does on the server.
const kDefaultWeights = <String, Map<String, num>>{
  'health': {
    'hf_available': 3,
    'hf_functional': 2,
    'health_workers_available': 2,
    'access_to_services': 2,
    'common_diseases': 1,
  },
  'wash': {
    'safe_water_available': 3,
    'sanitation_status': 2,
    'water_reliability': 2,
    'waste_disposal_ok': 1,
    'water_sources': 2,
  },
  'education': {
    'schools_available': 3,
    'school_status': 2,
    'teachers_available': 2,
    'learning_resources': 1,
  },
  'livelihood': {
    'food_available': 3,
    'roads_markets_access': 2,
    'vulnerable_households': 2,
    'economic_activities': 1,
  },
  'protection': {
    'child_protection_concerns': 2,
    'gbv_present': 3,
    'protection_mechanisms': 2,
    'rights_awareness': 1,
    'safety_security': 2,
  },
};

/// One versioned weight-set as the reference stream delivers it: the numbers,
/// the constants that travel beside them, and the version stamped on every
/// assessment scored under it (`weightset_version`).
class WeightSet {
  const WeightSet({
    required this.version,
    this.weights = kDefaultWeights,
    this.constants = const ScoringConstants(),
  });

  /// The fallback a device uses before its first reference sync. Version 1 is
  /// the server's own first version, so a handset scoring offline on day one
  /// stamps the same number the server would have.
  static const v1 = WeightSet(version: 1);

  factory WeightSet.fromJson(Map<String, Object?> json) {
    final raw = json['weights'];
    final constants = json['constants'];
    return WeightSet(
      version: (json['version'] as num?)?.toInt() ?? 1,
      weights: raw is Map
          ? {
              for (final sector in raw.entries)
                if (sector.key is String && sector.value is Map)
                  sector.key as String: {
                    for (final indicator
                        in (sector.value as Map).entries)
                      if (indicator.key is String && indicator.value is num)
                        indicator.key as String: indicator.value as num,
                  },
            }
          : kDefaultWeights,
      constants: constants is Map<String, Object?>
          ? ScoringConstants.fromJson(constants)
          : const ScoringConstants(),
    );
  }

  final int version;
  final Map<String, Map<String, num>> weights;
  final ScoringConstants constants;
}

/// One indicator's contribution to its sector, for the "why" behind a bar.
class IndicatorScore {
  const IndicatorScore({
    required this.indicator,
    required this.weight,
    required this.deficit,
  });

  final String indicator;
  final num weight;
  final Ratio deficit;

  Ratio get contribution => Ratio.fromNum(weight) * deficit;
}

/// The result of scoring one assessment — the same five blocks the server's
/// `score()` returns, so a fixture's `expected` maps onto this one-to-one.
class NeedsScore {
  const NeedsScore({
    required this.weightSetVersion,
    required this.sectorScores,
    required this.maxPossible,
    required this.normalized,
    required this.suggestedRanking,
    required this.breakdown,
    required this.answeredIndicators,
  });

  /// Stamped on the submission so the server re-scores under the same numbers
  /// (`materialize_needs_assessment` scores with `weights_for(version)`).
  final int weightSetVersion;

  /// sector → Σ weight × deficit.
  final Map<String, Ratio> sectorScores;

  /// sector → Σ weight of the indicators that applied.
  final Map<String, Ratio> maxPossible;

  /// sector → score ÷ max, the 0–1 figure the bars and the ranking use.
  final Map<String, Ratio> normalized;

  /// Sectors, worst deficit first; [kSectors] order breaks ties.
  final List<String> suggestedRanking;

  final Map<String, List<IndicatorScore>> breakdown;

  /// The scored indicators the worker has actually answered.
  ///
  /// Needed because a blank assessment does **not** score zero: two rules read
  /// "nothing selected" as the gap itself, so an untouched form already
  /// reports a WASH deficit of 2/10 (no improved water source) and would rank
  /// WASH as this community's worst problem on the strength of no answers at
  /// all. The server behaves identically, so the numbers do not diverge — but
  /// a ranking is only worth showing once there is something behind it, and
  /// only this set can say so. See [isEmpty].
  final Set<String> answeredIndicators;

  /// True while nothing that feeds a score has been answered — so Section H
  /// can say "answer sections A–G first" instead of naming a priority.
  bool get isEmpty => answeredIndicators.isEmpty;

  /// The payload's `normalized` block — doubles, because that is what the
  /// server compares against (`scores_match`, epsilon 1e-9).
  Map<String, double> get normalizedJson =>
      {for (final s in kSectors) s: normalized[s]?.toDouble() ?? 0.0};
}

/// Scores an assessment's `sections` answers under a weight-set.
///
/// Stateless and synchronous by design: Section H recomputes on every
/// keystroke elsewhere in the form, so this must be cheap enough to call from
/// `build` and must never touch the database.
class ScoringService {
  const ScoringService();

  /// [sections] is the assessment's `sections` object — the flat
  /// indicator→answer map the document's `property: sections` groups all write
  /// into, and exactly what the server passes to `scoring.score`.
  NeedsScore score(
    Map<String, Object?> sections, {
    WeightSet weightSet = WeightSet.v1,
  }) {
    final answers = sections;
    final rules = _Rules(weightSet.constants);

    final sectorScores = <String, Ratio>{};
    final maxPossible = <String, Ratio>{};
    final normalized = <String, Ratio>{};
    final breakdown = <String, List<IndicatorScore>>{};
    final answered = <String>{};

    for (final sector in kSectors) {
      final indicatorWeights = weightSet.weights[sector] ?? const {};
      var raw = Ratio.zero;
      var maxRaw = Ratio.zero;
      final rows = <IndicatorScore>[];

      for (final entry in indicatorWeights.entries) {
        final rule = rules.forIndicator(entry.key);
        // A weight-set naming an indicator this build does not know about is
        // ignored rather than fatal: the server ignores it too, and refusing
        // to score would strand a handset behind a server-side rename.
        if (rule == null) continue;
        // A conditional indicator that does not apply leaves the maximum
        // alone as well — that is what keeps the percentages honest when a
        // community has no facility to be functional (Health's ceiling is 8,
        // not 10).
        if (!rule.applies(answers)) continue;

        final weight = entry.value;
        final deficit = rule.deficit(answers);
        // Every indicator reads the answer key of the same name, so presence
        // in the payload is presence of an answer.
        if (answers[entry.key] != null) answered.add(entry.key);
        raw += Ratio.fromNum(weight) * deficit;
        maxRaw += Ratio.fromNum(weight);
        rows.add(IndicatorScore(
          indicator: entry.key,
          weight: weight,
          deficit: deficit,
        ));
      }

      sectorScores[sector] = raw;
      maxPossible[sector] = maxRaw;
      normalized[sector] = maxRaw.isZero ? Ratio.zero : raw / maxRaw;
      breakdown[sector] = rows;
    }

    final ranking = [...kSectors]..sort((a, b) {
          final byDeficit = normalized[b]!.compareTo(normalized[a]!);
          // Equal deficits fall back to canonical order, so two sectors that
          // tie always rank the same way on every device and on the server.
          return byDeficit != 0
              ? byDeficit
              : kSectors.indexOf(a).compareTo(kSectors.indexOf(b));
        });

    return NeedsScore(
      weightSetVersion: weightSet.version,
      sectorScores: sectorScores,
      maxPossible: maxPossible,
      normalized: normalized,
      suggestedRanking: ranking,
      breakdown: breakdown,
      answeredIndicators: answered,
    );
  }
}

// --------------------------------------------------------------------------
// Deficit rules — one per indicator, each reading [0, 1] out of the answers.
// The table below mirrors `INDICATOR_RULES`; membership in a sector is
// decided by the weight-set, not here.
// --------------------------------------------------------------------------

typedef _Deficit = Ratio Function(Map<String, Object?> answers);
typedef _Applies = bool Function(Map<String, Object?> answers);

class _Rule {
  const _Rule(this.deficit, [this.applies = _always]);

  final _Deficit deficit;
  final _Applies applies;

  static bool _always(Map<String, Object?> _) => true;
}

class _Rules {
  _Rules(this.constants);

  final ScoringConstants constants;

  _Rule? forIndicator(String indicator) => switch (indicator) {
        // HEALTH
        'hf_available' => _Rule(_availability('hf_available')),
        // Only meaningful when a facility exists.
        'hf_functional' => _Rule(
            _functional('hf_functional'),
            (a) => a['hf_available'] == 'yes',
          ),
        'health_workers_available' =>
          _Rule(_availability('health_workers_available')),
        'access_to_services' => _Rule(_availability('access_to_services')),
        'common_diseases' => _Rule(_commonDiseases),
        // WASH
        'safe_water_available' => _Rule(_availability('safe_water_available')),
        'sanitation_status' => _Rule(_sanitation),
        'water_reliability' => _Rule(_reliability('water_reliability')),
        'waste_disposal_ok' => _Rule(_availability('waste_disposal_ok')),
        'water_sources' => _Rule(_waterSources),
        // EDUCATION
        'schools_available' => _Rule(_availability('schools_available')),
        'school_status' => _Rule(_schoolStatus),
        'teachers_available' => _Rule(_availability('teachers_available')),
        'learning_resources' => _Rule(_availability('learning_resources')),
        // LIVELIHOOD
        'food_available' => _Rule(_availability('food_available')),
        'roads_markets_access' => _Rule(_availability('roads_markets_access')),
        'vulnerable_households' => _Rule(_vulnerableHouseholds),
        'economic_activities' => const _Rule(_unemployed),
        // PROTECTION
        'child_protection_concerns' =>
          _Rule(_problem('child_protection_concerns')),
        'gbv_present' => _Rule(_problem('gbv_present')),
        'protection_mechanisms' => _Rule(_availability('protection_mechanisms')),
        'rights_awareness' => _Rule(_availability('rights_awareness')),
        'safety_security' => _Rule(_availability('safety_security')),
        _ => null,
      };

  /// Yes/No availability: **No** is the gap. Note the test is `== 'no'`, not
  /// `!= 'yes'` — an unanswered question is not a deficit, matching the server
  /// (a form half-filled must not read as a community in crisis).
  static _Deficit _availability(String field) =>
      (a) => a[field] == 'no' ? Ratio.one : Ratio.zero;

  /// Yes/No where the **Yes** is the problem (GBV, protection concerns).
  static _Deficit _problem(String field) =>
      (a) => a[field] == 'yes' ? Ratio.one : Ratio.zero;

  static _Deficit _functional(String field) =>
      (a) => a[field] == 'non_functional' ? Ratio.one : Ratio.zero;

  static _Deficit _reliability(String field) =>
      (a) => a[field] == 'unreliable' ? Ratio.one : Ratio.zero;

  Ratio _sanitation(Map<String, Object?> a) =>
      constants.sanitationDeficit[a['sanitation_status']] ?? Ratio.zero;

  /// The gap is using **no** improved source at all.
  Ratio _waterSources(Map<String, Object?> a) {
    final selected = _codes(a['water_sources']);
    return selected.any(constants.improvedWaterSources.contains)
        ? Ratio.zero
        : Ratio.one;
  }

  /// The share of the community's schools that are not working.
  ///
  /// The published document renders this as a single select, so the answer
  /// arriving here is usually one code rather than the list both SRDs
  /// specify; [_codes] lifts a bare string into a one-element list so the
  /// share is 0 or 1. Raised with the backend — see the corpus README.
  Ratio _schoolStatus(Map<String, Object?> a) {
    final selected = _codes(a['school_status']);
    if (selected.isEmpty) return Ratio.zero;
    final broken = selected
        .where((s) => !constants.schoolFunctionalStatuses.contains(s))
        .length;
    return Ratio(broken, selected.length);
  }

  Ratio _commonDiseases(Map<String, Object?> a) =>
      _codes(a['common_diseases']).length >= constants.commonDiseaseThreshold
          ? Ratio.one
          : Ratio.zero;

  /// Vulnerable households above the share threshold. With no usable
  /// population figure any positive count counts as the gap — a worker who
  /// recorded 50 vulnerable households and skipped the population estimate
  /// has still told us something.
  Ratio _vulnerableHouseholds(Map<String, Object?> a) {
    final households = (a['vulnerable_households'] as num?) ?? 0;
    final population = (a['estimated_population'] as num?) ?? 0;
    if (population > 0) {
      return households / population > constants.vulnerableHhPopShare
          ? Ratio.one
          : Ratio.zero;
    }
    return households > 0 ? Ratio.one : Ratio.zero;
  }

  static Ratio _unemployed(Map<String, Object?> a) =>
      _codes(a['economic_activities']).contains('unemployed')
          ? Ratio.one
          : Ratio.zero;

  /// A multi-select answer as codes. Tolerates the single-select shape so a
  /// document that narrows a field's cardinality does not silently score it
  /// as unanswered.
  static List<String> _codes(Object? value) => switch (value) {
        final List<Object?> list => list.whereType<String>().toList(),
        final String single when single.isNotEmpty => [single],
        _ => const [],
      };
}

/// An exact non-negative fraction — enough arithmetic for the scoring spec
/// and nothing more, so the ranking can never turn on a rounding artefact.
class Ratio implements Comparable<Ratio> {
  /// Reduces on construction, so equality and [compareTo] need no normalizing
  /// step and `2/4` is the same value as `1/2`.
  factory Ratio(int numerator, int denominator) {
    if (denominator == 0) return Ratio.zero;
    if (denominator < 0) {
      numerator = -numerator;
      denominator = -denominator;
    }
    final divisor = _gcd(numerator.abs(), denominator);
    return Ratio._(numerator ~/ divisor, denominator ~/ divisor);
  }

  const Ratio._(this.numerator, this.denominator);

  /// Already-reduced literals, for the const constant tables above.
  const Ratio.raw(this.numerator, this.denominator);

  static const zero = Ratio.raw(0, 1);
  static const one = Ratio.raw(1, 1);

  /// An `int` weight stays exact; a fractional one (a retuned weight-set may
  /// publish 2.5) converts through its decimal digits rather than through
  /// binary floating point.
  factory Ratio.fromNum(num value) {
    if (value is int) return Ratio(value, 1);
    final text = value.toString();
    final point = text.indexOf('.');
    // Scientific notation or a non-finite weight: no exact decimal form to
    // read, so fall back to the double. Nothing publishes such a weight, and
    // refusing to score would be worse than the last bit of precision.
    if (point < 0 || text.contains('e') || text.contains('E')) {
      return Ratio((value * 1000000).round(), 1000000);
    }
    final decimals = text.length - point - 1;
    final scale = _pow10(decimals);
    return Ratio((value * scale).round(), scale);
  }

  final int numerator;
  final int denominator;

  bool get isZero => numerator == 0;

  Ratio operator +(Ratio other) => Ratio(
        numerator * other.denominator + other.numerator * denominator,
        denominator * other.denominator,
      );

  Ratio operator *(Ratio other) =>
      Ratio(numerator * other.numerator, denominator * other.denominator);

  Ratio operator /(Ratio other) =>
      Ratio(numerator * other.denominator, denominator * other.numerator);

  double toDouble() => numerator / denominator;

  /// Percent for display, rounded half-up to a whole number.
  int get percent => ((numerator * 100) / denominator).round();

  @override
  int compareTo(Ratio other) =>
      (numerator * other.denominator).compareTo(other.numerator * denominator);

  @override
  bool operator ==(Object other) =>
      other is Ratio &&
      other.numerator == numerator &&
      other.denominator == denominator;

  @override
  int get hashCode => Object.hash(numerator, denominator);

  @override
  String toString() => '$numerator/$denominator';

  static int _gcd(int a, int b) {
    while (b != 0) {
      final t = b;
      b = a % b;
      a = t;
    }
    return a == 0 ? 1 : a;
  }

  static int _pow10(int exponent) {
    var result = 1;
    for (var i = 0; i < exponent; i++) {
      result *= 10;
    }
    return result;
  }
}
