/// Pure-Dart field validation (field contracts; mirrored server-side).
///
/// Validators return a [ValidationError] kind, never user-facing text — the
/// widget layer maps kinds to plain-language localized messages (M-SYS-040).
/// Format validators pass on empty input; compose with [Validators.required]
/// when an answer is mandatory.
library;

enum ValidationError {
  required,
  phone,
  integer,
  negative,
  email,
}

typedef FieldValidator = ValidationError? Function(String? value);

abstract final class Validators {
  /// Nigerian mobile numbers: 11 digits, `0` + network prefix
  /// (070x/080x/081x/090x/091x). Spaces and dashes are tolerated.
  static final _ngPhone = RegExp(r'^0[789][01][0-9]{8}$');

  static final _email = RegExp(
      r"^[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$");

  static ValidationError? required(String? value) =>
      (value == null || value.trim().isEmpty) ? ValidationError.required : null;

  static ValidationError? ngPhone(String? value) {
    if (value == null || value.trim().isEmpty) return null;
    final digits = value.replaceAll(RegExp(r'[\s-]'), '');
    return _ngPhone.hasMatch(digits) ? null : ValidationError.phone;
  }

  static ValidationError? nonNegativeInt(String? value) {
    if (value == null || value.trim().isEmpty) return null;
    final n = int.tryParse(value.trim());
    if (n == null) return ValidationError.integer;
    return n < 0 ? ValidationError.negative : null;
  }

  static ValidationError? email(String? value) {
    if (value == null || value.trim().isEmpty) return null;
    return _email.hasMatch(value.trim()) ? null : ValidationError.email;
  }

  /// First failing validator wins.
  static FieldValidator compose(List<FieldValidator> validators) =>
      (value) {
        for (final v in validators) {
          final error = v(value);
          if (error != null) return error;
        }
        return null;
      };
}
