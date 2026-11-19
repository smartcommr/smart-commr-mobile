import 'package:flutter/material.dart';

import '../../core/constants/tools.dart';
import '../../core/widgets/empty_state.dart';
import '../../l10n/gen/app_localizations.dart';

/// Stand-in for a tool that cannot be rendered, saying **which** of the two reasons it
/// is — because they are different facts and only one of them is the worker's problem.
///
/// * **Not built yet** — no `schemaCode` in the registry. Names the BUILD_PLAN phase it
///   ships in, which is what this screen has always done.
/// * **Built, but this device has no document for it** — a `schemaCode` the renderer
///   could not find in `formSchemas`. It used to say "arrives in build phase 13" of a
///   tool that is built, published and waiting on the wire, which is a screen lying
///   about a state a sync would fix.
///
/// The second is rare now that `SeedLoader` bundles the published documents, but it is
/// still reachable — a tool published after this build shipped, on a device that has
/// not pulled schemas since.
class PlaceholderToolScreen extends StatelessWidget {
  const PlaceholderToolScreen({super.key, required this.routeCode});

  final String routeCode;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final tool = toolByRouteCode(routeCode);
    final awaitingSync = tool?.schemaCode != null;

    return Scaffold(
      appBar: AppBar(
        title: Text(tool?.label(l10n) ?? routeCode.toUpperCase()),
      ),
      body: EmptyState(
        icon: tool?.icon ?? Icons.construction_rounded,
        title: awaitingSync ? l10n.formNotSyncedTitle : l10n.comingSoonTitle,
        // The when, not the why: never "you are offline" (M-UI-006).
        message: awaitingSync
            ? l10n.formNotSyncedBody
            : l10n.comingSoonBody(tool?.phase ?? 0),
      ),
    );
  }
}
