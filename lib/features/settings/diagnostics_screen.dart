import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get_it/get_it.dart';

import '../../core/db/app_database.dart';
import '../../core/diagnostics/diag_log.dart';
import '../../core/diagnostics/diagnostics_service.dart';
import '../../core/sync/sync_engine.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/widgets/big_primary_button.dart';
import '../../core/widgets/empty_state.dart';
import '../../l10n/gen/app_localizations.dart';

/// The sync log, surfaced in Settings (M-NFR-005, BUILD_PLAN 5.9).
///
/// Shown to the worker rather than hidden behind a debug flag, for two
/// reasons. First, it is *their* device and their data — a log that phones
/// home invisibly is the thing this project banned. Second, the person who
/// most often needs it is a supervisor standing next to the worker, and asking
/// them to enter a secret gesture is worse than a menu item.
///
/// Event codes are shown raw and untranslated on purpose. They are identifiers
/// a supervisor or a developer matches against the source, not prose; the
/// screen's own explanatory text is what carries the meaning, and that is
/// localized.
class DiagnosticsScreen extends StatefulWidget {
  const DiagnosticsScreen({super.key});

  @override
  State<DiagnosticsScreen> createState() => _DiagnosticsScreenState();
}

class _DiagnosticsScreenState extends State<DiagnosticsScreen> {
  List<DiagEntry> _entries = const [];
  bool _loading = true;
  bool _sending = false;
  int _droppedWrites = 0;
  String? _lastDropError;
  StreamSubscription<SyncRunState>? _runs;

  @override
  void initState() {
    super.initState();
    _load();
    // Same staleness as My Work had: a run that finishes while this screen is
    // open leaves it showing the log as it was, so the entries that would
    // explain what just happened never appear until it is reopened. That is
    // the opposite of what a log is for.
    _runs = GetIt.instance<SyncEngine>().runs.listen((run) {
      if (!run.running) _load();
    });
  }

  @override
  void dispose() {
    _runs?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final log = GetIt.instance<DiagLog>();
    final entries = await log.recent();
    if (!mounted) return;
    setState(() {
      _entries = entries;
      _droppedWrites = log.droppedWrites;
      _lastDropError = log.lastDropError;
      _loading = false;
    });
  }

  Future<void> _send() async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _sending = true);
    final result = await GetIt.instance<DiagnosticsService>().send();
    if (!mounted) return;
    setState(() => _sending = false);

    messenger.showSnackBar(SnackBar(
      content: Text(switch (result) {
        DiagnosticsSendResult.sent => l10n.diagnosticsSent,
        DiagnosticsSendResult.offline => l10n.diagnosticsOffline,
        DiagnosticsSendResult.unsupported => l10n.diagnosticsUnsupported,
      }),
    ));
    await _load();
  }

  Future<void> _copy() async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final text = await GetIt.instance<DiagnosticsService>().asText();
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    messenger.showSnackBar(SnackBar(content: Text(l10n.diagnosticsCopied)));
  }

  Future<void> _clear() async {
    await GetIt.instance<DiagLog>().clear();
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.diagnosticsTitle),
        actions: [
          IconButton(
            onPressed: _entries.isEmpty ? null : _copy,
            icon: const Icon(Icons.copy_rounded),
            tooltip: l10n.diagnosticsCopy,
          ),
          IconButton(
            onPressed: _entries.isEmpty ? null : _clear,
            icon: const Icon(Icons.delete_outline_rounded),
            tooltip: l10n.diagnosticsClear,
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(AppSpacing.gutter),
              child: Text(
                l10n.diagnosticsBody,
                style:
                    textTheme.bodyMedium?.copyWith(color: AppColors.inkMuted),
              ),
            ),
            // A log that is silently incomplete is worse than an empty one,
            // because it gets believed — so when the buffer has failed to
            // persist anything, say so above the entries rather than letting
            // the list imply it is the whole story (found 2026-07-27, when
            // every detail-bearing entry vanished on device and nothing said
            // so for a full day).
            //
            // Debug-only, and deliberately **not** localized: this is a
            // developer affordance, not something a field worker should ever
            // see, and the worker-facing string catalogue should not carry
            // engineering language in two languages to support it.
            if (kDebugMode && _droppedWrites > 0)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.fromLTRB(AppSpacing.gutter, 0,
                    AppSpacing.gutter, AppSpacing.m),
                padding: const EdgeInsets.all(AppSpacing.m),
                decoration: BoxDecoration(
                  color: AppColors.statusAttentionBg,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusField),
                ),
                child: Text(
                  'DEBUG · $_droppedWrites log entr'
                  '${_droppedWrites == 1 ? 'y' : 'ies'} could not be saved — '
                  'this log is incomplete.'
                  '${_lastDropError == null ? '' : '\n$_lastDropError'}',
                  style: textTheme.bodyMedium
                      ?.copyWith(color: AppColors.statusAttention),
                ),
              ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _entries.isEmpty
                      ? EmptyState(
                          icon: Icons.receipt_long_rounded,
                          message: l10n.diagnosticsEmpty,
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.gutter),
                          itemCount: _entries.length,
                          itemBuilder: (context, index) =>
                              _EntryRow(entry: _entries[index]),
                        ),
            ),
            Padding(
              padding: const EdgeInsets.all(AppSpacing.gutter),
              child: BigPrimaryButton(
                label: l10n.diagnosticsSend,
                icon: Icons.upload_rounded,
                busy: _sending,
                onPressed: _entries.isEmpty ? null : _send,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EntryRow extends StatelessWidget {
  const _EntryRow({required this.entry});

  final DiagEntry entry;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final (icon, colour) = switch (entry.level) {
      'error' => (Icons.error_rounded, AppColors.statusAttention),
      'warn' => (Icons.warning_amber_rounded, AppColors.statusPending),
      _ => (Icons.info_outline_rounded, AppColors.inkMuted),
    };
    final at = entry.at.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: colour),
          const SizedBox(width: AppSpacing.s),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${two(at.hour)}:${two(at.minute)}  ${entry.event}',
                  style: textTheme.bodyMedium,
                ),
                if (entry.detailJson != null)
                  Text(
                    entry.detailJson!,
                    style: textTheme.bodySmall
                        ?.copyWith(color: AppColors.inkMuted),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
