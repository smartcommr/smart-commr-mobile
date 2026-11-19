import 'package:flutter/widgets.dart';

import '../../../l10n/gen/app_localizations.dart';
import '../../capture/domain/form_schema_doc.dart';
import '../../capture/presentation/capture_augmentation.dart';
import '../../capture/presentation/form_session.dart';
import '../domain/quadrant.dart';
import 'quadrant_card.dart';

/// MOB-05's two tool-specific behaviours (M-MOB05-020): the quadrant card
/// that appears the moment both levels are answered, and the reason prompt
/// that re-words itself to match.
///
/// Both are pure functions of two answers already in the payload — nothing
/// here writes, so a worker flipping Influence back and forth cannot leave a
/// stale derived value behind.
class StakeholderAugmentation extends CaptureAugmentation {
  const StakeholderAugmentation();

  static const toolCode = 'mob05_stakeholder';

  /// The field the reason prompt lives on, and the one the card sits under —
  /// the second of the two levels, so the card appears exactly where the
  /// worker's eyes already are when it becomes true.
  static const reasonProperty = 'reason';

  @override
  bool handles(String code) => code == toolCode;

  Quadrant? _quadrantOf(FormSession session) => Quadrant.maybeDerive(
        session.payload[InfluenceInterest.influenceProperty],
        session.payload[InfluenceInterest.interestProperty],
      );

  @override
  FieldSpec? adapt(
    FieldSpec field,
    FormSession session,
    AppLocalizations l10n, {
    required bool hausa,
  }) {
    if (field.property != reasonProperty) return null;
    final quadrant = _quadrantOf(session);
    // No quadrant yet: the document's own "Reason" is the honest label —
    // guessing one of the four would tell the worker something untrue about
    // a stakeholder they have not classified.
    if (quadrant == null) return null;

    return field.withLabelText(switch (quadrant) {
      Quadrant.q1KeyPlayers => l10n.reasonWhyKey,
      Quadrant.q2KeepSatisfied => l10n.reasonWhyInfluential,
      Quadrant.q3KeepInformed => l10n.reasonWhyInterested,
      Quadrant.q4Monitor => l10n.reasonObservations,
    });
  }

  @override
  Widget? below(
    BuildContext context,
    FieldSpec field,
    FormSession session,
    Map<String, dynamic> scope,
  ) {
    if (field.property != InfluenceInterest.interestProperty) return null;
    final quadrant = _quadrantOf(session);
    if (quadrant == null) return null;

    final l10n = AppLocalizations.of(context);
    final hausa = Localizations.localeOf(context).languageCode == 'ha';
    // Axis wording comes from refdata, not from a second copy of "High" —
    // the segmented controls above the card read from the same items.
    String level(String property) => session.catalog.labelFor(
          session.payload[property] as String? ?? '',
          hausa: hausa,
        );

    return QuadrantCard(
      quadrant: quadrant,
      axes: l10n.quadrantAxes(
        level(InfluenceInterest.influenceProperty),
        level(InfluenceInterest.interestProperty),
      ),
    );
  }
}
