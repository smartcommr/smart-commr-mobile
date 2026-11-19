import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/security/app_lock_cubit.dart';
import '../../core/security/biometric_authenticator.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/widgets/pin_pad.dart';
import '../../l10n/gen/app_localizations.dart';

/// Daily unlock (FR-M-002): PIN, or one tap of the fingerprint when
/// enrolled. Fully local — no token, no network, no way to be locked out
/// in the field (AC-M-SYS-004-A). Shown by [AppLockGate] above everything.
class LockScreen extends StatefulWidget {
  const LockScreen({super.key, this.biometrics});

  final BiometricAuthenticator? biometrics;

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> {
  final _padKey = GlobalKey<PinPadState>();
  BiometricAuthenticator? _biometrics;
  var _biometricAvailable = false;

  @override
  void initState() {
    super.initState();
    _biometrics = widget.biometrics ?? BiometricAuthenticator();
    _checkBiometrics();
  }

  Future<void> _checkBiometrics() async {
    final available = await _biometrics!.isAvailable;
    if (mounted) setState(() => _biometricAvailable = available);
  }

  Future<void> _tryBiometric() async {
    final l10n = AppLocalizations.of(context);
    final cubit = context.read<AppLockCubit>();
    final ok = await _biometrics!.authenticate(l10n.biometricPrompt);
    if (ok) cubit.unlockedByBiometric();
  }

  Future<void> _submitPin(String pin) async {
    final ok = await context.read<AppLockCubit>().unlockWithPin(pin);
    if (!ok) _padKey.currentState?.clear();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;
    final failed = context
        .select((AppLockCubit c) => c.state.failedAttempt);
    final biometricEnabled = context
        .select((AppLockCubit c) => c.state.biometricEnabled);

    return Scaffold(
      backgroundColor: AppColors.surface,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.screenX),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.lock_rounded,
                    size: 26, color: AppColors.ctaPrimary),
                const SizedBox(height: AppSpacing.m),
                Text(l10n.pinVerifyTitle, style: textTheme.headlineSmall),
                const SizedBox(height: AppSpacing.s),
                SizedBox(
                  height: 28,
                  child: failed
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.error_outline_rounded,
                                size: 20, color: AppColors.statusAttention),
                            const SizedBox(width: AppSpacing.xs),
                            Text(
                              l10n.pinWrong,
                              style: textTheme.bodyLarge?.copyWith(
                                  color: AppColors.statusAttention),
                            ),
                          ],
                        )
                      : null,
                ),
                const SizedBox(height: AppSpacing.m),
                PinPad(key: _padKey, onCompleted: _submitPin),
                if (biometricEnabled && _biometricAvailable) ...[
                  const SizedBox(height: AppSpacing.l),
                  SizedBox(
                    height: AppSpacing.touchPrimary,
                    child: TextButton.icon(
                      onPressed: _tryBiometric,
                      icon: const Icon(Icons.fingerprint_rounded, size: 22),
                      label: Text(l10n.biometricUnlock,
                          style: textTheme.titleMedium
                              ?.copyWith(color: AppColors.primary)),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
