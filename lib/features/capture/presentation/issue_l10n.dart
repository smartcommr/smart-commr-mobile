import '../../../l10n/gen/app_localizations.dart';
import '../domain/form_schema_doc.dart';
import '../domain/form_validation.dart';

/// Plain-language, localized text for a validation issue (FRD §6.3: never a
/// code, never a raw rule). The domain layer returns kinds; this maps them —
/// the same discipline as `ValidationError.text`.
extension FieldIssueL10n on FieldIssue {
  String text(AppLocalizations l10n) => switch (kind) {
    IssueKind.missing => l10n.validationRequired,
    IssueKind.belowMin => l10n.validationMin(_bound),
    IssueKind.aboveMax => l10n.validationMax(_bound),
    IssueKind.tooLong => l10n.validationMaxLength(bound?.toInt() ?? 0),
    IssueKind.tooFewItems => l10n.validationAtLeast(bound?.toInt() ?? 1),
    // Which format failed is the widget's business, not the kind's — one kind
    // covers both and the field says which line to show.
    IssueKind.badFormat => field.widget == FieldWidget.email
        ? l10n.validationEmail
        : l10n.validationPhone,
    // A rule's own text, already in the worker's language. The fallback keeps
    // the contract that an issue always says something: a rule that blocks
    // Submit without explaining itself would be worse than a generic line.
    IssueKind.ruleUnsatisfied => message ?? l10n.validationRequired,
  };

  /// Western Arabic numerals throughout (contract §8); a whole number reads
  /// as "0", not "0.0".
  String get _bound {
    final value = bound;
    if (value == null) return '';
    return value == value.roundToDouble()
        ? value.toInt().toString()
        : value.toString();
  }
}
