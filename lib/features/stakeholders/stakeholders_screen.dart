import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';

import '../../core/constants/tools.dart';
import '../../core/db/app_database.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/widgets/big_primary_button.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/sync_status_chip.dart';
import '../../l10n/gen/app_localizations.dart';
import '../capture/data/option_catalog.dart';
import '../capture/domain/other_text.dart';
import '../capture/presentation/form_renderer_screen.dart';
import '../communities/data/community_repository.dart';
import 'data/stakeholder_repository.dart';
import 'domain/quadrant.dart';
import 'presentation/quadrant_card.dart';

/// One community's stakeholders, with quadrant filter chips (M-MOB05-040).
///
/// Reads the local mirror only. Every row on this screen was captured on this
/// handset — sync-contract v1 carries no stakeholder stream, so a colleague's
/// stakeholders for the same community are not here, and the screen says so
/// rather than implying the list is the whole picture.
class StakeholdersScreen extends StatefulWidget {
  const StakeholdersScreen({super.key, required this.communityId});

  final String communityId;

  @override
  State<StakeholdersScreen> createState() => _StakeholdersScreenState();
}

class _StakeholdersScreenState extends State<StakeholdersScreen> {
  final _stakeholders = GetIt.instance<StakeholderRepository>();
  final _communities = GetIt.instance<CommunityRepository>();
  final _catalog = OptionCatalog(GetIt.instance<AppDatabase>());

  Quadrant? _filter;
  Community? _community;
  List<StakeholderEntry>? _rows;

  /// Counts per quadrant for the chips, taken from the *unfiltered* list so a
  /// chip showing "Key Players 3" keeps saying 3 while another is selected.
  var _counts = <Quadrant, int>{};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await _catalog.warmUp();
    final community = await _communities.byId(widget.communityId);
    final all = await _stakeholders.inCommunity(widget.communityId);
    if (!mounted) return;
    setState(() {
      _community = community;
      _counts = {
        for (final quadrant in Quadrant.values)
          quadrant: all.where((e) => e.quadrant == quadrant).length,
      };
      _rows = _filter == null
          ? all
          : [for (final e in all) if (e.quadrant == _filter) e];
    });
  }

  void _setFilter(Quadrant? quadrant) {
    setState(() => _filter = quadrant);
    _load();
  }

  Future<void> _addStakeholder() async {
    final tool = kStakeholderTool;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => FormRendererScreen(
          tool: tool,
          communityId: widget.communityId,
        ),
      ),
    );
    // The capture materializes its stakeholder inside the submit
    // transaction, so by the time we are back the row exists.
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hausa = Localizations.localeOf(context).languageCode == 'ha';
    final rows = _rows;

    return Scaffold(
      appBar: AppBar(
        title: Text(_community?.settlementName ?? l10n.stakeholdersTitle),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(28),
          child: Padding(
            padding: const EdgeInsets.only(
              left: AppSpacing.gutter,
              bottom: AppSpacing.s,
            ),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                l10n.stakeholdersSubtitle,
                style: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.copyWith(color: AppColors.inkMuted),
              ),
            ),
          ),
        ),
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _FilterChips(
              selected: _filter,
              counts: _counts,
              total: _counts.values.fold(0, (a, b) => a + b),
              onSelected: _setFilter,
            ),
            Expanded(
              child: rows == null
                  ? const Center(child: CircularProgressIndicator())
                  : rows.isEmpty
                      ? EmptyState(
                          icon: Icons.groups_rounded,
                          message: _filter == null
                              ? l10n.stakeholdersEmpty
                              : l10n.stakeholdersEmptyFiltered,
                        )
                      : RefreshIndicator(
                          onRefresh: _load,
                          child: ListView.separated(
                            padding: const EdgeInsets.all(AppSpacing.gutter),
                            itemCount: rows.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(height: AppSpacing.s),
                            itemBuilder: (context, i) => _StakeholderCard(
                              entry: rows[i],
                              strategies: _strategiesOf(rows[i],
                                  hausa: hausa),
                              onTap: () => _openDetail(rows[i]),
                            ),
                          ),
                        ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: BottomActionBar(
        primary: BigPrimaryButton(
          label: l10n.stakeholderAdd,
          icon: Icons.person_add_alt_1_rounded,
          onPressed: _addStakeholder,
        ),
      ),
    );
  }

  String _strategiesOf(StakeholderEntry entry, {required bool hausa}) {
    final raw = entry.payload['engagement_strategy'];
    if (raw is! List) return '';
    return [
      for (final value in raw.whereType<String>())
        OtherText.labelFor(value, _catalog, hausa: hausa),
    ].join(', ');
  }

  Future<void> _openDetail(StakeholderEntry entry) async {
    final edit = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _StakeholderSheet(entry: entry),
    );
    if (edit != true || !mounted) return;
    await _editStakeholder(entry);
  }

  /// Reopens a queued capture for correction, if it has not been claimed by a
  /// sync run in the meantime.
  Future<void> _editStakeholder(StakeholderEntry entry) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);

    final draftId = await _stakeholders.withdrawForEdit(entry.row.id);
    if (draftId == null) {
      // Lost the race with a push. Say so plainly and re-read, so the row
      // now shows the state that made the edit impossible.
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.stakeholderEditTooLate)),
      );
      await _load();
      return;
    }

    await navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => FormRendererScreen(
          tool: kStakeholderTool,
          communityId: widget.communityId,
          draftId: draftId,
        ),
      ),
    );
    await _load();
  }
}

/// The MOB-05 tool definition, resolved once — the list's Add button opens
/// the same renderer the capture grid does, just with the community filled.
final kStakeholderTool =
    kTools.firstWhere((t) => t.schemaCode == 'mob05_stakeholder');

class _FilterChips extends StatelessWidget {
  const _FilterChips({
    required this.selected,
    required this.counts,
    required this.total,
    required this.onSelected,
  });

  final Quadrant? selected;
  final Map<Quadrant, int> counts;
  final int total;
  final ValueChanged<Quadrant?> onSelected;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.gutter,
        vertical: AppSpacing.s,
      ),
      child: Row(
        children: [
          _Chip(
            label: l10n.stakeholderFilterAll(total),
            selected: selected == null,
            color: AppColors.primary,
            onTap: () => onSelected(null),
          ),
          for (final quadrant in Quadrant.values) ...[
            const SizedBox(width: AppSpacing.s),
            _Chip(
              label: '${quadrant.label(l10n)} ${counts[quadrant] ?? 0}',
              icon: quadrant.icon,
              selected: selected == quadrant,
              color: quadrant.color,
              // Tapping the selected chip clears the filter — the way back
              // to "all" without hunting for the first chip.
              onTap: () =>
                  onSelected(selected == quadrant ? null : quadrant),
            ),
          ],
        ],
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({
    required this.label,
    required this.selected,
    required this.color,
    required this.onTap,
    this.icon,
  });

  final String label;
  final bool selected;
  final Color color;
  final VoidCallback onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Material(
        color: selected ? color : AppColors.surfaceDim,
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding:
                const EdgeInsets.symmetric(horizontal: AppSpacing.m),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(
                    icon,
                    size: 18,
                    color: selected ? AppColors.surfaceCard : color,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                ],
                Text(
                  label,
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                        color:
                            selected ? AppColors.surfaceCard : AppColors.ink,
                      ),
                ),
              ],
            ),
          ),
        ),
      );
}

class _StakeholderCard extends StatelessWidget {
  const _StakeholderCard({
    required this.entry,
    required this.strategies,
    required this.onTap,
  });

  final StakeholderEntry entry;
  final String strategies;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final role = entry.row.roleLabel;

    return Material(
      color: AppColors.surfaceCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        side: const BorderSide(color: AppColors.outlineFaint),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.m),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(entry.row.name, style: textTheme.titleMedium),
              if (role != null && role.isNotEmpty)
                Text(
                  role,
                  style: textTheme.bodyMedium
                      ?.copyWith(color: AppColors.inkMuted),
                ),
              if (strategies.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs),
                  child: Text(
                    strategies,
                    style: textTheme.bodyMedium
                        ?.copyWith(color: AppColors.inkMuted),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              const SizedBox(height: AppSpacing.s),
              Wrap(
                spacing: AppSpacing.s,
                runSpacing: AppSpacing.xs,
                children: [
                  QuadrantChip(quadrant: entry.quadrant),
                  SyncStatusChip(state: entry.state),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What one stakeholder holds, and whether it can still be changed.
class _StakeholderSheet extends StatelessWidget {
  const _StakeholderSheet({required this.entry});

  final StakeholderEntry entry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;
    final reason = (entry.payload['reason'] as String?)?.trim() ?? '';

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(entry.row.name, style: textTheme.titleLarge),
            const SizedBox(height: AppSpacing.s),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: QuadrantChip(quadrant: entry.quadrant),
            ),
            if (reason.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.m),
              Text(reason, style: textTheme.bodyLarge),
            ],
            const SizedBox(height: AppSpacing.l),
            // Editing before approval is what the SRD asks for; what the sync
            // contract permits is narrower (see StakeholderEntry.isEditable),
            // so the sheet explains the difference instead of offering an
            // action that would duplicate the record on the server.
            Text(
              entry.isEditable
                  ? l10n.stakeholderEditableHint
                  : l10n.stakeholderSentHint,
              style: textTheme.bodyMedium?.copyWith(color: AppColors.inkMuted),
            ),
            const SizedBox(height: AppSpacing.m),
            if (entry.isEditable)
              OutlinedButton.icon(
                onPressed: () => Navigator.of(context).pop(true),
                icon: const Icon(Icons.edit_rounded),
                label: Text(l10n.stakeholderEdit),
              ),
          ],
        ),
      ),
    );
  }
}
