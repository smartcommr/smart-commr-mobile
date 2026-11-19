import 'package:flutter/material.dart';

import '../../../core/services/campaign_crosschecks.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../capture/domain/form_schema_doc.dart';
import '../../capture/presentation/computed_rule.dart';
import '../../capture/presentation/form_session.dart';

/// `rep07_day_summary_v1` — the paper tally sheet's summary blocks, computed on
/// the handset from the draft as it stands (backend phase 47, M-REP-010).
///
/// The one question a vaccinator is asked at the end of a round is "how many",
/// and the paper answers it with a totals row, a marks row, the zero-dose boxes,
/// the vial arithmetic and the revisit strategy block. This is that, live, on the
/// last tile of the day workspace, so the worker checks the day before one Submit
/// rather than discovering the sums on the web.
///
/// Read-only and never a blocker: the server ignores whatever the payload carries
/// under `day_summary` and derives every figure itself on approval. Two numbers on
/// two screens that disagree would be worse than none, so the arithmetic here is
/// the same the export prints — sums over the cards, sites and revisit rows, and
/// the vial balance from [checkTally]'s inputs.
class CampaignDaySummaryRule extends ComputedRule {
  const CampaignDaySummaryRule();

  static const ruleId = 'rep07_day_summary_v1';

  @override
  bool handles(String id) => id == ruleId;

  @override
  Widget? build(
    BuildContext context,
    FieldSpec field,
    FormSession session,
    Map<String, dynamic> scope,
  ) =>
      _DaySummaryCard(session: session);
}

class _DaySummaryCard extends StatelessWidget {
  const _DaySummaryCard({required this.session});

  final FormSession session;

  static int _int(Object? v) =>
      v is num ? v.toInt() : int.tryParse((v ?? '').toString()) ?? 0;

  static List<Map<String, dynamic>> _rows(Object? v) =>
      v is List ? [for (final r in v) if (r is Map<String, dynamic>) r] : const [];

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hausa = Localizations.localeOf(context).languageCode == 'ha';
    final textTheme = Theme.of(context).textTheme;
    final payload = session.payload;

    final households = _rows(payload['households']);
    final sites = _rows(payload['out_of_house_sites']);
    final revisits = _rows(payload['revisits']);

    if (households.isEmpty && sites.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: AppSpacing.s),
        child: Text(l10n.daySummaryEmpty,
            style: textTheme.bodyMedium?.copyWith(color: AppColors.inkMuted)),
      );
    }

    int sum(List<Map<String, dynamic>> rows, String key) =>
        rows.fold(0, (t, r) => t + _int(r[key]));

    final u5 = sum(households, 'children_u5');
    final immunized = sum(households, 'children_immunized');
    final zd0 = sum(households, 'zero_dose_0_11');
    final zd1 = sum(households, 'zero_dose_12_59');
    final absent = sum(households, 'children_absent');
    final noncompliant = sum(households, 'children_noncompliant');
    final marks = sum(sites, 'children_immunized');
    final coverage = u5 == 0 ? null : (immunized * 100 / u5).round();

    // Marks by site type, labelled from the option list the device already holds.
    final bySite = <String, int>{};
    for (final site in sites) {
      final code = (site['site_type'] ?? 'other').toString();
      bySite[code] = (bySite[code] ?? 0) + _int(site['children_immunized']);
    }

    // The revisit strategy block: flagged households, resolved same-day.
    final flagged = <String>{
      for (var i = 0; i < households.length; i++)
        if (_int(households[i]['children_absent']) +
                _int(households[i]['children_noncompliant']) >
            0)
          '${_int(households[i]['n']) > 0 ? _int(households[i]['n']) : i + 1}',
    };
    var resolved = 0;
    for (final row in revisits) {
      if (flagged.contains((row['household_number'] ?? '').toString().trim()) &&
          isYes(row['revisited']) &&
          _int(row['children_immunized_on_revisit']) > 0) {
        resolved += 1;
      }
    }

    final lines = <(String, String)>[
      (l10n.daySummaryHouseholds, '${households.length}'),
      (l10n.daySummaryUnder5, '$u5'),
      (l10n.daySummaryImmunized, '$immunized'),
      (l10n.daySummaryCoverage, coverage == null ? '—' : '$coverage%'),
      (l10n.daySummaryMarks, '$marks'),
      for (final entry in bySite.entries)
        ('  ${session.catalog.labelFor(entry.key, hausa: hausa)}', '${entry.value}'),
      (l10n.daySummaryZeroDose, '$zd0 / $zd1'),
      (l10n.daySummaryAbsent, '$absent'),
      (l10n.daySummaryNoncompliant, '$noncompliant'),
    ];

    final vials = <String>[
      for (final row in _rows(payload['vaccine_accountability']))
        if ((row['vaccine'] ?? '').toString().isNotEmpty)
          l10n.daySummaryVials(
            session.catalog.labelFor(row['vaccine'].toString(), hausa: hausa),
            _int(row['vials_received']),
            _int(row['vials_used']),
            _int(row['vials_returned']),
            _int(row['vials_received']) -
                _int(row['vials_used']) -
                _int(row['vials_returned']),
          ),
    ];

    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s),
      child: Container(
        key: const ValueKey('day-summary'),
        padding: const EdgeInsets.all(AppSpacing.m),
        decoration: BoxDecoration(
          color: AppColors.surfaceDim,
          borderRadius: BorderRadius.circular(AppSpacing.s),
          border: Border.all(color: AppColors.outlineFaint),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l10n.daySummaryTitle, style: textTheme.titleMedium),
            const SizedBox(height: AppSpacing.s),
            for (final (label, value) in lines)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(label,
                          style: textTheme.bodyMedium
                              ?.copyWith(color: AppColors.inkMuted)),
                    ),
                    Text(value,
                        key: ValueKey('day-summary-$label'),
                        style: textTheme.titleSmall),
                  ],
                ),
              ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              l10n.daySummaryRevisits(flagged.length, resolved,
                  flagged.length - resolved < 0 ? 0 : flagged.length - resolved),
              style: textTheme.bodyMedium,
            ),
            for (final line in vials) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(line, style: textTheme.bodyMedium),
            ],
          ],
        ),
      ),
    );
  }
}
