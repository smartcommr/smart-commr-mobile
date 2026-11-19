import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/big_primary_button.dart';
import '../../../core/widgets/entry_header.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../data/server_config.dart';
import 'session_cubit.dart';

/// First-run server capture for generic builds (M-SYS-001). Org builds set
/// `--dart-define=INSTANCE_URL` and never see this screen.
///
/// QR entry is deliberately deferred to the camera phase (BUILD_PLAN 11) —
/// manual entry with validation covers provisioning until then.
class ServerSetupScreen extends StatefulWidget {
  const ServerSetupScreen({super.key});

  @override
  State<ServerSetupScreen> createState() => _ServerSetupScreenState();
}

class _ServerSetupScreenState extends State<ServerSetupScreen> {
  final _controller = TextEditingController();
  var _invalid = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Whether what is in the box would be saved as an unencrypted address.
  ///
  /// Read through `normalize` rather than by looking for the string "http://",
  /// so the advisory says what will actually be stored: a bare `commr.myorg.ng`
  /// normalizes to **https** and must not be flagged, while `http://host:8000`
  /// must be. Anything unusable shows nothing — the invalid-address error is
  /// already the right message for that.
  bool get _isPlaintext {
    final normalized = ServerConfig.normalize(_controller.text);
    return normalized != null && normalized.startsWith('http://');
  }

  Future<void> _save() async {
    final normalized = ServerConfig.normalize(_controller.text);
    if (normalized == null) {
      setState(() => _invalid = true);
      return;
    }
    await context.read<SessionCubit>().setServer(normalized);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.screenX),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Spacer(),
              EntryHeader(
                icon: Icons.dns_rounded,
                title: l10n.serverSetupTitle,
                body: l10n.serverSetupBody,
              ),
              const SizedBox(height: AppSpacing.l),
              TextField(
                controller: _controller,
                keyboardType: TextInputType.url,
                autocorrect: false,
                // Rebuilds on every keystroke, not just to clear the error: the
                // plaintext advisory below has to track what is in the box.
                onChanged: (_) => setState(() => _invalid = false),
                decoration: InputDecoration(
                  hintText: 'commr.your-org.ng',
                  filled: true,
                  fillColor: AppColors.surfaceCard,
                  errorText: _invalid ? l10n.serverSetupInvalid : null,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppSpacing.radiusField),
                  ),
                ),
              ),
              // Plaintext advisory (12.5). Nothing else in the stack will say
              // this: `dart:io`'s sockets do not consult Android's
              // NetworkSecurityPolicy, so `usesCleartextTraffic` — which
              // defaults to denied at this targetSdk — has no effect on the
              // app's own traffic. A handset will happily sync household data
              // over plain HTTP and the platform will not intervene, so the app
              // has to be the thing that mentions it.
              //
              // Advisory, not an error, and deliberately non-blocking: `http` is
              // still accepted on purpose for local development against
              // docker-dev, and a first-run screen that refuses outright would
              // break the pilot's own setup. Violet `noticeAction`, not amber —
              // amber means "waiting to send" (M-UI-005).
              if (_isPlaintext) ...[
                const SizedBox(height: AppSpacing.m),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.lock_open_rounded,
                        size: 20, color: AppColors.noticeAction),
                    const SizedBox(width: AppSpacing.s),
                    Expanded(
                      child: Text(
                        l10n.serverSetupInsecure,
                        style: textTheme.bodyMedium
                            ?.copyWith(color: AppColors.noticeAction),
                      ),
                    ),
                  ],
                ),
              ],
              const Spacer(flex: 2),
              BigPrimaryButton(
                label: l10n.actionContinue,
                onPressed: _save,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
