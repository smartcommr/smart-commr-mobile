import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';

import '../../../core/theme/app_spacing.dart';
import '../../../core/utils/app_dates.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../capture/data/option_catalog.dart';
import '../data/tracker_history_repository.dart';
import '../domain/tracker_kind.dart';
import '../domain/tracker_row_change.dart';

/// A row's change history (FR-W-060 step 3), the handset's half.
///
/// Read live and shown, never stored — see `TrackerHistoryRepository`. Three states,
/// and the third is the one that matters: with no reachable server this says **when**
/// the history will appear rather than complaining about connectivity, which is the
/// empty-state rule (M-UI-006), and Save on the sheet behind it still works.
class RowHistorySheet extends StatefulWidget {
  const RowHistorySheet({
    super.key,
    required this.communityId,
    required this.rowId,
    required this.config,
    required this.fieldLabels,
    required this.statusChoices,
  });

  final String communityId;
  final String rowId;

  /// Which tracker's history endpoint to read.
  final TrackerKindConfig config;

  /// Column key → the label the update sheet uses, so the trail says "Status" and not
  /// `status`.
  final Map<String, String> fieldLabels;

  /// For resolving a coded column's values. The web drawer prints them raw
  /// (`status: planned → ongoing`); a handset must not.
  final List<OptionChoice> statusChoices;

  @override
  State<RowHistorySheet> createState() => _RowHistorySheetState();
}

class _RowHistorySheetState extends State<RowHistorySheet> {
  final TrackerHistoryRepository _repo = GetIt.instance<TrackerHistoryRepository>();

  List<TrackerRowChange>? _changes;
  bool _unreachable = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final changes = await _repo.forRow(
        communityId: widget.communityId,
        rowId: widget.rowId,
        config: widget.config,
      );
      if (!mounted) return;
      setState(() => _changes = changes);
    } catch (_) {
      // Offline, or the server said no. Either way the answer to the worker is the
      // same and it is not an error they can act on.
      if (!mounted) return;
      setState(() => _unreachable = true);
    }
  }

  String _valueOf(String column, Object? value) {
    final text = (value ?? '').toString();
    if (text.isEmpty) return '—';
    if (column != 'status') return text;
    for (final choice in widget.statusChoices) {
      if (choice.code == text) return choice.label;
    }
    return OptionCatalog.humanize(text);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final hausa = !AppDates.intlKnows(Localizations.localeOf(context).languageCode);
    final changes = _changes;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.gutter),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.trackerHistoryTitle, style: theme.textTheme.titleMedium),
            const SizedBox(height: AppSpacing.m),
            if (_unreachable)
              Text(l10n.trackerHistoryOffline, style: theme.textTheme.bodyMedium)
            else if (changes == null)
              const Center(child: Padding(padding: EdgeInsets.all(AppSpacing.l), child: CircularProgressIndicator()))
            else if (changes.isEmpty)
              Text(l10n.trackerHistoryEmpty, style: theme.textTheme.bodyMedium)
            else
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: changes.length,
                  separatorBuilder: (_, __) => const SizedBox(height: AppSpacing.s),
                  itemBuilder: (_, i) {
                    final change = changes[i];
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          // A plan put the row there rather than a person, and saying
                          // so is better than an empty byline.
                          change.actor ?? l10n.trackerHistorySystem,
                          style: theme.textTheme.labelLarge,
                        ),
                        if (change.at != null)
                          Text(
                            // Never `DateFormat(locale)`: intl carries no `ha` symbols,
                            // which crashed capture once already.
                            AppDates.long(change.at!, l10n, hausa: hausa),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        for (final entry in change.diff.entries)
                          Text(
                            '${widget.fieldLabels[entry.key] ?? entry.key}: '
                            '${_valueOf(entry.key, entry.value['from'])} → '
                            '${_valueOf(entry.key, entry.value['to'])}',
                            style: theme.textTheme.bodySmall,
                          ),
                      ],
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
