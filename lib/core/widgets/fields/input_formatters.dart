import 'package:flutter/services.dart';

/// Groups a whole number's digits with commas as it is typed — `1250000` reads
/// `1,250,000` (Phase 27). For amounts and head counts, where a worker counting
/// zeros on a five-inch screen is how ₦1,500,000 becomes ₦150,000.
///
/// Digits only, like the number field it decorates; anything else is dropped. The
/// caret is kept after the same **digit** it followed, not the same character
/// index — inserting a comma ahead of the caret would otherwise jump it backwards.
/// Read the value back with [ThousandsSeparatorInputFormatter.digitsOf].
class ThousandsSeparatorInputFormatter extends TextInputFormatter {
  const ThousandsSeparatorInputFormatter();

  /// The digits of a grouped string — what an `int.tryParse` should read.
  static String digitsOf(String text) => text.replaceAll(RegExp(r'[^0-9]'), '');

  /// `1250000` → `1,250,000`. Leading zeros are kept as typed, ungrouped noise
  /// aside: a count field does not need them, but deleting a digit the worker
  /// typed is not this formatter's call.
  static String group(String digits) {
    if (digits.length <= 3) return digits;
    final buffer = StringBuffer();
    final head = digits.length % 3;
    if (head > 0) buffer.write(digits.substring(0, head));
    for (var i = head; i < digits.length; i += 3) {
      if (buffer.isNotEmpty) buffer.write(',');
      buffer.write(digits.substring(i, i + 3));
    }
    return buffer.toString();
  }

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final digits = digitsOf(newValue.text);
    final grouped = group(digits);
    // How many digits sit before the caret in what was typed — the caret belongs
    // after the same digit in the grouped text.
    final caret = newValue.selection.baseOffset < 0 ? newValue.text.length : newValue.selection.baseOffset.clamp(0, newValue.text.length);
    final digitsBefore = digitsOf(newValue.text.substring(0, caret)).length;
    var offset = 0;
    var seen = 0;
    while (offset < grouped.length && seen < digitsBefore) {
      if (grouped[offset] != ',') seen++;
      offset++;
    }
    return TextEditingValue(text: grouped, selection: TextSelection.collapsed(offset: offset));
  }
}

/// Capitalizes the first letter of every word as a name is typed — `amina yusuf`
/// becomes `Amina Yusuf` (Phase 27).
///
/// The keyboard's own `TextCapitalization.words` is only a *hint*: a worker who
/// switches it off, pastes, or uses a keyboard that ignores it still produces a
/// lower-case name, and the record keeps it. This makes the rule hold whatever the
/// keyboard does. Only the first letter of each word is touched — `McDonald` and
/// `dan Fodio`-style particles a person typed in the middle of a word stay as typed,
/// and nothing is ever lower-cased.
class CapitalizeWordsInputFormatter extends TextInputFormatter {
  const CapitalizeWordsInputFormatter();

  static String capitalize(String text) {
    final buffer = StringBuffer();
    var atWordStart = true;
    for (final rune in text.runes) {
      final char = String.fromCharCode(rune);
      final isLetter = char.toUpperCase() != char.toLowerCase();
      if (atWordStart && isLetter) {
        buffer.write(char.toUpperCase());
        atWordStart = false;
      } else {
        buffer.write(char);
        // A space, hyphen or apostrophe starts a new word: "Ibrahim-Bello",
        // "Ya'u" stays "Ya'u" — an apostrophe *inside* a Hausa name is not a
        // word break, so only whitespace and hyphens count.
        if (char == ' ' || char == '-' || char == '\n' || char == '\t') atWordStart = true;
      }
    }
    return buffer.toString();
  }

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final text = capitalize(newValue.text);
    if (text == newValue.text) return newValue;
    // Same length — only case changed — so the selection carries over as is.
    return newValue.copyWith(text: text);
  }
}

/// Field ids that hold a person's (or a place's) name, by the forms' own naming
/// convention: `name`, `first_name`, `surname`, `full_name`, `head_name`,
/// `org_name`, `vaccinator_names`, … — anything that is `name` or ends `_name(s)`.
///
/// `bank_name` and `account_name` are names too, and capitalized like the rest:
/// a bank is a proper noun, and an account is held in a person's name.
bool isNameField(String id) => id == 'name' || id == 'names' || id == 'surname' || RegExp(r'_names?$').hasMatch(id);
