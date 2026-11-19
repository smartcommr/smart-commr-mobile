import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';

import '../../core/media/attendance_sheet_queue.dart';
import '../../core/media/media_budget.dart';
import '../../core/media/upload_preference.dart';
import '../../core/sync/sent_record_purger.dart';
import '../../core/sync/sync_cubit.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/widgets/big_primary_button.dart';
import '../../l10n/gen/app_localizations.dart';

/// Settings → Storage (M-DATA-005, FR-M-030): what the photographs are using,
/// and one tap to free what the server already has.
///
/// **Every figure here is media.** The database, the schema cache and the outbox
/// are not in the 500 MB budget and are not shown, because the budget exists to
/// stop photographs filling a handset — and a screen that mixed the two would
/// invite a worker to think deleting something might lose a form. The copy says
/// so out loud.
class StorageScreen extends StatefulWidget {
  const StorageScreen({super.key});

  @override
  State<StorageScreen> createState() => _StorageScreenState();
}

class _StorageScreenState extends State<StorageScreen> {
  late final MediaBudget _budget = GetIt.instance<MediaBudget>();
  late final UploadPreference _uploads = GetIt.instance<UploadPreference>();
  late final AttendanceSheetQueue _sheets =
      GetIt.instance<AttendanceSheetQueue>();

  late final SentRecordPurger _sent = GetIt.instance<SentRecordPurger>();

  MediaUsage? _usage;
  int _clearable = 0;
  bool _pruning = false;
  bool _retrying = false;
  bool _clearing = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final usage = await _budget.usage();
    final clearable = await _sent.clearableCount();
    if (!mounted) return;
    setState(() {
      _usage = usage;
      _clearable = clearable;
    });
  }

  /// Clear finished sent records, after saying exactly what goes and what stays.
  Future<void> _clearSent() async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.storageSentClearTitle),
        content: Text(l10n.storageSentClearBody(_clearable)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.actionCancel),
          ),
          FilledButton(
            key: const ValueKey('storage-sent-clear-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.storageSentClear),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _clearing = true);
    try {
      final cleared = await _sent.clearNow();
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(l10n.storageSentCleared(cleared))));
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  /// The catch-all for stranded sheets, for a worker who sees the count here
  /// without remembering which capture it came from.
  ///
  /// Beside the figure that names the problem, because that figure was the whole
  /// symptom: "could not be sent: 2" with nothing to press, and no automatic
  /// retry either — `drain` skips an exhausted row and nothing put one back.
  Future<void> _retryStranded() async {
    final l10n = AppLocalizations.of(context);
    setState(() => _retrying = true);
    try {
      final revived = await _sheets.retryAllStranded();
      if (!mounted) return;
      // A sync straight away, so the button means something now rather than at
      // the next run. It coalesces, so pressing twice costs nothing.
      if (revived > 0) await context.read<SyncCubit>().syncNow();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.storageRetryDone(revived))));
      await _load();
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  Future<void> _prune() async {
    final l10n = AppLocalizations.of(context);
    setState(() => _pruning = true);
    try {
      final result = await _budget.prune();
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(
          content: Text(result.freedAnything
              ? l10n.storageFreedBody(_mb(result.freedBytes))
              // "Nothing to free" is a real and common answer, because the sync
              // engine prunes automatically once the device passes 80%. Saying so
              // beats a button that appears to do nothing.
              : l10n.storageNothingToFree),
        ));
    } finally {
      if (mounted) setState(() => _pruning = false);
    }
  }

  static String _mb(int bytes) => (bytes / (1000 * 1000)).toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final usage = _usage;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.settingsStorage)),
      body: usage == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(AppSpacing.gutter),
              children: [
                _UsageCard(usage: usage),
                const SizedBox(height: AppSpacing.l),
                Text(l10n.storageBreakdown,
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: AppSpacing.s),
                _Row(
                  icon: Icons.schedule_send_rounded,
                  label: l10n.storageRowWaiting,
                  value: '${usage.waitingCount}',
                ),
                _Row(
                  icon: Icons.error_outline_rounded,
                  label: l10n.storageRowAttention,
                  value: '${usage.attentionCount}',
                ),
                // Only when there is something to retry: a permanently visible
                // button under a zero would read as "sending is broken".
                if (usage.attentionCount > 0)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      key: const ValueKey('storage-retry-stranded'),
                      onPressed: _retrying ? null : _retryStranded,
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: Text(l10n.storageRetryStranded),
                    ),
                  ),
                // The figures above say how many; this is where a worker sees *which*
                // photographs those are, and sends one on its own.
                if (usage.waitingCount + usage.attentionCount > 0)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      key: const ValueKey('storage-see-photos'),
                      onPressed: () => context.push('/photos'),
                      icon: const Icon(Icons.photo_camera_back_outlined, size: 18),
                      label: Text(l10n.storageSeePhotos),
                    ),
                  ),
                _Row(
                  icon: Icons.cleaning_services_outlined,
                  label: l10n.storageRowFreeable,
                  value: '${_mb(usage.prunableBytes)} MB',
                ),
                _Row(
                  icon: Icons.cloud_done_outlined,
                  label: l10n.storageRowAlreadyFreed,
                  value: '${usage.filesPruned}',
                ),
                const SizedBox(height: AppSpacing.l),
                Text(l10n.storageSending,
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: AppSpacing.s),
                // 11.2b. On this screen rather than a route of its own: it is a
                // media decision, and the figures above are the context that makes
                // it make sense.
                SwitchListTile(
                  key: const ValueKey('pref-wifi-only'),
                  value: _uploads.wifiOnly,
                  onChanged: (value) async {
                    await _uploads.setWifiOnly(value);
                    if (mounted) setState(() {});
                  },
                  title: Text(l10n.storageWifiOnly),
                  subtitle: Text(l10n.storageWifiOnlyHint),
                  contentPadding: EdgeInsets.zero,
                ),
                SwitchListTile(
                  key: const ValueKey('pref-charging-only'),
                  value: _uploads.chargingOnly,
                  onChanged: (value) async {
                    await _uploads.setChargingOnly(value);
                    if (mounted) setState(() {});
                  },
                  title: Text(l10n.storageChargingOnly),
                  subtitle: Text(l10n.storageChargingOnlyHint),
                  contentPadding: EdgeInsets.zero,
                ),
                const SizedBox(height: AppSpacing.l),
                // Mobile Phase 28: what has been sent and approved can go, so the
                // records a worker keeps for review do not pile up for ever.
                Text(l10n.storageSentTitle,
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: AppSpacing.s),
                _Row(
                  icon: Icons.task_alt_rounded,
                  label: l10n.storageSentFinished,
                  value: '$_clearable',
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: const ValueKey('storage-sent-clear'),
                    onPressed: _clearing || _clearable == 0 ? null : _clearSent,
                    icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                    label: Text(l10n.storageSentClear),
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(l10n.storageSentAuto),
                  subtitle: Text(l10n.storageSentAutoHint),
                  trailing: DropdownButton<int>(
                    key: const ValueKey('storage-sent-retention'),
                    value: _sent.retentionDays,
                    onChanged: (days) async {
                      if (days == null) return;
                      await _sent.setRetentionDays(days);
                      if (mounted) setState(() {});
                    },
                    items: [
                      for (final days in SentRecordPurger.retentionChoices)
                        DropdownMenuItem(
                          value: days,
                          child: Text(days == 0
                              ? l10n.storageSentNever
                              : l10n.storageSentDays(days)),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.l),
                Text(
                  l10n.storageFormsSafe,
                  style: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.copyWith(color: AppColors.inkMuted),
                ),
              ],
            ),
      bottomNavigationBar: usage == null
          ? null
          : BottomActionBar(
              primary: BigPrimaryButton(
                label: l10n.storageFreeSpace,
                icon: Icons.cleaning_services_outlined,
                busy: _pruning,
                // Never disabled on "nothing to free": the count can change under
                // the screen (a sync run parks a sheet while this is open), and a
                // button that is grey for a stale reason is worse than one that
                // says "nothing to free".
                onPressed: _pruning ? null : _prune,
              ),
            ),
    );
  }
}

class _UsageCard extends StatelessWidget {
  const _UsageCard({required this.usage});

  final MediaUsage usage;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // Same palette rule as the sheet screen's banner: violet advises, red
    // refuses, and neither borrows a sync colour (M-UI-005).
    final colour = usage.full
        ? AppColors.statusAttention
        : usage.warn
            ? AppColors.noticeAction
            : AppColors.primary;

    return Container(
      padding: const EdgeInsets.all(AppSpacing.m),
      decoration: BoxDecoration(
        color: AppColors.surfaceCard,
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        border: Border.all(color: AppColors.outlineFaint),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.storageUsedOf(
              (usage.usedBytes / (1000 * 1000)).toStringAsFixed(1),
              // Read off the snapshot, not a static: the screen renders whatever
              // ceiling produced these figures.
              (usage.budgetBytes / (1000 * 1000)).round(),
            ),
            key: const ValueKey('storage-used'),
            style: Theme.of(context).textTheme.titleLarge?.copyWith(color: colour),
          ),
          const SizedBox(height: AppSpacing.s),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppSpacing.radiusField),
            child: LinearProgressIndicator(
              // Clamped: a budget that has somehow been exceeded must still draw
              // a bar rather than assert.
              value: usage.fraction.clamp(0.0, 1.0),
              minHeight: 10,
              backgroundColor: AppColors.surfaceDim,
              valueColor: AlwaysStoppedAnimation<Color>(colour),
            ),
          ),
          const SizedBox(height: AppSpacing.s),
          Text(
            l10n.storagePhotographsHeld(usage.filesHeld),
            style: Theme.of(context)
                .textTheme
                .bodyMedium
                ?.copyWith(color: AppColors.inkMuted),
          ),
        ],
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.icon, required this.label, required this.value});

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.s),
      child: Row(
        children: [
          Icon(icon, size: 20, color: AppColors.inkMuted),
          const SizedBox(width: AppSpacing.s),
          Expanded(
            child: Text(label, style: Theme.of(context).textTheme.bodyLarge),
          ),
          Text(
            value,
            style: Theme.of(context)
                .textTheme
                .bodyLarge
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}
