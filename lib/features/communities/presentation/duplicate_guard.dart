import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../core/db/app_database.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/fields/input_formatters.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../capture/presentation/form_session.dart';
import '../../capture/presentation/pre_submit_check.dart';
import '../data/community_materializer.dart';
import '../data/community_repository.dart';

/// MOB-04's duplicate guard (BUILD_PLAN 4.3, M-MOB04-030).
///
/// Two workers mapping the same settlement is a real and ordinary event, so
/// the guard **warns and never blocks** (FR-M-010 alt-flow) — the same
/// stance the server takes, where the materializer creates the community
/// regardless and the flag rides along for the reviewer. The worker sees
/// what already exists and decides: open it, or carry on.
class DuplicateCommunityCheck implements PreSubmitCheck {
  DuplicateCommunityCheck(this._communities);

  final CommunityRepository _communities;

  @override
  bool handles(String toolCode) => toolCode == CommunityMaterializer.toolCode;

  @override
  Future<PreSubmitOutcome> run(
    BuildContext context,
    FormSession session,
  ) async {
    final existing = await _communities.findDuplicate(
      projectId: session.projectId,
      wardRef: session.payload['ward'] as String?,
      settlementName: session.payload['settlement_name'] as String?,
    );
    if (existing == null || !context.mounted) {
      return const PreSubmitOutcome.proceed();
    }

    final choice = await showModalBottomSheet<_DuplicateChoice>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => _DuplicateSheet(existing: existing),
    );

    switch (choice) {
      case _DuplicateChoice.openExisting:
        if (context.mounted) unawaited(context.push('/communities/${existing.id}'));
        return const PreSubmitOutcome.abort();
      case _DuplicateChoice.continueAnyway:
        return const PreSubmitOutcome.proceed({'flagged_duplicate': true});
      case null:
        // Dismissed: the worker has not decided, so nothing is queued.
        return const PreSubmitOutcome.abort();
    }
  }
}

enum _DuplicateChoice { openExisting, continueAnyway }

class _DuplicateSheet extends StatelessWidget {
  const _DuplicateSheet({required this.existing});

  final Community existing;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.copy_all_rounded,
                    color: AppColors.statusAttention),
                const SizedBox(width: AppSpacing.s),
                Expanded(
                  child: Text(l10n.duplicateTitle, style: textTheme.titleLarge),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.s),
            Text(
              l10n.duplicateBody(existing.settlementName),
              style: textTheme.bodyLarge,
            ),
            const SizedBox(height: AppSpacing.m),
            // What already exists, so the decision is informed rather than
            // a guess between two identical-sounding options.
            Container(
              padding: const EdgeInsets.all(AppSpacing.m),
              decoration: BoxDecoration(
                color: AppColors.surfaceDim,
                borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(existing.settlementName, style: textTheme.titleMedium),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    existing.estimatedPopulation == null
                        ? l10n.communityUnknownPopulation
                        : l10n.communityPopulation(ThousandsSeparatorInputFormatter.group('${existing.estimatedPopulation}')),
                    style: textTheme.bodyMedium
                        ?.copyWith(color: AppColors.inkMuted),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.l),
            FilledButton(
              onPressed: () =>
                  Navigator.of(context).pop(_DuplicateChoice.openExisting),
              child: Text(l10n.duplicateOpen),
            ),
            const SizedBox(height: AppSpacing.s),
            OutlinedButton(
              onPressed: () =>
                  Navigator.of(context).pop(_DuplicateChoice.continueAnyway),
              child: Text(l10n.duplicateContinue),
            ),
          ],
        ),
      ),
    );
  }
}
