import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/utils/app_dates.dart';
import '../../../core/widgets/big_primary_button.dart';
import '../../../core/widgets/big_segmented.dart';
import '../../../core/widgets/choice_tile.dart';
import '../../../core/widgets/fields/app_text_input.dart';
import '../../../features/capture/data/option_catalog.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../domain/tracker_kind.dart';
import '../domain/tracker_row_view.dart';
import 'row_history_sheet.dart';

/// MON-01's row update sheet (M-MON01-020): status, comments, start/end dates.
///
/// Only these four. The rest of the row — activity, objective, MOV, who is
/// responsible — is auto-populated from the action plan, and a handset that
/// could rewrite it would let one worker quietly redefine the activity everyone
/// else is reporting against. They are shown, read-only, so the worker knows
/// which row they are answering for.
class RowUpdateSheet extends StatefulWidget {
  const RowUpdateSheet({
    super.key,
    required this.row,
    required this.config,
    required this.statusChoices,
  });

  /// Which tracker's columns to ask for — MON-01's status/dates/comments, MON-03's
  /// status/activity date/follow-up action. The sheet builds its controls from
  /// `config.editable` rather than from a literal list, so the two kinds cannot
  /// disagree with the delta they produce.
  final TrackerKindConfig config;

  final TrackerRowView row;

  /// The live `plan_activity_status` options, plus this row's own code when the list
  /// no longer offers it. Passed in rather than read here: the sheet is built inside
  /// `showModalBottomSheet`, and doing database work in a modal builder is how a sheet
  /// ends up rendering empty on its first frame.
  final List<OptionChoice> statusChoices;

  @override
  State<RowUpdateSheet> createState() => _RowUpdateSheetState();
}

class _RowUpdateSheetState extends State<RowUpdateSheet> {
  late String? _status = widget.row.status;

  /// Per-column state, keyed by the column the config named. Keyed rather than
  /// named, because which columns exist is the config's answer and not this
  /// widget's — a `_comments` field here would be MON-01's shape leaking back in.
  final Map<String, TextEditingController> _notes = {};
  final Map<String, DateTime?> _dates = {};

  @override
  void initState() {
    super.initState();
    for (final field in widget.config.editable) {
      switch (field.type) {
        case TrackerFieldType.note:
          _notes[field.key] =
              TextEditingController(text: widget.row.text(field.key) ?? '');
        case TrackerFieldType.date:
          _dates[field.key] = _parse(widget.row.text(field.key));
        case TrackerFieldType.status:
        case TrackerFieldType.fact:
          break;
      }
    }
  }

  @override
  void dispose() {
    for (final controller in _notes.values) {
      controller.dispose();
    }
    super.dispose();
  }

  static DateTime? _parse(String? value) =>
      value == null ? null : DateTime.tryParse(value);

  static String _iso(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-'
      '${value.month.toString().padLeft(2, '0')}-'
      '${value.day.toString().padLeft(2, '0')}';

  /// Exactly the columns the config names — which is what keeps the delta and the
  /// sheet in step. `changesFrom` narrows it again against the row's own base.
  Map<String, dynamic> get _proposed => {
        for (final field in widget.config.editable)
          field.key: switch (field.type) {
            TrackerFieldType.status => _status ?? '',
            TrackerFieldType.note => _notes[field.key]!.text.trim(),
            TrackerFieldType.date =>
              _dates[field.key] == null ? '' : _iso(_dates[field.key]!),
            TrackerFieldType.fact => '',
          },
      };

  Future<void> _pickDate(String key) async {
    final now = DateTime.now();
    final initial = _dates[key] ?? now;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      // Wide but not unbounded: a tracker row is an activity in a programme
      // year, and a fixed bound here would rot the way a `date` widget's
      // min/max does (the trap Phase 8's age rule avoided).
      firstDate: DateTime(now.year - 3),
      lastDate: DateTime(now.year + 3),
    );
    if (picked == null) return;
    setState(() => _dates[key] = picked);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final hausa =
        !AppDates.intlKnows(Localizations.localeOf(context).languageCode);
    final row = widget.row;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.gutter),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(row.activity ?? l10n.trackerUntitledActivity,
                  style: theme.textTheme.titleLarge),
              if (row.communityName != null)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs),
                  child: Text(row.communityName!,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      )),
                ),

              // The refreshed row, when somebody else got there first. Shown
              // before the fields, because it changes what the worker should
              // type — M-MON01-030's "refreshed row shown, re-apply your change".
              if (row.needsReapply) ...[
                const SizedBox(height: AppSpacing.m),
                _ReapplyNotice(row: row, statusChoices: widget.statusChoices),
              ],

              // Built from the config, in its order. MON-01 shows status, two dates
              // and comments; MON-03 status, one date and a follow-up action. The
              // dates go side by side when a kind has two of them and full width
              // when it has one, so neither reads as a half-empty row.
              ..._editableControls(l10n, hausa: hausa, theme: theme),

              const SizedBox(height: AppSpacing.l),
              _ReadOnlyFacts(row: row, config: widget.config),

              // Provenance, off the save path: read live, never stored, and the Save
              // button above behaves identically when the server cannot be reached.
              // `''` is the sentinel for "the inbox sent no community", and without
              // one there is no endpoint to address.
              if (row.communityId.isNotEmpty)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    onPressed: () => _openHistory(l10n),
                    icon: const Icon(Icons.history_rounded),
                    label: Text(l10n.trackerHistoryOpen),
                  ),
                ),

              const SizedBox(height: AppSpacing.l),
              BigPrimaryButton(
                label: l10n.trackerSaveUpdate,
                // Validation is recomputed at tap time, never captured at build
                // time: a `ChangeNotifier`-free sheet still writes text
                // silently, and a value read during build goes stale (gotcha 5).
                onPressed: () => Navigator.of(context).pop(_proposed),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openHistory(AppLocalizations l10n) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => RowHistorySheet(
        // The **server** id: a tracker row's `communityId` comes from the inbox, and
        // the endpoint is addressed by the server's community.
        communityId: widget.row.communityId,
        rowId: widget.row.rowId,
        config: widget.config,
        // Every column this kind names, editable and planning alike — a history
        // trail shows changes the web made too, and those reach columns no handset
        // writes. Anything still unnamed falls back to its key.
        fieldLabels: widget.config.fieldLabels(l10n),
        statusChoices: widget.statusChoices,
      ),
    );
  }

  /// The editable controls the config names, in its order.
  List<Widget> _editableControls(
    AppLocalizations l10n, {
    required bool hausa,
    required ThemeData theme,
  }) {
    final dates = widget.config.editable
        .where((f) => f.type == TrackerFieldType.date)
        .toList();
    final out = <Widget>[];

    for (final field in widget.config.editable) {
      switch (field.type) {
        case TrackerFieldType.status:
          out.addAll([
            const SizedBox(height: AppSpacing.l),
            Text(field.label(l10n), style: theme.textTheme.titleSmall),
            const SizedBox(height: AppSpacing.s),
            _statusControl(l10n),
          ]);
        case TrackerFieldType.date:
          // The pair renders once, at the first of them, so two dates share a row.
          if (field.key != dates.first.key) break;
          out.addAll([
            const SizedBox(height: AppSpacing.l),
            Row(children: [
              for (final date in dates) ...[
                if (date.key != dates.first.key)
                  const SizedBox(width: AppSpacing.m),
                Expanded(
                  child: _DateField(
                    label: date.label(l10n),
                    value: _dates[date.key],
                    hausa: hausa,
                    onTap: () => _pickDate(date.key),
                    onClear: () => setState(() => _dates[date.key] = null),
                  ),
                ),
              ],
            ]),
          ]);
        case TrackerFieldType.note:
          out.addAll([
            const SizedBox(height: AppSpacing.l),
            AppTextInput(
              label: field.label(l10n),
              controller: _notes[field.key]!,
              maxLines: 4,
            ),
          ]);
        case TrackerFieldType.fact:
          break;
      }
    }
    return out;
  }

  /// The status field, sized to however many options the list holds.
  ///
  /// `BigSegmented` asserts 2-3 options and that assert is load-bearing — four
  /// segments of Hausa on a 360 dp row is the clip class `hausa_layout_test` exists to
  /// catch — so this mirrors the renderer's own rule (`field_view.dart`) and falls back
  /// to tiles instead of relaxing it.
  Widget _statusControl(AppLocalizations l10n) {
    final choices = widget.statusChoices;
    if (choices.isEmpty) {
      // Nothing to offer yet. `_status` is deliberately left alone, so saving a
      // comment cannot clear a status the device simply has not synced the list for.
      return Text(
        l10n.trackerStatusUnavailable,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
      );
    }
    if (choices.length >= 2 && choices.length <= 3) {
      return BigSegmented<String>(
        value: _status,
        options: [
          for (final choice in choices)
            SegmentOption(value: choice.code, label: choice.label),
        ],
        onChanged: (value) => setState(() => _status = value),
      );
    }
    return Column(
      children: [
        for (final choice in choices)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.s),
            child: ChoiceTile(
              label: choice.label,
              selected: _status == choice.code,
              onTap: () => setState(() => _status = choice.code),
            ),
          ),
      ],
    );
  }
}

/// What the server has now, and what the worker had tried to save.
class _ReapplyNotice extends StatelessWidget {
  const _ReapplyNotice({required this.row, required this.statusChoices});

  final TrackerRowView row;
  final List<OptionChoice> statusChoices;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final server = row.staleServerRow ?? const {};
    return Container(
      padding: const EdgeInsets.all(AppSpacing.m),
      decoration: BoxDecoration(
        // The advisory palette, not a status colour: this is something to act
        // on, and it is not a sync state (M-UI-005, and the Phase 7 mistake).
        color: AppColors.noticeActionBg,
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const Icon(Icons.sync_problem_rounded,
                size: 20, color: AppColors.noticeAction),
            const SizedBox(width: AppSpacing.s),
            Expanded(
              child: Text(l10n.trackerReapplyTitle,
                  style: theme.textTheme.titleSmall
                      ?.copyWith(color: AppColors.noticeAction)),
            ),
          ]),
          const SizedBox(height: AppSpacing.s),
          Text(l10n.trackerReapplyBody, style: theme.textTheme.bodyMedium),
          const SizedBox(height: AppSpacing.s),
          // The other person's values, plainly. Without these the worker is
          // being asked to re-decide with nothing new to go on.
          Text(
            l10n.trackerReapplyServerNow(
              _label(server['status'], l10n),
              (server['comments'] ?? '').toString().trim().isEmpty
                  ? l10n.trackerNoComment
                  : server['comments'].toString().trim(),
            ),
            style: theme.textTheme.bodyMedium,
          ),
        ],
      ),
    );
  }

  /// Resolved through the option list, so the server's value reads as words even when
  /// it is a code this release never knew about — the whole point of the notice is
  /// showing what somebody else put there.
  String _label(Object? code, AppLocalizations l10n) {
    final value = (code ?? '').toString();
    if (value.isEmpty) return l10n.trackerNoStatus;
    for (final choice in statusChoices) {
      if (choice.code == value) return choice.label;
    }
    return OptionCatalog.humanize(value);
  }
}

/// The planning columns, read-only — they say which activity this is.
class _ReadOnlyFacts extends StatelessWidget {
  const _ReadOnlyFacts({required this.row, required this.config});

  final TrackerRowView row;
  final TrackerKindConfig config;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final facts = [
      for (final field in config.facts)
        if (row.fact(field.key) != null) (field.label(l10n), row.fact(field.key)),
    ];
    if (facts.isEmpty) {
      // The plan seed fills only some columns, so a mostly-empty row is the
      // expected day-one state rather than a fault (backend phase-16, line 40).
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(),
        const SizedBox(height: AppSpacing.s),
        Text(l10n.trackerFromThePlan, style: theme.textTheme.titleSmall),
        const SizedBox(height: AppSpacing.s),
        for (final (label, value) in facts)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.s),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    )),
                Text(value!, style: theme.textTheme.bodyMedium),
              ],
            ),
          ),
      ],
    );
  }
}

class _DateField extends StatelessWidget {
  const _DateField({
    required this.label,
    required this.value,
    required this.hausa,
    required this.onTap,
    required this.onClear,
  });

  final String label;
  final DateTime? value;
  final bool hausa;
  final VoidCallback onTap;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            )),
        const SizedBox(height: AppSpacing.xs),
        InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppSpacing.radiusField),
          child: Container(
            constraints:
                const BoxConstraints(minHeight: AppSpacing.touchMin),
            padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.m, vertical: AppSpacing.s),
            decoration: BoxDecoration(
              border: Border.all(color: theme.colorScheme.outline),
              borderRadius: BorderRadius.circular(AppSpacing.radiusField),
            ),
            child: Row(children: [
              Expanded(
                child: Text(
                  // Never `DateFormat(locale)` — `intl` has no `ha` symbols and
                  // throws on an unknown tag (the Phase 6 crash).
                  value == null
                      ? l10n.fieldPickDate
                      : AppDates.long(value!, l10n, hausa: hausa),
                  style: theme.textTheme.bodyLarge,
                ),
              ),
              if (value != null)
                IconButton(
                  icon: const Icon(Icons.clear_rounded),
                  tooltip: l10n.actionDelete,
                  onPressed: onClear,
                ),
            ]),
          ),
        ),
      ],
    );
  }
}
