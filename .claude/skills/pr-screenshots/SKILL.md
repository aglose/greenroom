---
name: pr-screenshots
description: Verify a Greenroom change by looking at it, and attach the screenshots to its pull request, without which it does not merge. Use before opening or merging any pull request in this repository, after a push that changes what its screenshots show, when the `screenshots` check fails, and when asked to verify a change visually.
---

# Screenshots of a pull request

Every pull request shows its change working: run it, look at it, attach the pictures. The `screenshots` check fails
without them and the pull request is not merged. There is no exempt kind: a change with no window shows what it
changed another way (step 2).

Rules:
- The picture is of this branch's build doing the thing that changed. Never an older picture, a mock-up, a drawing,
  or an unchanged screen that happens to be nearby.
- The repository is public, so is every picture, and one pushed cannot be relied on to go away. No session, path,
  hostname, address, notification or app of the owner's in it. Never photograph the owner's screen
  (`screencapture` of a display) or their running Greenroom: a check's own window, on made-up data.
- Every state rule of AGENTS.md holds (`DIR`, or `GREENROOM_STATE` with `--agent-check`).
- If you cannot verify a part, say which and why under the pictures. If nothing can be shown, leave the pull request
  open and tell the owner. Do not attach something else to turn the check green, and do not weaken the check.

## 1. List what to show
From `git diff origin/main...HEAD`, one line for each thing a person could see or an agent could get that is now
different. Each needs a picture. Add a before picture where the difference is in how something looks (the same check
on a worktree of `origin/main`), and the dark or light, empty, long-text or narrow state where the change touches it.

## 2. Take them

| What changed | Picture |
| --- | --- |
| A window, pane or sheet | The PNGs the check that covers it writes into its `DIR`: `swift build && scripts/checks.sh --keep NAME`, then the newest `/tmp/grcheck-NAME.*` (remove it when done: they are large). One that `scripts/checks.sh --list NAME` starts without `$DIR` (`jobs`) may draw only when given one by hand: its header says. A changed view with no picture gets one: a capture step in its check (`captureWindow(to:)`, or `cacheDisplay` for one view) |
| What is in a simulator | A capture from the covering check, with the bundled test app |
| The agent interface, a command, a script, the engine's behaviour | What it prints, run for real, as a picture: the line below. Show the new answer, not only that a check passed |
| CI, a build setting, signing | The same, of the run it changed: `gh run view ID` or the step's log |
| Performance | The same, of the figures before and after, by one command |
| Documents | The same, of the changed passage (`git show HEAD:FILE \| sed -n 'A,Bp'`), or the page on GitHub where its layout is the change |
| A dependency (Dependabot) | The same, of the build or check that uses it, at the new version |

```bash
set -o pipefail; COMMAND 2>&1 | swift scripts/text-picture.swift SCRATCHPAD/NAME.png "COMMAND"
```

With the screen locked a captured window has no video and no blur. If the change is in those, wait for it to be
unlocked or say it was not verified.

## 3. Look at them
Open every picture (Read) before it goes anywhere. Is the change in it, and right? Nothing clipped, overlapping,
blank or misaligned? Nothing personal? Fix what is wrong and take it again: this is the verification, and the
attaching only its record.

## 4. Attach
Open the pull request first (the pictures are kept by its number), then:
```bash
scripts/pr-screenshots.py attach N SCRATCHPAD/before.png="Before: what it shows" SCRATCHPAD/after.png="After: what it shows"
scripts/pr-screenshots.py check N
```
It puts them in the description's "## Screenshots" section, with the commit they were taken at. Editing the description
runs the check again. A person can drop pictures under that heading instead.

## 5. Before merging
- After any push, ask whether a picture still shows what is there. If not: steps 2 to 4 again, with `--replace`. A
  rebase that changed none of the shown code needs none. The check cannot tell, so this is yours.
- `scripts/pr-screenshots.py check N` passes, and the pictures cover the list from step 1. A pull request someone else
  opened is held to the same: take the missing ones on its branch.
