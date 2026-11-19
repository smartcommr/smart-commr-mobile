import 'package:connectivity_plus/connectivity_plus.dart';

/// Connectivity as *information*, never as a gate (design system §1:
/// offline is a fact, not a condition). Used by the first-run flow — the
/// single place in the app allowed to require internet — and later by the
/// sync engine to pick push moments.
class ConnectivityService {
  ConnectivityService([Connectivity? connectivity])
      : _connectivity = connectivity ?? Connectivity();

  final Connectivity _connectivity;

  Future<bool> isOnline() async {
    final results = await _connectivity.checkConnectivity();
    return results.any((r) => r != ConnectivityResult.none);
  }

  Stream<bool> get onlineChanges => _connectivity.onConnectivityChanged
      .map((results) => results.any((r) => r != ConnectivityResult.none))
      .distinct();

  /// Whether the current connection is one a worker does **not** pay per
  /// megabyte for — the "Wi-Fi only" half of the media upload preference
  /// (M-SYS-031, BUILD_PLAN 11.2b).
  ///
  /// `null` means "cannot tell", which the preference treats as permission to
  /// upload. Never a bare `false` on an unrecognised interface: a new
  /// `ConnectivityResult` value arriving in a future `connectivity_plus` would
  /// otherwise silently strand every photograph on the fleet, and that failure
  /// would look like a broken uploader rather than a mis-read enum.
  ///
  /// `vpn` and `other` are deliberately unknown rather than guessed. A VPN says
  /// nothing about the interface underneath it, and guessing "unmetered" would
  /// spend somebody's data while guessing "metered" would strand the upload.
  Future<bool?> isUnmetered() async {
    final results = await _connectivity.checkConnectivity();
    if (results.isEmpty) return null;
    if (results.contains(ConnectivityResult.wifi) ||
        results.contains(ConnectivityResult.ethernet)) {
      return true;
    }
    if (results.contains(ConnectivityResult.mobile)) return false;
    return null;
  }
}
