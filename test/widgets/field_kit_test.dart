import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/data/geo_repository.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/l10n/hausa_fallback_delegates.dart';
import 'package:smart_commr/core/widgets/fields/app_date_field.dart';
import 'package:smart_commr/core/widgets/fields/app_text_input.dart';
import 'package:smart_commr/core/widgets/fields/geo_picker_field.dart';
import 'package:smart_commr/l10n/gen/app_localizations.dart';

Widget _host(Widget child, {Locale locale = const Locale('en')}) {
  return MaterialApp(
    locale: locale,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
      HausaMaterialLocalizationsDelegate(),
      HausaCupertinoLocalizationsDelegate(),
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );
}

void main() {
  group('AppTextInput', () {
    testWidgets('phone variant blocks letters, caps at 11 digits, validates',
        (tester) async {
      await tester
          .pumpWidget(_host(Form(child: AppTextInput.phone(label: 'Phone'))));

      await tester.enterText(find.byType(TextFormField), 'abc0803123456789');
      await tester.pumpAndSettle();
      // Letters filtered, length limited to 11.
      expect(find.text('08031234567'), findsOneWidget);
      expect(find.textContaining('11 digits'), findsNothing);

      await tester.enterText(find.byType(TextFormField), '0603123');
      await tester.pumpAndSettle();
      expect(
          find.text('Phone number needs 11 digits, starting with 0'),
          findsOneWidget);
    });

    testWidgets('shows the Hausa validation message under the Hausa locale',
        (tester) async {
      await tester.pumpWidget(_host(
        Form(child: AppTextInput.phone(label: 'Waya')),
        locale: const Locale('ha'),
      ));
      await tester.enterText(find.byType(TextFormField), '123');
      await tester.pumpAndSettle();
      expect(find.text('Lambar waya tana buƙatar lamba 11, ta fara da 0'),
          findsOneWidget);
    });

    testWidgets('number variant strips non-digits', (tester) async {
      await tester
          .pumpWidget(_host(Form(child: AppTextInput.number(label: 'Count'))));
      await tester.enterText(find.byType(TextFormField), '1a2b3');
      await tester.pump();
      expect(find.text('123'), findsOneWidget);
    });

    testWidgets('the field carries its label into the semantics tree',
        (tester) async {
      // `find.text('Settlement name')` passes whether or not the label is
      // attached to the field — the Text is in the tree either way. What this
      // pins is the *association*: one semantics node that is both named and
      // editable, so an assistive technology reading the field has something
      // to announce. Before 2026-07-27 the label was a sibling node with no
      // link to the box, and only a semantics-level assertion could tell.
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
          _host(const Form(child: AppTextInput(label: 'Settlement name'))));

      final node = tester.getSemantics(find.byType(TextFormField));
      expect(node.label, 'Settlement name',
          reason: 'the editable node must carry a name, or Android marks it '
              'NAF and TalkBack says only "edit box"');
      expect(node.flagsCollection.isTextField, isTrue);
      handle.dispose();
    });
  });

  group('AppDateField', () {
    testWidgets('opens the picker and reports the chosen date',
        (tester) async {
      DateTime? picked;
      await tester.pumpWidget(_host(StatefulBuilder(
        builder: (context, setState) => AppDateField(
          label: 'Visit date',
          value: picked,
          onChanged: (d) => setState(() => picked = d),
        ),
      )));

      expect(find.text('Pick a date'), findsOneWidget);
      await tester.tap(find.text('Pick a date'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      expect(picked, isNotNull);
      expect(find.text('Pick a date'), findsNothing);
    });
  });

  group('GeoPickerField', () {
    late AppDatabase db;
    late GeoRepository repo;

    setUp(() async {
      db = AppDatabase.forTesting();
      repo = GeoRepository(db);
      await db.into(db.refStates).insert(
          RefStatesCompanion.insert(code: 'KN', name: 'Kano'));
      await db.into(db.refLgas).insert(RefLgasCompanion.insert(
          code: 'KN-01', stateCode: 'KN', name: 'Dala'));
      await db.into(db.refWards).insert(RefWardsCompanion.insert(
          code: 'KN-01-03', lgaCode: 'KN-01', name: 'Kofar Mazugal'));
      await db.into(db.refSettlements).insert(RefSettlementsCompanion.insert(
          code: 'KN-01-03-S1',
          wardCode: 'KN-01-03',
          name: 'Yalwa',
          isLocalAddition: const Value(false)));
    });

    tearDown(() => db.close());

    testWidgets('cascades levels and resets children on parent change',
        (tester) async {
      var selection = const GeoSelection();
      await tester.pumpWidget(_host(StatefulBuilder(
        builder: (context, setState) => GeoPickerField(
          repository: repo,
          value: selection,
          onChanged: (s) => setState(() => selection = s),
        ),
      )));

      // LGA is disabled until a state is chosen.
      expect(find.text('Tap to choose'), findsNWidgets(4));

      await tester.tap(find.text('State'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kano'));
      await tester.pumpAndSettle();
      expect(selection.state?.code, 'KN');

      await tester.tap(find.text('LGA'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dala'));
      await tester.pumpAndSettle();
      expect(selection.lga?.code, 'KN-01');

      await tester.tap(find.text('Ward'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kofar Mazugal'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Settlement'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Yalwa'));
      await tester.pumpAndSettle();
      expect(selection.settlement?.code, 'KN-01-03-S1');

      // Re-choosing the state resets every child level.
      await tester.tap(find.text('State'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kano').last);
      await tester.pumpAndSettle();
      expect(selection.lga, isNull);
      expect(selection.ward, isNull);
      expect(selection.settlement, isNull);
    });

    testWidgets('search filters the option sheet', (tester) async {
      await db.into(db.refStates).insert(
          RefStatesCompanion.insert(code: 'KD', name: 'Kaduna'));

      await tester.pumpWidget(_host(GeoPickerField(
        repository: repo,
        value: const GeoSelection(),
        onChanged: (_) {},
      )));

      await tester.tap(find.text('State'));
      await tester.pumpAndSettle();
      expect(find.text('Kano'), findsOneWidget);
      expect(find.text('Kaduna'), findsOneWidget);

      await tester.enterText(find.byType(TextField).last, 'kad');
      await tester.pumpAndSettle();
      expect(find.text('Kano'), findsNothing);
      expect(find.text('Kaduna'), findsOneWidget);
    });
  });
}
