import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/features/capture/domain/form_schema_doc.dart';
import 'package:smart_commr/features/capture/domain/form_validation.dart';
import 'package:smart_commr/features/screening/presentation/screening_augmentation.dart';
import 'package:smart_commr/l10n/gen/app_localizations.dart';

/// MOB-02's two offline rules (M-MOB02-040: "offline validation mirrors server
/// rules — phone NG-11-digit, age ≥ 18"), against the **published document**.
///
/// The two rules land in deliberately different places, and that is the point
/// of testing them side by side:
///
/// * The phone rule follows from the `phone` **widget**, so it lives in
///   `FormValidator` and every document that publishes the widget inherits it —
///   MOB-04's and MOB-05's contacts included, which were only ever warned about
///   before this.
/// * The age rule cannot follow from anything published (no relative bound
///   exists in JSON Schema), so it lives on the tool, in `ScreeningAugmentation`.
Future<FormSchemaDoc> _screeningDoc({int version = 1}) async {
  final raw = await File(
    'test/golden/rendering/documents/mob02_screening.v$version.json',
  ).readAsString();
  return FormSchemaDoc.parse(jsonDecode(raw) as Map<String, dynamic>);
}

FieldSpec _field(FormSchemaDoc doc, String id) =>
    doc.fields.firstWhere((f) => f.id == id);

Future<AppLocalizations> _l10n() =>
    AppLocalizations.delegate.load(const Locale('en'));

void main() {
  group('the phone rule the control always showed and the gate never did', () {
    test('a half-typed number blocks Submit', () async {
      final doc = await _screeningDoc();
      final validator = FormValidator(doc);
      final payload = <String, dynamic>{
        'name': 'Amina Bello',
        'phone': '0803456',
        'qualifications': ['ssce'],
        'languages': ['hausa'],
        'experience_band': '1-5',
      };

      final issues = validator.issues(payload);
      expect(issues.map((i) => i.kind), contains(IssueKind.badFormat));
      expect(issues.firstWhere((i) => i.kind == IssueKind.badFormat).field.id,
          'phone');

      // Before this rule the record was queued and the server took it: `phone`
      // is a plain CharField on MobilizerScreening, so the wrong number
      // arrived and stayed.
      payload['phone'] = '08034567890';
      expect(validator.issues(payload), isEmpty);
    });

    test('spaces and dashes are tolerated, as the control tolerates them',
        () async {
      final validator = FormValidator(await _screeningDoc());
      expect(
        validator.issues({
          'name': 'Amina Bello',
          'phone': '0803-456 7890',
          'qualifications': ['ssce'],
          'languages': ['hausa'],
          'experience_band': '1-5',
        }),
        isEmpty,
      );
    });

    test('an address without an @ blocks, and a blank one does not', () async {
      final validator = FormValidator(await _screeningDoc());
      Map<String, dynamic> payload(String email) => {
            'name': 'Amina Bello',
            'phone': '08034567890',
            'email': email,
            'qualifications': ['ssce'],
            'languages': ['hausa'],
            'experience_band': '1-5',
          };

      expect(
        validator.issues(payload('amina.bello')).map((i) => i.kind),
        contains(IssueKind.badFormat),
      );
      // `email` is not required by the document, and a format rule must never
      // make a field required on its own (contract §7).
      expect(validator.issues(payload('')), isEmpty);
      expect(validator.issues(payload('amina@eha.org')), isEmpty);
    });
  });

  // v2 publishes the rule the label always promised, as a JSON-Schema
  // `pattern`. The gate now reads it from the document instead of inferring it
  // from the widget, so the device enforces exactly what the server enforces —
  // and v1 keeps behaving as it always did, because a record captured under it
  // is still validated against it (contract §10, P-QA-5).
  group('mob02_screening v2 carries the rule in the document', () {
    Map<String, dynamic> payload(String phone) => {
          'name': 'Amina Bello',
          'phone': phone,
          'qualifications': ['ssce'],
          'languages': ['hausa'],
          'experience_band': '1-5',
        };

    test('the document publishes the pattern the server enforces', () async {
      final doc = await _screeningDoc(version: 2);
      expect(_field(doc, 'phone').constraints.pattern, r'^0[789][01]\d{8}$');
    });

    test('a half-typed number blocks Submit', () async {
      final validator = FormValidator(await _screeningDoc(version: 2));
      final issues = validator.issues(payload('0803456'));
      expect(issues.map((i) => i.kind), contains(IssueKind.badFormat));
      expect(issues.firstWhere((i) => i.kind == IssueKind.badFormat).field.id,
          'phone');
    });

    test('a valid number clears', () async {
      final validator = FormValidator(await _screeningDoc(version: 2));
      expect(validator.issues(payload('08034567890')), isEmpty);
    });

    test('separators no longer pass, because the server does not take them',
        () async {
      // The one deliberate behaviour change between the versions. The widget
      // rule strips spaces and dashes before matching; the published pattern
      // matches raw, exactly as Python's `re.match` does server-side. A device
      // that accepted "0803-456 7890" would be promising something the sync
      // would then refuse. Unreachable through the wizard either way — the
      // phone control filters input to digits — but the gate should not
      // disagree with the server on a value it can be handed.
      final v2 = FormValidator(await _screeningDoc(version: 2));
      expect(v2.issues(payload('0803-456 7890')).map((i) => i.kind),
          contains(IssueKind.badFormat));

      final v1 = FormValidator(await _screeningDoc());
      expect(v1.issues(payload('0803-456 7890')), isEmpty);
    });
  });

  // v3 asks for the discipline (Engineering, MBBS, Pharmacy, …): one optional
  // code from the admin-editable `disciplines` list, picked from a dropdown in
  // the qualification step. Optional, so a record without it still clears.
  group('mob02_screening v3 asks for the discipline', () {
    Map<String, dynamic> payload() => {
          'name': 'Amina Bello',
          'phone': '08034567890',
          'qualifications': ['hnd_bsc'],
          'languages': ['hausa'],
          'experience_band': '1-5',
        };

    test('a dropdown bound to the disciplines list, in the qualification step',
        () async {
      final doc = await _screeningDoc(version: 3);
      final discipline = _field(doc, 'discipline');
      expect(discipline.widget, FieldWidget.selectOne);
      expect(discipline.appearance, Appearance.dropdown);
      expect(discipline.options?.kind, OptionSourceKind.optionList);
      expect(discipline.options?.code, 'disciplines');
      expect(discipline.required, isFalse);
      final section = doc.sections.firstWhere((s) => s.id == 'qualification');
      expect(section.fields.map((f) => f.id), ['qualifications', 'discipline']);
    });

    test('optional: a screening without one still clears, and one with it too',
        () async {
      final validator = FormValidator(await _screeningDoc(version: 3));
      expect(validator.issues(payload()), isEmpty);
      expect(
          validator.issues({...payload(), 'discipline': 'pharmacy'}), isEmpty);
    });

    test('the bundled option seed carries the list', () async {
      final seed = jsonDecode(
        await File('assets/seed/commr_option_lists_seed.json').readAsString(),
      ) as Map<String, dynamic>;
      final list = (seed['lists'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((l) => l['code'] == 'disciplines');
      final codes = [for (final i in list['items'] as List) i['code']];
      expect(
          codes,
          containsAll([
            'engineering',
            'mathematics',
            'biology',
            'physics',
            'mbbs',
            'pharmacy'
          ]));
    });
  });

  group('age ≥ 18', () {
    late FormSchemaDoc doc;
    late AppLocalizations l10n;

    setUp(() async {
      doc = await _screeningDoc();
      l10n = await _l10n();
    });

    String? blocker(String dateOfBirth, DateTime today) =>
        ScreeningAugmentation(today: today).blocks(
          _field(doc, 'date_of_birth'),
          {'date_of_birth': dateOfBirth},
          l10n,
        );

    test('a seventeen-year-old is refused, in plain language', () {
      final message = blocker('2009-08-01', DateTime.utc(2026, 7, 31));
      expect(message, isNotNull);
      expect(message, contains('18'));
      // No code, no rule name — the worker reads a sentence (M-SYS-020).
      expect(message, isNot(contains('date_of_birth')));
    });

    test('the birthday itself counts', () {
      // The day before: still seventeen. The day itself: eighteen.
      expect(blocker('2008-08-01', DateTime.utc(2026, 7, 31)), isNotNull);
      expect(blocker('2008-07-31', DateTime.utc(2026, 7, 31)), isNull);
      expect(blocker('2008-07-30', DateTime.utc(2026, 7, 31)), isNull);
    });

    test('a blank date is the schema\'s business, not the rule\'s', () {
      // `date_of_birth` is not in the document's `required` list. A rule that
      // refused a blank would be enforcing a contract nobody published.
      expect(blocker('', DateTime.utc(2026, 7, 31)), isNull);
      expect(
        ScreeningAugmentation(today: DateTime.utc(2026, 7, 31))
            .blocks(_field(doc, 'date_of_birth'), const {}, l10n),
        isNull,
      );
    });

    test('an unparseable date is left to say nothing rather than refuse', () {
      expect(blocker('not a date', DateTime.utc(2026, 7, 31)), isNull);
    });

    test('the rule speaks only for its own tool and its own field', () {
      const rule = ScreeningAugmentation();
      expect(rule.handles('mob02_screening'), isTrue);
      expect(rule.handles('mob04_community'), isFalse);
      expect(
        ScreeningAugmentation(today: DateTime.utc(2026, 7, 31)).blocks(
          _field(doc, 'name'),
          {'name': 'Amina', 'date_of_birth': '2020-01-01'},
          l10n,
        ),
        isNull,
      );
    });
  });
}
