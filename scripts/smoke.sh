#!/bin/bash
# Verifies a built Greenroom.app's signatures and runs the training app through it headless, twice: as an agent's
# launch starts it, and streamed to the app as the workbench shows it. About half a minute.
#   scripts/smoke.sh [APP]      build/Greenroom.app by default
# scripts/bundle.sh runs it with --check and --smoke. release.yml runs it on the Developer ID build while Apple
# notarizes the disk image made from it: what is new there is the signature the engine has to load its libraries
# under, and the smoke took half a minute before the image could be made.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP=${1:-$ROOT/build/Greenroom.app}; C="$APP/Contents"
[[ -x "$C/MacOS/Greenroom" ]] || { echo "error: $APP is not a built Greenroom: run scripts/bundle.sh first" >&2; exit 1; }
codesign --verify --deep --strict "$APP" && echo "signature: ok"
unsigned=$(find "$APP" -type f \( -perm +111 -o -name '*.dylib' \) -exec sh -c 'file -b "$1" | grep -q Mach-O && ! codesign -dv "$1" 2>&1 | grep -q "flags=.*runtime" && echo "$1"' _ {} \;)
[[ -z "$unsigned" ]] || { echo "error: not signed with the hardened runtime:"; echo "$unsigned"; exit 1; }
# A bundle in a disposable clone still shares the installed app's state. Both runs must use a fresh engine
# folder, even when the caller has GREENROOM_STATE set. Only --agent-check makes Greenroom use that folder.
SMOKE_STATE=$(mktemp -d /tmp/grsmoke.XXXXXX)
trap 'rm -rf "$SMOKE_STATE"' EXIT
# Probe the refusal with a throwaway home and no engine, before trying the real APK.
for mode in --smoke --smoke-stream; do
  status=0
  result=$(CFFIXED_USER_HOME="$SMOKE_STATE" GREENROOM_ENGINE="$SMOKE_STATE/missing" GREENROOM_STATE="" \
    "$C/MacOS/Greenroom" "$mode" "$SMOKE_STATE/missing.apk" 2>&1) || status=$?
  [[ "$status" == 2 && "$result" == *"smoke runs require"* ]] || { echo "error: $mode did not refuse missing state"; exit 1; }
  echo "$mode refused missing state"
done
export GREENROOM_STATE="$SMOKE_STATE/state"
"$C/MacOS/Greenroom" --agent-check --smoke "$C/Resources/engine-testapp.apk" | tail -3
# The workbench's path: the screen streamed to the app as H.264 and decoded, input over the control channel.
"$C/MacOS/Greenroom" --agent-check --smoke-stream "$C/Resources/engine-testapp.apk" | tail -3
