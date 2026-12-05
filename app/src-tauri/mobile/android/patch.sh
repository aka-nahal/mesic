#!/usr/bin/env bash
# Run after `tauri android init` (gen/ is not committed): adds media-playback permissions,
# the network security config that allows http servers, and a compileSdk floor for plugins.
set -euo pipefail
cd "$(dirname "$0")/../.."
main=gen/android/app/src/main
manifest=$main/AndroidManifest.xml
mkdir -p "$main/res/xml"
cp mobile/android/network_security_config.xml "$main/res/xml/"
grep -q networkSecurityConfig "$manifest" ||
  sed -i 's|<application|<application android:networkSecurityConfig="@xml/network_security_config"|' "$manifest"
for p in INTERNET WAKE_LOCK FOREGROUND_SERVICE FOREGROUND_SERVICE_MEDIA_PLAYBACK POST_NOTIFICATIONS; do
  grep -q "android.permission.$p\"" "$manifest" ||
    sed -i "s|<application|<uses-permission android:name=\"android.permission.$p\" />\n    <application|" "$manifest"
done

# :tauri-android needs every module that depends on it to compile against API 36+, but
# third-party plugins (tauri-plugin-native-audio pins compileSdk = 34) live in the cargo
# registry, outside this repo. Raise their compileSdk from the root project via AGP's
# finalizeDsl hook, which runs after each module's own build script and before the DSL locks.
root=gen/android/build.gradle.kts
grep -q 'mesic: compileSdk floor' "$root" || cat >> "$root" <<'KTS'

// mesic: compileSdk floor (added by src-tauri/mobile/android/patch.sh)
val mesicMinCompileSdk = 36
subprojects {
    pluginManager.withPlugin("com.android.library") {
        extensions.configure<com.android.build.api.variant.LibraryAndroidComponentsExtension> {
            finalizeDsl { if ((it.compileSdk ?: 0) < mesicMinCompileSdk) it.compileSdk = mesicMinCompileSdk }
        }
    }
    pluginManager.withPlugin("com.android.application") {
        extensions.configure<com.android.build.api.variant.ApplicationAndroidComponentsExtension> {
            finalizeDsl { if ((it.compileSdk ?: 0) < mesicMinCompileSdk) it.compileSdk = mesicMinCompileSdk }
        }
    }
}
KTS
