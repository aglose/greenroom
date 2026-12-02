#!/bin/bash
# A Mac of the owner's as a CI runner for ci.yml's `build`, ahead of GitHub's own Macs (docs/MAC-RUNNER.md).
#   scripts/mac-runner/host.sh image      build the VM image the jobs run in (once, and again for a new Xcode)
#   scripts/mac-runner/host.sh install    copy these scripts out of the checkout and start the runner at login
#   scripts/mac-runner/host.sh uninstall  stop it, delete its VM and tell ci.yml the Mac is off
#   scripts/mac-runner/host.sh status     what it is doing, and what ci.yml is told
#   scripts/mac-runner/host.sh run        the loop itself, in the foreground (what `install` starts)
#
# Each job gets a VM of its own: a copy of the image (a clone on APFS, so it costs no disk until it is written to),
# started when a job is queued for the Mac and deleted after it. A job never sees the Mac's files or another job's
# leftovers, the checks' windows open on the VM's screen and not the owner's, and the network check has the VM's
# root and its own ~/Library/Application Support/Greenroom, where on the Mac itself it would need the owner's
# password and move the owner's state aside. The VM is registered for one job (a just-in-time runner), so nothing in
# it outlives the job. No VM waits for work: one that did held 8 GB of the Mac's memory all day (measured: a
# footprint of 8.2 GB and 5% of a core, idle), so between jobs there is only this loop, asking GitHub every ten
# seconds whether a job is queued for the Mac.
#
# GitHub has no "this runner, or else that one": a job names its runner when it is queued and waits for it. So the
# Mac says whether it is free in the repository variable MAC_RUNNER ({"state": "idle", "at": seconds}), written here
# once a minute while it is, and ci.yml's `changes` job sends `build` to the Mac only when that says idle and is
# under three minutes old. Asleep, off, on battery or busy, the Mac says so or says nothing, and the job goes to
# GitHub's macos-15 as before.
#
# Needs tart (the VMs), gh signed in as the repository's owner (registering a runner and writing the variable are
# the owner's to do) and Xcode in /Applications (copied into the image).
set -euo pipefail

REPO=${GREENROOM_RUNNER_REPO:-aglose/greenroom}
BASE=${GREENROOM_RUNNER_BASE:-ghcr.io/cirruslabs/macos-tahoe-base:latest}   # macOS 26; GitHub's builds are what tries macOS 15
IMAGE=greenroom-runner          # the image: the base, Xcode and the login item
JOB=greenroom-runner-job        # the copy a job runs in
LABEL=greenroom-mac             # ci.yml: runs-on [self-hosted, greenroom-mac]
CPUS=${GREENROOM_RUNNER_CPUS:-6}
MEMORY_MB=${GREENROOM_RUNNER_MEMORY_MB:-8192}
DISK_GB=${GREENROOM_RUNNER_DISK_GB:-80}
STATE="$HOME/Library/Application Support/greenroom-mac-runner"
SHARE="$STATE/share"            # what the VM is shown, read-only
AGENT_LABEL=dev.greenroom.mac-runner
PLIST="$HOME/Library/LaunchAgents/$AGENT_LABEL.plist"
HERE=$(cd "$(dirname "$0")" && pwd)
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

log() { echo "$(date '+%F %T') $*"; }
die() { echo "error: $*" >&2; exit 1; }

# gh as the repository's owner, whichever account is the active one: another account's token cannot register a runner.
ghx() { GH_TOKEN=$(gh auth token -h github.com -u "${REPO%%/*}") gh "$@"; }

# What ci.yml reads. A failure is not an error: unwritten, the variable goes stale and jobs go to GitHub's Macs.
publish() { # STATE
  ghx variable set MAC_RUNNER -R "$REPO" --body "{\"state\":\"$1\",\"at\":$(date +%s)}" >/dev/null 2>&1 || log "could not write MAC_RUNNER"
}

on_power() { pmset -g batt | head -1 | grep -q "AC Power"; }
vm() { tart exec "$JOB" "$@" 2>/dev/null; }

# GitHub stops giving jobs to a runner some weeks behind the newest, so the runner is not part of the image: the
# newest one is kept in the shared folder (looked for once a day) and each VM unpacks it.
fetch_runner() {
  local stamp="$STATE/runner-checked" have want
  [[ -f "$SHARE/actions-runner.tar.gz" && -n $(find "$stamp" -mtime -1 2>/dev/null) ]] && return 0
  want=$(ghx api repos/actions/runner/releases/latest --jq .tag_name 2>/dev/null) || want=
  have=$(cat "$STATE/runner-version" 2>/dev/null || true)
  if [[ -n "$want" && ( "$want" != "$have" || ! -f "$SHARE/actions-runner.tar.gz" ) ]]; then
    log "fetching GitHub's runner $want"
    rm -rf "$STATE/runner-download"; mkdir -p "$STATE/runner-download"
    if ghx release download "$want" -R actions/runner -p "actions-runner-osx-arm64-${want#v}.tar.gz" -D "$STATE/runner-download"; then
      mv "$STATE/runner-download"/*.tar.gz "$SHARE/actions-runner.tar.gz"; echo "$want" > "$STATE/runner-version"
    fi
    rm -rf "$STATE/runner-download"
  fi
  [[ -f "$SHARE/actions-runner.tar.gz" ]] || return 1
  touch "$stamp"
}

# A VM that died before its job leaves its registration behind, offline. One that is online is another loop's.
forget_runners() {
  local id
  for id in $(ghx api "repos/$REPO/actions/runners" --jq ".runners[] | select((.name | startswith(\"$LABEL-\")) and .status == \"offline\") | .id" 2>/dev/null); do
    ghx api -X DELETE "repos/$REPO/actions/runners/$id" >/dev/null 2>&1 || true
  done
}

drop_vm() {
  tart stop "$JOB" --timeout 10 >/dev/null 2>&1 || true
  tart delete "$JOB" >/dev/null 2>&1 || true
}

# Whether a job queued for this Mac is waiting. Asked every ten seconds, so it is asked conditionally: to a list that
# has not changed GitHub answers "not modified", which does not count against the owner's 5000 requests an hour
# (their own tools share them), and the last answer stands. A run is `queued` while any of its jobs waits for a
# runner; only then are its jobs read.
ETAG=''; WAITING=1
queued_for_mac() {
  local out code id
  out=$(ghx api -i ${ETAG:+-H "If-None-Match: $ETAG"} "repos/$REPO/actions/runs?status=queued&per_page=30" 2>/dev/null) || true
  code=$(head -1 <<< "$out" | awk '{print $2}')
  [[ "$code" == 304 ]] && return "$WAITING"
  [[ "$code" == 200 ]] || { ETAG=''; return 1; }   # no network, or GitHub's trouble: nothing is known
  ETAG=$(grep -i -m1 '^etag:' <<< "$out" | sed 's/^[^:]*: *//' | tr -d '\r')
  WAITING=1
  for id in $(sed '1,/^[[:space:]]*$/d' <<< "$out" | jq -r '.workflow_runs[].id' 2>/dev/null); do
    if ghx api "repos/$REPO/actions/runs/$id/jobs" --jq ".jobs[] | select(.status == \"queued\" and (.labels | index(\"$LABEL\"))) | .id" 2>/dev/null | grep -q .; then
      WAITING=0; break
    fi
  done
  return "$WAITING"
}

run() {
  tart list --source local --quiet | grep -qx "$IMAGE" || die "no VM image named $IMAGE: run '$0 image' first"
  mkdir -p "$SHARE"
  # The VM runs these from the shared folder, so a change to them needs no new image.
  cp "$HERE/vm-agent.sh" "$HERE/job-started.sh" "$SHARE/"; chmod 755 "$SHARE"/*.sh
  local vmpid='' awake='' failures=0 last=0 now
  trap 'trap - EXIT; [[ -z "$awake" ]] || kill "$awake" 2>/dev/null; drop_vm; publish off; rm -f "$SHARE/jitconfig"; log "stopped"' EXIT
  trap 'exit 0' INT TERM
  log "started"
  while :; do
    drop_vm; rm -f "$SHARE/jitconfig"
    if ! fetch_runner; then log "GitHub's runner could not be fetched"; sleep 60; continue; fi
    # Between jobs: say the Mac is free, once a minute, and ask whether a job has come.
    until queued_for_mac; do
      now=$(date +%s)
      if (( now - last >= 60 )); then
        # On battery the Mac offers nothing: a build is a quarter of an hour of six cores.
        if on_power; then publish idle; else publish battery; fi
        last=$now
      fi
      sleep 10
    done
    publish busy; last=0
    forget_runners
    local name jit
    name="$LABEL-$(date +%s)"
    jit=$(ghx api -X POST "repos/$REPO/actions/runners/generate-jitconfig" -f name="$name" -F runner_group_id=1 \
      -f "labels[]=self-hosted" -f "labels[]=$LABEL" -f work_folder=_work --jq .encoded_jit_config 2>/dev/null) || jit=
    if [[ -z "$jit" ]]; then log "GitHub did not register a runner (is gh signed in as ${REPO%%/*}?)"; sleep 60; continue; fi
    (umask 077; printf '%s' "$jit" > "$SHARE/jitconfig")
    tart clone "$IMAGE" "$JOB"
    tart run --no-graphics --no-audio --no-clipboard --dir="runner:$SHARE:ro" "$JOB" >/dev/null 2>&1 &
    vmpid=$!
    caffeinate -is -w "$vmpid" & awake=$!   # the Mac stays awake for the job
    log "$name: a job is queued, VM started"
    local state=starting since; since=$(date +%s)
    while kill -0 "$vmpid" 2>/dev/null; do
      sleep 3
      now=$(date +%s)
      case "$state" in
        starting)
          if vm grep -q "Listening for Jobs" /tmp/greenroom-runner.log; then
            state=listening; since=$now; failures=0; rm -f "$SHARE/jitconfig"
          elif (( now - since > 300 )); then
            log "$name: the runner did not come up in five minutes"; vm tail -5 /tmp/greenroom-runner.log || true; break
          fi ;;
        listening)
          if vm test -e /tmp/greenroom-job-started; then
            state=busy; since=$now; log "$name: the job started"
          elif (( now - since > 180 )); then
            log "$name: no job came in three minutes (cancelled, or another runner's)"; break
          fi ;;
        busy)
          # ci.yml gives a job 30 minutes; a VM still up after 90 is not coming back by itself.
          (( now - since < 5400 )) || { log "$name: still up after 90 minutes, stopped"; break; } ;;
      esac
    done
    [[ "$state" != busy ]] || log "$name: the job ended after $(( ($(date +%s) - since) / 60 )) min"
    kill "$awake" 2>/dev/null || true; awake=''
    if [[ "$state" == starting ]]; then
      # The job still waits for the Mac, so the next round tries again: slowly, once it has failed three times.
      failures=$((failures + 1)); (( failures < 3 )) || { log "$failures VMs in a row did not start: waiting ten minutes"; sleep 600; }
    fi
  done
}

# The image: the base, this Mac's Xcode, and a login item that starts vm-agent.sh from the shared folder. Xcode is
# copied from /Applications and not downloaded: a download needs an Apple ID, and the base image with Xcode in it is
# 66 GB to fetch where this is 27.
image() {
  local xcode=${1:-/Applications/Xcode.app}
  [[ -d "$xcode/Contents/Developer" ]] || die "$xcode is not Xcode"
  tart list --source local --quiet | grep -qx "$IMAGE" && die "there is an image named $IMAGE already: 'tart delete $IMAGE' first"
  local build="$IMAGE-build"
  tart delete "$build" >/dev/null 2>&1 || true
  log "cloning $BASE (fetched first if it is not here: 25 GB)"
  tart clone "$BASE" "$build"
  # The base's disk has 15 GB free: Xcode and one build would fill it. A sparse file, so only what is written counts.
  tart set "$build" --cpu "$CPUS" --memory "$MEMORY_MB" --disk-size "$DISK_GB"
  tart run --no-graphics --no-audio "$build" >/dev/null 2>&1 &
  local pid=$!
  trap 'tart stop "'"$build"'" >/dev/null 2>&1 || true' EXIT
  for _ in $(seq 120); do tart exec "$build" true 2>/dev/null && break; sleep 2; done
  tart exec "$build" true || die "the VM did not come up"
  log "copying Xcode $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$xcode/Contents/version.plist") into the image"
  # As a tar stream, not through a shared folder: a macOS 26 guest reads every symbolic link in a shared Xcode as
  # "Too many levels of symbolic links" (a macOS 15 one only now and then). Its signature then says it came whole.
  tar -C "$(dirname "$xcode")" -cf - "$(basename "$xcode")" | tart exec -i "$build" sudo -n tar -xpf - -C /Applications ||
    die "Xcode was not copied into the VM"
  [[ "$(basename "$xcode")" == Xcode.app ]] || tart exec "$build" sudo -n mv "/Applications/$(basename "$xcode")" /Applications/Xcode.app
  tart exec "$build" codesign --verify /Applications/Xcode.app || die "Xcode in the VM is not whole"
  tart exec -i "$build" /bin/bash -s <<'VM' || die "the image's setup failed in the VM (above)"
set -euo pipefail
# The disk grew; the volume has to be told (the second says "must be different" when the first already did it).
# Its name differs between macOS versions, so it is asked for.
store=$(diskutil info -plist / | plutil -extract APFSPhysicalStores.0.APFSPhysicalStore raw -)
(yes || true) | sudo -n diskutil repairDisk "${store%s*}" >/dev/null
sudo -n diskutil apfs resizeContainer "$store" 0 >/dev/null 2>&1 || true
df -h / | tail -1
sudo -n xcode-select -s /Applications/Xcode.app/Contents/Developer
sudo -n xcodebuild -license accept
sudo -n xcodebuild -runFirstLaunch
xcodebuild -version
mkdir -p ~/Library/LaunchAgents
cat > ~/Library/LaunchAgents/dev.greenroom.vm-agent.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>dev.greenroom.vm-agent</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>-c</string>
    <string>for _ in $(seq 120); do [ -x "/Volumes/My Shared Files/runner/vm-agent.sh" ] &amp;&amp; exec "/Volumes/My Shared Files/runner/vm-agent.sh"; sleep 1; done</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
</dict>
</plist>
PLIST
VM
  # (`set -e` ends the function there if the VM's script failed, and the trap stops the VM.)
  tart exec "$build" sudo -n /sbin/shutdown -h now >/dev/null 2>&1 || true
  wait "$pid" 2>/dev/null || true
  trap - EXIT
  tart rename "$build" "$IMAGE"
  log "the image is $IMAGE ($(tart list --source local | awk -v n="$IMAGE" '$2 == n {print $5 " GB on disk"}'))"
}

install() {
  tart list --source local --quiet | grep -qx "$IMAGE" || die "no VM image named $IMAGE: run '$0 image' first"
  ghx api "repos/$REPO/actions/runners" >/dev/null || die "gh cannot list $REPO's runners: sign in as ${REPO%%/*} (gh auth login)"
  # Out of the checkout: a branch switched under a running loop would change what it runs.
  mkdir -p "$STATE/bin" "$SHARE" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
  cp "$HERE/host.sh" "$HERE/vm-agent.sh" "$HERE/job-started.sh" "$STATE/bin/"; chmod 755 "$STATE/bin"/*.sh
  cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$AGENT_LABEL</string>
  <key>ProgramArguments</key>
  <array><string>/bin/bash</string><string>$STATE/bin/host.sh</string><string>run</string></array>
  <key>EnvironmentVariables</key>
  <dict><key>GREENROOM_RUNNER_REPO</key><string>$REPO</string></dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>60</integer>
  <key>ProcessType</key><string>Background</string>
  <key>StandardOutPath</key><string>$HOME/Library/Logs/greenroom-mac-runner.log</string>
  <key>StandardErrorPath</key><string>$HOME/Library/Logs/greenroom-mac-runner.log</string>
</dict>
</plist>
EOF
  launchctl bootout "gui/$(id -u)/$AGENT_LABEL" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$PLIST"
  echo "started; its log is ~/Library/Logs/greenroom-mac-runner.log"
}

uninstall() {
  launchctl bootout "gui/$(id -u)/$AGENT_LABEL" 2>/dev/null || true
  rm -f "$PLIST"
  drop_vm; publish off
  echo "stopped. The image stays ('tart delete $IMAGE' frees its disk), and so does $STATE"
}

status() {
  launchctl print "gui/$(id -u)/$AGENT_LABEL" 2>/dev/null | grep -E '^\s+(state|pid) =' || echo "not installed"
  echo "VMs:"; tart list --source local | grep -E "Name|$IMAGE" || true
  echo "ci.yml is told: $(ghx variable get MAC_RUNNER -R "$REPO" 2>/dev/null || echo nothing) (now $(date +%s))"
  ghx api "repos/$REPO/actions/runners" --jq '.runners[] | "runner \(.name): \(.status)\(if .busy then ", in a job" else "" end)"' 2>/dev/null || true
  tail -5 "$HOME/Library/Logs/greenroom-mac-runner.log" 2>/dev/null || true
}

case "${1:-}" in
  image) shift; image "$@" ;;
  install) install ;;
  uninstall) uninstall ;;
  status) status ;;
  run) run ;;
  *) sed -n '2,7p' "$0"; exit 2 ;;
esac
