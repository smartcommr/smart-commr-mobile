import '../../../l10n/gen/app_localizations.dart';
import '../../capture/domain/form_schema_doc.dart';
import '../../capture/presentation/capture_augmentation.dart';
import '../../capture/presentation/form_session.dart';

/// MOB-04's estimated population reads with thousands separators as it is typed
/// (`12,500`), as it does on the web form and in the exported profile.
///
/// Only that field: MOB-04's other integers are counts of a handful, and the
/// rendering contract has no grouping flag to publish, so the tool says it here —
/// the same seam REP-05 uses for its amounts. Rendering only: the stored answer is
/// still the plain integer.
class CommunityProfileAugmentation extends CaptureAugmentation {
  const CommunityProfileAugmentation();

  static const toolCode = 'mob04_community';
  static const populationProperty = 'estimated_population';

  @override
  bool handles(String code) => code == toolCode;

  @override
  FieldSpec? adapt(
    FieldSpec field,
    FormSession session,
    AppLocalizations l10n, {
    required bool hausa,
  }) =>
      groupPopulation(field);

  /// The rule itself, apart from the session it never reads.
  static FieldSpec? groupPopulation(FieldSpec field) =>
      field.property == populationProperty && field.widget == FieldWidget.integer ? field.asGroupedByTool() : null;
}
