# The owner's Mac as a CI runner

`ci.yml`'s `build` needs a Mac, and GitHub's `macos-15` runners are often all taken: a job waits minutes for one,
and one that no runner took in fifteen minutes is cancelled ("The job was not acquired by Runner of type hosted even
after multiple attempts") and stays cancelled until someone runs it again. On 1 December 2026 that happened to 15 of
101 Mac jobs.

So a Mac of the owner's runs `build` first, and GitHub's Macs are what is left when it cannot: busy, asleep, off, on
battery, or not set up at all. Nothing else changes: releases (`release.yml`) are built on GitHub's Macs, with the
Xcode named there.

## How a job gets there

GitHub has no "this runner, or else that one". A job names its runner when it is queued, and waits for it for up to
a day. So the choice is made before `build` is queued, by `ci.yml`'s `changes` job, from what the Mac last said:

- The Mac writes the repository variable `MAC_RUNNER`, `{"state": "idle", "at": <seconds>}`, once a minute while it
  is free (`scripts/mac-runner/host.sh`). With a job it writes `busy`; on battery `battery`; stopped `off`. Asleep or
  without a network it writes nothing.
- `changes` sends `build` to `[self-hosted, greenroom-mac]` when the variable says `idle` and is under three minutes
  old, for pushes and for pull requests from this repository's own branches. Anything else, and every fork's pull
  request, goes to `macos-15`.

The Mac learns of a job by asking: every ten seconds, whether a run of this repository is queued with a job for its
label. (Asked conditionally: GitHub answers "not modified" to a list that has not changed, and that does not count
against the owner's 5000 requests an hour.) It then says `busy`, starts a VM, and the job begins about half a minute
after it was queued.

Two jobs queued within those ten seconds can both read `idle`. The second then waits for the first, about a quarter
of an hour, and runs in the next VM. A job sent to a Mac that then went to sleep waits until it wakes: "Re-run all
jobs" asks `changes` again and sends it to GitHub ("Re-run failed jobs" does not: `changes` passed, and its answer
is kept).

## What runs on the Mac

Each job gets a VM of its own ([Tart](https://github.com/openai/tart), on Apple's Virtualization framework): a copy
of an image, started when a job is queued for the Mac and deleted after it. On APFS the copy is a clone, so it takes
no disk until it is written to. No VM waits for work: an idle one held 8.2 GB of the Mac's memory and 5% of a core
(measured), all day. Between jobs there is only the loop.

- A job sees none of the Mac's files and nothing of the job before it.
- The checks' windows open on the VM's screen, not the owner's, and a Greenroom the owner has open is not in the way.
- `scripts/network-check.sh` has root in the VM and moves aside the VM's own state folder. On the Mac itself it would
  need the owner's password, and would refuse to start while the owner's Greenroom runs.
- The VM is registered for one job (a just-in-time runner), so no registration outlives it.

The image (`greenroom-runner`) is macOS 26 with the Mac's own Xcode copied in, and a login item. Everything else comes
from a folder the VM can only read: GitHub's runner (the newest, looked for once a day, since GitHub stops giving jobs
to an old one), the registration, and two scripts, so a change to them needs no new image.

- `scripts/mac-runner/host.sh`: the loop on the Mac. It says `idle`, asks for a job, starts a VM for it, waits for
  the VM to shut down and deletes it.
- `scripts/mac-runner/vm-agent.sh`: in the VM at login. It unpacks the runner, lets it take one job, shuts down.
- `scripts/mac-runner/job-started.sh`: in the VM before a job's first step. See below.

The VM has 6 of the Mac's cores and 8 GB of memory (`GREENROOM_RUNNER_CPUS`, `GREENROOM_RUNNER_MEMORY_MB` when the
image is built), for the length of a job, and the Mac is kept awake for that long.

### The engine's video in a VM

In a macOS VM, VideoToolbox offers a paravirtualized H.264 encoder that opens the engine's low-latency session and
then fails every frame (-12908; seen with macOS 15 and 26 guests on a macOS 26.1 host). Engine 0.74.0 then streams
JPEG, and `--smoke-stream` fails: the first job through the Mac failed so. An engine with apksim#717 falls back to the
ordinary encoder; with 0.74.0 and only that change, every step of `build` passed in the VM. Start the loop only once
`engine.lock` names an engine that has it.

### Xcode

GitHub's runners build with Xcode 26.3 (`ci.yml`); the VM has whichever Xcode is in the Mac's `/Applications` when
the image is made, the one the app is written with there. A pull request can therefore be built by either, depending
on which Mac was free. A release is always built by 26.3, on GitHub's.

It is copied in as a tar stream, not through a shared folder: a macOS 26 guest read every symbolic link in a shared
Xcode as "Too many levels of symbolic links". `host.sh image` checks Xcode's signature in the VM afterwards.

## Whose code runs there

The repository is public, so a pull request's code is anyone's code, its workflow files included: a fork's `ci.yml`
could name the Mac's labels in any job. A personal account's repository has no runner groups to keep a runner to one
workflow, so the VM enforces it itself, outside anything a pull request can change: `job-started.sh`, run by the
runner before a job's first step from the read-only folder, ends every job that is not `ci.yml`'s `build` of this
repository for a push, a manual run, or a pull request whose head branch is in this repository (read from GitHub's
event payload, which a fork cannot change). It does not just fail: a failed hook still lets a step with
`if: always()` run, so it kills the job's worker. (Tried on the real runner: a scratch workflow naming the Mac's
labels, with an `if: always()` step, ended failed with none of its steps run. The same workflow ran its step when
the hook's path had a space in it, which the runner cannot start: a hook that does not start stops nothing, so
`vm-agent.sh` runs it from a copy in the home folder and takes no job without it.) Keep "Require approval for all
external contributors" on as well (Settings → Actions → General), and read a fork's workflow changes before approving
a run.

What a job that is let in can reach is the VM, the network the Mac is on, and the read-only folder: the two scripts
and the runner. The registration is removed from the folder as soon as the runner is listening.

Try the hook again after changing it or `vm-agent.sh`: push a scratch branch with a workflow `on: push` whose one job
has `runs-on: [self-hosted, greenroom-mac]` and a step `if: always()` / `run: echo ran`, and see the job fail with
no steps, half a minute later. Then delete the branch.

## Setting it up

Needs an Apple Silicon Mac with about 60 GB free (the base is 33 GB on disk, the image 12 more, a job's VM up to 15), Xcode in `/Applications`, and `gh` signed in as the repository's
owner (registering a runner and writing the variable are the owner's to do).

```bash
# Tart: the notarized app from its releases (or `brew install openai/tools/tart`, which builds nothing but wants
# current Command Line Tools)
scripts/mac-runner/host.sh image      # the VM image: fetches the 27 GB base and copies Xcode in, about ten minutes
scripts/mac-runner/host.sh install    # copies the scripts out of the checkout and starts the loop at login
scripts/mac-runner/host.sh status     # what it is doing, and what ci.yml is told
```

`install` copies the scripts to `~/Library/Application Support/greenroom-mac-runner` and runs them from there, so a
branch switched in the checkout changes nothing under a running loop. After changing a script, `install` again. Its
log is `~/Library/Logs/greenroom-mac-runner.log`.

```bash
scripts/mac-runner/host.sh uninstall  # stops it, deletes the job's VM, says `off`
tart delete greenroom-runner          # the image, and its disk
gh variable delete MAC_RUNNER         # not needed: `off` and a stale time both mean GitHub's Macs
```

A new Xcode on the Mac is not in the image until it is made again: `uninstall`, `tart delete greenroom-runner`,
`image`, `install`.
