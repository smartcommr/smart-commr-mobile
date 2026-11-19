import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';

import '../../../core/network/api_error_l10n.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/services/connectivity_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/utils/validators.dart';
import '../../../core/widgets/big_primary_button.dart';
import '../../../core/widgets/entry_header.dart';
import '../../../core/widgets/error_snack.dart';
import '../../../core/widgets/fields/app_password_input.dart';
import '../../../core/widgets/fields/app_text_input.dart';
import '../../../l10n/gen/app_localizations.dart';
import 'session_cubit.dart';

/// First-run sign-in + device binding (FR-M-001). This is the ONLY moment
/// in the app's life that requires internet — when offline, a blocking
/// plain-language explainer replaces the form ("do this at your office"),
/// and the form returns the instant connectivity does.
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, this.connectivity});

  final ConnectivityService? connectivity;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();

  late final ConnectivityService _connectivity;
  StreamSubscription<bool>? _sub;
  bool? _online;

  @override
  void initState() {
    super.initState();
    _connectivity =
        widget.connectivity ?? GetIt.instance<ConnectivityService>();
    _connectivity.isOnline().then((online) {
      if (mounted) setState(() => _online = online);
    });
    _sub = _connectivity.onlineChanges.listen((online) {
      if (mounted) setState(() => _online = online);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    if (_formKey.currentState?.validate() != true) return;
    context
        .read<SessionCubit>()
        .login(_email.text.trim(), _password.text);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return Scaffold(
      // Announces a failure the moment it arrives, rather than waiting for the
      // worker to notice a line of red above the button.
      //
      // `listenWhen` fires on a *new* error only. Without it, every rebuild
      // while an error is still on the state — each keystroke as the worker
      // corrects their password — would raise the snack bar again, so a
      // message meant to fade would follow them down the form.
      body: BlocListener<SessionCubit, SessionState>(
        listenWhen: (before, after) =>
            after.error != null && after.error != before.error,
        listener: (context, state) =>
            showErrorSnack(context, ApiException(state.error!).text(l10n)),
        child: SafeArea(
          child: switch (_online) {
            null => const Center(child: CircularProgressIndicator()),
            false => _OfflineExplainer(
                onRetry: () async {
                  final online = await _connectivity.isOnline();
                  if (mounted) setState(() => _online = online);
                },
              ),
            true => _buildForm(l10n),
          },
        ),
      ),
    );
  }

  Widget _buildForm(AppLocalizations l10n) {
    final textTheme = Theme.of(context).textTheme;
    final session = context.watch<SessionCubit>().state;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpacing.screenX),
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: AppSpacing.xl),
            // The real mark, where a generic badge glyph used to stand in.
            //
            // The mark rather than the full lockup: this is a light surface with
            // a heading directly beneath it, and the lockup's baked tagline would
            // render a few pixels tall — texture pretending to be words. The
            // signature belongs on the splash, where it has the room.
            //
            // Tinted from the white artwork rather than shipping a navy copy:
            // `srcIn` keeps the alpha and replaces the colour, so one asset
            // serves both the navy splash and this off-white one.
            Image.asset(
              'assets/brand/commr_mark_white.png',
              height: 64,
              color: AppColors.brandNavy,
              colorBlendMode: BlendMode.srcIn,
              // Decorative here: the heading below already names the app, and a
              // screen reader announcing the logo as well would say it twice.
              excludeFromSemantics: true,
            ),
            const SizedBox(height: AppSpacing.m),
            Text(l10n.loginTitle,
                style: AppTextStyles.screenTitle, textAlign: TextAlign.center),
            const SizedBox(height: AppSpacing.l),
            AppTextInput(
              label: l10n.loginEmail,
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              validator:
                  Validators.compose([Validators.required, Validators.email]),
              textInputAction: TextInputAction.next,
            ),
            const SizedBox(height: AppSpacing.m),
            AppPasswordInput(controller: _password, label: l10n.loginPassword),
            const SizedBox(height: AppSpacing.m),
            // No fixed height. This was a hand-typed `SizedBox(height: 32)`,
            // which fits one line: "The connection is too slow" fitted, and
            // anything longer was cut off mid-sentence with nothing to show it
            // had been — the worker saw a truncated explanation of a failure
            // they then could not act on. It sizes to its text now, and the
            // snack bar above carries the same words to someone whose eyes are
            // on the keyboard.
            if (session.error != null)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.error_outline_rounded,
                      size: 20, color: AppColors.statusAttention),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Text(
                      ApiException(session.error!).text(l10n),
                      style: textTheme.bodyMedium
                          ?.copyWith(color: AppColors.statusAttention),
                    ),
                  ),
                ],
              ),
            const SizedBox(height: AppSpacing.m),
            BigPrimaryButton(
              label: l10n.loginSignIn,
              busy: session.busy,
              onPressed: session.busy ? null : _submit,
            ),
          ],
        ),
      ),
    );
  }
}

/// Passwords need an obscure toggle; the shared kit fields don't (and
/// shouldn't) know about secrecy, so this stays local to login.

class _OfflineExplainer extends StatelessWidget {
  const _OfflineExplainer({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.screenX),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Spacer(),
          // Neutral tone, not a warning one. Needing internet for the very
          // first sign-in is how the app works, not something that has gone
          // wrong (M-UI-006).
          EntryHeader(
            icon: Icons.wifi_off_rounded,
            title: l10n.firstRunOfflineTitle,
            body: l10n.firstRunOfflineBody,
          ),
          const Spacer(flex: 2),
          BigPrimaryButton(label: l10n.actionRetry, onPressed: onRetry),
        ],
      ),
    );
  }
}
