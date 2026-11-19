import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../core/constants/tools.dart';
import '../features/auth/presentation/device_wiped_screen.dart';
import '../features/auth/presentation/login_screen.dart';
import '../features/auth/presentation/reauth_screen.dart';
import '../features/auth/presentation/server_setup_screen.dart';
import '../features/auth/presentation/session_cubit.dart';
import '../features/auth/presentation/sync_gate_screen.dart';
import '../features/capture/placeholder_tool_screen.dart';
import '../features/capture/presentation/form_renderer_screen.dart';
import '../features/capture/supervisor_only_screen.dart';
import '../features/communities/communities_screen.dart';
import '../features/communities/community_detail_screen.dart';
import '../features/home/dashboard_screen.dart';
import '../features/home/home_screen.dart';
import '../features/lock/pin_setup_screen.dart';
import '../features/monitoring/presentation/pending_sheets_screen.dart';
import '../features/monitoring/presentation/supervision_report_screen.dart';
import '../features/more/more_screen.dart';
import '../features/my_work/data/my_work_repository.dart';
import '../features/my_work/my_work_screen.dart';
import '../features/my_work/presentation/sent_record_screen.dart';
import '../features/schedule/schedule_screen.dart';
import '../features/settings/about_screen.dart';
import '../features/settings/diagnostics_screen.dart';
import '../features/settings/org_profile_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/settings/storage_screen.dart';
import '../features/shell/app_shell.dart';
import '../features/splash/splash_screen.dart';
import '../features/stakeholders/stakeholders_screen.dart';
import '../features/tracker/domain/tracker_kind.dart';
import '../features/tracker/presentation/my_activities_screen.dart';

/// Navigation map per SRD-M §4.1: five top-level areas behind a stateful
/// bottom-nav shell; capture tools open full-screen above the shell.
///
/// Provisioning is redirect-driven off [SessionStage] (FR-M-001):
/// server → login → PIN → initial sync → Home. Once `ready`, the redirect
/// never sends the user back through setup — an expired session on an
/// established device is banner information, not a wall (AC-M-SYS-004-A).
GoRouter createRouter(SessionCubit session) {
  String? stageLocation(SessionStage stage) => switch (stage) {
        SessionStage.unknown => '/splash',
        SessionStage.needsServer => '/setup/server',
        SessionStage.needsLogin => '/setup/login',
        SessionStage.needsPin => '/setup/pin',
        SessionStage.needsInitialSync => '/setup/sync',
        SessionStage.wiped => '/wiped',
        SessionStage.ready => null,
      };

  return GoRouter(
    initialLocation: '/splash',
    refreshListenable: _StreamListenable(session.stream),
    redirect: (context, state) {
      final target = stageLocation(session.state.stage);
      final here = state.matchedLocation;

      if (target != null) return here == target ? null : target;
      // Ready: leave splash/setup for Home (PIN re-setup via Settings uses
      // /app-lock/setup, which stays reachable).
      //
      // Landing moved from `/capture` to `/home` with the navigation change.
      // The first thing a worker needs on opening the app is whether yesterday
      // went out and what they left unfinished — not a grid of fourteen tools,
      // which is a question they ask *after* that one. Capture is one tap away
      // and has its own tab.
      if (here == '/splash' || here.startsWith('/setup')) return '/home';
      return null;
    },
    routes: [
      GoRoute(
        path: '/splash',
        builder: (context, state) => const SplashScreen(),
      ),
      GoRoute(
        path: '/setup/server',
        builder: (context, state) => const ServerSetupScreen(),
      ),
      GoRoute(
        path: '/setup/login',
        builder: (context, state) => const LoginScreen(),
      ),
      // Deliberately OUTSIDE `/setup`: the redirect above sends a ready device
      // away from every `/setup/*` location, which is what made the login screen
      // unreachable and left "Sign in again to send" as advice with nothing
      // behind it (12.1). This is pushed by the sync badge, never redirected to,
      // and dismissing it returns the worker to what they were doing.
      GoRoute(
        path: '/reauth',
        builder: (context, state) => const ReauthScreen(),
      ),
      GoRoute(
        path: '/setup/pin',
        builder: (context, state) => const PinSetupScreen(),
      ),
      GoRoute(
        path: '/setup/sync',
        builder: (context, state) => const SyncGateScreen(),
      ),
      GoRoute(
        path: '/wiped',
        builder: (context, state) => const DeviceWipedScreen(),
      ),
      StatefulShellRoute.indexedStack(
        builder: (context, state, shell) => AppShell(shell: shell),
        branches: [
          StatefulShellBranch(routes: [
            GoRoute(
              path: '/home',
              builder: (context, state) => const DashboardScreen(),
            ),
          ]),
          StatefulShellBranch(routes: [
            GoRoute(
              path: '/capture',
              builder: (context, state) => const HomeScreen(),
            ),
          ]),
          StatefulShellBranch(routes: [
            GoRoute(
              path: '/communities',
              builder: (context, state) => const CommunitiesScreen(),
            ),
          ]),
          StatefulShellBranch(routes: [
            GoRoute(
              path: '/my-work',
              // `?tab=` picks the tab (Home's count tiles link here). Absent
              // or unrecognised → the default, never an error.
              builder: (context, state) => MyWorkScreen(
                initialTab:
                    TriageTab.fromQuery(state.uri.queryParameters['tab']),
              ),
            ),
          ]),
          StatefulShellBranch(routes: [
            GoRoute(
              path: '/more',
              builder: (context, state) => const MoreScreen(),
            ),
          ]),
        ],
      ),
      // Schedule and Settings left the bottom nav with the UI revamp and are
      // now pushed from More. Their paths are unchanged on purpose: they are
      // linked from elsewhere (the campaign gate points a worker at
      // `/schedule`), and silently moving a path would break those.
      //
      // As pushed routes they no longer retain state across tab switches, which
      // is the right trade — both are read-mostly screens whose content comes
      // from the last pull, and neither holds anything a worker is part-way
      // through.
      GoRoute(
        path: '/schedule',
        builder: (context, state) => const ScheduleScreen(),
      ),
      GoRoute(
        path: '/settings',
        builder: (context, state) => const SettingsScreen(),
      ),
      GoRoute(
        path: '/tool/:code',
        builder: (context, state) {
          final routeCode = state.pathParameters['code']!;
          final tool = toolByRouteCode(routeCode);
          // Schema-driven capture when the tool has a published schema
          // cached; the renderer itself falls back to the phase
          // placeholder when the schema hasn't synced yet.
          // A supervisor-only tool stays on the grid for everyone and refuses
          // at the door, rather than vanishing: a tool that is simply absent
          // is a tool nobody can ask about (M-MOB02-010, and the grid's own
          // rule that a tile never dead-ends).
          if (tool != null &&
              tool.supervisorOnly &&
              !context.read<SessionCubit>().state.mayScreen) {
            return SupervisorOnlyScreen(tool: tool);
          }
          // MON-01 is the corpus's one `mode: system` tool, and the only
          // behaviour class that is not a capture: a tracker row is a living
          // document edited repeatedly, so its document is published never to be
          // rendered and `FormRendererScreen` refuses it by design. The
          // special-case lives here, once, rather than as a null `schemaCode`
          // that would quietly show the phase placeholder for ever.
          // MON-01 and MON-03 are the corpus's `mode: system` tools and the only
          // behaviour class that is not a capture: a tracker row is a living document
          // edited repeatedly, so their documents are published never to be rendered
          // and `FormRendererScreen` refuses them by design. One branch for both,
          // keyed by the config, rather than a second `if` that would drift from it.
          final trackerConfig =
              tool == null ? null : TrackerKindConfig.forTool(tool.code);
          if (trackerConfig != null) {
            // `?community=` was already parsed below for the renderer and thrown away
            // here, so a community's shortcut opened the whole assigned list instead
            // of that community's activities.
            return MyActivitiesScreen(
              config: trackerConfig,
              communityId: state.uri.queryParameters['community'],
            );
          }
          return tool == null
              ? PlaceholderToolScreen(routeCode: routeCode)
              // `?community=` arrives from a community's tool shortcuts; the
              // renderer seeds the answer only when the draft has none.
              : FormRendererScreen(
                  tool: tool,
                  communityId: state.uri.queryParameters['community'],
                );
        },
      ),
      GoRoute(
        // MON-02's own-visit report (M-MON02-030). Keyed on the *submission*, not
        // on a server id: a visit is readable the moment it is captured and long
        // before it is reviewed, which is the whole point of "offline, own visits".
        path: '/supervision-report/:id',
        builder: (context, state) => SupervisionReportScreen(
          submissionId: state.pathParameters['id']!,
        ),
      ),
      GoRoute(
        // A record this device sent, read-only (mobile Phase 28). Keyed on the
        // submission like the MON-02 report, for the same reason.
        path: '/sent/:id',
        builder: (context, state) => SentRecordScreen(
          submissionId: state.pathParameters['id']!,
        ),
      ),
      GoRoute(
        path: '/communities/:id',
        builder: (context, state) => CommunityDetailScreen(
          communityId: state.pathParameters['id']!,
        ),
      ),
      GoRoute(
        path: '/communities/:id/stakeholders',
        builder: (context, state) => StakeholdersScreen(
          communityId: state.pathParameters['id']!,
        ),
      ),
      GoRoute(
        path: '/app-lock/setup',
        builder: (context, state) => const PinSetupScreen(),
      ),
      GoRoute(
        path: '/settings/diagnostics',
        builder: (context, state) => const DiagnosticsScreen(),
      ),
      GoRoute(
        path: '/settings/storage',
        builder: (context, state) => const StorageScreen(),
      ),
      // Every photographed sheet the server has not received, from the More tab —
      // until this existed a queued photograph could only be seen from inside the
      // form it was taken in.
      GoRoute(
        path: '/photos',
        builder: (context, state) => const PendingSheetsScreen(),
      ),
      GoRoute(
        path: '/settings/about',
        builder: (context, state) => const AboutScreen(),
      ),
      GoRoute(
        path: '/settings/organization',
        builder: (context, state) => const OrgProfileScreen(),
      ),
    ],
  );
}

/// Pokes go_router's redirect whenever the session stage moves.
class _StreamListenable extends ChangeNotifier {
  _StreamListenable(Stream<dynamic> stream) {
    _sub = stream.listen((_) => notifyListeners());
  }

  late final StreamSubscription<dynamic> _sub;

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }
}
