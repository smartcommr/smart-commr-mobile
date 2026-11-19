plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// `-PallowScreenshots` is gone, and so is the FLAG_SECURE it existed to lift:
// screenshots and screen recording now work on every build, unconditionally
// (2026-08-13, at Salim's instruction — MainActivity.kt records what was given
// up). A property whose only job was to turn off a flag nobody sets any more
// would be a switch wired to nothing.

android {
    namespace = "africa.ehealth.smart_commr"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "africa.ehealth.smart_commr"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // Each deploying organization signs its own build (P-ADR-002), so
            // there is no release key to ship here. Debug keys keep
            // `flutter run --release` working; docs/DEPLOYMENT_ANDROID.md is
            // where an organization is told to replace this.
            signingConfig = signingConfigs.getByName("debug")

            // R8 shrinks and obfuscates release builds, and it removes things
            // that are only ever reached by reflection. Without these rules the
            // release APK does not start at all — WorkManager's Room database
            // loses the constructor Room looks up by name (BUILD_PLAN 12.2).
            // proguard-rules.pro explains what each keep is for; read it before
            // adding to it.
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
