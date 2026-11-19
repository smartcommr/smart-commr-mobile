import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_decorations.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/utils/app_dates.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../domain/form_schema_doc.dart';
import '../domain/other_text.dart';
import '../domain/visible_when.dart';
import 'form_session.dart';

/// The wizard's review step (BUILD_PLAN 3.4): every answer grouped by
/// section, with a jump-edit back to the step that owns it.
///
/// Nobody should submit a nine-step form on faith. Unanswered fields say so
/// plainly instead of showing a blank, and required gaps read in the
/// attention colour *and* in words.
class ReviewSummary extends StatelessWidget {
  const ReviewSummary({
    super.key,
    required this.session,
    this.onJumpToStep,
  });

  final FormSession session;

  /// Called with the section's step index — the wizard moves there. Null for a
  /// read-only view of a record already sent: no Edit buttons, and no
  /// "required" flags, since the answers are no longer the worker's to change.
  final ValueChanged<int>? onJumpToStep;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hausa = Localizations.localeOf(context).languageCode == 'ha';
    final sections = session.doc.sections;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < sections.length; i++) ...[
          // "1 · Bio-data", in the accent, as the design heads each group.
          // The number is the same idea as the section hub's badge: it tells a
          // worker where this group sits in the form they just filled, which
          // matters most on the one screen that shows all of it at once.
          //
          // Edit stays **per section**, not per row as the design draws it. The
          // wizard navigates by step, so a per-row control would have to jump to
          // the step anyway — three buttons that all go to the same place, on a
          // screen already dense with answers.
          Row(
            children: [
              Expanded(
                child: Text(
                  '${i + 1} · ${sections[i].labelFor(hausa: hausa)}',
                  style: AppTextStyles.overline
                      .copyWith(color: AppColors.primary),
                ),
              ),
              if (onJumpToStep != null)
                TextButton.icon(
                  onPressed: () => onJumpToStep!(i),
                  icon: const Icon(Icons.edit_rounded, size: 16),
                  label: Text(l10n.reviewChange),
                ),
            ],
          ),
          for (final field in sections[i].fields)
            if (isVisible(field.visibleWhen, session.payload))
              _AnswerRow(
                label: field.labelFor(hausa: hausa),
                value: answerText(
                  session: session,
                  field: field,
                  scope: session.payload,
                  hausa: hausa,
                  l10n: l10n,
                ),
                missing: onJumpToStep != null &&
                    field.required &&
                    session.validator
                        .issuesForField(field, session.payload)
                        .isNotEmpty,
              ),
          const SizedBox(height: AppSpacing.l),
        ],
      ],
    );
  }
}

class _AnswerRow extends StatelessWidget {
  const _AnswerRow({
    required this.label,
    required this.value,
    required this.missing,
  });

  final String label;
  final String? value;
  final bool missing;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    // Label above value, each pair on its own card — the design's `review row`.
    //
    // This was two columns sharing a line, which forced a long Hausa label and a
    // long answer to compete for the same width and made both wrap. Stacked,
    // each gets the full width, and the answer — which is what the worker is
    // checking — is the heavier of the two.
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.chipGap - 1),
      child: Container(
        width: double.infinity,
        decoration: AppDecorations.card(),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.stackGap,
          vertical: AppSpacing.tightGap + 2,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: AppTextStyles.labelSmall
                  .copyWith(color: AppColors.inkMuted),
            ),
            Text(
              value ?? l10n.reviewNotAnswered,
              style: AppTextStyles.cardTitle.copyWith(
                color: value == null
                    ? (missing ? AppColors.statusAttention : AppColors.inkMuted)
                    : AppColors.ink,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A field's answer as the worker should read it back: option labels, not
/// codes; reference names, not ids; a count for a card list. Null means
/// unanswered.
String? answerText({
  required FormSession session,
  required FieldSpec field,
  required Map<String, dynamic> scope,
  required bool hausa,
  required AppLocalizations l10n,
}) {
  final value = scope[field.property];

  switch (field.widget) {
    case FieldWidget.geoCascade:
      final names = [
        for (final member in field.children)
          if (scope[member.property] case final String code)
            session.referenceName(code) ?? code,
      ];
      return names.isEmpty ? null : names.join(' › ');

    case FieldWidget.repeatableGroup:
      final items = session.itemsOf(scope, field);
      return items.isEmpty ? null : l10n.repeatableCount(items.length);

    case FieldWidget.group:
      final nested = value is Map<String, dynamic> ? value : const {};
      final answered = [
        for (final child in field.children)
          if (nested[child.property] != null)
            child.labelFor(hausa: hausa),
      ];
      return answered.isEmpty ? null : answered.join(', ');

    case FieldWidget.reference:
      return value is String
          ? (session.referenceName(value) ?? value)
          : null;

    case FieldWidget.yesNo:
      return switch (value) {
        true => session.catalog.labelFor('yes', hausa: hausa),
        false => session.catalog.labelFor('no', hausa: hausa),
        final String code => session.catalog.labelFor(code, hausa: hausa),
        _ => null,
      };

    case FieldWidget.selectMulti:
      if (value is! List || value.isEmpty) return null;
      return [
        for (final code in value.whereType<String>())
          OtherText.labelFor(code, session.catalog, hausa: hausa),
      ].join(', ');

    case FieldWidget.selectOne:
      return value is String
          ? session.catalog.labelFor(value, hausa: hausa)
          : null;

    case FieldWidget.date || FieldWidget.dateTime:
      final parsed = value is String ? DateTime.tryParse(value) : null;
      return parsed == null ? null : AppDates.long(parsed, l10n, hausa: hausa);

    case FieldWidget.computed:
      return value == null ? l10n.fieldComputed : '$value';

    case FieldWidget.geoPoint ||
        FieldWidget.photo ||
        FieldWidget.voiceNote ||
        FieldWidget.signature ||
        FieldWidget.dateRange:
      return l10n.fieldAvailableSoon;

    default:
      if (value == null) return null;
      final text = '$value';
      return text.trim().isEmpty ? null : text;
  }
}
