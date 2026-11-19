import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/features/problems/domain/problem_tree.dart';

/// MOB-11's tree, read back out of a payload, and the cause list MOB-12 offers
/// from it (M-MOB11-010/020, M-MOB12-010).
///
/// `distinctCauses` is a **pure port** of the server's
/// `ProblemTreeService.root_causes`, so the cases below are that function's
/// behaviour rather than a preference: parent before its children, in tree
/// order, deduped on the trimmed lower-cased text, first spelling kept. A
/// worker taking a chip on the handset and a reviewer taking one on the web are
/// meant to end up with the same words in the same row.
void main() {
  group('reading a tree', () {
    test('reads the document\'s own shape', () {
      final tree = ProblemTree.fromPayload({
        'community': 'community-1',
        'core_problem': '  Low immunization coverage  ',
        'root_causes': [
          {
            'text': 'Vaccine hesitancy',
            'children': [{'text': 'Rumours'}, {'text': 'Past reactions'}],
          },
          {'text': 'Distance to the clinic'},
        ],
        'effects': [{'text': 'Outbreaks'}],
      }, clientUuid: 'tree-1');

      expect(tree.clientUuid, 'tree-1');
      expect(tree.communityId, 'community-1');
      expect(tree.coreProblem, 'Low immunization coverage');
      expect(tree.causes.first.children, ['Rumours', 'Past reactions']);
      expect(tree.causes.last.children, isEmpty);
      expect(tree.effects.single.text, 'Outbreaks');
      expect(tree.isEmpty, isFalse);
    });

    test('a node with no text is dropped, not drawn blank', () {
      final tree = ProblemTree.fromPayload({
        'root_causes': [
          {'text': '   '},
          {'text': 'Real cause', 'children': [{'text': ''}, {'text': 'Real sub'}]},
          {'children': [{'text': 'orphan'}]},
        ],
      });

      expect(tree.causes.map((n) => n.text), ['Real cause']);
      expect(tree.causes.single.children, ['Real sub']);
    });

    test('a payload with nothing in it is empty, not an error', () {
      // The tree view is built from the live draft on every keystroke, so the
      // very first frame reads a payload with no answers in it at all.
      final tree = ProblemTree.fromPayload(const {});
      expect(tree.isEmpty, isTrue);
      expect(tree.causes, isEmpty);
      expect(tree.coreProblem, '');
    });

    test('a malformed tree degrades instead of throwing', () {
      // Defensive for the same reason the server's `_normalize` is: this reads
      // records off a device that may have been written by an older build.
      final tree = ProblemTree.fromPayload(const {
        'root_causes': 'not a list',
        'effects': [
          'a bare string',
          {'text': 'Kept', 'children': 'not a list'},
        ],
      });
      expect(tree.causes, isEmpty);
      expect(tree.effects.single.text, 'Kept');
      expect(tree.effects.single.children, isEmpty);
    });
  });

  group('the causes MOB-12 is offered', () {
    ProblemTree tree(List<Map<String, dynamic>> causes) =>
        ProblemTree.fromPayload({'root_causes': causes});

    test('parent before its children, in tree order', () {
      final causes = distinctCauses([
        tree([
          {'text': 'Hesitancy', 'children': [{'text': 'Rumours'}]},
          {'text': 'Access'},
        ]),
      ]);
      // The server's own test asserts this set; the ORDER is what makes the two
      // chip strips read alike.
      expect(causes, ['Hesitancy', 'Rumours', 'Access']);
    });

    test('the same cause in two trees is offered once, in its first spelling',
        () {
      final causes = distinctCauses([
        tree([{'text': 'Distance to clinic'}]),
        tree([{'text': '  DISTANCE TO CLINIC '}, {'text': 'No transport'}]),
      ]);
      expect(causes, ['Distance to clinic', 'No transport']);
    });

    test('no trees means no offers, not an empty chip strip', () {
      expect(distinctCauses(const []), isEmpty);
      expect(distinctCauses([tree(const [])]), isEmpty);
    });
  });
}
