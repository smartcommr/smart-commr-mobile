import 'package:flutter/widgets.dart';

import '../../../l10n/gen/app_localizations.dart';
import '../domain/form_schema_doc.dart';
import 'capture_augmentation.dart';
import 'form_session.dart';

/// A `computed` field's shared rule (rendering contract §4).
///
/// A computed field is read-only and filled **on device** by a rule both
/// platforms implement — MOB-09's `needs_scoring_v1`, which turns sections
/// A–G into per-sector deficits and a suggested ranking. The document names
/// the rule (`"rule": "needs_scoring_v1"`) and says nothing about how it
/// looks or what it produces, so the renderer needs somewhere to look the id
/// up. This is that registry.
///
/// It is a **rule** seam, not a tool seam, which is what distinguishes it
/// from [CaptureAugmentation]: an augmentation is registered against a tool
/// code and may touch anything on the form, while a rule is registered
/// against a contract-level id and owns exactly the fields that name it. Two
/// tools that name the same rule get the same behaviour for free.
///
/// An id this build does not know stays an honest read-only tile rather than
/// a crash or a guess — the same discipline as a field whose widget lands in
/// a later phase (`FieldSpec.isAnswerable`).
abstract class ComputedRule {
  const ComputedRule();

  bool handles(String ruleId);

  /// The field's read-only presentation. Returning null falls back to the
  /// honest tile, so a rule that handles one of a document's computed fields
  /// need not render them all.
  Widget? build(
    BuildContext context,
    FieldSpec field,
    FormSession session,
    Map<String, dynamic> scope,
  );

  /// Whether the requirement is met by the stored payload alone.
  ///
  /// Exists so that a place with no localizations and no live session — the
  /// resume tile's "Continue (4 of 9)" count in `DraftProgressService` — can
  /// ask the same rule object the form asks, instead of carrying a second
  /// opinion about whether a section is finished. Two numbers on screen that
  /// disagree about the same fact have cost this project more than one
  /// indirection ever will.
  bool isSatisfied(
    FieldSpec field,
    FormSchemaDoc doc,
    Map<String, dynamic> payload,
  ) =>
      true;

  /// Why this field still blocks Submit, or null when it does not.
  ///
  /// Computed fields are not answerable, so the ordinary required-field check
  /// skips them (`FormValidator`) — but a rule can carry a requirement no
  /// JSON Schema expresses: MOB-09 must not be submitted with a ranking the
  /// worker never confirmed, or with an override and no justification.
  /// Localized here rather than by the caller because only the rule knows
  /// which of its several conditions failed.
  ///
  /// Per **field**, not per rule: one rule usually owns several computed
  /// fields, and a message repeated against each of them would count the same
  /// problem twice in "n still needed".
  String? blocker(
    FieldSpec field,
    FormSession session,
    AppLocalizations l10n,
  ) =>
      null;
}

/// The rules this build knows about, injected so the renderer never names one.
class ComputedRules {
  const ComputedRules(this.all);

  final List<ComputedRule> all;

  ComputedRule? forId(String? ruleId) {
    if (ruleId == null || ruleId.isEmpty) return null;
    for (final rule in all) {
      if (rule.handles(ruleId)) return rule;
    }
    return null;
  }
}
