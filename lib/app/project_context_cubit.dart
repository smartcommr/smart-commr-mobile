import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../core/data/project_repository.dart';
import '../core/sync/sync_engine.dart';

/// App-wide project context (SRD-M §4.3 "ProjectContextBloc").
///
/// Every capture is stamped with the active project; the Home chip shows it
/// live and the switch sheet changes it. State is durable ([ProjectRepository]
/// keeps it in the encrypted KV store) and fully offline.
class ProjectContextState extends Equatable {
  const ProjectContextState({
    this.active,
    this.available = const [],
    this.lostProject = false,
  });

  final Project? active;
  final List<Project> available;

  /// A project that was selected is no longer available to this user, so the
  /// selection was dropped underneath them.
  ///
  /// Surfaced rather than swallowed. Silently switching a worker from the
  /// project they chose to whatever is left — which the auto-select rule below
  /// will do the moment two assignments become one — files their next capture
  /// somewhere they did not choose, and the chip is small enough that nobody
  /// notices until a supervisor asks why.
  final bool lostProject;

  @override
  List<Object?> get props => [active, available, lostProject];
}

class ProjectContextCubit extends Cubit<ProjectContextState> {
  ProjectContextCubit(this._repository, [SyncEngine? engine])
      : super(const ProjectContextState()) {
    // Assignments arrive over the wire, so the set this cubit holds goes stale
    // the moment a pull replaces it — and it used to be read exactly once, at
    // app start, with nothing to re-run it. That was survivable while
    // `ref_projects` meant "every project on the instance"; with assignments it
    // is wrong in both directions. A newly assigned worker could not see their
    // project until they force-quit the app, and a worker whose assignment was
    // revoked kept it selected and kept stamping captures with it.
    _runs = engine?.runs.listen((run) {
      if (!run.running) load();
    });
  }

  final ProjectRepository _repository;
  StreamSubscription<SyncRunState>? _runs;

  Future<void> load() async {
    final previous = state.active;
    final active = await _repository.activeProject();
    final available = await _repository.available();
    // **Changed**, not merely emptied. The repository clears a revoked choice
    // and then adopts the lone survivor if there is one, so the commonest
    // revocation — two projects down to one — leaves `active` non-null and
    // pointing somewhere new. Testing for null would report nothing at all in
    // exactly the case worth reporting: a worker moved from the project they
    // chose to one they did not, with the chip as the only evidence.
    final lost = previous != null && active?.id != previous.id;

    // The "one assigned project → choose it silently" rule used to live here
    // and now lives in [ProjectRepository.activeProject], so `active` above has
    // already had it applied. Keeping it here as well would make the choice a
    // property of *when this cubit last ran*, and everything else on the device
    // asks the repository directly.
    emit(ProjectContextState(
      active: active,
      available: available,
      lostProject: lost,
    ));
  }

  /// Selects a project, or reloads if the repository refuses it.
  ///
  /// The refusal is not theoretical: the sheet is built from a list that may be
  /// seconds old, and a pull between the tap and the write is all it takes.
  Future<void> select(Project project) async {
    if (!await _repository.setActive(project)) {
      await load();
      return;
    }
    emit(ProjectContextState(active: project, available: state.available));
  }

  /// Clears [ProjectContextState.lostProject] once the notice has been shown.
  void acknowledgeLoss() {
    if (!state.lostProject) return;
    emit(ProjectContextState(
        active: state.active, available: state.available));
  }

  @override
  Future<void> close() async {
    await _runs?.cancel();
    return super.close();
  }
}
