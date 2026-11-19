import 'package:flutter/material.dart';

import '../../core/constants/tools.dart';
import '../../core/widgets/empty_state.dart';
import '../../l10n/gen/app_localizations.dart';

/// The door on a supervisor-only tool (MOB-02 today, MON-02 in Phase 9).
///
/// Says no, says who may, and says nothing about permissions or roles as codes
/// — a field worker who taps the screening tile has done nothing wrong and
/// needs one plain sentence, not an authorization error (M-SYS-020).
///
/// A refusal here is a courtesy, not the security boundary: the record itself is
/// gated server-side by `edit_community_mapping`, and the device fails open when
/// it does not yet know what this session may do.
class SupervisorOnlyScreen extends StatelessWidget {
  const SupervisorOnlyScreen({super.key, required this.tool});

  final ToolDef tool;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return Scaffold(
      appBar: AppBar(title: Text(tool.label(l10n))),
      body: EmptyState(
        icon: Icons.lock_outline_rounded,
        title: l10n.supervisorOnlyTitle,
        message: l10n.supervisorOnlyBody,
      ),
    );
  }
}
