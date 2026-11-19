#!/usr/bin/env bash
# SMART CoMM-R — one-time project bootstrap.
#
# Materializes the Android platform shell (gradle wrapper etc.), pins the
# API 26 floor (M-NFR-002), writes the manifest with field permissions,
# fetches packages and runs code generation.
#
# Prerequisites: Flutter SDK (stable, >= 3.24) on PATH.
# Usage:         bash tool/bootstrap.sh
#
# Per-org forks may override the identity before running:
#   ORG=ng.myorg APP_NAME=smart_commr bash tool/bootstrap.sh
set -euo pipefail
cd "$(dirname "$0")/.."

ORG="${ORG:-africa.ehealth}"
APP_NAME="${APP_NAME:-smart_commr}"

echo "==> flutter create (fills missing Android files only)"
flutter create --org "$ORG" --project-name "$APP_NAME" --platforms android .

echo "==> Pinning minSdk 26 (Android 8.0 floor, M-NFR-002)"
if [ -f android/app/build.gradle.kts ]; then
  perl -pi -e 's/minSdk = flutter\.minSdkVersion/minSdk = 26/' android/app/build.gradle.kts
elif [ -f android/app/build.gradle ]; then
  perl -pi -e 's/minSdkVersion flutter\.minSdkVersion/minSdkVersion 26/' android/app/build.gradle
fi

echo "==> Writing AndroidManifest.xml (permissions + app label)"
cat > android/app/src/main/AndroidManifest.xml <<'EOF'
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <!-- Sync engine (background only — the UI never touches the network) -->
    <uses-permission android:name="android.permission.INTERNET"/>
    <!-- GeoPoint capture at submission moments only; no tracking (SAD §9.5) -->
    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION"/>
    <uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION"/>
    <!-- Attendance sheet photos, photo fields (M-MON04-030) -->
    <uses-permission android:name="android.permission.CAMERA"/>
    <!-- Voice-note affordance on long-text fields (M-SYS-041) -->
    <uses-permission android:name="android.permission.RECORD_AUDIO"/>
    <uses-permission android:name="android.permission.POST_NOTIFICATIONS"/>

    <application
        android:label="SMART CoMM-R"
        android:name="${applicationName}"
        android:icon="@mipmap/ic_launcher">
        <activity
            android:name=".MainActivity"
            android:exported="true"
            android:launchMode="singleTop"
            android:taskAffinity=""
            android:theme="@style/LaunchTheme"
            android:configChanges="orientation|keyboardHidden|keyboard|screenSize|smallestScreenSize|locale|layoutDirection|fontScale|screenLayout|density|uiMode"
            android:hardwareAccelerated="true"
            android:windowSoftInputMode="adjustResize">
            <meta-data
              android:name="io.flutter.embedding.android.NormalTheme"
              android:resource="@style/NormalTheme"/>
            <intent-filter>
                <action android:name="android.intent.action.MAIN"/>
                <category android:name="android.intent.category.LAUNCHER"/>
            </intent-filter>
        </activity>
        <meta-data
            android:name="flutterEmbedding"
            android:value="2"/>
    </application>
</manifest>
EOF

echo "==> flutter pub get"
flutter pub get

echo "==> Code generation (drift database)"
dart run build_runner build --delete-conflicting-outputs

echo "==> Localizations (en, ha)"
flutter gen-l10n

echo
echo "Bootstrap complete. Next:"
echo "  flutter analyze && flutter test"
echo "  flutter run                                   # dev"
echo "  flutter build apk --dart-define=INSTANCE_URL=https://your.instance   # org build"
