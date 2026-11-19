import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/widgets/fields/input_formatters.dart';

/// Phase 27: amounts read with commas as typed, names start with capitals.
void main() {
  TextEditingValue typed(String text, [int? caret]) =>
      TextEditingValue(text: text, selection: TextSelection.collapsed(offset: caret ?? text.length));

  group('ThousandsSeparatorInputFormatter', () {
    const formatter = ThousandsSeparatorInputFormatter();
    TextEditingValue apply(String before, TextEditingValue after) => formatter.formatEditUpdate(typed(before), after);

    test('groups as the worker types', () {
      expect(ThousandsSeparatorInputFormatter.group('1'), '1');
      expect(ThousandsSeparatorInputFormatter.group('1250'), '1,250');
      expect(ThousandsSeparatorInputFormatter.group('1500000'), '1,500,000');
      expect(apply('1,250', typed('1,2500')).text, '12,500');
    });

    test('the caret stays after the digit it followed', () {
      // Typing a 9 after the first digit of 1,250 → 19,250 with the caret after the 9.
      final out = apply('1,250', typed('19,250', 2));
      expect(out.text, '19,250');
      expect(out.selection.baseOffset, 2);
      // Deleting across the comma removes the digit, not the comma.
      final back = apply('12,500', typed('12500', 2));
      expect(back.text, '12,500');
    });

    test('pasted text keeps only its digits, and reads back as the integer', () {
      final out = apply('', typed('₦ 1 500 000.'));
      expect(out.text, '1,500,000');
      expect(int.parse(ThousandsSeparatorInputFormatter.digitsOf(out.text)), 1500000);
    });

    test('emptied box is empty', () {
      expect(apply('1', typed('')).text, '');
    });
  });

  group('CapitalizeWordsInputFormatter', () {
    const formatter = CapitalizeWordsInputFormatter();

    test('every word starts with a capital, nothing else is changed', () {
      expect(CapitalizeWordsInputFormatter.capitalize('amina yusuf'), 'Amina Yusuf');
      expect(CapitalizeWordsInputFormatter.capitalize('ibrahim-bello'), 'Ibrahim-Bello');
      expect(CapitalizeWordsInputFormatter.capitalize("ya'u mcDonald"), "Ya'u McDonald");
      expect(CapitalizeWordsInputFormatter.capitalize('ALREADY UPPER'), 'ALREADY UPPER');
    });

    test('keeps the selection when only case changes', () {
      final out = formatter.formatEditUpdate(typed('amina'), typed('amina y', 7));
      expect(out.text, 'Amina Y');
      expect(out.selection.baseOffset, 7);
    });
  });

  test('name fields are found by the forms’ naming convention', () {
    for (final id in ['name', 'first_name', 'surname', 'full_name', 'head_name', 'org_name', 'vaccinator_names', 'bank_name']) {
      expect(isNameField(id), isTrue, reason: id);
    }
    for (final id in ['names_count', 'activity_title', 'phone', 'settlement', 'nickname_note']) {
      expect(isNameField(id), isFalse, reason: id);
    }
  });
}
