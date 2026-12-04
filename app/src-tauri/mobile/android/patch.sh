#!/usr/bin/env bash
# Run after `tauri android init` (gen/ is not committed): adds media-playback permissions
# and the network security config that allows http servers.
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
