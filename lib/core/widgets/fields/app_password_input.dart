import 'package:flutter/material.dart';

import '../../../l10n/gen/app_localizations.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_spacing.dart';
import '../../theme/app_text_styles.dart';
import '../../utils/validators.dart';

/// A password box with a show/hide toggle.
///
/// Lifted out of `login_screen.dart` in 12.1, when the re-auth screen needed the
/// same control. Two copies of a field is how one of them quietly stops matching
/// the other — the same reasoning that deleted `ui_screen`'s duplicate dump
/// parser in Phase 11, where the fix landed in one copy and the bug lived on in
/// the other.
class AppPasswordInput extends StatefulWidget {
  const AppPasswordInput({
    super.key,
    required this.controller,
    required this.label,
    this.validator,
    this.textInputAction,
  });

  final TextEditingController controller;
  final String label;
  final String? Function(String?)? validator;
  final TextInputAction? textInputAction;

  @override
  State<AppPasswordInput> createState() => _AppPasswordInputState();
}

class _AppPasswordInputState extends State<AppPasswordInput> {
  var _obscured = true;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(widget.label,
            style: AppTextStyles.label.copyWith(color: AppColors.inkMuted)),
        const SizedBox(height: AppSpacing.chipGap),
        TextFormField(
          controller: widget.controller,
          obscureText: _obscured,
          textInputAction: widget.textInputAction,
          validator: widget.validator ??
              (v) => Validators.required(v) == null
                  ? null
                  : AppLocalizations.of(context).validationRequired,
          style: AppTextStyles.fieldValue.copyWith(color: AppColors.ink),
          decoration: InputDecoration(
            // Borders, radius and stroke come from the theme's
            // inputDecorationTheme, so this field and AppTextInput cannot
            // drift apart.
            filled: true,
            fillColor: AppColors.surfaceCard,
            suffixIcon: IconButton(
              onPressed: () => setState(() => _obscured = !_obscured),
              // The reveal toggle keeps a full-size tap target even though the
              // glyph shrank to the design's 18: it is hit with a thumb, often
              // after a failed sign-in.
              constraints: const BoxConstraints(
                minWidth: AppSpacing.touchMin,
                minHeight: AppSpacing.touchMin,
              ),
              icon: Icon(
                _obscured
                    ? Icons.visibility_rounded
                    : Icons.visibility_off_rounded,
                size: 18,
                color: AppColors.inkMuted,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
