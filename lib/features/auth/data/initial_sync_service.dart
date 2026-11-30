import '../../../core/sync/pull_service.dart';
import '../../../core/sync/sync_keys.dart';

/// First-run sync gate (FR-M-001 alt flows, BUILD_PLAN 2.5): the schema and
/// reference streams must complete once — plus the project list and the
/// communities mirror — before Home unlocks. Each stream's cursor advances
/// atomically with its applied data, so an interrupted first run resumes
/// instead of restarting.
///
/// Since Phase 5 this is a **thin facade over [PullService]**: the apply logic
/// moved into the sync engine, where it belongs, and the gate kept only what
/// is specific to it — the per-stream call sites the progress list ticks off,
/// one at a time, so the screen can name what it is waiting for. Two callers
/// with two copies of "how to apply a reference snapshot" was the failure mode
/// worth designing out; the gate is now provably running the same code the
/// background engine runs.
class InitialSyncService {
  InitialSyncService(this._pull);

  final PullService _pull;

  /// Kept for callers that reference the stream names.
  static final schemasStream = PullStream.schemas.name;
  static final referenceStream = PullStream.reference.name;

  /// Every first-run stream, in order, each tagged so the gate screen can
  /// name what it is waiting for.
  ///
  /// **This list is the single definition of the first run**, and it is a list
  /// rather than four method calls because of a bug found on hardware on
  /// 2026-07-28: the gate screen drove the streams itself and its copy of the
  /// sequence had only three of the four. `pullCommunities` was in `run()`
  /// below, `run()` was called by nothing, and a freshly provisioned handset
  /// therefore reached the capture grid with an **empty community mirror** —
  /// so the community picker in all seven tools that ask for one was blank
  /// until the app happened to be relaunched and a background sync filled it
  /// in. Exactly the defect Phase 4.7 existed to fix, reintroduced through a
  /// second copy of the same knowledge.
  ///
  /// The screen now renders from this list, so a stream added here cannot be
  /// forgotten there.
  ///
  /// The inbox is deliberately absent: a first run has nothing pushed yet, so
  /// there are no outcomes to collect, and making the gate depend on another
  /// round trip would only add a way for it to fail.
  ///
  /// **The organisation profile (11.5) is deliberately absent for the same
  /// reason, and this note exists because its absence started as an oversight.**
  /// `pullOrgProfile` was added to `PullService.pullAll()` and not here, so a
  /// freshly provisioned handset opened Settings → Your organization and read
  /// "Not received yet" — found on a clean provision, which is the only way to
  /// find it, because the next background sync repairs it (verified: the profile
  /// and its logo arrived on the following run). That is the Phase 6 shape
  /// exactly, the one this docstring already warns about.
  ///
  /// Kept out on the merits rather than fixed by adding a fifth step: **no
  /// capture depends on it.** Every tool works without it, the screen's empty
  /// state says in as many words that the details arrive on the next sync, and
  /// first run is already the slowest and most failure-prone moment in the app's
  /// life — a round trip for the organisation's letterhead is exactly the kind of
  /// thing that should not be able to block a worker from reaching Home.
  ///
  /// So: adding it here would be wrong, not merely unnecessary. Anybody tempted
  /// to "complete" this list should read that sentence first.
  ///
  /// The `projects` step stays on the list even though a current backend makes
  /// it a no-op: `pullReference` above now carries the assigned set (contract
  /// §7.8) and `pullProjects` skips itself once it has. Removing the step would
  /// mean removing an [InitialSyncStage] member, its exhaustive switch in
  /// `sync_gate_screen._labelFor` and its l10n key — for a saving of nothing —
  /// and would strand the legacy path, which still needs this to be the only
  /// place project names arrive on first run.
  List<InitialSyncStep> get steps => [
        InitialSyncStep(InitialSyncStage.schemas, pullSchemas),
        InitialSyncStep(InitialSyncStage.reference, pullReference),
        InitialSyncStep(InitialSyncStage.projects, pullProjects),
        InitialSyncStep(InitialSyncStage.communities, pullCommunities),
      ];

  /// Runs every first-run stream to completion. Throws on failure (the gate
  /// screen retries); finished streams are skipped on retry thanks to their
  /// cursors.
  Future<void> run() async {
    for (final step in steps) {
      await step.run();
    }
  }

  Future<void> pullSchemas() => _pull.pullSchemas();

  /// Settlements are part of "Places and option lists" to the worker, so they
  /// drain inside this step rather than adding a fifth one to the gate.
  Future<void> pullReference() async {
    await _pull.pullReference();
    await _pull.pullSettlements();
  }

  Future<void> pullProjects() => _pull.pullProjects();

  Future<void> pullCommunities() => _pull.pullCommunities();
}

/// What the gate is fetching, for the progress list. The stage is an enum and
/// not a string so a new stream cannot ship without a label.
enum InitialSyncStage { schemas, reference, projects, communities }

class InitialSyncStep {
  const InitialSyncStep(this.stage, this.run);

  final InitialSyncStage stage;
  final Future<void> Function() run;
}
