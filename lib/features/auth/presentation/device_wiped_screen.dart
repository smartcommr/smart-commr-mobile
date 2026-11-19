import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/big_primary_button.dart';
import '../../../l10n/gen/app_localizations.dart';

/// Shown once a remote wipe has been carried out (M-SYS-003, BUILD_PLAN 5.7).
///
/// The screen exists to be honest rather than reassuring. The worker's drafts
/// are gone and no button here brings them back, so it says so plainly, in
/// their language, and gives them the one thing they can act on: who to talk
/// to. There is no "retry" and no way back into the app — the destructive half
/// of the wipe finishes at the next launch, and letting the worker keep using
/// a half-wiped store would only manufacture data that is about to vanish.
class DeviceWipedScreen extends StatelessWidget {
  const DeviceWipedScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.screenX),
          child: Column(
            children: [
              const Spacer(),
              const Icon(
                Icons.phonelink_erase_rounded,
                size: 96,
                color: AppColors.statusAttention,
              ),
              const SizedBox(height: AppSpacing.l),
              Text(
                l10n.wipedTitle,
                textAlign: TextAlign.center,
                style: textTheme.headlineSmall,
              ),
              const SizedBox(height: AppSpacing.m),
              Text(
                l10n.wipedBody,
                textAlign: TextAlign.center,
                style: textTheme.bodyLarge
                    ?.copyWith(color: AppColors.inkMuted),
              ),
              const Spacer(),
              BigPrimaryButton(
                label: l10n.wipedClose,
                icon: Icons.power_settings_new_rounded,
                onPressed: () => SystemNavigator.pop(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
