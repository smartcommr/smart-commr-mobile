import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/features/capture/data/draft_repository.dart';

/// On-device persistence for a queued capture (AC-M-SYS-020-A, part one).
///
/// This is the layer the in-memory unit tests cannot reach: the **real**
/// SQLCipher database, opened by the real composition root, on a real device.
/// Phase 1 shipped a bug that lived exactly here — the encryption library was
/// overridden in the UI isolate while drift opened the file in a background
/// one — and no unit test could have caught it.
///
/// What it proves: a submission queued through [DraftRepository] is on disk
/// and readable after the database is closed and opened again from scratch,
/// key and all.
///
/// Process death (force-kill, reboot) is the other half of the criterion and
/// lives in `tool/durability/run.sh`: Flutter's test runners uninstall the app
/// when a run ends, so a scenario that must survive a *kill* cannot span two
/// of their runs. The shell harness keeps the app installed and drives it.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a queued capture survives closing and reopening the database',
      (tester) async {
    final marker = 'durability-${DateTime.now().microsecondsSinceEpoch}';

    await configureDependencies();
    final drafts = getIt<DraftRepository>();

    final draft = await drafts.resumeOrCreate(
      toolCode: 'durability_probe',
      formVersion: 1,
    );
    await drafts.savePayload(draft.id, {'marker': marker});
    await drafts.submit(draft.id);
    debugPrint('DURABILITY_SUBMISSION_ID=${draft.id}');

    // Close the database the app is using, then open the file again the way a
    // cold start does — new connection, key re-read from the keystore.
    await getIt<AppDatabase>().close();
    final reopened = AppDatabase.open();
    addTearDown(reopened.close);

    final queued = await (reopened.select(reopened.submissions)
          ..where((t) => t.state.equals(SubmissionState.queued.name)))
        .get();
    final survivor =
        queued.where((s) => s.payloadJson.contains(marker)).toList();
    expect(survivor, hasLength(1),
        reason: 'the queued capture is not on disk after a reopen');
    expect(survivor.single.seq, greaterThan(0),
        reason: 'the push-order seq must be stamped and durable');

    final outbox = await (reopened.select(reopened.outboxEntries)
          ..where((t) => t.submissionId.equals(survivor.single.id)))
        .get();
    expect(outbox, hasLength(1),
        reason: 'the outbox row must survive with its submission');

    // Leave the device as we found it: the probe is not real field data.
    await (reopened.delete(reopened.submissions)
          ..where((t) => t.toolCode.equals('durability_probe')))
        .go();
    debugPrint('DURABILITY_VERIFIED=${survivor.single.id}');
  });
}
