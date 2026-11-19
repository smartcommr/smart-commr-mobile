import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';

import '../../app/opt_in_tools_cubit.dart';
import '../../app/project_context_cubit.dart';
import '../../core/constants/tools.dart';
import '../../core/data/project_repository.dart';
import '../../core/sync/sync_cubit.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_decorations.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_text_styles.dart';
import '../../core/widgets/choice_tile.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/sync_badge.dart';
import '../../l10n/gen/app_localizations.dart';
import '../auth/data/auth_repository.dart';
import '../capture/data/draft_progress_service.dart';
import '../schedule/data/dip_day_repository.dart';

/// Capture grid — the app's front door.
///
/// Project context chip + sync banner on top (M-SYS-010, M-SYS-022), a
/// pinned category filter row (All · Mobilization · Monitoring · Reporting),
/// then one big pictogram tile per tool. Tiles for unbuilt tools still
/// navigate — to an honest "coming in phase N" screen — so the grid never
/// dead-ends.
///
/// The filter is ephemeral screen state and resets to "All" every launch:
/// no capture tool is ever hidden behind a mode the user has to remember.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  /// null = All.
  ToolCategory? _filter;

  /// Open drafts by tool code — the "Continue" affordance on the tiles
  /// (BUILD_PLAN 3.5). Re-read whenever the grid comes back into view, since
  /// a capture just left behind (or submitted) changes it.
  Map<String, DraftProgress> _drafts = const {};

  /// Whether the device holds an approved DIP day — the campaign context gate
  /// (M-REP-004). Read on the same lifecycle as the drafts, and for the same
  /// reason: a sync that lands while this grid is on screen changes the answer,
  /// and a worker who just pulled a plan down should not have to leave the tab
  /// and come back to find the tally.
  ///
  /// Starts `false`, which is the honest default rather than the optimistic one:
  /// a tile that appears and then vanishes a frame later reads as a bug, while
  /// one that appears once the answer is known reads as the sync working.
  bool _hasDipDay = false;

  @override
  void initState() {
    super.initState();
    _loadGrid();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _loadGrid();
  }

  Future<void> _loadGrid() async {
    final drafts = await GetIt.instance<DraftProgressService>().openDrafts();
    // Owner-filtered, like My Schedule and the day picker: a worker whose only
    // cached days belong to colleagues has no campaign to report on, and the
    // REP-06/07 tiles this gates would open onto an empty day picker.
    final me = await GetIt.instance<AuthRepository>().sessionUserId();
    final hasDipDay =
        await GetIt.instance<DipDayRepository>().hasAnyDay(ownerId: me);
    if (!mounted) return;
    setState(() {
      _drafts = drafts;
      _hasDipDay = hasDipDay;
    });
  }

  /// Manual pull-to-sync (M-UI-006, BUILD_PLAN 5.4). On the grid because that
  /// is where a worker lands, and where they look when they wonder whether
  /// this morning's captures have gone.
  Future<void> _syncNow() async {
    await context.read<SyncCubit>().syncNow();
    await _loadGrid();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return Scaffold(
      body: RefreshIndicator(
        onRefresh: _syncNow,
        child: CustomScrollView(
          slivers: [
            SliverAppBar(
              pinned: true,
              title: Text(l10n.appTitle),
              bottom: const PreferredSize(
                // The two chips at `touchMin` (56) plus the bottom padding
                // below them. Grown with them in 12.4 — a PreferredSize that
                // still said 52 would clip the taller chips rather than make
                // room, so this number is part of the fix, not bookkeeping.
                preferredSize:
                    Size.fromHeight(AppSpacing.touchMin + AppSpacing.s + AppSpacing.xs),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    AppSpacing.gutter,
                    0,
                    AppSpacing.gutter,
                    AppSpacing.s + AppSpacing.xs,
                  ),
                  child: Row(
                    children: [
                      Expanded(child: _ProjectChip()),
                      SizedBox(width: AppSpacing.s),
                      Flexible(child: SyncBadge()),
                    ],
                  ),
                ),
              ),
            ),
            SliverPersistentHeader(
              pinned: true,
              delegate: _ChipRowDelegate(
                selected: _filter,
                locale: Localizations.localeOf(context),
                onChanged: (category) => setState(() => _filter = category),
              ),
            ),
            if (_filter == null) ...[
              // All: one labelled group per CoMM-R component — the paper
              // workbook is organized this way, so the grid reads the same.
              //
              // The `for` is wrapped in a spread rather than left bare: with a
              // nested `if` inside it, a bare `for` lets the outer `else` below
              // bind to the *inner* `if` instead of to `_filter == null` — the
              // dangling-else problem, in collection form. It compiles, and then
              // every category with no visible tools takes the else branch and
              // dereferences `_filter!` while it is null, which took out the
              // whole grid rather than just the gated section.
              for (final (category, title) in [
                (ToolCategory.mobilization, l10n.sectionMobilization),
                (ToolCategory.monitoring, l10n.sectionMonitoring),
                (ToolCategory.reporting, l10n.sectionReporting),
              ])
                // A section whose every tool is gated away is skipped whole,
                // header included. Until phase 19 Reporting held nothing but
                // REP-06/07, so outside a campaign a bare "Reporting" heading
                // over empty space was all a worker would see — which reads as a
                // tile that failed to load, the opposite of what the gate is for.
                // The three field reports now keep the section populated; the
                // rule stays for any category the gate might empty again.
                if (_visible(category).isNotEmpty) ...[
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.gutter,
                      AppSpacing.m,
                      AppSpacing.gutter,
                      AppSpacing.s,
                    ),
                    sliver:
                        SliverToBoxAdapter(child: _SectionHeader(title: title)),
                  ),
                  _toolGrid(_visible(category)),
                ],
            ] else ...[
              const SliverPadding(
                  padding: EdgeInsets.only(top: AppSpacing.m)),
              // Filtered to a category the gate emptied: this is where somebody
              // hunting for the tally actually arrives, so the explanation lives
              // here rather than on a permanently disabled tile. Plain language
              // and no mention of connectivity (M-UI-006) — nothing is wrong,
              // there is simply no campaign yet. (Unreachable for Reporting since
              // phase 19 put three ungated reports in it; kept for the rule.)
              if (_visible(_filter!).isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: EmptyState(
                    icon: Icons.event_available_rounded,
                    title: l10n.campaignGateTitle,
                    message: l10n.campaignGateBody,
                  ),
                )
              else
                _toolGrid(_visible(_filter!)),
            ],
            const SliverPadding(
                padding: EdgeInsets.only(bottom: AppSpacing.l)),
          ],
        ),
      ),
    );
  }

  /// `watch`, not a field loaded in [_loadGrid]: the switch that decides
  /// `showOptIn` is in another tab, so there is no return trip to refresh on.
  List<ToolDef> _visible(ToolCategory category) => visibleToolsIn(
        category,
        hasDipDay: _hasDipDay,
        showOptIn: context.watch<OptInToolsCubit>().state,
      );

  Widget _toolGrid(List<ToolDef> tools) {
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.gutter),
      sliver: SliverGrid.count(
        crossAxisCount: 2,
        mainAxisSpacing: AppSpacing.keypadGap,
        crossAxisSpacing: AppSpacing.keypadGap,
        // Wider than tall, from the design's 158x136 tile.
        //
        // This was 0.94 — taller than square — which suited the old tile, whose
        // content was a big centred pictogram above a centred label. The new
        // tile stacks a 46 dp plate and a top-aligned label, so at 0.94 each
        // one rendered with a third of its height empty below the text. Seen on
        // hardware; a widget test cannot tell "too much space" from "correct".
        //
        // 1.12 rather than the design's 1.16, and the difference is the reason
        // the number is not simply copied: the design's tile carries a *second*
        // label line (the English gloss under the Hausa) which this app does not
        // render, because the app switches language rather than showing both. So
        // its tile is shorter than the design's by one line — but it also has to
        // fit a case the design never shows, a two-line Hausa label above the
        // "Continue · 4 of 9" resume line. 1.12 is the tallest content the tile
        // has to hold; `draft_continue_test` is what stops it clipping.
        childAspectRatio: 1.12,
        children: [
          for (final tool in tools)
            _ToolTile(
              tool: tool,
              draft: _drafts[tool.schemaCode],
              onReturn: _loadGrid,
            ),
        ],
      ),
    );
  }
}

/// Pinned category filter row. Selected chip = fill + border + check
/// (shape change, never colour alone); ≥48 dp targets; scrolls horizontally
/// so long Hausa labels never truncate.
class _ChipRowDelegate extends SliverPersistentHeaderDelegate {
  const _ChipRowDelegate({
    required this.selected,
    required this.locale,
    required this.onChanged,
  });

  final ToolCategory? selected;

  /// Compared in [shouldRebuild]: without it the pinned header keeps its
  /// old build after an instant language switch and the chips stay in the
  /// previous language (M-SYS-040).
  final Locale locale;

  final ValueChanged<ToolCategory?> onChanged;

  static const _height = 48.0 + AppSpacing.s * 2;

  @override
  double get minExtent => _height;

  @override
  double get maxExtent => _height;

  @override
  bool shouldRebuild(_ChipRowDelegate oldDelegate) =>
      oldDelegate.selected != selected || oldDelegate.locale != locale;

  @override
  Widget build(
      BuildContext context, double shrinkOffset, bool overlapsContent) {
    final l10n = AppLocalizations.of(context);

    return Container(
      color: AppColors.surface,
      alignment: Alignment.centerLeft,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.gutter,
          vertical: AppSpacing.s,
        ),
        children: [
          for (final (category, label) in [
            (null, l10n.filterAll),
            (ToolCategory.mobilization, l10n.sectionMobilization),
            (ToolCategory.monitoring, l10n.sectionMonitoring),
            (ToolCategory.reporting, l10n.sectionReporting),
          ]) ...[
            _CategoryChip(
              label: label,
              selected: selected == category,
              onTap: () => onChanged(category),
            ),
            const SizedBox(width: AppSpacing.s),
          ],
        ],
      ),
    );
  }
}

class _CategoryChip extends StatelessWidget {
  const _CategoryChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          // As with the suggestion chips: the pill is the design's height and
          // the *target* clears the 48 dp floor via transparent padding.
          child: Container(
            constraints: const BoxConstraints(minHeight: AppSpacing.touchMin),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.tightGap),
            child: Container(
              height: 32,
              // 11 dp keeps the pill comfortable while letting all four Hausa
              // chips fit a 360 dp screen without scrolling.
              padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.keypadGap),
              decoration: BoxDecoration(
                color: selected
                    ? AppColors.primaryContainer
                    : AppColors.surfaceCard,
                borderRadius: BorderRadius.circular(AppSpacing.radiusChip),
                border: Border.all(
                  color:
                      selected ? AppColors.primary : AppColors.outlineFaint,
                  width: AppSpacing.strokeSelected,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (selected) ...[
                    const Icon(Icons.check_rounded,
                        size: 13, color: AppColors.onPrimaryContainer),
                    const SizedBox(width: AppSpacing.chipGap - 1),
                  ],
                  Text(
                    label,
                    style: AppTextStyles.labelBold.copyWith(
                      color: selected
                          ? AppColors.onPrimaryContainer
                          : AppColors.inkMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Names a programme category above its tiles.
///
/// The design's grid has neither this nor the filter chips — it draws seven
/// mobilization tools flat, and no monitoring or reporting tools at all. Both
/// are kept, at Salim's direction, because the app has fourteen tools across
/// three programmes and a worker has to be able to find the one they were sent
/// to do. The tile tint agrees with this header; the header is what makes the
/// tint mean something.
class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      header: true,
      child: Row(
        children: [
          // The design sets this style in upper case. The string is not
          // upper-cased here, because Dart's `toUpperCase()` is not
          // locale-aware and these are localized words — "Sa ido" becoming
          // "SA IDO" is harmless, but the same call on a Turkish or Azeri
          // build would mangle a dotless i, and nothing in the type ramp is
          // worth acquiring that class of bug. The size, weight and letter
          // spacing carry the treatment; the casing stays as authored, which
          // also keeps the header reading as the same word as its filter chip.
          Text(
            title,
            style: AppTextStyles.overline.copyWith(color: AppColors.inkMuted),
          ),
          const SizedBox(width: AppSpacing.stackGap),
          const Expanded(
            child: Divider(
                color: AppColors.outlineFaint,
                thickness: AppSpacing.strokeHairline),
          ),
        ],
      ),
    );
  }
}

/// Live project context chip (M-SYS-010): shows the active project, opens
/// the switch sheet. Every capture is stamped with this choice.
class _ProjectChip extends StatelessWidget {
  const _ProjectChip();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return BlocListener<ProjectContextCubit, ProjectContextState>(
      // A sync can change what this chip says underneath the worker: their
      // project is revoked, and if one assignment is left the app adopts it
      // silently. Correct, and dangerous unannounced — the chip is small, the
      // change is quiet, and the first anyone hears of it is a supervisor
      // asking why a week of work is filed against the wrong project.
      listenWhen: (was, is_) => is_.lostProject && !was.lostProject,
      listener: (context, state) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.projectChangedNotice)),
        );
        context.read<ProjectContextCubit>().acknowledgeLoss();
      },
      child: BlocBuilder<ProjectContextCubit, ProjectContextState>(
        builder: (context, state) {
          final label = state.active?.name ?? l10n.projectNone;
          return Semantics(
          button: true,
          label: l10n.projectSwitchTitle,
          value: label,
          child: Material(
            color: AppColors.primaryContainer,
            borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
            child: InkWell(
              onTap: () => _openSwitchSheet(context),
              borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
              child: Container(
                // See the note on SyncBadge's matching height: this is the
                // other half of the same 12.4 finding.
                height: AppSpacing.touchMin,
                padding:
                    const EdgeInsets.symmetric(horizontal: AppSpacing.m),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.work_outline_rounded,
                        size: 20, color: AppColors.primaryDark),
                    const SizedBox(width: AppSpacing.s),
                    Flexible(
                      child: Text(
                        label,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context)
                            .textTheme
                            .labelMedium
                            ?.copyWith(color: AppColors.onPrimaryContainer),
                      ),
                    ),
                  ],
                ),
              ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _openSwitchSheet(BuildContext context) async {
    final cubit = context.read<ProjectContextCubit>();
    final picked = await showModalBottomSheet<Project>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(AppSpacing.radiusSheet)),
      ),
      builder: (_) => _ProjectSwitchSheet(state: cubit.state),
    );
    if (picked != null) await cubit.select(picked);
  }
}

class _ProjectSwitchSheet extends StatelessWidget {
  const _ProjectSwitchSheet({required this.state});

  final ProjectContextState state;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;

    // Scrollable, and constrained to most of the screen.
    //
    // It was an unbounded Column, which was fine while a tile was short and
    // there were three projects. The revamp made tiles taller, and a worker
    // assigned to six projects got "BOTTOM OVERFLOWED BY 105 PIXELS" across the
    // sheet — seen on hardware, on an account with six. The number of projects
    // is not ours to bound, so the sheet scrolls instead.
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.75,
        ),
        child: Padding(
        padding: const EdgeInsets.all(AppSpacing.gutter),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.projectSwitchTitle, style: textTheme.titleLarge),
            const SizedBox(height: AppSpacing.m),
            if (state.available.isEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.m),
                child: Text(
                  l10n.projectEmpty,
                  style: textTheme.bodyLarge
                      ?.copyWith(color: AppColors.inkMuted),
                ),
              )
            else
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: state.available.length,
                  separatorBuilder: (_, __) =>
                      const SizedBox(height: AppSpacing.tightGap),
                  itemBuilder: (_, i) {
                    final project = state.available[i];
                    return ChoiceTile(
                      label: project.name,
                      icon: Icons.work_outline_rounded,
                      selected: project.id == state.active?.id,
                      onTap: () => Navigator.of(context).pop(project),
                    );
                  },
                ),
              ),
          ],
        ),
        ),
      ),
    );
  }
}

class _ToolTile extends StatelessWidget {
  const _ToolTile({required this.tool, this.draft, this.onReturn});

  final ToolDef tool;

  /// Set when this tool has an unfinished draft waiting.
  final DraftProgress? draft;

  final Future<void> Function()? onReturn;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    // The plate is tinted by programme category, so the grid reads as three
    // families at a glance rather than fourteen equal squares — and it agrees
    // with the section header above it and the filter chip above that. Colour
    // never carries the category alone (M-SYS-041).
    final (catFg, catBg) = switch (tool.category) {
      ToolCategory.mobilization => (
          AppColors.categoryMobilization,
          AppColors.categoryMobilizationBg
        ),
      ToolCategory.monitoring => (
          AppColors.categoryMonitoring,
          AppColors.categoryMonitoringBg
        ),
      ToolCategory.reporting => (
          AppColors.categoryReporting,
          AppColors.categoryReportingBg
        ),
    };

    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: () async {
          await context.push('/tool/${tool.routeCode}');
          await onReturn?.call();
        },
        borderRadius: BorderRadius.circular(AppSpacing.radiusCardLarge),
        child: Container(
          decoration: AppDecorations.card(radius: AppSpacing.radiusCardLarge),
          padding: const EdgeInsets.all(AppSpacing.gutter - 1),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.start,
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: catBg,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
                ),
                child: Icon(tool.icon, size: 22, color: catFg),
              ),
              const SizedBox(height: AppSpacing.keypadGap),
              // Flexible, so a long label (or a bigger system font) shortens
              // itself instead of overflowing the tile.
              Flexible(
                child: Text(
                  tool.label(l10n),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.rowTitle,
                ),
              ),
              if (draft != null) ...[
                const SizedBox(height: AppSpacing.xs),
                // Picking up where you left off is the single most common
                // return journey — it earns a line on the tile.
                Row(
                  children: [
                    const Icon(Icons.play_arrow_rounded,
                        size: 14, color: AppColors.primary),
                    Flexible(
                      child: Text(
                        draft!.hasCount
                            ? l10n.draftContinueStep(
                                draft!.sectionsDone, draft!.sectionsTotal)
                            : l10n.actionContinue,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.helperBold
                            .copyWith(color: AppColors.primary),
                      ),
                    ),
                  ],
                ),
              ] else if (tool.supervisorOnly) ...[
                const SizedBox(height: AppSpacing.xs),
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.chipGap - 1, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppColors.secondaryContainer,
                    borderRadius: BorderRadius.circular(AppSpacing.xs),
                  ),
                  child: Text(
                    // Not upper-cased, for the reason given on _SectionHeader.
                    l10n.supervisorBadge,
                    style: AppTextStyles.badgeMicro
                        .copyWith(color: AppColors.secondary),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
