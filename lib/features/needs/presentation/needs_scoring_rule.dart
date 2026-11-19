import 'package:flutter/material.dart';

import '../../../core/services/scoring_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../capture/domain/form_schema_doc.dart';
import '../../capture/presentation/computed_rule.dart';
import '../../capture/presentation/form_session.dart';
import 'priority_ranking_list.dart';
import 'sector_presentation.dart';
import 'sector_score_bars.dart';

/// MOB-09 §H — `needs_scoring_v1`, the shared rule behind the assessment's two
/// `computed` fields (M-MOB09-020, FR-M-013).
///
/// The whole of Section H is derived from sections A–G, so nothing here is a
/// question. `suggested_ranking` shows the five sector deficits worst-first;
/// `final_ranking` lets the worker disagree, and the document's own
/// `visible_when` then reveals the justification box.
///
/// **The confirmation is the payload, not a flag.** There is no device-only
/// "confirmed" key: the stored `suggested_ranking` *is* the confirmation, and
/// Section H is unfinished whenever what is stored differs from what the
/// answers now imply. That single comparison gives three behaviours for free —
/// a fresh assessment must be confirmed once, an A–G edit that changes the
/// picture demands re-confirmation (FR-M-013's alternate flow), and an edit
/// that changes nothing is silent. It also survives a kill: the fact lives in
/// the same encrypted row as the answers, so a resumed draft knows exactly
/// where it was, which a transient flag could not.
///
/// Nothing here writes automatically. A score that re-derived itself into the
/// payload behind the worker's back would be a number nobody had read — and
/// the server compares that number against its own and flags the record when
/// they differ, so it must be one a person actually saw.
class NeedsScoringRule extends ComputedRule {
  const NeedsScoringRule();

  /// The rule id the document names.
  static const ruleId = 'needs_scoring_v1';

  static const sectionsProperty = 'sections';
  static const suggestedProperty = 'suggested_ranking';
  static const finalProperty = 'final_ranking';
  static const justificationProperty = 'override_justification';
  static const normalizedProperty = 'normalized';
  static const versionProperty = 'weightset_version';

  static const _scorer = ScoringService();

  @override
  bool handles(String id) => id == ruleId;

  // ------------------------------------------------------------------ scoring

  /// The live score, recomputed from the answers as they stand.
  static NeedsScore liveScore(FormSession session) => _scorer.score(
        sectionsOf(session.payload),
        weightSet: session.weightSet,
      );

  /// The `sections` object the A–G groups all write into (they share one
  /// `property` binding), which is also exactly what the server scores.
  static Map<String, Object?> sectionsOf(Map<String, dynamic> payload) {
    final sections = payload[sectionsProperty];
    return sections is Map<String, dynamic> ? sections : const {};
  }

  static List<String> _storedList(Map<String, dynamic> payload, String key) {
    final raw = payload[key];
    return raw is List ? raw.whereType<String>().toList() : const [];
  }

  /// The suggestion the worker last confirmed, empty until they have.
  static List<String> confirmedRanking(Map<String, dynamic> payload) =>
      _storedList(payload, suggestedProperty);

  /// The worker's own order, empty unless they overrode.
  static List<String> overrideRanking(Map<String, dynamic> payload) =>
      _storedList(payload, finalProperty);

  /// The order Section H displays: the override if there is one, else the
  /// confirmed suggestion, else the live one.
  static List<String> shownRanking(FormSession session, NeedsScore live) {
    final override = overrideRanking(session.payload);
    if (override.isNotEmpty) return override;
    final confirmed = confirmedRanking(session.payload);
    return confirmed.isNotEmpty ? confirmed : live.suggestedRanking;
  }

  /// Whether the stored suggestion still matches the answers.
  static bool isCurrent(Map<String, dynamic> payload, NeedsScore live) {
    final confirmed = confirmedRanking(payload);
    if (confirmed.isEmpty) return false;
    return _sameOrder(confirmed, live.suggestedRanking);
  }

  static bool _sameOrder(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  // ------------------------------------------------------------------- writes

  /// Records the ranking the worker just read, with the numbers behind it and
  /// the weight-set version they were computed under — the three things the
  /// server needs to re-score fairly and compare.
  static void confirm(FormSession session, NeedsScore live) {
    session.payload[suggestedProperty] = live.suggestedRanking;
    session.payload[normalizedProperty] = live.normalizedJson;
    session.payload[versionProperty] = live.weightSetVersion;

    // An override the worker made against the *old* suggestion is not
    // automatically their view of the new one, but silently discarding a
    // deliberate decision is worse than keeping it: re-confirming preserves
    // the order they chose and the justification they wrote, and the sectors
    // are the same five either way. If they no longer mean it, one drag or
    // "restore suggested" says so.
    session.persist();
  }

  /// Stores a reordering, or clears the override when the worker lands back on
  /// the suggested order. Clearing matters: the document hides the
  /// justification box on `final_ranking` being unanswered, so a no-op drag
  /// must not leave a required box demanding a reason for nothing.
  static void reorder(
    FormSession session,
    NeedsScore live,
    List<String> order,
  ) {
    final suggested = confirmedRanking(session.payload).isNotEmpty
        ? confirmedRanking(session.payload)
        : live.suggestedRanking;
    if (_sameOrder(order, suggested)) {
      reset(session);
      return;
    }
    session.payload[finalProperty] = order;
    session.persist();
  }

  /// Drops the override and the justification that only existed to explain it.
  static void reset(FormSession session) {
    session.payload.remove(finalProperty);
    session.payload.remove(justificationProperty);
    session.persist();
  }

  // -------------------------------------------------------------- validation

  @override
  bool isSatisfied(
    FieldSpec field,
    FormSchemaDoc doc,
    Map<String, dynamic> payload,
  ) {
    switch (field.property) {
      case suggestedProperty:
        // Payload-only, so the resume tile can ask it too: a confirmation
        // exists. Whether it is *stale* needs the weight-set and is checked in
        // [blocker], where the session has one.
        return confirmedRanking(payload).isNotEmpty;
      case finalProperty:
        // An override must say why (mirrors the server's own refusal in
        // `NeedsAssessmentService.set_override`).
        final override = overrideRanking(payload);
        if (override.isEmpty) return true;
        final why = payload[justificationProperty];
        return why is String && why.trim().isNotEmpty;
      default:
        return true;
    }
  }

  @override
  String? blocker(
    FieldSpec field,
    FormSession session,
    AppLocalizations l10n,
  ) {
    final live = liveScore(session);

    if (field.property == suggestedProperty) {
      // Nothing answered: confirming is impossible and the honest instruction
      // is to go and fill the sections in, not "confirm the priorities".
      if (live.isEmpty) return l10n.needsAnswerSectionsFirst;
      if (confirmedRanking(session.payload).isEmpty) {
        return l10n.needsConfirmPriorities;
      }
      if (!isCurrent(session.payload, live)) return l10n.needsScoresChanged;
      return null;
    }

    if (field.property == finalProperty &&
        !isSatisfied(field, session.doc, session.payload)) {
      return l10n.needsJustifyOverride;
    }
    return null;
  }

  // ------------------------------------------------------------- presentation

  @override
  Widget? build(
    BuildContext context,
    FieldSpec field,
    FormSession session,
    Map<String, dynamic> scope,
  ) {
    final hausa = Localizations.localeOf(context).languageCode == 'ha';
    final sectors = SectorPresentation.of(session.doc, hausa: hausa);
    final live = liveScore(session);

    return switch (field.property) {
      suggestedProperty => _SuggestedRankingView(
          field: field,
          session: session,
          live: live,
          sectors: sectors,
          hausa: hausa,
        ),
      finalProperty => _FinalRankingView(
          field: field,
          session: session,
          live: live,
          sectors: sectors,
          hausa: hausa,
        ),
      // A third computed field naming this rule is not ours to render.
      _ => null,
    };
  }
}

/// The score bars, plus the one action Section H asks of the worker.
class _SuggestedRankingView extends StatelessWidget {
  const _SuggestedRankingView({
    required this.field,
    required this.session,
    required this.live,
    required this.sectors,
    required this.hausa,
  });

  final FieldSpec field;
  final FormSession session;
  final NeedsScore live;
  final SectorPresentation sectors;
  final bool hausa;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;

    if (live.isEmpty) {
      return _NoticeCard(
        icon: Icons.checklist_rounded,
        tone: _NoticeTone.neutral,
        title: l10n.needsNoScoresYet,
        body: l10n.needsAnswerSectionsFirst,
      );
    }

    final confirmed = NeedsScoringRule.confirmedRanking(session.payload);
    final current = NeedsScoringRule.isCurrent(session.payload, live);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(field.labelFor(hausa: hausa), style: textTheme.titleMedium),
        const SizedBox(height: AppSpacing.xs),
        Text(
          l10n.needsDeficitExplainer,
          style: textTheme.bodyMedium?.copyWith(color: AppColors.inkMuted),
        ),
        const SizedBox(height: AppSpacing.m),
        SectorScoreBars(score: live, sectors: sectors),
        const SizedBox(height: AppSpacing.m),
        if (current)
          _NoticeCard(
            icon: Icons.check_circle_rounded,
            tone: _NoticeTone.done,
            title: l10n.needsScoresConfirmed,
            body: l10n.needsWeightSetVersion(live.weightSetVersion),
          )
        else ...[
          _NoticeCard(
            icon: Icons.info_outline_rounded,
            tone: _NoticeTone.attention,
            title: confirmed.isEmpty
                ? l10n.needsConfirmPriorities
                : l10n.needsScoresChanged,
            body: confirmed.isEmpty
                ? l10n.needsConfirmPrioritiesBody
                : l10n.needsScoresChangedBody,
          ),
          const SizedBox(height: AppSpacing.s),
          FilledButton.icon(
            onPressed: () {
              NeedsScoringRule.confirm(session, live);
              session.touch();
            },
            icon: const Icon(Icons.check_rounded),
            label: Text(l10n.needsConfirmAction),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
          ),
        ],
      ],
    );
  }
}

/// The final order, reorderable once there is a confirmed suggestion to
/// reorder. Before that it says so rather than offering a list built on
/// nothing.
class _FinalRankingView extends StatelessWidget {
  const _FinalRankingView({
    required this.field,
    required this.session,
    required this.live,
    required this.sectors,
    required this.hausa,
  });

  final FieldSpec field;
  final FormSession session;
  final NeedsScore live;
  final SectorPresentation sectors;
  final bool hausa;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;

    if (live.isEmpty || NeedsScoringRule.confirmedRanking(session.payload).isEmpty) {
      return const SizedBox.shrink();
    }

    final shown = NeedsScoringRule.shownRanking(session, live);
    final overridden =
        NeedsScoringRule.overrideRanking(session.payload).isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(field.labelFor(hausa: hausa), style: textTheme.titleMedium),
        const SizedBox(height: AppSpacing.xs),
        Text(
          // The document's own help ("Reorder to override the suggestion")
          // when it has one, so a rewording on the server reaches handsets.
          field.helpFor(hausa: hausa) ?? l10n.priorityReorderHint,
          style: textTheme.bodyMedium?.copyWith(color: AppColors.inkMuted),
        ),
        const SizedBox(height: AppSpacing.m),
        PriorityRankingList(
          ranking: shown,
          sectors: sectors,
          overridden: overridden,
          onReorder: (order) {
            NeedsScoringRule.reorder(session, live, order);
            session.touch();
          },
          onReset: () {
            NeedsScoringRule.reset(session);
            session.touch();
          },
        ),
      ],
    );
  }
}

enum _NoticeTone { neutral, attention, done }

/// A read-only explanation card, in the same shape the quadrant card
/// established: icon + title + body, colour never carrying the meaning alone.
class _NoticeCard extends StatelessWidget {
  const _NoticeCard({
    required this.icon,
    required this.tone,
    required this.title,
    required this.body,
  });

  final IconData icon;
  final _NoticeTone tone;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final (foreground, background) = switch (tone) {
      _NoticeTone.neutral => (AppColors.inkMuted, AppColors.surfaceDim),
      // The advisory palette, NOT the sync one: see AppColors. A teal "done"
      // card here would read as "sent to the server" on a record that is still
      // a draft.
      _NoticeTone.attention => (AppColors.noticeAction, AppColors.noticeActionBg),
      _NoticeTone.done => (AppColors.noticeSettled, AppColors.noticeSettledBg),
    };

    return Container(
      padding: const EdgeInsets.all(AppSpacing.m),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: foreground),
          const SizedBox(width: AppSpacing.m),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: textTheme.titleSmall?.copyWith(color: foreground),
                ),
                const SizedBox(height: AppSpacing.xs),
                // Wrapping, not ellipsized: Hausa runs ~20% longer than
                // English and these lines are the instruction, not a label.
                Text(body, style: textTheme.bodyMedium),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
