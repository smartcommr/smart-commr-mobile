import 'package:flutter/material.dart';

import '../../../l10n/gen/app_localizations.dart';
import '../../capture/domain/form_schema_doc.dart';
import '../../capture/presentation/pictogram_registry.dart';

/// How the five needs sectors read on screen (MOB-09 §H).
///
/// The **label comes from the document**, not from a table here. MOB-09's
/// `identified_needs` group already names all five sectors, with ids that are
/// exactly the scoring engine's sector keys and bilingual labels the backend
/// publishes — so a Hausa label added to the document reaches Section H's bars
/// over `/sync/schemas` with no app release, which is the whole point of
/// M-SYS-040's remaining gap. The ARB strings are the fallback for a document
/// that omits the group.
class SectorPresentation {
  const SectorPresentation(this._labels);

  /// Reads the sector labels out of a parsed document, once per capture.
  factory SectorPresentation.of(FormSchemaDoc doc, {required bool hausa}) {
    final labels = <String, String>{};
    for (final field in doc.fields) {
      if (field.widget != FieldWidget.group) continue;
      if (field.property != 'identified_needs') continue;
      for (final child in field.children) {
        final label = child.labelFor(hausa: hausa);
        if (label.isNotEmpty) labels[child.property] = label;
      }
    }
    return SectorPresentation(labels);
  }

  final Map<String, String> _labels;

  String label(String sector, AppLocalizations l10n) =>
      _labels[sector] ??
      switch (sector) {
        'health' => l10n.sectorHealth,
        'wash' => l10n.sectorWash,
        'education' => l10n.sectorEducation,
        'livelihood' => l10n.sectorLivelihood,
        'protection' => l10n.sectorProtection,
        // A sector a future weight-set adds still reads as something.
        _ => sector,
      };

  /// The same pictogram the matching A–G section wears, so the bar and the
  /// section a worker just filled in are visibly the same subject
  /// (M-SYS-041 — pictogram and text, never colour alone).
  static IconData icon(String sector) => pictogramGlyph(switch (sector) {
        'health' => 'health',
        'wash' => 'water',
        'education' => 'school',
        'livelihood' => 'market',
        'protection' => 'shield',
        _ => null,
      });
}
