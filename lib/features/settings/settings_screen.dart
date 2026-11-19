import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';

import '../../app/locale_cubit.dart';
import '../../app/opt_in_tools_cubit.dart';
import '../../core/security/app_lock_cubit.dart';
import '../../core/security/biometric_authenticator.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/widgets/choice_tile.dart';
import '../../core/widgets/sync_badge.dart';
import '../../env/build_config.dart';
import '../../l10n/gen/app_localizations.dart';
import '../auth/data/sign_out_service.dart';
import '../auth/presentation/session_cubit.dart';

/// Settings: language, app lock (+ fingerprint), data sending, sync log, storage,
/// about.
///
/// **No stubs left as of 11.6.** `_StubTile` is gone with the last of them — every
/// row on this screen now goes somewhere that answers the question it names.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final locale = context.watch<LocaleCubit>().state;
    final activeCode =
        locale?.languageCode ?? Localizations.localeOf(context).languageCode;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.navSettings)),
      body: ListView(
        padding: const EdgeInsets.all(AppSpacing.gutter),
        children: [
          Text(
            l10n.settingsLanguage,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: AppSpacing.s),
          ChoiceTile(
            label: l10n.languageHausa,
            icon: Icons.translate_rounded,
            selected: activeCode == 'ha',
            onTap: () =>
                context.read<LocaleCubit>().setLocale(const Locale('ha')),
          ),
          const SizedBox(height: AppSpacing.s),
          ChoiceTile(
            label: l10n.languageEnglish,
            icon: Icons.translate_rounded,
            selected: activeCode == 'en',
            onTap: () =>
                context.read<LocaleCubit>().setLocale(const Locale('en')),
          ),
          const SizedBox(height: AppSpacing.l),
          const _AppLockTile(),
          // 11.6: biometrics were only ever offered *during* PIN setup, so a
          // worker who skipped the offer — or whose fingerprint was enrolled
          // afterwards — had no way to turn it on. Only shown when the hardware
          // has an enrolled print, because a switch that cannot do anything is
          // worse than an absent one.
          const _BiometricTile(),
          // Beside the other switch, above the rows that go somewhere: the two
          // things a worker can flip here read as a pair, and every chevron row
          // stays together below them.
          const _PeriodicReportsTile(),
          // 11.6: "Data sending" opens the **existing** details sheet rather than
          // a second screen. That sheet already answers what this tile promises —
          // what is waiting, what needs fixing, and how fresh each stream is — and
          // it was reachable only by tapping the sync badge on Home, which nobody
          // discovers. A duplicate screen would have been two things to keep in
          // step for one question.
          _NavTile(
            icon: Icons.sync_rounded,
            label: l10n.settingsSync,
            subtitle: l10n.settingsSyncBody,
            onTap: () => openSyncDetails(context),
          ),
          // Real since Phase 5: the sync log a supervisor asks for when a
          // handset stops sending (M-NFR-005).
          _NavTile(
            icon: Icons.receipt_long_rounded,
            label: l10n.settingsDiagnostics,
            subtitle: l10n.diagnosticsBody,
            onTap: () => context.push('/settings/diagnostics'),
          ),
          // 11.5: read-only, and the first Settings row that is about the
          // organisation rather than the phone (M-MOB03-010).
          _NavTile(
            icon: Icons.apartment_rounded,
            label: l10n.orgProfileTitle,
            subtitle: l10n.settingsOrgProfileBody,
            onTap: () => context.push('/settings/organization'),
          ),
          // Real since Phase 11.3: the media budget, its breakdown, and one tap
          // to free what the server already holds (M-DATA-005, FR-M-030).
          _NavTile(
            icon: Icons.sd_storage_outlined,
            label: l10n.settingsStorage,
            subtitle: l10n.storageFormsSafe,
            onTap: () => context.push('/settings/storage'),
          ),
          // Real since 11.6: version, instance, and the open-source attributions
          // a redistributing deployer owes (SAD P-ADR-002).
          _NavTile(
            icon: Icons.info_outline_rounded,
            label: l10n.settingsAbout,
            subtitle: '${l10n.aboutVersion}: ${BuildConfig.appVersion}',
            onTap: () => context.push('/settings/about'),
          ),
          // Last, and set apart. Everything above answers a question; this one
          // ends the session and empties the phone, so it does not want to sit
          // among the rows a worker taps to look something up.
          const SizedBox(height: AppSpacing.l),
          const _SignOutTile(),
        ],
      ),
    );
  }
}

/// Sign out (FR-M-001) — the row, its confirmation, and its refusal.
///
/// The refusal is the interesting half. [SignOutService] will not sign out
/// while the handset holds work that exists nowhere else, so this asks *before*
/// offering the choice and shows what is holding it instead. A worker who taps
/// Sign out and is told "no" without being told why would reasonably conclude
/// the button is broken.
class _SignOutTile extends StatefulWidget {
  const _SignOutTile();

  @override
  State<_SignOutTile> createState() => _SignOutTileState();
}

class _SignOutTileState extends State<_SignOutTile> {
  bool _busy = false;

  Future<void> _start() async {
    final l10n = AppLocalizations.of(context);
    final service = GetIt.instance<SignOutService>();
    setState(() => _busy = true);
    try {
      final unsent = await service.unsentWork();
      if (!mounted) return;
      if (!unsent.isEmpty) {
        await _showBlocked(l10n, unsent);
        return;
      }
      if (!await _confirm(l10n)) return;

      // Re-checked inside the service, so a record that arrived while the
      // dialog was open still stops this.
      final outcome = await service.signOut();
      if (!mounted) return;
      if (outcome == SignOutOutcome.refusedUnsentWork) {
        await _showBlocked(l10n, await service.unsentWork());
        return;
      }
      // The router watches the session stage; recomputing lands on Sign in.
      await context.read<SessionCubit>().recompute();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm(AppLocalizations l10n) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l10n.signOutTitle),
          content: Text(l10n.signOutBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(l10n.signOutCancel),
            ),
            TextButton(
              key: const ValueKey('sign-out-confirm'),
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(l10n.signOutConfirm),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _showBlocked(AppLocalizations l10n, UnsentWork unsent) =>
      showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          key: const ValueKey('sign-out-blocked'),
          title: Text(l10n.signOutBlockedTitle),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.signOutBlockedBody),
              const SizedBox(height: AppSpacing.m),
              // Only what is actually outstanding: a zero listed beside a
              // number reads as a second problem.
              if (unsent.drafts > 0)
                Text(l10n.signOutBlockedDrafts(unsent.drafts)),
              if (unsent.queued > 0)
                Text(l10n.signOutBlockedQueued(unsent.queued)),
              if (unsent.needsAttention > 0)
                Text(l10n.signOutBlockedAttention(unsent.needsAttention)),
              if (unsent.photographs > 0)
                Text(l10n.signOutBlockedPhotos(unsent.photographs)),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(l10n.signOutBlockedClose),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.s),
      child: ListTile(
        key: const ValueKey('settings-sign-out'),
        onTap: _busy ? null : _start,
        leading: const Icon(Icons.logout_rounded,
            size: 18, color: AppColors.statusAttention),
        title: Text(l10n.settingsSignOut,
            style: Theme.of(context)
                .textTheme
                .titleMedium
                ?.copyWith(color: AppColors.statusAttention)),
        subtitle: Text(
          l10n.settingsSignOutBody,
          style: Theme.of(context)
              .textTheme
              .bodyMedium
              ?.copyWith(color: AppColors.inkMuted),
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
          side: const BorderSide(color: AppColors.outlineFaint),
        ),
        tileColor: AppColors.surfaceCard,
        minVerticalPadding: AppSpacing.m,
      ),
    );
  }
}

/// App lock (M-SYS-002): shows armed state, opens PIN setup.
class _AppLockTile extends StatelessWidget {
  const _AppLockTile();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final enabled = context.select((AppLockCubit c) => c.state.enabled);

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.s),
      child: ListTile(
        onTap: () => context.push('/app-lock/setup'),
        leading: Icon(
          enabled ? Icons.lock_rounded : Icons.lock_open_rounded,
          size: 28,
          color: enabled ? AppColors.primary : AppColors.inkMuted,
        ),
        title: Text(l10n.settingsAppLock,
            style: Theme.of(context).textTheme.titleMedium),
        subtitle: Text(
          enabled ? l10n.appLockOn : l10n.appLockOff,
          style: Theme.of(context)
              .textTheme
              .bodyMedium
              ?.copyWith(color: AppColors.inkMuted),
        ),
        trailing:
            const Icon(Icons.chevron_right_rounded, color: AppColors.inkMuted),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
          side: const BorderSide(color: AppColors.outlineFaint),
        ),
        tileColor: AppColors.surfaceCard,
        minVerticalPadding: AppSpacing.m,
      ),
    );
  }
}

/// Fingerprint unlock, toggleable **after** setup (11.6, M-SYS-004).
///
/// Renders nothing at all unless the handset has an enrolled fingerprint. That is
/// the honest choice on the fleet this ships to: many low-end handsets have no
/// sensor, and a switch that silently cannot work invites a worker to believe
/// their phone is broken rather than lacking hardware.
///
/// Stateful on its own so [SettingsScreen] stays stateless — availability is an
/// async platform question and only this row cares about the answer.
class _BiometricTile extends StatefulWidget {
  const _BiometricTile();

  @override
  State<_BiometricTile> createState() => _BiometricTileState();
}

class _BiometricTileState extends State<_BiometricTile> {
  final BiometricAuthenticator _biometrics = BiometricAuthenticator();
  bool _available = false;

  @override
  void initState() {
    super.initState();
    _biometrics.isAvailable.then((available) {
      if (mounted) setState(() => _available = available);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final lock = context.watch<AppLockCubit>();
    // No PIN, no fingerprint: biometrics unlock *the PIN*, so offering it before
    // there is one would promise something that cannot be delivered.
    if (!_available || !lock.state.enabled) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.s),
      child: SwitchListTile(
        key: const ValueKey('settings-biometric'),
        value: lock.state.biometricEnabled,
        onChanged: (value) async {
          final cubit = context.read<AppLockCubit>();
          // Turning it ON proves the finger first. Without that, anybody holding
          // an unlocked phone could enable a second way in that is not theirs —
          // and the worker would never know. Turning it OFF needs no proof:
          // removing a way in is always safe.
          if (value && !await _biometrics.authenticate(l10n.biometricPrompt)) {
            return;
          }
          await cubit.setBiometricEnabled(value);
        },
        title: Text(l10n.settingsBiometric,
            style: Theme.of(context).textTheme.titleMedium),
        subtitle: Text(
          l10n.settingsBiometricBody,
          style: Theme.of(context)
              .textTheme
              .bodyMedium
              ?.copyWith(color: AppColors.inkMuted),
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
          side: const BorderSide(color: AppColors.outlineFaint),
        ),
        tileColor: AppColors.surfaceCard,
      ),
    );
  }
}

/// Puts the weekly and monthly report tiles (REP-01/02) back on the Capture
/// grid — [ToolDef.optIn].
///
/// This is the whole explanation for their absence, which is why hiding them is
/// acceptable at all: the switch names both tools, so a worker who wonders
/// where the weekly report went finds it in the one place they would look. Off
/// by default, and the grid follows the moment it moves.
class _PeriodicReportsTile extends StatelessWidget {
  const _PeriodicReportsTile();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final visible = context.watch<OptInToolsCubit>().state;

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.s),
      child: SwitchListTile(
        key: const ValueKey('settings-periodic-reports'),
        value: visible,
        onChanged: (value) =>
            context.read<OptInToolsCubit>().setVisible(value),
        title: Text(l10n.settingsPeriodicReports,
            style: Theme.of(context).textTheme.titleMedium),
        subtitle: Text(
          l10n.settingsPeriodicReportsBody,
          style: Theme.of(context)
              .textTheme
              .bodyMedium
              ?.copyWith(color: AppColors.inkMuted),
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
          side: const BorderSide(color: AppColors.outlineFaint),
        ),
        tileColor: AppColors.surfaceCard,
      ),
    );
  }
}

/// A settings row that goes somewhere real.
class _NavTile extends StatelessWidget {
  const _NavTile({
    required this.icon,
    required this.label,
    required this.onTap,
    this.subtitle,
  });

  final IconData icon;
  final String label;
  final String? subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.s),
      child: ListTile(
        onTap: onTap,
        leading: Icon(icon, size: 18, color: AppColors.primary),
        title:
            Text(label, style: Theme.of(context).textTheme.titleMedium),
        subtitle: subtitle == null
            ? null
            : Text(
                subtitle!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.copyWith(color: AppColors.inkMuted),
              ),
        trailing:
            const Icon(Icons.chevron_right_rounded, color: AppColors.inkMuted),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
          side: const BorderSide(color: AppColors.outlineFaint),
        ),
        tileColor: AppColors.surfaceCard,
        minVerticalPadding: AppSpacing.m,
      ),
    );
  }
}
