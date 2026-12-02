#!/bin/bash
# Builds the View-based test app (no Gradle, no libraries: the SDK's javac, d8, aapt2, zipalign and apksigner) into
# OUT/views-app.apk, signed with a key made there for it. Needs the Android SDK (ANDROID_HOME, or ~/Library/Android/sdk)
# with build-tools and the android-36 platform, and a JDK.
#
#   testapps/viewsapp/build.sh OUT
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=${1:?usage: build.sh OUT}
SDK=${ANDROID_HOME:-$HOME/Library/Android/sdk}
BT=$(ls -d "$SDK"/build-tools/* | sort -V | tail -1)
JAR=$SDK/platforms/android-36/android.jar
[[ -f "$JAR" ]] || { echo "error: $JAR is not there: install the android-36 platform" >&2; exit 1; }
mkdir -p "$OUT"
W=$(mktemp -d "$OUT/build.XXXXXX")
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/classes" "$W/dex" "$W/gen"
"$BT/aapt2" compile --dir "$HERE/res" -o "$W/res.zip"
"$BT/aapt2" link -I "$JAR" --manifest "$HERE/AndroidManifest.xml" --java "$W/gen" -o "$W/unsigned.apk" "$W/res.zip"
javac --release 11 -classpath "$JAR" -d "$W/classes" "$HERE"/src/dev/greenroom/viewsapp/*.java $(find "$W/gen" -name '*.java') 2>&1 | grep -v '^Note:' || true
"$BT/d8" --min-api 26 --lib "$JAR" --output "$W/dex" $(find "$W/classes" -name '*.class')
(cd "$W/dex" && zip -q "$W/unsigned.apk" classes.dex)
"$BT/zipalign" -f 4 "$W/unsigned.apk" "$W/aligned.apk"
[[ -f "$OUT/key.jks" ]] || keytool -genkeypair -keystore "$OUT/key.jks" -storepass android -keypass android -alias k \
  -keyalg RSA -keysize 2048 -validity 3650 -dname "CN=Greenroom test app" >/dev/null 2>&1
"$BT/apksigner" sign --ks "$OUT/key.jks" --ks-pass pass:android --key-pass pass:android --out "$OUT/views-app.apk" "$W/aligned.apk"
echo "$OUT/views-app.apk"
