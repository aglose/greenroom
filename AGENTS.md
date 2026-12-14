# Working on Greenroom

Greenroom is a Mac app that runs Android APKs in simulators (the bundled apksim engine) and lets coding agents drive
them over the Model Context Protocol, beside the person at the Mac. This file is for an agent changing Greenroom
itself. README.md says what the app does; docs/PLAN.md what is built and what was measured on the way.

## The shape of it

- One Swift Package Manager target, `Sources/Greenroom`, one flat folder. No Xcode project, no `swift test`.
- AppKit, not SwiftUI (a handful of screens are SwiftUI; new work follows the file it is in). Runs on macOS 14 and
  later: check an API's availability in Apple's documentation, do not guess.
- One dependency, Sparkle, pinned exactly. Add none without the owner's say.
- The app makes no network connection of its own (PRIVACY.md; `scripts/network-check.sh` holds it to that). Add no
  networking, telemetry or logging of what is the person's.
- `main.swift` reads the flags; `AppDelegate.swift` starts the app; `Workbench.swift` is the main window;
  `SessionsController.swift` the sidebar; `Engine.swift` the only place that starts the engine; `Agent*.swift` the
  agent interface (docs/AGENTS-INTERFACE.md); `plugin/` the Claude Code plugin.

## Building

```bash
swift build                               # .build/debug/Greenroom, the bare executable (about 40 s from clean)
scripts/bundle.sh --variant debug         # build/Greenroom Debug.app, with the engine inside
scripts/bundle.sh --check                 # the release build and every check CI runs: 6 to 35 minutes
```

- CI builds with the runner image's default Xcode, which can be older than yours (`.github/workflows/ci.yml`): use
  no language feature newer than the package's tools version asks for.
- `build` runs in a VM on the owner's Mac when that is free, and on GitHub's Macs when it is not
  (docs/MAC-RUNNER.md). The two have different Xcodes; a release is always built on GitHub's.
- Every debug build shares one bundle id and one state folder. Quit the Greenroom Debug that is running before
  opening another, and open the new one yourself, behind the window the owner is typing in:
  `open -g "build/Greenroom Debug.app"`. Anything you start to try a change stays in the background: `open -g` for an
  app, `--background` for the executable, and no `osascript ... activate`. Taking the keyboard from the owner breaks
  what they are writing in another window.
- Run `scripts/bundle.sh --check` on a commit in a throwaway `git clone --local`, never in the checkout being
  edited: a source that changes during the build fails it.

## Checks

There are no unit tests. A check is a flag, `Greenroom --<name>-check`, and its code a `*Check.swift` file: it prints
`[greenroom] <name>: ok|FAIL <what>` a step and exits 0 or 1. Ones that need no window are run from `main.swift`
before the app starts; the others from `AppDelegate.swift`. docs/CHECKS.md lists every one: how it is started, what
it needs, how long it takes.

- New behaviour comes with a check, or a step in one. A check that needs no window or state goes into
  `scripts/bundle.sh --check` too, which is what CI runs.
- CI runs about a dozen. `scripts/checks.sh` runs the others, each in a scratch folder of its own: `--quick` (no
  window, under a minute) after a change a headless check covers, a check by name after a change to what it covers,
  all of them (about 35 minutes, their windows on screen) before a release.
- **Never run a check on the owner's state.** There it shows the owner's sessions, publishes its agent endpoint
  over theirs and can start fetches in their repositories. A check keeps its state in its `DIR` argument
  (`Engine.swift` lists which do), or in `GREENROOM_STATE`, which counts only with `--agent-check` on the command line:
  `GREENROOM_STATE=<empty folder> GREENROOM_ENGINE=<engine> .build/debug/Greenroom --background --agent-check --<name>-check ...`
  One with neither is refused. Start a check as its header comment says, and add `--agent-check` only where that
  does: the flag also changes what the app does. A new check that opens a window takes a `DIR` and joins the list.
- The bare executable refuses the owner's state folder too (`main.swift`): with a flag it does not know, or with no
  isolation, it would open as the app itself. Make sure the build you run is of the revision that has the flag.
  `GREENROOM_OWN_STATE=1` is for the owner, not for a check.
- A check reads made-up files it wrote itself, never `~/.claude` or anything else of the person's.
- A copy of the app that is running is the owner's: do not quit it, relaunch it or drive it for a test.

## Writing the code

- Comments are plain sentences that say why: what was measured, what went wrong before, which issue. Match them.
- Threads: the package is in the Swift 5 language mode, so the compiler does not catch a data race. The window and
  everything it shows are the main thread's; other work has a named `DispatchQueue` or a lock. Follow what the file
  already does, and keep shared state under the lock or queue it already has.
- Never wait on a program on the main thread. `Git.run` and `Git.exec` run one in its turn on a thread of its own;
  use them for git, and read `Git.swift` before starting a `Process` another way.
- The app is open all day beside working agents. Work that follows a timer or a file-system event must cost in
  step with what changed, not with how many sessions, transcripts or worktrees there are; measure it
  (`sample PID 20 1`, `footprint PID`, `heap PID -sortBySize`) before and after, and say what you measured.
  `.claude/skills/perf` has the commands, the two checks that hold a number and what has been measured.
- A pane or a sheet of the main window is built when it is first shown (`Workbench`, "Panes built when first
  shown"), not with the window: built with it, they were half the app's memory at launch.
- Split a file when you add a type of its own to one already past a thousand lines.

## Commits and pull requests

- A title is a sentence that says what is now true: "Closing the last sidebar row's simulator no longer crashes".
- `main` changes only through a pull request whose `build` check passed, squash-merged. One that changes only
  Markdown or `docs/` needs no Mac runner and skips the build.
- **Every change is verified by looking at it, and no pull request merges without the screenshots.** Pictures of this
  branch's build showing what changed, attached under "## Screenshots" in the description: the `screenshots` check fails
  without them. No kind of change is exempt; one with no window shows what it prints. `.claude/skills/pr-screenshots`
  says how. Open each picture and look at it first, and put nothing of the owner's in one: they are public.
- Nothing personal in anything pushed: no address but the noreply one, no hostname, no path under a home folder.
- Leave `.github/workflows/release.yml`, signing and `engine.lock` alone unless that is the task.
- Releases: `.claude/skills/release` and docs/RELEASING.md.
