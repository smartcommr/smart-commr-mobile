import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../capture/domain/form_schema_doc.dart';
import '../../capture/presentation/computed_rule.dart';
import '../../capture/presentation/form_session.dart';

/// `rep05_gesi_total_v1` — REP-05's "Number of persons involved" total.
///
/// The sum of the four GESI counts (non-disability male/female, disability
/// male/female), written into the group's `total` so the payload carries what the
/// worker saw. Device-computed and **re-derived on the web** — the `revisit_summary`
/// discipline: the server never trusts a device total, it recomputes and compares.
///
/// Written post-frame from `build`, only when the stored value differs, and only
/// once at least one count is answered — an untouched block stays absent rather
/// than reading "0 persons".
class GesiTotalRule extends ComputedRule {
  const GesiTotalRule();

  static const ruleId = 'rep05_gesi_total_v1';

  static const parts = [
    'non_disability_male',
    'non_disability_female',
    'disability_male',
    'disability_female',
  ];

  @override
  bool handles(String id) => id == ruleId;

  /// The sum, or null when no count has been answered yet.
  static int? total(Map<String, dynamic> scope) {
    var answered = false;
    var sum = 0;
    for (final key in parts) {
      final value = scope[key];
      if (value is num) {
        answered = true;
        sum += value.toInt();
      }
    }
    return answered ? sum : null;
  }

  @override
  Widget? build(
    BuildContext context,
    FieldSpec field,
    FormSession session,
    Map<String, dynamic> scope,
  ) {
    final hausa = Localizations.localeOf(context).languageCode == 'ha';
    final sum = total(scope);
    final stored = scope[field.property];
    if (stored != sum) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // Re-read: another write may have landed between frames.
        final fresh = total(scope);
        if (scope[field.property] != fresh) session.write(scope, field, fresh);
      });
    }
    return Container(
      constraints: const BoxConstraints(minHeight: AppSpacing.touchMin),
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.m, vertical: AppSpacing.s),
      decoration: BoxDecoration(
        color: AppColors.surfaceDim,
        borderRadius: BorderRadius.circular(AppSpacing.radiusField),
      ),
      child: Row(
        children: [
          const Icon(Icons.calculate_rounded, color: AppColors.inkMuted),
          const SizedBox(width: AppSpacing.s),
          Expanded(child: Text(field.labelFor(hausa: hausa))),
          Text(
            sum == null ? '—' : '$sum',
            style: Theme.of(context).textTheme.titleLarge,
          ),
        ],
      ),
    );
  }
}
