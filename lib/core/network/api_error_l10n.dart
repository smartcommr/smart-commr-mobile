import '../../l10n/gen/app_localizations.dart';
import 'api_exception.dart';

/// Plain-language, localized error text (design system §1: task language,
/// never codes). Raw server details stay behind [ApiException.serverMessage].
extension ApiErrorL10n on ApiException {
  String text(AppLocalizations l10n) => switch (kind) {
        ApiErrorKind.offline => l10n.errorOffline,
        ApiErrorKind.timeout => l10n.errorTimeout,
        ApiErrorKind.invalidCredentials => l10n.errorInvalidCredentials,
        ApiErrorKind.accountLocked => l10n.errorAccountLocked,
        ApiErrorKind.sessionExpired => l10n.errorSessionExpired,
        ApiErrorKind.forbidden => l10n.errorForbidden,
        // Names the person who can fix it, because the worker cannot. Every
        // other message here describes something they can act on; this one
        // would otherwise read as a fault of theirs.
        ApiErrorKind.noProjectAssigned => l10n.errorNoProjectAssigned,
        ApiErrorKind.validation => l10n.errorValidation,
        ApiErrorKind.certificate => l10n.errorCertificate,
        ApiErrorKind.server || ApiErrorKind.unknown => l10n.errorServer,
      };
}
