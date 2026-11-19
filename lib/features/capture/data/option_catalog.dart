import '../../../core/db/app_database.dart';
import '../domain/form_schema_doc.dart';

/// One rendered choice: a code the payload stores plus the label the worker
/// reads. Submissions store codes, never labels (M-SYS-011).
class OptionChoice {
  const OptionChoice({
    required this.code,
    required this.label,
    this.allowsOtherText = false,
  });

  final String code;
  final String label;

  /// The refdata item invites a free-text companion ("Others, specify") —
  /// the companion field itself is wired per tool (MOB-05, Phase 6).
  final bool allowsOtherText;
}

/// Resolves choice options per rendering contract §5.
///
/// Labels are **never duplicated into documents**: a document carries option
/// *codes* (in the JSON-Schema `enum`) and a binding to an `option_list`;
/// bilingual labels come from the synced `option_items` table
/// (M-SYS-040). Resolution order per item: device locale → `en` → raw code.
///
/// Codes come from the option list where the document pins none — eleven
/// published choice fields across five tools have no schema `enum` and rely
/// on refdata alone (MON-02's 13 focus areas, MOB-09's sector lists).
class OptionCatalog {
  OptionCatalog(this._db);

  final AppDatabase _db;

  Map<String, OptionItem> _byCode = const {};
  Map<String, List<OptionItem>> _byList = const {};

  Future<void> warmUp() async {
    final rows = await _db.select(_db.optionItems).get();
    final byList = <String, List<OptionItem>>{};
    for (final row in rows) {
      if (!row.active) continue;
      byList.putIfAbsent(row.listCode, () => []).add(row);
    }
    for (final list in byList.values) {
      list.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
    }
    _byList = byList;
    // Later lists win ties; code collisions across lists share labels in
    // practice (yes/no, high/low).
    _byCode = {for (final r in rows) r.optionCode: r};
  }

  /// Bilingual label for a bare code. A code missing from refdata (schema
  /// ahead of reference data) humanizes — never blank, never an error.
  String labelFor(String code, {required bool hausa}) {
    final row = _byCode[code];
    if (row == null) return humanize(code);
    final ha = row.labelHa;
    return hausa && (ha != null && ha.isNotEmpty) ? ha : row.labelEn;
  }

  /// Ordered active items of an option list, empty when unsynced.
  List<OptionChoice> itemsOf(String? listCode, {required bool hausa}) => [
    for (final row in _byList[listCode] ?? const <OptionItem>[])
      OptionChoice(
        code: row.optionCode,
        label: hausa && (row.labelHa?.isNotEmpty ?? false)
            ? row.labelHa!
            : row.labelEn,
        allowsOtherText: row.allowsOtherText,
      ),
  ];

  /// A choice for a code the active list does not carry.
  ///
  /// A retired item keeps its row in [_byCode] — `warmUp` filters `active` into
  /// [_byList] only — so its real labels and its "Others, specify" flag are
  /// still here to be read. A code refdata has never heard of humanizes.
  OptionChoice _choiceOutsideList(String code, {required bool hausa}) =>
      OptionChoice(
        code: code,
        label: labelFor(code, hausa: hausa),
        allowsOtherText: _byCode[code]?.allowsOtherText ?? false,
      );

  /// The choices for a list named directly, rather than via a document field.
  ///
  /// For a surface with no `FieldSpec` to hand: MON-01's Implementation Plan rows are
  /// a JSONB grid whose document is `mode: "system"` and carries no sections, so
  /// [choicesFor] has nothing to read and the status control used to hold a
  /// `const ['planned','ongoing','completed']` in the tracker feature — an admin's
  /// addition reached the plan grids and the MOB-08 form and never this sheet
  /// (W-SYS-013).
  ///
  /// Same rules as [choicesFor], deliberately sharing [_choiceOutsideList] rather than
  /// restating them: active items in the admin's order, plus any [answered] code the
  /// list no longer emits so a row keeps reading as what it holds and cannot be
  /// silently cleared.
  List<OptionChoice> choicesOfList(
    String listCode, {
    required bool hausa,
    Iterable<String> answered = const [],
  }) {
    final choices = itemsOf(listCode, hausa: hausa);
    final rendered = {for (final c in choices) c.code};
    for (final code in answered) {
      if (code.isEmpty || !rendered.add(code)) continue;
      choices.add(_choiceOutsideList(code, hausa: hausa));
    }
    return choices;
  }

  /// The choices to render for a field.
  ///
  /// The option list supplies order, labels and — via [itemsOf] — the **active**
  /// set. Two kinds of code are appended to it:
  ///
  /// * codes the document pins in a JSON-Schema `enum` that the list does not
  ///   emit. No option-list-*bound* property pins an enum any more (rendering
  ///   contract §5.1): refdata is the validation truth, and this is now the path
  ///   a choice field with no binding at all renders by.
  /// * whatever this field is already answered with, in [answered].
  ///
  /// The second is not a nicety. Retiring an option is defined to keep an
  /// existing answer readable while making it unofferable, and "active items
  /// only" delivers just the second half: an option retired after a record was
  /// captured leaves that record's answer with no tile to sit in, so the field
  /// renders as unanswered while the payload still holds the code. The worker
  /// then either sends a value they believe they cleared, or overwrites one they
  /// were never shown. Appending only a code that is *already the answer* is
  /// exactly the line between readable and offerable: nobody who has not already
  /// got it can pick it.
  ///
  /// [answered] takes bare codes. A `select_multi` value may carry companion
  /// text (`others:Radio jingles`), which the caller strips — see
  /// `OtherText.codeOf`.
  List<OptionChoice> choicesFor(
    FieldSpec field, {
    required bool hausa,
    Iterable<String> answered = const [],
  }) {
    final source = field.options;
    if (source?.kind == OptionSourceKind.inline) {
      return [
        for (final item in source!.items)
          OptionChoice(
            code: item.code,
            label: item.label.resolve(hausa: hausa).isEmpty
                ? humanize(item.code)
                : item.label.resolve(hausa: hausa),
          ),
      ];
    }

    final pinned = field.enumCodes.where((c) => c.isNotEmpty).toSet();
    final listed = itemsOf(source?.code, hausa: hausa);
    final choices = [
      for (final choice in listed)
        if (pinned.isEmpty || pinned.contains(choice.code)) choice,
    ];
    final rendered = {for (final c in choices) c.code};
    for (final code in [...field.enumCodes, ...answered]) {
      if (code.isEmpty || !rendered.add(code)) continue;
      choices.add(_choiceOutsideList(code, hausa: hausa));
    }
    return choices;
  }

  static String humanize(String code) {
    final words = code.replaceAll('_', ' ').trim();
    return words.isEmpty ? code : words[0].toUpperCase() + words.substring(1);
  }
}
