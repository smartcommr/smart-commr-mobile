import 'package:flutter/widgets.dart';

import '../../../core/services/scoring_service.dart' show publishedSectorCode;
import '../../capture/domain/form_schema_doc.dart';
import '../../capture/presentation/capture_augmentation.dart';
import '../../capture/presentation/form_session.dart';
import '../data/assessment_source.dart';
import '../domain/prioritization_ranking.dart';
import 'ranked_needs_view.dart';

/// MOB-10's two tool-specific behaviours (M-MOB10-010/020): the needs seeded
/// from the assessment the worker picked, and the ranked result that the
/// shared rule computes from their three answers per need.
///
/// Stateful, unusually for an augmentation, because it caches the device's
/// assessments: [prefill] loads them once when the draft opens so that seeding
/// is a synchronous read at the moment the worker taps Next, and the ranking
/// can be rendered from `build` without a future. One augmentation instance
/// serves one capture — it is constructed per session by DI's factory, not
/// shared as a singleton, precisely so this cache cannot outlive the draft it
/// belongs to.
class PrioritizationAugmentation extends CaptureAugmentation {
  PrioritizationAugmentation(this._assessments);

  final AssessmentSourceRepository _assessments;

  static const toolCode = 'mob10_prioritization';

  /// The document's own property names.
  static const assessmentProperty = 'assessment';
  static const itemsProperty = 'items';
  static const needProperty = 'need';
  static const sectorProperty = 'sector';

  Map<String, AssessmentSource> _sources = const {};

  @override
  bool handles(String code) => code == toolCode;

  @override
  Future<void> prefill(FormSession session) async {
    if (session.toolCode != toolCode) return;
    _sources = await _assessments.forProject(session.projectId);
  }

  /// The assessment this capture is linked to, or null while none is picked.
  AssessmentSource? sourceOf(FormSession session) {
    final id = session.payload[assessmentProperty];
    return id is String ? _sources[id] : null;
  }

  @override
  void onSectionComplete(SectionSpec section, FormSession session) {
    final field = section.fields
        .where((f) => f.property == assessmentProperty)
        .firstOrNull;
    if (field == null) return;

    final source = sourceOf(session);
    if (source == null) return;

    final items = session.payload[itemsProperty];
    // Seed once, and never over the top of work. A worker who came back to
    // change the source assessment keeps the needs they have already scored —
    // silently replacing them would throw away answers, and the needs list is
    // editable by hand anyway.
    if (items is List && items.isNotEmpty) return;

    final seeded = source.needs;
    if (seeded.isEmpty) return;

    session.payload[itemsProperty] = [
      for (final (sector, need) in seeded)
        // The published option code, not the canonical sector: `livelihood`
        // is not in `priority_sectors` and the server rejects the capture.
        <String, dynamic>{needProperty: need, sectorProperty: publishedSectorCode(sector)},
    ];
    session.persist();
  }

  @override
  Widget? below(
    BuildContext context,
    FieldSpec field,
    FormSession session,
    Map<String, dynamic> scope,
  ) {
    // Hangs off the repeatable itself, so it appears on the step that reviews
    // the needs as a set and not on the per-need steps, which render the item's
    // children directly.
    if (field.property != itemsProperty || !field.isRepeatable) return null;

    final items = session.itemsOf(scope, field);
    if (items.isEmpty) return null;

    return RankedNeedsView(
      ranked: rankNeeds(
        items,
        sectorDeficits: sourceOf(session)?.normalized ?? const {},
      ),
      catalog: session.catalog,
    );
  }
}
