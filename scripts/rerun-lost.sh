#!/bin/bash
# Runs a workflow run again when GitHub cancelled it for want of a Mac (.github/workflows/rerun-lost.yml).
#   scripts/rerun-lost.sh [--dry-run] RUN_ID [ATTEMPT]
# GitHub's macOS runners are often all taken, and a job none took in fifteen minutes is cancelled, saying "The job was
# not acquired by Runner of type hosted even after multiple attempts", and stays so until someone runs it again. On 1
# December 2026 that was 15 of 101 Mac jobs. Only that is run again: a run with a job that failed, or that a person or
# a newer push cancelled, is left alone. ATTEMPT (the newest by default) is for trying it on an old run.
set -euo pipefail
DRY=; [[ "${1:-}" == --dry-run ]] && { DRY=1; shift; }
RUN=${1:?RUN_ID}; REPO=${GITHUB_REPOSITORY:-aglose/greenroom}
MAX=5   # attempts in all: with nobody taking any of them, an hour and a quarter
# Into variables first: an answer GitHub did not give must end the script, not read as a run with no lost job.
run=$(gh api "repos/$REPO/actions/runs/$RUN" --jq '[.run_attempt, .head_sha, .head_branch, .workflow_id, .event, .display_title] | @tsv')
IFS=$'\t' read -r newest sha branch workflow event title <<< "$run"
ATTEMPT=${2:-$newest}
jobs=$(gh api "repos/$REPO/actions/runs/$RUN/attempts/$ATTEMPT/jobs?per_page=100" --jq '.jobs[] | [.id, .name, .conclusion, .runner_id // 0] | @tsv')
lost=0
while IFS=$'\t' read -r id name conclusion runner; do
  case "$conclusion" in success|skipped|neutral) continue ;; esac
  # No runner is also what a run cancelled while it queued looks like: the annotation is what tells them apart.
  if [[ "$conclusion" == cancelled && "$runner" == 0 ]] &&
     gh api "repos/$REPO/check-runs/$id/annotations" --jq '.[].message' | grep -q "not acquired by Runner of type hosted"; then
    echo "$name: no runner took it"; lost=1
  else echo "$name: $conclusion, not for want of a runner: left alone"; exit 0; fi
done <<< "$jobs"
(( lost )) || { echo "no job was lost"; exit 0; }
(( ATTEMPT < MAX )) || { echo "attempt $ATTEMPT of $MAX: not run again"; exit 0; }
# ci.yml lets one run per branch go at a time, the newest start winning: an old commit's run started again would cancel
# the newer commit's.
# A release candidate (release.yml run by hand) is one of its version, from any branch: release.yml lets the newest of
# a version go on, so an older one started again would cancel it, wherever that was started.
if [[ "$event" == workflow_dispatch ]]; then
  top=$(TITLE="$title" gh api "repos/$REPO/actions/workflows/$workflow/runs?event=workflow_dispatch&per_page=100" \
    --jq '[.workflow_runs[] | select(.display_title == env.TITLE) | .id] | max')
  [[ "$top" == "$RUN" ]] || { echo "run $RUN is not the newest '$title' (run $top is): not run again"; exit 0; }
else
  head=$(gh api "repos/$REPO/actions/workflows/$workflow/runs?branch=$(jq -rn --arg b "$branch" '$b|@uri')&event=$event&per_page=1" --jq '.workflow_runs[0].head_sha')
  [[ "$head" == "$sha" ]] || { echo "${sha:0:7} is not the newest run of $branch (${head:0:7} is): not run again"; exit 0; }
fi
# All of it, not only what failed: the jobs before it (a minute on Linux) also choose the runner.
if [[ -n "$DRY" ]]; then echo "would run again: attempt $((ATTEMPT + 1))"; exit 0; fi
gh api -X POST "repos/$REPO/actions/runs/$RUN/rerun" >/dev/null
echo "run again: attempt $((ATTEMPT + 1))"
