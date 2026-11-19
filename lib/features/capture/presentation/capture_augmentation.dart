import 'package:flutter/widgets.dart';

import '../../../l10n/gen/app_localizations.dart';
import '../domain/form_schema_doc.dart';
import 'form_session.dart';

/// A tool-specific touch on an otherwise schema-driven form.
///
/// The renderer stays tool-agnostic — a new tool is a published document, not
/// a code change (P-ADR-004) — but a few tools in the workbook ask for
/// something no document can express: MOB-05 shows a quadrant *derived* from
/// two answers and re-words its reason prompt to match, MOB-07 fills
/// completed-by from the session. This is the third and last seam beside
/// [SubmissionMaterializer] (runs inside the submit transaction) and
/// [PreSubmitCheck] (runs just before it); it runs at **render** time and may
/// touch nothing but the session in front of it.
///
/// Concrete augmentations `extend` this rather than implement an interface,
/// so a tool that needs one hook does not have to write two empty ones.
abstract class CaptureAugmentation {
  const CaptureAugmentation();

  bool handles(String toolCode);

  /// Answers this tool supplies the moment a draft opens (MOB-07's
  /// `completed_by`). Must only ever fill a **blank** answer: a resumed draft
  /// keeps what the worker typed, including a deliberate correction of the
  /// prefilled value.
  Future<void> prefill(FormSession session) async {}

  /// A modified copy of a field whose rendering depends on other answers —
  /// MOB-05's reason prompt, which asks "Why they are key" or "Observations"
  /// according to the quadrant. Return null to keep the document's own spec.
  ///
  /// Returning a whole [FieldSpec] rather than a label keeps this to one hook
  /// and leaves every control below it untouched: the adapted spec is simply
  /// the one the field renders from.
  FieldSpec? adapt(
    FieldSpec field,
    FormSession session,
    AppLocalizations l10n, {
    required bool hausa,
  }) =>
      null;

  /// The worker has finished a section and is moving on — MOB-10 seeds one
  /// need per priority of the assessment just picked (M-MOB10-010's
  /// "pre-populated from the selected assessment's priorities").
  ///
  /// Deliberately **synchronous**, and deliberately not a hook on every write.
  /// Reacting per keystroke would put an await in the autosave path, which is
  /// how sync stalled for a whole process in Phase 5; and a tool that wants to
  /// answer questions on the worker's behalf should do it at a moment the
  /// worker chose, not mid-sentence. Anything a reaction needs from the
  /// database is loaded once in [prefill] and read from memory here.
  ///
  /// Fires only when the section passed validation, so it never acts on a
  /// half-answered premise.
  ///
  /// ## `wizard` mode only — `sectioned` mode never calls this
  ///
  /// A wizard has the one thing this hook needs and a section hub does not: a
  /// **gate**. `WizardShell.validate` runs at the single moment the worker
  /// commits to leaving a step, so "finished and moving on" is an event there.
  /// In `sectioned` mode the worker opens sections full-screen in any order and
  /// leaves by BACK — there is no commit, nothing stops them reopening the same
  /// section five times, and the only signal on return is
  /// [FormSession.touch]. Firing on that would call the hook on every visit
  /// including the ones that changed nothing, which for a seeding tool like
  /// MOB-10 means seeding repeatedly.
  ///
  /// So this is a **documented limit, not an oversight**. It is safe today
  /// because it is load-bearing for exactly one tool — MOB-10, which is
  /// `wizard` — and no `sectioned` tool (MOB-04/05/11/12, MON-02, MON-04) uses
  /// it. `test/widgets/section_hub_test.dart` pins the limit, so the day someone
  /// needs it the test says so rather than the tool silently doing nothing.
  ///
  /// **If you need it in `sectioned` mode, do not simply call it from the hub's
  /// return path.** Give the hub a real completion edge — fire once when a
  /// section first becomes valid, and not again unless it goes invalid — or the
  /// hook stops meaning "finished" and starts meaning "was looked at". That
  /// change would alter MOB-10's behaviour, so it wants deciding rather than
  /// patching.
  void onSectionComplete(SectionSpec section, FormSession session) {}

  /// Values this tool can offer for a field, which the worker accepts by
  /// tapping — MOB-11's core problem taken from the community's top prioritized
  /// need, MOB-12's root causes taken from its problem tree (FR-M-014).
  ///
  /// Offered, never written: an answer that appears on its own is an answer
  /// nobody said, and both of these are a person's judgement about their own
  /// community. [prefill] fills a blank the tool is *sure* about (the worker's
  /// own name); this is for everything the tool is only guessing at.
  ///
  /// Each suggestion carries the whole value the answer becomes, so a tool that
  /// means "add this to what is already there" can say so (MOB-12 appends a
  /// cause to a row that may already list one) without the renderer knowing
  /// anything about it. Return nothing to offer nothing — the usual case, and
  /// the case for a field the worker has already answered.
  List<FieldSuggestion> suggest(
    FieldSpec field,
    FormSession session,
    Map<String, dynamic> scope,
    AppLocalizations l10n,
  ) =>
      const [];

  /// A rule this tool enforces that neither the JSON Schema nor the widget can
  /// state — MOB-02's "age ≥ 18" (M-MOB02-040), whose bound moves with today's
  /// date, so no published `max` could hold it and no `pattern` describes it.
  ///
  /// Returns already-localized text, for the reason [ComputedRule.blocker]
  /// does: only the rule knows which of its conditions failed. Deliberately the
  /// mirror of the server's `register_validator(tool_code, fn)`, whose own
  /// comment reads "cross-field checks the schema can't express (server mirrors
  /// the device)" — one seam, keyed the same way, on both sides of the contract.
  String? blocks(
    FieldSpec field,
    Map<String, dynamic> scope,
    AppLocalizations l10n,
  ) =>
      null;

  /// Something a worker should know about this item, which does **not** stop them
  /// submitting it — REP-06's "revisit due" (M-REP-003).
  ///
  /// The twin of [blocks], and separate from it on purpose. `blocks` states a rule
  /// the **server also enforces**, so refusing on it keeps the two sides in step.
  /// This states a rule the server does not: the same/next-day revisit window is
  /// programme guidance, and the server's `revisit_summary` counts identified
  /// against resolved without looking at a date. Refusing a record on it would
  /// mean the device turning away work the server would have taken — the exact
  /// divergence Phase 10 exists to prevent, only pointing the other way.
  ///
  /// So an advice is never counted by `toolIssuesIn` and never reaches the gate.
  /// If a rule ever needs to block, it belongs in the shared cross-check engine
  /// and in `crosschecks.py` on the same day, not here.
  /// [record] is the whole capture's payload, which [scope] is usually a part of.
  /// Passed because advice is often about context a single row cannot see —
  /// REP-06 measures its revisit window from the record's `implementation_date`,
  /// which lives at the top level while the rows that owe a revisit do not.
  /// Given to this hook and not to [blocks] on purpose: a *blocking* rule must be
  /// one the server also enforces, and the server's blocking rules are all
  /// sibling comparisons, so widening that seam would buy nothing and cost every
  /// other tool a parameter.
  String? advises(
    FieldSpec field,
    Map<String, dynamic> scope,
    Map<String, dynamic> record,
    AppLocalizations l10n,
  ) =>
      null;

  /// Sections a tool adds to a `sectioned` form's hub, after the document's own
  /// (Phase 27 — REP-05's "Activity pictures").
  ///
  /// For what a published document cannot hold: a picture is evidence rather than a
  /// form answer, so it never rides in the payload (contract §7.18) and no document
  /// section could collect it. The hub shows these as **optional** tiles — they are
  /// not counted in its progress and never block Submit — and opens [AugmentedSection.page]
  /// full-screen, exactly as it opens a document section.
  ///
  /// `wizard` and `flat` forms do not call this: only a hub has a list of sections
  /// to add one to.
  List<AugmentedSection> extraSections(FormSession session) => const [];

  /// A widget rendered directly below a field (MOB-05's quadrant card).
  /// Read-only by contract: it explains answers, it does not collect them.
  Widget? below(
    BuildContext context,
    FieldSpec field,
    FormSession session,
    Map<String, dynamic> scope,
  ) =>
      null;
}

/// A hub tile a tool adds (see [CaptureAugmentation.extraSections]).
class AugmentedSection {
  const AugmentedSection({
    required this.key,
    required this.label,
    required this.icon,
    required this.page,
    this.subtitle,
  });

  /// Stable id, for tests and for the tile's key.
  final String key;

  /// Already localized by the caller of [label] — the hub passes its own l10n.
  final String Function(AppLocalizations l10n) label;

  final IconData icon;

  /// One line under the label ("3 pictures"); null for none. Async because what it
  /// counts usually lives in the database, not in the session.
  final Future<String?> Function(AppLocalizations l10n)? subtitle;

  /// The full-screen page the tile opens.
  final WidgetBuilder page;
}

/// One value a tool offers for a field, and the words the worker reads on the
/// chip that would accept it.
class FieldSuggestion {
  const FieldSuggestion({
    required this.source,
    required this.label,
    required this.value,
  });

  /// Where the offer came from, already localized — "From this community's
  /// problem tree", never a bare "Suggestions". A worker deciding whether to
  /// accept an answer needs to know who is proposing it, and the renderer
  /// cannot know: it groups the strip by this line.
  final String source;

  /// What the chip says. Already localized where it is a phrase; usually it is
  /// the offered text itself, which is the worker's own words from an earlier
  /// capture and therefore in whatever language they wrote it.
  final String label;

  /// The answer the field takes if the chip is tapped — the *whole* value, not
  /// a fragment (see [CaptureAugmentation.suggest]).
  final Object value;
}

/// The augmentations this build knows about, injected so the renderer never
/// names a tool.
class CaptureAugmentations {
  const CaptureAugmentations(this.all);

  final List<CaptureAugmentation> all;

  List<CaptureAugmentation> forTool(String toolCode) =>
      [for (final a in all) if (a.handles(toolCode)) a];
}

/// Where a `below` widget goes when it belongs to a **section** rather than to a
/// field: the foot of the section that holds [anchorProperty].
///
/// The paper-sheet cards on MON-04 and REP-03 were hung off `activity_title`,
/// because that is the one header field the park endpoint requires and it could
/// not be photographed before the thing had a name. That reasoning is about
/// *when* the card may be used, not *where* it should sit, and the two came
/// apart on a handset: the card landed in the middle of the Activity section,
/// between the title and the dates, interrupting the header a worker is still
/// filling in. Asked for 2026-09-23 — put it last.
///
/// **The last field that is always visible**, not simply the last. A field
/// carrying `visible_when` may not be rendered at all, and a card anchored to
/// one would vanish with it — which, for the only route out of a photographed
/// sheet's form, would be worse than sitting in the wrong place. Both documents
/// end their activity section unconditionally today; this is so a later one that
/// does not cannot silently take the card with it.
///
/// False when nothing in the document names [anchorProperty], so a card cannot
/// attach itself to a section that has nothing to do with it.
bool isSectionFootFor(
  FormSchemaDoc doc,
  FieldSpec field,
  String anchorProperty,
) {
  for (final section in doc.sections) {
    if (!section.fields.any((f) => f.property == anchorProperty)) continue;
    final always = [
      for (final f in section.fields)
        if (f.visibleWhen == null) f,
    ];
    if (always.isEmpty) return false;
    return identical(always.last, field) || always.last.id == field.id;
  }
  return false;
}
