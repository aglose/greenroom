#!/bin/bash
# Builds build/Greenroom.app: the Swift app, the apksim engine inside it, everything signed with the hardened runtime.
#   scripts/bundle.sh [--identity NAME|-] [--engine DIR --testapp APK] [--version X.Y.Z] [--variant release|debug] [--check|--smoke]
# --variant    debug: build/Greenroom Debug.app, a copy to install beside the release: its own name, bundle id, orange
#              icon and window line, its own state folder (Application Support/Greenroom Debug), and no updates
# --identity   a codesign identity, or "-" to sign ad hoc. By default, this Mac's Apple Development identity if it has
#              one, else ad hoc. A team identity keeps the same designated requirement from build to build, so the
#              Keychain goes on trusting each new build with the variables it keeps; an ad hoc one is pinned to the
#              build's hash, so every new build asks for every variable again.
# --engine     an unpacked apksim release to bundle instead of the one engine.lock names (with --testapp)
# GREENROOM_BUILD  the build number (CFBundleVersion, which Sparkle compares); the commit count by default
# GREENROOM_SWIFT_FLAGS  more flags for `swift build` (word-split)
# --check      afterwards, run the bundled training app headless through the app and verify the signatures
# --smoke      only the start of --check (scripts/smoke.sh): the signatures, and the training app run through the app
#              twice, about half a minute. release.yml runs scripts/smoke.sh itself, while Apple notarizes the image.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
IDENTITY=; ENGINE=; TESTAPP=; VERSION=0.1.0; CHECK=; VARIANT=release
while [[ $# -gt 0 ]]; do case "$1" in
  --identity) IDENTITY=$2; shift 2 ;;
  --engine) ENGINE=$2; shift 2 ;;
  --testapp) TESTAPP=$2; shift 2 ;;
  --version) VERSION=$2; shift 2 ;;
  --variant) VARIANT=$2; shift 2 ;;
  --check) CHECK=1; shift ;;
  --smoke) CHECK=smoke; shift ;;
  *) echo "unknown option $1" >&2; exit 2 ;;
esac; done
[[ "$VARIANT" == release || "$VARIANT" == debug ]] || { echo "error: --variant is release or debug" >&2; exit 2; }
if [[ -z "$IDENTITY" ]]; then
  IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development: /{print $2; exit}')
  [[ -n "$IDENTITY" ]] || IDENTITY=-
fi

[[ -z "$ENGINE" || -f "$TESTAPP" ]] || { echo "error: --testapp APK is required with --engine" >&2; exit 1; }

# Signing, inner to outer. Every Mach-O gets the hardened runtime; only the engine's java gets entitlements
# (JIT, and executable memory for the Android libraries it loads). Library validation stays on with a real
# identity, so the libraries packed inside jars are signed in place too. An ad hoc signature has no team, so
# there library validation has to be off.
SIGN=(codesign --force --sign "$IDENTITY" --options runtime)
JAVA_ENT=Resources/engine-java.entitlements
# A secure timestamp only for distribution (it asks Apple's server); a local development build needs none.
if [[ "$IDENTITY" == - ]]; then JAVA_ENT=Resources/engine-java.dev.entitlements
elif ! security find-identity -v -p codesigning | grep -F "$IDENTITY" | grep -q '"Apple Development: '; then SIGN+=(--timestamp); fi

cd "$ROOT"
# The engine is fetched, copied and signed in a folder beside the app while swift builds, then moved into it: it does
# not depend on the app's binary. One after the other, it took 8 to 21 s before the build in the release runs to
# v0.29.0 and most of the 19 to 35 s after it.
mkdir -p "$ROOT/build"
STAGE=$(mktemp -d "$ROOT/build/engine.XXXXXX")
ENGINE_JOB=
trap '[[ -z "$ENGINE_JOB" ]] || kill "$ENGINE_JOB" 2>/dev/null; rm -rf "$STAGE"' EXIT
stage_engine() {
  if [[ -z "$ENGINE" ]]; then
    local cache; cache=$("$ROOT/scripts/fetch-engine.sh"); ENGINE="$cache/tree"; TESTAPP="$cache/testapp.apk"
  fi
  [[ -x "$ENGINE/apksim" && -f "$ENGINE/work/release" ]] || { echo "error: $ENGINE is not an apksim release" >&2; exit 1; }
  local e="$STAGE/engine" n=0 jar entry tmp f
  cp -Rc "$ENGINE" "$e"
  chmod -R u+w "$e"   # a release's JDK files are read-only; signing rewrites them
  xattr -cr "$e"
  for jar in "$e"/work/lib/*.jar "$e"/work/*.jar; do
    for entry in $(unzip -Z1 "$jar" 2>/dev/null | grep -E '\.(dylib|jnilib)$' || true); do
      tmp=$(mktemp -d)
      (cd "$tmp" && unzip -q "$jar" "$entry" && "${SIGN[@]}" "$entry" 2>/dev/null && zip -q "$jar" "$entry")
      rm -rf "$tmp"; n=$((n+1))
    done
  done
  while IFS= read -r f; do
    file -b "$f" | grep -q Mach-O || continue
    if [[ "$f" == */jre/bin/java ]]; then "${SIGN[@]}" --entitlements "$JAVA_ENT" "$f" 2>/dev/null
    else "${SIGN[@]}" "$f" 2>/dev/null; fi
    n=$((n+1))
  done < <(find "$e" -type f \( -perm +111 -o -name '*.dylib' -o -name '*.jnilib' \))
  printf 'ENGINE_VERSION=%q TESTAPP=%q ENGINE_SIGNED=%q\n' "$(tr -d '[:space:]' < "$ENGINE/work/release")" "$TESTAPP" "$n" > "$STAGE/ready"
}
stage_engine > "$STAGE/log" 2>&1 &
ENGINE_JOB=$!
# Line tables, not full debug information: the dSYM serves crash symbolication (scripts/symbolicate.sh: function, file
# and line, inlined frames included), which needs no types or variables. Measured on this Mac on 3 December 2026, the
# whole-module build took 236 s instead of 286 s, most of it in the optimizer, which no longer carries every variable;
# on GitHub's in release.yml, with the slowest expressions typed as well, 651 s instead of 690 s.
# File by file, not the whole module at once, as CI has compiled since #61: the files compile on every core rather
# than one, and a release is compiled as the build CI checked. On GitHub's 3-core Macs, release.yml's job run both ways
# at once compiled in 6:25 against 11:01 and took 14:19 against 19:19. The checks that time the app's own work
# (claude-scale, map-pairing, inspector, recent-labels, map-navigator, perf) measured the same either way on this Mac,
# and the binary is half a megabyte smaller.
# shellcheck disable=SC2086  # word-split on purpose
swift build -c release --arch arm64 -Xswiftc -gline-tables-only -Xswiftc -no-whole-module-optimization ${GREENROOM_SWIFT_FLAGS:-}
wait "$ENGINE_JOB" || { cat "$STAGE/log" >&2; echo "error: the engine could not be fetched or signed" >&2; exit 1; }
ENGINE_JOB=
cat "$STAGE/log" >&2
# shellcheck disable=SC1091  # written by stage_engine above
source "$STAGE/ready"
if [[ "$VARIANT" == debug ]]; then APP="$ROOT/build/Greenroom Debug.app"; else APP="$ROOT/build/Greenroom.app"; fi; C="$APP/Contents"
rm -rf "$APP"; mkdir -p "$C/MacOS" "$C/Resources"
BIN_PATH=$(swift build -c release --arch arm64 --show-bin-path)
cp "$BIN_PATH/Greenroom" "$C/MacOS/Greenroom"
if [[ "$VARIANT" == release ]]; then
  # Extract DWARF symbols for crash offset symbolication (scripts/symbolicate.sh), then strip debug info from the shipped binary.
  DSYM="$ROOT/build/Greenroom.app.dSYM"
  rm -rf "$DSYM" "$ROOT/build"/Greenroom-*.dSYM.zip
  dsymutil "$BIN_PATH/Greenroom" -o "$DSYM"
  ditto -c -k --norsrc --keepParent "$DSYM" "$ROOT/build/Greenroom-$VERSION.dSYM.zip"
  strip -S "$C/MacOS/Greenroom"
fi
# Sparkle (in-app updates). Its XPC services are only for sandboxed apps; without them it installs through Autoupdate.
mkdir -p "$C/Frameworks"
ditto "$BIN_PATH/Sparkle.framework" "$C/Frameworks/Sparkle.framework"
rm -rf "$C/Frameworks/Sparkle.framework/Versions/B/XPCServices" "$C/Frameworks/Sparkle.framework/XPCServices"
sed -e "s/@VERSION@/$VERSION/" -e "s/@BUILD@/${GREENROOM_BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}/" \
    -e "s/@ENGINE@/$ENGINE_VERSION/" Resources/Info.plist > "$C/Info.plist"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$C/Resources/"
mkdir -p "$C/Resources/Icons"
for icon in studio-bay liquid-glass spotlight; do
  [[ -f "Resources/Icons/$icon.icns" ]] && cp "Resources/Icons/$icon.icns" "$C/Resources/Icons/$icon.icns"
done
if [[ "$VARIANT" == debug ]]; then
  # Its own app to macOS (bundle id: preferences, permissions), to the person (name, icon) and to Greenroom (the
  # variant key: the state folder and the title badge). No feed or reports endpoint: debug builds stay local.
  PB=/usr/libexec/PlistBuddy
  $PB -c "Set :CFBundleIdentifier io.github.aglose.greenroom.debug" -c "Set :CFBundleName Greenroom Debug" \
      -c "Set :CFBundleDisplayName Greenroom Debug" -c "Add :GreenroomVariant string debug" \
      -c "Delete :SUFeedURL" -c "Delete :SUPublicEDKey" "$C/Info.plist"
  $PB -c "Delete :GreenroomReportsURL" "$C/Info.plist" 2>/dev/null || true
  # Its links are greenroom-debug://, so a greenroom:// link always opens the release.
  $PB -c "Set :CFBundleURLTypes:0:CFBundleURLSchemes:0 greenroom-debug" \
      -c "Set :CFBundleURLTypes:0:CFBundleURLName io.github.aglose.greenroom.debug.link" "$C/Info.plist"
  # Opening an .apk or .apkrec by double-click stays the release's: the debug copy only offers itself.
  i=0; while $PB -c "Print :CFBundleDocumentTypes:$i" "$C/Info.plist" >/dev/null 2>&1; do
    $PB -c "Set :CFBundleDocumentTypes:$i:LSHandlerRank Alternate" "$C/Info.plist"; i=$((i+1))
  done
  cp Resources/AppIcon-debug.icns "$C/Resources/AppIcon.icns"
  for icon in studio-bay liquid-glass spotlight; do
    [[ -f "Resources/Icons/$icon-debug.icns" ]] && cp "Resources/Icons/$icon-debug.icns" "$C/Resources/Icons/$icon.icns"
  done
fi
cp "$TESTAPP" "$C/Resources/engine-testapp.apk"
cp -R Resources/recipes "$C/Resources/recipes"
# The greenroom command (the Connect screen links it into a folder on the PATH) and the skill it writes for
# harnesses without the plugin: the plugin's own files, so the two never differ.
mkdir -p "$C/Resources/bin" "$C/Resources/skill"
install -m 755 plugin/bin/greenroom "$C/Resources/bin/greenroom"
install -m 644 plugin/skills/verify/SKILL.md "$C/Resources/skill/SKILL.md"
chmod -R u+w "$APP"
xattr -cr "$APP"
# The engine, signed while swift built (above): a rename, the staging folder being beside the app.
mv "$STAGE/engine" "$C/Resources/engine"
rm -rf "$STAGE"
n=$ENGINE_SIGNED
# Sparkle's nested programs, then the framework (its own order, per Sparkle's documentation).
SP="$C/Frameworks/Sparkle.framework"
for f in "$SP/Versions/B/Autoupdate" "$SP/Versions/B/Updater.app" "$SP"; do "${SIGN[@]}" "$f" 2>/dev/null; n=$((n+1)); done
# The app itself: no entitlements with a real identity. Ad hoc, library validation off (greenroom.dev.entitlements):
# an ad hoc signature has no team, so validation would refuse the app's own Sparkle.framework. (No comments inside
# an entitlements file: AMFI's parser refuses them.) Errors show: a failure here stops the script.
if [[ "$IDENTITY" == - ]]; then "${SIGN[@]}" --entitlements Resources/greenroom.dev.entitlements "$APP"
else "${SIGN[@]}" "$APP"; fi
echo "signed $n binaries and the app as: $IDENTITY"
echo "$APP ($(du -sh "$APP" | cut -f1)), engine $ENGINE_VERSION"

if [[ -n "$CHECK" ]]; then
  # The signatures, and the training app run through the app twice.
  "$ROOT/scripts/smoke.sh" "$APP"
  if [[ "$CHECK" == smoke ]]; then echo "smoke: ok (the rest of --check was not run)"; exit 0; fi
  # The checks from made-up answers first, seconds in all, with nothing beside them: git's and Claude Code's
  # sessions' time themselves.
  # Releases from candidates: which candidate a tag promotes, and what it checks of one, on made-up commits, runs and
  # files (scripts/promote-release.py).
  promote_out=$(python3 "$ROOT/scripts/promote-release.py" self-test 2>&1) || { echo "$promote_out"; echo "error: promote-release self-test failed"; exit 1; }
  echo "promote-release: ok ($(grep -c '] ok ' <<< "$promote_out") steps)"
  # The stage's "Can't reach" notice: which addresses it names and why, from made-up network rows.
  "$C/MacOS/Greenroom" --unreachable-check | tail -1
  # The body a screen is drawn in: fixed landscape displays keep their corners, a turned phone stays a phone.
  "$C/MacOS/Greenroom" --device-shape-check | tail -1
  # The engine's accessibility tree, view hierarchy and windows, and the lines the tree tool makes of them, from made-up answers.
  "$C/MacOS/Greenroom" --tree-check | tail -1
  # What the logs tool answers: a tag, a minimum level, a regex or only its capture group, long lines cut, from made-up lines.
  "$C/MacOS/Greenroom" --logs-check | tail -1
  # QR codes on made-up screens: decoded where they are drawn, in reading order; only an http(s) link goes to the browser.
  "$C/MacOS/Greenroom" --qr-check | tail -1
  # The inspector's rows: keys, filters and the differences it applies to its outline, from made-up answers.
  "$C/MacOS/Greenroom" --inspector-check | tail -1
  # What an agent points out on a screen: a mark follows its node, and a path of steps goes on as the person does them.
  "$C/MacOS/Greenroom" --highlight-check | tail -1
  # The sidebar's Recent rows: a pull request first, then built here or fetched and the branch; a redraw reads no file.
  "$C/MacOS/Greenroom" --recent-labels-check | tail -1
  # Git's turns: a caller's call beside a scan of every worktree, and a timeout that holds with the thread pool full.
  "$C/MacOS/Greenroom" --git-check | tail -1
  # Claude Code's sessions, thousands of them: joining them and reading them again cost in step with their number.
  "$C/MacOS/Greenroom" --claude-scale-check | tail -1
  # The agent interface, as an agent uses it.
  CONNECT_DIR=; PLAIN_STATE=; SCRIPTS_DIR=; WAITING_DIR=; ATTENTION_DIR=; REVIEW_DIR=; SUMMARY_DIR=; SESSIONS_LOG=; SESSIONS=
  # The temporary folders go on failure too. A sessions check still running is stopped, and waited for while its own
  # cleanup quits its app and removes its folder.
  trap 'if [[ -n "$SESSIONS" ]]; then kill "$SESSIONS" 2>/dev/null || true; wait "$SESSIONS" 2>/dev/null || true; fi
        rm -rf "$CONNECT_DIR" "$PLAIN_STATE" "$SCRIPTS_DIR" "$WAITING_DIR" "$ATTENTION_DIR" "$REVIEW_DIR" "$SUMMARY_DIR" "$SESSIONS_LOG"' EXIT
  # The agent tied to its worktree's session: two worktrees, a state folder of its own. In main's last eight build jobs,
  # all in the Mac runner's VM, it took 10:04 to 12:29 of 19 to 24 minutes, after 3:41 to 4:22 of the checks below.
  # It runs beside them, and its lines are printed when it is over. It walks, and none of them walks or only looks
  # (docs/CHECKS.md): a check that does goes after the wait for it.
  SESSIONS_LOG=$(mktemp /tmp/grsessions.XXXXXX)
  "$ROOT/scripts/mcp-check.py" "$C/MacOS/Greenroom" "$C/Resources/engine-testapp.apk" --sessions > "$SESSIONS_LOG" 2>&1 &
  SESSIONS=$!
  # Per-device app data, variables (in memory) and scripts with gr, against real simulators, in a state folder of its own.
  SCRIPTS_DIR=$(mktemp -d /tmp/grscripts.XXXXXX)
  scripts_out=$("$C/MacOS/Greenroom" --background --scripts-check "$SCRIPTS_DIR" "$C/Resources/engine-testapp.apk" | grep '^\[greenroom\] scripts:' || true)
  echo "$scripts_out" | grep -E 'FAIL|done|failed' || true
  grep -q 'scripts: done' <<< "$scripts_out" || { echo "error: the scripts check failed"; echo "$scripts_out"; exit 1; }
  APKSIM_HOME="$SCRIPTS_DIR/scripts-check/engine-state/engine" "$C/Resources/engine/apksim" --stop-standbys >/dev/null 2>&1 || true
  # (A state folder of its own: another copy of the app on this Mac must not be met halfway through.)
  PLAIN_STATE=$(mktemp -d /tmp/grplain.XXXXXX)
  GREENROOM_STATE="$PLAIN_STATE" "$ROOT/scripts/mcp-check.py" "$C/MacOS/Greenroom" "$C/Resources/engine-testapp.apk"
  # Connect Claude Code, against a stand-in claude (the real one is never run).
  CONNECT_DIR=$(mktemp -d /tmp/grconnect.XXXXXX)
  "$C/MacOS/Greenroom" --connect-check "$CONNECT_DIR" | tail -3
  # The window's checks below print their failing steps too (a lone "FAIL" said nothing of which), and their verdict.
  # The stage with no device on it: it waits for an agent, and File > Run an APK… is the only drop target.
  WAITING_DIR=$(mktemp -d /tmp/grwaiting.XXXXXX)
  GREENROOM_STATE="$WAITING_DIR/state" "$C/MacOS/Greenroom" --background --agent-check --waiting-check "$WAITING_DIR" | awk '/FAIL|timed out/ || /check: PASS/'
  # The sidebar by what sessions need: groups, counts, the Dock badge and the notification, from stand-in sessions.
  ATTENTION_DIR=$(mktemp -d /tmp/grattention.XXXXXX)
  GREENROOM_STATE="$ATTENTION_DIR/state" "$C/MacOS/Greenroom" --background --agent-check --attention-check "$ATTENTION_DIR" | awk '/FAIL|timed out/ || /check: PASS/'
  # The review side: the session panel in each state, Approve and Request Changes, and Merge through a stand-in gh.
  REVIEW_DIR=$(mktemp -d /tmp/grreview.XXXXXX)
  GREENROOM_STATE="$REVIEW_DIR/state" "$C/MacOS/Greenroom" --background --agent-check --review-check "$REVIEW_DIR" | awk '/FAIL|timed out/ || /check: PASS/'
  # The Summary window's record: what a session took, the person's time by a clock the check moves, issues from a stand-in gh.
  SUMMARY_DIR=$(mktemp -d /tmp/grsummary.XXXXXX)
  GREENROOM_STATE="$SUMMARY_DIR/state" "$C/MacOS/Greenroom" --background --agent-check --summary-check "$SUMMARY_DIR" | awk '/FAIL|timed out/ || /check: PASS/'
  # The Claude Code plugin: its manifests, and its launcher script serving MCP through this app.
  "$ROOT/scripts/plugin-check.py" "$APP"
  sessions_exit=0; wait "$SESSIONS" || sessions_exit=$?
  SESSIONS=
  cat "$SESSIONS_LOG"
  [[ $sessions_exit == 0 ]] || { echo "error: mcp-check --sessions failed"; exit 1; }
fi
