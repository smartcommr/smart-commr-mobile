# Fault server

A thin fault-injection mock of the sync API (BUILD_PLAN 2.7, built in Phase 5
where the failure-path integration tests start).

## What it is for

The sync engine is developed against the **real backend** — docker-dev in
`~/Desktop/projects/personal/smart_comm-r`, whose contract is frozen in
`docs/sync-contract-v1.md`. `test/live/sync_roundtrip_live_test.dart` is the
test that proves the client's design matches that server, and nothing here
replaces it.

What a real instance will not do is fail on demand. It will not expire an
access token mid-push because a test asked, will not return 500 for exactly one
batch, will not hang a socket past the receive timeout, and — the one that
matters most — will not order a device wiped without a supervisor actually
marking a handset stolen. Those are paths a field phone walks routinely and
that have no other end-to-end coverage.

So this server implements the contract only as far as it must to be a
believable counterparty. Its real content is the fault list.

**It is not a second backend, and must not grow into one.** A mock detailed
enough to be believed is a mock that drifts, and then the client is being
verified against a fiction. When the happy path here stops resembling the
contract, the fix is to this server, not to the client.

## Faults

| Fault            | What the server does                                            | What the client must do                                        |
|------------------|-----------------------------------------------------------------|----------------------------------------------------------------|
| `timeout`        | Accepts the request, then says nothing                           | Classify as a timeout (not "no route"), keep the batch number   |
| `serverError`    | `500 INTERNAL_ERROR`                                             | Defer behind a backoff, keep the key, blame nobody              |
| `shortTtlToken`  | Answers the next authenticated call `401 UNAUTHORIZED`           | Refresh once, retry once, worker never finds out                |
| `unknownSchema`  | Every record `rejected`, plain reason, **empty** `errors[]`      | Requeue — an edit cannot fix a missing schema                   |
| `wipe`           | `/sync/inbox` answers `wipe: true`                               | Destroy key, DB, tokens, PIN; show the notice (M-SYS-003)       |

Each is armed for a number of applicable requests, so "fail once, then behave"
is the default and the retry path is what gets observed.

## From a test (the usual way)

In-process, no subprocess, no port collisions — so it runs in CI, on a laptop,
offline. See `test/core/fault_paths_test.dart`.

```dart
final server = await FaultServer.start();          // port 0
addTearDown(server.stop);
final api = ApiClient(tokens, baseUrl: server.baseUrl.toString());

server.inject(Fault.serverError);                  // once
final report = await push.drain();
expect(report.stopped, PushStop.serverError);
expect(server.callsTo('POST /api/v1/sync/batch'), 1);
```

Useful handles: `requests` (every `METHOD path` that reached the API surface,
in order), `callsTo(key)`, `storedCount`, `storedFor(deviceId)`, and
`inboxOutcomes` for scripting review outcomes into `/sync/inbox`.

The reachability probe (`GET /api/v1/`) is answered before anything else and is
neither recorded nor allowed to consume an armed fault — `NetworkService` calls
it on every run, and letting plumbing eat a fault would make every test's
arithmetic depend on it.

## From a handset

Point a provisioned device at it and drive the failure by hand:

```bash
dart run tool/fault_server/main.dart                       # 0.0.0.0:8099
dart run tool/fault_server/main.dart --port 9000 --fault wipe
dart run tool/fault_server/main.dart --fault serverError:3 --fault timeout:1
```

Then set the instance URL in the app's server-setup screen (use the Mac's LAN
address — `10.0.2.2` from an emulator reaches a *host* process, which is what
this is), and arm faults over the control plane:

```bash
curl -X POST http://<lan-ip>:8099/__fault -H 'Content-Type: application/json' \
     -d '{"fault":"wipe","times":1}'
curl http://<lan-ip>:8099/__state
curl -X POST http://<lan-ip>:8099/__reset
```

`--fault name:0` arms until cleared.

The server publishes one renderable tool (`fault01_probe`, a single text field
on `rendering-v1`) and one project, so a device pointed at it can complete a
capture and watch it fail on the way out rather than getting stuck at an empty
capture grid.

## What it does not model

Device binding — a batch whose body `device_id` disagrees with the token claim
is `FORBIDDEN` (contract §1, M-SYS-005) — is deliberately **not** enforced.
Tests routinely construct a client with a preset access token and never log in,
and rejecting those would make the common case the awkward one. That path is
covered in `push_service_test.dart` against a scripted transport, where the
claim under test is the client's reaction rather than the server's rule.

Replay is byte-identical here, which is *stronger* than the real server manages
— its cache is a `jsonb` column and Postgres does not preserve key order
through one. The live test settles for value-identical and says why; this one
can check P-QA-2 as the contract words it.
