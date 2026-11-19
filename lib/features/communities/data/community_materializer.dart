import '../../../core/constants/submission_state.dart';
import '../../../core/db/app_database.dart';
import '../../capture/data/submission_materializer.dart';
import 'community_repository.dart';

/// MOB-04's promotion: a queued Community Mapping capture becomes a
/// community on this device straight away (FR-M-010).
///
/// The server does the same on approval (`materialize_community`), and the
/// two rows meet when the sync engine maps `server_id` onto the local
/// client_uuid. Not waiting for that round trip is the point: the worker who
/// just mapped a community needs to pick it in the next tool of the same
/// visit, offline.
class CommunityMaterializer implements SubmissionMaterializer {
  CommunityMaterializer(this._communities);

  final CommunityRepository _communities;

  static const toolCode = 'mob04_community';

  @override
  bool handles(String code) => code == toolCode;

  @override
  Future<void> apply(
    Submission submission,
    Map<String, dynamic> payload,
    Map<String, dynamic> context,
  ) async {
    await _communities.materializeFromSubmission(
      submissionId: submission.id,
      projectId: submission.projectId,
      payload: payload,
      capturedAt: submission.capturedAt,
      syncState: SubmissionState.queued.name,
      flaggedDuplicate: context['flagged_duplicate'] == true,
    );
    // A fix of a community the web sent back gets a new client_uuid, and the
    // server links records to the uuid it approves — so anything still on the
    // phone that named the rejected one follows the fix (W-SYS-026).
    final rejected = submission.linkedTo;
    if (rejected != null) {
      await _communities.repointDependents(from: rejected, to: submission.id);
    }
  }
}
