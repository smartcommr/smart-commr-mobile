import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';

import '../../../core/network/api_error_l10n.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/big_primary_button.dart';
import '../../../core/widgets/entry_header.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../data/initial_sync_service.dart';
import 'session_cubit.dart';

/// Initial sync gate (FR-M-001 alt flows): the one-time download that makes
/// the device field-ready. Cursors persist per stream, so a dropped
/// connection resumes where it stopped instead of starting over.
class SyncGateScreen extends StatefulWidget {
  const SyncGateScreen({super.key, this.service});

  final InitialSyncService? service;

  @override
  State<SyncGateScreen> createState() => _SyncGateScreenState();
}

enum _StepState { pending, running, done, failed }

class _SyncGateScreenState extends State<SyncGateScreen> {
  late final InitialSyncService _service;

  /// One entry per stream in [InitialSyncService.steps] — the screen holds no
  /// list of its own. It used to, and the two drifted: communities was in the
  /// service and not on the screen, so the first run silently skipped it and
  /// every community picker came up empty (see the service's docs).
  final _states = <InitialSyncStage, _StepState>{};
  ApiException? _error;

  @override
  void initState() {
    super.initState();
    _service = widget.service ?? GetIt.instance<InitialSyncService>();
    _run();
  }

  Future<void> _run() async {
    final steps = _service.steps;
    setState(() {
      _error = null;
      _states
        ..clear()
        ..addEntries(
          steps.map((s) => MapEntry(s.stage, _StepState.pending)),
        );
    });
    try {
      for (final step in steps) {
        setState(() => _states[step.stage] = _StepState.running);
        await step.run();
        if (!mounted) return;
        setState(() => _states[step.stage] = _StepState.done);
      }
      await context.read<SessionCubit>().markInitialSyncDone();
    } on ApiException catch (e) {
      setState(() {
        _error = e;
        for (final stage in _states.keys) {
          if (_states[stage] == _StepState.running) {
            _states[stage] = _StepState.failed;
          }
        }
      });
    }
  }

  String _labelFor(InitialSyncStage stage, AppLocalizations l10n) =>
      switch (stage) {
        InitialSyncStage.schemas => l10n.syncGateSchemas,
        InitialSyncStage.reference => l10n.syncGateReference,
        InitialSyncStage.projects => l10n.syncGateProjects,
        InitialSyncStage.communities => l10n.syncGateCommunities,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.screenX),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Spacer(),
              EntryHeader(
                icon: Icons.cloud_download_rounded,
                title: l10n.syncGateTitle,
                body: l10n.syncGateBody,
              ),
              const SizedBox(height: AppSpacing.sectionGap),
              for (final entry in _states.entries)
                _StepRow(
                  label: _labelFor(entry.key, l10n),
                  state: entry.value,
                ),
              const SizedBox(height: AppSpacing.m),
              if (_error != null)
                Text(
                  _error!.text(l10n),
                  style: textTheme.bodyLarge
                      ?.copyWith(color: AppColors.statusAttention),
                  textAlign: TextAlign.center,
                ),
              const Spacer(flex: 2),
              if (_error != null)
                BigPrimaryButton(label: l10n.actionRetry, onPressed: _run),
            ],
          ),
        ),
      ),
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({required this.label, required this.state});

  final String label;
  final _StepState state;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final (icon, color) = switch (state) {
      _StepState.pending =>
        (Icons.circle_outlined, AppColors.outline),
      _StepState.running =>
        (Icons.downloading_rounded, AppColors.primary),
      _StepState.done =>
        (Icons.check_circle_rounded, AppColors.statusApproved),
      _StepState.failed =>
        (Icons.error_rounded, AppColors.statusAttention),
    };

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
      child: Row(
        children: [
          state == _StepState.running
              ? const SizedBox(
                  width: 28,
                  height: 28,
                  child: CircularProgressIndicator(strokeWidth: 3),
                )
              : Icon(icon, size: 18, color: color),
          const SizedBox(width: AppSpacing.m),
          Text(label, style: textTheme.titleMedium),
        ],
      ),
    );
  }
}
