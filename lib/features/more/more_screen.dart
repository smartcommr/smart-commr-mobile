import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_text_styles.dart';
import '../../core/widgets/app_list_row.dart';
import '../../l10n/gen/app_localizations.dart';

/// The fifth bottom-nav destination: everything that is not capture.
///
/// Introduced with the navigation change, and it pays for itself twice. It
/// makes room for a **Home** destination in a five-slot bar that was full, and
/// it puts **Organization** back where SRD-M §4.1's navigation map always had
/// it — a peer of Schedule and Settings, rather than buried three levels down
/// at `/settings/organization`, which is where it had drifted.
class MoreScreen extends StatelessWidget {
  const MoreScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.gutter,
            AppSpacing.pinGap,
            AppSpacing.gutter,
            AppSpacing.sectionGap,
          ),
          children: [
            Text(l10n.moreTitle, style: AppTextStyles.screenTitle),
            const SizedBox(height: AppSpacing.xs),
            Text(
              l10n.moreSubtitle,
              style: AppTextStyles.subtitle.copyWith(color: AppColors.inkMuted),
            ),
            const SizedBox(height: AppSpacing.pinGap),
            AppListRow(
              icon: Icons.calendar_month_outlined,
              title: l10n.navSchedule,
              onTap: () => context.push('/schedule'),
            ),
            const SizedBox(height: AppSpacing.chipGap - 1),
            AppListRow(
              icon: Icons.photo_camera_back_outlined,
              title: l10n.pendingSheetsTitle,
              subtitle: l10n.morePhotosHint,
              onTap: () => context.push('/photos'),
            ),
            const SizedBox(height: AppSpacing.chipGap - 1),
            AppListRow(
              icon: Icons.apartment_outlined,
              title: l10n.moreOrganization,
              onTap: () => context.push('/settings/organization'),
            ),
            const SizedBox(height: AppSpacing.chipGap - 1),
            AppListRow(
              icon: Icons.settings_outlined,
              title: l10n.navSettings,
              onTap: () => context.push('/settings'),
            ),
          ],
        ),
      ),
    );
  }
}
