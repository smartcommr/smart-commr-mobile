import '../../../core/db/app_database.dart';

/// A tool-specific side effect that belongs in the **same transaction** as
/// the submission that causes it (M-SYS-020).
///
/// MOB-04 promotes its capture into a community; later tools will promote
/// theirs into stakeholders and trackers. Running these inside the submit
/// transaction is what makes "the record exists on this device" and "the
/// record is queued for the server" a single fact rather than two that can
/// disagree after a kill.
abstract interface class SubmissionMaterializer {
  bool handles(String toolCode);

  /// [context] carries decisions the capture screen made at submit time —
  /// e.g. that the worker continued past a duplicate warning — without
  /// putting device-only keys into the payload the server validates.
  Future<void> apply(
    Submission submission,
    Map<String, dynamic> payload,
    Map<String, dynamic> context,
  );
}
