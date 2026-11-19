import 'package:flutter/widgets.dart';

import '../../../l10n/gen/app_localizations.dart';
import '../../capture/domain/form_schema_doc.dart';
import '../../capture/presentation/capture_augmentation.dart';
import '../../capture/presentation/form_session.dart';
import '../data/problem_source.dart';
import '../domain/problem_tree.dart';
import 'problem_tree_screen.dart';

/// MOB-11's two tool-specific behaviours (M-MOB11-010/020): the core problem
/// offered from the community's top prioritized need, and the tree drawn as a
/// tree.
///
/// Stateful for the reason `PrioritizationAugmentation` is — it caches what it
/// read from the outbox so the offer is a synchronous read at build time and
/// not a database await inside `build`. One instance per capture, from DI's
/// factory; nothing here may outlive its draft.
///
/// The cache is keyed on the community, because the community is an *answer* on
/// this form: a worker who picks the wrong one and corrects it must get the
/// right suggestion, not the first one that was loaded.
class ProblemTreeAugmentation extends CaptureAugmentation {
  ProblemTreeAugmentation(this._source);

  final ProblemSourceRepository _source;

  static const toolCode = 'mob11_problem_tree';

  String? _loadedFor;
  String? _topNeed;

  @override
  bool handles(String code) => code == toolCode;

  @override
  Future<void> prefill(FormSession session) async {
    // A resumed draft already has its community; a fresh one gets its offer the
    // first time the field is built after the worker picks one (see [suggest]).
    _ensureLoaded(session);
  }

  /// Loads the offer for whatever community is answered now, at most once per
  /// community.
  ///
  /// The guard is **synchronous and set before the await**, which is the whole
  /// of it: [suggest] runs inside `build` and cannot await, so it kicks this off
  /// and lets the rebuild show the result — and the rebuild calls [suggest]
  /// again. An `await`-then-check version spins the UI thread forever (a
  /// `pumpAndSettle` timeout in the widget test, and the Phase 5 ANR signature
  /// on a handset: the main thread executing Dart and never yielding).
  void _ensureLoaded(FormSession session) {
    final community =
        session.payload[ProblemTree.communityProperty] as String?;
    if (community == _loadedFor) return;
    _loadedFor = community;
    _topNeed = null;
    _source
        .topPriorityNeed(community, projectId: session.projectId)
        .then((need) {
      if (need == null || _loadedFor != community) return;
      _topNeed = need;
      session.touch();
    });
  }

  @override
  List<FieldSuggestion> suggest(
    FieldSpec field,
    FormSession session,
    Map<String, dynamic> scope,
    AppLocalizations l10n,
  ) {
    if (field.property != ProblemTree.coreProblemProperty) return const [];

    // The community is an answer on this form, so it may have changed since the
    // last load.
    _ensureLoaded(session);

    final need = _topNeed;
    if (need == null || need.isEmpty) return const [];

    // Only into a blank. A core problem the worker has already written is the
    // answer; an offer sitting under it would invite a tap that silently
    // replaces their sentence with ours.
    final current = (scope[field.property] as String?)?.trim() ?? '';
    if (current.isNotEmpty) return const [];

    return [
      FieldSuggestion(
        source: l10n.treeSuggestFromPriority,
        label: need,
        value: need,
      ),
    ];
  }

  @override
  Widget? below(
    BuildContext context,
    FieldSpec field,
    FormSession session,
    Map<String, dynamic> scope,
  ) {
    // Hangs off the last limb the worker fills in, so the way to the picture
    // sits under the whole of what it draws (M-MOB11-020). The tree itself is
    // read when the button is tapped, not now: a form autosaves text silently,
    // so a picture built at *this* moment would show the core problem as it was
    // several keystrokes ago.
    if (field.property != ProblemTree.effectsProperty) return null;
    if (ProblemTree.fromPayload(session.payload).isEmpty) return null;
    return ProblemTreeLauncher(
      treeOf: () => ProblemTree.fromPayload(session.payload),
    );
  }
}
