import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/security/pin_service.dart';
import '../../../env/build_config.dart';
import '../data/auth_repository.dart';
import '../data/server_config.dart';

/// Where the device is in its provisioning life (FR-M-001/002).
///
/// The stages gate the router. Crucial property (AC-M-SYS-004-A): once
/// [SessionStage.ready] is reached — initial sync done — the device NEVER
/// regresses to a login wall. An expired session on an established device
/// is sync-banner information, not a gate; daily unlock is the local PIN.
enum SessionStage {
  /// Still reading durable state at startup.
  unknown,

  /// No Platform instance configured (generic build, first run).
  needsServer,

  /// First run: online sign-in + device binding required.
  needsLogin,

  /// Signed in but no app-lock PIN yet.
  needsPin,

  /// Reference + schema streams haven't completed once.
  needsInitialSync,

  ready,

  /// A supervisor wiped this device and the wipe has been carried out
  /// (M-SYS-003). The one stage that *is* a deliberate regression from
  /// [ready] — everything else about the "never send an established device
  /// back to a login wall" rule still holds. Terminal for this process: the
  /// screen's only action closes the app, and the next launch comes up as a
  /// fresh install.
  wiped,
}

class SessionState extends Equatable {
  const SessionState({
    this.stage = SessionStage.unknown,
    this.busy = false,
    this.error,
    this.permissions = const {},
  });

  final SessionStage stage;

  /// Permission codes the Platform granted this session, read from the
  /// encrypted KV store at startup so role gating survives offline
  /// (M-MOB02-010: the screening wizard is a supervisor's tool).
  ///
  /// Empty means "not known yet", never "denied" — see [mayScreen].
  final Set<String> permissions;

  /// Whether this session may run a supervisor-only capture tool.
  ///
  /// `review_submissions` is the marker, and it is a proxy rather than a
  /// purpose-built permission: the catalogue has no "screen mobilizers" code,
  /// and server-side every mobilization capture is gated by
  /// `edit_community_mapping`, which a field worker holds too. So the device
  /// uses the nearest honest signal and **fails open on silence** — an unknown
  /// permission set leaves the tool reachable, because hiding a tool from
  /// somebody the server would accept a record from is the worse mistake, and
  /// the server gates the record itself either way.
  bool get mayScreen =>
      permissions.isEmpty || permissions.contains(reviewPermission);

  static const reviewPermission = 'review_submissions';

  /// A login attempt is in flight.
  final bool busy;

  /// Last login failure, for the login screen to localize.
  final ApiErrorKind? error;

  SessionState copyWith({
    SessionStage? stage,
    bool? busy,
    ApiErrorKind? error,
    bool clearError = false,
    Set<String>? permissions,
  }) =>
      SessionState(
        stage: stage ?? this.stage,
        busy: busy ?? this.busy,
        error: clearError ? null : error ?? this.error,
        permissions: permissions ?? this.permissions,
      );

  @override
  List<Object?> get props => [stage, busy, error, permissions];
}

class SessionCubit extends Cubit<SessionState> {
  SessionCubit(this._auth, this._server, this._pins, {this.onServerChanged})
      : super(const SessionState());

  final AuthRepository _auth;
  final ServerConfig _server;
  final PinService _pins;

  /// DI hook: points the ApiClient at the newly configured instance.
  final void Function(String url)? onServerChanged;

  bool _heldLaunchScreen = false;

  /// Derives the stage from durable facts. Called at startup and after
  /// every step completes (login, PIN setup, initial sync).
  Future<void> recompute() async {
    // A wipe is final for this process. Nothing may compute its way back out
    // of it — least of all a stale durable fact the wipe has not reached yet.
    if (state.stage == SessionStage.wiped) return;
    // Developer affordance, off unless a build asks for it: hold the launch
    // screen so somebody can actually look at it. Applied once, and only to the
    // startup resolve — every later `recompute()` (after login, after PIN setup)
    // must stay immediate, or the delay turns into a tax on every step of
    // provisioning. See BuildConfig.splashHoldMs for why this exists at all.
    if (!_heldLaunchScreen) {
      _heldLaunchScreen = true;
      if (BuildConfig.splashHoldMs > 0) {
        await Future<void>.delayed(
            const Duration(milliseconds: BuildConfig.splashHoldMs));
      }
    }
    // Re-read every time: the set changes at login, and a device whose roles
    // were edited server-side picks the change up on the next sign-in.
    emit(state.copyWith(permissions: await _auth.permissions()));
    if (!_server.isConfigured) {
      emit(state.copyWith(stage: SessionStage.needsServer));
      return;
    }
    if (await _auth.isInitialSyncDone()) {
      emit(state.copyWith(stage: SessionStage.ready));
      return;
    }
    if (!await _auth.hasSession()) {
      emit(state.copyWith(stage: SessionStage.needsLogin));
      return;
    }
    if (!await _pins.isSet()) {
      emit(state.copyWith(stage: SessionStage.needsPin));
      return;
    }
    emit(state.copyWith(stage: SessionStage.needsInitialSync));
  }

  Future<void> setServer(String normalizedUrl) async {
    await _server.setInstanceUrl(normalizedUrl);
    onServerChanged?.call(normalizedUrl);
    await recompute();
  }

  Future<void> login(String email, String password) async {
    emit(state.copyWith(busy: true, clearError: true));
    try {
      await _auth.login(email: email, password: password);
      emit(state.copyWith(busy: false));
      await recompute();
    } on ApiException catch (e) {
      emit(state.copyWith(busy: false, error: e.kind));
    } catch (_) {
      emit(state.copyWith(busy: false, error: ApiErrorKind.unknown));
    }
  }

  Future<void> markInitialSyncDone() async {
    await _auth.markInitialSyncDone();
    await recompute();
  }

  /// Called by the sync engine once a remote wipe has been carried out.
  void markWiped() => emit(state.copyWith(stage: SessionStage.wiped));
}
