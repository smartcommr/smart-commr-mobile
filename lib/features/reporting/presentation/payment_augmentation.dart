import 'package:flutter/material.dart';

import '../../../core/media/attendance_sheet_queue.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../capture/domain/form_schema_doc.dart';
import '../../capture/presentation/capture_augmentation.dart';
import '../../capture/presentation/form_session.dart';
import '../../capture/presentation/plan_row_card.dart';
import '../../monitoring/presentation/sheet_capture_screen.dart';
import '../../tracker/data/tracker_row_repository.dart';
import '../data/attendance_source.dart';
import '../data/photographed_sheets.dart';

/// REP-03's three render-time affordances (W-REP-013, M-REP-008).
///
/// The payment sheet is deliberately shaped like the attendance sheet — the same
/// activity header, then a card list of people — because the server validates one
/// against the other: **every payee must be on the attendance for that activity, and
/// there may not be more payees than attendees.** Everything here exists to make a
/// worker likely to pass that check while they are still standing where they can fix
/// it, rather than reading a rejection hours later:
///
///   1. the plan-row picker, so the activity is *the same activity* the attendance
///      names — matched on the row id, not on wording;
///   2. **prefill from the attendance this device captured**, so the names are
///      byte-identical to the ones the server will match against;
///   3. the two field rules JSON Schema states but no client enforces on its own —
///      a NUBAN is exactly ten digits, an amount is whole naira.
///
/// What is deliberately absent: any attempt to run the subset check here. The
/// device holds *its own* captures, and the sheet is checked against the server's
/// committed session, which may hold rows another device filed. A handset that
/// refused a payee it could not see locally would block correct sheets.
class PaymentAugmentation extends CaptureAugmentation {
  const PaymentAugmentation(
      this._implementation, this._transition, this._attendance, this._sheets);

  final TrackerRowRepository _implementation;
  final TrackerRowRepository _transition;
  final AttendanceSourceRepository _attendance;

  /// Whether the paper route has already been taken for this activity — see
  /// [PhotographedSheets]. Both cards below consult it, because the form used to
  /// have no way of knowing that the worker had answered it by other means.
  final PhotographedSheets _sheets;

  static const paymentToolCode = 'rep03_payment';

  /// The anchor, named as MON-04 v2 and REP-05 name it — one vocabulary, three tools.
  static const sourceKindProperty = 'activity_source_kind';
  static const sourceIdProperty = 'activity_source_id';
  static const actionPlanKind = 'action_plan';
  static const transitionRoadmapKind = 'transition_roadmap';

  static const activityTitleProperty = 'activity_title';
  static const payeesProperty = 'payees';
  static const payeeNameProperty = 'full_name';
  static const accountNumberProperty = 'account_number';
  static const amountProperty = 'amount';

  /// A NUBAN is exactly ten digits (`common.validators.validate_nuban`).
  static const nubanLength = 10;

  @override
  bool handles(String code) => code == paymentToolCode;

  @override
  FieldSpec? adapt(
    FieldSpec field,
    FormSession session,
    AppLocalizations l10n, {
    required bool hausa,
  }) {
    if (field.property != sourceIdProperty) return null;
    // The card below the source picker writes it; a box would invite a uuid.
    return field.asHiddenByTool();
  }

  /// The two field rules the server also enforces (`payment_checks`), so a sheet
  /// that passed here is never refused for something the handset could have said.
  ///
  /// Both are attached to the child field, which `toolIssuesIn` visits with the
  /// *item* scope — so the blocker lands on the card it blames and carries its index,
  /// the same shape MON-04's attendee-name rule uses.
  @override
  String? blocks(
    FieldSpec field,
    Map<String, dynamic> scope,
    AppLocalizations l10n,
  ) {
    if (field.property == payeeNameProperty && field.widget == FieldWidget.text) {
      final name = (scope[payeeNameProperty] ?? '').toString().trim();
      // Only once the card carries something else — refusing a freshly added card
      // the instant it appears makes Add feel broken (MON-04's lesson).
      if (name.isEmpty && _hasAnyOtherAnswer(scope)) {
        return l10n.paymentPayeeNameRequired;
      }
      return null;
    }

    if (field.property == accountNumberProperty) {
      final digits = (scope[accountNumberProperty] ?? '')
          .toString()
          .replaceAll(RegExp(r'\D'), '');
      // Blank is allowed: finance completes the bank details on the web, and a
      // worker who does not hold them must still be able to file who was paid.
      if (digits.isNotEmpty && digits.length != nubanLength) {
        return l10n.paymentAccountLength;
      }
      return null;
    }

    if (field.property == amountProperty) {
      final raw = scope[amountProperty];
      if (raw == null || (raw is String && raw.trim().isEmpty)) return null;
      final amount = raw is int ? raw : int.tryParse(raw.toString().trim());
      if (amount == null || amount < 0) return l10n.paymentAmountRequired;
      return null;
    }

    return null;
  }

  @override
  Widget? below(
    BuildContext context,
    FieldSpec field,
    FormSession session,
    Map<String, dynamic> scope,
  ) {
    // The plan-row picker, under the source question.
    if (field.property == sourceKindProperty) {
      final kind = session.valueOf(field, scope) as String?;
      final TrackerRowRepository repository;
      switch (kind) {
        case actionPlanKind:
          repository = _implementation;
        case transitionRoadmapKind:
          repository = _transition;
        default:
          return null;
      }
      return PlanRowCard(
        repository: repository,
        session: session,
        kind: kind!,
        communityId: (session.payload['community'] as String?)?.trim(),
        rowIdProperty: sourceIdProperty,
        startProperty: 'activity_start',
        endProperty: 'activity_end',
      );
    }

    // The paper path (M-REP-009), at the **foot** of the activity section rather
    // than under `activity_title`. The title is still what gates it — the park
    // endpoint requires it, so a sheet cannot be photographed before the activity
    // it pays for has a name, and the card checks that on tap — but that is a rule
    // about when it may be used, not about where it sits. Under the title it landed
    // between the title and the dates, interrupting a header the worker is still
    // filling in; worse once it became the photographed receipt, because the way
    // out of the form was buried mid-section. See [isSectionFootFor].
    if (isSectionFootFor(session.doc, field, activityTitleProperty)) {
      return _PaperPathCard(session: session, sheets: _sheets);
    }

    // The prefill, attached to the repeatable itself so it renders above the cards
    // rather than inside one of them.
    if (field.property == payeesProperty &&
        field.widget == FieldWidget.repeatableGroup) {
      return _PrefillCard(
          session: session, attendance: _attendance, sheets: _sheets);
    }

    return null;
  }

  static bool _hasAnyOtherAnswer(Map<dynamic, dynamic> item) {
    for (final entry in item.entries) {
      if (entry.key == payeeNameProperty) continue;
      final value = entry.value;
      if (value == null) continue;
      if (value is String && value.trim().isEmpty) continue;
      if (value is bool && !value) continue;
      return true;
    }
    return false;
  }
}

/// Leave a capture that is already complete by the other route.
///
/// The photograph is the record — it posts to `/api/v1/payment-sheets` on its own
/// and becomes a `PaymentExtract` a reviewer commits into a `PaymentSheet` — so
/// the draft behind it is not half-finished work, it is a form nobody needs.
///
/// **This is the exit, and there is no other.** The payees rule cannot be relaxed
/// to let the form go instead: the server refuses a sheet with no payees in three
/// separate places — `minItems: 1` on the published document, `check_payment`'s
/// `NO_PAYEES` validator at push, and the ingest handler itself — with the reason
/// stated in the schema seed, that "a payment sheet with nobody on it is not a
/// record of anything". A handset that allowed the send would only move the
/// refusal later and land the record in Needs a fix.
///
/// Confirmed first, and the dialog says the typed answers go, because this is a
/// delete and `savePayload` cannot bring the row back afterwards.
///
/// Shared by both cards — the one at the foot of the activity section and the one
/// above the payees list — so a worker meets the same exit wherever they are when
/// they realise they need it.
Future<void> closePaymentForm(BuildContext context, FormSession session) async {
  final l10n = AppLocalizations.of(context);
  final navigator = Navigator.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(l10n.paymentSheetCloseTitle),
      content: Text(l10n.paymentSheetCloseBody),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: Text(l10n.actionCancel),
        ),
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(l10n.paymentSheetCloseForm),
        ),
      ],
    ),
  );
  if (confirmed != true) return;
  await session.drafts.discard(session.draftId);
  // `popUntil`, not `pop`: these cards render on the form *and* inside the payees
  // section editor, which is a route of its own — a single pop from there would
  // land back on a form whose draft no longer exists.
  navigator.popUntil((route) => route.isFirst);
  messenger
    ..clearSnackBars()
    ..showSnackBar(SnackBar(content: Text(l10n.paymentSheetClosed)));
}

/// The way into the paper path: photograph the sheet people signed for their money.
///
/// A `below` widget that navigates rather than collects — the shape MON-04's paper
/// card and MOB-11's tree screen both use. It answers no field, and the venue is
/// deliberately not where a page of account numbers gets transcribed.
///
/// **Reads the session at tap time, never at build time.** A form autosaves text
/// silently (`write(silent: true)`, no `notifyListeners`, so the cursor survives), so
/// nothing rebuilds while the worker types and a card that read the title in `build`
/// would be several keystrokes stale. MON-04's equivalent was shipped that way once
/// and never appeared on a handset at all.
class _PaperPathCard extends StatefulWidget {
  const _PaperPathCard({required this.session, required this.sheets});

  final FormSession session;
  final PhotographedSheets sheets;

  @override
  State<_PaperPathCard> createState() => _PaperPathCardState();
}

class _PaperPathCardState extends State<_PaperPathCard> {
  /// Pages already photographed for this activity, so the card can stop
  /// inviting a route the worker has already taken and start saying what
  /// happens next. Re-read after the camera returns.
  int _pages = 0;

  FormSession get session => widget.session;

  @override
  void initState() {
    super.initState();
    _look();
  }

  /// Re-read on rebuild for the same reason [_PrefillCardState._look] does: the
  /// activity is chosen on the section above, and a card that looked once would
  /// answer for an activity the worker had not picked yet.
  @override
  void didUpdateWidget(_PaperPathCard old) {
    super.didUpdateWidget(old);
    _look();
  }

  Future<void> _look() async {
    final found = await widget.sheets.forActivity(
      parkPath: kParkPaymentSheet,
      activityRowId: _text(PaymentAugmentation.sourceIdProperty),
      activityTitle: _text(PaymentAugmentation.activityTitleProperty),
    );
    if (!mounted || found.length == _pages) return;
    setState(() => _pages = found.length);
  }

  String _text(String key) => (session.payload[key] ?? '').toString().trim();

  Future<void> _close() => closePaymentForm(context, session);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    if (_pages > 0) return _photographed(context, l10n);
    return Card(
      margin: const EdgeInsets.only(top: AppSpacing.s),
      child: ListTile(
        leading: const Icon(Icons.photo_camera_rounded, color: AppColors.noticeAction),
        title: Text(l10n.paymentSheetOpenPaperPath),
        subtitle: Text(l10n.paymentSheetPaperBody),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: _openCamera,
      ),
    );
  }

  /// The photographed state: what was taken, what happens to it, and the way
  /// out. The two actions are the only ones that make sense here — another page
  /// (a real disbursement runs to sixteen), or leave.
  Widget _photographed(BuildContext context, AppLocalizations l10n) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(top: AppSpacing.s),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.m),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.check_circle_rounded,
                    size: 20, color: AppColors.noticeSettled),
                const SizedBox(width: AppSpacing.s),
                Expanded(
                  child: Text(
                    l10n.paymentSheetPhotographed(_pages),
                    style: theme.textTheme.labelLarge,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(l10n.paymentSheetPhotographedBody,
                style: theme.textTheme.bodyMedium),
            const SizedBox(height: AppSpacing.s),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _openCamera,
                    icon: const Icon(Icons.add_a_photo_rounded),
                    label: Text(l10n.paymentSheetAddAnotherPage),
                  ),
                ),
                const SizedBox(width: AppSpacing.s),
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: _close,
                    icon: const Icon(Icons.check_rounded),
                    label: Text(l10n.paymentSheetCloseForm),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// Open the sheet camera for this activity, then re-read: the card's whole
  /// job is to reflect what came back, and a push that was never awaited left it
  /// showing the invitation over a sheet the worker had just photographed.
  Future<void> _openCamera() async {
    final l10n = AppLocalizations.of(context);
    final title = _text(PaymentAugmentation.activityTitleProperty);
    final community = _text('community');
    // Refused with a reason rather than a dead tile. Both are required by the
    // park endpoint, and the community is what finance matches the sheet
    // against — a photograph filed without it could not be checked at all.
    if (title.isEmpty || community.isEmpty) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(l10n.paymentSheetNeedsActivity)));
      return;
    }
    final source = _text(PaymentAugmentation.sourceKindProperty);
    final rowId = _text(PaymentAugmentation.sourceIdProperty);
    // Before the camera, not after: the server refuses a planned source with no
    // row, and a photograph queued that way can never be handed in.
    if (PlanRowCard.lacksRow(source, rowId)) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(l10n.sheetNeedsPlanRow)));
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SheetCaptureScreen(
          activityTitle: title,
          communityId: community,
          projectId: session.projectId,
          activityLocation:
              _text('activity_location').isEmpty ? null : _text('activity_location'),
          activitySource: source.isEmpty ? null : source,
          activityRowId: rowId.isEmpty ? null : rowId,
          parkPath: kParkPaymentSheet,
          titleOverride: (l) => l.paymentSheetPaperTitle,
          explainerOverride: (l) => l.paymentSheetPaperExplainer,
          emptyBodyOverride: (l) => l.paymentSheetPaperBody,
        ),
      ),
    );
    final before = _pages;
    await _look();
    // **Offer the exit at the moment it becomes true.** The photograph is the
    // record; the form behind it is one nobody needs, and its payees rule can
    // never be satisfied by somebody who deliberately did not type them. Left to
    // find the way out later, a worker walks into Payees and meets "Add at least
    // 1" — which is correct for the typed route and flatly contradicts the
    // promise this route just made them. Asking here is what stops them ever
    // being in that state.
    if (mounted && _pages > before) await _close();
  }
}

/// "Copy the people on the attendance you captured for this activity."
///
/// Blanks-only in the sense that matters: it fills the payee list **only when it is
/// empty**, so a worker who has started typing is never overwritten. Bank details
/// and amounts are deliberately left blank — the attendance sheet does not hold
/// them, and inventing a zero would look like a decision somebody made.
class _PrefillCard extends StatefulWidget {
  const _PrefillCard({
    required this.session,
    required this.attendance,
    required this.sheets,
  });

  final FormSession session;
  final AttendanceSourceRepository attendance;

  /// So this card can tell three situations apart that all used to read as one
  /// blunt "no attendance captured on this device": the payees are coming off a
  /// photographed payment sheet and need not be typed at all; the attendance
  /// exists but on paper, so its names are not here to copy; or there is
  /// genuinely nothing.
  final PhotographedSheets sheets;

  @override
  State<_PrefillCard> createState() => _PrefillCardState();
}

class _PrefillCardState extends State<_PrefillCard> {
  AttendanceSource? _source;
  bool _looked = false;

  /// Pages of this payment sheet already photographed — so the payees are
  /// finance's to enter, and the red "Add at least 1" beneath this card is
  /// pointing at work the worker deliberately did not do. A count rather than a
  /// flag because the card says how many, and a sheet runs to sixteen.
  int _paymentPages = 0;

  /// The *attendance* for this activity was photographed. Not the same thing:
  /// the payees still have to be typed here, but "capture the attendance first"
  /// is no longer advice — it has been captured, and its names are on their way
  /// to the server rather than to this phone.
  bool _attendanceOnPaper = false;

  @override
  void initState() {
    super.initState();
    _look();
  }

  /// Read at build-adjacent moments rather than once: the anchor is chosen on the
  /// section above this one, and a card that looked before the worker got there
  /// would report "no attendance" forever.
  @override
  void didUpdateWidget(_PrefillCard old) {
    super.didUpdateWidget(old);
    _look();
  }

  Future<void> _look() async {
    final payload = widget.session.payload;
    final rowId = (payload[PaymentAugmentation.sourceIdProperty] as String?)?.trim();
    final title = (payload['activity_title'] as String?)?.trim();
    final community = (payload['community'] as String?)?.trim();
    // Asked first and independently of the community: a photographed sheet is
    // anchored to the activity, and the answer changes what this card is *for*.
    final payment = await widget.sheets.forActivity(
      parkPath: kParkPaymentSheet,
      activityRowId: rowId,
      activityTitle: title,
    );
    final attendancePaper = await widget.sheets.any(
      parkPath: kParkAttendanceSheet,
      activityRowId: rowId,
      activityTitle: title,
    );
    if (mounted) {
      setState(() {
        _paymentPages = payment.length;
        _attendanceOnPaper = attendancePaper;
      });
    }
    if (community == null || community.isEmpty) {
      if (mounted) setState(() => _looked = true);
      return;
    }
    if ((rowId == null || rowId.isEmpty) && (title == null || title.isEmpty)) {
      if (mounted) setState(() => _looked = true);
      return;
    }
    final found = await widget.attendance.forActivity(
      communityId: community,
      activitySource:
          (payload[PaymentAugmentation.sourceKindProperty] ?? 'unplanned').toString(),
      activityRowId: rowId,
      activityTitle: title,
    );
    if (!mounted) return;
    setState(() {
      _source = found;
      _looked = true;
    });
  }

  void _prefill(AttendanceSource source, AppLocalizations l10n) {
    final session = widget.session;
    final field = session.doc.fields
        .where((f) => f.property == PaymentAugmentation.payeesProperty)
        .firstOrNull;
    if (field == null) return;

    // One write, one list: the repeatable's own value. Building it here and writing
    // once avoids the stale-closure trap a per-row write would walk into.
    final rows = <Map<String, dynamic>>[
      for (final attendee in source.attendees)
        if ((attendee['full_name'] ?? '').toString().trim().isNotEmpty)
          {
            'full_name': (attendee['full_name'] ?? '').toString().trim(),
            'designation': (attendee['designation'] ?? '').toString().trim(),
            'phone': (attendee['phone'] ?? '').toString().trim(),
            'signature_present': attendee['signature_present'] == true,
          },
    ];
    if (rows.isEmpty) return;
    session.write(session.payload, field, rows);
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(l10n.paymentPrefillDone)));
  }

  /// The card's own shell, reused by the photographed note so the two read as
  /// one thing in one place rather than two panels arguing above a list.
  Widget _note(BuildContext context,
      {required String title,
      required String body,
      VoidCallback? onClose}) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s),
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.m),
        decoration: BoxDecoration(
          color: AppColors.surfaceDim,
          borderRadius: BorderRadius.circular(AppSpacing.s),
          border: Border.all(color: AppColors.outlineFaint),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.check_circle_rounded,
                    size: 20, color: AppColors.noticeSettled),
                const SizedBox(width: AppSpacing.s),
                Expanded(
                  child: Text(title,
                      style: theme.textTheme.labelLarge
                          ?.copyWith(color: AppColors.inkMuted)),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(body, style: theme.textTheme.bodyMedium),
            if (onClose != null) ...[
              const SizedBox(height: AppSpacing.s),
              FilledButton.tonalIcon(
                onPressed: onClose,
                icon: const Icon(Icons.check_rounded),
                label: Text(l10n.paymentSheetCloseForm),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final existing = widget.session.payload[PaymentAugmentation.payeesProperty];
    final hasRows = existing is List && existing.isNotEmpty;
    // The photographed sheet answers this section, so say so **here** — directly
    // above the list, where the "Add at least 1" error is. A worker who took the
    // paper route reads that error as the app disagreeing with the promise it
    // made them one screen earlier ("You do not need to enter the payees here"),
    // and until this there was nothing on this screen to settle it. Shown even
    // when rows exist, because somebody who typed a few and then photographed
    // the sheet needs the same answer.
    if (_paymentPages > 0) {
      return _note(
        context,
        title: l10n.paymentSheetPhotographed(_paymentPages),
        body: l10n.paymentSheetPhotographedBody,
        // The exit, here as well as on the activity section. Anyone reading this
        // is standing under a red "Add at least 1" with nothing to do about it —
        // the requirement is real for the typed route and unreachable for theirs,
        // so the only useful control on this screen is the way out.
        onClose: () => closePaymentForm(context, widget.session),
      );
    }
    // Nothing to offer once the worker has payees: the prefill exists to save the
    // first typing, not to overwrite work.
    if (hasRows) return const SizedBox.shrink();

    final source = _source;
    final community =
        (widget.session.payload['community'] as String?)?.trim() ?? '';

    final String body;
    if (community.isEmpty) {
      body = l10n.paymentPrefillPickActivity;
    } else if (!_looked) {
      body = l10n.paymentPrefillBody;
    } else if (source == null || source.attendees.isEmpty) {
      // "Capture the attendance first" is advice for something already done when
      // the attendance is a photograph on this very phone: its names are
      // extracted server-side, so there is nothing here to copy and nothing the
      // worker can do about it by capturing anything again.
      body = _attendanceOnPaper
          ? l10n.paymentPrefillAttendanceOnPaper
          : l10n.paymentPrefillNoAttendance;
    } else {
      body = l10n.paymentPrefillBody;
    }

    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s),
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.m),
        decoration: BoxDecoration(
          color: AppColors.surfaceDim,
          borderRadius: BorderRadius.circular(AppSpacing.s),
          border: Border.all(color: AppColors.outlineFaint),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.how_to_reg_rounded,
                    size: 20, color: AppColors.inkMuted),
                const SizedBox(width: AppSpacing.s),
                Expanded(
                  child: Text(
                    l10n.paymentPrefillTitle,
                    style: theme.textTheme.labelLarge
                        ?.copyWith(color: AppColors.inkMuted),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(body, style: theme.textTheme.bodyMedium),
            if (source != null && source.attendees.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.s),
              FilledButton.tonalIcon(
                onPressed: () => _prefill(source, l10n),
                icon: const Icon(Icons.playlist_add_rounded),
                label: Text(l10n.paymentPrefillAction(source.attendees.length)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
