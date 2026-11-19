import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/services/device_identity_service.dart';
import 'package:smart_commr/features/capture/data/draft_repository.dart';
import 'package:smart_commr/features/capture/domain/form_schema_doc.dart';
import 'package:smart_commr/features/capture/domain/form_validation.dart';

/// A published document in miniature: every structural feature of rendering
/// contract v1 that the corpus uses — a geo quartet, a `property`-bound
/// group, a repeatable with a required child, skip logic, bounds, a hidden
/// property and the appearance hints.
const _document = '''
{
 "type": "object",
 "title": "Community Mapping Tool",
 "required": ["state", "lga", "ward", "settlement_name", "accessibility"],
 "properties": {
  "state": {"type": "string"},
  "lga": {"type": "string"},
  "ward": {"type": "string"},
  "settlement": {"type": "string"},
  "settlement_name": {"type": "string", "minLength": 1},
  "population": {"type": "integer", "minimum": 0, "maximum": 100000},
  "accessibility": {"enum": ["hard_to_reach", "easy_access", "riverine"],
                    "type": "string"},
  "note": {"type": "string", "maxLength": 10},
  "hf_available": {"type": "string", "enum": ["yes", "no"]},
  "hf_functional": {"type": "string"},
  "functional": {"type": "boolean"},
  "sections": {"type": "object", "properties": {
     "health": {"type": "string"}, "wash": {"type": "string"}}},
  "influencers": {"type": "array", "minItems": 1, "items": {
     "type": "object",
     "required": ["name"],
     "properties": {
       "name": {"type": "string", "minLength": 1},
       "contact": {"type": "string"},
       "influence": {"enum": ["high", "low"], "type": "string"}}}},
  "internal_notes": {"type": "object"}
 },
 "render": {
  "contract": "rendering-v1",
  "tool": "MOB-04",
  "mode": "sectioned",
  "title": {"en": "Community Mapping", "ha": ""},
  "hidden": ["internal_notes"],
  "sections": [
   {"id": "profile", "label": {"en": "Community profile", "ha": "Bayanin kauye"},
    "pictogram": "village",
    "fields": [
     {"id": "state", "widget": "reference", "label": {"en": "State", "ha": ""},
      "options": {"source": "reference", "entity": "state"}},
     {"id": "lga", "widget": "reference", "label": {"en": "LGA", "ha": ""},
      "options": {"source": "reference", "entity": "lga", "parent_field": "state"}},
     {"id": "ward", "widget": "reference", "label": {"en": "Ward", "ha": ""},
      "options": {"source": "reference", "entity": "ward", "parent_field": "lga"}},
     {"id": "settlement", "widget": "reference",
      "label": {"en": "Existing settlement", "ha": ""},
      "options": {"source": "reference", "entity": "settlement", "parent_field": "ward"}},
     {"id": "settlement_name", "widget": "text",
      "label": {"en": "Settlement name", "ha": ""}},
     {"id": "population", "widget": "integer", "keyboard": "numeric",
      "constraints": {"min": 0}, "label": {"en": "Population", "ha": ""}},
     {"id": "accessibility", "widget": "select_one", "appearance": "tiles",
      "label": {"en": "Accessibility", "ha": ""},
      "options": {"source": "option_list", "code": "accessibility_status"}},
     {"id": "note", "widget": "text", "label": {"en": "Note", "ha": ""}},
     {"id": "functional", "widget": "yes_no", "label": {"en": "Functional?", "ha": ""}}
    ]},
   {"id": "health", "label": {"en": "Health", "ha": ""}, "pictogram": "health",
    "fields": [
     {"id": "hf_available", "widget": "select_one", "appearance": "segmented",
      "label": {"en": "Facility available?", "ha": ""},
      "options": {"source": "option_list", "code": "yes_no"}},
     {"id": "hf_functional", "widget": "select_one", "appearance": "dropdown",
      "label": {"en": "Is it functional?", "ha": ""},
      "visible_when": {"field": "hf_available", "op": "eq", "value": "yes"},
      "options": {"source": "option_list", "code": "facility_functionality"}},
     {"id": "sections_health", "widget": "group", "property": "sections",
      "label": {"en": "Key issues", "ha": ""},
      "fields": [
        {"id": "health", "widget": "longtext", "label": {"en": "Health", "ha": ""}}
      ]}
    ]},
   {"id": "influencers", "label": {"en": "Influencers", "ha": ""},
    "fields": [
     {"id": "influencers", "widget": "repeatable_group",
      "appearance": "card_list", "item_label_field": "name",
      "label": {"en": "Influencers", "ha": ""},
      "fields": [
        {"id": "name", "widget": "text", "label": {"en": "Name", "ha": ""}},
        {"id": "contact", "widget": "phone", "label": {"en": "Contact", "ha": ""}},
        {"id": "influence", "widget": "select_one", "appearance": "segmented",
         "label": {"en": "Influence", "ha": ""},
         "options": {"source": "option_list", "code": "influence_level"}}
      ]}
    ]}
  ]
 }
}
''';

void main() {
  final doc = FormSchemaDoc.parse(jsonDecode(_document) as Map<String, dynamic>);
  final sections = {for (final s in doc.sections) s.id: s};
  FieldSpec field(String sectionId, String id) =>
      sections[sectionId]!.fields.singleWhere((f) => f.id == id);

  group('FormSchemaDoc.parse — rendering contract v1', () {
    test('mode, bilingual title and sections come from the render block', () {
      expect(doc.mode, RenderMode.sectioned);
      expect(doc.tool, 'MOB-04');
      expect(doc.titleFor(hausa: false), 'Community Mapping');
      expect(doc.sections.map((s) => s.id), ['profile', 'health', 'influencers']);
      expect(sections['profile']!.pictogram, 'village');
    });

    test('Hausa falls back per label, never to a blank', () {
      expect(sections['profile']!.labelFor(hausa: true), 'Bayanin kauye');
      // No Hausa for this one yet (contract §8: `ha` ships empty pending eHA).
      expect(sections['health']!.labelFor(hausa: true), 'Health');
      expect(field('profile', 'settlement_name').labelFor(hausa: true),
          'Settlement name');
    });

    test('a hidden property is not rendered', () {
      expect(doc.hidden, contains('internal_notes'));
      expect(
        doc.fields.map((f) => f.property),
        isNot(contains('internal_notes')),
      );
    });

    test('the geo quartet folds into one cascading picker', () {
      final cascade = sections['profile']!.fields.first;
      expect(cascade.widget, FieldWidget.geoCascade);
      expect(cascade.children.map((c) => c.property),
          ['state', 'lga', 'ward', 'settlement']);
      // The four members stay payload properties (coverage counts them).
      expect(doc.coveredProperties, containsAll(['state', 'lga', 'ward']));
      // …and are gone as separate controls.
      expect(sections['profile']!.fields.map((f) => f.id),
          isNot(contains('state')));
      // Only the levels the schema requires gate the picker.
      expect(cascade.children.where((c) => c.required).map((c) => c.property),
          ['state', 'lga', 'ward']);
    });

    test('widgets and appearances survive the round trip', () {
      expect(field('profile', 'population').widget, FieldWidget.integer);
      expect(field('profile', 'population').keyboard, FieldKeyboard.numeric);
      expect(field('profile', 'accessibility').appearance, Appearance.tiles);
      expect(field('health', 'hf_available').appearance, Appearance.segmented);
      expect(field('health', 'hf_functional').appearance, Appearance.dropdown);
      expect(field('profile', 'functional').widget, FieldWidget.yesNo);
      expect(field('profile', 'functional').jsonType, 'boolean');
    });

    test('bounds merge from the JSON Schema, which the server enforces', () {
      final population = field('profile', 'population');
      expect(population.constraints.min, 0);
      expect(population.constraints.max, 100000);
      expect(field('profile', 'note').constraints.maxLength, 10);
    });

    test('enum codes are the validation truth; option lists the labels', () {
      final accessibility = field('profile', 'accessibility');
      expect(accessibility.enumCodes,
          ['hard_to_reach', 'easy_access', 'riverine']);
      expect(accessibility.options?.kind, OptionSourceKind.optionList);
      expect(accessibility.options?.code, 'accessibility_status');
      // A choice with no schema enum still renders — codes come from refdata.
      expect(field('health', 'hf_functional').enumCodes, isEmpty);
      expect(field('health', 'hf_functional').options?.code,
          'facility_functionality');
    });

    test('skip logic parses and is scoped to its own level', () {
      final conditional = field('health', 'hf_functional');
      expect(conditional.visibleWhen, isNotNull);
      expect(conditional.visibleWhen!.watchedFields, {'hf_available'});
    });

    test('a group binds the property it declares, not its own id', () {
      final group = field('health', 'sections_health');
      expect(group.widget, FieldWidget.group);
      expect(group.property, 'sections');
      expect(group.children.single.property, 'health');
      expect(group.childrenAreNested, isTrue);
    });

    test('a repeatable carries its item schema and required children', () {
      final repeatable = field('influencers', 'influencers');
      expect(repeatable.widget, FieldWidget.repeatableGroup);
      expect(repeatable.itemLabelField, 'name');
      expect(repeatable.minItems, 1);
      expect(repeatable.required, isTrue); // minItems: 1
      final name = repeatable.children.singleWhere((c) => c.id == 'name');
      expect(name.required, isTrue); // from items.required
      expect(repeatable.children.singleWhere((c) => c.id == 'contact').required,
          isFalse);
    });

    test('reference fields declare whether this build can serve them', () {
      // Mirrored entities are answerable; a stakeholder picker is not, yet.
      expect(field('profile', 'settlement_name').isAnswerable, isTrue);
      final unmirrored = FormSchemaDoc.parse({
        'properties': {'who': const <String, dynamic>{}},
        'render': {
          'contract': kRenderingContract,
          'mode': 'form',
          'title': {'en': 'T', 'ha': ''},
          'sections': [
            {
              'id': 's',
              'label': {'en': 'S', 'ha': ''},
              'fields': [
                {
                  'id': 'who',
                  'widget': 'reference',
                  'label': {'en': 'Who', 'ha': ''},
                  'options': {'source': 'reference', 'entity': 'stakeholder'},
                },
              ],
            },
          ],
        },
      }).fields.single;
      expect(unmirrored.isAnswerable, isFalse);
    });
  });

  group('FormValidator', () {
    final validator = FormValidator(doc);
    Map<String, dynamic> complete() => {
          'state': 'NG-KN',
          'lga': 'KN-01',
          'ward': 'KN-01-02',
          'settlement_name': 'Dawakin Kudu',
          'accessibility': 'riverine',
          'influencers': [
            {'name': 'Amina Yusuf'},
          ],
        };

    test('required answers block, and only the missing ones', () {
      final issues = validator.issues({});
      expect(issues.map((i) => i.field.id), [
        '__geo__', // the cascade's required levels
        'settlement_name',
        'accessibility',
        'influencers', // minItems: 1
      ]);
      expect(issues.every((i) => i.kind == IssueKind.missing || i.kind == IssueKind.tooFewItems),
          isTrue);
      expect(validator.isSubmittable(complete()), isTrue);
    });

    test('a partly-filled geo cascade still blocks', () {
      final payload = complete()..remove('ward');
      final issues = validator.issues(payload);
      expect(issues.single.field.widget, FieldWidget.geoCascade);
    });

    test('numeric bounds mirror the schema', () {
      expect(
        validator.issues(complete()..['population'] = 200000).single.kind,
        IssueKind.aboveMax,
      );
      expect(
        validator.issues(complete()..['population'] = -5).single.kind,
        IssueKind.belowMin,
      );
      expect(validator.issues(complete()..['population'] = 4200), isEmpty);
    });

    test('text length is counted in code points, as the server counts it', () {
      expect(
        validator.issues(complete()..['note'] = 'this is far too long').single.kind,
        IssueKind.tooLong,
      );
      expect(validator.issues(complete()..['note'] = 'short'), isEmpty);
    });

    test('a required child of a repeatable card blocks, per card', () {
      final payload = complete()
        ..['influencers'] = [
          {'name': 'Amina'},
          {'contact': '08031234567'},
        ];
      final issues = validator.issues(payload);
      expect(issues.single.field.id, 'name');
      expect(issues.single.itemIndex, 1);
    });

    test('a field hidden by its condition is neither required nor kept', () {
      // hf_functional only exists when hf_available is yes.
      final hidden = complete()
        ..['hf_available'] = 'no'
        ..['hf_functional'] = 'non_functional';
      expect(validator.isSubmittable(hidden), isTrue);
      expect(validator.prune(hidden).containsKey('hf_functional'), isFalse);

      final shown = complete()
        ..['hf_available'] = 'yes'
        ..['hf_functional'] = 'functional';
      expect(validator.prune(shown)['hf_functional'], 'functional');
    });

    test('pruning leaves the original payload alone until it is stored', () {
      final payload = complete()
        ..['hf_available'] = 'no'
        ..['hf_functional'] = 'functional';
      validator.prune(payload);
      expect(payload['hf_functional'], 'functional');
    });

    test('section completeness drives the hub ticks', () {
      final payload = complete();
      expect(validator.isComplete(sections['profile']!, payload), isTrue);
      expect(validator.isComplete(sections['influencers']!, payload), isTrue);
      expect(validator.isStarted(sections['health']!, payload), isFalse);
      expect(validator.missingCount(sections['profile']!, {}), 3);
    });
  });

  group('DraftRepository (M-SYS-021 / AC-M-SYS-020-A)', () {
    late AppDatabase db;
    late DraftRepository drafts;

    setUp(() {
      db = AppDatabase.forTesting();
      drafts = DraftRepository(db, DeviceIdentityService(db));
    });
    tearDown(() => db.close());

    test('kill-and-resume: the same draft with the same answers', () async {
      final draft = await drafts.resumeOrCreate(
          toolCode: 'mob02_screening', formVersion: 1);
      await drafts.savePayload(draft.id, {'name': 'Amina', 'phone': '080'});

      // "Kill": a fresh repository over the same DB (state survives).
      final resumed = DraftRepository(db, DeviceIdentityService(db));
      final again = await resumed.resumeOrCreate(
          toolCode: 'mob02_screening', formVersion: 1);
      expect(again.id, draft.id);
      expect(resumed.decodePayload(again), {'name': 'Amina', 'phone': '080'});
    });

    test('submit: draft → queued with seq + outbox row, atomically', () async {
      final draft = await drafts.resumeOrCreate(
          toolCode: 'mob02_screening', formVersion: 1);
      await drafts.savePayload(draft.id, {'name': 'Amina'});
      await drafts.submit(draft.id);

      final row = await (db.select(db.submissions)
            ..where((t) => t.id.equals(draft.id)))
          .getSingle();
      expect(row.state, SubmissionState.queued.name);
      expect(row.seq, 1);

      final outbox = await db.select(db.outboxEntries).get();
      expect(outbox.single.submissionId, draft.id);

      // The tool now opens a fresh draft — the queued one is out of reach.
      expect(await drafts.openDraft('mob02_screening'), isNull);
    });
  });
}
