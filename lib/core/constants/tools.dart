import 'package:flutter/material.dart';

import '../../l10n/gen/app_localizations.dart';

/// The three CoMM-R components the capture grid groups by (SRD-M §3).
enum ToolCategory { mobilization, monitoring, reporting }

/// Registry of every mobile capture tool (SRD-M §3, §3B; ADD-REP §3).
///
/// Tiles on the Capture grid render from this list; the [phase] ties each
/// tool to BUILD_PLAN.md so unbuilt tools show an honest "coming in phase N"
/// screen instead of a dead end.
class ToolDef {
  const ToolDef({
    required this.code,
    required this.icon,
    required this.label,
    required this.phase,
    this.schemaCode,
    this.supervisorOnly = false,
    this.dipGated = false,
    this.projectScoped = false,
    this.optIn = false,
    this.categoryOverride,
  });

  /// Workbook tool code, e.g. 'MOB-04'.
  final String code;

  /// Published form-schema code on the Platform (null = no schema-driven
  /// capture yet, tile shows the phase placeholder).
  final String? schemaCode;

  final IconData icon;

  /// Localized display name.
  final String Function(AppLocalizations) label;

  /// BUILD_PLAN.md phase in which this tool ships.
  final int phase;

  /// Visible to supervisors only (MOB-02 screening).
  final bool supervisorOnly;

  /// Tile appears only when the team has an approved DIP day (M-REP-004).
  final bool dipGated;

  /// The capture cannot be filed without an active project, so the tool refuses
  /// to open without one rather than producing a record with nowhere to go.
  ///
  /// Set per tool, **not** per category, because the two anchors are different:
  /// these tools stamp a project and most of them pick from a project's
  /// communities, whereas REP-06/07 anchor to a DIP day and are gated by
  /// [dipGated] instead. Gating a day-anchored tool on the project chip would
  /// hide a tally the worker is entitled to file.
  ///
  /// The trade this creates is real and worth stating: a worker whose
  /// assignment changes mid-round is refused a *new* capture. Drafts already
  /// open are untouched — the project is stamped once at draft creation and
  /// never re-stamped (`DraftRepository._adoptProject`) — and the refusal
  /// screen says what to do about it. The alternative is a record the server
  /// files under nothing, which nobody discovers for weeks.
  final bool projectScoped;

  /// Which section this tool appears under, when the workbook code prefix is not
  /// the right answer.
  ///
  /// The prefix is almost always right, and it is derived rather than typed for
  /// exactly that reason. MON-04 is the exception: attendance is *reported* work —
  /// its sheet is the means of verification an Activity Report cites, and the
  /// payment sheet beside it is validated against it — so it belongs with the
  /// reports a worker files, not with the trackers they maintain. Moved on request
  /// (2026-09-09); the workbook code stays MON-04, because the code is the tool's
  /// identity on both sides of the wire and renaming it would break the contract to
  /// tidy a grid.
  final ToolCategory? categoryOverride;

  /// Off the grid until the worker asks for it in Settings.
  ///
  /// Unlike [dipGated], nothing about the device decides this — the worker
  /// does, and they can undo it in one tap on a screen that names the tools.
  /// That is what makes hiding acceptable here: the switch *is* the
  /// explanation, so the tile's absence is never a mystery with nowhere to go.
  ///
  /// Today exactly REP-01 and REP-02 carry it, and `settingsPeriodicReports`
  /// names both. A third tool taking this flag needs that copy revisited, or
  /// the switch starts governing something it does not mention.
  final bool optIn;

  /// Route path segment, e.g. 'mob-04'.
  String get routeCode => code.toLowerCase();

  /// Grid grouping — the workbook code prefix, unless the tool says otherwise.
  ToolCategory get category =>
      categoryOverride ??
      switch (code.split('-').first) {
        'MON' => ToolCategory.monitoring,
        'REP' => ToolCategory.reporting,
        _ => ToolCategory.mobilization,
      };
}

List<ToolDef> toolsIn(ToolCategory category) =>
    [for (final t in kTools) if (t.category == category) t];

/// The tools a worker may actually see in [category] right now (M-REP-004).
///
/// Only [ToolDef.dipGated] tools are filtered, and only on [hasDipDay]. A pure
/// function rather than a branch inside the grid, so the rule can be tested
/// without pumping a widget — and so there is one place to read when the answer
/// to "why can't I see the tally" is needed.
///
/// **Hidden, not disabled** — the one place this app hides a tool rather than
/// explaining it, so the difference is worth stating. A `supervisorOnly` tile
/// stays visible and says "Supervisor" because the answer is permanent: a field
/// worker will never screen a mobilizer, and a tile that teaches that once is
/// better than a gap they wonder about forever. A DIP gate is the opposite —
/// temporary, resolved by a sync, and true of *most* days for *most* users,
/// since campaign execution is a fraction of the year. A permanent tile
/// explaining a temporary absence would be two dead tiles among the reports for
/// eleven months.
///
/// Since phase 19 the Reporting section is no longer empty outside a campaign:
/// the weekly, monthly and activity reports (REP-01/02/05) are ordinary
/// project-scoped captures and are always there, so the gate now hides two tiles
/// among five rather than emptying the section. The empty state that explained
/// the gate is therefore reachable only for a category with no tools at all —
/// which today is none — and the DIP-gated pair simply appear beside the reports
/// when a plan day arrives.
///
/// [showOptIn] is the second gate and a different kind of thing: the *worker*
/// decides it, in Settings, and the switch that decides it names the tools by
/// name. So the hidden-not-explained objection above does not apply — the
/// explanation is one screen away and the worker put it there.
List<ToolDef> visibleToolsIn(
  ToolCategory category, {
  required bool hasDipDay,
  required bool showOptIn,
}) =>
    [
      for (final t in toolsIn(category))
        if ((hasDipDay || !t.dipGated) && (showOptIn || !t.optIn)) t,
    ];

const kTools = <ToolDef>[
  ToolDef(
    code: 'MOB-04',
    schemaCode: 'mob04_community',
    icon: Icons.holiday_village_rounded,
    label: _communityMapping,
    phase: 4,
    projectScoped: true,
  ),
  ToolDef(
    code: 'MOB-05',
    schemaCode: 'mob05_stakeholder',
    icon: Icons.groups_rounded,
    label: _stakeholders,
    phase: 6,
    projectScoped: true,
  ),
  ToolDef(
    code: 'MOB-07',
    schemaCode: 'mob07_resource',
    icon: Icons.inventory_2_rounded,
    label: _resources,
    phase: 6,
    projectScoped: true,
  ),
  // MOB-08 is a web-owned grid; the handset adds one activity to it rather than
  // authoring the plan (M-MOB08-010/020). The capture goes through the ordinary
  // review gate and a supervisor's approval appends it to the community's plan,
  // from where the MON-01 tracker sync picks it up.
  ToolDef(
    code: 'MOB-08',
    schemaCode: 'mob08_activity',
    icon: Icons.playlist_add_rounded,
    label: _actionPlanActivity,
    phase: 13,
    projectScoped: true,
  ),
  ToolDef(
    code: 'MOB-09',
    schemaCode: 'mob09_needs',
    icon: Icons.checklist_rounded,
    label: _needsAssessment,
    phase: 7,
    projectScoped: true,
  ),
  ToolDef(
    code: 'MOB-10',
    schemaCode: 'mob10_prioritization',
    icon: Icons.low_priority_rounded,
    label: _prioritization,
    phase: 7,
    projectScoped: true,
  ),
  ToolDef(
    code: 'MOB-11',
    schemaCode: 'mob11_problem_tree',
    icon: Icons.account_tree_rounded,
    label: _problemTree,
    phase: 8,
    projectScoped: true,
  ),
  ToolDef(
    code: 'MOB-12',
    schemaCode: 'mob12_problem_analysis',
    icon: Icons.psychology_alt_rounded,
    label: _problemAnalysis,
    phase: 8,
    projectScoped: true,
  ),
  // MOB-18 is MOB-08's story one component over: a web-owned grid the handset adds
  // one activity to (M-MOB18-010/020), reviewed, and on approval appended to the
  // community's Transition Road Map — from where the MON-03 tracker sync picks it up.
  // Its timeline is a month range, the contract's first use of `date_range`.
  ToolDef(
    code: 'MOB-18',
    schemaCode: 'mob18_activity',
    icon: Icons.moving_rounded,
    label: _transitionRoadmapActivity,
    phase: 17,
    projectScoped: true,
  ),
  // MOB-13's field leg (M-MOB13-020, W-MOB13-050): the team files ONE day of its
  // Detailed Implementation Plan against a header the supervisor opened on the
  // web. Project-scoped like the captures around it, and deliberately **not**
  // `dipGated`: this is the tool that files the days the gate waits for, so
  // gating it on a cached day would lock the door from the inside.
  ToolDef(
    code: 'MOB-13',
    schemaCode: 'mob13_day_plan',
    icon: Icons.edit_calendar_rounded,
    label: _dayPlan,
    phase: 23,
    projectScoped: true,
  ),
  ToolDef(
    code: 'MOB-02',
    schemaCode: 'mob02_screening',
    icon: Icons.badge_rounded,
    label: _screening,
    phase: 8,
    supervisorOnly: true,
    projectScoped: true,
  ),
  ToolDef(
    code: 'MON-01',
    icon: Icons.track_changes_rounded,
    label: _tracker,
    phase: 9,
  ),
  // MON-03, like MON-01, is not a capture: no `schemaCode`, because its document is
  // published `mode: system` and never rendered. The route resolves it to the same
  // hand-built screen with the transition config.
  ToolDef(
    code: 'MON-03',
    icon: Icons.moving_rounded,
    label: _transitionTracker,
    phase: 18,
  ),
  ToolDef(
    code: 'MON-02',
    schemaCode: 'mon02_supervision',
    icon: Icons.fact_check_rounded,
    label: _supervisionVisit,
    phase: 9,
    supervisorOnly: true,
    projectScoped: true,
  ),
  // Attendance sits in **Reporting**, not Monitoring (2026-09-09). The sheet is
  // what an Activity Report cites as its means of verification, and the payment
  // sheet below is validated against it — so a worker filing the day's reports finds
  // all three in one place. The code stays MON-04: it is the tool's identity on the
  // wire (`mon04_attendance`), and renaming it to tidy a grid would break a contract.
  ToolDef(
    code: 'MON-04',
    schemaCode: 'mon04_attendance',
    icon: Icons.how_to_reg_rounded,
    label: _attendance,
    phase: 9,
    projectScoped: true,
    categoryOverride: ToolCategory.reporting,
  ),
  // REP-01/02/05 are the field-filed narrative reports (ADD-REP v1.3, M-REP-005..007).
  // Ordinary one-shot captures from a published document — nothing here knows a
  // report from a screening — except that the server does not queue them for the
  // generic review: on ingest each becomes a Reports Studio instance and is
  // reviewed there (sync contract §7.12). Project-scoped like every other report
  // about a project's work, and NOT DIP-gated: a week's report is filed whether or
  // not a campaign is running.
  // REP-01/02 are [ToolDef.optIn]: off the grid until Settings turns them on.
  // A weekly and a monthly report are a *periodic* obligation, so for most
  // workers on most days these two tiles are two of five in Reporting that
  // cannot be filed yet — and a grid whose tiles are mostly not-for-today
  // teaches people to stop reading it. REP-05 stays: an activity report is
  // filed when an activity happens, which is any day.
  ToolDef(
    code: 'REP-01',
    schemaCode: 'rep01_weekly',
    icon: Icons.calendar_view_week_rounded,
    label: _weeklyReport,
    phase: 19,
    projectScoped: true,
    optIn: true,
  ),
  ToolDef(
    code: 'REP-02',
    schemaCode: 'rep02_monthly',
    icon: Icons.calendar_month_rounded,
    label: _monthlyReport,
    phase: 19,
    projectScoped: true,
    optIn: true,
  ),
  ToolDef(
    code: 'REP-05',
    schemaCode: 'rep05_activity',
    icon: Icons.summarize_rounded,
    label: _activityReport,
    phase: 19,
    projectScoped: true,
  ),
  // REP-03 — the payment sheet (W-REP-013, M-REP-008). Shaped like MON-04 on
  // purpose: the same activity header, then a card list of people. The server
  // validates it against the attendance for the same activity — every payee must be
  // on that sheet, and there may not be more payees than attendees — so a sheet
  // filed before its attendance arrives is *held* rather than refused, and one
  // naming somebody who was not there comes back rejected with the rows named.
  //
  // Not opt-in and not DIP-gated: paying participants happens on the day an
  // activity happens. Project-scoped like everything else that pays for a project's
  // work.
  ToolDef(
    code: 'REP-03',
    schemaCode: 'rep03_payment',
    icon: Icons.payments_rounded,
    label: _paymentSheet,
    phase: 20,
    projectScoped: true,
  ),
  ToolDef(
    code: 'REP-07',
    schemaCode: 'rep07_tally',
    icon: Icons.exposure_plus_1_rounded,
    label: _tally,
    phase: 10,
    dipGated: true,
  ),
  ToolDef(
    code: 'REP-06',
    schemaCode: 'rep06_noncompliance',
    icon: Icons.event_repeat_rounded,
    label: _nonCompliance,
    phase: 10,
    dipGated: true,
  ),
];

ToolDef? toolByRouteCode(String routeCode) {
  for (final tool in kTools) {
    if (tool.routeCode == routeCode) return tool;
  }
  return null;
}

/// Lookup by published schema code — what a submission row stores in
/// `tool_code`, and therefore what My Work has to translate into a name.
ToolDef? toolBySchemaCode(String schemaCode) {
  for (final tool in kTools) {
    if (tool.schemaCode == schemaCode) return tool;
  }
  return null;
}

String _communityMapping(AppLocalizations l) => l.toolCommunityMapping;
String _stakeholders(AppLocalizations l) => l.toolStakeholders;
String _resources(AppLocalizations l) => l.toolResources;
String _actionPlanActivity(AppLocalizations l) => l.toolActionPlanActivity;
String _transitionRoadmapActivity(AppLocalizations l) =>
    l.toolTransitionRoadmapActivity;
String _needsAssessment(AppLocalizations l) => l.toolNeedsAssessment;
String _prioritization(AppLocalizations l) => l.toolPrioritization;
String _problemTree(AppLocalizations l) => l.toolProblemTree;
String _problemAnalysis(AppLocalizations l) => l.toolProblemAnalysis;
String _screening(AppLocalizations l) => l.toolScreening;
String _tracker(AppLocalizations l) => l.toolTracker;
String _transitionTracker(AppLocalizations l) => l.toolTransitionTracker;
String _supervisionVisit(AppLocalizations l) => l.toolSupervisionVisit;
String _attendance(AppLocalizations l) => l.toolAttendance;
String _weeklyReport(AppLocalizations l) => l.toolWeeklyReport;
String _monthlyReport(AppLocalizations l) => l.toolMonthlyReport;
String _activityReport(AppLocalizations l) => l.toolActivityReport;
String _paymentSheet(AppLocalizations l) => l.toolPaymentSheet;
String _tally(AppLocalizations l) => l.toolTally;
String _nonCompliance(AppLocalizations l) => l.toolNonCompliance;
String _dayPlan(AppLocalizations l) => l.toolDayPlan;
