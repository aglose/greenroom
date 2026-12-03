#!/bin/bash
# Builds the second app of a device two apps share, for --shared-check (no Gradle, no libraries: the SDK's javac, d8,
# aapt2, aidl, zipalign and apksigner) into
# OUT/peer-app.apk, signed with a key made there for it. Beside it OUT/quiet-app.apk: the same classes under the package
# dev.apksim.quiet with the service alone in its manifest (AndroidManifest-quiet.xml), an app with no launcher
# activity; and OUT/host-app.apk (AndroidManifest-host.xml, src-host): an app that targets 28 and binds that service in
# its first line. Needs the Android SDK (ANDROID_HOME, or ~/Library/Android/sdk) with build-tools and the android-36
# platform, and a JDK.
#
#   testapps/peerapp/build.sh OUT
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
# The app with no screen: its R is the peer's (--custom-package), as its classes are.
"$BT/aapt2" link -I "$JAR" --manifest "$HERE/AndroidManifest-quiet.xml" --custom-package dev.apksim.peer -o "$W/quiet-unsigned.apk" "$W/res.zip"
# The app that binds it at its start: a package and a class of its own, the peer's resources.
"$BT/aapt2" link -I "$JAR" --manifest "$HERE/AndroidManifest-host.xml" --custom-package dev.apksim.host --java "$W/gen-host" -o "$W/host-unsigned.apk" "$W/res.zip"
mkdir -p "$W/classes-host" "$W/dex-host"
javac --release 17 -classpath "$JAR" -d "$W/classes-host" "$HERE"/src-host/dev/apksim/host/*.java $(find "$W/gen-host" -name '*.java')
"$BT/d8" --min-api 26 --lib "$JAR" --output "$W/dex-host" $(find "$W/classes-host" -name '*.class')
(cd "$W/dex-host" && zip -q "$W/host-unsigned.apk" classes.dex)
"$BT/zipalign" -f 4 "$W/host-unsigned.apk" "$W/host-aligned.apk"
# The service's interface and its callback's (AIDL), as the test app has them: the two apps' copies must agree.
for f in "$HERE"/aidl/dev/apksim/peer/*.aidl; do "$BT/aidl" --lang=java -I "$HERE/aidl" -o "$W/gen" "$f"; done
javac --release 17 -classpath "$JAR" -d "$W/classes" "$HERE"/src/dev/apksim/peer/*.java $(find "$W/gen" -name '*.java') 2>&1 | grep -v '^Note:' || true
"$BT/d8" --min-api 26 --lib "$JAR" --output "$W/dex" $(find "$W/classes" -name '*.class')
(cd "$W/dex" && zip -q "$W/unsigned.apk" classes.dex && zip -q "$W/quiet-unsigned.apk" classes.dex)
"$BT/zipalign" -f 4 "$W/unsigned.apk" "$W/aligned.apk"
"$BT/zipalign" -f 4 "$W/quiet-unsigned.apk" "$W/quiet-aligned.apk"
[[ -f "$OUT/key.jks" ]] || keytool -genkeypair -keystore "$OUT/key.jks" -storepass android -keypass android -alias k \
  -keyalg RSA -keysize 2048 -validity 3650 -dname "CN=Greenroom test app" >/dev/null 2>&1
"$BT/apksigner" sign --ks "$OUT/key.jks" --ks-pass pass:android --key-pass pass:android --out "$OUT/quiet-app.apk" "$W/quiet-aligned.apk"
"$BT/apksigner" sign --ks "$OUT/key.jks" --ks-pass pass:android --key-pass pass:android --out "$OUT/host-app.apk" "$W/host-aligned.apk"
"$BT/apksigner" sign --ks "$OUT/key.jks" --ks-pass pass:android --key-pass pass:android --out "$OUT/peer-app.apk" "$W/aligned.apk"
echo "$OUT/peer-app.apk"
