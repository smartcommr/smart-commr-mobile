import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/features/capture/domain/visible_when.dart';

/// Normative skip-logic conformance (rendering contract v1 §6, §9).
///
/// The case file is shared verbatim with the backend, whose reference
/// evaluator (`forms_engine.rendering.is_visible`) passes the same corpus —
/// one truth, two implementations (P-ADR-004). Re-sync with
/// `bash tool/sync_rendering_corpus.sh` when the backend adds cases.
void main() {
  final file = File('test/golden/rendering/skip_logic_cases.json');
  final corpus = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final cases = (corpus['cases'] as List).cast<Map<String, dynamic>>();

  test('the corpus is the frozen v1 contract and non-trivial', () {
    expect((corpus['_meta'] as Map)['contract'], 'rendering-v1');
    expect(cases, hasLength(greaterThanOrEqualTo(27)));
  });

  group('visible_when golden cases', () {
    for (final c in cases) {
      test(c['name'] as String, () {
        final condition = Condition.parse(c['condition']);
        final answers = (c['answers'] as Map).cast<String, dynamic>();
        expect(
          isVisible(condition, answers),
          c['expected_visible'] as bool,
          reason: 'case ${c['name']}: ${jsonEncode(c['condition'])} '
              'over ${jsonEncode(c['answers'])}',
        );
      });
    }
  });

  test('watchedFields reports every referenced field (rebuild triggers)', () {
    final condition = Condition.parse({
      'all': [
        {'field': 'a', 'op': 'eq', 'value': 1},
        {'field': 'b', 'op': 'is_answered'},
      ],
    });
    expect(condition!.watchedFields, {'a', 'b'});
  });
}
