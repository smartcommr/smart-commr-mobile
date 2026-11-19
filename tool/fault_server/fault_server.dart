import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// The thin fault-injection mock (BUILD_PLAN 2.7, built in Phase 5 where the
/// failure-path integration tests start).
///
/// ## Why this exists, and what it deliberately is not
///
/// The sync engine is developed against the **real backend** (docker-dev), and
/// `test/live/sync_roundtrip_live_test.dart` is the test that proves the design
/// matches the server. This is not a second implementation of that server and
/// must never grow into one — a mock detailed enough to be believed is a mock
/// that drifts, and then the client is verified against a fiction.
///
/// What a real instance cannot do is fail on demand. It will not expire an
/// access token mid-push because a test asked, will not return 500 for exactly
/// one batch, will not hang a socket past the receive timeout, and — the one
/// that matters most — will not order a device wiped without a supervisor
/// actually marking a handset stolen. Those are the paths a field phone
/// actually walks, and they are the paths with no coverage otherwise. So this
/// server implements the contract only as far as it must to be a believable
/// counterparty, and its real content is [Fault].
///
/// ## Two ways to use it
///
///  * **From a test**, in-process: [FaultServer.start] on port 0, point an
///    [ApiClient] at [baseUrl], arm faults with [inject]. No subprocess, no
///    port collisions, no python. See `test/core/fault_paths_test.dart`.
///  * **From a handset**, standalone: `dart run tool/fault_server/main.dart`
///    binds `0.0.0.0` and exposes the same controls over HTTP (`POST /__fault`),
///    so a provisioned device on the LAN can be driven through a failure and
///    watched by hand.
///
/// ## What it does not model
///
/// Device binding (a batch whose `device_id` disagrees with the token claim is
/// `FORBIDDEN`, contract §1) is **not** enforced: tests routinely construct a
/// client with a preset access token and never log in, and rejecting those
/// would make the common case the awkward one. That path is covered by
/// `push_service_test.dart` against a scripted transport, where the assertion
/// is about the client's reaction rather than the server's rule.
enum Fault {
  /// The socket accepts the request and then says nothing. This is what a
  /// congested rural link does, and it is meaningfully different from a
  /// refused connection: dio distinguishes `receiveTimeout` from
  /// `connectionError`, and only the former is reached with a request in
  /// flight and its fate unknown.
  timeout,

  /// `500 INTERNAL_ERROR`. The batch must be deferred behind a backoff with
  /// its idempotency key intact, never surfaced to the worker as their problem.
  serverError,

  /// The next authenticated request is answered `401 UNAUTHORIZED` whatever
  /// token it carried — an access token that expired between two calls, which
  /// is the ordinary case for a device that has been offline for a day.
  /// Consumed once per armed count, so the refresh-and-retry succeeds.
  shortTtlToken,

  /// Every record in the batch comes back `rejected` with a plain-language
  /// reason and an **empty** `errors[]` — the shape the real server uses when
  /// nothing is wrong with the payload and this instance simply has no
  /// published schema for the tool. The device must requeue, not blame.
  unknownSchema,

  /// `/sync/inbox` answers `wipe: true` (contract §3.3, M-SYS-003).
  wipe,

  /// `/sync/reference` omits the `projects` key entirely — a backend older
  /// than contract §7.8. The device must change nothing about its assigned set
  /// and fall back to `GET /projects/`. This is the fault worth arming before
  /// any release, because getting it wrong un-assigns every handset in the
  /// fleet at once and the symptom is blank lists with no error.
  legacyProjects,

  /// `/sync/reference` sends `projects: []` — the user has been removed from
  /// every project. The device must record that as a real, known state, and
  /// must not delete anything it already holds.
  noProjectsAssigned,
}

/// Passed as `times` to arm a fault until it is explicitly cleared.
const int faultAlways = -1;

/// A scriptable stand-in for the sync API, faithful enough to be believed and
/// small enough to stay honest. See [Fault].
class FaultServer {
  FaultServer._(this._server);

  final HttpServer _server;

  /// `METHOD path` for every request that reached the API surface, in order.
  /// The control plane and the reachability probe are excluded — they are
  /// plumbing, and a test asserting "exactly one refresh happened" should not
  /// have to subtract them.
  final List<String> requests = [];

  final Map<Fault, int> _armed = {};

  /// Every `client_uuid` this server has ingested, per device, mapped to the
  /// id it was stored under. The whole map goes out as `id_map` on every batch
  /// response, which is what the contract promises (§2, M-DATA-004).
  final Map<String, Map<String, String>> _stored = {};

  /// `device_id:batch_no` → the response that batch produced. Replayed
  /// verbatim for the life of the process, which is the 7-day cache
  /// compressed to a test's lifetime (P-QA-2).
  final Map<String, Map<String, Object?>> _replay = {};

  /// Requests being held open by [Fault.timeout], so [stop] can let go of them
  /// rather than leaving the test's event loop pinned.
  final List<Timer> _held = [];

  int _serverIdSeq = 0;
  int _tokenSeq = 0;
  String? _access;
  String? _refresh;
  String? _boundDeviceId;

  /// How long [Fault.timeout] holds a request before giving up on it. Longer
  /// than any sane client timeout; the client is expected to walk away first.
  Duration timeoutHold = const Duration(seconds: 60);

  /// Outcomes the next `/sync/inbox` pull will carry. Set by a test that wants
  /// to watch a rejection land in My Work; empty by default.
  List<Map<String, Object?>> inboxOutcomes = [];

  static Future<FaultServer> start({
    int port = 0,
    InternetAddress? host,
  }) async {
    final server = await HttpServer.bind(
      host ?? InternetAddress.loopbackIPv4,
      port,
    );
    final faultServer = FaultServer._(server);
    unawaited(faultServer._serve());
    return faultServer;
  }

  Uri get baseUrl => Uri.parse('http://${_server.address.host}:${_server.port}');
  int get port => _server.port;

  /// Arms [fault] for the next [times] requests it applies to. Arming the same
  /// fault twice replaces the count rather than adding to it — "fail the next
  /// one" is what a test means, and accumulating would make an earlier arming
  /// leak into a later assertion.
  void inject(Fault fault, {int times = 1}) => _armed[fault] = times;

  void clear([Fault? fault]) =>
      fault == null ? _armed.clear() : _armed.remove(fault);

  int callsTo(String key) => requests.where((r) => r == key).length;

  /// Server ids this device's records were stored under, by `client_uuid` —
  /// the ground truth a test needs to claim "exactly n records exist".
  Map<String, String> storedFor(String deviceId) =>
      Map.unmodifiable(_stored[deviceId] ?? const {});

  int get storedCount =>
      _stored.values.fold(0, (total, byUuid) => total + byUuid.length);

  Future<void> stop() async {
    for (final timer in _held) {
      timer.cancel();
    }
    _held.clear();
    await _server.close(force: true);
  }

  // ------------------------------------------------------------- dispatch --

  Future<void> _serve() async {
    await for (final request in _server) {
      // One slow request must not stall the next: a test arming a timeout and
      // then asserting on a second call would deadlock if these were awaited
      // in sequence.
      unawaited(_handle(request).catchError((Object _) {}));
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final path = request.uri.path;
    final key = '${request.method} $path';

    // The body is always drained, even for a fault response. A client that has
    // written a batch and never has it read can see a broken pipe instead of
    // the status we meant to send.
    final body = await _readJson(request);

    if (path.startsWith('/__')) {
      _control(request, path, body);
      return;
    }

    // The reachability probe is answered before anything else and never
    // counted: `NetworkService` calls it on every run, and letting it consume
    // an armed fault would make every test's arithmetic depend on plumbing.
    if (path == '/api/v1/' || path == '/api/v1') {
      _ok(request, {'service': 'fault_server'});
      return;
    }

    requests.add(key);

    if (_consume(Fault.timeout)) {
      _hold(request);
      return;
    }
    if (_consume(Fault.serverError)) {
      _fail(request, 500, 'INTERNAL_ERROR', 'The server hit an internal error.');
      return;
    }

    switch (key) {
      case 'POST /api/v1/auth/token':
        _login(request, body);
        return;
      case 'POST /api/v1/auth/refresh':
        _refreshToken(request);
        return;
    }

    // Everything past here is authenticated (contract: all /sync/* and
    // /projects/* require a bearer).
    if (_consume(Fault.shortTtlToken)) {
      _fail(request, 401, 'UNAUTHORIZED', 'The access token has expired.');
      return;
    }
    if (!_authorised(request)) {
      _fail(request, 401, 'UNAUTHORIZED', 'Authentication credentials missing.');
      return;
    }

    switch (key) {
      case 'POST /api/v1/sync/batch':
        _batch(request, body);
      case 'GET /api/v1/sync/schemas':
        _schemas(request);
      case 'GET /api/v1/sync/reference':
        _reference(request);
      case 'GET /api/v1/sync/inbox':
        _inbox(request);
      case 'GET /api/v1/projects/':
      case 'GET /api/v1/projects':
        _ok(request, _projects);
      default:
        if (RegExp(r'^/api/v1/projects/[^/]+/communities/?$').hasMatch(path)) {
          _ok(request, const <Object?>[]);
          return;
        }
        _fail(request, 404, 'NOT_FOUND', 'No such endpoint on the fault server.');
    }
  }

  /// The control plane, so a handset on the LAN can be driven through a
  /// failure with curl:
  ///
  ///   curl -X POST host:8099/__fault -d '{"fault":"wipe","times":1}'
  ///   curl -X POST host:8099/__reset
  ///   curl host:8099/__state
  void _control(HttpRequest request, String path, Object? body) {
    switch (path) {
      case '/__fault':
        final map = body is Map<String, dynamic> ? body : const {};
        final name = map['fault'] as String?;
        final fault =
            Fault.values.where((f) => f.name == name).cast<Fault?>().firstOrNull;
        if (fault == null) {
          _fail(request, 400, 'VALIDATION_ERROR',
              'Unknown fault "$name". Known: ${Fault.values.map((f) => f.name).join(', ')}.');
          return;
        }
        inject(fault, times: (map['times'] as num?)?.toInt() ?? 1);
        _ok(request, {'armed': fault.name, 'times': _armed[fault]});
      case '/__reset':
        clear();
        requests.clear();
        _ok(request, {'armed': <String>[]});
      case '/__state':
        _ok(request, {
          'armed': {for (final e in _armed.entries) e.key.name: e.value},
          'requests': requests,
          'stored': storedCount,
        });
      default:
        _fail(request, 404, 'NOT_FOUND', 'No such control endpoint.');
    }
  }

  // ----------------------------------------------------------------- auth --

  void _login(HttpRequest request, Object? body) {
    final map = body is Map<String, dynamic> ? body : const {};
    _boundDeviceId = map['device_id'] as String?;
    final refresh = 'refresh-${++_tokenSeq}';
    _refresh = refresh;
    _access = 'access-$_tokenSeq';
    _setRefreshCookie(request, refresh);
    _ok(request, {
      'access': _access,
      'user': {'id': 'user-1', 'email': map['email'], 'full_name': 'Fault Tester'},
      'permissions': <String>[],
    });
  }

  void _refreshToken(HttpRequest request) {
    final presented = _cookieValue(request, 'commr_refresh');
    if (_refresh != null && presented != _refresh) {
      _fail(request, 401, 'UNAUTHORIZED', 'The refresh token is not valid.');
      return;
    }
    final rotated = 'refresh-${++_tokenSeq}';
    _refresh = rotated;
    _access = 'access-$_tokenSeq';
    _setRefreshCookie(request, rotated);
    _ok(request, {'access': _access});
  }

  /// A bearer is required, but which one is only checked once a login has
  /// happened. Tests that preset `access` on a [TokenStore] and never call
  /// `/auth/token` are the norm, and failing them would say nothing true.
  bool _authorised(HttpRequest request) {
    final header = request.headers.value(HttpHeaders.authorizationHeader);
    if (header == null || !header.startsWith('Bearer ')) return false;
    if (_access == null) return true;
    return header.substring('Bearer '.length) == _access;
  }

  void _setRefreshCookie(HttpRequest request, String value) =>
      request.response.headers.add(
        HttpHeaders.setCookieHeader,
        'commr_refresh=$value; Path=/api/v1/auth; HttpOnly',
      );

  String? _cookieValue(HttpRequest request, String name) {
    final headers =
        request.headers[HttpHeaders.cookieHeader] ?? const <String>[];
    for (final raw in headers) {
      for (final pair in raw.split(';')) {
        final parts = pair.trim().split('=');
        if (parts.length == 2 && parts.first == name) return parts.last;
      }
    }
    return null;
  }

  // ---------------------------------------------------------------- batch --

  void _batch(HttpRequest request, Object? body) {
    final map = body is Map<String, dynamic> ? body : const <String, dynamic>{};
    final deviceId = map['device_id'] as String? ?? _boundDeviceId ?? 'unknown';
    final batchNo = (map['batch_no'] as num?)?.toInt() ?? 0;
    final records =
        (map['records'] as List? ?? const []).cast<Map<String, dynamic>>();

    if (records.length > 200) {
      _fail(request, 400, 'VALIDATION_ERROR',
          'A batch carries at most 200 records.');
      return;
    }

    // The replay cache, and the reason a retry cannot duplicate. Returned as
    // the same map it was stored as, so the bytes match too — which the real
    // server cannot manage through a jsonb round trip, and which is therefore
    // a stronger guarantee than a client should ever depend on.
    final replayKey = '$deviceId:$batchNo';
    final cached = _replay[replayKey];
    if (cached != null) {
      _ok(request, cached, message: 'Replayed.');
      return;
    }

    final held = _stored.putIfAbsent(deviceId, () => {});
    final unknownSchema = _consume(Fault.unknownSchema);
    final results = <Map<String, Object?>>[];

    // Seq order, as the server processes them — a record referencing another
    // by client_uuid resolves only if its referent was stored first.
    final ordered = [...records]..sort((a, b) =>
        ((a['seq'] as num?)?.toInt() ?? 0)
            .compareTo((b['seq'] as num?)?.toInt() ?? 0));

    for (final record in ordered) {
      final clientUuid = record['client_uuid'] as String? ?? '';
      if (unknownSchema) {
        results.add({
          'client_uuid': clientUuid,
          'server_id': null,
          'status': 'rejected',
          'reason': 'No published schema for ${record['tool_code']} '
              'v${record['form_version']}.',
          'errors': const <Object?>[],
        });
        continue;
      }
      final existing = held[clientUuid];
      final serverId =
          existing ?? 'server-${(++_serverIdSeq).toString().padLeft(4, '0')}';
      held[clientUuid] = serverId;
      results.add({
        'client_uuid': clientUuid,
        'server_id': serverId,
        'status': existing == null ? 'accepted' : 'duplicate',
        'reason': '',
        'errors': const <Object?>[],
      });
    }

    final receivedAt = DateTime.now().toUtc();
    final data = <String, Object?>{
      'batch_no': batchNo,
      'received_at': receivedAt.toIso8601String(),
      'results': results,
      'id_map': Map<String, String>.from(held),
      'clock_skew_seconds': _skew(receivedAt, ordered),
    };
    // A rejected batch is cached too: the contract keys the cache on
    // (device_id, batch_no) with no exception for the verdict, and the client
    // releases the batch number rather than replaying a refusal.
    _replay[replayKey] = data;
    _ok(request, data);
  }

  double _skew(DateTime receivedAt, List<Map<String, dynamic>> records) {
    DateTime? latest;
    for (final record in records) {
      final captured = DateTime.tryParse(record['captured_at'] as String? ?? '');
      if (captured == null) continue;
      if (latest == null || captured.isAfter(latest)) latest = captured;
    }
    if (latest == null) return 0;
    return receivedAt.difference(latest).inMilliseconds / 1000.0;
  }

  // ---------------------------------------------------------------- pulls --

  /// One page, then quiescence. A cursor'd stream that never empties spins a
  /// handset flat, and `PullService` pages until a page comes back empty.
  void _schemas(HttpRequest request) {
    final cursor = request.uri.queryParameters['cursor'];
    if (cursor == _schemaCursor) {
      _ok(request, {'items': const <Object?>[], 'next_cursor': _schemaCursor});
      return;
    }
    _ok(request, {
      'items': [
        {
          'id': 'schema-1',
          'code': 'fault01_probe',
          'version': 1,
          'title': 'Fault server probe',
          'category': 'test',
          'document': _probeDocument,
          'published': true,
          'published_at': '2026-07-27T00:00:00Z',
          'updated_at': '2026-07-27T00:00:00Z',
        },
      ],
      'next_cursor': _schemaCursor,
    });
  }

  void _reference(HttpRequest request) {
    final cursor = request.uri.queryParameters['cursor'];
    // Assembled rather than inlined, because the interesting distinction is
    // between a body that *lacks* the key and one that carries an empty list —
    // identical to a careless reader, opposite in meaning (contract §7.8).
    final body = <String, Object?>{
      'items': cursor == _referenceCursor ? const <Object?>[] : _referenceItems,
      'tombstones': const <Object?>[],
      'scoring_weights': const <Object?>[],
      'next_cursor': _referenceCursor,
    };
    if (_consume(Fault.legacyProjects)) {
      // Key absent. Nothing added.
    } else if (_consume(Fault.noProjectsAssigned)) {
      body['projects'] = const <Object?>[];
    } else {
      body['projects'] = _projects;
    }
    _ok(request, body);
  }

  void _inbox(HttpRequest request) => _ok(request, {
        'outcomes': inboxOutcomes,
        'wipe': _consume(Fault.wipe),
        'dip_schedule': const <Object?>[],
        'next_cursor': 'inbox-v1-${inboxOutcomes.length}',
      });

  static const _schemaCursor = 'schemas-v1';
  static const _referenceCursor = 'reference-v1';

  static const _projects = [
    {'id': 'project-1', 'name': 'Fault Server Project', 'status': 'active'},
  ];

  static const _referenceItems = [
    {'kind': 'state', 'id': 'state-1', 'code': 'KN', 'name_en': 'Kano', 'name_ha': 'Kano'},
    {
      'kind': 'lga',
      'id': 'lga-1',
      'code': 'KN-RANO',
      'state': 'state-1',
      'name_en': 'Rano',
      'name_ha': 'Rano',
    },
    {
      'kind': 'ward',
      'id': 'ward-1',
      'code': 'KN-RANO-01',
      'lga': 'lga-1',
      'name_en': 'Rano Central',
      'name_ha': 'Rano Central',
    },
  ];

  /// A minimal but genuine `rendering-v1` document, so a handset pointed at
  /// this server has something it can actually open rather than the refusal
  /// screen an unknown contract id earns (contract §2).
  static const _probeDocument = {
    r'$schema': 'https://json-schema.org/draft/2020-12/schema',
    'type': 'object',
    'additionalProperties': true,
    'properties': {
      'note': {'type': 'string', 'minLength': 1},
    },
    'required': ['note'],
    'render': {
      'contract': 'rendering-v1',
      'mode': 'form',
      'hidden': <String>[],
      'sections': [
        {
          'fields': [
            {
              'id': 'note',
              'label': {'en': 'Note', 'ha': ''},
              'widget': 'text',
            },
          ],
        },
      ],
    },
  };

  // ----------------------------------------------------------- primitives --

  bool _consume(Fault fault) {
    final left = _armed[fault];
    if (left == null || left == 0) return false;
    if (left == faultAlways) return true;
    final next = left - 1;
    next <= 0 ? _armed.remove(fault) : _armed[fault] = next;
    return true;
  }

  /// Accepts the request and then says nothing, until the client gives up or
  /// [stop] does. The response is closed rather than abandoned so the socket
  /// is not left half-open for the duration of a test run.
  void _hold(HttpRequest request) {
    late final Timer timer;
    timer = Timer(timeoutHold, () {
      _held.remove(timer);
      try {
        request.response.statusCode = 504;
        request.response.close().ignore();
      } on Object {
        // The client walked away first, which is the point of this fault.
      }
    });
    _held.add(timer);
  }

  Future<Object?> _readJson(HttpRequest request) async {
    try {
      final raw = await utf8.decoder.bind(request).join();
      if (raw.isEmpty) return null;
      return jsonDecode(raw);
    } on Object {
      return null;
    }
  }

  void _ok(HttpRequest request, Object? data, {String message = 'OK'}) => _send(
        request,
        200,
        {'status': true, 'message': message, 'data': data},
      );

  void _fail(HttpRequest request, int status, String errorCode, String message) =>
      _send(request, status, {
        'status': false,
        'message': message,
        'data': null,
        'error_code': errorCode,
      });

  void _send(HttpRequest request, int status, Map<String, Object?> envelope) {
    try {
      request.response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(envelope));
      request.response.close().ignore();
    } on Object {
      // A client that hung up mid-response is not this server's problem.
    }
  }
}
