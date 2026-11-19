import '../data/option_catalog.dart';

/// The "Others, specify" convention for `select_multi` (M-MOB05-030).
///
/// ## Why the text rides inside the array
///
/// Eleven option lists in refdata carry `allows_other_text`, and the SRD asks
/// for a free-text companion on each. The rendering contract has no companion
/// widget and no companion property: MOB-05's published document is
/// `additionalProperties: false` and declares exactly fifteen properties,
/// none of them a place for this text. Inventing one — `engagement_other`,
/// say — would be rejected by the server's own schema validation at ingest,
/// which is the loudest possible way to lose a worker's answer.
///
/// So the text travels as part of the choice it qualifies: the array item
/// `others` becomes `others:Radio jingles`. The array stays one entry per
/// chosen strategy (no phantom sixth strategy), the server stores it verbatim
/// (`StakeholderService._apply` assigns the list as given), and a reader that
/// does not know the convention still sees a string beginning `others`.
///
/// **Raised with the backend** (see BUILD_PLAN Phase 6 notes): v1.1 of the
/// contract should give these lists a real companion property, at which point
/// this becomes a two-line migration. Until then the encoding is the only
/// contract-legal home for the answer.
abstract final class OtherText {
  /// The separator between a code and its free text. A colon cannot appear
  /// in an option code (codes are `[a-z0-9_]`), so splitting is unambiguous.
  static const separator = ':';

  /// The choice that opens a companion, or null when this list has none.
  ///
  /// Two conditions, both required: refdata says the list expects free text
  /// (`allows_other_text`), and the item is the list's own escape hatch. All
  /// eleven such lists spell it `other` or `others`.
  static String? markerIn(List<OptionChoice> choices) {
    for (final choice in choices) {
      if (!choice.allowsOtherText) continue;
      if (choice.code == 'other' || choice.code == 'others') return choice.code;
    }
    return null;
  }

  /// Whether [code] is chosen, with or without a companion text.
  static bool isSelected(List<String> selected, String code) =>
      selected.any((v) => v == code || v.startsWith('$code$separator'));

  /// Adds or removes [code], carrying its companion text away with it — a
  /// worker who un-ticks Others should not leave the text behind to be
  /// submitted invisibly.
  static List<String> toggle(List<String> selected, String code) {
    final without = [
      for (final v in selected)
        if (v != code && !v.startsWith('$code$separator')) v,
    ];
    return without.length == selected.length ? [...selected, code] : without;
  }

  /// The free text stored against [marker], or '' when only the bare code is.
  static String textOf(List<String> selected, String marker) {
    for (final value in selected) {
      if (value.startsWith('$marker$separator')) {
        return value.substring(marker.length + separator.length);
      }
    }
    return '';
  }

  /// [selected] with [marker]'s companion text set (or cleared, when empty),
  /// keeping the entry in the position the worker chose it.
  static List<String> withText(
    List<String> selected,
    String marker,
    String text,
  ) {
    final trimmed = text.trim();
    final replacement =
        trimmed.isEmpty ? marker : '$marker$separator$trimmed';
    return [
      for (final value in selected)
        if (value == marker || value.startsWith('$marker$separator'))
          replacement
        else
          value,
    ];
  }

  /// A stored value as a worker reads it: the free text when there is one,
  /// otherwise null so the caller falls back to the option's own label.
  static String? displayTextOf(String value) {
    final at = value.indexOf(separator);
    if (at < 0) return null;
    final text = value.substring(at + 1).trim();
    return text.isEmpty ? null : text;
  }

  /// The bare option code of a stored value, companion text stripped.
  static String codeOf(String value) {
    final at = value.indexOf(separator);
    return at < 0 ? value : value.substring(0, at);
  }

  /// One stored value as a worker reads it — "Meetings", or
  /// "Others: Radio jingles". Every surface that lists chosen options (the
  /// review step, the stakeholder list) goes through here, so none of them
  /// can show a raw `others:…` string.
  static String labelFor(
    String value,
    OptionCatalog catalog, {
    required bool hausa,
  }) {
    final label = catalog.labelFor(codeOf(value), hausa: hausa);
    final text = displayTextOf(value);
    return text == null ? label : '$label: $text';
  }
}
