import '../../../core/constants/submission_state.dart';
import '../../../core/db/app_database.dart';
import '../../../core/media/attendance_sheet_queue.dart';
import '../../../core/network/api_client.dart';
import '../../../core/security/pin_service.dart';
import '../../../core/security/token_store.dart';
import 'auth_repository.dart';

/// What this handset is still holding that has not reached the Platform.
///
/// Counted per kind rather than as one number, because the worker's next action
/// differs: a draft needs finishing, a queued record needs signal, and a
/// needs-attention record needs correcting. A total alone would say "no" without
/// saying what to do about it.
class UnsentWork {
  const UnsentWork({
    required this.drafts,
    required this.queued,
    required this.needsAttention,
    required this.photographs,
  });

  final int drafts;
  final int queued;
  final int needsAttention;
  final int photographs;

  int get total => drafts + queued + needsAttention + photographs;
  bool get isEmpty => total == 0;
}

/// Why a sign-out did not happen, or that it did.
enum SignOutOutcome {
  /// Tokens destroyed, PIN cleared, local database wiped.
  signedOut,

  /// Refused: this device still holds work that exists nowhere else.
  refusedUnsentWork,
}

/// Signing out (FR-M-001).
///
/// ## Why this is a service and not three lines in a button
///
/// Sign-out on an offline-first handset is not "forget the token". The
/// encrypted database is the **only copy** of anything captured since the last
/// sync, and the device is shared: these handsets are handed between workers at
/// the end of a round. That makes two questions unavoidable, and neither has a
/// harmless default.
///
/// **What happens to unsent work?** Wiping it destroys a worker's day — records
/// gathered on foot, which is the one thing this app exists to protect. Keeping
/// it is worse in a different direction: the next person to sign in inherits
/// another worker's households, with names and phone numbers in them, and the
/// outbox would then push those records under *their* credentials, attributing
/// them to someone who never collected them.
///
/// So sign-out **refuses** while anything is unsent, and says what is holding
/// it. That is the same choice this app makes wherever the alternatives are
/// "lose it silently" or "corrupt it silently" — the capture that refuses to
/// open without a project, the plan write that refuses a stale version. The
/// worker syncs, then signs out; if they genuinely want the work gone, the
/// existing per-record delete is where that decision belongs, made once per
/// record with its name on screen, not as a side effect of leaving.
///
/// **What is left behind when it does happen?** Everything local goes: tokens,
/// PIN, session user, permissions, and every table. The server URL deliberately
/// survives — it is a property of the deployment, not of the person, and making
/// the next worker re-provision a handset they were just handed is friction
/// with no safety behind it.
class SignOutService {
  SignOutService(this._api, this._tokens, this._pins, this._db);

  final ApiClient _api;
  final TokenStore _tokens;
  final PinService _pins;
  final AppDatabase _db;

  /// What is still on the device. Read before offering to sign out, so the
  /// refusal can be shown *before* the worker commits to it rather than after.
  Future<UnsentWork> unsentWork() async {
    final submissions = await _db.select(_db.submissions).get();
    var drafts = 0;
    var queued = 0;
    var attention = 0;
    for (final row in submissions) {
      switch (SubmissionState.fromName(row.state)) {
        case SubmissionState.draft:
          drafts++;
        case SubmissionState.queued:
          queued++;
        case SubmissionState.needsAttention:
          attention++;
        default:
          break;
      }
    }
    // A photograph rides no submission, so it is counted separately or not at
    // all — the failure this whole media path keeps re-learning.
    final media = await _db.select(_db.mediaIndexEntries).get();
    final photographs = [
      for (final row in media)
        if (row.kind == kMediaKindPhoto &&
            row.uploadState != MediaUploadState.parked)
          row,
    ].length;

    return UnsentWork(
      drafts: drafts,
      queued: queued,
      needsAttention: attention,
      photographs: photographs,
    );
  }

  /// Signs out, or refuses because something is unsent.
  ///
  /// The check is re-run here rather than trusted from the screen: the worker
  /// reads a dialog, and a sync can land a record in the outbox while they are
  /// reading it. The version that destroys the data has to be the version that
  /// checks.
  Future<SignOutOutcome> signOut() async {
    final unsent = await unsentWork();
    if (!unsent.isEmpty) return SignOutOutcome.refusedUnsentWork;

    // Revoke first, while the token still exists to revoke with — and never let
    // it stop the local half. See [ApiClient.postLogout] for the trade.
    try {
      await _api.postLogout();
    } catch (_) {
      // Offline, or the server refused. The local wipe below is what actually
      // protects this device, and it cannot fail for want of a network.
    }

    await _tokens.clear();
    await _pins.clear();
    // **Before the wipe**, because `wipeAllTables` clears the KV store these
    // live in; doing it after would be writing deletes into an empty table.
    // Listed explicitly anyway so the intent survives a future change to what
    // the wipe covers.
    await _db.kvDelete(AuthRepository.sessionUserKey);
    await _db.kvDelete(AuthRepository.permissionsKey);
    // The one that decides whether the app comes straight back in.
    // `SessionCubit.recompute` tests `isInitialSyncDone` *before* `hasSession`,
    // so a device that kept this flag would resolve to `ready` with no session
    // at all — signed out, and still inside the app.
    await _db.kvDelete(AuthRepository.initialSyncDoneKey);

    await _db.wipeAllTables();
    return SignOutOutcome.signedOut;
  }
}
