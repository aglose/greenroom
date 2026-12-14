#!/bin/bash
# The checks nothing runs by itself (docs/CHECKS.md), one after the other, each in a scratch folder of its own that
# is removed afterwards, with a line each: ok, FAIL or skip.
#
#   scripts/checks.sh [--quick | --all] [--keep] [--list] [NAME ...]
#
# NAME ...     only these (`sessions`, `map-impact`: a flag without its dashes and `-check`)
# --quick      only the ones that open no window and start no engine: about a minute
# --all        also the ones `scripts/bundle.sh --check` runs (CI), apart from its Python scripts
# --keep       leave the scratch folders (pictures, repositories, state) to look at; they are large
# --list       print the checks and how each would be started, and run nothing
#
# The program is .build/debug/Greenroom (`swift build` first), or GREENROOM_BIN. The engine and the test app are
# GREENROOM_ENGINE and GREENROOM_APK, or the ones scripts/fetch-engine.sh keeps in build/engine-cache, or the ones
# inside /Applications/Greenroom.app. GREENROOM_TEST_APK (an androidTest APK and, in GREENROOM_TEST_APP, the app it
# tests) and GREENROOM_SNAPSHOT_SPEC (a screenshot spec, a JSON file in a folder of its own) are fixtures the
# repository does not have: without them `tests` and `snapshots` are skipped. GREENROOM_PEER_APK is the second app of
# `shared`, which testapps/peerapp/build.sh builds with the Android SDK: without it `shared` is skipped.
#
# No check here uses the person's state folder: each keeps its state in its scratch folder (its DIR, or
# GREENROOM_STATE with --agent-check), and Engine.swift refuses one that has neither. That is the program's doing and
# not this script's, and a program built before it had that would run every check on the person's state: so the
# program is built here first (unless GREENROOM_BIN names another), and is then asked to refuse (`trusted`). The
# ones with a window show it
# on this Mac while they run, behind the others (--background). The logs of the checks that failed stay in the folder
# the last line names.
set -uo pipefail
# In a function, and left by the `exit` on its last line: the whole script is read before any of it runs, so editing
# it during a run changes nothing.
main() {
ROOT=$(cd "$(dirname "$0")/.." && pwd)
MODE=hand; KEEP=; LIST=; NAMES=()
while [[ $# -gt 0 ]]; do case "$1" in
  --quick) MODE=quick; shift ;;
  --all) MODE=all; shift ;;
  --keep) KEEP=1; shift ;;
  --list) LIST=1; shift ;;
  -h|--help) awk 'NR > 1 { if ($0 !~ /^#/) exit; sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
  -*) echo "unknown option $1" >&2; exit 2 ;;
  *) NAMES+=("$1"); shift ;;
esac; done

BIN=${GREENROOM_BIN:-$ROOT/.build/debug/Greenroom}
ENGINE=${GREENROOM_ENGINE:-}; APK=${GREENROOM_APK:-}
if [[ -z "$ENGINE" ]]; then
  # shellcheck disable=SC1091
  VERSION=$(source "$ROOT/engine.lock" && echo "$VERSION")
  for e in "$ROOT/build/engine-cache/$VERSION/tree" "/Applications/Greenroom.app/Contents/Resources/engine"; do
    if [[ -x "$e/apksim" ]]; then ENGINE=$e; break; fi
  done
fi
if [[ -z "$APK" && -n "$ENGINE" ]]; then
  for a in "$(dirname "$ENGINE")/testapp.apk" "$(dirname "$ENGINE")/engine-testapp.apk"; do
    if [[ -f "$a" ]]; then APK=$a; break; fi
  done
fi

# name | who | kind | most seconds | what else it needs
#   who: ci (bundle.sh --check runs it), hand
#   kind: plain   --NAME-check
#         dir     --NAME-check DIR                               no window; state, if any, in DIR
#         state   --agent-check --NAME-check, GREENROOM_STATE    no window
#         view    --background --NAME-check DIR                  a window of its own, no engine
#         win     --background --NAME-check DIR                  the app's window, no engine; state in DIR
#         winst   --background --agent-check --NAME-check DIR, GREENROOM_STATE
#         apk     --background --NAME-check DIR APK              the app's window and the engine; state in DIR
#         apkst   --background --agent-check --NAME-check DIR APK, GREENROOM_STATE
#         dirapk  --NAME-check DIR APK                           no window, the engine; state in DIR
#   what else: `flag=NAME` when the row is another way to start --NAME-check
CHECKS='
answers|hand|plain|60|
map-contract|hand|plain|60|
map-pairing|hand|plain|60|
map-layout|hand|plain|60|
jobs|hand|plain|60|
unreachable|ci|plain|60|
device-shape|ci|plain|60|
highlight|ci|plain|60|
tree|ci|plain|60|
logs|ci|plain|60|
qr|ci|plain|60|
inspector|ci|plain|60|
highlight-looks|hand|view|120|flag=highlight
git|ci|plain|120|
claude-scale|ci|plain|120|
connect|ci|dir|120|
t3|hand|dir|60|
map-store|hand|dir|60|
map-history|hand|dir|120|
map-share|hand|dir|120|
map-git|hand|dir|180|
map-export|hand|dir|180|
walk-defaults|hand|dir|60|
sign-in|hand|dir|60|
map-impact|hand|dir|120|
feedback|hand|state|60|
map-surface|hand|view|300|
map-navigator|hand|view|300|
map-detail|hand|view|300|
waiting|ci|winst|180|
attention|ci|winst|300|
review|ci|winst|300|
summary|ci|winst|300|
rail|hand|winst|300|
claude|hand|win|300|
resize|hand|win|120|
map-impact-live|hand|dirapk|900|flag=map-impact
scripts|ci|apk|900|
sessions|hand|apk|900|
builds|hand|apk|900|
main|hand|apk|900|
recipes|hand|apk|900|
recorder|hand|apk|900|
devhooks|hand|apk|900|
evidence|hand|apk|1800|
changes|hand|apk|1800|
replay|hand|apk|900|
map|hand|apk|1800|
map-signin|hand|apk|1800|
arrange|hand|apk|600|
shared|hand|apk|600|peer
matrix|hand|apk|600|
extras|hand|apk|600|
palette|hand|apk|600|
stage|hand|apk|600|
visual|hand|apk|600|
compare|hand|apk|600|
inspect|hand|apk|600|
highlight-dialog|hand|apk|300|
bars|hand|apk|300|
record|hand|apk|600|
motion|hand|apk|900|slow
mock|hand|apk|600|network
network|hand|apk|600|network
perf|hand|apkst|900|
inspector-perf|hand|apkst|600|
surface|hand|winst|300|
tests|hand|apk|1800|tests
snapshots|hand|apk|1800|snapshots
'

wanted() { # NAME WHO KIND
  if [[ ${#NAMES[@]} -gt 0 ]]; then
    local n; for n in "${NAMES[@]}"; do [[ "$n" == "$1" ]] && return 0; done; return 1
  fi
  case "$MODE" in
    all) return 0 ;;
    quick) [[ "$2" == hand ]] && case "$3" in plain|dir|state) return 0 ;; esac; return 1 ;;
    *) [[ "$2" == hand ]] ;;
  esac
}

LOGS=; FAILED=0; RAN=0; SKIPPED=0
BAD='(^|[^A-Za-z])FAIL([^A-Za-z]|$)|: failed$'
# A step that passed says ok first, and may quote a FAIL it expected (`review`: "ok   a fail keeps what was said:
# FAIL | ..."): that line is not a failure.
OK='^\[greenroom\] [A-Za-z0-9 -]+: ok '
SCRATCH=
cleanup() {
  # Whatever a check left running that names its scratch folder (an engine, a recipe), and the engine's standbys.
  if [[ -n "$SCRATCH" && -d "$SCRATCH" ]]; then
    stop_engines "$SCRATCH"
    [[ -n "$KEEP" ]] || rm -rf "$SCRATCH" 2>/dev/null || { sleep 2; rm -rf "$SCRATCH"; }
  fi
}
stop_engines() { # DIR
  local home
  if [[ -n "$ENGINE" ]]; then
    while IFS= read -r home; do
      APKSIM_HOME="$home" "$ENGINE/apksim" --stop-standbys >/dev/null 2>&1 || true
    done < <(find "$1" -maxdepth 4 -type d -name engine \( -path '*/engine-state/engine' -o -path '*/state/engine' \) 2>/dev/null)
  fi
  pkill -f "$1" 2>/dev/null || true
  # They take a moment to go and write until they have (a walk a check left running, the engine's cache).
  for _ in $(seq 50); do pgrep -f "$1" >/dev/null 2>&1 || break; sleep 0.2; done
  pkill -9 -f "$1" 2>/dev/null || true
}
other_walks() { # crawl.py processes writing a map that are not this check's
  pgrep -fl 'scripts/crawl\.py .* --out ' 2>/dev/null | grep -vc -- "${SCRATCH:-/nonexistent}" || true
}
pid=; log=; PROBE_HOME=
# The check itself first (or the program being asked to refuse): one with no window names no scratch folder on its
# command line, and `cleanup` finds a process by that. A job started in the background does not hear Ctrl-C itself.
# The check that was stopped said nothing worth keeping; the logs of ones that failed before it stay.
interrupted() {
  [[ -z "$pid" ]] || { kill "$pid" 2>/dev/null; sleep 0.5; kill -9 "$pid" 2>/dev/null; }
  [[ -z "$PROBE_HOME" ]] || rm -rf "$PROBE_HOME"
  cleanup
  [[ -z "$log" ]] || rm -f "$log"
  [[ -z "$LOGS" ]] || rmdir "$LOGS" 2>/dev/null
  exit 130
}
trap interrupted INT TERM
trap cleanup EXIT

# Whether the program keeps a check off the person's state. It is built from these sources here (a build with nothing
# to do takes a few seconds; the program's own time says nothing, as a build that changes no code leaves it), and it
# must refuse a check that has no folder of its own: asked with a home folder that is made up, so that a program
# which opens instead (one from before the refusal) opens there, and is stopped.
TRUSTED=
trusted() {
  [[ -z "$TRUSTED" ]] || return 0
  local status=
  if [[ -z "${GREENROOM_BIN:-}" ]]; then
    (cd "$ROOT" && swift build >/dev/null 2>&1) || { echo "error: swift build failed: run it to see why" >&2; return 1; }
  fi
  [[ -x "$BIN" ]] || return 0   # said by the caller
  PROBE_HOME=$(mktemp -d /tmp/grcheck-home.XXXXXX)
  CFFIXED_USER_HOME="$PROBE_HOME" "$BIN" --background --no-such-check >/dev/null 2>&1 &
  pid=$!
  for _ in $(seq 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
  if kill -0 "$pid" 2>/dev/null; then kill -9 "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; else wait "$pid" 2>/dev/null; status=$?; fi
  pid=
  rm -rf "$PROBE_HOME"; PROBE_HOME=
  if [[ "$status" != 2 ]]; then
    echo "error: $BIN does not refuse a check that has no state folder of its own (it is from before that): build these sources, or set GREENROOM_BIN to a build of them" >&2; return 1
  fi
  TRUSTED=1
}

# A name that is no check's is a mistake, not nothing to do.
for n in ${NAMES[@]+"${NAMES[@]}"}; do
  known=
  for row in $CHECKS; do [[ "${row%%|*}" == "$n" ]] && known=1; done
  [[ -n "$known" ]] || { echo "error: no check is called $n (--list prints them)" >&2; exit 2; }
done

for row in $CHECKS; do
  IFS='|' read -r name who kind limit needs <<< "$row"
  wanted "$name" "$who" "$kind" || continue
  flag="--$name-check"
  case "$needs" in flag=*) flag="--${needs#flag=}-check" ;; esac
  skip=
  case "$kind" in apk|apkst|dirapk)
    if [[ -z "$ENGINE" || -z "$APK" ]]; then skip="no engine: set GREENROOM_ENGINE and GREENROOM_APK, or run scripts/fetch-engine.sh"; fi ;;
  esac
  extra=()
  case "$needs" in
    tests) if [[ -z "${GREENROOM_TEST_APK:-}" ]]; then skip="needs GREENROOM_TEST_APK, an androidTest APK (and GREENROOM_TEST_APP, the app it tests)"; fi
           extra=("${GREENROOM_TEST_APK:-}") ;;
    snapshots) if [[ -z "${GREENROOM_SNAPSHOT_SPEC:-}" ]]; then skip="needs GREENROOM_SNAPSHOT_SPEC, a screenshot spec (JSON) in a folder of its own"; fi
               extra=("${GREENROOM_SNAPSHOT_SPEC:-}") ;;
    peer) if [[ -z "${GREENROOM_PEER_APK:-}" ]]; then skip="needs GREENROOM_PEER_APK, the second app (testapps/peerapp/build.sh builds it)"; fi
          extra=("${GREENROOM_PEER_APK:-}") ;;
  esac
  app=$APK; if [[ "$needs" == tests && -n "${GREENROOM_TEST_APP:-}" ]]; then app=$GREENROOM_TEST_APP; fi
  dir='$DIR'
  case "$kind" in
    plain)  cmd=("$BIN" "$flag") ;;
    dir)    cmd=("$BIN" "$flag" "$dir") ;;
    state)  cmd=("$BIN" --agent-check "$flag") ;;
    view)   cmd=("$BIN" --background "$flag" "$dir") ;;
    win)    cmd=("$BIN" --background "$flag" "$dir") ;;
    winst)  cmd=("$BIN" --background --agent-check "$flag" "$dir") ;;
    apk)    cmd=("$BIN" --background "$flag" "$dir" "$app" ${extra[@]+"${extra[@]}"}) ;;
    apkst)  cmd=("$BIN" --background --agent-check "$flag" "$dir" "$app") ;;
    dirapk) cmd=("$BIN" "$flag" "$dir" "$APK") ;;
  esac
  if [[ -n "$LIST" ]]; then
    env=; case "$kind" in state|winst|apkst) env='GREENROOM_STATE=$DIR/state ' ;; esac
    [[ "$needs" == slow ]] && env="GREENROOM_SLOW_MOTION=6 $env"
    printf '%-14s %-4s %s%s\n' "$name" "$who" "$env" "${cmd[*]/#$ROOT\//}"
    continue
  fi
  if [[ -n "$skip" ]]; then printf 'skip  %-14s %s\n' "$name" "$skip"; SKIPPED=$((SKIPPED + 1)); continue; fi
  trusted || exit 2   # builds it, when it is this checkout's
  [[ -x "$BIN" ]] || { echo "error: $BIN is not there: set GREENROOM_BIN to a program that is" >&2; exit 2; }
  [[ -n "$LOGS" ]] || LOGS=$(mktemp -d /tmp/greenroom-checks.XXXXXX)
  # Made before the check starts, and under /tmp as bundle.sh's are: a check resolves its DIR once, and a path under
  # /private that is not there yet resolves differently from the files made in it later (docs/CHECKS.md).
  SCRATCH=$(mktemp -d "/tmp/grcheck-$name.XXXXXX")
  cmd=("${cmd[@]/#\$DIR/$SCRATCH}")
  log="$LOGS/$name.log"
  # Walks of another Greenroom on this Mac (the person's, another agent's check): the app shares the Mac's simulators
  # among all of them, so a check that walks gets fewer and runs beside their load. Said when the check then fails.
  others=$(other_walks)
  started=$(date +%s)
  (
    export GREENROOM_ENGINE="$ENGINE"
    case "$kind" in state|winst|apkst) export GREENROOM_STATE="$SCRATCH/state" ;; esac
    [[ "$needs" == slow ]] && export GREENROOM_SLOW_MOTION=6
    exec "${cmd[@]}"
  ) > "$log" 2>&1 &
  pid=$!
  late=
  while kill -0 "$pid" 2>/dev/null; do
    if (( $(date +%s) - started > limit )); then
      late=1
      kill "$pid" 2>/dev/null; for _ in $(seq 20); do kill -0 "$pid" 2>/dev/null || break; sleep 0.5; done
      kill -9 "$pid" 2>/dev/null
      break
    fi
    sleep 1
  done
  wait "$pid" 2>/dev/null; status=$?; pid=
  took=$(( $(date +%s) - started ))
  [[ "$others" != 0 ]] || others=$(other_walks)
  # What a check says of a step that failed: the word FAIL in its line (not a stand-in's "BUILD FAILED"), or a last
  # line `failed`.
  bad=$(grep -E "$BAD" "$log" | grep -cvE "$OK" || true)
  if [[ -n "$late" ]]; then verdict="still running after $limit s, stopped"
  elif [[ "$status" != 0 ]]; then verdict="exit $status"
  elif [[ "$bad" != 0 ]]; then verdict="$bad failing line(s)"
  else verdict=; fi
  RAN=$((RAN + 1))
  if [[ -z "$verdict" ]]; then
    printf 'ok    %-14s %4d s\n' "$name" "$took"; rm -f "$log"
  else
    FAILED=$((FAILED + 1))
    printf 'FAIL  %-14s %4d s  %s\n' "$name" "$took" "$verdict"
    grep -E "$BAD|timed out" "$log" | grep -vE "$OK" | head -8 | cut -c1-300 | sed 's/^/        /'
    case "$kind" in apk|apkst|dirapk)
      [[ "$others" == 0 ]] || echo "        (another Greenroom was walking on this Mac meanwhile: run it again when none is, docs/CHECKS.md)" ;;
    esac
  fi
  log=; cleanup; SCRATCH=   # `log` first: `cleanup` can wait ten seconds for engines, and Ctrl-C there must not take a failed check's log
done

[[ -n "$LIST" ]] && exit 0
SKIPS=; [[ "$SKIPPED" == 0 ]] || SKIPS=", $SKIPPED skipped"
if [[ "$FAILED" == 0 ]]; then
  [[ -z "$LOGS" ]] || rmdir "$LOGS" 2>/dev/null
  echo "checks: $RAN ran, all ok$SKIPS"
else
  echo "checks: $FAILED of $RAN failed$SKIPS; their output is in $LOGS"
  exit 1
fi
}
main "$@"; exit
