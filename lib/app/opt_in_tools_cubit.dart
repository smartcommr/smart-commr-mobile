import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Whether the capture grid shows the [ToolDef.optIn] tools — today the weekly
/// and monthly reports (REP-01/02).
///
/// Per device and per install, like the language: this is a preference about
/// *this handset's* grid, not a fact about the worker that the server has an
/// opinion on. Nothing syncs, so it survives being offline and cannot be
/// undone by a pull.
///
/// **Default off.** A worker who has never opened Settings gets the shorter
/// grid, which is the point of the change — the two periodic reports are
/// filable on a handful of days a month and were crowding the three tools that
/// are filable on all of them.
///
/// A cubit rather than a read inside `_loadGrid`: the switch lives on a screen
/// the grid does not own, in another tab, so there is no pop to hang a refresh
/// on. Watching it means the grid is correct the moment the switch moves,
/// which is also how [LocaleCubit] behaves and for the same reason.
class OptInToolsCubit extends Cubit<bool> {
  OptInToolsCubit(this._prefs) : super(_prefs.getBool(_key) ?? false);

  static const _key = 'show_opt_in_tools';
  final SharedPreferences _prefs;

  Future<void> setVisible(bool visible) async {
    emit(visible);
    await _prefs.setBool(_key, visible);
  }
}
