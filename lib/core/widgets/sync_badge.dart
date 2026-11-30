import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../../l10n/gen/app_localizations.dart';
import '../sync/sync_cubit.dart';
import '../sync/sync_engine.dart';
import '../sync/sync_keys.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import '../theme/app_text_styles.dart';
import 'big_primary_button.dart';

/// The live sync chip (M-UI-006, BUILD_PLAN 5.5).
///
/// One line, always answering the same question: **has my work left this
/// phone?** Not "is the connection up", not "which stream is stale" — those
/// are a supervisor's questions, and they live one tap down in the details
/// sheet. Tapping the chip also starts a sync, because a worker who looks at
/// this chip is usually a worker who wants it to say something else.
///
/// Colour never carries meaning alone: every state has its own icon and its
/// own sentence, which is what makes it readable in direct sunlight and to a
/// colour-blind user (M-SYS-041).
class SyncBadge extends StatelessWidget {
  const SyncBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return BlocBuilder<SyncCubit, SyncStatus>(
      builder: (context, status) {
        final (bg, fg, icon, label) = _appearance(status, l10n);

        return Semantics(
          button: true,
          label: label,
          child: Material(
            color: bg,
            // The design's sync surfaces are pills with a border tinted from
            // their own status colour rather than a flat fill — enough edge to
            // read against a scrolling list without adding a second hue.
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppSpacing.radiusChip),
              side: BorderSide(color: fg.withValues(alpha: 0.27)),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(AppSpacing.radiusChip),
              onTap: () {
                // An expired session is the one outcome where syncing again and
                // showing stream freshness are both useless: nothing can be
                // pushed until the worker signs in, and until 12.1 this badge
                // was asking them to do something the app offered no way to do.
                // So it takes them there.
                if (status.outcome == SyncOutcome.signInNeeded) {
                  context.push('/reauth');
                  return;
                }
                context.read<SyncCubit>().syncNow();
                _openDetails(context);
              },
              child: Container(
                // `touchMin`, not a hand-picked 40. This is a chip with an
                // action on it — it starts a sync and opens the detail sheet —
                // which is the case the token names, and at 40 dp it was under
                // both the app's own 56 dp floor and M-SYS-041's 48 dp one.
                // Found by `accessibility_test.dart` in Phase 12.4: a number
                // typed in place of a token is invisible to review and to the
                // design system alike.
                height: AppSpacing.touchMin,
                padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.stackGap),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (status.running)
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: fg),
                      )
                    else
                      Icon(icon, size: 16, color: fg),
                    const SizedBox(width: AppSpacing.chipGap),
                    // Flexible: a long Hausa sentence shortens rather than
                    // pushing the project chip off the row.
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.chip.copyWith(color: fg),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Priority order is deliberate: something the worker must **do** outranks
  /// something the phone is waiting for, which outranks good news.
  (Color, Color, IconData, String) _appearance(
    SyncStatus status,
    AppLocalizations l10n,
  ) {
    if (status.needsAttention > 0) {
      return (
        AppColors.statusAttentionBg,
        AppColors.statusAttention,
        Icons.error_rounded,
        l10n.syncStatusNeedsAttention(status.needsAttention),
      );
    }
    if (status.running) {
      return (
        AppColors.statusPendingBg,
        AppColors.statusPending,
        Icons.sync_rounded,
        l10n.syncStatusSending,
      );
    }
    if (status.pending > 0) {
      final (bg, fg, icon) = switch (status.outcome) {
        SyncOutcome.signInNeeded => (
            AppColors.statusAttentionBg,
            AppColors.statusAttention,
            Icons.lock_outline_rounded,
          ),
        SyncOutcome.offline => (
            AppColors.statusPendingBg,
            AppColors.statusPending,
            Icons.cloud_off_rounded,
          ),
        // Attention colours, not waiting colours: nobody on this end can fix a
        // certificate by walking uphill, so this must not look like the ordinary
        // no-signal state a worker is trained to ignore.
        SyncOutcome.certificateProblem => (
            AppColors.statusAttentionBg,
            AppColors.statusAttention,
            Icons.gpp_bad_rounded,
          ),
        // Attention colours for the same reason: this is work waiting on a
        // person, not on a network, and the pending amber is the colour a worker
        // has learned to walk past.
        SyncOutcome.recordsRefused => (
            AppColors.statusAttentionBg,
            AppColors.statusAttention,
            Icons.error_outline_rounded,
          ),
        _ => (
            AppColors.statusPendingBg,
            AppColors.statusPending,
            Icons.schedule_rounded,
          ),
      };
      final label = switch (status.outcome) {
        SyncOutcome.signInNeeded => l10n.syncStatusSignIn,
        // "No signal" on a phone with four bars sends a worker walking uphill
        // hunting for a mast when the fault is at the other end. The engine
        // knows which it was; say it.
        SyncOutcome.offline when status.serverSilent =>
          l10n.syncStatusServerSilent,
        SyncOutcome.offline => l10n.syncStatusOffline,
        SyncOutcome.certificateProblem => l10n.syncStatusCertificate,
        SyncOutcome.serverProblem => l10n.syncStatusServerProblem,
        // Not "will try again": the records were taken off the outbox when they
        // were surfaced, so nothing is going to retry them. Saying otherwise put
        // this banner in direct contradiction with the My Work tab beside it.
        SyncOutcome.recordsRefused => l10n.syncStatusRecordsRefused,
        _ => l10n.syncStatusPending(status.pending),
      };
      return (bg, fg, icon, label);
    }
    return (
      AppColors.statusSyncedBg,
      AppColors.statusSynced,
      Icons.cloud_done_rounded,
      l10n.syncStatusOk,
    );
  }

  Future<void> _openDetails(BuildContext context) => openSyncDetails(context);
}

/// Opens [SyncDetailsSheet] over whatever is on screen.
///
/// Public because Settings offers the same thing (11.6): the sheet used to be
/// reachable only by tapping the sync badge on Home, which is not a place anybody
/// looks for "how is my data doing". One opener rather than two, so the
/// `BlocProvider.value` hand-off — the sheet needs the caller's [SyncCubit],
/// since a modal route does not inherit it — cannot be got right in one place and
/// wrong in the other.
Future<void> openSyncDetails(BuildContext context) =>
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(AppSpacing.radiusSheet)),
      ),
      builder: (sheetContext) => BlocProvider.value(
        value: context.read<SyncCubit>(),
        child: const SyncDetailsSheet(),
      ),
    );

/// Per-stream freshness and the last run's counts — the supervisor's view
/// (BUILD_PLAN 5.5). Reads the cursor rows' own timestamps, so what it shows
/// is when the *data* last changed hands, not when someone last tried.
class SyncDetailsSheet extends StatelessWidget {
  const SyncDetailsSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;

    return BlocBuilder<SyncCubit, SyncStatus>(
      builder: (context, status) => SafeArea(
        // Scrolls: the sheet grew a fourth block in 12.7 and overflowed by 47 px
        // at the test viewport's height — which is a real screen size, and the
        // same arithmetic bites a short handset or a worker running large text.
        // A bottom sheet cannot be trusted to have room, so it stops assuming.
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.gutter),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.syncDetailsTitle, style: textTheme.titleLarge),
              const SizedBox(height: AppSpacing.m),
              Text(
                status.lastPushAt == null
                    ? l10n.syncNeverSent
                    : l10n.syncLastSent(
                        relativeWhen(status.lastPushAt!, l10n)),
                style: textTheme.bodyLarge,
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                l10n.syncLastRun(status.lastPushed, status.lastPulled),
                style:
                    textTheme.bodyMedium?.copyWith(color: AppColors.inkMuted),
              ),
              const SizedBox(height: AppSpacing.m),
              for (final stream in PullStream.values)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.s),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(_streamLabel(stream, l10n),
                            style: textTheme.bodyLarge),
                      ),
                      Text(
                        status.streamFreshness[stream] == null
                            ? l10n.syncStreamNever
                            : relativeWhen(
                                status.streamFreshness[stream]!, l10n),
                        style: textTheme.bodyMedium
                            ?.copyWith(color: AppColors.inkMuted),
                      ),
                    ],
                  ),
                ),
              const Divider(height: AppSpacing.l),
              _SendNowAction(status: status),
              const Divider(height: AppSpacing.l),
              _RefetchAction(running: status.running),
            ],
          ),
        ),
      ),
    );
  }

  static String _streamLabel(PullStream stream, AppLocalizations l10n) =>
      switch (stream) {
        PullStream.schemas => l10n.syncStreamSchemas,
        PullStream.reference => l10n.syncStreamReference,
        PullStream.settlements => l10n.syncStreamSettlements,
        PullStream.inbox => l10n.syncStreamInbox,
      };
}

/// "Get forms and lists again" — the manual full re-pull (M-DATA-002).
///
/// Lives at the bottom of the sheet that already answers "how is my data
/// doing", because that is where somebody stands when they discover a form or a
/// ward is missing. It is not on the capture grid and not automatic: it costs a
/// full download of the reference set, which on a metered connection is the
/// worker's own money.
///
/// Says out loud that captures are unaffected. The nearest thing to this in any
/// worker's experience is "clear app data", which destroys them, and a person
/// who half-suspects that will never press it — leaving them stuck with the
/// missing form the button exists to fix.
class _RefetchAction extends StatelessWidget {
  const _RefetchAction({required this.running});

  /// A run is already in flight. Disabled rather than queued: pressing it twice
  /// asks for the whole reference set twice.
  final bool running;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;
    final cubit = context.read<SyncCubit>();
    final messenger = ScaffoldMessenger.of(context);

    return Semantics(
      button: true,
      enabled: !running,
      label: l10n.syncRefetch,
      child: InkWell(
        onTap: running
            ? null
            : () {
                // Fired, not awaited: the sheet closes on the same tap, and an
                // await here would outlive the context it came from. The banner
                // reports the run, which is where a worker looks anyway.
                cubit.refetchReferenceData().ignore();
                Navigator.of(context).pop();
                messenger.showSnackBar(
                  SnackBar(content: Text(l10n.syncRefetchStarted)),
                );
              },
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.s),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.cloud_download_rounded,
                color: running ? AppColors.inkMuted : AppColors.primary,
              ),
              const SizedBox(width: AppSpacing.m),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.syncRefetch,
                      style: textTheme.titleMedium?.copyWith(
                        color: running
                            ? AppColors.inkMuted
                            : AppColors.primary,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      l10n.syncRefetchBody,
                      style: textTheme.bodyMedium
                          ?.copyWith(color: AppColors.inkMuted),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "5 minutes ago" in the active language. Coarse on purpose — a worker never
/// needs seconds, and a phone whose clock is hours out (routine in the field)
/// should not be caught inventing precision.
String relativeWhen(DateTime at, AppLocalizations l10n, {DateTime? now}) {
  final elapsed = (now ?? DateTime.now()).difference(at);
  if (elapsed.inMinutes < 1) return l10n.syncWhenJustNow;
  if (elapsed.inHours < 1) return l10n.syncWhenMinutes(elapsed.inMinutes);
  if (elapsed.inDays < 1) return l10n.syncWhenHours(elapsed.inHours);
  return l10n.syncWhenDays(elapsed.inDays);
}

/// "Send now" — the explicit manual push (M-UI-006).
///
/// Pull-to-sync on Home and My Work already triggers a run, but neither *says*
/// it does: a worker who can see their capture is not going anywhere has no
/// control anywhere in the app that reads as "send this". Asked for directly
/// after a round where work sat on a handset for an hour — "allow me to
/// manually push to the backend" — and the honest reading of that request is
/// that a gesture nobody is told about is not a control.
///
/// It lives beside the freshness figures, because that is where somebody stands
/// when they are working out whether their day has left the phone. It states the
/// count it is about to send, so pressing it is a decision rather than a hope,
/// and it says captures are safe for the same reason the refetch action does:
/// the nearest thing in a worker's experience is a button that loses data.
class _SendNowAction extends StatefulWidget {
  const _SendNowAction({required this.status});

  final SyncStatus status;

  @override
  State<_SendNowAction> createState() => _SendNowActionState();
}

class _SendNowActionState extends State<_SendNowAction> {
  bool _sending = false;

  Future<void> _send() async {
    setState(() => _sending = true);
    // Through the cubit, so the banner's spinner and counts follow the same run
    // this button started rather than a second view of it.
    await context.read<SyncCubit>().syncNow();
    if (mounted) setState(() => _sending = false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;
    final waiting = widget.status.pending;
    // Disabled on an empty queue rather than hidden: a control that disappears
    // when it would do nothing leaves a worker hunting for it, and "nothing is
    // waiting" is itself the answer they came for.
    final busy = _sending || widget.status.running;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          waiting > 0
              ? l10n.syncSendNowWaiting(waiting)
              : l10n.syncNothingWaiting,
          style: textTheme.bodyLarge,
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          l10n.syncSendNowHint,
          style: textTheme.bodyMedium?.copyWith(color: AppColors.inkMuted),
        ),
        const SizedBox(height: AppSpacing.s),
        BigPrimaryButton(
          label: l10n.syncSendNow,
          icon: Icons.cloud_upload_rounded,
          busy: busy,
          onPressed: waiting > 0 && !busy ? _send : null,
        ),
      ],
    );
  }
}
