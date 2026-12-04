#!/usr/bin/env bash
# The mechanical steps of a Greenroom release, so the release skill spends tokens on judgment, not on gh plumbing.
#   scripts/release.sh survey                 last tag, open PRs with their check state, what is on main since the tag
#   scripts/release.sh merge N [N...]         wait for each PR's checks, refuse one without screenshots, squash-merge (oldest first)
#   scripts/release.sh version patch|minor|X.Y.Z   print the next version
#   scripts/release.sh notes VERSION          draft release notes (one bullet per merged PR) on stdout
#   scripts/release.sh ci [SHA]               whether `build` has passed on a commit's files (origin/main by default), and how that is known
#   scripts/release.sh tag VERSION            tag origin/main, push the tag, wait for the release run and for `build` on its files
#   scripts/release.sh wait VERSION           keep waiting for both (tag exits 75 when they outlast one call)
#   scripts/release.sh publish VERSION FILE   refuse files `build` has not passed, check the draft's assets, publish it with FILE as notes, check the feed
# Needs gh (logged in) and git. Never changes the checkout: it only fetches, tags origin/main and calls gh.
set -euo pipefail

REPO=aglose/greenroom
EMAIL=7216340+aglose@users.noreply.github.com
WAIT_CAP=540   # seconds one call may wait: a Bash call is limited to 10 minutes

die() { echo "error: $*" >&2; exit 1; }
last_tag() { git tag --list 'v[0-9]*' --sort=-v:refname | head -1; }

survey() {
  git fetch -q origin --tags --prune
  local last; last=$(last_tag)
  echo "last tag: ${last:-none}   main: $(git rev-parse --short origin/main)"
  echo "== open pull requests"
  gh pr list --repo "$REPO" --state open --limit 100 \
    --json number,title,headRefName,isDraft,mergeable,statusCheckRollup \
    --jq '.[] | "#\(.number) \(.title) [\(.headRefName)] \(if .isDraft then "DRAFT " else "" end)mergeable=\(.mergeable) checks=\([.statusCheckRollup[]? | (.conclusion // .status)] | unique | join(","))"' \
    | sort -t'#' -k2 -n
  echo "== on main since ${last:-the start}"
  git log --first-parent --format='%h %s' "${last:+$last..}origin/main"
  echo "== files changed"
  git diff --stat "${last:-$(git rev-list --max-parents=0 origin/main)}..origin/main" | tail -25
  echo "== drafts"; gh release list --repo "$REPO" --limit 5
}

merge() {
  [[ $# -gt 0 ]] || die "merge needs PR numbers"
  local screenshots; screenshots=$(dirname "$0")/pr-screenshots.py
  for n in "$@"; do
    echo "== #$n"
    gh pr view "$n" --repo "$REPO" --json isDraft,state -q '"\(.state) draft=\(.isDraft)"'
    # --watch returns non-zero when a check fails, which stops the run: the PR stays open for a human decision
    gh pr checks "$n" --repo "$REPO" --watch --interval 20 >/dev/null \
      || { gh pr checks "$n" --repo "$REPO" || true; die "#$n: checks did not pass; left open"; }
    # Asked here too: a pull request last pushed before the workflow was on main has no such check to wait for.
    python3 "$screenshots" check "$n" || die "#$n: no screenshots; left open"
    gh pr merge "$n" --repo "$REPO" --squash --author-email "$EMAIL"
    echo "merged #$n"
  done
  git fetch -q origin
}

version() {
  local last cur; last=$(last_tag); cur=${last#v}; cur=${cur:-0.0.0}
  local ma mi pa; IFS=. read -r ma mi pa <<<"$cur"
  case "${1:-}" in
    patch) echo "$ma.$mi.$((pa+1))" ;;
    minor) echo "$ma.$((mi+1)).0" ;;
    [0-9]*.[0-9]*.[0-9]*) echo "$1" ;;
    *) die "version wants patch, minor or X.Y.Z" ;;
  esac
}

notes() {
  local last; last=$(last_tag)
  echo "TODO: one headline paragraph on what this release is for."
  echo
  git log --first-parent --format='%s' "${last:+$last..}origin/main" | while read -r s; do
    if [[ $s =~ \(#([0-9]+)\)$ ]]; then
      echo "- ${s% (#*} ([$REPO#${BASH_REMATCH[1]}](https://github.com/$REPO/pull/${BASH_REMATCH[1]}))"
    else echo "- $s"; fi
  done
  echo; echo "Group these under Added / Changed / Fixed by hand."
}

# Waits for the release run of TAG and for `build` on the tagged commit's files, which run at the same time: returns
# when both have passed, dies when either fails, exits 75 when they outlast one call. It prints a line only when
# something changes.
wait_run() {
  local tag=$1 id="" start=$SECONDS sha
  git fetch -q origin --tags
  sha=$(git rev-parse -q --verify "$tag^{commit}") || die "no tag $tag"
  while [[ -z $id ]]; do
    id=$(gh run list --repo "$REPO" --workflow release.yml --branch "$tag" --limit 1 --json databaseId -q '.[0].databaseId // empty')
    [[ -n $id ]] || { (( SECONDS - start < 120 )) || die "no release run for $tag after 2 minutes"; sleep 10; }
  done
  echo "release run $id: https://github.com/$REPO/actions/runs/$id"
  local built='' ci=2 line said='' since=''
  while :; do
    if [[ -z $built ]]; then
      read -r st con < <(gh run view "$id" --repo "$REPO" --json status,conclusion -q '"\(.status) \(.conclusion)"')
      if [[ $st == completed ]]; then
        if [[ $con != success ]]; then
          gh run view "$id" --repo "$REPO" --log-failed | tail -60
          die "release run $con (see log tail above)"
        fi
        echo "release run succeeded"; built=1
      fi
    fi
    if (( ci != 0 )); then
      ci=0; line=$(ci_state "$sha") || ci=$?
      [[ $line == "$said" ]] || { echo "$line"; said=$line; }
      # A run no Mac took is started again by rerun-lost.yml within a minute or two, and GitHub takes a moment to
      # start a run for a fresh push: neither is an answer yet.
      if [[ $ci == 1 && $line == *cancelled* ]] || [[ $ci == 2 && $line == *"no run on main"* ]]; then
        since=${since:-$SECONDS}
        if (( SECONDS - since > 300 )); then ci=1; else ci=2; fi
      else since=; fi
      (( ci != 1 )) || die "build has not passed on $tag's files: its draft must not be published. A flake: run main's run again (gh run rerun ID --failed) once nothing newer runs on main, then wait again; otherwise fix main, delete the draft and the tag, and tag the fix."
    fi
    if [[ -n $built ]] && (( ci == 0 )); then echo "$tag is built, and build has passed on its files"; return 0; fi
    if (( SECONDS - start > WAIT_CAP )); then
      local left=; [[ -n $built ]] || left=" the release run"; (( ci == 0 )) || left+="${left:+ and} build on its files"
      echo "still going:$left; call: scripts/release.sh wait $tag"
      exit 75
    fi
    sleep 30
  done
}

# Whether ci.yml's `build` has passed on the files of commit SHA, without a new run on main. It has when
#   1. a ci run on main for the commit succeeded; or
#   2. the commit is the squash of a pull request whose head has the very same tree, and `build` passed on that head
#      (the squash put nothing on main that the pull request's run did not have); or
#   3. the commit changes only Markdown and docs/, for which ci.yml skips `build`, and its parent is proven.
# A run on main that failed proves nothing, whatever the pull request's said.
# Every merge to main starts a run that cancels the one before it (ci.yml's concurrency), so on a day of merges the
# newest commit's own run is the only one that would finish, 20 minutes after the last merge. Prints how it is known.
proven() { # SHA [DEPTH]
  local sha=$1 depth=${2:-0} short; short=$(git rev-parse --short "$sha")
  (( depth < 20 )) || return 1
  local main; main=$(gh run list --repo "$REPO" --workflow ci.yml --commit "$sha" --branch main --event push --limit 1 --json conclusion -q '.[0].conclusion // empty')
  if [[ $main == success ]]; then echo "$short: ci passed on main"; return 0; fi
  # A run on main that failed is not argued away by the pull request's: the caller waits on it, and stops there.
  if [[ $main == failure ]]; then echo "$short: its run on main failed"; return 1; fi
  local pr head
  read -r pr head < <(gh api "repos/$REPO/commits/$sha/pulls" -q "[.[] | select(.merge_commit_sha == \"$sha\")][0] | \"\(.number // \"\") \(.head.sha // \"\")\"" 2>/dev/null || echo)
  if [[ -n ${pr:-} && -n ${head:-} ]]; then
    local tree; tree=$(gh api "repos/$REPO/git/commits/$head" -q .tree.sha 2>/dev/null || true)
    if [[ -n $tree && $tree == "$(git rev-parse "$sha^{tree}")" ]]; then
      local run; run=$(gh run list --repo "$REPO" --workflow ci.yml --commit "$head" --event pull_request --status success --limit 1 --json databaseId -q '.[0].databaseId // empty')
      if [[ -n $run && $(gh run view "$run" --repo "$REPO" --json jobs -q '[.jobs[] | select(.name == "build")][0].conclusion // empty') == success ]]; then
        echo "$short: the same files as #$pr's head (${head:0:7}), where build passed"; return 0
      fi
    fi
  fi
  local parent; parent=$(git rev-parse -q --verify "$sha^") || return 1
  if ! git diff --no-renames --name-only "$parent" "$sha" | grep -qvE '\.md$|^docs/'; then
    proven "$parent" $((depth + 1)) || return 1
    echo "$short: only Markdown and docs/ since $(git rev-parse --short "$parent")"; return 0
  fi
  return 1
}

# Where `build` stands on the files of commit SHA, in one line. Returns 0 when they have passed (`proven` says how
# that is known); 1 when they have not and will not by themselves: the commit's run on main failed, or was cancelled
# (a newer push to main cancels it, ci.yml's concurrency; rerun-lost.yml starts one no Mac took again); 2 while that
# run is queued or going, or GitHub has not started it yet.
ci_state() { # SHA
  local sha=$1 short how; short=$(git rev-parse --short "$sha")
  how=$(proven "$sha") && { echo "$how" | tail -1; return 0; }
  local id st con
  read -r id st con < <(gh run list --repo "$REPO" --workflow ci.yml --commit "$sha" --branch main --event push --limit 1 \
    --json databaseId,status,conclusion -q '.[0] | "\(.databaseId // "-") \(.status // "-") \(.conclusion // "-")"')
  if [[ ${id:--} == - ]]; then echo "$short: no run on main for it yet"; return 2; fi
  local url="https://github.com/$REPO/actions/runs/$id"
  if [[ $st != completed ]]; then echo "$short: its run on main is $st: $url"; return 2; fi
  if [[ $con == success ]]; then echo "$short: ci passed on main"; return 0; fi   # it ended between the two questions
  echo "$short: its run on main ended $con: $url"; return 1
}

ci() {
  git fetch -q origin
  local sha; sha=$(git rev-parse "${1:-origin/main}^{commit}")
  local s=0; ci_state "$sha" || s=$?
  (( s != 2 )) || echo "tag builds the release alongside that run, and publish waits for it"
  return $s
}

# The release is built while main's CI runs, not after it: a draft reaches nobody, and publish refuses files that
# `build` has not passed. Waiting first put main's CI (20 to 37 minutes) in front of the release run (about 18) in
# five of the nine releases from v0.22.0 to v0.30.0: two pull requests merged in a row leave a tree that no pull
# request's run has seen, so only main's own run proves it.
tag_release() {
  local v=${1:?VERSION}; [[ $v =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "VERSION is X.Y.Z, no leading v"
  git fetch -q origin --tags
  git rev-parse -q --verify "refs/tags/v$v" >/dev/null && die "v$v exists already"
  local sha; sha=$(git rev-parse origin/main)
  echo "== CI for main ($(git rev-parse --short "$sha"))"
  local line s=0; line=$(ci_state "$sha") || s=$?
  echo "$line"
  # A cancelled run is started again (see wait_run), so only a failed one stops the tag.
  if (( s == 1 )) && [[ $line != *cancelled* ]]; then die "build has not passed on main's head: fix main first"; fi
  (( s == 0 )) || echo "the release builds alongside it; wait and publish wait for it to pass"
  git tag -a "v$v" "$sha" -m "Greenroom $v"
  git push origin "v$v"
  wait_run "v$v"
}

publish() {
  local v=${1:?VERSION} file=${2:?notes file} tag="v$1"
  grep -q TODO "$file" && die "$file still has a TODO: finish the notes"
  git fetch -q origin --tags
  local sha; sha=$(git rev-parse -q --verify "$tag^{commit}") || die "no tag $tag"
  local s=0; ci_state "$sha" || s=$?
  (( s != 2 )) || die "build has not finished on $tag's files: scripts/release.sh wait $v first"
  (( s == 0 )) || die "build has not passed on $tag's files: its draft must not be published"
  [[ $(gh release view "$tag" --repo "$REPO" --json isDraft -q .isDraft) == true ]] || die "$tag is not a draft"
  local assets; assets=$(gh release view "$tag" --repo "$REPO" --json assets -q '.assets[].name')
  for pat in "^Greenroom-$v\.dmg$" "^Greenroom-$v\.dmg\.sha256$" "dSYM\.zip$" "^appcast\.xml$"; do
    grep -Eq "$pat" <<<"$assets" || die "draft lacks an asset matching $pat (has: $(tr '\n' ' ' <<<"$assets"))"
  done
  local dir; dir=$(mktemp -d); gh release download "$tag" --repo "$REPO" --pattern appcast.xml --dir "$dir"
  grep -q "sparkle:edSignature=" "$dir/appcast.xml" && grep -q "$v" "$dir/appcast.xml" || die "appcast does not carry $v with a signature"
  while IFS= read -r delta; do
    [[ -z "$delta" ]] && continue
    grep -Fxq "$delta" <<<"$assets" || die "appcast references $delta, which is missing from the draft release"
  done < <(grep -oE '[^/"'\'']+\.delta' "$dir/appcast.xml" | sort -u || true)
  rm -rf "$dir"
  gh release edit "$tag" --repo "$REPO" --notes-file "$file" --draft=false
  sleep 5
  local feed; feed=$(curl -sL "https://github.com/$REPO/releases/latest/download/appcast.xml")
  grep -q "<sparkle:shortVersionString>$v<" <<<"$feed" || grep -q "shortVersionString=\"$v\"" <<<"$feed" \
    && echo "published: https://github.com/$REPO/releases/tag/$tag (update feed serves $v)" \
    || echo "published: https://github.com/$REPO/releases/tag/$tag (WARNING: the live feed does not show $v yet; recheck shortly)"
}

cmd=${1:-}; shift || true
case $cmd in
  survey) survey ;;
  merge) merge "$@" ;;
  version) version "$@" ;;
  notes) notes ;;
  ci) ci "$@" ;;
  tag) tag_release "$@" ;;
  wait) wait_run "v${1#v}" ;;
  publish) publish "${1#v}" "${2:-}" ;;
  *) sed -n '2,10p' "$0"; exit 2 ;;
esac
