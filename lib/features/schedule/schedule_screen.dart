import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';

import '../../core/db/app_database.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/utils/app_dates.dart';
import '../../core/widgets/empty_state.dart';
import '../../l10n/gen/app_localizations.dart';
import '../auth/data/auth_repository.dart';
import '../capture/data/option_catalog.dart';
import 'data/day_outcome_repository.dart';
import 'data/dip_day_repository.dart';
import 'domain/dip_day_view.dart';
import 'presentation/day_outcome_sheet.dart';

/// DIP "My Schedule" read-only view (M-MOB13-010, FR-M-022).
///
/// The plan is authored on the web, signed off there, and arrives over the
/// inbox stream (`dip_schedule`, contract §7.5). Nothing on this screen writes:
/// a day a device could edit would be a plan three people had already signed.
///
/// **Mine, not the team's.** One header carries a day per field user per date,
/// and the inbox delivers all of them; this screen shows the signed-in worker's
/// own days plus the planner's team days, never a colleague's (asked for
/// 2026-09-19). The rule lives in `DipDayRepository`, keyed on the session
/// user's id, so the picker and any later reader can share it. A **date
/// filter** in the app bar narrows the list to one calendar day — the question
/// "what am I doing on the 5th" without scrolling past the round.
///
/// Refreshed on entry rather than watched. A drift `watch()` in a screen the
/// bottom-nav shell keeps alive never unsubscribes (gotcha 8), and the schedule
/// changes when a pull lands, not while a worker is reading it.
class ScheduleScreen extends StatefulWidget {
  const ScheduleScreen({super.key});

  @override
  State<ScheduleScreen> createState() => _ScheduleScreenState();
}

class _ScheduleScreenState extends State<ScheduleScreen> {
  late final DipDayRepository _repo = GetIt.instance<DipDayRepository>();
  late final DipGeoNames _geo = DipGeoNames(GetIt.instance<AppDatabase>());
  // The schedule's one write (M-MOB13-030): what became of a day. Separate from
  // the read-only repository on purpose, and reconciled on every load the way
  // the tracker's deltas are — an auto-applied delta has no inbox event.
  late final DayOutcomeRepository _outcomes =
      GetIt.instance<DayOutcomeRepository>();
  final OptionCatalog _catalog = OptionCatalog(GetIt.instance<AppDatabase>());
  Set<String> _reapply = const {};

  List<DipDayView>? _upcoming;
  List<DipDayView> _past = const [];
  Map<String, String> _wardNames = const {};

  /// The signed-in user's id, read once per load; null when no session user
  /// is cached, in which case nothing is hidden (see `DipDayView.isOwnedBy`).
  String? _me;

  /// The date the worker asked to see, or null for the whole schedule.
  DateTime? _filterDate;

  /// The days on [_filterDate], when one is set.
  List<DipDayView> _onDate = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await _outcomes.reconcile();
    await _catalog.warmUp();
    final user = await GetIt.instance<AuthRepository>().sessionUser();
    final me = (user?['id'] as Object?)?.toString();
    final upcoming = await _repo.upcoming(ownerId: me);
    final past = await _repo.past(ownerId: me);
    final filter = _filterDate;
    final onDate = filter == null
        ? const <DipDayView>[]
        : await _repo.onDate(filter, ownerId: me);
    final reapply = <String>{};
    for (final day in [...upcoming, ...past]) {
      if (day.pendingOutcome != null && await _outcomes.needsReapply(day.id)) {
        reapply.add(day.id);
      }
    }
    // Geo arrives as refdata uuids, so names come from the reference mirror.
    // Resolved once for the whole list, never per row inside build.
    final names = <String, String>{};
    for (final day in [...upcoming, ...past]) {
      final id = day.wardId;
      if (id == null || names.containsKey(id)) continue;
      final name = await _geo.wardName(id);
      if (name != null) names[id] = name;
    }
    if (!mounted) return;
    setState(() {
      _me = me;
      _upcoming = upcoming;
      _reapply = reapply;
      _past = past;
      _onDate = onDate;
      _wardNames = names;
    });
  }

  /// The date filter. The picker spans a year either side of today: a round
  /// is planned weeks ahead and reviewed weeks after, and a bound tighter than
  /// that would refuse a date the schedule actually holds.
  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _filterDate ?? now,
      firstDate: DateTime(now.year - 1, now.month, now.day),
      lastDate: DateTime(now.year + 1, now.month, now.day),
    );
    if (picked == null || !mounted) return;
    setState(() => _filterDate = picked);
    await _load();
  }

  Future<void> _clearDate() async {
    setState(() => _filterDate = null);
    await _load();
  }

  /// Open the outcome sheet for [day] and queue what the worker answered.
  Future<void> _recordOutcome(DipDayView day) async {
    final l10n = AppLocalizations.of(context);
    final hausa = Localizations.localeOf(context).languageCode == 'ha';
    final answer = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => DayOutcomeSheet(
        day: day,
        reasons: _catalog.choicesOfList(
          'day_outcome_reasons',
          hausa: hausa,
          answered: [
            if ((day.outcome?.reasonCode ?? '').isNotEmpty)
              day.outcome!.reasonCode!,
          ],
        ),
        needsReapply: _reapply.contains(day.id),
      ),
    );
    if (answer == null) return;
    final queued = await _outcomes.record(
      day.id,
      status: answer['status'] as String,
      reasonCode: answer['reason_code'] as String?,
      comment: answer['comment'] as String?,
    );
    if (!mounted) return;
    if (queued) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.scheduleOutcomeQueued)));
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hausa =
        !AppDates.intlKnows(Localizations.localeOf(context).languageCode);
    final upcoming = _upcoming;
    final filter = _filterDate;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.navSchedule),
        actions: [
          IconButton(
            tooltip: l10n.scheduleFilterDate,
            onPressed: _pickDate,
            icon: Icon(filter == null
                ? Icons.calendar_today_outlined
                : Icons.event_available_rounded),
          ),
        ],
      ),
      body: upcoming == null
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: filter != null
                  // One date. The chip names it and clears it; the list is that
                  // day's cards or a note that the worker has nothing planned.
                  ? ListView(
                      padding: const EdgeInsets.all(AppSpacing.gutter),
                      children: [
                        _DateFilterChip(
                          label: l10n.scheduleShowingDate(
                              AppDates.long(filter, l10n, hausa: hausa)),
                          onClear: _clearDate,
                        ),
                        const SizedBox(height: AppSpacing.m),
                        if (_onDate.isEmpty)
                          EmptyState(
                            icon: Icons.event_busy_rounded,
                            message: l10n.scheduleEmptyForDate,
                          )
                        else
                          for (final day in _onDate)
                            _DayCard(
                              day: day,
                              wardNames: _wardNames,
                              me: _me,
                              past: day.hasArrived,
                              reapply: _reapply.contains(day.id),
                              onRecord: () => _recordOutcome(day),
                            ),
                      ],
                    )
                  : upcoming.isEmpty && _past.isEmpty
                      ? Stack(children: [
                          ListView(), // lets the pull-to-refresh gesture work when empty
                          EmptyState(
                            icon: Icons.calendar_month_rounded,
                            message: l10n.emptySchedule,
                          ),
                        ])
                      : ListView(
                          padding: const EdgeInsets.all(AppSpacing.gutter),
                          children: [
                            for (final day in upcoming)
                              _DayCard(
                                day: day,
                                wardNames: _wardNames,
                                me: _me,
                                reapply: _reapply.contains(day.id),
                                onRecord: () => _recordOutcome(day),
                              ),
                            if (_past.isNotEmpty) ...[
                              const SizedBox(height: AppSpacing.s),
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                    vertical: AppSpacing.s),
                                child: Text(
                                  l10n.schedulepast,
                                  style:
                                      Theme.of(context).textTheme.titleMedium,
                                ),
                              ),
                              for (final day in _past)
                                _DayCard(
                                    day: day,
                                    wardNames: _wardNames,
                                    me: _me,
                                    past: true,
                                    reapply: _reapply.contains(day.id),
                                    onRecord: () => _recordOutcome(day)),
                            ],
                          ],
                        ),
            ),
    );
  }
}

/// The date the list is narrowed to, and the one way out of it.
class _DateFilterChip extends StatelessWidget {
  const _DateFilterChip({required this.label, required this.onClear});

  final String label;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: InputChip(
        avatar: const Icon(Icons.event_rounded, size: 18),
        label: Text(label),
        onDeleted: onClear,
        deleteButtonTooltipMessage: l10n.scheduleClearDate,
      ),
    );
  }
}

class _DayCard extends StatelessWidget {
  const _DayCard({
    required this.day,
    required this.wardNames,
    required this.onRecord,
    this.me,
    this.past = false,
    this.reapply = false,
  });

  final DipDayView day;
  final Map<String, String> wardNames;
  final bool past;

  /// The signed-in user's id. A day they filed themselves does not need to
  /// say who planned it; the name is shown only when the list is unfiltered
  /// (no session user) and a colleague's day is on screen.
  final String? me;

  /// Opens the outcome sheet (M-MOB13-030). Offered from the day's date onward.
  final VoidCallback onRecord;

  /// The worker's unsent outcome was refused as stale (see the sheet's notice).
  final bool reapply;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final hausa =
        !AppDates.intlKnows(Localizations.localeOf(context).languageCode);
    final ward = wardNames[day.wardId];

    return Card(
      margin: const EdgeInsets.only(bottom: AppSpacing.m),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.m),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              AppDates.long(day.date, l10n, hausa: hausa),
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            // The settlement name gets the full width and wraps on its own; the
            // high-risk marker sits on the line below rather than beside it.
            //
            // It was a `Row` with the name `Expanded` and the chip alongside,
            // and the Hausa gate caught it overflowing by 1 px at 360 dp — the
            // margin between "fits" and "clips" for a chip whose label is a
            // translated phrase is not a margin worth having. Structurally safe
            // beats tuned (Phase 3B gotcha 4), especially since widget-test font
            // metrics are not the device's and a 1 px miss here is a real one
            // there.
            Text(day.settlement, style: theme.textTheme.titleLarge),
            if (ward != null ||
                day.teamCode != null ||
                _showOwner ||
                day.highRisk ||
                day.hasArrived)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: Wrap(
                  spacing: AppSpacing.s,
                  runSpacing: AppSpacing.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (ward != null || day.teamCode != null || _showOwner)
                      Text(
                        [
                          ward,
                          if (day.teamCode != null)
                            l10n.scheduleTeam(day.teamCode!),
                          // Whose day this is — only when it is not the
                          // worker's own. With the list filtered to them, a
                          // "Planned by <their name>" on every card would be
                          // noise; it earns its place only for a colleague's
                          // day, which is on screen only when no session user
                          // is cached (M-MOB13-020).
                          if (_showOwner)
                            l10n.schedulePlannedBy(day.capturedBy!),
                        ].whereType<String>().join(' · '),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    // What became of the day (W-MOB13-060) — icon + word, no
                    // sync colour, for the reason the high-risk chip gives.
                    _OutcomeChip(day: day, l10n: l10n),
                    if (day.highRisk)
                      // Deliberately not a status colour. The four sync colours
                      // mean one thing each everywhere (M-UI-005) and "high
                      // risk" is not a sync state; icon + word carries it
                      // without making a colour claim the palette would then owe
                      // an answer for.
                      Chip(
                        avatar:
                            const Icon(Icons.priority_high_rounded, size: 18),
                        label: Text(l10n.scheduleHighRisk),
                        visualDensity: VisualDensity.compact,
                      ),
                  ],
                ),
              ),
            const SizedBox(height: AppSpacing.m),
            if (day.meetingPoint != null)
              _Line(
                  icon: Icons.groups_rounded,
                  label: l10n.scheduleMeetingPoint,
                  value: day.meetingPoint!),
            if (day.transport != null)
              _Line(
                  icon: Icons.directions_rounded,
                  label: l10n.scheduleTransport,
                  value: day.transport!),
            // Two fields, two lines. The server splits distance from travel
            // time (contract §7.5) and joining them would invent a format.
            if (day.distanceFromMeetingPoint != null)
              _Line(
                  icon: Icons.straighten_rounded,
                  label: l10n.scheduleDistance,
                  value: day.distanceFromMeetingPoint!),
            if (day.estimatedTravelTime != null)
              _Line(
                  icon: Icons.schedule_rounded,
                  label: l10n.scheduleTravelTime,
                  value: day.estimatedTravelTime!),
            if (day.route != null)
              _Line(
                  icon: Icons.route_rounded,
                  label: l10n.scheduleRoute,
                  value: day.route!),
            for (final place in day.importantPlaces)
              if (_placeLine(place) != null)
                _Line(
                    icon: Icons.place_rounded,
                    label: l10n.schedulePlace,
                    value: _placeLine(place)!),
            if (day.settlementHead != null)
              _Line(
                  icon: Icons.person_rounded,
                  label: l10n.scheduleSettlementHead,
                  value: day.settlementHead!),
            if (day.targets.isNotEmpty) ...[
              const Divider(height: AppSpacing.l),
              Text(l10n.scheduleTargets, style: theme.textTheme.titleSmall),
              const SizedBox(height: AppSpacing.s),
              Wrap(
                spacing: AppSpacing.s,
                runSpacing: AppSpacing.s,
                children: [
                  for (final entry in day.targets.entries)
                    Chip(
                      label: Text(
                          '${_targetLabel(entry.key, l10n)}: ${entry.value}'),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
            ],
            // From the day's date onward, the team says what became of it
            // (M-MOB13-030). Offered on earlier days too — an outcome is
            // recorded the evening after, or the morning after that.
            if (day.hasArrived) ...[
              const SizedBox(height: AppSpacing.m),
              if (day.outcome?.byName != null && day.pendingOutcome == null)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                  child: Text(
                    l10n.scheduleOutcomeRecordedBy(day.outcome!.byName!),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  onPressed: onRecord,
                  icon: Icon(reapply
                      ? Icons.sync_problem_rounded
                      : Icons.fact_check_rounded),
                  label: Text(day.shownStatus == 'upcoming' ||
                          day.shownStatus == 'not_reported'
                      ? l10n.scheduleRecordOutcome
                      : l10n.scheduleChangeOutcome),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  bool get _showOwner =>
      day.capturedBy != null && (me == null || day.capturedById != me);

  String? _placeLine(Map<String, dynamic> place) {
    final parts = [place['type'], place['details']]
        .map((v) => v?.toString().trim())
        .where((v) => v != null && v.isNotEmpty)
        .cast<String>();
    return parts.isEmpty ? null : parts.join(' — ');
  }

  /// Target keys are the server's own, so an unknown one is shown humanised
  /// rather than dropped: a number the plan carries is a number the worker
  /// should see, even on a build that predates the key.
  String _targetLabel(String key, AppLocalizations l10n) => switch (key) {
        'households_planned' => l10n.scheduleTargetHouseholds,
        'vaccine_doses_required' => l10n.scheduleTargetDoses,
        'vials_given' => l10n.scheduleTargetVials,
        'safety_boxes' => l10n.scheduleTargetSafetyBoxes,
        _ => key.replaceAll('_', ' '),
      };
}

class _Line extends StatelessWidget {
  const _Line({required this.icon, required this.label, required this.value});

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.s),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: AppSpacing.s),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    )),
                Text(value, style: theme.textTheme.bodyLarge),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// What became of the day, as a chip — icon + word, never a sync colour. A
/// pending (unsent) outcome shows as the worker recorded it, marked "Sending".
class _OutcomeChip extends StatelessWidget {
  const _OutcomeChip({required this.day, required this.l10n});

  final DipDayView day;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final status = day.shownStatus;
    final (label, icon) = switch (status) {
      'achieved' => (l10n.scheduleOutcomeAchieved, Icons.check_circle_rounded),
      'partially_achieved' => (
          l10n.scheduleOutcomePartial,
          Icons.adjust_rounded
        ),
      'not_achieved' => (l10n.scheduleOutcomeNotAchieved, Icons.cancel_rounded),
      'not_reported' => (
          l10n.scheduleOutcomeNotReported,
          Icons.help_outline_rounded
        ),
      _ => (l10n.scheduleOutcomeUpcoming, Icons.schedule_rounded),
    };
    final pending = day.pendingOutcome != null;
    return Chip(
      avatar: Icon(icon, size: 18),
      label: Text(pending ? '$label · ${l10n.scheduleOutcomeSending}' : label),
      visualDensity: VisualDensity.compact,
    );
  }
}
