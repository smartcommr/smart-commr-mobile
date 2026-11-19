import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';

import '../../../core/db/app_database.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/fields/picker_row.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../auth/data/auth_repository.dart';
import '../../capture/data/option_catalog.dart';
import '../../capture/presentation/pictogram_registry.dart';
import '../data/tracker_row_repository.dart';
import '../domain/tracker_kind.dart';
import '../domain/tracker_row_view.dart';
import 'row_update_sheet.dart';

/// MON-01 "Implementation Plan" (M-MON01-010..030).
///
/// The file keeps its name: the screen is the same one, and renaming the file would
/// cost every reader who greps the phase-9 notes for it.
///
/// The tool that is not a capture. `mon01_row_update` is published `mode:
/// system` — the renderer refuses it on purpose — because a tracker row is a
/// living document edited repeatedly, not a form filled once. So this screen is
/// hand-built: it lists the rows the device mirrors, and each update it saves
/// becomes a row-scoped delta in the ordinary outbox.
class MyActivitiesScreen extends StatefulWidget {
  const MyActivitiesScreen({
    super.key,
    this.communityId,
    this.config = TrackerKindConfig.implementation,
  });

  /// Which living tracker this is — MON-01's rows or MON-03's. One screen for both:
  /// they are the same behaviour class and differ only in their columns, exactly as
  /// the web's `TrackerGrid` treats them.
  final TrackerKindConfig config;

  /// Arrives as `?community=` from a community's detail screen, so the tool can be
  /// opened for one community rather than only as the whole assigned list. One screen
  /// with a filter rather than a second screen: the load, reconcile, sheet and discard
  /// wiring is all the same, and only the predicate differs.
  final String? communityId;

  @override
  State<MyActivitiesScreen> createState() => _MyActivitiesScreenState();
}

class _MyActivitiesScreenState extends State<MyActivitiesScreen> {
  late final TrackerRowRepository _repo =
      GetIt.instance<TrackerRowRepository>(param1: widget.config);
  final OptionCatalog _catalog = OptionCatalog(GetIt.instance<AppDatabase>());

  List<TrackerRowView>? _rows;
  String? _myName;
  bool _mineOnly = false;

  /// The chosen community — null once [_chosen] is true means "all of them".
  ///
  /// Held in state rather than read from the widget so the selector can change it,
  /// and remembered in [_rememberedCommunityKey] so a worker who works one
  /// community all week is not re-choosing it every time they open the tool. A
  /// community passed in the route wins over the remembered one: arriving from a
  /// community's own screen is a statement about *this* visit.
  String? _communityId;
  String? _communityName;

  /// Whether a community has been chosen **at all**, which is not the same as
  /// [_communityId] being null.
  ///
  /// Nothing is listed until it is true. The tool used to open on every activity
  /// in scope, which is a list of another community's work in front of somebody
  /// who came to update one row of their own; "all activities" is a deliberate
  /// choice a worker can make, not the thing that happens when they have not
  /// chosen. That is why the remembered value distinguishes three states and not
  /// two: **missing** is never-chosen, `''` is chose-all, an id is that community.
  bool _chosen = false;

  /// Every community this device holds activities for, with counts — the
  /// selector's options.
  List<({String id, String name, int count})> _communities = const [];

  String get _rememberedCommunityKey => widget.config.rememberedCommunityKey;

  @override
  void initState() {
    super.initState();
    _communityId = widget.communityId;
    _chosen = widget.communityId != null;
    _load(restore: widget.communityId == null);
  }

  Future<void> _load({bool restore = false}) async {
    // Warmed here, like every other screen that reads the option mirror
    // (`communities_screen`, `community_detail_screen`, `stakeholders_screen`).
    await _catalog.warmUp();
    final db = GetIt.instance<AppDatabase>();
    final communities = await _repo.communitiesWithRows();

    if (restore) {
      final remembered = await db.kvGet(_rememberedCommunityKey);
      if (remembered != null && remembered.isEmpty) {
        _chosen = true; // chose all, last time
      } else if (remembered != null && communities.any((c) => c.id == remembered)) {
        _chosen = true;
        _communityId = remembered;
      }
      // A remembered community that no longer holds activities falls back to
      // unchosen rather than to everything: the tool asks again instead of
      // answering a question the worker did not put.
    }

    // Nothing is read until a choice exists — the empty list here is the prompt
    // state, not an answer about what this community has.
    final rows = _chosen
        ? await _repo.rows(communityId: _communityId)
        : const <TrackerRowView>[];
    // The same source MOB-07/09/12's completed-by prefill reads.
    final user = await GetIt.instance<AuthRepository>().sessionUser();
    final name = (user?['full_name'] as String?)?.trim();
    if (!mounted) return;
    setState(() {
      _rows = rows;
      _myName = name;
      _communities = communities;
      _communityName = _communityId == null
          ? null
          : communities
              .where((c) => c.id == _communityId)
              .map((c) => c.name)
              .firstOrNull;
    });
  }

  /// Switches the list to one community, or to all of them when [id] is null.
  Future<void> _chooseCommunity(String? id) async {
    final db = GetIt.instance<AppDatabase>();
    setState(() {
      _communityId = id;
      _communityName = null;
      _chosen = true;
      _rows = null; // so the spinner shows rather than the previous community's rows
    });
    // `''` for all, so the next open can tell "chose everything" from "has not
    // chosen" — the distinction the prompt state rests on.
    await db.kvPut(_rememberedCommunityKey, id ?? '');
    await _load();
  }

  List<TrackerRowView> get _visible {
    final rows = _rows ?? const <TrackerRowView>[];
    if (!_mineOnly) return rows;
    return [
      for (final row in rows)
        if (row.isResponsible(_myName)) row,
    ];
  }

  Future<void> _openSheet(TrackerRowView row) async {
    final l10n = AppLocalizations.of(context);
    if (row.trackerId == null) {
      // Nothing to send against. Said out loud rather than silently disabling
      // the row — an inert card with no explanation is the shape of bug this
      // project has chased twice.
      _toast(l10n.trackerNoTracker);
      return;
    }
    final proposed = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => RowUpdateSheet(
        row: row,
        config: widget.config,
        statusChoices: _statusChoices(answered: row.status),
      ),
    );
    if (proposed == null) return;
    final queued = await _repo.saveDelta(row.rowId, proposed);
    if (!mounted) return;
    _toast(queued ? l10n.trackerUpdateQueued : l10n.trackerNothingChanged);
    await _load();
  }

  /// Community scope first: an empty *community* is a different fact from an empty
  /// assignment, and `trackerEmpty`'s "for your communities" is wrong inside one.
  String _emptyMessage(AppLocalizations l10n, List<TrackerRowView> rows) {
    // Before anything is chosen this is a prompt, not a finding — it must not say
    // there are no activities, because nothing has been looked at yet.
    if (!_chosen) {
      return _communities.isEmpty ? l10n.trackerEmpty : l10n.trackerChooseCommunity;
    }
    if (rows.isEmpty) {
      return _communityId != null ? l10n.trackerEmptyCommunity : l10n.trackerEmpty;
    }
    // A filter that found nothing says so, and says how to undo it. `responsible` is
    // free text, so "no matches" is at least as likely to be a spelling as an absence.
    return l10n.trackerEmptyMine;
  }

  /// The community selector's options: every community holding activities, with
  /// its count, and "all" first so the whole list is always one tap away.
  Future<List<PickOption>> _communityOptions(AppLocalizations l10n) async => [
        (value: '', name: l10n.trackerAllCommunities),
        for (final c in _communities)
          (value: c.id, name: l10n.trackerCommunityWithCount(c.name, c.count)),
      ];

  /// The live status options, in the admin's order.
  ///
  /// [answered] is the row's own stored code: passing it keeps a status the list no
  /// longer offers visible **and selected**, so the worker is not forced to overwrite
  /// a value they never chose in order to save a comment.
  List<OptionChoice> _statusChoices({String? answered}) => _catalog.choicesOfList(
        TrackerKindConfig.statusListCode,
        hausa: Localizations.localeOf(context).languageCode == 'ha',
        answered: [if (answered != null && answered.isNotEmpty) answered],
      );

  Future<void> _discard(TrackerRowView row) async {
    await _repo.discardPending(row.rowId);
    await _load();
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final rows = _rows;
    final visible = _visible;
    // Built once for the list rather than per card. Includes any code the rows hold
    // that the list no longer offers, so a retired status still reads as words.
    final statusLabels = {
      for (final choice in _catalog.choicesOfList(
        TrackerKindConfig.statusListCode,
        hausa: Localizations.localeOf(context).languageCode == 'ha',
        answered: [for (final row in visible) if (row.status != null) row.status!],
      ))
        choice.code: choice.label,
    };

    return Scaffold(
      appBar: AppBar(title: Text(widget.config.title(l10n))),
      body: rows == null
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: Column(
                children: [
                  // Always shown, even with nothing to list: when a community's
                  // activities have not arrived, the selector is how a worker
                  // checks they are looking at the right one.
                  _communitySelector(l10n),
                  if (rows.isNotEmpty) _filterBar(l10n),
                  Expanded(
                    child: visible.isEmpty
                        ? Stack(children: [
                            ListView(),
                            EmptyState(
                              icon: Icons.track_changes_rounded,
                              message: _emptyMessage(l10n, rows),
                              // Offered only once a community has been chosen and
                              // came back empty. Before that it would be an escape
                              // from a question nobody has answered yet.
                              action: _chosen && _communityId != null && rows.isEmpty
                                  ? OutlinedButton(
                                      onPressed: () => _chooseCommunity(null),
                                      child: Text(l10n.trackerShowAllCommunities),
                                    )
                                  : null,
                            ),
                          ])
                        : ListView.builder(
                            padding: const EdgeInsets.all(AppSpacing.gutter),
                            itemCount: visible.length,
                            itemBuilder: (_, i) => _RowCard(
                              row: visible[i],
                              statusLabel: statusLabels[visible[i].status],
                              onTap: () => _openSheet(visible[i]),
                              onDiscard: () => _discard(visible[i]),
                            ),
                          ),
                  ),
                ],
              ),
            ),
    );
  }

  /// Which community's activities are listed (M-MON01-010).
  ///
  /// The tool used to list every activity in scope, which on a device covering
  /// several communities is a long list a worker has to read past to find the two
  /// rows they came for. Choosing the community first is how the work is actually
  /// organised — a visit is to *a* community.
  ///
  /// `PickerRow` rather than a `DropdownButton`: it is the app's control for "a
  /// long list you choose one thing from", it searches, and it opens full-width
  /// instead of into a menu that clips a settlement name on a 360 dp screen.
  Widget _communitySelector(AppLocalizations l10n) => Padding(
        padding: const EdgeInsets.fromLTRB(
            AppSpacing.gutter, AppSpacing.s, AppSpacing.gutter, 0),
        child: PickerRow(
          icon: Icons.holiday_village_rounded,
          label: l10n.trackerCommunityLabel,
          // Null leaves `PickerRow`'s own "tap to choose" placeholder in place,
          // which is the honest label before anything is chosen — and is why this
          // reads `_chosen` rather than `_communityId`, since a chosen "all" and
          // an unanswered picker are both a null id.
          //
          // Never a bare uuid: an unnamed community would read as one, so the
          // count line in the list is what tells a worker they picked right.
          selectionLabel: !_chosen
              ? null
              : _communityId == null
                  ? l10n.trackerAllCommunities
                  : _communityName ?? l10n.trackerFilterCommunity,
          load: () => _communityOptions(l10n),
          onPicked: (option) =>
              _chooseCommunity(option.value.isEmpty ? null : option.value),
        ),
      );

  Widget _filterBar(AppLocalizations l10n) => Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.gutter, vertical: AppSpacing.s),
        // A Wrap and a line below it, not one Row. Two chips plus the hint fits in
        // English and overflows at 360 dp in Hausa — a settlement name beside "Nawa"
        // beside a sentence is three growable things on one line, which is one more
        // than a narrow screen has room for.
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FilterChip(
              selected: _mineOnly,
              label: Text(l10n.trackerFilterMine),
              onSelected: (value) => setState(() => _mineOnly = value),
            ),
            const SizedBox(height: AppSpacing.xs),
            // The looseness is stated, not hidden. The server ships every row in
            // scope because `responsible` is free text with no user reference and
            // there is no Team model, so "mine" is a helpful guess and the worker
            // needs to know that before they trust an empty list.
            Text(
              l10n.trackerFilterMineHint,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ],
        ),
      );
}

class _RowCard extends StatelessWidget {
  const _RowCard(
      {required this.row,
      required this.statusLabel,
      required this.onTap,
      required this.onDiscard});

  final TrackerRowView row;
  final String? statusLabel;
  final VoidCallback onTap;
  final VoidCallback onDiscard;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: AppSpacing.m),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.m),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (row.communityName != null)
                Text(row.communityName!,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    )),
              const SizedBox(height: AppSpacing.xs),
              Text(row.activity ?? l10n.trackerUntitledActivity,
                  style: theme.textTheme.titleMedium),
              const SizedBox(height: AppSpacing.s),
              // Status, plus the unsent/attention marker, wrapped rather than
              // laid out in a Row — three chips of translated text on a 360 dp
              // screen is exactly where an overflow lives.
              Wrap(
                spacing: AppSpacing.s,
                runSpacing: AppSpacing.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _StatusChip(status: row.status, label: statusLabel),
                  if (row.needsReapply)
                    _NoticeChip(
                      icon: Icons.sync_problem_rounded,
                      label: l10n.trackerNeedsReapply,
                    )
                  else if (row.hasPending)
                    _NoticeChip(
                      icon: Icons.schedule_send_rounded,
                      label: l10n.trackerWaitingToSend,
                    ),
                ],
              ),
              if (row.responsible != null)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.s),
                  child: Text(
                    '${l10n.trackerResponsible}: ${row.responsible}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              if (row.hasPending && !row.needsReapply)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: onDiscard,
                    child: Text(l10n.trackerDiscardChange),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The row's own status. Deliberately **not** `SyncStatusChip`: Planned /
/// Ongoing / Completed is where the activity has got to, and the four sync
/// colours mean one thing each everywhere in the app (M-UI-005). Borrowing
/// `statusSynced` teal for "Completed" would read as "sent" on a row whose
/// change is still in the outbox — the exact mistake Phase 7 shipped in
/// Section H and had to unpick.
class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.status, required this.label});

  final String? status;

  /// Resolved from the option list by the screen. It used to be a switch over three
  /// literal codes whose fallback read "Not set" — so a row holding a status an admin
  /// had added showed as having no status at all.
  final String? label;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final code = status ?? '';
    if (code.isEmpty) {
      return Chip(
        avatar: const Icon(Icons.help_outline_rounded, size: 18),
        label: Text(l10n.trackerNoStatus),
        visualDensity: VisualDensity.compact,
      );
    }
    // No icon for a code this build has no glyph for — see `pictogram_registry`.
    final icon = optionGlyph(code);
    return Chip(
      avatar: icon == null ? null : Icon(icon, size: 18),
      label: Text(label ?? OptionCatalog.humanize(code)),
      visualDensity: VisualDensity.compact,
    );
  }
}

/// An advisory marker, in the notice palette Phase 7 added for exactly this —
/// something to act on that is not a sync state.
class _NoticeChip extends StatelessWidget {
  const _NoticeChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) => Chip(
        avatar: Icon(icon, size: 18, color: AppColors.noticeAction),
        label: Text(label),
        backgroundColor: AppColors.noticeActionBg,
        visualDensity: VisualDensity.compact,
      );
}
