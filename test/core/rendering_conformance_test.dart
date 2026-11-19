import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/features/capture/domain/form_schema_doc.dart';

/// Rendering-contract conformance harness (BUILD_PLAN 3.8, contract §9).
///
/// `test/golden/rendering/` is the backend's corpus, vendored verbatim — the
/// same discipline as the needs-scoring corpus: one fixture set, two
/// consumers (this renderer and the web preview). Render these documents and
/// you have rendered production.
///
/// One file per published *version*, not per tool: a rule change is a new
/// document version, and the earlier one stays because records captured under
/// it still validate against it (contract §10, P-QA-5). `mob02_screening` is
/// the first with two.
///
/// Re-sync with `bash tool/sync_rendering_corpus.sh` after a contract change.
void main() {
  final dir = Directory('test/golden/rendering/documents');
  final files = dir.listSync().whereType<File>().toList()
    ..sort((a, b) => a.path.compareTo(b.path));

  Map<String, dynamic> read(File f) =>
      jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;

  test('the corpus holds every published document', () {
    // A floor, not a fixed count: the backend adds documents as tools are
    // published (additive per contract §10), and each new one must parse
    // below. A *shrinking* corpus means a vendored fixture was lost.
    expect(files, hasLength(greaterThanOrEqualTo(11)));
  });

  group('every published document parses', () {
    for (final file in files) {
      final name = file.uri.pathSegments.last;

      test(name, () {
        final document = read(file);
        final doc = FormSchemaDoc.parse(document);
        final properties =
            document['properties'] as Map<String, dynamic>? ?? const {};

        // Machine-composed documents are never rendered (contract §2): they
        // hide every property and carry no sections.
        if (doc.isSystem) {
          expect(doc.sections, isEmpty);
          expect(doc.hidden, containsAll(properties.keys));
          return;
        }

        expect(doc.sections, isNotEmpty, reason: 'sections render the form');
        expect(doc.titleFor(hausa: false), isNotEmpty);

        // Coverage, mirroring the backend's publish gate: every property is
        // rendered or hidden, and never both.
        final covered = doc.coveredProperties.toSet();
        for (final property in properties.keys) {
          expect(
            covered.contains(property) || doc.hidden.contains(property),
            isTrue,
            reason: "property '$property' is neither rendered nor hidden",
          );
          expect(
            covered.contains(property) && doc.hidden.contains(property),
            isFalse,
            reason: "property '$property' is both rendered and hidden",
          );
        }

        // Every field is renderable: labelled, and structured widgets carry
        // the children the payload shape needs.
        for (final field in _walk(doc)) {
          expect(field.labelFor(hausa: false), isNotEmpty,
              reason: 'field ${field.id} has no label');
          expect(field.labelFor(hausa: true), isNotEmpty,
              reason: 'field ${field.id} has no Hausa fallback');
          if (field.childrenAreNested) {
            expect(field.children, isNotEmpty,
                reason: '${field.widget.name} ${field.id} has no children');
          }
          if (field.isRepeatable) {
            expect(field.itemLabelField, isNotNull,
                reason: 'repeatable ${field.id} cannot title its cards');
          }
          if (field.widget == FieldWidget.selectOne ||
              field.widget == FieldWidget.selectMulti) {
            // Codes come from the JSON-Schema enum when the document pins
            // them, else from the bound option_list at render time
            // (contract §5) — a choice field must have one or the other.
            expect(
              field.enumCodes.isNotEmpty || field.options?.code != null,
              isTrue,
              reason: 'choice field ${field.id} has neither enum truth nor '
                  'an option_list to draw codes from',
            );
          }
        }
      });
    }
  });

  test('a document that asks which community also requires one', () {
    // Every community-scoped materializer on the server ends the same way when
    // the field is blank — `logger.warning("... has no community — skipped")`
    // and return. The record is accepted at ingest, approved by a reviewer, and
    // gone, with the worker's screen reading Sent. Five documents published the
    // field as optional until 2026-08-01 (D7 and its tail); this is the corpus
    // rule that stops a sixth arriving.
    //
    // MON-04 is the one exception and a real one: an attendance session may
    // legitimately have no community (a training venue), and its materializer
    // *stores* the session either way rather than dropping it. If Phase 9 ever
    // makes it community-scoped, this test is where that decision surfaces.
    //
    // v2 added the activity anchor and inherits the exception unchanged:
    // `materialize_attendance` still saves the session with a null community when
    // the reference does not resolve, and the anchor's own community check only
    // fires when a community *was* named. REP-03 is deliberately not here — a
    // payment sheet is matched against attendance, which cannot exist for a
    // community the server does not hold, so its document requires one.
    const storesTheRecordAnyway = {
      'mon04_attendance.v1.json',
      'mon04_attendance.v2.json',
    };

    // The weekly and monthly field reports are **project-level documents by
    // design** (ADD-REP v1.3, sync contract §7.12): "Locations covered" is the
    // workbook's own answer to "where", and a worker covering several communities
    // files one report, not five. Their ingest does not materialize into a
    // community-scoped row at all — each becomes a Reports Studio instance whose
    // `community` is nullable — so a blank community is a project-wide report,
    // not a record filed into nowhere. REP-05 is *not* here: an activity belongs
    // to a community and its document requires one.
    const projectLevelByDesign = {'rep01_weekly.v1.json', 'rep02_monthly.v1.json'};

    for (final file in files) {
      final name = file.uri.pathSegments.last;
      if (storesTheRecordAnyway.contains(name)) continue;
      if (projectLevelByDesign.contains(name)) continue;

      final document = read(file);
      final sections = ((document['render'] as Map<String, dynamic>?)?['sections']
              as List?) ??
          const [];
      final asksForOne = sections.any((section) =>
          ((section as Map<String, dynamic>)['fields'] as List).any((field) {
            final spec = field as Map<String, dynamic>;
            return spec['id'] == 'community' &&
                (spec['options'] as Map<String, dynamic>?)?['entity'] ==
                    'community';
          }));
      if (!asksForOne) continue;

      expect(
        (document['required'] as List?) ?? const [],
        contains('community'),
        reason: '$name asks which community but does not require one — a '
            'capture filed into nowhere is dropped after approval',
      );
    }
  });

  test('every option_list a document binds is in the shipped seed', () {
    // The failure this catches is silent and total: a choice field bound to a
    // list the device does not carry renders with **no options**, so the
    // question cannot be answered and nothing says why. It is only invisible
    // in tests because the corpus and the seed are two files nothing compared
    // — the same blind spot behind D1 (codes the published list never emits)
    // and D8 (bindings whose codes the enum rejects).
    //
    // The seed is the offline floor, not the whole story: `/sync/reference`
    // supersedes it. But a handset renders MOB-04 before its first reference
    // pull, and a field worker offline on day one is exactly who this app is
    // for.
    final seed = jsonDecode(
      File('assets/seed/commr_option_lists_seed.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final seeded = <String, Set<String>>{
      for (final list in (seed['lists'] as List).cast<Map<String, dynamic>>())
        list['code'] as String: {
          for (final item in (list['items'] as List).cast<Map<String, dynamic>>())
            item['code'] as String,
        },
    };

    for (final file in files) {
      final name = file.uri.pathSegments.last;
      final document = read(file);
      final doc = FormSchemaDoc.parse(document);
      if (doc.isSystem) continue;

      for (final field in _walk(doc)) {
        final code = field.options?.code;
        if (field.options?.kind != OptionSourceKind.optionList ||
            code == null) {
          continue;
        }

        expect(seeded.keys, contains(code),
            reason: '$name binds option_list "$code", which the seed asset '
                'does not carry — the field would render with no options');

        // A bound field must pin **no** enum at all (rendering contract §5.1,
        // 2026-08-27). The option list is the validation truth for its codes now,
        // because the two halves have different lifetimes: a published document is
        // immutable and a vocabulary is editable at runtime, so an enum could only
        // ever drift from the list — dropping codes an admin added and resurrecting
        // ones they retired, with a humanised label and no `label_ha`.
        //
        // Asserted as the invariant rather than as agreement between the two, which
        // is what this loop used to check. That check went **silently vacuous** when
        // the enums were removed: `for (final pinned in field.enumCodes)` simply
        // stops iterating, so it passed while testing nothing. Same failure the
        // backend's twin had, and the reason both were replaced rather than deleted.
        expect(field.enumCodes.where((c) => c.isNotEmpty), isEmpty,
            reason: '$name.${field.id} binds option_list "$code" and still pins an '
                'enum — refdata owns those codes (contract §5.1)');
      }
    }
  });

  group('widget-matrix drift', () {
    final matrix = jsonDecode(
      File('test/golden/rendering/widget_matrix.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final widgets = (matrix['widgets'] as Map<String, dynamic>).keys.toSet();

    test('the corpus is the contract this build implements', () {
      expect(matrix['contract'], kRenderingContract);
      expect(matrix['modes'], containsAll(['wizard', 'sectioned', 'form', 'system']));
    });

    test('the vocabulary has not drifted from the parser', () {
      // The gate: a widget added upstream (additive v1.x) fails here until
      // this build maps it, instead of silently degrading to text on a real
      // form. Same for appearances, skip ops and option sources.
      expect(widgets, _widgetMapping.keys.toSet());
      expect(
        {
          for (final w in (matrix['widgets'] as Map<String, dynamic>).values)
            ...((w as Map)['appearances'] as List).cast<String>(),
        },
        _appearanceNames,
      );
      expect((matrix['skip_ops'] as List).toSet(), _skipOps);
      expect((matrix['option_sources'] as List).toSet(), _optionSources);
    });

    test('each widget parses to the FieldWidget that renders it', () {
      for (final entry in _widgetMapping.entries) {
        final doc = FormSchemaDoc.parse({
          'properties': {
            'f': switch (entry.key) {
              'group' => {'type': 'object', 'properties': <String, dynamic>{}},
              'repeatable_group' => {
                'type': 'array',
                'items': {'type': 'object', 'properties': <String, dynamic>{}},
              },
              _ => const <String, dynamic>{},
            },
          },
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
                    'id': 'f',
                    'widget': entry.key,
                    'label': {'en': 'F', 'ha': ''},
                    if (entry.key == 'group' || entry.key == 'repeatable_group')
                      'fields': [
                        {
                          'id': 'c',
                          'widget': 'text',
                          'label': {'en': 'C', 'ha': ''},
                        },
                      ],
                  },
                ],
              },
            ],
          },
        });
        expect(doc.fields.single.widget, entry.value,
            reason: "widget '${entry.key}' parses wrong");
      }
    });

    test('an unknown widget degrades instead of crashing (§4)', () {
      FormSchemaDoc docWith(Map<String, dynamic> field) =>
          FormSchemaDoc.parse({
            'properties': {'f': const <String, dynamic>{}},
            'render': {
              'contract': kRenderingContract,
              'mode': 'form',
              'title': {'en': 'T', 'ha': ''},
              'sections': [
                {
                  'id': 's',
                  'label': {'en': 'S', 'ha': ''},
                  'fields': [field],
                },
              ],
            },
          });

      // Scalar → text.
      expect(
        docWith({
          'id': 'f',
          'widget': 'rating_stars',
          'label': {'en': 'F', 'ha': ''},
        }).fields.single.widget,
        FieldWidget.text,
      );
      // Structured (carries children) → skipped, section drops out empty.
      expect(
        docWith({
          'id': 'f',
          'widget': 'matrix_grid',
          'label': {'en': 'F', 'ha': ''},
          'fields': [
            {
              'id': 'c',
              'widget': 'text',
              'label': {'en': 'C', 'ha': ''},
            },
          ],
        }).sections,
        isEmpty,
      );
    });

    test('a document from another contract is refused, not guessed (§2)', () {
      Map<String, dynamic> documentWith(Object? contract) => {
        'properties': const <String, dynamic>{},
        'render': {
          if (contract != null) 'contract': contract,
          'mode': 'form',
          'sections': const [],
        },
      };

      expect(() => FormSchemaDoc.parse(documentWith('rendering-v2')),
          throwsA(isA<UnsupportedRenderContract>()));
      expect(() => FormSchemaDoc.parse(documentWith(null)),
          throwsA(isA<UnsupportedRenderContract>()));
      // A bare JSON Schema with no render block at all: also refused —
      // guessing a layout would mis-render production data.
      expect(
        () => FormSchemaDoc.parse({
          'type': 'object',
          'properties': {
            'name': {'type': 'string'},
          },
        }),
        throwsA(isA<UnsupportedRenderContract>()),
      );
    });
  });
}

/// Matrix widget name → the [FieldWidget] this build renders it with.
const _widgetMapping = {
  'text': FieldWidget.text,
  'longtext': FieldWidget.longText,
  'integer': FieldWidget.integer,
  'decimal': FieldWidget.decimal,
  'phone': FieldWidget.phone,
  'email': FieldWidget.email,
  'date': FieldWidget.date,
  'datetime': FieldWidget.dateTime,
  'date_range': FieldWidget.dateRange,
  'select_one': FieldWidget.selectOne,
  'select_multi': FieldWidget.selectMulti,
  'yes_no': FieldWidget.yesNo,
  'geo_point': FieldWidget.geoPoint,
  'photo': FieldWidget.photo,
  'voice_note': FieldWidget.voiceNote,
  'signature': FieldWidget.signature,
  'reference': FieldWidget.reference,
  'group': FieldWidget.group,
  'repeatable_group': FieldWidget.repeatableGroup,
  'computed': FieldWidget.computed,
};

/// Snake-case spellings the parser accepts, in matrix vocabulary.
const _appearanceNames = {
  'segmented',
  'tiles',
  'dropdown',
  'card_list',
  'step_per_item',
  'preset_items',
  'stepper',
  'counter_sequence',
  // `date_range` at month granularity (MOB-18's timeline) — the first use of a
  // widget reserved since v1, and the reason this set is stated rather than derived
  // from the matrix it is checked against.
  'month',
  // `date_range` as one ISO week (REP-01's period), stored as Monday..Sunday full
  // dates so the payload shape is a plain range. Phase 19.
  'week',
};

const _skipOps = {
  'eq',
  'ne',
  'in',
  'not_in',
  'gte',
  'lte',
  'contains',
  'is_answered',
};

const _optionSources = {'option_list', 'reference', 'inline'};

Iterable<FieldSpec> _walk(FormSchemaDoc doc) sync* {
  Iterable<FieldSpec> descend(FieldSpec f) sync* {
    yield f;
    for (final c in f.children) {
      yield* descend(c);
    }
  }

  for (final field in doc.fields) {
    // The folded geo cascade's members are contract fields, not rendered
    // ones — the picker labels its own levels from l10n.
    if (field.widget == FieldWidget.geoCascade) continue;
    yield* descend(field);
  }
}
