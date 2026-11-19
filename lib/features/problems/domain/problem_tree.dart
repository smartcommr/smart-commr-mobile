/// MOB-11's captured tree, read back out of a payload (M-MOB11-010/020).
///
/// The shape is the document's own: `{core_problem, root_causes: [{text,
/// children:[{text}]}], effects: [...]}`, at most two levels — the JSON Schema
/// enforces the depth with `additionalProperties:false` on the child object,
/// and the server normalizes to the same shape on approval
/// (`ProblemTreeService._normalize`).
///
/// Parsing is deliberately forgiving in the same way that normalizer is: a node
/// with no text is dropped rather than rendered blank, and a grandchild that
/// somehow arrived is ignored rather than drawn. A tree read for *display* must
/// never be the thing that throws.
library;

class TreeNode {
  const TreeNode({required this.text, this.children = const []});

  final String text;

  /// The one sub-level the tool allows. Leaves, always.
  final List<String> children;

  /// This node and its children, parent first — the order the server's
  /// auto-offer walks them in (`ProblemTreeService.root_causes`).
  List<String> get flattened => [text, ...children];
}

class ProblemTree {
  const ProblemTree({
    required this.clientUuid,
    required this.communityId,
    required this.coreProblem,
    required this.causes,
    required this.effects,
  });

  /// The submission this tree was read from — the device's own capture, which
  /// may not have reached the server yet.
  final String clientUuid;

  final String? communityId;
  final String coreProblem;

  /// The roots.
  final List<TreeNode> causes;

  /// The canopy.
  final List<TreeNode> effects;

  bool get isEmpty =>
      coreProblem.isEmpty && causes.isEmpty && effects.isEmpty;

  /// Reads a tree out of a MOB-11 payload — a stored submission's, or the live
  /// draft the worker is looking at.
  static ProblemTree fromPayload(
    Map<String, dynamic> payload, {
    String clientUuid = '',
  }) =>
      ProblemTree(
        clientUuid: clientUuid,
        communityId: payload[communityProperty] as String?,
        coreProblem:
            (payload[coreProblemProperty] as String?)?.trim() ?? '',
        causes: _nodes(payload[causesProperty]),
        effects: _nodes(payload[effectsProperty]),
      );

  /// The document's property names, in one place — MOB-11 is the only document
  /// that publishes them, and both this and the augmentation read them.
  static const communityProperty = 'community';
  static const coreProblemProperty = 'core_problem';
  static const causesProperty = 'root_causes';
  static const effectsProperty = 'effects';
  static const textProperty = 'text';
  static const childrenProperty = 'children';

  static List<TreeNode> _nodes(Object? raw) {
    if (raw is! List) return const [];
    final nodes = <TreeNode>[];
    for (final entry in raw) {
      if (entry is! Map) continue;
      final text = (entry[textProperty] as String?)?.trim() ?? '';
      if (text.isEmpty) continue;
      final children = <String>[];
      final rawChildren = entry[childrenProperty];
      if (rawChildren is List) {
        for (final child in rawChildren) {
          if (child is! Map) continue;
          final childText = (child[textProperty] as String?)?.trim() ?? '';
          if (childText.isNotEmpty) children.add(childText);
        }
      }
      nodes.add(TreeNode(text: text, children: children));
    }
    return nodes;
  }
}

/// The distinct causes of a set of trees, parent before its children, in tree
/// order — what MOB-12 offers as auto-fill (M-MOB12-010, W-MOB11-020).
///
/// A **pure port** of the server's `ProblemTreeService.root_causes`: dedupe on
/// the trimmed, lower-cased text, and the first spelling encountered is the one
/// offered. The two lists have to read alike, because a worker who takes a chip
/// on the handset and a reviewer who takes one on the web are meant to end up
/// with the same words in the same row.
List<String> distinctCauses(Iterable<ProblemTree> trees) {
  final seen = <String>{};
  final causes = <String>[];
  for (final tree in trees) {
    for (final node in tree.causes) {
      for (final text in node.flattened) {
        final key = text.trim().toLowerCase();
        if (key.isEmpty || !seen.add(key)) continue;
        causes.add(text);
      }
    }
  }
  return causes;
}
