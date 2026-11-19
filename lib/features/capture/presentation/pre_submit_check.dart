import 'package:flutter/widgets.dart';

import 'form_session.dart';

/// The outcome of a tool-specific check run just before Submit.
class PreSubmitOutcome {
  const PreSubmitOutcome.proceed([this.context = const {}]) : abort = false;
  const PreSubmitOutcome.abort()
      : abort = true,
        context = const {};

  /// True when the worker chose a different course (opening an existing
  /// record, say) and the capture must stay a draft.
  final bool abort;

  /// Decisions to carry into the submit transaction — see
  /// `SubmissionMaterializer`. Never merged into the payload the server
  /// validates.
  final Map<String, dynamic> context;
}

/// A check a tool runs before its capture is queued: MOB-04's duplicate
/// warning today, MOB-05's quadrant confirmation and REP-07's cross-checks
/// later. Checks warn and inform; only the worker aborts.
abstract interface class PreSubmitCheck {
  bool handles(String toolCode);

  Future<PreSubmitOutcome> run(BuildContext context, FormSession session);
}

/// The checks this build knows about, injected so the renderer stays
/// tool-agnostic.
class PreSubmitChecks {
  const PreSubmitChecks(this.checks);

  final List<PreSubmitCheck> checks;

  Future<PreSubmitOutcome> run(
    BuildContext context,
    String toolCode,
    FormSession session,
  ) async {
    final merged = <String, dynamic>{};
    for (final check in checks) {
      if (!check.handles(toolCode)) continue;
      if (!context.mounted) return const PreSubmitOutcome.abort();
      final outcome = await check.run(context, session);
      if (outcome.abort) return const PreSubmitOutcome.abort();
      merged.addAll(outcome.context);
    }
    return PreSubmitOutcome.proceed(merged);
  }
}
