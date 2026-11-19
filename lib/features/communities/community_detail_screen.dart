import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';

import '../../core/constants/submission_state.dart';
import '../../core/constants/tools.dart';
import '../../core/db/app_database.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/utils/app_dates.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/fields/input_formatters.dart';
import '../../core/widgets/pictogram.dart';
import '../../core/widgets/sync_status_chip.dart';
import '../../l10n/gen/app_localizations.dart';
import '../capture/data/option_catalog.dart';
import '../stakeholders/data/stakeholder_repository.dart';
import '../tracker/data/tracker_row_repository.dart';
import '../tracker/domain/tracker_kind.dart';
import 'communities_screen.dart';
import 'data/community_repository.dart';

/// One community, read offline from what was captured (M-MOB04-020).
///
/// The tool shortcuts at the bottom are the point of the screen: a worker
/// standing in a community should reach that community's stakeholder,
/// resource and needs tools without navigating back through the grid.
class CommunityDetailScreen extends StatefulWidget {
  const CommunityDetailScreen({super.key, required this.communityId});

  final String communityId;

  @override
  State<CommunityDetailScreen> createState() => _CommunityDetailScreenState();
}

class _CommunityDetailScreenState extends State<CommunityDetailScreen> {
  final _communities = GetIt.instance<CommunityRepository>();
  final _stakeholders = GetIt.instance<StakeholderRepository>();
  // MON-01's rows. The button below counts Implementation Plan activities; MON-03's
  // are reached from the tool grid rather than adding a second count line here.
  final _tracker = GetIt.instance<TrackerRowRepository>(
      param1: TrackerKindConfig.implementation);
  final _catalog = OptionCatalog(GetIt.instance<AppDatabase>());

  Community? _community;
  var _stakeholderCount = 0;
  var _activityCount = 0;
  var _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await _catalog.warmUp();
    final row = await _communities.byId(widget.communityId);
    final stakeholders =
        await _stakeholders.countIn(widget.communityId);
    final activities = await _tracker.countIn(widget.communityId);
    if (!mounted) return;
    setState(() {
      _community = row;
      _stakeholderCount = stakeholders;
      _activityCount = activities;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hausa = Localizations.localeOf(context).languageCode == 'ha';
    final textTheme = Theme.of(context).textTheme;

    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final community = _community;
    if (community == null) {
      return Scaffold(
        appBar: AppBar(title: Text(l10n.communityDetailTitle)),
        body: EmptyState(
          icon: Icons.holiday_village_rounded,
          message: l10n.emptyCommunities,
        ),
      );
    }

    final payload = _communities.decodePayload(community);
    final influencers = _rows(payload['influencers']);
    final organizations = _rows(payload['organizations']);
    final structures = _rows(payload['structures']);

    return Scaffold(
      appBar: AppBar(title: Text(community.settlementName)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(AppSpacing.gutter),
          children: [
            Row(
              children: [
                const Pictogram(icon: Icons.holiday_village_rounded),
                const SizedBox(width: AppSpacing.m),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        community.estimatedPopulation == null
                            ? l10n.communityUnknownPopulation
                            : l10n.communityPopulation(ThousandsSeparatorInputFormatter.group('${community.estimatedPopulation}')),
                        style: textTheme.bodyLarge,
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        l10n.communityMappedOn(
                          AppDates.long(community.capturedAt, l10n,
                              hausa: hausa),
                        ),
                        style: textTheme.bodyMedium
                            ?.copyWith(color: AppColors.inkMuted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.m),
            Wrap(
              spacing: AppSpacing.s,
              runSpacing: AppSpacing.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SyncStatusChip(
                  state: SubmissionState.values.firstWhere(
                    (s) => s.name == community.syncState,
                    orElse: () => SubmissionState.queued,
                  ),
                ),
                if (community.accessibilityStatus != null)
                  CommunityBadge(
                    label: _catalog.labelFor(community.accessibilityStatus!,
                        hausa: hausa),
                  ),
                if (community.flaggedDuplicate)
                  CommunityBadge(label: l10n.duplicateTitle, emphasis: true),
              ],
            ),
            const SizedBox(height: AppSpacing.l),
            if (structures.isNotEmpty)
              _Section(
                title: l10n.communityStructures,
                lines: [
                  for (final row in structures)
                    _line(row, 'description', 'structure_type', hausa: hausa),
                ],
              ),
            if (influencers.isNotEmpty)
              _Section(
                title: l10n.communityInfluencers,
                lines: [
                  for (final row in influencers)
                    _line(row, 'name', 'title_role', hausa: hausa),
                ],
              ),
            if (organizations.isNotEmpty)
              _Section(
                title: l10n.communityOrganizations,
                lines: [
                  for (final row in organizations)
                    _line(row, 'org_name', 'org_type', hausa: hausa),
                ],
              ),
            const SizedBox(height: AppSpacing.l),
            // The community's own stakeholders (M-MOB05-040) — a list rather
            // than a shortcut, because a worker arriving here mid-visit wants
            // to see who is already recorded before adding another.
            OutlinedButton.icon(
              onPressed: () async {
                await context.push(
                  '/communities/${widget.communityId}/stakeholders',
                );
                if (mounted) await _load();
              },
              icon: const Icon(Icons.groups_rounded),
              label: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(l10n.communityStakeholders(_stakeholderCount)),
              ),
            ),
            const SizedBox(height: AppSpacing.s),
            // The community's Implementation Plan activities (M-MON01-010). Grouped
            // with the stakeholders list rather than with the tool shortcuts below:
            // those *start a capture*, while these two open what this community
            // already has.
            //
            // Shown at zero on purpose. A community with no activities yet is a fact
            // the worker needs — an added activity does not reach the tracker until a
            // manager finalizes the plan and syncs it — and a hidden button is a
            // question nobody can ask.
            OutlinedButton.icon(
              onPressed: () async {
                await context.push('/tool/mon-01?community=${widget.communityId}');
                if (mounted) await _load();
              },
              icon: const Icon(Icons.track_changes_rounded),
              label: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(l10n.trackerRowsInCommunity(_activityCount)),
              ),
            ),
            const SizedBox(height: AppSpacing.l),
            Text(l10n.communityToolShortcuts, style: textTheme.titleMedium),
            const SizedBox(height: AppSpacing.s),
            for (final tool in _shortcutTools)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.s),
                child: OutlinedButton.icon(
                  // The capture opens with this community already answered —
                  // the point of starting a tool from here rather than from
                  // the grid.
                  onPressed: () => context.push(
                    '/tool/${tool.routeCode}?community=${widget.communityId}',
                  ),
                  icon: Icon(tool.icon),
                  label: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(tool.label(l10n)),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// "Amina Yusuf — Village head", falling back to whichever half exists.
  String _line(
    Map<String, dynamic> row,
    String titleKey,
    String subtitleKey, {
    required bool hausa,
  }) {
    final title = (row[titleKey] as String?)?.trim() ?? '';
    final rawSubtitle = (row[subtitleKey] as String?)?.trim() ?? '';
    final subtitle = rawSubtitle.isEmpty
        ? ''
        : _catalog.labelFor(rawSubtitle, hausa: hausa);
    if (title.isEmpty) return subtitle;
    if (subtitle.isEmpty) return title;
    return '$title — $subtitle';
  }

  static List<Map<String, dynamic>> _rows(Object? value) => value is List
      ? [
          for (final row in value)
            if (row is Map<String, dynamic>) row,
        ]
      : const [];

  /// The tools that follow a mapping visit, in the order the workbook runs
  /// them. They open their own capture; linking the answer to this community
  /// arrives with each tool's phase.
  static final _shortcutTools = [
    for (final code in ['MOB-05', 'MOB-07', 'MOB-09'])
      kTools.firstWhere((t) => t.code == code),
  ];
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.lines});

  final String title;
  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.l),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: textTheme.titleMedium),
          const Divider(color: AppColors.outlineFaint),
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
              child: Text(line, style: textTheme.bodyLarge),
            ),
        ],
      ),
    );
  }
}
