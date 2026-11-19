import '../../l10n/gen/app_localizations.dart';
import 'validators.dart';

/// Maps validation kinds to plain-language, localized messages —
/// task language, never codes (design system §1).
extension ValidationErrorL10n on ValidationError {
  String text(AppLocalizations l10n) => switch (this) {
        ValidationError.required => l10n.validationRequired,
        ValidationError.phone => l10n.validationPhone,
        ValidationError.integer => l10n.validationInteger,
        ValidationError.negative => l10n.validationNegative,
        ValidationError.email => l10n.validationEmail,
      };
}
