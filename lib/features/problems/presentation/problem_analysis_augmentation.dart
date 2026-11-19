import '../../../l10n/gen/app_localizations.dart';
import '../../capture/domain/form_schema_doc.dart';
import '../../capture/presentation/capture_augmentation.dart';
import '../../capture/presentation/form_session.dart';
import '../data/problem_source.dart';
import '../domain/problem_tree.dart';

/// MOB-12's one tool-specific behaviour (M-MOB12-010): a problem row's
/// root-causes field offers the causes this community's problem tree already
/// names.
///
/// The chain the workbook draws — MOB-11 finds the causes with the community,
/// MOB-12 writes them into rows against stakeholders — is otherwise a matter of
/// the worker retyping their own handwriting. The offers are the *device's*
/// trees, not the server's approved ones, because a tree captured this morning
/// has not been approved and may not even have been sent.
///
/// Same cache discipline as the tree tool: loaded when the draft opens, keyed on
/// the community answer so correcting the community corrects the offers, and
/// one instance per capture from DI's factory.
class ProblemAnalysisAugmentation extends CaptureAugmentation {
  ProblemAnalysisAugmentation(this._source);

  final ProblemSourceRepository _source;

  static const toolCode = 'mob12_problem_analysis';

  /// The document's own property names.
  static const rootCausesProperty = 'root_causes';

  /// What a row separates two causes with. A row's `root_causes` is one
  /// longtext in the field contract, so several causes share a line; the server
  /// stores the string verbatim and the web shows it as written.
  static const separator = '; ';

  String? _loadedFor;
  List<String> _causes = const [];

  @override
  bool handles(String code) => code == toolCode;

  @override
  Future<void> prefill(FormSession session) async => _ensureLoaded(session);

  /// At most one load per community, guarded **synchronously before the await**
  /// — see the note on `ProblemTreeAugmentation._ensureLoaded`: [suggest] runs
  /// in `build` and the rebuild it asks for calls [suggest] again, so a guard
  /// set after the await is an infinite loop.
  void _ensureLoaded(FormSession session) {
    final community =
        session.payload[ProblemTree.communityProperty] as String?;
    if (community == _loadedFor) return;
    _loadedFor = community;
    _causes = const [];
    _source.treesFor(community, projectId: session.projectId).then((trees) {
      if (_loadedFor != community) return;
      final causes = distinctCauses(trees);
      if (causes.isEmpty) return;
      _causes = causes;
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
    if (field.property != rootCausesProperty) return const [];

    _ensureLoaded(session);
    if (_causes.isEmpty) return const [];

    final current = (scope[field.property] as String?)?.trim() ?? '';
    final already = {
      for (final part in current.split(RegExp(r'[;\n]')))
        part.trim().toLowerCase(),
    };

    return [
      for (final cause in _causes)
        if (!already.contains(cause.trim().toLowerCase()))
          FieldSuggestion(
            source: l10n.treeSuggestFromTree,
            label: cause,
            // The whole value the answer becomes: a cause is *added* to the
            // row, because a problem routinely has more than one and taking a
            // second chip must not throw away the first.
            value: current.isEmpty ? cause : '$current$separator$cause',
          ),
    ];
  }
}
