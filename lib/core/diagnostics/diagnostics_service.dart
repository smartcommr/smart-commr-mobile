import 'dart:convert';

import '../db/app_database.dart';
import '../network/api_client.dart';
import '../network/api_exception.dart';
import '../services/device_identity_service.dart';
import '../sync/sync_keys.dart';
import 'diag_log.dart';

/// How a "Send diagnostics" attempt ended.
enum DiagnosticsSendResult {
  /// The instance accepted the bundle.
  sent,

  /// No route to the server. The bundle is kept and goes with the next try.
  offline,

  /// This instance has no diagnostics endpoint (see [DiagnosticsService]).
  unsupported,
}

/// Field diagnostics (M-NFR-005, BUILD_PLAN 5.9).
///
/// ## Why this exists at all
///
/// Analytics and crash SDKs are on this project's banned list, and rightly so:
/// they exfiltrate continuously, from handsets holding household-level data
/// about real families, to servers no one in the programme controls. The cost
/// of that ban is that when a phone in Dala silently stops syncing, nobody can
/// see why. This is the replacement — a small local record the **worker
/// chooses** to send, once, when someone asks them to.
///
/// ## The bundle
///
/// Measurements only: event codes, counts, HTTP statuses, cursor freshness,
/// queue depth, the clock skew the server reported. No payloads, no names, no
/// coordinates, no tokens, and no free text. [DiagLog] asserts on the shape
/// that would let content slip in; this class only ever aggregates what is
/// already there.
///
/// ## The endpoint that does not exist yet
///
/// Sync contract v1 has no diagnostics sink — there is no `/sync/diagnostics`,
/// and nothing else in the contract can carry this without polluting a review
/// queue (pushing it as a `tool_code` would land it in a supervisor's list of
/// captures to approve). So this posts to the endpoint mobile needs, and when
/// the instance answers 404 it says so in plain language instead of pretending
/// to have sent it: the log stays on the phone, the worker is told, and the
/// copy button lets them hand it over another way. The day the backend adds the
/// route, this starts working with no client change.
class DiagnosticsService {
  DiagnosticsService(this._api, this._db, this._device, this._diag);

  final ApiClient _api;
  final AppDatabase _db;
  final DeviceIdentityService _device;
  final DiagLog _diag;

  /// The endpoint this client expects. Raised with the backend as the one
  /// addition v1.1 needs for M-NFR-005 to be fully closed.
  static const endpoint = '/api/v1/sync/diagnostics';

  /// Assembles the PII-free bundle. Also the payload behind the copy button,
  /// so what the worker can read is exactly what would be sent — no hidden
  /// second channel.
  Future<Map<String, Object?>> buildBundle({int events = 100}) async {
    final entries = await _diag.recent(limit: events);
    final cursors = await _db.select(_db.syncCursors).get();
    final outbox = await _db.select(_db.outboxEntries).get();
    final skew = await _db.kvGet(SyncKeys.lastClockSkewSeconds);
    final lastPush = await _db.kvGet(SyncKeys.lastPushAt);

    return {
      'device_id': await _device.deviceId(),
      'seq': await _device.currentSeq(),
      'queue_depth': outbox.length,
      'queue_max_attempts':
          outbox.fold<int>(0, (a, r) => r.attemptCount > a ? r.attemptCount : a),
      'last_push_at': lastPush,
      'last_clock_skew_seconds': skew,
      'stream_freshness': {
        for (final row in cursors) row.stream: row.updatedAt.toIso8601String(),
      },
      'events': [
        for (final entry in entries)
          {
            'at': entry.at.toIso8601String(),
            'level': entry.level,
            'event': entry.event,
            if (entry.detailJson != null)
              'detail': jsonDecode(entry.detailJson!),
          },
      ],
    };
  }

  /// User-triggered send. Records the intent durably first, so a worker who
  /// taps it on a dead network does not have to remember to come back.
  Future<DiagnosticsSendResult> send() async {
    await _db.kvPut(SyncKeys.diagnosticsPending, '1');
    final bundle = await buildBundle();

    try {
      await _api.postEnvelope(endpoint, bundle);
      await _db.kvPut(SyncKeys.diagnosticsPending, '0');
      await _diag.info(DiagEvent.diagnosticsSent);
      return DiagnosticsSendResult.sent;
    } on ApiException catch (e) {
      if (e.statusCode == 404 || e.errorCode == 'NOT_FOUND') {
        // The instance predates the diagnostics route. Not a failure the
        // worker can do anything about, and not something to keep retrying.
        await _db.kvPut(SyncKeys.diagnosticsPending, '0');
        await _diag.warn(DiagEvent.diagnosticsSendUnsupported);
        return DiagnosticsSendResult.unsupported;
      }
      return DiagnosticsSendResult.offline;
    }
  }

  /// The bundle as text, for the copy button.
  Future<String> asText() async =>
      const JsonEncoder.withIndent('  ').convert(await buildBundle());
}
