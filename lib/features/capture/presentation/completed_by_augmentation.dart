import '../../auth/data/auth_repository.dart';
import '../domain/form_schema_doc.dart';
import 'capture_augmentation.dart';
import 'form_session.dart';

/// Fills a blank `completed_by` from the signed-in user (M-MOB07-020).
///
/// Auto-filled, not read-only: the SRD says "editable", and it is routinely
/// wrong — a supervisor completing a form on a worker's handset, or a phone
/// shared between two mobilizers, both need to correct it. So this writes
/// only into an empty answer and never touches one that already exists,
/// including one the worker deliberately changed and a resumed draft.
///
/// Registered per tool rather than per property so a document that happens to
/// use the name for something else cannot be silently overwritten.
///
/// Two shapes, because the two documents disagree: MOB-07 publishes
/// `completed_by` as a single `text` property, MOB-09 as a `group` of
/// name/designation. Only the **name** is ever prefilled — a designation is
/// the worker's job title, which the session does not know and must not
/// invent.
class CompletedByAugmentation extends CaptureAugmentation {
  const CompletedByAugmentation(this._auth);

  final AuthRepository _auth;

  static const property = 'completed_by';

  /// The child a group-shaped `completed_by` keeps the person's name in.
  static const nameProperty = 'name';

  /// MOB-12 joined the set when its document started requiring `completed_by`
  /// — the field contract always called it required, so asking the worker for
  /// something the session already knows would be a question with a known
  /// answer.
  static const toolCodes = {
    'mob07_resource',
    'mob09_needs',
    'mob12_problem_analysis',
  };

  @override
  bool handles(String code) => toolCodes.contains(code);

  @override
  Future<void> prefill(FormSession session) async {
    final field = session.doc.fields
        .where((f) =>
            f.property == property &&
            (f.widget == FieldWidget.text || f.widget == FieldWidget.group))
        .firstOrNull;
    if (field == null) return;

    final group = field.widget == FieldWidget.group;
    final target = group
        ? field.children.where((c) => c.property == nameProperty).firstOrNull
        : field;
    if (target == null) return;

    // Read without creating anything. `FormSession.groupScope` materializes
    // the nested object, so calling it up here would leave an empty
    // `completed_by: {}` in every draft this augmentation declines to fill.
    final nested = session.payload[property];
    final existing = group
        ? (nested is Map<String, dynamic> ? nested[target.property] : null)
        : nested;
    if (existing is String && existing.trim().isNotEmpty) return;

    // No session user (a test harness, or a device whose KV row was wiped)
    // simply leaves the field blank — an empty box the worker can fill beats
    // a placeholder they might submit as fact.
    final user = await _auth.sessionUser();
    final name = (user?['full_name'] as String?)?.trim();
    if (name == null || name.isEmpty) return;

    final scope =
        group ? session.groupScope(session.payload, field) : session.payload;
    session.write(scope, target, name);
  }
}
