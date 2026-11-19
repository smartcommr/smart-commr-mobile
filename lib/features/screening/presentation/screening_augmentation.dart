import '../../../l10n/gen/app_localizations.dart';
import '../../capture/domain/form_schema_doc.dart';
import '../../capture/presentation/capture_augmentation.dart';

/// MOB-02's one rule that nothing else can carry: the person being screened is
/// an adult (M-MOB02-040, SRD-W §MOB-02 "date_of_birth — required; age ≥ 18").
///
/// Not expressible upstream, and it is worth being precise about why, because
/// every other rule in this app *is* pushed into the document where it belongs:
///
/// * The JSON Schema has no relative bound. `{"maximum": "2008-07-31"}` would be
///   right for one day and wrong for ever after, and a published document is
///   read by handsets that pull it months apart.
/// * The rendering contract's `date` widget does take `min`/`max` (widget
///   matrix §4), so a *fixed* bound could be published — which is exactly the
///   trap: it would look maintained and quietly drift.
/// * The phone rule beside it needed no seam at all, because `phone` is a
///   widget and the format follows from it (`FormValidator._formatError`).
///
/// So it lives here, keyed on the tool, mirroring the server's own
/// `register_validator(tool_code, fn)` seam for "cross-field checks the schema
/// can't express". The server has no screening validator registered today, so
/// the handset is the stricter of the two: it refuses to queue a record the
/// backend would accept. That is the safe direction — nothing is rejected in
/// the field for a rule the server does not share.
class ScreeningAugmentation extends CaptureAugmentation {
  const ScreeningAugmentation({this.today});

  /// Overridable so the rule can be tested against a fixed day rather than
  /// against whenever the suite happens to run.
  final DateTime? today;

  static const toolCode = 'mob02_screening';
  static const dateOfBirthProperty = 'date_of_birth';
  static const minimumAge = 18;

  @override
  bool handles(String code) => code == toolCode;

  @override
  String? blocks(
    FieldSpec field,
    Map<String, dynamic> scope,
    AppLocalizations l10n,
  ) {
    if (field.property != dateOfBirthProperty) return null;

    final raw = scope[field.property];
    // Blank is the schema's business, not this rule's. `date_of_birth` is not
    // in the document's `required` list, and a rule that quietly made it
    // required would be enforcing a contract nobody published.
    if (raw is! String || raw.trim().isEmpty) return null;

    final born = DateTime.tryParse(raw);
    if (born == null) return null;

    return _ageOn(born, today ?? DateTime.now()) < minimumAge
        ? l10n.validationMinimumAge(minimumAge)
        : null;
  }

  /// Whole years lived, counting a birthday as reached on the day itself.
  static int _ageOn(DateTime born, DateTime day) {
    var age = day.year - born.year;
    final hadBirthday = day.month > born.month ||
        (day.month == born.month && day.day >= born.day);
    if (!hadBirthday) age -= 1;
    return age;
  }
}
