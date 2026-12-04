---
name: release
description: Merge Greenroom's open pull requests, bring in a new apksim released at the same time, build the release while the docs are refreshed for what landed, tag the next version (which promotes that build), then publish the release. Use when the owner says "release", "cut a release", "ship it", or "merge everything and publish", with or without apksim.
---

# Greenroom release

One run: merge ready PRs, bring in the new apksim if one is due, start the release build (a candidate) as soon as
the files to release are known, update stale docs meanwhile, tag (the tag promotes the candidate), publish. Do not stop
to ask between steps; stop only at a **stop condition**. All the gh and git plumbing is in `scripts/release.sh` (read
its header, not its body): call it instead of composing your own commands, and keep its output as the only thing you read.

Rules:
- `main` changes only through PRs whose `build` check passes and that have their screenshots (`.claude/skills/pr-screenshots`).
  Never `--auto`, never a plain merge commit.
- Nothing personal in anything pushed or in release notes (no emails but the noreply one, hostnames, secrets), and no
  AI-attribution line in release notes.
- Do git work for docs in a worktree (`git worktree add ../greenroom-release-docs -b docs-VERSION origin/main`);
  never switch branches or reset in a shared checkout. Tagging and the engine commit need no checkout: the script makes them.

## 1. Survey
```bash
scripts/release.sh survey
```
Prints the last tag, open PRs with check state, what is on main since the tag, and the diffstat. Drafts are skipped
(list them in the report). If nothing is on main since the last tag and no PR is ready, say so and stop.

**With apksim.** A new apksim is due when a PR here waits on an engine version, or the owner asks for apksim's
unreleased work in this release (`gh release list --repo aglose/apksim -L 1` against `engine.lock`). It is released
at the same time, in its own session in its repository (apksim's `release` skill): the owner starts it, or say once
that it is needed and go on. Nothing below waits for it before step 4, which needs its version: its new tag
(`gh release list --repo aglose/apksim -L 1` shows the draft too). Its tag promotes a build its main already made, so
it is published two or three minutes after the tag.

## 2. Merge
```bash
scripts/release.sh merge N M ...        # oldest number first; waits for checks, squash-merges with the owner's noreply email
```
Before merging a PR skim its diff (`gh pr diff N --name-only`, then only what looks risky); fix confirmed bugs on its
branch, ignore nits. Look at its screenshots: they must show what the diff changes. Take missing or stale ones on its
branch, as `pr-screenshots` says; `merge` refuses a PR without any. A PR with a conflict is rebased on `origin/main`
in a worktree and force-pushed with lease. Leave for step 4 a PR that needs the new apksim: its CI cannot pass before
`engine.lock` names it.
**Stop** (leave the PR open, merge the rest, say why) if: checks fail for a reason you cannot fix, a change cannot
be verified by looking at it, a conflict needs a product decision, a PR adds personal info, or one touches
`.github/workflows/release.yml`, signing, secrets or `engine.lock` unexpectedly.

## 3. Version and notes
```bash
scripts/release.sh version patch|minor|X.Y.Z
scripts/release.sh notes > SCRATCHPAD/notes.md
```
Semver on the last tag, judged from the merged PRs (and the one of step 4): new features or options -> minor; only
fixes, docs, CI -> patch; below 1.0 a breaking change is a minor bump, and say so. Fix VERSION now. Then edit the
notes: replace the TODO with a short headline paragraph and group the bullets under Added / Changed / Fixed. Keep the
PR links; add step 4's when it is open.

## 4. Engine (only with a new apksim)
```bash
scripts/release.sh engine X.Y.Z [BRANCH]
```
Waits for apksim X.Y.Z to be published (exit 75 after ~9 minutes: call it again), then moves `engine.lock` to it,
with the hashes of its `SHA256SUMS`, in one commit it pushes: on BRANCH, a PR of step 2 that needs the new engine
(rebase it on `origin/main` first), or else on a new branch `engine-X.Y.Z` off main. **Stop** waiting after about
30 minutes, or when apksim's release stopped: release without the PRs that need it, or stop and report. Then at once:
1. Start the candidate on it (step 5): it needs no PR.
2. Open its PR if it is new (`gh pr create` with a one-line body: apksim old to new), which starts CI; then write what
   the engine brings to Greenroom into its description, from apksim's release notes (as #228 did).
3. Take its screenshots on the branch while CI and the candidate run: the test app on the new engine
   (`pr-screenshots`; #228 shows which checks).
4. `scripts/release.sh merge N` when its checks pass. Merge nothing between the engine commit and this merge (the
   docs PR neither: the squash would no longer have the files `build` passed on, and `publish` would wait for main's
   own CI), and nothing after it but docs. Any other push to its branch (a fix, a rebase): start the candidate again.

## 5. Candidate
```bash
scripts/release.sh candidate VERSION [BRANCH]
```
Builds the release now, from BRANCH's head (main by default): the app signed, the image notarized, the appcast and
its deltas, about 16 minutes on a Mac after the wait for one. Start it as soon as the files to release are known:
main after step 2, the branch of step 4, or, without apksim, the branch of the last PR of step 2 while its checks run
(fix VERSION first). The branch must have main's last commit (the script warns when it has not). The tag promotes it
if the tagged files are the candidate's, or differ only in `docs/`, `.claude/` and the Markdown at the top: step 6's
docs may land after it. Anything else, and the tag builds the release again (no harm, ~15 minutes more). A newer
candidate of the same version cancels the older one, and the tag waits for the newest.

## 6. Docs
Only if what landed made docs stale: README.md (features, options, build table), `docs/` (RELEASING.md, PLAN
files), `PRIVACY.md` if network behaviour changed. Match the existing style; do not invent measurements. Use the diffstat
from step 1 to decide, read only the files a change touches. Commit in the docs worktree, open a PR "Docs for VERSION:
...", attach a picture of the changed passage (`pr-screenshots`), merge it with
`scripts/release.sh merge N`. Skip the step (and the PR) when nothing is stale. Write it while step 4's CI or step 5's
candidate runs, and merge it after the PR the candidate was built from.

## 7. Tag and wait
```bash
scripts/release.sh tag VERSION
```
It creates the annotated tag `vVERSION` on `origin/main` and pushes it without waiting for main's CI (it refuses a
commit whose run on main failed): a draft reaches nobody. It then waits for both: `release.yml`, which promotes the
candidate (a minute or two once it is built; it waits for one still building) or else builds the release from the tag
(sign, DMG, notarize with the smoke and the deltas made meanwhile, appcast, draft; about 15 min, more when Mac runners
are scarce), and `build` passing on the tagged files, which it says how it knows (a run on main, the pull request's
own run on the same files, or only docs on top of one; `scripts/release.sh ci` asks without tagging). It says whether
a candidate was promoted. It exits 75 after ~9 minutes with either still going: run `scripts/release.sh wait VERSION`
(foreground, 10-minute timeout) until it reports both. **Never end the turn while either is in progress**: a
background watch would leave the draft unpublished.
**Stop** if the run fails: the script prints the failing log tail. A tag that has a release already fails at once
(`promote`'s first step): delete that draft (`gh release delete vX.Y.Z`), then delete and re-push the tag. Pushed
again, a tag promotes the same candidate again; to build anew, start a new candidate first, or delete the old
candidate's run (`gh run delete ID`). Fix a
code or workflow failure on a branch via PR; if it is a missing secret, tell the owner which (docs/RELEASING.md). Move
the tag only after the fix is on main, and say you are moving an unpublished tag (`gh release delete vX.Y.Z` if a
partial draft exists, then delete and re-push the tag). **Stop** too if `build` fails on the tagged files: the draft
must not be published. A flake: run main's run again (`gh run rerun ID --failed`) and wait again; otherwise the same
as a failed run: fix main, then move the tag.

## 8. Publish
```bash
scripts/release.sh publish VERSION notes.md
```
Refuses files `build` has not passed. Checks the draft has the DMG, its SHA-256, the dSYM zip and a signed appcast
carrying VERSION, publishes it with the notes, and checks the live update feed (`releases/latest/download/appcast.xml`) now serves VERSION. Installed copies
update from that feed. Publishing also runs the `tap` job, which puts the version in the Homebrew cask
(`aglose/homebrew-apksim`, `Casks/greenroom.rb`); check it with `gh run list --workflow release.yml --event release -L 1`.
Re-read the notes against the privacy rule before running.

## 9. Report
Version and release URL; with apksim, its version and release URL; PRs merged (links); PRs left open and why; docs
changed; whether the tag promoted a candidate or built the release, and the minutes from tag to draft; whether the feed
serves the new version and the tap job passed; what was not verified (no Mac-side install or update was run;
`scripts/update-check.sh IDENTITY` does that). Remove the temporary worktrees.
