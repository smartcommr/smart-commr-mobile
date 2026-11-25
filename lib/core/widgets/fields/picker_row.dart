import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../l10n/gen/app_localizations.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_decorations.dart';
import '../../theme/app_spacing.dart';
import '../../theme/app_text_styles.dart';

/// What a picker offers: the [value] an answer stores (an entity id for
/// reference fields, an option code for choice lists) and the [name] the
/// worker reads.
typedef PickOption = ({String value, String name});

/// A ≥56 dp row that opens a searchable, offline-complete list.
///
/// The design system's sanctioned "dropdown as a last resort": long
/// reference lists (37 states, 774 LGAs) and `appearance: dropdown` option
/// lists both land here, so one control carries every long list in the app
/// and the search behaviour is learned once (M-SYS-041).
class PickerRow extends StatelessWidget {
  const PickerRow({
    super.key,
    required this.label,
    required this.selectionLabel,
    required this.load,
    required this.onPicked,
    this.enabled = true,
    this.helper,
    this.icon = Icons.list_rounded,
  });

  /// The glyph on the leading plate.
  ///
  /// Defaults to a neutral list, because that is what this control always is:
  /// a long list you choose one thing from. It briefly defaulted to a map pin —
  /// copied from the design, whose `field/picker` example happens to be a State
  /// picker — which put a location marker beside "Age category" on the
  /// stakeholder form. Seen on hardware. The geo pickers pass the pin
  /// explicitly, because for them it is true.

  final String label;

  /// The chosen option's name, or null for the "Tap to choose" placeholder.
  final String? selectionLabel;

  /// Loaded when the row is tapped — reads stay off the build path.
  final Future<List<PickOption>> Function() load;

  final ValueChanged<PickOption> onPicked;
  final bool enabled;
  final String? helper;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      value: selectionLabel ?? l10n.fieldChoose,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: enabled ? () => _openSheet(context) : null,
              borderRadius: BorderRadius.circular(AppSpacing.radiusField),
              child: Container(
                constraints:
                    const BoxConstraints(minHeight: AppSpacing.touchMin),
                // The picker carries its label *inside* the row, above the
                // value — unlike AppTextInput, which puts it above the box.
                // The difference is deliberate in the design: a picker always
                // has a value to show, so the caption can sit small above it,
                // whereas an empty text field would leave the label floating
                // over nothing.
                decoration: BoxDecoration(
                  color: enabled ? AppColors.surfaceCard : AppColors.surfaceDim,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusField),
                  border: Border.all(
                    color: AppColors.outlineFaint,
                    width: AppSpacing.strokeField,
                  ),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.pinGap,
                  vertical: AppSpacing.tightGap,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 30,
                      height: 30,
                      decoration: AppDecorations.iconPlate(
                          active: enabled && selectionLabel != null),
                      child: Icon(
                        icon,
                        size: 16,
                        color: enabled && selectionLabel != null
                            ? AppColors.onPrimaryContainer
                            : AppColors.inkMuted,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.keypadGap),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            label,
                            style: AppTextStyles.labelSmall
                                .copyWith(color: AppColors.inkMuted),
                          ),
                          Text(
                            selectionLabel ?? l10n.fieldChoose,
                            style: AppTextStyles.tileTitle.copyWith(
                              color: selectionLabel == null
                                  ? AppColors.inkMuted
                                  : AppColors.ink,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpacing.tightGap),
                    Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 18,
                      color: enabled
                          ? AppColors.inkMuted
                          : AppColors.outlineFaint,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (helper != null) ...[
            const SizedBox(height: AppSpacing.chipGap),
            Text(
              helper!,
              style: AppTextStyles.helper.copyWith(color: AppColors.inkMuted),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _openSheet(BuildContext context) async {
    // Drop text focus first. Left focused, the field regains it when the picker
    // closes, the keyboard reopens, and Gboard commits a suggestion into it —
    // "08035556677 to" on a handset, 2026-11-23. Unfocusing also saves it.
    FocusManager.instance.primaryFocus?.unfocus();
    unawaited(HapticFeedback.selectionClick());
    final options = await load();
    if (!context.mounted) return;
    final picked = await showModalBottomSheet<PickOption>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(AppSpacing.radiusSheet)),
      ),
      builder: (_) => SearchablePickerSheet(title: label, options: options),
    );
    if (picked != null) onPicked(picked);
  }
}

/// The searchable list a [PickerRow] opens. Public so a screen can offer the
/// same list from a different affordance (e.g. a project switch sheet).
class SearchablePickerSheet extends StatefulWidget {
  const SearchablePickerSheet({
    super.key,
    required this.title,
    required this.options,
  });

  final String title;
  final List<PickOption> options;

  @override
  State<SearchablePickerSheet> createState() => _SearchablePickerSheetState();
}

class _SearchablePickerSheetState extends State<SearchablePickerSheet> {
  var _query = '';

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;
    final filtered = _query.isEmpty
        ? widget.options
        : widget.options
            .where((o) => o.name.toLowerCase().contains(_query.toLowerCase()))
            .toList();

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: AppSpacing.gutter,
          right: AppSpacing.gutter,
          top: AppSpacing.m,
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.title, style: textTheme.titleLarge),
            const SizedBox(height: AppSpacing.m),
            TextField(
              autofocus: false,
              onChanged: (q) => setState(() => _query = q),
              decoration: InputDecoration(
                hintText: l10n.pickerSearchHint,
                prefixIcon: const Icon(Icons.search_rounded),
                filled: true,
                fillColor: AppColors.surfaceCard,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppSpacing.radiusField),
                  borderSide: const BorderSide(color: AppColors.outlineFaint),
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.s),
            Flexible(
              child: filtered.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(AppSpacing.l),
                      child: Text(
                        l10n.pickerNoMatches,
                        style: textTheme.bodyLarge
                            ?.copyWith(color: AppColors.inkMuted),
                      ),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: filtered.length,
                      itemBuilder: (context, i) {
                        final option = filtered[i];
                        return InkWell(
                          onTap: () => Navigator.of(context).pop(option),
                          child: Container(
                            constraints: const BoxConstraints(
                                minHeight: AppSpacing.touchMin),
                            alignment: Alignment.centerLeft,
                            padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.s),
                            child:
                                Text(option.name, style: textTheme.bodyLarge),
                          ),
                        );
                      },
                    ),
            ),
            const SizedBox(height: AppSpacing.m),
          ],
        ),
      ),
    );
  }
}
