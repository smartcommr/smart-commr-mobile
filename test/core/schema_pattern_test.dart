import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/features/capture/domain/form_schema_doc.dart';
import 'package:smart_commr/features/capture/domain/form_validation.dart';

/// A published `pattern` is the shape rule, and the gate reads it from the
/// document (contract §1: the JSON-Schema half is validation truth, mirrored
/// on the device). Built from small hand-written documents rather than the
/// corpus, because the corpus has exactly one pattern today — mob02 v2's phone
/// — and these are the rules that hold for the next one.
FormSchemaDoc _doc({
  required String widget,
  Map<String, dynamic> node = const {'type': 'string'},
  bool required = false,
}) =>
    FormSchemaDoc.parse({
      r'$schema': 'https://json-schema.org/draft/2020-12/schema',
      'type': 'object',
      'title': 'Pattern probe',
      'properties': {'value': node},
      if (required) 'required': ['value'],
      'render': {
        'contract': 'rendering-v1',
        'tool': 'T-99',
        'title': {'en': 'Pattern probe', 'ha': ''},
        'mode': 'form',
        'sections': [
          {
            'id': 'only',
            'title': {'en': 'Only', 'ha': ''},
            'fields': [
              {
                'id': 'value',
                'property': 'value',
                'widget': widget,
                'label': {'en': 'Value', 'ha': ''},
              }
            ],
          }
        ],
      },
    });

List<FieldIssue> _issues(FormSchemaDoc doc, String value) =>
    FormValidator(doc).issues({'value': value});

void main() {
  const ngPhone = r'^0[789][01]\d{8}$';

  group('the document wins where it speaks', () {
    test('a published pattern blocks a value the widget would have passed', () {
      // `Validators.ngPhone` strips separators; the published pattern does not,
      // and the pattern is what the server runs. Same field, same value, and
      // the document is the tie-breaker.
      final withPattern =
          _doc(widget: 'phone', node: {'type': 'string', 'pattern': ngPhone});
      final widgetOnly = _doc(widget: 'phone');

      expect(_issues(withPattern, '0803-456 7890').map((i) => i.kind),
          contains(IssueKind.badFormat));
      expect(_issues(widgetOnly, '0803-456 7890'), isEmpty);
    });

    test('a published pattern still passes what it should', () {
      final doc =
          _doc(widget: 'phone', node: {'type': 'string', 'pattern': ngPhone});
      expect(_issues(doc, '08034567890'), isEmpty);
    });

    test('the pattern is parsed onto the field, not just applied', () {
      final doc =
          _doc(widget: 'text', node: {'type': 'string', 'pattern': r'^\d+$'});
      expect(doc.fields.single.constraints.pattern, r'^\d+$');
    });
  });

  group('the widget rule remains the fallback', () {
    // MOB-04 and MOB-05 `contact` and MON-04's attendee phone publish a `phone`
    // widget and no pattern. They had this rule before the contract could carry
    // one and must not lose it now that it can.
    test('a phone widget with no pattern still gates', () {
      expect(_issues(_doc(widget: 'phone'), '0803456').map((i) => i.kind),
          contains(IssueKind.badFormat));
    });

    test('an email widget with no pattern still gates', () {
      expect(_issues(_doc(widget: 'email'), 'amina.bello').map((i) => i.kind),
          contains(IssueKind.badFormat));
    });

    test('a widget that implies no shape passes anything', () {
      expect(_issues(_doc(widget: 'text'), 'anything at all'), isEmpty);
    });
  });

  group('what the worker is told', () {
    test('a pattern on another widget speaks with the property description',
        () {
      // `badFormat` reads as "Phone number needs 11 digits" for every widget
      // but email, so a text field borrows the rule's own sentence instead.
      final doc = _doc(widget: 'text', node: {
        'type': 'string',
        'pattern': r'^[A-Z]{2}-\d{4}$',
        'description': 'Two letters, a dash, then four digits (e.g. KN-0042).',
      });

      final issue = _issues(doc, 'nope').single;
      expect(issue.kind, IssueKind.ruleUnsatisfied);
      expect(issue.message,
          'Two letters, a dash, then four digits (e.g. KN-0042).');
    });

    test('with no sentence to show, the server states the rule instead', () {
      // Deliberate: the device cannot phrase this rule in the worker's
      // language, and a wrong message is worse than a late one. The record
      // queues and the push is rejected with the server's own text.
      final doc = _doc(
          widget: 'text', node: {'type': 'string', 'pattern': r'^[A-Z]{2}$'});
      expect(_issues(doc, 'nope'), isEmpty);
    });

    test('a blank answer is the required rule\'s business, not the pattern\'s',
        () {
      // A shape rule must never make a field required (contract §7).
      final doc =
          _doc(widget: 'phone', node: {'type': 'string', 'pattern': ngPhone});
      expect(_issues(doc, ''), isEmpty);
    });
  });
}
