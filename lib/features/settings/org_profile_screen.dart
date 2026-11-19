import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/widgets/empty_state.dart';
import '../../l10n/gen/app_localizations.dart';
import 'data/org_profile_repository.dart';

/// The deploying organisation's profile, read-only (M-MOB03-010, BUILD_PLAN 11.5).
///
/// **No capture, by requirement and by construction.** MOB-03 is filled in on the
/// web by whoever holds `MANAGE_ORGANIZATION`; this screen is a window onto it, so
/// a worker in a settlement can show an official who they represent and how far
/// the registration has got. There is no form here, no submit, and no push record
/// for any of it.
///
/// **Every figure comes from the server.** The percentage, the element list and
/// its order are all taken as sent rather than recomputed — the number a worker
/// reads has to be the number the office reads, and a second implementation of the
/// arithmetic is exactly how D1 and D2 happened one layer down.
class OrgProfileScreen extends StatefulWidget {
  const OrgProfileScreen({super.key});

  @override
  State<OrgProfileScreen> createState() => _OrgProfileScreenState();
}

class _OrgProfileScreenState extends State<OrgProfileScreen> {
  late final OrgProfileRepository _repo =
      GetIt.instance<OrgProfileRepository>();

  OrgProfileView? _profile;
  Uint8List? _logo;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final profile = await _repo.current();
    // Decrypted only when there is a path to decrypt. The logo lives in the same
    // encrypted vault as everything else, so reading it is a real operation
    // rather than a file handle.
    final logo = profile?.logoPath == null ? null : await _repo.logoBytes();
    if (!mounted) return;
    setState(() {
      _profile = profile;
      _logo = logo;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final profile = _profile;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.orgProfileTitle)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : profile == null
              // Never "something went wrong": on this device an absent profile
              // almost always means the pull has not run yet, which is a normal
              // state for a handset that has been offline (M-UI-006).
              ? EmptyState(
                  icon: Icons.apartment_rounded,
                  title: l10n.orgProfileEmptyTitle,
                  message: l10n.orgProfileEmptyBody,
                )
              : ListView(
                  padding: const EdgeInsets.all(AppSpacing.gutter),
                  children: [
                    _Header(name: profile.orgName, logo: _logo),
                    const SizedBox(height: AppSpacing.l),
                    _ComplianceBar(profile: profile),
                    const SizedBox(height: AppSpacing.l),
                    Text(l10n.orgProfileElements,
                        style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: AppSpacing.s),
                    for (final element in profile.elements)
                      _ElementRow(element: element),
                  ],
                ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.name, required this.logo});

  final String name;
  final Uint8List? logo;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Row(
      children: [
        if (logo case final Uint8List bytes)
          Padding(
            padding: const EdgeInsets.only(right: AppSpacing.m),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppSpacing.radiusField),
              child: Image.memory(bytes,
                  key: const ValueKey('org-logo'),
                  width: 64,
                  height: 64,
                  fit: BoxFit.contain),
            ),
          ),
        Expanded(
          child: Text(
            // A blank name is possible: `org_name` is the one required field, but
            // a fresh instance can be pulled before anybody has saved it.
            name.isEmpty ? l10n.orgProfileUnnamed : name,
            key: const ValueKey('org-name'),
            style: Theme.of(context).textTheme.headlineSmall,
          ),
        ),
      ],
    );
  }
}

/// Registration progress over the 18 elements.
///
/// **Not the sync palette, and not green** (M-UI-005). "14 of 18 supplied" is not a
/// sync state and not an approval — `statusApproved` green here would read as
/// "this organisation is approved", which is a claim no part of this app is
/// entitled to make. `primary` for the bar, `inkMuted` for the ticks: the same
/// choice `repeatable_card_list` made for its progress ticks and wrote down.
class _ComplianceBar extends StatelessWidget {
  const _ComplianceBar({required this.profile});

  final OrgProfileView profile;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Container(
      padding: const EdgeInsets.all(AppSpacing.m),
      decoration: BoxDecoration(
        color: AppColors.surfaceCard,
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        border: Border.all(color: AppColors.outlineFaint),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.orgProfileCompliance(profile.supplied, profile.total),
            key: const ValueKey('org-compliance'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: AppSpacing.s),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppSpacing.radiusField),
            child: LinearProgressIndicator(
              // The server's percentage drives the bar, and it is clamped rather
              // than trusted: a total of 0 would otherwise divide by nothing.
              value: (profile.percent / 100).clamp(0.0, 1.0),
              minHeight: 10,
              backgroundColor: AppColors.surfaceDim,
              valueColor:
                  const AlwaysStoppedAnimation<Color>(AppColors.primary),
            ),
          ),
        ],
      ),
    );
  }
}

class _ElementRow extends StatelessWidget {
  const _ElementRow({required this.element});

  final OrgComplianceElement element;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final text = element.text;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.m),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Icon plus the words, never colour alone (M-SYS-041). Both states are
          // `inkMuted`: see the note on _ComplianceBar.
          Icon(
            element.supplied
                ? Icons.check_circle_rounded
                : Icons.radio_button_unchecked_rounded,
            size: 20,
            color: AppColors.inkMuted,
          ),
          const SizedBox(width: AppSpacing.s),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(element.label,
                    style: Theme.of(context).textTheme.bodyLarge),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  text ?? l10n.orgProfileNotSupplied,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: AppColors.inkMuted,
                        fontStyle: text == null ? FontStyle.italic : null,
                      ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
