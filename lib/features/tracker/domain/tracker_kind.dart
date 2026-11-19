import '../../../l10n/gen/app_localizations.dart';

/// What kind of control a tracker column needs.
enum TrackerFieldType {
  /// A code from `plan_activity_status` — the one coded column either kind has.
  status,

  /// `YYYY-MM-DD`.
  date,

  /// The free-text note a worker leaves: MON-01's `comments`, MON-03's
  /// `follow_up_action`.
  note,

  /// Read-only, planning-owned. Shown so a worker knows which row they are
  /// answering for, never editable — see [TrackerKindConfig.facts].
  fact,
}

/// One tracker column: the payload key, the control it needs, and its label.
class TrackerField {
  const TrackerField(this.key, this.type, this.label);

  final String key;
  final TrackerFieldType type;
  final String Function(AppLocalizations) label;
}

/// Everything that differs between the two living trackers on the handset.
///
/// MON-01 (Implementation Plan) and MON-03 (Transition Tracker) are the same behaviour
/// class — a server-owned row edited repeatedly, offline, as a row-scoped delta — and
/// differ only in which plan seeds them and which columns they carry. So they share one
/// screen, one sheet, one repository and one mirror table, and this is the object that
/// tells them apart.
///
/// The web made the same call first: `TrackerGrid` takes a `kind` and serves both.
/// Duplicating the reconcile-on-read, the stale re-apply, the community selector and
/// the remembered choice to change a column list would have been the worse half of that
/// choice — two places for every future fix, and the phase-31 experience says such
/// pairs drift within one release.
class TrackerKindConfig {
  const TrackerKindConfig({
    required this.storedKind,
    required this.toolCode,
    required this.historySegment,
    required this.title,
    required this.editable,
    required this.facts,
    required this.rememberedCommunityKey,
  });

  /// The value in `tracker_rows.trackerKind`, matching the server's `TrackerKind`.
  final String storedKind;

  /// The `tool_code` a row delta rides under. Separate per kind because the server
  /// has to know which model a bare `tracker` uuid belongs to — the two handlers
  /// deliberately refuse each other's ids.
  final String toolCode;

  /// The path segment in `…/trackers/<segment>/history`.
  final String historySegment;

  final String Function(AppLocalizations) title;

  /// The columns a worker may change, in the order the sheet shows them.
  ///
  /// Narrower than the server allows for both kinds, on purpose: the rest of a row is
  /// auto-populated from the plan, and a handset that could rewrite it would let one
  /// worker quietly redefine the activity everybody else is reporting against.
  final List<TrackerField> editable;

  /// The planning columns, read-only, in display order.
  final List<TrackerField> facts;

  /// Where this kind's last community choice is kept, in `KvStore`.
  ///
  /// **Separate per kind**: the two tools cover different work, and inheriting the
  /// other's community would open one of them on a list the worker did not ask for.
  ///
  /// Three states, and they are not two: **missing** is never-chosen (the prompt),
  /// `''` is chose-all, an id is that community. A test that wants a returning worker
  /// writes this key rather than copying the literal.
  final String rememberedCommunityKey;

  /// The option list both kinds' `status` binds (W-SYS-013). Shared, and shared with
  /// the MOB-08 and MOB-18 capture forms, so a status an admin adds appears in all of
  /// them or none.
  static const statusListCode = 'plan_activity_status';

  static const implementation = TrackerKindConfig(
    storedKind: 'implementation',
    toolCode: 'mon01_row_update',
    historySegment: 'implementation',
    title: _implementationTitle,
    editable: [
      TrackerField('status', TrackerFieldType.status, _statusLabel),
      TrackerField('start_date', TrackerFieldType.date, _startDateLabel),
      TrackerField('end_date', TrackerFieldType.date, _endDateLabel),
      TrackerField('comments', TrackerFieldType.note, _commentsLabel),
    ],
    facts: [
      TrackerField('objective', TrackerFieldType.fact, _objectiveLabel),
      TrackerField('activity_description', TrackerFieldType.fact, _descriptionLabel),
      TrackerField('responsible', TrackerFieldType.fact, _responsibleLabel),
      TrackerField('mov', TrackerFieldType.fact, _movLabel),
      TrackerField('frequency_of_reporting', TrackerFieldType.fact, _frequencyLabel),
    ],
    rememberedCommunityKey: 'tracker_last_community',
  );

  static const transition = TrackerKindConfig(
    storedKind: 'transition',
    toolCode: 'mon03_row_update',
    historySegment: 'transition',
    title: _transitionTitle,
    editable: [
      TrackerField('status', TrackerFieldType.status, _statusLabel),
      TrackerField('activity_date', TrackerFieldType.date, _activityDateLabel),
      TrackerField('follow_up_action', TrackerFieldType.note, _followUpLabel),
    ],
    facts: [
      TrackerField('responsible', TrackerFieldType.fact, _responsibleLabel),
      TrackerField('timeline', TrackerFieldType.fact, _timelineLabel),
    ],
    rememberedCommunityKey: 'transition_last_community',
  );

  /// By the tool code on the route (`MON-01` / `MON-03`).
  static TrackerKindConfig? forTool(String toolCode) => switch (toolCode) {
        'MON-01' => implementation,
        'MON-03' => transition,
        _ => null,
      };

  /// The note column — the one field whose key differs but whose role does not.
  TrackerField get note =>
      editable.firstWhere((f) => f.type == TrackerFieldType.note);

  /// Column key → label, for the history sheet's diff lines.
  Map<String, String> fieldLabels(AppLocalizations l10n) => {
        for (final f in [...editable, ...facts]) f.key: f.label(l10n),
      };
}

String _implementationTitle(AppLocalizations l) => l.toolTracker;
String _transitionTitle(AppLocalizations l) => l.toolTransitionTracker;
String _statusLabel(AppLocalizations l) => l.trackerStatus;
String _startDateLabel(AppLocalizations l) => l.trackerStartDate;
String _endDateLabel(AppLocalizations l) => l.trackerEndDate;
String _activityDateLabel(AppLocalizations l) => l.trackerActivityDate;
String _commentsLabel(AppLocalizations l) => l.trackerComments;
String _followUpLabel(AppLocalizations l) => l.trackerFollowUpAction;
String _objectiveLabel(AppLocalizations l) => l.trackerObjective;
String _descriptionLabel(AppLocalizations l) => l.trackerDescription;
String _responsibleLabel(AppLocalizations l) => l.trackerResponsible;
String _movLabel(AppLocalizations l) => l.trackerMov;
String _frequencyLabel(AppLocalizations l) => l.trackerFrequency;
String _timelineLabel(AppLocalizations l) => l.trackerTimeline;
