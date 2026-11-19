import '../../../core/db/app_database.dart';
import '../../capture/data/submission_materializer.dart';
import 'stakeholder_repository.dart';

/// MOB-05's promotion: a queued Stakeholder Mapping capture becomes a
/// stakeholder on this device straight away (FR-M-012).
///
/// Same bargain as [CommunityMaterializer]: it runs **inside** the submit
/// transaction, so "the community's list shows this person" and "this person
/// is queued for the server" are one fact that a kill cannot split.
class StakeholderMaterializer implements SubmissionMaterializer {
  StakeholderMaterializer(this._stakeholders);

  final StakeholderRepository _stakeholders;

  static const toolCode = 'mob05_stakeholder';

  @override
  bool handles(String code) => code == toolCode;

  @override
  Future<void> apply(
    Submission submission,
    Map<String, dynamic> payload,
    Map<String, dynamic> context,
  ) =>
      _stakeholders.materializeFromSubmission(
        submissionId: submission.id,
        projectId: submission.projectId,
        payload: payload,
        capturedAt: submission.capturedAt,
      );
}
