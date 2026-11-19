import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';

import '../../core/constants/submission_state.dart';
import '../../core/constants/tools.dart';
import '../../core/db/app_database.dart';
import '../../core/sync/push_service.dart';
import '../../core/sync/sync_engine.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_text_styles.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/sync_status_chip.dart';
import '../../l10n/gen/app_localizations.dart';
import '../capture/data/draft_repository.dart';
import 'data/my_work_repository.dart';

/// My Work triage (FR-M-021, M-SYS-020, BUILD_PLAN 5.6).
///
/// Four tabs in the order a worker's attention should travel: what is
/// unfinished, what is waiting on the network, what needs them, what is done.
/// Nothing here is a network call — the tabs read the local submissions table,
/// and pulling down asks the sync engine to have another go.
///
/// The screen refreshes on tab return rather than watching a live query: the
/// bottom-nav shell keeps its branches alive, so a drift `watch()` here would
/// hold a subscription for the life of the app (the Phase 4 lesson).
class MyWorkScreen extends StatefulWidget {
  const MyWorkScreen({super.key, this.initialTab});

  /// The tab to open on, when a link asked for one (`/my-work?tab=pending`).
  ///
  /// Home's three count tiles are the callers: a worker who taps "2 need a
  /// fix" expects to land on those two, not on Drafts with the fix one swipe
  /// away. Null means the default, which is Drafts — the tab a worker opens
  /// this screen for unprompted.
  final TriageTab? initialTab;

  @override
  State<MyWorkScreen> createState() => _MyWorkScreenState();
}

class _MyWorkScreenState extends State<MyWorkScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(
    length: TriageTab.values.length,
    initialIndex: (widget.initialTab ?? TriageTab.drafts).index,
    vsync: this,
  );

  MyWorkRepository get _repo => GetIt.instance<MyWorkRepository>();

  Map<TriageTab, List<Submission>> _items = const {};
  bool _loading = true;
  StreamSubscription<SyncRunState>? _runs;

  @override
  void initState() {
    super.initState();
    _load();

    // The pills are drawn from `_tabs.index`, so they have to repaint when the
    // controller moves — and it moves for two reasons, not one. Tapping a pill
    // is the obvious one; **swiping the TabBarView** is the one that would have
    // been missed, and it would have left the pills pointing at a tab the
    // worker is no longer looking at.
    _tabs.addListener(() {
      if (mounted) setState(() {});
    });

    // Re-read when a sync run finishes.
    //
    // Without this the screen shows whatever was true when it was built and
    // never corrects itself: a worker who walks into signal with this tab open
    // watches their captures sit in "Waiting" indefinitely, while the record
    // has in fact been accepted by the server and marked `synced`. Only a
    // restart revealed the truth, which is not something anyone would think to
    // do — and it cost most of a day's debugging, because the stale tab was
    // read as evidence that sync was broken (BUILD_PLAN 5, item (o)).
    //
    // Counts are still re-read on demand rather than watched with a drift
    // `watch()`: the shell keeps tab branches alive, so a live query here would
    // outlive every screen that uses it (the Phase 4 lesson). A run finishing
    // is a discrete event, so a discrete refresh is the right shape.
    _runs = GetIt.instance<SyncEngine>().runs.listen((run) {
      if (!run.running) _load();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _load();
  }

  /// A second link while the screen is already alive.
  ///
  /// The shell keeps this branch's state across tab switches, so tapping a
  /// Home tile after My Work has been opened once does **not** run
  /// [initState] again: go_router rebuilds the route with a new
  /// [MyWorkScreen] carrying the new [MyWorkScreen.initialTab], and this is
  /// the only hook that sees it. Without it the first tile tapped decides the
  /// tab forever, which read on hardware as the link being broken.
  ///
  /// Only an *asked-for* tab moves the controller. A rebuild with the same
  /// request — or with none — leaves the worker wherever they swiped to.
  @override
  void didUpdateWidget(MyWorkScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final wanted = widget.initialTab;
    if (wanted != null &&
        wanted != oldWidget.initialTab &&
        _tabs.index != wanted.index) {
      _tabs.animateTo(wanted.index);
    }
  }

  @override
  void dispose() {
    _runs?.cancel();
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final loaded = <TriageTab, List<Submission>>{};
    for (final tab in TriageTab.values) {
      loaded[tab] = await _repo.itemsFor(tab);
    }
    if (!mounted) return;
    setState(() {
      _items = loaded;
      _loading = false;
    });
  }

  /// Pull-to-sync (M-UI-006): the manual trigger, available on every tab.
  Future<void> _syncNow() async {
    await GetIt.instance<SyncEngine>().syncNow();
    await _load();
  }

  Future<void> _fix(Submission rejected) async {
    final router = GoRouter.of(context);
    final tool = toolBySchemaCode(rejected.toolCode);
    if (tool == null) return;

    // Reuse a fix already in progress rather than starting a second one — two
    // replacements for one rejection is a mess only a supervisor can untangle.
    final existing = await _repo.replacementFor(rejected.id);
    if (existing == null) await _repo.startFix(rejected);

    if (!mounted) return;
    await router.push('/tool/${tool.routeCode}');
    await _load();
  }

  /// Throw away an unfinished capture, after asking.
  ///
  /// Confirmed first because it is the only destructive action a worker can take
  /// on their own data, and the answers are gone for good — there is no outbox
  /// copy of a draft and nothing on the server to pull back.
  Future<void> _discard(Submission draft) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.myWorkDiscardTitle),
        content: Text(l10n.myWorkDiscardBody),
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
    if (confirmed != true) return;
    await GetIt.instance<DraftRepository>().discard(draft.id);
    await _load();
  }

  /// Removes a record from the phone for good.
  ///
  /// Separate from [_discard], which is about an unfinished draft. This is for
  /// a record the server has refused for a reason no edit can fix — a community
  /// reference that resolves to nothing, a project the worker has lost. Those
  /// are not drafts and are not queued, so nothing else in the app will ever
  /// clear them, and they accumulate: a worker retrying a community three times
  /// leaves three of them here, each with a different error.
  ///
  /// Confirmed first, and the copy says *from the phone* rather than "delete",
  /// because the two are different and the difference is the worker's whole
  /// concern — work already sent is untouched.
  Future<void> _deleteLocally(Submission record) async {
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
    if (confirmed != true) return;
    // Reported either way. A destructive action that gives no sign it happened
    // is indistinguishable from one that silently failed — which is exactly how
    // this was described when it was first tried.
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final removed =
        await GetIt.instance<DraftRepository>().deleteLocalRecord(record.id);
    await _load();
    messenger.showSnackBar(SnackBar(
      content: Text(removed ? l10n.myWorkDeleted : l10n.myWorkDeleteFailed),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.navMyWork),
        // The design draws these as a row of pills rather than a Material
        // underlined tab strip. Worth taking: with four labels — one of which
        // is "Needs attention", ~175% longer in Hausa — an underline gives the
        // selected tab no more presence than the others, while a filled pill
        // is unmistakable at a glance and at arm's length.
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(AppSpacing.touchMin),
          child: SizedBox(
            height: AppSpacing.touchMin,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding:
                  const EdgeInsets.symmetric(horizontal: AppSpacing.gutter),
              children: [
                for (final tab in TriageTab.values) ...[
                  _TabPill(
                    label: _tabLabel(tab, l10n),
                    count: _items[tab]?.length ?? 0,
                    selected: _tabs.index == tab.index,
                    emphasise: tab == TriageTab.needsAttention,
                    onTap: () => _tabs.animateTo(tab.index),
                  ),
                  if (tab != TriageTab.values.last)
                    const SizedBox(width: AppSpacing.chipGap - 1),
                ],
              ],
            ),
          ),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : TabBarView(
              controller: _tabs,
              children: [
                for (final tab in TriageTab.values)
                  RefreshIndicator(
                    onRefresh: _syncNow,
                    child: _TabBody(
                      tab: tab,
                      items: _items[tab] ?? const [],
                      onFix: _fix,
                      onDiscard: _discard,
                      onDeleteLocally: _deleteLocally,
                      onReturn: _load,
                    ),
                  ),
              ],
            ),
    );
  }

  String _tabLabel(TriageTab tab, AppLocalizations l10n) => switch (tab) {
        TriageTab.drafts => l10n.myWorkTabDrafts,
        TriageTab.pending => l10n.myWorkTabPending,
        TriageTab.needsAttention => l10n.myWorkTabAttention,
        TriageTab.done => l10n.myWorkTabDone,
      };
}

/// A tab as a pill, with its count. The count is the point — a worker wants to
/// know there are three things needing a fix without opening the tab.
class _TabPill extends StatelessWidget {
  const _TabPill({
    required this.label,
    required this.count,
    required this.selected,
    required this.emphasise,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool selected;

  /// Needs-a-fix wears the attention colour when it is *not* the open tab, so
  /// the one tab that asks something of the worker stands out from the three
  /// that do not — and stops shouting once they are looking at it.
  final bool emphasise;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final hot = emphasise && count > 0 && !selected;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          // Pill at the design's 34, target at the 48 dp floor.
          child: Container(
            constraints: const BoxConstraints(minHeight: AppSpacing.touchMin),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.chipGap),
            child: Container(
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: 13),
              decoration: BoxDecoration(
                color: selected ? AppColors.ctaPrimary : AppColors.surfaceCard,
                borderRadius: BorderRadius.circular(AppSpacing.radiusChip),
                border: Border.all(
                  color: selected
                      ? AppColors.ctaPrimary
                      : hot
                          ? AppColors.statusAttentionDot
                          : AppColors.outlineFaint,
                  width: AppSpacing.strokeHairline,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    style: AppTextStyles.labelStrong.copyWith(
                      color: selected
                          ? AppColors.onBrand
                          : hot
                              ? AppColors.statusAttention
                              : AppColors.inkMuted,
                    ),
                  ),
                  if (count > 0) ...[
                    const SizedBox(width: AppSpacing.chipGap - 1),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.chipGap - 1),
                      decoration: BoxDecoration(
                        color: selected
                            ? AppColors.onBrand
                            : hot
                                ? AppColors.statusAttentionBg
                                : AppColors.surfaceDim,
                        borderRadius:
                            BorderRadius.circular(AppSpacing.radiusChip),
                      ),
                      child: Text(
                        '$count',
                        style: AppTextStyles.badgeMicro.copyWith(
                          color: selected
                              ? AppColors.ctaPrimary
                              : hot
                                  ? AppColors.statusAttention
                                  : AppColors.inkMuted,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TabBody extends StatelessWidget {
  const _TabBody({
    required this.tab,
    required this.items,
    required this.onFix,
    required this.onDiscard,
    required this.onDeleteLocally,
    required this.onReturn,
  });

  final TriageTab tab;
  final List<Submission> items;
  final Future<void> Function(Submission) onFix;
  final Future<void> Function(Submission) onDiscard;
  final Future<void> Function(Submission) onDeleteLocally;
  final Future<void> Function() onReturn;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    if (items.isEmpty) {
      // Still scrollable: pull-to-sync has to work on an empty tab, which is
      // exactly where a worker waiting for a review outcome will try it.
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(
            height: MediaQuery.sizeOf(context).height * 0.6,
            child: EmptyState(
              icon: switch (tab) {
                TriageTab.drafts => Icons.edit_note_rounded,
                TriageTab.pending => Icons.schedule_rounded,
                TriageTab.needsAttention => Icons.check_circle_outline_rounded,
                TriageTab.done => Icons.cloud_done_rounded,
              },
              message: switch (tab) {
                TriageTab.drafts => l10n.myWorkEmptyDrafts,
                TriageTab.pending => l10n.myWorkEmptyPending,
                TriageTab.needsAttention => l10n.myWorkEmptyAttention,
                TriageTab.done => l10n.myWorkEmptyDone,
              },
            ),
          ),
        ],
      );
    }

    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(AppSpacing.gutter),
      itemCount: items.length,
      separatorBuilder: (_, __) => const SizedBox(height: AppSpacing.s),
      itemBuilder: (context, index) => _WorkCard(
        submission: items[index],
        onFix: onFix,
        onDiscard: onDiscard,
        onDeleteLocally: onDeleteLocally,
        onReturn: onReturn,
      ),
    );
  }
}

class _WorkCard extends StatelessWidget {
  const _WorkCard({
    required this.submission,
    required this.onFix,
    required this.onDiscard,
    required this.onDeleteLocally,
    required this.onReturn,
  });

  final Submission submission;
  final Future<void> Function(Submission) onFix;
  final Future<void> Function(Submission) onDiscard;
  final Future<void> Function(Submission) onDeleteLocally;
  final Future<void> Function() onReturn;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;
    final tool = toolBySchemaCode(submission.toolCode);
    final state = SubmissionState.fromName(submission.state);
    final resumable = state == SubmissionState.draft && tool != null;
    // A sent MON-02 visit opens its report instead (M-MON02-030). Readable from
    // the moment it is captured — a supervisor asked "what did you find" does not
    // wait for a review to answer.
    final readable = !resumable &&
        submission.toolCode == 'mon02_supervision' &&
        state != SubmissionState.draft;
    // Everything else the worker sent opens read-only (mobile Phase 28). Not a
    // record needing a fix: that card's action is the fix itself.
    final viewable = !resumable &&
        !readable &&
        state != SubmissionState.draft &&
        state != SubmissionState.needsAttention;

    return Material(
      color: AppColors.surfaceCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        side: const BorderSide(color: AppColors.outlineFaint),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        onTap: resumable
            ? () async {
                await GoRouter.of(context).push('/tool/${tool.routeCode}');
                await onReturn();
              }
            : readable
                ? () => GoRouter.of(context)
                    .push('/supervision-report/${submission.id}')
                : viewable
                    ? () => GoRouter.of(context).push('/sent/${submission.id}')
                    : null,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.m),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      tool?.label(l10n) ?? submission.toolCode,
                      style: textTheme.titleMedium,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.s),
                  SyncStatusChip(state: state),
                  // Discard is offered on drafts only. A queued record belongs
                  // to the sync engine, and a sent one to a reviewer; neither is
                  // this worker's alone to throw away.
                  if (resumable) ...[
                    const SizedBox(width: AppSpacing.xs),
                    IconButton(
                      icon: const Icon(Icons.delete_outline_rounded),
                      color: AppColors.inkMuted,
                      tooltip: l10n.myWorkDiscardDraft,
                      // Explicit, not the theme's default 40: Phase 12's
                      // accessibility sweep failed hand-typed sizes under the
                      // 48 dp floor, and the app's own minimum is larger again.
                      constraints: const BoxConstraints(
                        minWidth: AppSpacing.touchMin,
                        minHeight: AppSpacing.touchMin,
                      ),
                      onPressed: () => onDiscard(submission),
                    ),
                  ],
                  // And on a record the server has refused. Not the same act as
                  // discarding a draft, which is why it is a separate callback
                  // with its own wording: this one exists because a refusal no
                  // edit can fix leaves work that nothing in the app would ever
                  // clear. Deliberately NOT offered on queued or sent records —
                  // a queued one belongs to the sync engine and a sent one to a
                  // reviewer, and that reasoning is unchanged.
                  if (state == SubmissionState.needsAttention) ...[
                    const SizedBox(width: AppSpacing.xs),
                    IconButton(
                      icon: const Icon(Icons.delete_outline_rounded),
                      color: AppColors.inkMuted,
                      tooltip: l10n.myWorkDeleteRecord,
                      constraints: const BoxConstraints(
                        minWidth: AppSpacing.touchMin,
                        minHeight: AppSpacing.touchMin,
                      ),
                      onPressed: () => onDeleteLocally(submission),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                l10n.myWorkSavedOn(_formatDate(submission.capturedAt)),
                style:
                    textTheme.bodyMedium?.copyWith(color: AppColors.inkMuted),
              ),
              if (state == SubmissionState.needsAttention)
                _AttentionBlock(
                  submission: submission,
                  onFix: tool == null ? null : () => onFix(submission),
                ),
              if (resumable) ...[
                const SizedBox(height: AppSpacing.s),
                Row(
                  children: [
                    const Icon(Icons.play_arrow_rounded,
                        size: 20, color: AppColors.primaryDark),
                    const SizedBox(width: AppSpacing.xs),
                    Text(
                      l10n.actionContinue,
                      style: textTheme.labelLarge
                          ?.copyWith(color: AppColors.primaryDark),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Plain `yyyy-mm-dd`: this string is a fact, not prose, and the same in
  /// both languages. Localized month names would only make two locales'
  /// layouts differ for no gain a field worker can use.
  static String _formatDate(DateTime at) {
    String two(int n) => n.toString().padLeft(2, '0');
    final local = at.toLocal();
    return '${local.year}-${two(local.month)}-${two(local.day)}';
  }
}

/// The rejection explanation (M-SYS-020 plain language).
///
/// Three layers, deliberately: the **headline** is the app's own localized
/// sentence, chosen by who rejected it and why; the **note** is the reviewer's
/// or the server's own words, shown as a quote because a human wrote it for
/// this worker and paraphrasing it would lose information; the **details** are
/// the machine's field paths, folded away where they cannot frighten anyone.
///
/// The invariant this satisfies: no raw server text is ever presented as the
/// app speaking, and no localized text ever replaces what a supervisor said.
class _AttentionBlock extends StatelessWidget {
  const _AttentionBlock({required this.submission, required this.onFix});

  final Submission submission;
  final VoidCallback? onFix;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;
    final code = submission.attentionCode;
    final note = submission.attentionReason;
    final details = _fieldErrors(submission.attentionDetailJson);

    // A code the *device* wrote means the ingest validator or the transport
    // refused it; anything else is a human reviewer's code.
    final fromServer = code == PushService.reasonCodeIngestRejected ||
        code == PushService.reasonCodeBatchRejected;
    final undeliverable = code == PushService.reasonCodeServerUnavailable;
    final notOnProject = code == PushService.reasonCodeProjectNotAssigned;

    // Three headlines, not two. "This could not be sent" is true of an
    // assignment refusal but says the wrong thing about it — it points at the
    // network, which is fine, and invites a retry, which cannot work.
    final headline = notOnProject
        ? l10n.myWorkAttentionNotOnProject
        : undeliverable
            ? l10n.myWorkAttentionNotSent
            : fromServer
                ? l10n.myWorkAttentionFromServer
                : l10n.myWorkAttentionFromReviewer;
    final noteLabel = fromServer || undeliverable || notOnProject
        ? l10n.myWorkNoteFromServer
        : l10n.myWorkNoteFromReviewer;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: AppSpacing.s),
        // Material, not a decorated Container: the details expander is a
        // ListTile, and a ListTile paints its splash on the nearest Material
        // ancestor — over a plain coloured box the ink would be invisible.
        Material(
          color: AppColors.statusAttentionBg,
          borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.s + AppSpacing.xs),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.error_rounded,
                        size: 20, color: AppColors.statusAttention),
                    const SizedBox(width: AppSpacing.xs),
                    Expanded(
                      child: Text(
                        headline,
                        style: textTheme.titleSmall
                            ?.copyWith(color: AppColors.statusAttention),
                      ),
                    ),
                  ],
                ),
                if (note != null && note.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.s),
                  Text(
                    noteLabel,
                    style: textTheme.labelMedium
                        ?.copyWith(color: AppColors.inkMuted),
                  ),
                  const SizedBox(height: 2),
                  Text(note, style: textTheme.bodyMedium),
                ],
                if (details.isNotEmpty)
                  Theme(
                    // A bare expander: the default divider lines read as a
                    // second card inside this one.
                    data: Theme.of(context)
                        .copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      title: Text(
                        l10n.myWorkDetails,
                        style: textTheme.labelLarge,
                      ),
                      tilePadding: EdgeInsets.zero,
                      childrenPadding:
                          const EdgeInsets.only(bottom: AppSpacing.s),
                      children: [
                        for (final line in details)
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: Padding(
                              padding: const EdgeInsets.only(bottom: 2),
                              child:
                                  Text('• $line', style: textTheme.bodySmall),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (onFix != null) ...[
          const SizedBox(height: AppSpacing.s),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              // 48 dp floor holds even inside a card (M-UI targets).
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(AppSpacing.touchMin),
              ),
              onPressed: onFix,
              icon: const Icon(Icons.build_rounded),
              label: Text(l10n.myWorkFix),
            ),
          ),
        ],
      ],
    );
  }

  /// `errors[]` from a push rejection → one line each.
  ///
  /// Sentence first: the server's `message` is already written for a field
  /// worker (sync-contract §7.4), so it leads. Then the payload path, then the
  /// machine `code` — both of which exist for the supervisor or developer this
  /// expander is really for, and neither of which a worker has to read.
  static List<String> _fieldErrors(String? json) {
    if (json == null || json.isEmpty) return const [];
    try {
      final decoded = jsonDecode(json);
      if (decoded is! List) return const [];
      return [
        for (final entry in decoded)
          if (entry is Map)
            [
              (entry['message'] ?? '').toString(),
              (entry['path'] ?? '').toString(),
              (entry['code'] ?? entry['error_code'] ?? '').toString(),
            ].where((part) => part.isNotEmpty).join(' · '),
      ].where((line) => line.isNotEmpty).toList();
    } on Object {
      return const [];
    }
  }
}
