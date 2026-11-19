package africa.ehealth.smart_commr

import android.content.Context
import android.os.BatteryManager
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    // FLAG_SECURE was set here until 2026-08-13, on every build, and is now set
    // on none. Removed at Salim's instruction.
    //
    // What that flag was doing, so nobody has to reconstruct it: it kept captured
    // community data out of the recents-screen preview and made screenshots and
    // screen recordings of this app impossible — by the person holding the phone
    // and by anything else running on it. That was M-SYS-002's teeth. Screens
    // showing household answers, names and phone numbers are now capturable on
    // every fleet handset.
    //
    // The build-time escape hatch (`-PallowScreenshots=true`, ALLOW_SCREENSHOTS)
    // went with it: with the flag gone unconditionally, a property that only ever
    // turned it off has nothing to do.
    //
    // Restoring it is two lines here plus `window.addFlags(FLAG_SECURE)`; see
    // docs/SECURITY_POSTURE.md, which records the decision rather than pretending
    // the protection is still there.

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
    }

    /**
     * Charging state, for the media upload preference (M-SYS-031, BUILD_PLAN 11.2b).
     *
     * Fifteen lines of Kotlin instead of `battery_plus`, and the reason is the
     * dependency tree rather than pride: that package pulls in three packages for
     * one boolean, and one of them (`upower`) is a **Linux DBus** library under
     * **MPL-2.0** — dead weight on a handset, and the first non-permissive licence
     * in a tree that is otherwise BSD/MIT/Apache. This app ships to Android only
     * (iOS is deferred by design) and 12.5's licence audit is a release gate, so a
     * Linux-only transitive copyleft dependency is a poor trade for `isCharging`.
     *
     * `BatteryManager.isCharging` is API 23+; minSdk here is 26.
     */
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, POWER_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isCharging" -> {
                        val manager =
                            getSystemService(Context.BATTERY_SERVICE) as? BatteryManager
                        // `null` rather than a guessed `false`: the Dart side treats
                        // "cannot tell" differently from "not charging" — it fails
                        // OPEN, because a photograph that never uploads is worse than
                        // a little battery spent.
                        result.success(manager?.isCharging)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    companion object {
        private const val POWER_CHANNEL = "africa.ehealth.smart_commr/power"
    }
}
