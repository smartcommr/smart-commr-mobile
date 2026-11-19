import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/network/api_error_l10n.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/sync/sync_cubit.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/utils/validators.dart';
import '../../../core/widgets/big_primary_button.dart';
import '../../../core/widgets/fields/app_password_input.dart';
import '../../../core/widgets/fields/app_text_input.dart';
import '../../../l10n/gen/app_localizations.dart';
import 'session_cubit.dart';

/// Signing in again on a device that is already provisioned (BUILD_PLAN 12.1).
///
/// ## The gap this closes, and it was a real one
///
/// When the refresh token itself is rejected, `ApiClient.onSessionExpired` fires
/// and the sync badge starts reading **"Sign in again to send"**. Until this
/// screen existed there was **no way to do that.** `/setup/login` is reachable
/// only through `SessionStage.needsLogin`, and `SessionCubit.recompute` returns
/// `ready` for any device whose initial sync is done — so the router's redirect
/// sent every `/setup/*` location straight back to `/capture`. There was no
/// sign-out either. The app was instructing a worker to perform an action it did
/// not offer, and the captures already on the handset could never be sent: the
/// only remaining move is a reinstall, which destroys them.
///
/// Found by the P-QA-1 soak on 2026-08-04 — four captures queued, the badge
/// asking for a sign-in, a push running every time and sending nothing.
///
/// ## Why this is not the login wall AC-M-SYS-004-A forbids
///
/// That criterion says an established device must **never be gated** behind
/// sign-in: the daily unlock is the local PIN, and capture must keep working
/// with no server in reach. This screen honours that, and the distinction is
/// exactly where the design lives:
///
/// * it is **pushed, never redirected to** — the worker opens it by tapping the
///   badge that asked them to, and `Back` returns them to whatever they were
///   doing;
/// * it lives at `/reauth`, deliberately **outside `/setup`**, because the
///   redirect rule that keeps a ready device out of provisioning is written in
///   terms of that prefix — putting it under `/setup` would make it unreachable
///   in exactly the way the login screen already is;
/// * **capture is never blocked by it.** Nothing here gates the grid, and a
///   worker who dismisses it goes on capturing; the records simply keep waiting,
///   which is what they were already doing.
///
/// So: a gate is something the app forces on you, an affordance is something it
/// offers. The invariant was implemented as "never show the login screen", and
/// the cost of that shortcut was a worker who could read what to do and not do
/// it.
class ReauthScreen extends StatefulWidget {
  const ReauthScreen({super.key});

  @override
  State<ReauthScreen> createState() => _ReauthScreenState();
}

class _ReauthScreenState extends State<ReauthScreen> {
  final _formKey = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_formKey.currentState?.validate() != true) return;

    final session = context.read<SessionCubit>();
    final sync = context.read<SyncCubit>();
    final navigator = Navigator.of(context);

    await session.login(_email.text.trim(), _password.text);
    if (!mounted) return;

    // Only leave on success. A wrong password must keep the worker here with the
    // reason on screen, rather than dropping them back on a grid whose badge
    // still says the same thing and gives no hint that anything was attempted.
    if (session.state.error != null) return;

    // Send straight away rather than waiting for the next trigger: the whole
    // reason anyone is on this screen is a queue that could not go.
    unawaited(sync.syncNow());
    if (navigator.canPop()) navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;
    final session = context.watch<SessionCubit>().state;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.reauthTitle)),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.screenX),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: AppSpacing.m),
                Text(
                  l10n.reauthBody,
                  style: textTheme.bodyLarge
                      ?.copyWith(color: AppColors.inkMuted),
                ),
                const SizedBox(height: AppSpacing.l),
                AppTextInput(
                  label: l10n.loginEmail,
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  validator: Validators.compose(
                      [Validators.required, Validators.email]),
                  textInputAction: TextInputAction.next,
                ),
                const SizedBox(height: AppSpacing.m),
                AppPasswordInput(
                  label: l10n.loginPassword,
                  controller: _password,
                  textInputAction: TextInputAction.done,
                ),
                if (session.error != null) ...[
                  const SizedBox(height: AppSpacing.m),
                  Text(
                    ApiException(session.error!).text(l10n),
                    style: textTheme.bodyMedium
                        ?.copyWith(color: AppColors.statusAttention),
                  ),
                ],
                const SizedBox(height: AppSpacing.l),
                BigPrimaryButton(
                  label: l10n.loginSignIn,
                  onPressed: session.busy ? null : _submit,
                ),
                const SizedBox(height: AppSpacing.m),
                // Said plainly, because it is the thing a worker is actually
                // worried about when a phone says something could not be sent.
                Text(
                  l10n.reauthNothingLost,
                  style: textTheme.bodyMedium
                      ?.copyWith(color: AppColors.inkMuted),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
