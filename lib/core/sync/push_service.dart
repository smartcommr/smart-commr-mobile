import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';

import '../constants/submission_state.dart';
import '../db/app_database.dart';
import '../diagnostics/diag_log.dart';
import '../network/api_client.dart';
import '../network/api_exception.dart';
import '../services/campaign_crosschecks.dart';
import '../services/device_identity_service.dart';
import 'backoff.dart';
import 'sync_keys.dart';

/// The community-mapping tool; records naming one of its captures wait for it.
const _communityToolCode = 'mob04_community';

/// What one push run did — the numbers the banner and diagnostics report.
class PushReport {
  const PushReport({
    this.batches = 0,
    this.accepted = 0,
    this.duplicates = 0,
    this.rejected = 0,
    this.requeued = 0,
    this.stopped,
  });

  final int batches;
  final int accepted;
  final int duplicates;
  final int rejected;

  /// Records the server refused for a reason the worker cannot act on, left
  /// in the outbox to try again later.
  final int requeued;

  /// Why the drain stopped early, if it did.
  final PushStop? stopped;

  int get sent => accepted + duplicates;
  bool get madeProgress => batches > 0;

  PushReport plus(PushReport other) => PushReport(
        batches: batches + other.batches,
        accepted: accepted + other.accepted,
        duplicates: duplicates + other.duplicates,
        rejected: rejected + other.rejected,
        requeued: requeued + other.requeued,
        stopped: other.stopped ?? stopped,
      );
}

/// Why a drain stopped before the outbox was empty.
enum PushStop {
  /// Nothing eligible: either the outbox is empty or everything in it is
  /// waiting out a backoff.
  nothingEligible,

  /// The network went away mid-drain. Not an error — the ordinary case.
  unreachable,

  /// The session is not usable (expired, or bound to another device). Pushing
  /// again immediately cannot help; a re-login can.
  sessionUnusable,

  /// The server answered with something transient. Backoff is already set.
  serverError,

  /// The server refused records outright and they have been **surfaced to the
  /// worker** — marked needs-attention and removed from the outbox.
  ///
  /// Split from [serverError] because the two ask opposite things of a worker.
  /// `serverError` means "we will try again"; this means "we already stopped
  /// trying, and it is yours now". They shared a value until 2026-08-17, and the
  /// result on a handset was a banner reading "Server busy — will try again"
  /// above a My Work tab reading "1 needs a fix" — two screens on one device
  /// disagreeing about whether the worker had anything to do, with the banner
  /// promising a retry that could not happen because `_rejectWholeBatch` had
  /// already deleted the outbox rows.
  recordsRefused,

  /// TLS refused the instance. Kept apart from [unreachable] because the two
  /// call for opposite things from a worker: one is waiting, the other is
  /// telling somebody. The captures are untouched either way.
  blockedByCertificate,
}

/// The push half of the sync engine (BUILD_PLAN 5.2, M-DATA-001, P-QA-2).
///
/// ## Why this is safe to interrupt
///
/// The dangerous moment in any offline-first app is the gap between "the
/// server committed my records" and "my device knows it did". Kill the process
/// there and a naive client re-sends, producing a duplicate community that a
/// supervisor has to notice and merge — the failure the worker never sees and
/// always pays for.
///
/// The contract closes that gap with a 7-day replay cache keyed on
/// `device_id:batch_no`, and this class holds up its end: the batch number is
/// **written to the outbox rows before the request leaves**. So on the next
/// run, a row still carrying a `batchNo` means "a batch went out and I never
/// learned its fate" — and it is retransmitted under the same key. The server
/// returns the original response byte-for-byte and writes nothing new. Retries
/// are structurally incapable of duplicating; they do not merely tend not to.
///
/// ## Ordering
///
/// Batches are formed in `seq` order — the trusted per-device counter, never
/// `captured_at`, because a field handset's clock is routinely wrong by hours
/// and occasionally by years. The server processes in the same order, so a
/// record that references another (M-DATA-004) resolves as long as its referent
/// has the lower seq.
class PushService {
  PushService(
    this._api,
    this._db,
    this._device,
    this._diag, {
    this.backoff = const Backoff(),
    this.maxRecordsPerBatch = 200,
    this.maxBatchesPerRun = 25,
    this.maxServerRejectRetries = 6,
    DateTime Function()? now,
    Random? random,
  })  : _now = now ?? DateTime.now,
        _random = random ?? Random();

  final ApiClient _api;
  final AppDatabase _db;
  final DeviceIdentityService _device;
  final DiagLog _diag;
  final Backoff backoff;

  /// Contract ceiling (sync-contract §2). The server rejects the whole batch
  /// above it, so this is a hard limit, not a tuning knob.
  final int maxRecordsPerBatch;

  /// Stops a single run from monopolising a metered connection or the
  /// WorkManager execution window. What is left drains on the next trigger.
  final int maxBatchesPerRun;

  /// How many times a record the server refuses *without field-level errors*
  /// is retried before the worker is told about it. Such a rejection is a
  /// server-side gap (typically a schema this instance has not published yet),
  /// not something an edit can fix — but silently retrying forever would hide
  /// a real problem, so it eventually surfaces.
  final int maxServerRejectRetries;

  final DateTime Function() _now;
  final Random _random;

  static const _statusAccepted = 'accepted';
  static const _statusDuplicate = 'duplicate';
  static const _statusRejected = 'rejected';

  /// Client-side reason codes, distinguishable from a reviewer's free-text
  /// `reason_code` because the device wrote them.
  static const reasonCodeIngestRejected = 'device.ingest_rejected';
  static const reasonCodeBatchRejected = 'device.batch_rejected';
  static const reasonCodeServerUnavailable = 'device.server_rejected_repeatedly';

  /// The record names a project this user is not assigned to (contract §7.8).
  ///
  /// Its own code because the worker's next step is different from every other
  /// rejection's: there is nothing to edit and nothing to retry, and the person
  /// who can fix it is whoever manages assignments.
  static const reasonCodeProjectNotAssigned = 'device.project_not_assigned';

  /// Whether a per-record rejection is an assignment refusal.
  ///
  /// Deliberately generous about shape. The batch contract puts a machine code
  /// on the result for some refusals and inside an `errors[]` entry for others,
  /// and this device cannot make the server pick one — so both are checked, and
  /// anything unrecognised falls through to the existing retry path rather than
  /// being guessed at.
  ///
  /// **As of 2026-08-17 this does not fire against the live backend, and the
  /// gap is server-side.** `workflow.services._refuse_out_of_scope` returns
  /// `{"success": false, "message": …, "error_code": "FORBIDDEN"}`, but
  /// `syncapi.services.SyncService._record_result` builds the per-record entry
  /// from `client_uuid / server_id / status / reason / errors` only — it never
  /// copies `error_code`, and `errors` is read from `res["data"]["errors"]`,
  /// which a refusal has no `data` key for. So an assignment refusal arrives
  /// indistinguishable from "this instance has not published the schema", and
  /// takes the retry path below: ~50 minutes of backoff, then a message
  /// blaming the server.
  ///
  /// Nothing on the handset can tell those two apart from the wire, and
  /// matching on the English reason string would be worse than the bug. The
  /// fix is one line in `_record_result` — carry `error_code` through — after
  /// which this reads it and the honest message appears. Kept as written
  /// because it is right for the contract and costs nothing until then.
  static bool _isProjectRefusal(
      Map<String, dynamic> result, List<dynamic> errors) {
    const codes = {'FORBIDDEN', 'PROJECT_NOT_ASSIGNED', 'NO_PROJECT_ASSIGNED'};
    if (codes.contains(result['error_code'])) return true;
    for (final error in errors) {
      if (error is Map && codes.contains(error['code'])) return true;
    }
    return false;
  }

  /// Drains the outbox until it is empty, the network gives up, or the run
  /// budget is spent. Never throws for an ordinary network failure — being
  /// offline is a fact about the world, not an exception.
  Future<PushReport> drain() async {
    var report = const PushReport();
    for (var i = 0; i < maxBatchesPerRun; i++) {
      final batch = await _nextBatch();
      if (batch == null) {
        return report.plus(const PushReport(stopped: PushStop.nothingEligible));
      }
      final outcome = await _sendAndApply(batch);
      report = report.plus(outcome);
      if (outcome.stopped != null) return report;
    }
    return report;
  }

  /// How many captures are waiting, for the banner (all of them, including
  /// those inside a backoff window — the worker's question is "has my work
  /// left the device", not "is it eligible this second").
  Future<int> pendingCount() async {
    final count = _db.outboxEntries.submissionId.count();
    final row = await (_db.selectOnly(_db.outboxEntries)..addColumns([count]))
        .getSingle();
    return row.read(count) ?? 0;
  }

  // ------------------------------------------------------------------ batch --

  /// An in-flight batch takes priority: its fate is unknown, and until it is
  /// resolved nothing behind it may jump the queue (seq ordering is a promise
  /// to the server, not a preference).
  Future<_Batch?> _nextBatch() async {
    final inFlight = await (_db.select(_db.outboxEntries)
          ..where((t) => t.batchNo.isNotNull())
          ..orderBy([(t) => OrderingTerm.asc(t.batchNo)]))
        .get();
    if (inFlight.isNotEmpty) {
      final batchNo = inFlight.first.batchNo!;
      final rows = inFlight.where((r) => r.batchNo == batchNo).toList();
      final records = await _recordsFor(rows.map((r) => r.submissionId));
      if (records.isEmpty) {
        // The submissions vanished under the outbox (a wipe, or a bug). Drop
        // the orphans rather than looping on an empty batch forever.
        await _deleteOutbox(rows.map((r) => r.submissionId));
        return _nextBatch();
      }
      await _diag.info(DiagEvent.pushBatchReplayed, {
        'batch_no': batchNo,
        'records': records.length,
      });
      return _Batch(batchNo: batchNo, rows: rows, records: records, resent: true);
    }

    final now = _now();
    // Eligible = not deferred by backoff. Ordered by the submission's seq,
    // which is why this reads through submissions rather than the outbox.
    final eligible = await (_db.select(_db.outboxEntries).join([
      innerJoin(
        _db.submissions,
        _db.submissions.id.equalsExp(_db.outboxEntries.submissionId),
      ),
    ])
          ..where(_db.outboxEntries.nextAttemptAt.isNull() |
              _db.outboxEntries.nextAttemptAt.isSmallerOrEqualValue(now))
          ..orderBy([OrderingTerm.asc(_db.submissions.seq)]))
        .get();
    final batch = await _heldForCommunity([
      for (final r in eligible)
        (r.readTable(_db.outboxEntries), r.readTable(_db.submissions)),
    ]);
    if (batch.isEmpty) return null;

    final rows = [for (final b in batch) b.$1];
    final submissions = [for (final b in batch) b.$2];

    // Claim the batch number and stamp it on the rows *before* sending, so a
    // process death after the request leaves is recoverable.
    final batchNo = await _nextBatchNo();
    await _db.transaction(() async {
      for (final row in rows) {
        await (_db.update(_db.outboxEntries)
              ..where((t) => t.submissionId.equals(row.submissionId)))
            .write(OutboxEntriesCompanion(batchNo: Value(batchNo)));
      }
    });

    return _Batch(
      batchNo: batchNo,
      rows: rows,
      records: [
        for (final s in submissions)
          _recordFor(s, await _serverCommunityId(s.communityId)),
      ],
      resent: false,
    );
  }

  /// The eligible rows minus any that name a community mapped on this device
  /// whose mob04 the server has not received yet (W-SYS-026 ordering), capped
  /// at [maxRecordsPerBatch].
  ///
  /// The server accepts a record naming a mob04's client_uuid only once it
  /// holds that mob04 — before then the reference dangles and is refused. Seq
  /// order usually guarantees it (the community was mapped first), but a mob04
  /// in backoff, or sent back for a fix, would let its dependents overtake it.
  /// So a dependent goes out only after its mob04 has been accepted, or in the
  /// same batch behind it. Held rows are untouched and reconsidered next run.
  Future<List<(OutboxEntry, Submission)>> _heldForCommunity(
    List<(OutboxEntry, Submission)> eligible,
  ) async {
    final named = {
      for (final e in eligible)
        if (e.$2.communityId != null) e.$2.communityId!,
    };
    final unsent = <String>{};
    if (named.isNotEmpty) {
      final mob04s = await (_db.select(_db.submissions)
            ..where((t) =>
                t.id.isIn(named) &
                t.toolCode.equals(_communityToolCode) &
                t.state.isIn([
                  SubmissionState.draft.name,
                  SubmissionState.queued.name,
                  SubmissionState.needsAttention.name,
                ])))
          .get();
      unsent.addAll(mob04s.map((s) => s.id));
    }
    final included = <String>{};
    final batch = <(OutboxEntry, Submission)>[];
    for (final e in eligible) {
      if (batch.length >= maxRecordsPerBatch) break;
      final community = e.$2.communityId;
      final waiting = community != null &&
          unsent.contains(community) &&
          !included.contains(community);
      if (waiting) continue;
      batch.add(e);
      included.add(e.$2.id);
    }
    return batch;
  }

  Future<int> _nextBatchNo() => _db.transaction(() async {
        final current =
            int.tryParse(await _db.kvGet(SyncKeys.batchCounter) ?? '') ?? 0;
        final next = current + 1;
        await _db.kvPut(SyncKeys.batchCounter, '$next');
        return next;
      });

  Future<List<Map<String, dynamic>>> _recordsFor(
      Iterable<String> submissionIds) async {
    final ids = submissionIds.toList();
    final rows = await (_db.select(_db.submissions)
          ..where((t) => t.id.isIn(ids))
          ..orderBy([(t) => OrderingTerm.asc(t.seq)]))
        .get();
    return [
      for (final row in rows)
        _recordFor(row, await _serverCommunityId(row.communityId)),
    ];
  }

  /// The **server's** id for a community this record points at.
  ///
  /// `Submission.communityId` may hold either id: a community pulled from the
  /// server is keyed by its server id, but one this device mapped is keyed by
  /// the client_uuid it was minted with, and the answer stored in a capture is
  /// frozen at the moment it was picked (`ReferenceRepository.optionsFor`
  /// offers `serverId ?? id`).
  ///
  /// The server resolves a client_uuid too, since W-SYS-026 (sync contract
  /// §7.9): `workflow.resolve_deferred_community` accepts a record naming a
  /// mob04's client_uuid while the community awaits review, and
  /// `backfill_deferred_communities` links it on approval. What it cannot do is
  /// resolve a uuid whose mob04 it has never seen — that is still refused with
  /// `UNKNOWN_REFERENCE` — which is why [_heldForCommunity] keeps a dependent in
  /// the outbox until its community has gone.
  ///
  /// The server id is still preferred when known: it links the record at
  /// ingest instead of on approval.
  ///
  /// Resolved at push time rather than at capture time on purpose: this is the
  /// last moment before the bytes leave, and by then a community captured
  /// earlier in the visit usually *has* a server id — stamped by
  /// `CommunityRepository.upsertFromServer` on the pull that followed its push.
  /// Rewriting the draft instead would edit a worker's stored answer, which
  /// this app does not do.
  ///
  /// Returns the original when there is nothing better to offer: a community
  /// still unsynced has no server id to send, and the refusal that follows is
  /// at least honest and re-sendable once it does.
  Future<String?> _serverCommunityId(String? communityId) async {
    if (communityId == null || communityId.trim().isEmpty) return communityId;
    final row = await (_db.select(_db.communities)
          ..where((t) => t.id.equals(communityId))
          ..limit(1))
        .getSingleOrNull();
    return row?.serverId ?? communityId;
  }

  /// One batch record (sync-contract §2). `captured_at` travels as UTC even
  /// though the server treats it as display-only — a local-time timestamp
  /// without an offset would make the logged clock skew meaningless.
  Map<String, dynamic> _recordFor(Submission s, String? communityId) => {
        'client_uuid': s.id,
        'tool_code': s.toolCode,
        'form_version': s.formVersion,
        'payload': jsonDecode(s.payloadJson),
        'project': _idOrNull(s.projectId),
        // Resolved to the server's id where one is known — see
        // [_serverCommunityId]. The server treats this as a foreign key and
        // does no remapping of its own.
        'community': _idOrNull(communityId),
        'captured_at': s.capturedAt.toUtc().toIso8601String(),
        'seq': s.seq,
      };

  /// A blank reference sent as **null**, never as `''`.
  ///
  /// `project` and `community` are `UUIDField(allow_null=True)` server-side, and
  /// DRF refuses `''` for a UUID — but the refusal is a serializer error, which
  /// fails the **entire batch** with a 400 rather than the one record. So a
  /// single blank field takes every innocent capture riding with it into "Needs
  /// a fix", and none of them are at fault.
  ///
  /// That is not hypothetical. `TrackerRows.communityId` is NOT NULL, so
  /// `PullService._applyTrackerRows` stores `''` for a row the inbox sent
  /// without a community; `TrackerRowRepository.saveDelta` copies it onto the
  /// submission it queues; and from there it is one push away from poisoning a
  /// batch. The sentinel is load-bearing in the mirror and meaningless on the
  /// wire, and this is the boundary between the two.
  ///
  /// Blank only. A non-empty id that is malformed is still sent as-is: nulling
  /// it would file the record against nothing and call that success, which is
  /// worse than a refusal that names the field.
  static String? _idOrNull(String? value) {
    final trimmed = value?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  // ------------------------------------------------------------------- send --

  Future<PushReport> _sendAndApply(_Batch batch) async {
    final deviceId = await _device.deviceId();
    await _diag.info(DiagEvent.pushBatchSent, {
      'batch_no': batch.batchNo,
      'records': batch.records.length,
      'resent': batch.resent,
    });

    try {
      final envelope = await _api.postEnvelope(
        '/api/v1/sync/batch',
        {
          'device_id': deviceId,
          'batch_no': batch.batchNo,
          'records': batch.records,
        },
        // The server keys idempotency off the body's device_id + batch_no;
        // the header states the same key explicitly for proxies and logs.
        headers: {'Idempotency-Key': '$deviceId:${batch.batchNo}'},
      );
      return await _applyResults(
          batch, (envelope.data as Map<String, dynamic>?) ?? const {});
    } on ApiException catch (e) {
      // A transport failure with no response at all is the signature of a dead
      // pooled connection: the radio moved, or a weak link dropped, and the
      // socket Dart kept alive is bound to an interface that is gone. It fails
      // in milliseconds, before any real attempt.
      //
      // Dart retries a stale connection itself for idempotent verbs and
      // deliberately not for POST. Correct in general, wrong here: a batch is
      // idempotent **by contract**, keyed on `device_id + batch_no` against a
      // 7-day replay cache, so re-sending one cannot duplicate. That guarantee
      // is what makes this retry safe, and it is the same guarantee the
      // retransmit path above already leans on.
      //
      // Once, and only on the no-response case. A second failure falls through
      // to the ordinary handler, so a genuinely unreachable server still ends
      // the run in one extra round trip rather than looping.
      if (e.kind == ApiErrorKind.unknown && e.statusCode == null) {
        await _diag.info(DiagEvent.pushConnectionReset, {
          'batch_no': batch.batchNo,
          'cause': e.cause,
        });
        _api.resetConnections();
        try {
          final envelope = await _api.postEnvelope(
            '/api/v1/sync/batch',
            {
              'device_id': deviceId,
              'batch_no': batch.batchNo,
              'records': batch.records,
            },
            headers: {'Idempotency-Key': '$deviceId:${batch.batchNo}'},
          );
          return await _applyResults(
              batch, (envelope.data as Map<String, dynamic>?) ?? const {});
        } on ApiException catch (retried) {
          return _applyFailure(batch, retried);
        }
      }
      return _applyFailure(batch, e);
    }
  }

  Future<PushReport> _applyResults(
    _Batch batch,
    Map<String, dynamic> data,
  ) async {
    final results = (data['results'] as List? ?? const [])
        .cast<Map<String, dynamic>>();
    final idMap = (data['id_map'] as Map?)?.cast<String, dynamic>() ?? const {};
    final skew = (data['clock_skew_seconds'] as num?)?.toDouble();

    var accepted = 0;
    var duplicates = 0;
    var rejected = 0;
    var requeued = 0;

    final byId = {for (final row in batch.rows) row.submissionId: row};
    final now = _now();

    // One transaction: either this batch's results are all applied and its
    // outbox rows are gone, or nothing changed and the retransmit replays.
    await _db.transaction(() async {
      for (final result in results) {
        final clientUuid = result['client_uuid'] as String?;
        if (clientUuid == null) continue;
        final row = byId[clientUuid];
        final status = result['status'] as String?;
        final serverId = result['server_id'] as String?;

        switch (status) {
          case _statusAccepted:
          case _statusDuplicate:
            status == _statusAccepted ? accepted++ : duplicates++;
            await _markSynced(clientUuid, serverId, now);
            if (row != null) await _deleteOutbox([clientUuid]);

          case _statusRejected:
            final errors =
                (result['errors'] as List? ?? const []).cast<dynamic>();
            final reason = (result['reason'] as String? ?? '').trim();

            // An authorisation refusal is terminal, and must not enter the
            // backoff below. The record names a project this user is not
            // assigned to (contract §7.8); waiting changes nothing, and the
            // default backoff would spend roughly fifty minutes across six
            // attempts before giving up and telling the worker *the server*
            // could not take it — which is both untrue and unactionable. Say
            // what happened, once, immediately.
            if (_isProjectRefusal(result, errors)) {
              rejected++;
              await _markNeedsAttention(
                clientUuid,
                reason: reason,
                code: reasonCodeProjectNotAssigned,
                errorsJson: null,
                now: now,
              );
              await _deleteOutbox([clientUuid]);
              continue;
            }

            // A record refused because something it *points at* has not landed
            // yet is not the worker's mistake and is not permanent — it is a
            // capture that arrived ahead of its own dependency.
            //
            // This is the ordinary field sequence, not an edge case: map a
            // community, then assess it in the same visit, offline. Both queue.
            // On reconnect the community is accepted and the assessment naming
            // it is refused, because the reference is still the client uuid the
            // picker had when there was nothing else to offer, and
            // `create_submission` uses that value as a foreign key.
            //
            // Requeued rather than surfaced, and that is what closes the loop
            // without any server change: the next pull brings the Community
            // down, `upsertFromServer` stamps `serverId` on the local row, and
            // [_serverCommunityId] resolves the reference on the following
            // attempt. Bounded by the same ceiling as every other retry, so a
            // dependency that genuinely never arrives still reaches the worker
            // rather than cycling forever.
            final unresolvedReference = errors.any((e) =>
                e is Map && e['code'] == 'UNKNOWN_REFERENCE');

            if (errors.isEmpty || unresolvedReference) {
              // No field-level detail means the payload is not what the
              // server objected to — this instance is missing something (an
              // unpublished schema, most often). The worker cannot fix that
              // by editing, so keep the record and try again later.
              final attempts = (row?.attemptCount ?? 0) + 1;
              if (attempts < maxServerRejectRetries) {
                requeued++;
                await _deferRow(clientUuid, attempts, reason, now);
                continue;
              }
              rejected++;
              await _markNeedsAttention(
                clientUuid,
                reason: reason,
                code: reasonCodeServerUnavailable,
                errorsJson: null,
                now: now,
              );
              await _deleteOutbox([clientUuid]);
              continue;
            }
            rejected++;
            await _reportCrossCheckDivergence(clientUuid, errors);
            await _markNeedsAttention(
              clientUuid,
              reason: reason,
              code: reasonCodeIngestRejected,
              errorsJson: jsonEncode(errors),
              now: now,
            );
            await _deleteOutbox([clientUuid]);
        }
      }

      // A result the device did not ask about is not an error — the response
      // may be a replay of a batch whose rows are already gone. But an outbox
      // row the response never mentioned *is*: leaving it stamped with a
      // spent batch number would replay that batch forever. Release it to be
      // re-formed under a fresh number.
      final answered = results
          .map((r) => r['client_uuid'] as String?)
          .whereType<String>()
          .toSet();
      for (final row in batch.rows) {
        if (answered.contains(row.submissionId)) continue;
        await (_db.update(_db.outboxEntries)
              ..where((t) => t.submissionId.equals(row.submissionId)))
            .write(const OutboxEntriesCompanion(batchNo: Value(null)));
      }

      // The map covers every client_uuid this device ever pushed, so late
      // server ids for earlier batches land here too (M-DATA-004).
      await _applyIdMap(idMap);

      await _db.kvPut(SyncKeys.lastPushAt, now.toIso8601String());
      if (skew != null) {
        await _db.kvPut(SyncKeys.lastClockSkewSeconds, skew.toString());
      }
    });

    await _diag.info(DiagEvent.pushBatchApplied, {
      'batch_no': batch.batchNo,
      'accepted': accepted,
      'duplicate': duplicates,
      'rejected': rejected,
      'requeued': requeued,
    });
    // Warn level, not info: a rejection is the one push outcome a supervisor
    // reading the buffer is actually hunting for.
    if (rejected > 0) {
      await _diag.warn(DiagEvent.pushRecordRejected,
          {'batch_no': batch.batchNo, 'count': rejected});
    }
    if (requeued > 0) {
      await _diag.warn(DiagEvent.pushRecordRequeued,
          {'batch_no': batch.batchNo, 'count': requeued});
    }
    if (skew != null && skew.abs() > 300) {
      // Five minutes out is enough to make a worker's own timeline confusing.
      await _diag.warn(
          DiagEvent.clockSkewObserved, {'skew_seconds': skew.round()});
    }

    return PushReport(
      batches: 1,
      accepted: accepted,
      duplicates: duplicates,
      rejected: rejected,
      requeued: requeued,
    );
  }

  /// The server's id for a record this device already knows by client_uuid.
  ///
  /// **The id_map's values are Submission ids, so they are not written onto the
  /// community mirror.** They used to be, and the mismatch was invisible because
  /// both are UUIDs: `communities.serverId` means *the Community's* id, which
  /// the server does not mint until a supervisor approves the capture. Filling
  /// it with a Submission id made the row unmatchable by `upsertFromServer` and
  /// the community arrived a second time on the next pull.
  ///
  /// A community's real `serverId` is stamped by `upsertFromServer`, which is
  /// the only place that has one — and which also repairs a row wrongly stamped
  /// by an older build, since it matches on `source_submission_id` first.
  Future<void> _applyIdMap(Map<String, dynamic> idMap) async {
    for (final entry in idMap.entries) {
      final serverId = entry.value?.toString();
      if (serverId == null || serverId.isEmpty) continue;
      await (_db.update(_db.submissions)
            ..where((t) =>
                t.id.equals(entry.key) & t.serverId.isNull()))
          .write(SubmissionsCompanion(serverId: Value(serverId)));
    }
  }

  Future<void> _markSynced(String id, String? serverId, DateTime now) async {
    await (_db.update(_db.submissions)..where((t) => t.id.equals(id)))
        .write(SubmissionsCompanion(
      state: Value(SubmissionState.synced.name),
      serverId: serverId == null ? const Value.absent() : Value(serverId),
      attentionReason: const Value(null),
      attentionCode: const Value(null),
      attentionDetailJson: const Value(null),
      updatedAt: Value(now),
    ));
    // Sync state only: `serverId` here is the Submission's, and the community
    // mirror's column means the Community's (see [_applyIdMap]). The chip is
    // what this row needs kept in step; the id it gets from `upsertFromServer`.
    await (_db.update(_db.communities)..where((t) => t.id.equals(id)))
        .write(CommunitiesCompanion(
      syncState: Value(SubmissionState.synced.name),
    ));
  }

  /// Shouts when the server refused a campaign record for a rule **this device
  /// implements and did not raise** (BUILD_PLAN 10.8).
  ///
  /// The seven cross-checks exist twice on purpose — here and in the server's
  /// `crosschecks.py` — so that a worker is told about a broken rule while they
  /// are still standing in the settlement. If a record gets past the device and
  /// the server refuses it on one of those same codes, the two implementations
  /// have drifted, and the cost lands on a field worker who finished a round and
  /// then lost it. That is a bug in `campaign_crosschecks.dart`, not a message to
  /// forward and forget.
  ///
  /// So the divergence is written to the diagnostics buffer at **error** level,
  /// where it reaches the Sync log a supervisor can send in. It deliberately does
  /// not change what the worker sees: the record still becomes needs-attention
  /// carrying the server's own sentence, because that is the most useful thing in
  /// front of them either way.
  ///
  /// Codes only, never paths or values — the buffer takes measurements, not
  /// content (see `DiagLog._sanitize`), and a code is enough to find the rule.
  Future<void> _reportCrossCheckDivergence(
    String clientUuid,
    List<dynamic> errors,
  ) async {
    final serverCodes = <String>{
      for (final e in errors)
        if (e is Map && e['code'] is String) e['code'] as String,
    }.intersection(kCampaignCrossCheckCodes);
    if (serverCodes.isEmpty) return;

    final row = await (_db.select(_db.submissions)
          ..where((t) => t.id.equals(clientUuid))
          ..limit(1))
        .getSingleOrNull();
    if (row == null) return;

    final ours = switch (row.toolCode) {
      'rep07_tally' => checkTally(_decodePayload(row.payloadJson)),
      'rep06_noncompliance' =>
        checkNoncompliance(_decodePayload(row.payloadJson)),
      // Another tool carrying one of these codes would itself be news, so it is
      // reported rather than ignored — with no local verdict to compare.
      _ => const <CrossCheckViolation>[],
    };
    final missed = serverCodes.difference({for (final v in ours) v.code});
    if (missed.isEmpty) return;

    await _diag.error(DiagEvent.crossCheckDivergence, {
      'tool': row.toolCode,
      // Sorted so the same drift reads the same way in two logs.
      'codes': (missed.toList()..sort()).join(','),
      'server_codes': serverCodes.length,
    });
  }

  Map<String, Object?> _decodePayload(String json) {
    try {
      final decoded = jsonDecode(json);
      return decoded is Map ? decoded.cast<String, Object?>() : const {};
    } on Object {
      return const {};
    }
  }

  Future<void> _markNeedsAttention(
    String id, {
    required String reason,
    required String code,
    required String? errorsJson,
    required DateTime now,
  }) async {
    await (_db.update(_db.submissions)..where((t) => t.id.equals(id)))
        .write(SubmissionsCompanion(
      state: Value(SubmissionState.needsAttention.name),
      attentionReason: Value(reason.isEmpty ? null : reason),
      attentionCode: Value(code),
      attentionDetailJson: Value(errorsJson),
      updatedAt: Value(now),
    ));
    await (_db.update(_db.communities)..where((t) => t.id.equals(id)))
        .write(CommunitiesCompanion(
            syncState: Value(SubmissionState.needsAttention.name)));
  }

  /// Puts a row back in the queue behind a backoff, releasing its batch
  /// number so it is re-formed fresh (the spent number's cached response is
  /// the rejection we are declining to accept).
  Future<void> _deferRow(
    String id,
    int attempts,
    String reason,
    DateTime now,
  ) async {
    await (_db.update(_db.outboxEntries)
          ..where((t) => t.submissionId.equals(id)))
        .write(OutboxEntriesCompanion(
      batchNo: const Value(null),
      attemptCount: Value(attempts),
      lastError: Value(reason.isEmpty ? null : reason),
      nextAttemptAt:
          Value(now.add(backoff.delayFor(attempts, random: _random))),
    ));
  }

  Future<void> _deleteOutbox(Iterable<String> ids) =>
      (_db.delete(_db.outboxEntries)
            ..where((t) => t.submissionId.isIn(ids.toList())))
          .go();

  // ---------------------------------------------------------------- failure --

  /// A batch that did not come back with results. The batch number stays on
  /// the rows in every transient case — that is what makes the retry a replay
  /// instead of a second write.
  Future<PushReport> _applyFailure(_Batch batch, ApiException e) async {
    final now = _now();
    final attempts = batch.rows
            .map((r) => r.attemptCount)
            .fold<int>(0, (a, b) => a > b ? a : b) +
        1;

    await _diag.warn(DiagEvent.pushBatchFailed, {
      'batch_no': batch.batchNo,
      'kind': e.kind.name,
      'status': e.statusCode,
      'error_code': e.errorCode,
      // Type names only, and only useful for `unknown` — which is precisely
      // the kind that told three investigations nothing.
      'cause': e.cause,
      'attempt': attempts,
    });

    switch (e.kind) {
      case ApiErrorKind.offline:
      case ApiErrorKind.timeout:
        // The commonest case by far, and not a failure of anything. No
        // backoff: the trigger that brings the app back online will retry,
        // and making a worker who just walked into signal wait 15 s would be
        // perverse. The batch number is kept, so that retry replays.
        await _bumpAttempts(batch, attempts, e, defer: false, now: now);
        return const PushReport(batches: 1, stopped: PushStop.unreachable);

      case ApiErrorKind.certificate:
        // TLS refused the instance, so the bytes never left the handset. The
        // captures are not implicated and **must not be rejected however long
        // it lasts** — an expired certificate over a weekend would otherwise
        // reach the server-error ceiling below and discard perfectly good
        // records for a fault they had no part in.
        //
        // Backoff, unlike offline/timeout above: nothing on this phone or in
        // this field can fix a certificate, so retrying tightly spends battery
        // on handshakes that will fail identically until somebody reissues it.
        await _bumpAttempts(batch, attempts, e, defer: true, now: now);
        return const PushReport(
            batches: 1, stopped: PushStop.blockedByCertificate);

      case ApiErrorKind.sessionExpired:
      case ApiErrorKind.noProjectAssigned:
        // Either the login is dead or this batch's device_id does not match
        // the token's (single-owner capture, M-SYS-005). Hammering cannot fix
        // either; the session flow can. Nothing is marked bad — the captures
        // are fine and stay queued.
        await _bumpAttempts(batch, attempts, e, defer: false, now: now);
        return const PushReport(batches: 1, stopped: PushStop.sessionUnusable);

      case ApiErrorKind.forbidden:
        // Same treatment, with a ceiling — and the ceiling is the point.
        //
        // `sessionUnusable` stops the drain, the batch keeps its number, and
        // `_nextBatch` gives an in-flight batch absolute priority. For an
        // expired session that is exactly right: the next sign-in clears it.
        // For a refusal that is a *property of the batch itself* — a device
        // binding that will never match, a project this user will never hold
        // again — it is a permanent head-of-line block on the whole outbox,
        // with no way out and nothing on screen. That is the same shape as the
        // 2026-07-30 incident recorded under `ApiErrorKind.server` below,
        // arriving through the one branch that had no `maxServerRejectRetries`
        // escape. Now it has one.
        if (attempts >= maxServerRejectRetries) {
          await _rejectWholeBatch(batch, e, now);
          return PushReport(
            batches: 1,
            rejected: batch.rows.length,
            stopped: PushStop.recordsRefused,
          );
        }
        await _bumpAttempts(batch, attempts, e, defer: false, now: now);
        return const PushReport(batches: 1, stopped: PushStop.sessionUnusable);

      case ApiErrorKind.validation:
        // The server refused the *whole* batch as malformed. Retrying the
        // identical bytes cannot succeed, so this must not become an infinite
        // loop over the head of the queue — that would silently stop every
        // later capture from ever syncing. The batch is surfaced instead.
        await _rejectWholeBatch(batch, e, now);
        return PushReport(
          batches: 1,
          rejected: batch.rows.length,
          stopped: PushStop.recordsRefused,
        );

      // An unclassifiable failure that never got an HTTP response is a
      // **transport** failure, and must be treated exactly like being offline:
      // retried forever, never counted against the reject budget, never blamed
      // on the capture.
      //
      // It used to fall into the server branch below, and that is how a real
      // record was lost. From a handset on 2026-08-17:
      //
      //     push_batch_sent   {"batch_no":5,"records":1,"resent":true}
      //     push_batch_failed {"batch_no":5,"kind":"unknown","attempt":6}
      //     push_batch_failed {"batch_no":5,"surfaced":1}
      //
      // No `status`, no `error_code` — the request never reached the server,
      // which the instance's own access log confirms: no failed POST exists
      // there at all. Six attempts of a socket that would not open were counted
      // as six server rejections, and a MOB-09 needs assessment was taken off
      // the outbox and shown to the worker as "This could not be sent" — with
      // no reason, because a transport error carries no message to show.
      //
      // The distinction is the status code and nothing else. `unknown` *with* a
      // response means the server answered something this build does not
      // recognise, which is a server problem and belongs below. `unknown`
      // without one means the bytes never landed, which is weather.
      case ApiErrorKind.unknown when e.statusCode == null:
        await _bumpAttempts(batch, attempts, e, defer: false, now: now);
        return const PushReport(batches: 1, stopped: PushStop.unreachable);

      case ApiErrorKind.server:
      case ApiErrorKind.unknown:
      case ApiErrorKind.invalidCredentials:
      case ApiErrorKind.accountLocked:
        // A 500 on the same bytes, over and over, ends up indistinguishable in
        // effect from the malformed-batch case above — and that reasoning was
        // never carried across to here. The batch keeps its number so the retry
        // replays, and `_nextBatch` gives an in-flight batch **absolute queue
        // priority**, so ONE record the server cannot swallow stops every later
        // capture from ever leaving the device. Observed on a real handset
        // 2026-07-30: batch 1, one record, thirteen attempts, backoff pinned at
        // the 30-minute ceiling, two innocent captures queued behind it
        // indefinitely. From the outside it looks exactly like "sync is broken",
        // which is how it went unexplained for so long.
        //
        // So the ceiling the per-record rejects already use applies here too.
        // Below it, keep replaying: a 500 is usually transient and the retained
        // batch number is what makes the retry safe rather than duplicating.
        // At it, surface those records and let the queue move — one bad record
        // must cost its own delivery, never everyone else's.
        if (attempts >= maxServerRejectRetries) {
          await _rejectWholeBatch(batch, e, now,
              code: reasonCodeServerUnavailable);
          return PushReport(
            batches: 1,
            rejected: batch.rows.length,
            stopped: PushStop.recordsRefused,
          );
        }
        await _bumpAttempts(batch, attempts, e, defer: true, now: now);
        return const PushReport(batches: 1, stopped: PushStop.serverError);
    }
  }

  Future<void> _bumpAttempts(
    _Batch batch,
    int attempts,
    ApiException e, {
    required bool defer,
    required DateTime now,
  }) async {
    final delay = defer ? backoff.delayFor(attempts, random: _random) : null;
    await _db.transaction(() async {
      for (final row in batch.rows) {
        await (_db.update(_db.outboxEntries)
              ..where((t) => t.submissionId.equals(row.submissionId)))
            .write(OutboxEntriesCompanion(
          attemptCount: Value(attempts),
          lastError: Value(e.errorCode ?? e.kind.name),
          nextAttemptAt:
              delay == null ? const Value(null) : Value(now.add(delay)),
        ));
      }
    });
  }

  Future<void> _rejectWholeBatch(
    _Batch batch,
    ApiException e,
    DateTime now, {
    String code = reasonCodeBatchRejected,
  }) async {
    await _db.transaction(() async {
      for (final row in batch.rows) {
        await _markNeedsAttention(
          row.submissionId,
          reason: e.serverMessage ?? '',
          code: code,
          errorsJson: null,
          now: now,
        );
      }
      await _deleteOutbox(batch.rows.map((r) => r.submissionId));
    });
    await _diag.error(DiagEvent.pushBatchFailed, {
      'batch_no': batch.batchNo,
      'error_code': e.errorCode,
      'surfaced': batch.rows.length,
    });
  }
}

class _Batch {
  const _Batch({
    required this.batchNo,
    required this.rows,
    required this.records,
    required this.resent,
  });

  final int batchNo;
  final List<OutboxEntry> rows;
  final List<Map<String, dynamic>> records;

  /// True when this batch is a retransmit of one whose fate was unknown.
  final bool resent;
}
