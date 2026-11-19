import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';

import '../../app/project_context_cubit.dart';
import '../../core/constants/submission_state.dart';
import '../../core/db/app_database.dart';
import '../../core/sync/sync_engine.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_decorations.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_text_styles.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/fields/input_formatters.dart';
import '../../core/widgets/pictogram.dart';
import '../../core/widgets/sync_status_chip.dart';
import '../../l10n/gen/app_localizations.dart';
import '../capture/data/draft_repository.dart';
import '../capture/data/option_catalog.dart';
import 'data/community_repository.dart';

/// The project's mapped communities, offline (M-MOB04-020).
///
/// This is the list a worker checks before mapping — the antidote to the
/// duplicate they would otherwise create — so it reads from the local mirror
/// and never waits on a network call. Rows this device captured and rows the
/// server sent down look the same, apart from the sync chip.
class CommunitiesScreen extends StatefulWidget {
  const CommunitiesScreen({super.key});

  @override
  State<CommunitiesScreen> createState() => _CommunitiesScreenState();
}

class _CommunitiesScreenState extends State<CommunitiesScreen> {
  final _communities = GetIt.instance<CommunityRepository>();
  final _catalog = OptionCatalog(GetIt.instance<AppDatabase>());

  List<Community>? _rows;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Re-read when the tab comes back into view — a capture just made
    // elsewhere should be here. (A live query would keep a subscription open
    // for the life of the shell; the grid refreshes the same way.)
    _load();
  }

  Future<void> _load() async {
    await _catalog.warmUp();
    final projectId =
        mounted ? context.read<ProjectContextCubit>().state.active?.id : null;
    final rows = await _communities.inProject(projectId);
    if (!mounted) return;
    setState(() => _rows = rows);
  }

  /// Pull-to-refresh: ask the server for this project's communities again.
  ///
  /// Through the sync engine, never `PullService` directly — "only the sync
  /// engine ever touches the network" is the rule the architecture rests on,
  /// and a screen opening its own socket would be the first exception to it.
  /// `syncNow()` pushes first and then runs the full pull, which includes
  /// `pullCommunities` for every assigned project; the list is re-read after.
  ///
  /// The indicator used to call [_load], which only re-read the local mirror —
  /// so the gesture every worker reaches for when the list looks wrong could
  /// not, by construction, correct it.
  ///
  /// Worth knowing what it can and cannot do: the pull **upserts**, so it
  /// brings down anything the server has that this phone lacks, but it cannot
  /// remove a community that exists only here. A MOB-04 the server never
  /// accepted leaves a row nothing upstream can contradict — which is why the
  /// same release adds a delete on the refused record itself, in My Work.
  Future<void> _refreshFromServer() async {
    await GetIt.instance<SyncEngine>().syncNow();
    await _load();
  }

  /// Removes a community this phone invented and the capture behind it.
  ///
  /// Offered only where `serverId` is null — see [CommunityCard.onDelete] for
  /// why. `Community.id` **is** its originating submission's id
  /// (`CommunityRepository.materialize` keys the row on `submissionId`), so one
  /// call clears both halves and the two cannot fall out of step.
  Future<void> _deleteCommunity(Community row) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.myWorkDeleteTitle),
        content: Text(l10n.myWorkDeleteBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.actionCancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: TextButton.styleFrom(
                foregroundColor: AppColors.statusAttention),
            child: Text(l10n.actionDelete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final removed =
        await GetIt.instance<DraftRepository>().deleteLocalRecord(row.id);
    await _load();
    messenger.showSnackBar(SnackBar(
      content: Text(removed ? l10n.myWorkDeleted : l10n.myWorkDeleteFailed),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hausa = Localizations.localeOf(context).languageCode == 'ha';
    final rows = _rows;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.navCommunities)),
      // Re-read whenever the active project changes.
      //
      // [_load] takes a *snapshot* of it, so on a cold start it can run before
      // `ProjectContextCubit` has finished loading and read null. That used to
      // be harmless by accident: `inProject(null)` returned every community, so
      // the list looked right for the wrong reason. Once null started meaning
      // "nothing" — the fix that closed the revoked-project leak — the same race
      // began showing an **empty list on a device holding four communities**,
      // with no way to recover short of leaving the tab and coming back.
      //
      // A listener rather than a `watch` in [_load]: the read is asynchronous,
      // so what it needs is an event to re-run on, not a value to depend on.
      body: BlocListener<ProjectContextCubit, ProjectContextState>(
        listenWhen: (was, now) => was.active?.id != now.active?.id,
        listener: (_, __) => _load(),
        child: rows == null
            ? const Center(child: CircularProgressIndicator())
            : rows.isEmpty
                // Three empty states, because there are three reasons this list
                // is empty and only one of them means "nothing has been mapped
                // here yet". `inProject` returns nothing when no project is
                // selected — it used to return everything, which is the hole
                // project scoping closed — so without this branch a worker whose
                // assignment was just revoked would read "no communities" about a
                // device that is full of them.
                //
                // Wrapped in a scrollable so the pull gesture works here too: an
                // empty list is precisely when a worker reaches for refresh, and
                // an EmptyState alone does not scroll, so the gesture had nothing
                // to attach to and silently did nothing.
                ? RefreshIndicator(
                    onRefresh: _refreshFromServer,
                    child: ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      children: [
                        SizedBox(
                          height: MediaQuery.sizeOf(context).height * 0.6,
                          child: EmptyState(
                            icon: Icons.holiday_village_rounded,
                            message: context
                                        .watch<ProjectContextCubit>()
                                        .state
                                        .active !=
                                    null
                                ? l10n.emptyCommunities
                                : context
                                        .watch<ProjectContextCubit>()
                                        .state
                                        .available
                                        .isEmpty
                                    ? l10n.captureNeedsProjectNoneAssigned
                                    : l10n.captureNeedsProjectBody,
                          ),
                        ),
                      ],
                    ),
                  )
                : RefreshIndicator(
                    onRefresh: _refreshFromServer,
                    child: ListView.separated(
                      padding: const EdgeInsets.all(AppSpacing.gutter),
                      itemCount: rows.length,
                      separatorBuilder: (_, __) =>
                          const SizedBox(height: AppSpacing.s),
                      itemBuilder: (context, i) => CommunityCard(
                        community: rows[i],
                        onDelete: () => _deleteCommunity(rows[i]),
                        accessibilityLabel: rows[i].accessibilityStatus == null
                            ? null
                            : _catalog.labelFor(rows[i].accessibilityStatus!,
                                hausa: hausa),
                        onTap: () async {
                          await context.push('/communities/${rows[i].id}');
                          await _load();
                        },
                      ),
                    ),
                  ),
      ),
    );
  }
}

/// One community, as the list shows it.
class CommunityCard extends StatelessWidget {
  const CommunityCard({
    super.key,
    required this.community,
    required this.onTap,
    this.accessibilityLabel,
    this.onDelete,
  });

  final Community community;
  final String? accessibilityLabel;
  final VoidCallback onTap;

  /// Removes this community, and the capture that produced it, from the phone.
  ///
  /// **Shown only where the server does not own the row.** A community the
  /// server has acknowledged carries a `serverId`, and deleting it here would
  /// last exactly until the next pull put it back — an action that undoes
  /// itself is worse than no action, because the worker is left unsure which
  /// of the two they are looking at.
  ///
  /// A row with no `serverId` is one only this phone believes in: a MOB-04 the
  /// server never accepted. Those are the ones that pile up — three copies of
  /// the same settlement, each from a retry — and each one keeps filling the
  /// picker and getting named by captures the server then refuses.
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        child: Container(
          decoration: AppDecorations.card(),
          padding: const EdgeInsets.symmetric(
            horizontal: 13,
            vertical: AppSpacing.pinGap,
          ),
          child: Row(
            children: [
              const Pictogram(
                icon: Icons.holiday_village_rounded,
                size: PictogramSize.medium,
              ),
              const SizedBox(width: AppSpacing.stackGap),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(community.settlementName,
                        style: AppTextStyles.rowTitle),
                    Text(
                      community.estimatedPopulation == null
                          ? l10n.communityUnknownPopulation
                          : l10n.communityPopulation(ThousandsSeparatorInputFormatter.group('${community.estimatedPopulation}')),
                      style: AppTextStyles.labelSmall
                          .copyWith(color: AppColors.inkMuted),
                    ),
                    const SizedBox(height: AppSpacing.chipGap),
                    Wrap(
                      spacing: AppSpacing.chipGap,
                      runSpacing: AppSpacing.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        SyncStatusChip(
                          state: SubmissionState.values.firstWhere(
                            (s) => s.name == community.syncState,
                            orElse: () => SubmissionState.queued,
                          ),
                        ),
                        if (accessibilityLabel != null)
                          CommunityBadge(label: accessibilityLabel!),
                        if (community.flaggedDuplicate)
                          CommunityBadge(
                            label: l10n.duplicateTitle,
                            emphasis: true,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.tightGap),
              // Only where this phone is the sole owner — see [onDelete].
              if (onDelete != null && community.serverId == null)
                IconButton(
                  icon: const Icon(Icons.delete_outline_rounded),
                  color: AppColors.inkMuted,
                  tooltip: l10n.communityDelete,
                  constraints: const BoxConstraints(
                    minWidth: AppSpacing.touchMin,
                    minHeight: AppSpacing.touchMin,
                  ),
                  onPressed: onDelete,
                ),
              const Icon(Icons.chevron_right_rounded,
                  size: 18, color: AppColors.inkMuted),
            ],
          ),
        ),
      ),
    );
  }
}

class CommunityBadge extends StatelessWidget {
  const CommunityBadge({super.key, required this.label, this.emphasis = false});

  final String label;
  final bool emphasis;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.s,
          vertical: AppSpacing.xs,
        ),
        decoration: BoxDecoration(
          color: emphasis ? AppColors.statusAttentionBg : AppColors.surfaceDim,
          borderRadius: BorderRadius.circular(AppSpacing.radiusField),
        ),
        child: Text(
          label,
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color:
                    emphasis ? AppColors.statusAttention : AppColors.inkMuted,
              ),
        ),
      );
}
