import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../l10n/gen/app_localizations.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_spacing.dart';
import '../../theme/app_text_styles.dart';
import '../../utils/validation_l10n.dart';
import '../../utils/validators.dart';
import 'input_formatters.dart';

/// The standard labelled text field for capture forms (M-SYS-041).
///
/// Label above the box (survives long Hausa strings), large input type,
/// white card surface for sunlight contrast, and plain-language localized
/// errors shown with an icon — never colour alone. Validators come from
/// [Validators]; the mapping to task-language text happens here so no
/// screen ever hand-writes an error string.
class AppTextInput extends StatelessWidget {
  const AppTextInput({
    super.key,
    required this.label,
    this.controller,
    this.validator,
    this.formatters,
    this.keyboardType,
    this.helper,
    this.prefixText,
    this.suffixText,
    this.hint,
    this.onChanged,
    this.textInputAction,
    this.autofocus = false,
    this.maxLines = 1,
    this.textCapitalization = TextCapitalization.none,
  }) : minLines = null;

  /// Numeric capture on a number pad, digits only, ≥ 0 enforced.
  /// For precise values typed while stationary — walking counts use
  /// `CounterStepper`.
  ///
  /// `grouped` shows the value with thousands separators as it is typed
  /// (`1,250,000`, Phase 27). The text then carries commas, so the default
  /// validator and every reader must go through
  /// [ThousandsSeparatorInputFormatter.digitsOf] — which this constructor's
  /// default validator already does.
  AppTextInput.number({
    super.key,
    required this.label,
    this.controller,
    FieldValidator? validator,
    this.helper,
    this.prefixText,
    this.suffixText,
    this.hint,
    this.onChanged,
    this.textInputAction,
    this.autofocus = false,
    bool grouped = false,
  })  : validator = validator ??
            (grouped
                ? (String? value) => Validators.nonNegativeInt(value == null ? null : ThousandsSeparatorInputFormatter.digitsOf(value))
                : Validators.nonNegativeInt),
        formatters = [
          grouped ? const ThousandsSeparatorInputFormatter() : FilteringTextInputFormatter.digitsOnly,
        ],
        keyboardType = TextInputType.number,
        maxLines = 1,
        minLines = null,
        textCapitalization = TextCapitalization.none;

  /// Nigerian phone capture: phone keypad, 11-digit validation.
  AppTextInput.phone({
    super.key,
    required this.label,
    this.controller,
    FieldValidator? validator,
    this.helper,
    this.hint,
    this.onChanged,
    this.textInputAction,
    this.autofocus = false,
  })  : validator = validator ?? Validators.ngPhone,
        formatters = [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(11),
        ],
        keyboardType = TextInputType.phone,
        prefixText = null,
        suffixText = null,
        maxLines = 1,
        minLines = null,
        textCapitalization = TextCapitalization.none;

  /// Long-form answers (`longtext`): grows to [maxLines] before scrolling,
  /// newline-friendly keyboard. The voice-note companion joins in Phase 11.
  const AppTextInput.multiline({
    super.key,
    required this.label,
    this.controller,
    this.validator,
    this.helper,
    this.hint,
    this.onChanged,
    this.autofocus = false,
    this.maxLines = 5,
  })  : formatters = null,
        keyboardType = TextInputType.multiline,
        textInputAction = TextInputAction.newline,
        prefixText = null,
        suffixText = null,
        minLines = 3,
        textCapitalization = TextCapitalization.sentences;

  final String label;
  final TextEditingController? controller;
  final FieldValidator? validator;
  final List<TextInputFormatter>? formatters;
  final TextInputType? keyboardType;
  final String? helper;
  final String? prefixText;
  final String? suffixText;
  final String? hint;
  final ValueChanged<String>? onChanged;
  final TextInputAction? textInputAction;
  final bool autofocus;
  final int maxLines;
  final int? minLines;

  /// The keyboard's capitalization hint. A *hint* only — a name field pairs it
  /// with [CapitalizeWordsInputFormatter] so the rule holds whatever keyboard the
  /// worker uses (Phase 27).
  final TextCapitalization textCapitalization;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    // The label is drawn above the box; this makes it *belong* to the box in
    // the semantics tree, which is a different thing and does not happen by
    // default. Unmerged, the label is a sibling node the platform has no way
    // to associate with the field, so an assistive technology reading the
    // field alone has nothing to announce.
    //
    // Observed on-device 2026-07-27: before this, the profile section's
    // `Text` labels reached Android as empty nodes beside their inputs; after
    // it, each label/field pair arrives as one node. **What this does not
    // change** is the uiautomator XML dump, which still shows text boxes with
    // an empty `content-desc` and `NAF="true"` — Flutter maps a text field's
    // semantic label to Android's `hintText`, and the dump has no column for
    // hints. So the durability harness cannot address these fields by name
    // (see `ui_fill` in tool/durability/adb_lib.sh), and the TalkBack-level
    // behaviour has not been measured here either way.
    //
    // `labelText` in the InputDecoration would associate them too, but it
    // floats the label into the box, and a label above the box is what makes
    // Hausa's ~20% longer strings fit (M-SYS-040/041).
    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: AppTextStyles.label.copyWith(color: AppColors.inkMuted),
          ),
          const SizedBox(height: AppSpacing.chipGap),
          TextFormField(
            controller: controller,
            validator: validator == null
                ? null
                : (value) => validator!(value)?.text(l10n),
            autovalidateMode: AutovalidateMode.onUserInteraction,
            inputFormatters: formatters,
            keyboardType: keyboardType,
            textCapitalization: textCapitalization,
            maxLines: maxLines,
            minLines: minLines,
            onChanged: onChanged,
            textInputAction: textInputAction,
            autofocus: autofocus,
            style: AppTextStyles.fieldValue.copyWith(color: AppColors.ink),
            decoration: InputDecoration(
              hintText: hint,
              hintStyle:
                  AppTextStyles.fieldValue.copyWith(color: AppColors.inkMuted),
              helperText: helper,
              helperStyle:
                  AppTextStyles.helper.copyWith(color: AppColors.inkMuted),
              helperMaxLines: 3,
              prefixText: prefixText,
              suffixText: suffixText,
              filled: true,
              fillColor: AppColors.surfaceCard,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.pinGap,
                vertical: AppSpacing.stackGap,
              ),
              // The error text is the darker red and the border the brighter
              // one, as drawn: the words have to pass contrast on white, the
              // 2 dp rule only has to be seen.
              errorStyle: AppTextStyles.label
                  .copyWith(color: AppColors.statusAttention),
              errorMaxLines: 3,
              border: _border(AppColors.outline, AppSpacing.strokeField),
              enabledBorder: _border(AppColors.outline, AppSpacing.strokeField),
              focusedBorder:
                  _border(AppColors.primary, AppSpacing.strokeSelected),
              errorBorder: _border(
                  AppColors.statusAttentionDot, AppSpacing.strokeSelected),
              focusedErrorBorder: _border(
                  AppColors.statusAttentionDot, AppSpacing.strokeSelected),
            ),
          ),
        ],
      ),
    );
  }

  OutlineInputBorder _border(Color color, double width) => OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppSpacing.radiusField),
        borderSide: BorderSide(color: color, width: width),
      );
}
