#!/bin/bash
# Greenroom recipe "ci": fetches the APK your GitHub Actions already built for this commit, with the GitHub CLI (gh)
# and your own sign-in. Nothing is built on this Mac.
#
# Given in the environment: GREENROOM_WORKTREE (gh finds the repository from it), GREENROOM_SHA, GREENROOM_REF (the
# branch), GREENROOM_DIRTY, GREENROOM_OUT, and the workspace's settings:
#   GREENROOM_CI_ARTIFACT  the artifact's name. Empty: the only artifact holding an APK that matches the pattern.
#   GREENROOM_CI_APK       a glob for the APK's file name inside the artifact (default *.apk).
#   GREENROOM_CI_WORKFLOW  a workflow that has workflow_dispatch: started with `gh workflow run` when the commit
#                          has no run yet. Empty: a commit with no run fails.
#   GREENROOM_REPO_SLUG    owner/repo on GitHub, from the remote the worktree's upstream uses: every gh call names it
#                          with -R, so the repository never depends on which remote gh would guess.
#   GREENROOM_CI_DISPATCH  0: never start a workflow (base resolution and pull-request rows set it). Otherwise only
#                          an explicit Build starts one, and only when the branch on GitHub is at GREENROOM_SHA.
# Another store than GitHub's artifacts (the owner's to set, in Settings > Recipes: they say where the APK comes from):
#   GREENROOM_CI_URL       where CI leaves the APK: one address or several (spaces or lines between them), tried in
#                          order. https://, http://, file:// and a path are fetched with curl, s3:// with `aws s3 cp`,
#                          gs:// with `gcloud storage cp` (else gsutil): your tools, your sign-ins. In it, {sha},
#                          {short_sha}, {branch}, {pr}, {repo} (owner/repo), {variant}, and of the commit's run on
#                          GitHub {run_number}, {run_id}, {run_attempt} and {workflow} are filled in. An address
#                          naming something this commit has none of (a {pr} for a commit in no pull request) is
#                          left out, so one address can be a pull request's and the next the base branch's. What
#                          arrives is the APK, or a zip with the APK in it (GREENROOM_CI_APK chooses among several).
#   GREENROOM_CI_FETCH     a program of yours, for a store an address cannot describe (a sign-in, a look-up, another
#                          tool). It is run once for each successful run of the commit, newest first, and leaves the
#                          APK or a zip of it at GREENROOM_OUT, or prints GREENROOM_APK=/path/to/app.apk; not zero
#                          means "not this run". It is told what this script is, and GREENROOM_CI_RUN_ID,
#                          GREENROOM_CI_RUN_NUMBER, GREENROOM_CI_RUN_ATTEMPT and GREENROOM_CI_RUN_WORKFLOW (empty for
#                          a commit with no run), and GREENROOM_CI_URL filled in for that run when one is set.
#   GREENROOM_CI_HEADER    a line sent with each https:// and http:// request ("Authorization: Bearer ..."). Not a
#                          setting: a variable of yours (Settings > Variables, kept in the Keychain and masked in
#                          this log). curl also reads ~/.netrc when there is one.
# With an address that names nothing of a run, or a program, GitHub need not have built the commit at all: the store
# is asked first, gh is used only when it is there and signed in, and a commit with no run is fetched all the same.
# Knobs for slow or fast CI: GREENROOM_CI_WAIT (the longest this script waits for runs, seconds, 1200), GREENROOM_CI_GRACE (seconds a commit with no run is waited for before anything is
# started, 10), GREENROOM_CI_APPEAR_SECONDS (how long a started workflow may take to show a run, 180),
# GREENROOM_CI_POLL (seconds between looks, 5).
#
# How far it has got is said in lines of the form "greenroom: progress DONE/TOTAL UNIT", which Greenroom draws as the
# job's bar and keeps out of the log: the steps of a run that is waited for, the bytes of an artifact as it arrives.
#
# Only pushed commits have a run: the script says so for one that is not. Uncommitted changes are never in it.
# Copy this file, change it, and choose it with "Custom..." for a CI none of this fits.
set -eu
cd "${GREENROOM_WORKTREE:?GREENROOM_WORKTREE is not set}"
out="${GREENROOM_OUT:?GREENROOM_OUT is not set}"
sha="${GREENROOM_SHA:?GREENROOM_SHA is not set}"
ref="${GREENROOM_REF:-}"
artifact="${GREENROOM_CI_ARTIFACT:-}"
pattern="${GREENROOM_CI_APK:-*.apk}"
workflow="${GREENROOM_CI_WORKFLOW:-}"
poll="${GREENROOM_CI_POLL:-5}"
wait_limit="${GREENROOM_CI_WAIT:-1200}"
dispatch="${GREENROOM_CI_DISPATCH:-1}"
slug="${GREENROOM_REPO_SLUG:-}"
R=(); [ -z "$slug" ] || R=(-R "$slug")
api_repo="repos/{owner}/{repo}"; [ -z "$slug" ] || api_repo="repos/$slug"
overall=$SECONDS
grace="${GREENROOM_CI_GRACE:-10}"
appear="${GREENROOM_CI_APPEAR_SECONDS:-180}"
short="$(printf '%s' "$sha" | cut -c1-7)"

fail() { echo "error: $*" >&2; exit 1; }

# The owner's store, when one is set (issue 197): the addresses as a list, with no file name expanded from a ? or *.
fetcher="${GREENROOM_CI_FETCH:-}"
templates=()
set -f
for t in ${GREENROOM_CI_URL:-}; do templates+=("$t"); done
set +f
store=0
if [ -n "$fetcher" ] || [ "${#templates[@]}" -gt 0 ]; then store=1; fi
# Whether nothing can be fetched without a run of the commit on GitHub: always for GitHub's own artifacts, and for a
# store whose every address names something of the run.
needs_run=1
if [ -n "$fetcher" ]; then needs_run=0; fi
for t in ${templates[@]+"${templates[@]}"}; do
  case "$t" in *"{run_id}"*|*"{run_number}"*|*"{run_attempt}"*|*"{workflow}"*) ;; *) needs_run=0 ;; esac
done

# gh: needed for a run. A store that needs none uses it when it is there, signed in and told the repository.
have_gh=1
if ! command -v gh >/dev/null 2>&1; then
  [ "$needs_run" = 0 ] || fail "the ci recipe needs the GitHub CLI (gh) and it is not installed. Install it (brew install gh) and sign in with gh auth login, or use the local recipe."
  have_gh=0
elif ! gh auth status >/dev/null 2>&1; then
  [ "$needs_run" = 0 ] || fail "gh is not signed in to GitHub. Run gh auth login in a terminal, or use the local recipe."
  have_gh=0
elif [ "$needs_run" = 0 ] && [ -z "$slug" ]; then
  have_gh=0
fi

# A commit this checkout knows but no remote branch contains was never pushed. One it does not know (a pull
# request's head, not fetched) is taken as pushed: GitHub is asked.
if git cat-file -e "$sha^{commit}" 2>/dev/null; then
  if [ -z "$(git for-each-ref --count=1 --contains "$sha" refs/remotes 2>/dev/null)" ]; then
    fail "CI can only build pushed commits: push, or use the local recipe. ($short is on no remote branch.)"
  fi
fi
if [ "${GREENROOM_DIRTY:-0}" = 1 ]; then
  echo "note: uncommitted changes are not in what CI built"
fi

tmp="$(mktemp -d -t greenroom-ci)"
trap 'rm -rf "$tmp"' EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

# The commit's runs, one per line: ID, status, conclusion, workflow name, number, attempt (tab separated), newest first. With a
# workflow setting, the runs of that workflow (its name or its file's name, any case) when there are some: a run's
# JSON names the workflow by its display name, which need not be the file's. When none match, every run counts:
# the artifacts decide which one has the APK.
list_runs() {
  local lines
  if ! lines="$(gh run list ${R[@]+"${R[@]}"} --commit "$sha" --limit 50 --json databaseId,status,conclusion,workflowName,headSha,number,attempt \
        --jq '.[] | select(.headSha == "'"$sha"'") | [.databaseId, .status, .conclusion, .workflowName, .number, .attempt] | @tsv' 2>"$tmp/err")"; then
    fail "gh could not list the runs of $short: $(tail -n 1 "$tmp/err")"
  fi
  lines="$(printf '%s\n' "$lines" | sed '/^$/d')"
  if [ -z "$workflow" ] || [ -z "$lines" ]; then printf '%s\n' "$lines" | sed '/^$/d'; return 0; fi
  local stem="${workflow##*/}"; stem="${stem%.yml}"; stem="${stem%.yaml}"
  local mine
  mine="$(printf '%s\n' "$lines" | awk -F'\t' -v w="$workflow" -v s="$stem" 'BEGIN { w = tolower(w); s = tolower(s) } NF && (tolower($4) == w || tolower($4) == s)')"
  if [ -n "$mine" ]; then printf '%s\n' "$mine"; else printf '%s\n' "$lines"; fi
}

# How far a run that is waited for has got: the steps of its jobs that are over, of those GitHub has listed so far (a
# job that has not begun lists none yet, so the total is "about"), and the step it is on when that changed. Says
# nothing when GitHub does not answer: the run is waited for all the same.
on_step=""
run_steps() {
  local said counts now
  said="$(gh api "$api_repo/actions/runs/$1/jobs?per_page=100" --jq '[.jobs[] | .name as $j | (.steps // [])[] | {j: $j, n: .name, s: .status}] | [(map(select(.s == "completed")) | length), length, (map(select(.s == "in_progress")) | first | if . then "\(.j): \(.n)" else "" end)] | @tsv' 2>/dev/null)" || return 0
  counts="$(printf '%s\n' "$said" | awk -F'\t' '$1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ && $2 > 0 { print $1 "/~" $2; exit }')"
  [ -n "$counts" ] || return 0
  now="$(printf '%s\n' "$said" | awk -F'\t' 'NR == 1 { print $3 }')"
  if [ -n "$now" ] && [ "$now" != "$on_step" ]; then on_step="$now"; echo "CI run $1: $now"; fi
  echo "greenroom: progress $counts steps"
}

# Downloads one artifact (its id, its size in bytes, the folder to unpack it in), saying how many bytes have arrived
# as they do. Not zero when it could not: the artifact is then fetched with gh run download, which is silent.
fetch_artifact() {
  local aid="$1" size="$2" dir="$3" zip="$tmp/artifact-$1.zip" pid got
  command -v unzip >/dev/null 2>&1 || return 1
  gh api "$api_repo/actions/artifacts/$aid/zip" > "$zip" 2>"$tmp/err" &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    got="$(wc -c < "$zip" 2>/dev/null | tr -d ' ')"
    # More than GitHub said there would be: the total was wrong, and only the count is said.
    if [ "${got:-0}" -le "$size" ]; then echo "greenroom: progress ${got:-0}/$size bytes"; else echo "greenroom: progress $got/? bytes"; fi
    sleep 1
  done
  if wait "$pid" && unzip -q -o "$zip" -d "$dir" 2>"$tmp/err"; then
    rm -f "$zip"
    echo "greenroom: progress -"
    return 0
  fi
  rm -rf "$zip" "$dir"; mkdir -p "$dir"
  echo "greenroom: progress -"
  return 1
}


# ---- Another store than GitHub's artifacts ---------------------------------------------------------------------------

run_id=""; run_number=""; run_attempt=""; run_workflow=""
# The run the store is asked for: its line of $runs, or nothing for a commit that has no run.
run_facts() {
  local line=""
  if [ -n "$1" ]; then line="$(printf '%s\n' "$runs" | awk -F'\t' -v id="$1" '$1 == id { print; exit }')"; fi
  run_id="$1"
  run_workflow="$(printf '%s' "$line" | cut -s -f4)"
  run_number="$(printf '%s' "$line" | cut -s -f5)"
  run_attempt="$(printf '%s' "$line" | cut -s -f6)"
}

# The commit's pull request, for {pr}: the one Greenroom named, else the open one GitHub lists for the commit (else
# any). Asked once, and only by an address that has {pr} in it.
pr="${GREENROOM_PR_NUMBER:-}"
pr_asked=0
find_pr() {
  if [ -n "$pr" ] || [ "$pr_asked" = 1 ] || [ "$have_gh" = 0 ]; then return 0; fi
  pr_asked=1
  pr="$(gh api "$api_repo/commits/$sha/pulls" --jq '([.[] | select(.state == "open")] + .)[0].number // empty' 2>/dev/null | head -n 1 || true)"
  case "$pr" in *[!0-9]*) pr="" ;; esac
}

# A value as part of an https address: everything but letters, digits and . _ ~ - / as %XX (a workflow called
# "Android CI", a branch with a # in it).
urlencode() {
  local LC_ALL=C s="$1" i c o=""
  for ((i = 0; i < ${#s}; i++)); do
    c="${s:i:1}"
    case "$c" in
      [A-Za-z0-9._~/-]) o="$o$c" ;;
      *) o="$o%$(printf '%s' "$c" | od -An -tx1 | tr -d ' \n' | tr 'a-f' 'A-F')" ;;
    esac
  done
  printf '%s' "$o"
}

# Fills an address in for the run at hand, into $expanded. Not zero, with $missing the name, when it names
# something this commit has none of. A name nobody knows is the setting's mistake and ends the script.
expanded=""; missing=""
expand() {
  local t="$1" o="" name value enc=0
  case "$t" in http://*|https://*) enc=1 ;; esac
  while :; do
    case "$t" in *"{"*"}"*) ;; *) break ;; esac
    o="$o${t%%\{*}"; t="${t#*\{}"
    name="${t%%\}*}"; t="${t#*\}}"
    case "$name" in
      sha) value="$sha" ;;
      short_sha) value="$short" ;;
      branch) value="$ref" ;;
      repo) value="$slug" ;;
      variant) value="${GREENROOM_VARIANT:-}" ;;
      pr) find_pr; value="$pr" ;;
      run_id) value="$run_id" ;;
      run_number) value="$run_number" ;;
      run_attempt) value="$run_attempt" ;;
      workflow) value="$run_workflow" ;;
      *) fail "the CI artifact address has {$name} in it, which is not one of {sha}, {short_sha}, {branch}, {pr}, {repo}, {variant}, {run_number}, {run_id}, {run_attempt}, {workflow}. Change it in the workspace's settings." ;;
    esac
    if [ -z "$value" ]; then missing="$name"; return 1; fi
    if [ "$enc" = 1 ]; then value="$(urlencode "$value")"; fi
    o="$o$value"
  done
  expanded="$o$t"
}

# Why the store gave nothing, for the last line of a failure.
store_why=""

# Fetches one address into a file, saying how many bytes have arrived as they do (no store says the total before
# all of them do). Not zero, with $store_why, when nothing is there.
download() {
  local url="$1" dest="$2" pid got
  local args=()
  rm -f "$dest"; mkdir -p "$(dirname "$dest")"
  case "$url" in
    http://*|https://*|file://*|/*)
      command -v curl >/dev/null 2>&1 || fail "the CI artifact address needs curl, and it is not installed."
      args=(-fsSL --retry 2 --connect-timeout 20 -o "$dest")
      case "$url" in
        http*)
          args+=(--netrc-optional)
          # The header in a file only this script's folder holds, not in the arguments every process can list.
          if [ -n "${GREENROOM_CI_HEADER:-}" ]; then printf '%s\n' "$GREENROOM_CI_HEADER" > "$tmp/header"; args+=(-H "@$tmp/header"); fi ;;
        /*) url="file://$url" ;;
      esac
      echo "+ curl $url"
      curl "${args[@]}" "$url" 2>"$tmp/err" & ;;
    s3://*)
      command -v aws >/dev/null 2>&1 || fail "an s3:// artifact address needs the AWS CLI (aws), and it is not installed. Install it and sign in, or set an artifact script."
      echo "+ aws s3 cp $url"
      aws s3 cp --only-show-errors "$url" "$dest" >"$tmp/err" 2>&1 & ;;
    gs://*)
      if command -v gcloud >/dev/null 2>&1; then
        echo "+ gcloud storage cp $url"
        gcloud storage cp "$url" "$dest" >"$tmp/err" 2>&1 &
      elif command -v gsutil >/dev/null 2>&1; then
        echo "+ gsutil cp $url"
        gsutil -q cp "$url" "$dest" >"$tmp/err" 2>&1 &
      else
        fail "a gs:// artifact address needs the Google Cloud CLI (gcloud or gsutil), and it is not installed. Install it and sign in, or set an artifact script."
      fi ;;
    *) fail "the CI artifact address $url is not one the ci recipe can fetch: https://, http://, s3://, gs://, file:// or a path. Set an artifact script for another store." ;;
  esac
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    got=0
    if [ -f "$dest" ]; then got="$(wc -c < "$dest" 2>/dev/null | tr -d ' ')"; fi
    if [ "${got:-0}" -gt 0 ]; then echo "greenroom: progress $got/? bytes"; fi
    sleep 1
  done
  echo "greenroom: progress -"
  if wait "$pid" && [ -s "$dest" ]; then return 0; fi
  store_why="nothing at $url: $(tail -n 1 "$tmp/err" 2>/dev/null)"
  rm -f "$dest"
  return 1
}

# What a fetch left ($1, from $2) becomes the build: the APK itself, or the one APK matching the pattern in a zip.
# Ends the script when it is; not zero, with $store_why, when it is neither.
place() {
  local f="$1" from="$2" dir="$tmp/store/unpacked" files count apk list name="the APK"
  if ! unzip -Z1 "$f" > "$tmp/names" 2>/dev/null; then
    store_why="what came from $from is not an APK, nor a zip with one in it (a sign-in page, perhaps)."
    return 1
  fi
  if grep -qx 'AndroidManifest.xml' "$tmp/names"; then
    apk="$f"
  else
    rm -rf "$dir"; mkdir -p "$dir"
    if ! unzip -q -o "$f" -d "$dir" 2>"$tmp/err"; then store_why="the zip from $from could not be unpacked: $(tail -n 1 "$tmp/err")"; return 1; fi
    case "$pattern" in
      */*) files="$(find "$dir" -type f -path "*/$pattern" | sort)" ;;
      *)   files="$(find "$dir" -type f -name "$pattern" | sort)" ;;
    esac
    count="$(printf '%s\n' "$files" | grep -c . || true)"
    if [ "$count" = 0 ]; then store_why="the zip from $from holds no APK matching $pattern. Check the CI APK pattern in the workspace's settings."; return 1; fi
    if [ "$count" -gt 1 ]; then
      list="$(printf '%s\n' "$files" | while IFS= read -r x; do printf '%s ' "${x#"$dir/"}"; done)"
      fail "the zip from $from holds several APKs matching $pattern: ${list% }. Set the CI APK pattern in the workspace's settings to match one."
    fi
    apk="$files"; name="$(basename "$apk")"
  fi
  mkdir -p "$(dirname "$out")"
  cp "$apk" "$out"
  echo "got $name from $from${run_id:+, CI run $run_id}"
  exit 0
}

# The owner's program, for the run at hand. Its output is the log's. Ends the script when it left an APK.
run_fetcher() {
  local dl="$tmp/store/download" code t url=""
  [ -f "$fetcher" ] && [ -x "$fetcher" ] || fail "the CI artifact script $fetcher is not an executable file (chmod +x it, or choose another in the workspace's settings)."
  for t in ${templates[@]+"${templates[@]}"}; do
    if expand "$t"; then url="$expanded"; break; fi
  done
  rm -f "$dl"; mkdir -p "$(dirname "$dl")"
  echo "+ $fetcher${run_id:+ (CI run $run_id)}"
  GREENROOM_OUT="$dl" GREENROOM_CI_URL="$url" GREENROOM_CI_APK="$pattern" GREENROOM_CI_RUN_ID="$run_id" GREENROOM_CI_RUN_NUMBER="$run_number" \
    GREENROOM_CI_RUN_ATTEMPT="$run_attempt" GREENROOM_CI_RUN_WORKFLOW="$run_workflow" "$fetcher" 2>&1 | tee "$tmp/fetch.log"
  code="${PIPESTATUS[0]}"
  if [ "$code" != 0 ]; then
    store_why="the CI artifact script gave no APK for $short${run_id:+ (CI run $run_id)}: $(grep . "$tmp/fetch.log" | tail -n 1)"
    return 1
  fi
  if [ -s "$dl" ]; then place "$dl" "the CI artifact script"; return 1; fi
  # A file it named instead: Greenroom reads the line from the log and takes the file (as for a PR APK script).
  if grep -q '^[[:space:]]*GREENROOM_APK=' "$tmp/fetch.log"; then exit 0; fi
  store_why="the CI artifact script ended without an APK at GREENROOM_OUT or a GREENROOM_APK= line."
  return 1
}

# Asks the store for the run at hand (or for the commit alone): the program when there is one, else each address in
# turn. An address already tried is not tried again for another run. Returns only when the store had nothing.
tried=""
from_store() {
  local t
  if [ -n "$fetcher" ]; then run_fetcher || true; return 1; fi
  for t in ${templates[@]+"${templates[@]}"}; do
    if ! expand "$t"; then
      [ -n "$store_why" ] || store_why="{$missing} in the CI artifact address has no value for $short$([ "$missing" != pr ] || echo ' (it is in no pull request)')."
      continue
    fi
    case "$tried" in *"
$expanded
"*) continue ;; esac
    tried="$tried
$expanded
"
    if download "$expanded" "$tmp/store/download"; then place "$tmp/store/download" "$expanded" || true; fi
  done
  return 1
}

# An address that names nothing of a run may be there already, whatever GitHub is doing: asked before anything is
# waited for.
if [ "$store" = 1 ] && [ "$needs_run" = 0 ] && [ -z "$fetcher" ]; then
  run_facts ""
  from_store || true
fi

started=$SECONDS
dispatched=0
runs=""
while [ "$have_gh" = 1 ]; do
  # For a store that needs no run, gh failing is not the end: the store is asked without one.
  if ! runs="$(list_runs)"; then
    [ "$needs_run" = 0 ] || exit 1
    runs=""; break
  fi
  [ -n "$runs" ] && break
  waited=$((SECONDS - started))
  if [ "$dispatched" = 0 ]; then
    if [ "$waited" -lt "$grace" ]; then sleep "$poll"; continue; fi
    # No run, and a store that needs none: nothing to wait for unless this Build is to start a workflow.
    if [ "$needs_run" = 0 ] && { [ -z "$workflow" ] || [ "$dispatch" != 1 ]; }; then break; fi
    if [ "$dispatch" != 1 ] && [ -n "$workflow" ]; then
      fail "no CI run for $short. It was not started here: a workflow is started only by pressing Build on a session. Wait for CI, or build that session."
    fi
    [ -n "$workflow" ] || fail "no CI run for $short, and no workflow is set to start one. Wait for CI to start, or set the CI workflow in the workspace's settings (a workflow with workflow_dispatch), or use the local recipe."
    [ -n "$ref" ] || fail "no CI run for $short, and the worktree is on no branch, which gh workflow run needs. Check out a branch, or use the local recipe."
    tip="$(gh api "$api_repo/git/ref/heads/$ref" --jq .object.sha 2>"$tmp/err" || true)"
    [ "$tip" = "$sha" ] || fail "CI can only build pushed commits: push, or use the local recipe. (On GitHub $ref is at ${tip:-an unknown commit}, not $short, so a workflow started there would build something else.)"
    echo "+ gh workflow run $workflow --ref $ref"
    gh workflow run ${R[@]+"${R[@]}"} "$workflow" --ref "$ref" >/dev/null 2>"$tmp/err" || fail "gh could not start the workflow $workflow on $ref: $(tail -n 1 "$tmp/err")"
    dispatched=1
    started=$SECONDS
    continue
  fi
  [ "$waited" -lt "$appear" ] || fail "the workflow $workflow was started on $ref but no run of $short appeared within $appear seconds. Is $short the tip of $ref on GitHub?"
  sleep "$poll"
done

# Wait for every run of the commit that has not finished (at most GREENROOM_CI_WAIT seconds in all).
while :; do
  active="$(printf '%s\n' "$runs" | awk -F'\t' 'NF && $2 != "completed" { print $1 "\t" $2; exit }')"
  [ -n "$active" ] || break
  aid="${active%%	*}"; astatus="${active#*	}"
  [ $((SECONDS - overall)) -lt "$wait_limit" ] || {
    if [ "$astatus" = waiting ]; then fail "CI run $aid of $short is waiting for approval (a reviewer or an environment must approve it on GitHub), and $wait_limit seconds passed."; fi
    fail "CI run $aid of $short is still $astatus after $wait_limit seconds, so it was given up on (GREENROOM_CI_WAIT)."
  }
  if [ "$astatus" = waiting ]; then
    echo "CI run $aid is waiting for approval (a reviewer or an environment must approve it on GitHub)"
    sleep "$poll"
  else
    echo "waiting for CI run $aid"
    tried=""   # what the store did not have before this run may be there after it
    gh run watch ${R[@]+"${R[@]}"} "$aid" --exit-status >/dev/null 2>"$tmp/err" &
    watch=$!
    asked=$SECONDS
    run_steps "$aid"
    while kill -0 "$watch" 2>/dev/null; do
      if [ $((SECONDS - asked)) -ge 10 ]; then asked=$SECONDS; run_steps "$aid"; fi
      sleep 1
    done
    echo "greenroom: progress -"
    if ! wait "$watch"; then
      # A run that failed makes watch exit non-zero too: only a run still not finished means watch itself failed.
      werr="$(tail -n 1 "$tmp/err")"
      now="$(list_runs | awk -F'\t' -v id="$aid" '$1 == id { print $2 }')"
      if [ "$now" != completed ]; then fail "gh run watch could not follow CI run $aid: $werr"; fi
    fi
    sleep "$poll"
  fi
  runs="$(list_runs)"
done

good="$(printf '%s\n' "$runs" | awk -F'\t' '$3 == "success" { print $1 }')"
bad="$(printf '%s\n' "$runs" | awk -F'\t' 'NF && $3 != "success" && $3 != "skipped" && $3 != "neutral" { print $1 }' | head -n 1)"

run_url() { gh run view ${R[@]+"${R[@]}"} "$1" --json url --jq .url 2>/dev/null || echo "run $1"; }
# How a run that did not succeed ended. A run GitHub cancelled is said to be: a newer push cancels the older commit's
# run when the workflow's concurrency says so (issue 248), which is no failure of the newer commit.
run_ended() {
  local conclusion
  conclusion="$(printf '%s\n' "$runs" | awk -F'\t' -v id="$1" '$1 == id { print $3; exit }')"
  if [ "$conclusion" = cancelled ]; then echo "was cancelled, by a newer push or by hand"; else echo "did not succeed"; fi
}
failed_run() { fail "CI run $1 of $short $(run_ended "$1"): $(run_url "$1")"; }

if [ "$needs_run" = 1 ] && [ -z "$good" ]; then
  [ -z "$bad" ] || failed_run "$bad"
  fail "the CI runs of $short finished without a result: $(printf '%s' "$runs" | tr '\t\n' ' ;')"
fi

# The owner's store instead of GitHub's artifacts: each successful run, newest first, then the commit with no run
# when the store needs none.
if [ "$store" = 1 ]; then
  for id in $good; do
    run_facts "$id"
    from_store || true
  done
  if [ "$needs_run" = 0 ] && { [ -z "$fetcher" ] || [ -z "$good" ]; }; then
    run_facts ""
    from_store || true
  fi
  store_why="${store_why:-the store has no build of $short.}"
  # A run that failed may be why the store has nothing: said with what the store said.
  if [ -z "$good" ] && [ -n "$bad" ]; then store_why="$store_why CI run $bad of $short $(run_ended "$bad"): $(run_url "$bad")"; fi
  fail "$store_why"
fi

# Look in each successful run (newest first) for the APK.
for id in $good; do
  listing="$(gh api --paginate "$api_repo/actions/runs/$id/artifacts?per_page=100" --jq '.artifacts[] | [.name, (.expired | tostring), (.id | tostring), (.size_in_bytes | tostring)] | @tsv' 2>"$tmp/err")" \
    || fail "gh could not list the artifacts of CI run $id: $(tail -n 1 "$tmp/err")"
  # "name<TAB>id<TAB>bytes" lines: what has not expired.
  names="$(printf '%s\n' "$listing" | awk -F'\t' '$2 != "true" { print $1 "\t" $3 "\t" $4 }')"
  expired="$(printf '%s\n' "$listing" | awk -F'\t' '$2 == "true" { print $1 }' | tr '\n' ' ')"
  if [ -n "$artifact" ] && printf '%s\n' "$listing" | awk -F'\t' -v a="$artifact" '$1 == a && $2 == "true" { f = 1 } END { exit !f }'; then
    fail "artifact $artifact of run $id expired: re-run the workflow so GitHub keeps a new one."
  fi
  found=""        # "artifact<TAB>file" lines
  seen=""
  while IFS='	' read -r name aid size; do
    [ -n "$name" ] || continue
    seen="$seen $name"
    if [ -n "$artifact" ] && [ "$name" != "$artifact" ]; then continue; fi
    dir="$tmp/$id/$name"
    mkdir -p "$dir"
    got=0
    case "$aid/$size" in
      *[!0-9/]*|/*|*/|*/0) ;;   # GitHub did not say which artifact or how big
      *) echo "downloading the artifact $name of CI run $id"
         if fetch_artifact "$aid" "$size" "$dir"; then got=1; fi ;;
    esac
    if [ "$got" = 0 ]; then
      echo "+ gh run download $id -n $name"
      gh run download ${R[@]+"${R[@]}"} "$id" -n "$name" -D "$dir" >/dev/null 2>"$tmp/err" || fail "gh could not download the artifact $name of CI run $id: $(tail -n 1 "$tmp/err")"
    fi
    case "$pattern" in
      */*) files="$(find "$dir" -type f -path "*/$pattern" | sort)" ;;
      *)   files="$(find "$dir" -type f -name "$pattern" | sort)" ;;
    esac
    while IFS= read -r f; do
      if [ -n "$f" ]; then found="$found$name	$f
"; fi
    done <<EOF2
$files
EOF2
  done <<EOF2
$names
EOF2
  [ -n "$found" ] || continue
  arts="$(printf '%s' "$found" | cut -f1 | sort -u)"
  if [ "$(printf '%s\n' "$arts" | wc -l | tr -d ' ')" -gt 1 ]; then
    list="$(printf '%s\n' "$arts" | tr '\n' ' ')"
    fail "CI run $id has several artifacts with an APK matching $pattern: ${list% }. Set the CI artifact in the workspace's settings to one of them."
  fi
  count="$(printf '%s' "$found" | grep -c .)"
  if [ "$count" -gt 1 ]; then
    list="$(printf '%s' "$found" | cut -f2 | while IFS= read -r f; do printf '%s ' "${f#"$tmp/$id/"}"; done)"
    fail "the artifact $arts of CI run $id holds several APKs matching $pattern: ${list% }. Set the CI APK pattern in the workspace's settings to match one."
  fi
  apk="$(printf '%s' "$found" | cut -f2)"
  mkdir -p "$(dirname "$out")"
  cp "$apk" "$out"
  echo "got $(basename "$apk") from CI run $id, artifact $arts"
  exit 0
done

[ -z "$bad" ] || failed_run "$bad"
if [ -n "${expired:-}" ] && [ -z "${seen:-}" ]; then
  fail "artifact ${expired% } of run $id expired: re-run the workflow so GitHub keeps a new one."
fi
if [ -n "$artifact" ]; then
  fail "no APK matching $pattern in the artifact $artifact of the CI run for $short (artifacts there:${seen:- none}). Check the CI artifact and CI APK pattern in the workspace's settings."
fi
fail "no artifact of the CI run for $short holds an APK matching $pattern (artifacts there:${seen:- none}). Set the CI artifact and CI APK pattern in the workspace's settings."
