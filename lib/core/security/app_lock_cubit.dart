import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'pin_service.dart';
import 'secret_store.dart';

/// App-lock state machine (M-SYS-002/004).
///
/// Armed when a PIN exists. Locks on: launch, idle timeout, or returning
/// from a long background stay. Unlock is PIN or (opt-in) biometric —
/// entirely local, so an expired server token can never lock a worker out
/// of capture (AC-M-SYS-004-A). The gate widget feeds pointer/lifecycle
/// events in; this cubit owns the clocks.
class AppLockState extends Equatable {
  const AppLockState({
    required this.enabled,
    required this.locked,
    this.biometricEnabled = false,
    this.failedAttempt = false,
  });

  const AppLockState.disarmed()
      : this(enabled: false, locked: false);

  final bool enabled;
  final bool locked;
  final bool biometricEnabled;

  /// Set after a wrong PIN so the lock screen can show a plain-language
  /// message; cleared on the next attempt.
  final bool failedAttempt;

  AppLockState copyWith({
    bool? enabled,
    bool? locked,
    bool? biometricEnabled,
    bool? failedAttempt,
  }) =>
      AppLockState(
        enabled: enabled ?? this.enabled,
        locked: locked ?? this.locked,
        biometricEnabled: biometricEnabled ?? this.biometricEnabled,
        failedAttempt: failedAttempt ?? this.failedAttempt,
      );

  @override
  List<Object> get props => [enabled, locked, biometricEnabled, failedAttempt];
}

class AppLockCubit extends Cubit<AppLockState> {
  AppLockCubit(
    this._pinService,
    this._secrets, {
    this.idleTimeout = const Duration(minutes: 5),
    this.backgroundThreshold = const Duration(minutes: 1),
    this.onPinVerified,
  }) : super(const AppLockState.disarmed());

  final PinService _pinService;
  final SecretStore _secrets;
  final Duration idleTimeout;
  final Duration backgroundThreshold;

  /// Fires (fire-and-forget) whenever the user has just proven the PIN —
  /// setup or unlock. DI wires this to SessionVault: derive the KEK,
  /// restore keystore-lost secrets, refresh the encrypted backup
  /// (BUILD_PLAN 2.3). The PIN itself is never retained.
  final Future<void> Function(String pin)? onPinVerified;

  static const _biometricKey = 'app_lock_biometric_enabled';

  Timer? _idleTimer;
  DateTime? _backgroundedAt;

  /// Call once at startup: armed installs open locked.
  Future<void> init() async {
    final enabled = await _pinService.isSet();
    final biometric = await _secrets.read(_biometricKey) == '1';
    emit(AppLockState(
      enabled: enabled,
      locked: enabled,
      biometricEnabled: biometric,
    ));
  }

  /// Sets (or replaces) the PIN and arms the lock. The app stays unlocked —
  /// the user just proved presence by creating the PIN.
  Future<void> enable(String pin) async {
    await _pinService.setPin(pin);
    emit(state.copyWith(enabled: true, locked: false));
    _restartIdleTimer();
    unawaited(onPinVerified?.call(pin));
  }

  Future<void> setBiometricEnabled(bool value) async {
    await _secrets.write(_biometricKey, value ? '1' : '0');
    emit(state.copyWith(biometricEnabled: value));
  }

  Future<bool> unlockWithPin(String pin) async {
    final ok = await _pinService.verify(pin);
    if (ok) {
      emit(state.copyWith(locked: false, failedAttempt: false));
      _restartIdleTimer();
      unawaited(onPinVerified?.call(pin));
    } else {
      emit(state.copyWith(failedAttempt: true));
    }
    return ok;
  }

  /// The lock screen calls this after a successful biometric prompt.
  void unlockedByBiometric() {
    emit(state.copyWith(locked: false, failedAttempt: false));
    _restartIdleTimer();
  }

  void lock() {
    if (!state.enabled) return;
    _idleTimer?.cancel();
    emit(state.copyWith(locked: true, failedAttempt: false));
  }

  /// Any user interaction while unlocked.
  void touch() {
    if (!state.enabled || state.locked) return;
    _restartIdleTimer();
  }

  void appBackgrounded() {
    _backgroundedAt = DateTime.now();
    _idleTimer?.cancel();
  }

  void appResumed() {
    final away = _backgroundedAt == null
        ? Duration.zero
        : DateTime.now().difference(_backgroundedAt!);
    _backgroundedAt = null;
    if (state.enabled && !state.locked && away >= backgroundThreshold) {
      lock();
    } else {
      _restartIdleTimer();
    }
  }

  void _restartIdleTimer() {
    _idleTimer?.cancel();
    if (!state.enabled) return;
    _idleTimer = Timer(idleTimeout, lock);
  }

  @override
  Future<void> close() {
    _idleTimer?.cancel();
    return super.close();
  }
}
