# R8 keep rules for the release build (BUILD_PLAN 12.2).
#
# WHY THIS FILE EXISTS, AND WHAT IT COST TO FIND OUT
# --------------------------------------------------
# Without it the release APK does not start. Not "runs slowly", not "misbehaves
# on some screen" — it dies in `handleBindApplication`, before a single line of
# Dart executes:
#
#   java.lang.RuntimeException: Unable to get provider
#     androidx.startup.InitializationProvider:
#     java.lang.NoSuchMethodException: androidx.work.impl.WorkDatabase_Impl.<init> []
#
# WorkManager registers itself through `androidx.startup`, and its own storage is
# a Room database. Room instantiates the generated `_Impl` subclass of every
# `@Database` **reflectively**, by looking up a no-argument constructor by name.
# R8 sees a class nobody calls, and removes the constructor. Reproduced on the
# physical Infinix X6837 and on an API-30 emulator, so it is R8's doing and not
# an OEM's.
#
# The reason this survived eleven phases is worth writing down: every on-device
# check this project has ever run installed a **debug** build, because that is
# what `tool/durability/adb_lib.sh` builds and what `flutter drive` produces.
# R8 does not run in debug. So the entire verified history of this app — every
# durability scenario, every Hausa walk, every sync round trip — was a claim about
# an artifact that is not the one a worker installs, and the difference was total.
#
# Keep this file minimal and specific. A blanket `-keep class **` would make the
# problem go away and take the shrinking with it, which is a 25 MB download
# turning into something a field worker pays for over a metered connection.

# --- Room, and therefore WorkManager -----------------------------------------
# The generated implementation of every @Database is constructed by name. This is
# the rule whose absence caused the crash above.
-keep class * extends androidx.room.RoomDatabase { <init>(); }
-keep @androidx.room.Database class * { <init>(); }

# WorkManager's own database, named explicitly as well as by the rule above: it is
# the one that actually broke, and a rule that says so survives someone
# "tidying up" the generic pair.
-keep class androidx.work.impl.WorkDatabase_Impl { <init>(); }

# androidx.startup discovers initializers from the manifest by class name.
-keep class * extends androidx.startup.Initializer { <init>(); }

# --- Flutter's own plugin registration ---------------------------------------
# Registrants are referenced from generated code and from the engine by name.
-keep class io.flutter.plugins.** { *; }
-keep class io.flutter.plugin.** { *; }

# --- SQLCipher ---------------------------------------------------------------
# The native library is loaded and bound by name (JNI), so the Java side of the
# binding cannot be renamed. This has not been observed to break — it is here
# because a JNI boundary is exactly the shape of thing R8 cannot see across, and
# finding out at the next release would cost what the crash above cost.
-keep class net.zetetic.database.** { *; }
-keep class net.sqlcipher.** { *; }

# --- Diagnosing the next one -------------------------------------------------
# R8 rewrites stack traces, so a release crash arrives as `z0.a.b(r8-map-id-…)`
# and is unreadable without the mapping. The mapping for each build is written to
#
#   build/app/outputs/mapping/release/mapping.txt
#
# and is worth keeping alongside any APK actually handed to a fleet — it is the
# only way to read a crash report from it afterwards.
