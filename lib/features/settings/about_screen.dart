import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../env/build_config.dart';
import '../../l10n/gen/app_localizations.dart';
import '../auth/data/server_config.dart';

/// Settings → About this app (BUILD_PLAN 11.6).
///
/// Two audiences, and they want opposite things.
///
/// A **supervisor helping somebody over the phone** needs the two facts that
/// identify what is in their hand: which build, and which server it talks to.
/// Both are one tap from Settings and neither is behind a menu.
///
/// A **deploying organisation** needs the open-source attributions. SMART CoMM-R
/// is self-hosted and redistributed (SAD P-ADR-002), so those licences are an
/// obligation rather than a courtesy. Flutter's `LicenseRegistry` already collects
/// every package's licence text at build time, so `showLicensePage` is both the
/// complete answer and free of any new dependency — and it is the surface 12.5's
/// licence audit reads.
class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // Nullable until first run has set it (or a build preset supplied it).
    final instance = GetIt.instance<ServerConfig>().instanceUrl ?? '';

    return Scaffold(
      appBar: AppBar(title: Text(l10n.settingsAbout)),
      body: ListView(
        padding: const EdgeInsets.all(AppSpacing.gutter),
        children: [
          Text(l10n.appTitle, style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: AppSpacing.xs),
          Text(
            l10n.aboutTagline,
            style: Theme.of(context)
                .textTheme
                .bodyMedium
                ?.copyWith(color: AppColors.inkMuted),
          ),
          const SizedBox(height: AppSpacing.l),
          _Fact(
            icon: Icons.tag_rounded,
            label: l10n.aboutVersion,
            // Keyed so the widget test asserts on the version and not on some
            // other number that happens to be on screen.
            value: BuildConfig.appVersion,
            valueKey: const ValueKey('about-version'),
          ),
          _Fact(
            icon: Icons.dns_outlined,
            label: l10n.aboutInstance,
            // The address, not a friendly name: this exists so somebody can check
            // the handset is pointed where they think it is.
            value: instance.isEmpty ? l10n.aboutInstanceNone : instance,
            valueKey: const ValueKey('about-instance'),
          ),
          const SizedBox(height: AppSpacing.l),
          ListTile(
            onTap: () => showLicensePage(
              context: context,
              applicationName: l10n.appTitle,
              applicationVersion: BuildConfig.appVersion,
            ),
            leading: const Icon(Icons.balance_rounded,
                size: 18, color: AppColors.primary),
            title: Text(l10n.aboutLicences,
                style: Theme.of(context).textTheme.titleMedium),
            subtitle: Text(
              l10n.aboutLicencesBody,
              style: Theme.of(context)
                  .textTheme
                  .bodyMedium
                  ?.copyWith(color: AppColors.inkMuted),
            ),
            trailing: const Icon(Icons.chevron_right_rounded,
                color: AppColors.inkMuted),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
              side: const BorderSide(color: AppColors.outlineFaint),
            ),
            tileColor: AppColors.surfaceCard,
            minVerticalPadding: AppSpacing.m,
          ),
        ],
      ),
    );
  }
}

/// A label above a selectable value.
///
/// Selectable deliberately: both facts here exist to be read out or copied into a
/// message, and a URL a worker cannot copy is a URL they will mistype.
class _Fact extends StatelessWidget {
  const _Fact({
    required this.icon,
    required this.label,
    required this.value,
    required this.valueKey,
  });

  final IconData icon;
  final String label;
  final String value;
  final Key valueKey;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.m),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: AppColors.inkMuted),
          const SizedBox(width: AppSpacing.s),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: Theme.of(context)
                        .textTheme
                        .labelLarge
                        ?.copyWith(color: AppColors.inkMuted)),
                SelectableText(value,
                    key: valueKey,
                    style: Theme.of(context).textTheme.bodyLarge),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
