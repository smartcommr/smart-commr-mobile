import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/security/app_lock_cubit.dart';
import '../../core/security/biometric_authenticator.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/widgets/choice_tile.dart';
import '../../core/widgets/pin_pad.dart';
import '../../features/auth/presentation/session_cubit.dart';
import '../../l10n/gen/app_localizations.dart';

/// PIN creation (M-SYS-002): enter, confirm, then an optional one-tap
/// fingerprint enrollment. Two entry paths: the provisioning flow (router
/// redirect after first login — finishing advances the session stage) and
/// Settings (finishing pops back).
class PinSetupScreen extends StatefulWidget {
  const PinSetupScreen({super.key, this.biometrics});

  final BiometricAuthenticator? biometrics;

  @override
  State<PinSetupScreen> createState() => _PinSetupScreenState();
}

class _PinSetupScreenState extends State<PinSetupScreen> {
  final _padKey = GlobalKey<PinPadState>();
  BiometricAuthenticator? _biometrics;

  String? _firstEntry;
  var _mismatch = false;
  var _offerBiometric = false;
  var _biometricAvailable = false;

  @override
  void initState() {
    super.initState();
    _biometrics = widget.biometrics ?? BiometricAuthenticator();
    _biometrics!.isAvailable.then((available) {
      if (mounted) setState(() => _biometricAvailable = available);
    });
  }

  Future<void> _onPin(String pin) async {
    final cubit = context.read<AppLockCubit>();
    if (_firstEntry == null) {
      setState(() {
        _firstEntry = pin;
        _mismatch = false;
      });
      _padKey.currentState?.clear();
      return;
    }
    if (pin != _firstEntry) {
      setState(() {
        _firstEntry = null;
        _mismatch = true;
      });
      _padKey.currentState?.clear();
      return;
    }
    await cubit.enable(pin);
    if (!mounted) return;
    if (_biometricAvailable) {
      setState(() => _offerBiometric = true);
    } else {
      _finish();
    }
  }

  /// Settings entry pops back; the provisioning flow has nothing to pop —
  /// advancing the session stage lets the router redirect move on.
  void _finish() {
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop();
    } else {
      context.read<SessionCubit>().recompute();
    }
  }

  Future<void> _enrollBiometric() async {
    final l10n = AppLocalizations.of(context);
    final cubit = context.read<AppLockCubit>();
    final ok = await _biometrics!.authenticate(l10n.biometricPrompt);
    if (ok) await cubit.setBiometricEnabled(true);
    if (mounted) _finish();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.settingsAppLock)),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.gutter),
            child: _offerBiometric
                ? _BiometricOffer(
                    onEnroll: _enrollBiometric,
                    onSkip: _finish,
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        // "Create" is wrong when there already is one. This screen
                        // is also the *change* PIN route from Settings (11.6), and
                        // telling somebody to create a PIN they already have reads
                        // as though the app has forgotten them.
                        _firstEntry != null
                            ? l10n.pinConfirmTitle
                            : context.read<AppLockCubit>().state.enabled
                                ? l10n.pinChangeTitle
                                : l10n.pinCreateTitle,
                        style: textTheme.headlineSmall,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: AppSpacing.s),
                      SizedBox(
                        height: 28,
                        child: _mismatch
                            ? Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.error_outline_rounded,
                                      size: 20,
                                      color: AppColors.statusAttention),
                                  const SizedBox(width: AppSpacing.xs),
                                  Text(
                                    l10n.pinMismatch,
                                    style: textTheme.bodyLarge?.copyWith(
                                        color: AppColors.statusAttention),
                                  ),
                                ],
                              )
                            : null,
                      ),
                      const SizedBox(height: AppSpacing.m),
                      PinPad(key: _padKey, onCompleted: _onPin),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

class _BiometricOffer extends StatelessWidget {
  const _BiometricOffer({required this.onEnroll, required this.onSkip});

  final VoidCallback onEnroll;
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Icon(Icons.fingerprint_rounded,
            size: 64, color: AppColors.primary),
        const SizedBox(height: AppSpacing.m),
        Text(
          l10n.biometricOfferTitle,
          style: textTheme.headlineSmall,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: AppSpacing.l),
        ChoiceTile(
          label: l10n.biometricOfferAccept,
          icon: Icons.fingerprint_rounded,
          selected: false,
          onTap: onEnroll,
        ),
        const SizedBox(height: AppSpacing.s),
        ChoiceTile(
          label: l10n.biometricOfferSkip,
          icon: Icons.pin_rounded,
          selected: false,
          onTap: onSkip,
        ),
      ],
    );
  }
}
