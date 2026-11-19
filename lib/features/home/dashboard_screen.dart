import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../app/di.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_decorations.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_text_styles.dart';
import '../../core/widgets/big_primary_button.dart';
import '../../core/widgets/sync_badge.dart';
import '../../l10n/gen/app_localizations.dart';
import '../auth/data/auth_repository.dart';
import '../my_work/data/my_work_repository.dart';

/// The Home destination — new with the navigation change.
///
/// It answers the three questions a worker opens the app with, in the order
/// they ask them: *who am I signed in as*, *is my work safe*, and *what was I
/// in the middle of*. The capture grid keeps its own tab, because choosing a
/// tool is a different intent from checking on work already done — and mixing
/// the two is what made the old grid carry a status banner, a project chip and
/// a category filter all above the fold.
///
/// Reads once in [initState] rather than watching. The shell keeps every branch
/// alive, so a live query here would hold a subscription for the life of the
/// app — the same reasoning recorded in `my_work_screen.dart`. It refreshes
/// when the tab is returned to.
class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen>
    with RouteAware, WidgetsBindingObserver {
  String? _name;
  int _drafts = 0;
  int _pending = 0;
  int _attention = 0;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final repo = getIt<MyWorkRepository>();
    final auth = getIt<AuthRepository>();
    final user = await auth.sessionUser();
    final drafts = await repo.itemsFor(TriageTab.drafts);
    final pending = await repo.itemsFor(TriageTab.pending);
    final attention = await repo.needsAttentionCount();
    if (!mounted) return;
    setState(() {
      _name = _displayName(user);
      _drafts = drafts.length;
      _pending = pending.length;
      _attention = attention;
      _loaded = true;
    });
  }

  /// A name to greet, or null.
  ///
  /// `full_name` is what the Platform sends, but it is not guaranteed to be a
  /// name: seeded and self-registered accounts often carry the email address in
  /// it, and on hardware this greeted a worker with
  /// "Good morning, alhassansalim@gmail.com" across two lines of 20 dp bold —
  /// which is not a greeting, it is a database field. So an address is reduced
  /// to its local part, which is the closest thing to a name it contains, and a
  /// blank one falls back rather than rendering "Good morning, ".
  static String? _displayName(Map<String, dynamic>? user) {
    for (final key in ['full_name', 'first_name', 'email']) {
      final raw = (user?[key] as String?)?.trim();
      if (raw == null || raw.isEmpty) continue;
      final value = raw.contains('@') ? raw.split('@').first.trim() : raw;
      if (value.isNotEmpty) return value;
    }
    return null;
  }

  String _greeting(AppLocalizations l10n) {
    // Local wall-clock, deliberately: the greeting is about the worker's day,
    // not the server's.
    final hour = DateTime.now().hour;
    if (_name == null) return l10n.homeGreetingFallback;
    if (hour < 12) return l10n.homeGreetingMorning;
    if (hour < 17) return l10n.homeGreetingAfternoon;
    return l10n.homeGreetingEvening;
  }

  /// A count tile is a link to the tab it counts.
  ///
  /// `go`, not `push`: My Work is a bottom-nav branch, so the worker should
  /// arrive with that tab lit and the back gesture behaving as it does from
  /// any other branch — not on a second My Work stacked above Home.
  void _openMyWork(BuildContext context, TriageTab tab) =>
      context.go('/my-work?tab=${tab.queryValue}');

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return Scaffold(
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.gutter,
              AppSpacing.pinGap,
              AppSpacing.gutter,
              AppSpacing.sectionGap,
            ),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _greeting(l10n),
                          style: AppTextStyles.helper
                              .copyWith(color: AppColors.inkMuted),
                        ),
                        Text(
                          _name ?? l10n.homeYou,
                          style: AppTextStyles.screenTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.stackGap),
                  _Avatar(name: _name),
                ],
              ),
              const SizedBox(height: AppSpacing.pinGap),
              const SyncBadge(),
              const SizedBox(height: AppSpacing.stackGap),
              if (_loaded)
                Row(
                  children: [
                    Expanded(
                      child: _CountTile(
                        count: _drafts,
                        label: l10n.myWorkTabDrafts,
                        tone: _CountTone.neutral,
                        onTap: () => _openMyWork(context, TriageTab.drafts),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.tightGap),
                    Expanded(
                      child: _CountTile(
                        count: _pending,
                        label: l10n.myWorkTabPending,
                        tone: _CountTone.pending,
                        onTap: () => _openMyWork(context, TriageTab.pending),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.tightGap),
                    Expanded(
                      child: _CountTile(
                        count: _attention,
                        label: l10n.myWorkTabAttention,
                        tone: _CountTone.attention,
                        onTap: () =>
                            _openMyWork(context, TriageTab.needsAttention),
                      ),
                    ),
                  ],
                ),
              const SizedBox(height: AppSpacing.sectionGap),
              BigPrimaryButton(
                label: l10n.homeStartCapture,
                icon: Icons.add_rounded,
                onPressed: () => context.go('/capture'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.name});

  final String? name;

  String get _initials {
    final parts = (name ?? '').trim().split(RegExp(r'\s+'))
      ..removeWhere((p) => p.isEmpty);
    // Upper-cased in **both** branches. It was only upper-cased in the
    // two-word one, so a single-word name — which is what an email local part
    // reduces to — put a lowercase letter in the avatar. Seen on hardware.
    if (parts.isEmpty) return '·';
    if (parts.length == 1) {
      return parts.first.characters.take(1).toString().toUpperCase();
    }
    return (parts.first.characters.take(1).toString() +
            parts.last.characters.take(1).toString())
        .toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      decoration: const BoxDecoration(
        color: AppColors.primaryContainer,
        shape: BoxShape.circle,
      ),
      // Decorative: the name is already read out beside it, so announcing the
      // initials again would just be noise.
      child: ExcludeSemantics(
        child: Text(
          _initials,
          style: AppTextStyles.labelStrong
              .copyWith(color: AppColors.onPrimaryContainer),
        ),
      ),
    );
  }
}

enum _CountTone { neutral, pending, attention }

class _CountTile extends StatelessWidget {
  const _CountTile({
    required this.count,
    required this.label,
    required this.tone,
    required this.onTap,
  });

  final int count;
  final String label;
  final _CountTone tone;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // A count of zero is drawn neutral whatever its tone. "0 need a fix" is
    // good news, and colouring it red would put an alarm on an empty queue.
    final active = count > 0;
    final (fg, bg) = switch (tone) {
      _CountTone.pending when active => (
          AppColors.statusPending,
          AppColors.statusPendingBg
        ),
      _CountTone.attention when active => (
          AppColors.statusAttention,
          AppColors.statusAttentionBg
        ),
      _ => (AppColors.ink, AppColors.surfaceCard),
    };

    return Semantics(
      label: '$label: $count',
      button: true,
      excludeSemantics: true,
      // The ink sits *inside* the decorated box, above its fill: a Material
      // beneath the Container would splash under the card colour, invisibly.
      child: DecoratedBox(
        decoration: AppDecorations.card().copyWith(color: bg),
        child: Material(
          type: MaterialType.transparency,
          borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.stackGap,
                vertical: AppSpacing.stackGap,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('$count',
                      style: AppTextStyles.count.copyWith(color: fg)),
                  Text(
                    label,
                    maxLines: 2,
                    style: AppTextStyles.helper
                        .copyWith(color: AppColors.inkMuted),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
