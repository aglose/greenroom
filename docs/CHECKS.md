# Checks

Every `Greenroom --<name>-check`, how it is started, what it needs and who runs it. AGENTS.md has the rules; this is
the list. `scripts/bundle.sh --check` (CI) runs the ones marked CI. Nothing runs the others by itself:
`scripts/checks.sh` does, on request.

## Where a check keeps its state

A check never uses the person's state folder (`~/Library/Application Support/Greenroom`). On it, the check's copy
of the app would publish its agent endpoint over theirs, clear the tokens of the simulators they have running and
show their sessions. `Engine.swift` chooses the folder, in this order:

1. `GREENROOM_STATE=<folder>` with `--agent-check` on the command line. The variable alone counts for nothing.
2. The check's `DIR` argument, for the checks `Engine.checksWithFolder` lists (every check that opens the app's
   window and takes a `DIR`, and two without a window): the state is `DIR/<name>-check/engine-state`.
3. Neither: the check is refused, with exit status 2 and a line saying so, before anything is read or written.
   (`--privacy-check` is the one exception: it must run where a customer's copy does, and
   `scripts/network-check.sh` moves the person's folder aside first.)

So a check started as its header comment says is safe, and one started wrongly stops. A new check with a window
either takes a `DIR` and joins the list, or asks for `--agent-check` and `GREENROOM_STATE` as the waiting check
does. Use `--agent-check` only where the header asks for it: it also changes what the app does (the Connect screen
is shown on an empty state, agent sessions are not adopted), which the other checks were not written for.

## Running them

```bash
swift build
scripts/checks.sh --quick            # no window, no engine: under a minute
scripts/checks.sh                    # every check CI does not run: about 35 minutes, windows on screen
scripts/checks.sh sessions builds    # some of them
scripts/checks.sh --list --all       # how each would be started
```

Each check gets a scratch folder under `/tmp`, removed afterwards with whatever it left running; a failing check's
output is kept. Run `--quick` after a change to anything a headless check covers, a check by name after a change to
what it covers, and all of them before a release or after a change to `Engine.swift`, `Workbench.swift` or
`SessionsController.swift`.

By hand, the forms are (EXE is `.build/debug/Greenroom`, ENGINE and APK as in AGENTS.md):

```bash
EXE --<name>-check                                                      # plain
EXE --<name>-check DIR                                                  # dir
EXE --background --<name>-check DIR                                     # view
GREENROOM_ENGINE=ENGINE EXE --background --<name>-check DIR APK         # apk
GREENROOM_STATE=DIR/state EXE --background --agent-check --<name>-check DIR   # agent
```

- `DIR` is a folder that exists and is the check's alone. A check resolves it once at the start, and a path under
  `/private` that is not there yet resolves differently from the files made in it later: `--connect-check` given
  `/private/tmp/new` fails 13 steps that pass with `/tmp/new` or with the folder made first.
- A state folder with an engine in it is hundreds of megabytes, and the engine leaves standby processes:
  `APKSIM_HOME=<state>/engine ENGINE/apksim --stop-standbys`, then remove the folder.
- Run the bare executable. Its preferences are a domain of its own (`Greenroom`); a check run from a `.app` reads and
  writes the preferences of the installed copy with that bundle id.
- A check with a window shows it on this Mac. With the screen locked the pictures it saves are Core Animation's
  drawing, without the video.
- One at a time, and not beside another Greenroom that is walking: the checks that only look wait a fixed time
  for a simulator, and a walk shares the Mac's simulators with every other walk on it. `scripts/bundle.sh --check`
  runs `mcp-check.py --sessions`, which walks, beside its other checks: none of them walks or only looks.

## The checks

Start: `plain`, `dir`, `view` (a window of its own, no app state), `apk`, `win` (the app's window, no engine),
`agent` (`--agent-check` and `GREENROOM_STATE`). Time: one run on an M-series Mac with other work going on.
"Looks" means the check prints what it saw and saves pictures for a person to look at, and fails only by not ending.

| Check | Start | What it covers | Run by | Time |
| --- | --- | --- | --- | --- |
| `answers` | plain | what an action and the network tool answer, from made-up screens | hand | 1 s |
| `map-contract` | plain (or `DIR`) | map history's stored form and its fixtures | hand | 1 s |
| `map-pairing` | plain | pairing finds the fixtures' lineages | hand | 1 s |
| `map-layout` | plain | the map's layout on the fixtures | hand | 3 s |
| `jobs` | plain (or `DIR`, for pictures) | the job queue's order, lanes, limit, holds and gates | hand | 1 s |
| `unreachable` | plain | the stage's "Can't reach" notice | CI | 1 s |
| `device-shape` | plain | which body a screen is drawn in | CI | 1 s |
| `tree` | plain | the engine's accessibility tree, view hierarchy and windows parsed from made-up answers, and the lines the `tree` tool makes of them | CI | 1 s |
| `logs` | plain | what the `logs` tool answers of made-up log lines: a tag, a minimum level, a regex or only its capture group, the last hit, long lines cut unless `full`, and the errors | CI | 1 s |
| `qr` | plain | QR codes drawn on made-up screens with Core Image's generator: an activation link decoded where it is drawn, two codes in reading order, one that is no link, none; which payloads may go to the browser (http and https only); what the `qr` tool counts as and is recorded as | CI | 1 s |
| `inspector` | plain (`GREENROOM_UI_SAMPLE` optional: a saved `ui tree` to time) | the inspector's rows from made-up answers: keys that stay with a node as a list scrolls and windows come and go, the difference that turns the outline into the next reading, filters, picking at a point, the two trees joined; the Compose layer's `ui tree`, `ui node` and `ui at` (keys from the engine's ids, a host's calls kept across `since`, counts tied to their composable, a row recomposing lit, a minified app's notes, the agents' lines), `check`'s properties (what is asked, refused as a whole; parameters, modifiers, semantics and a view's resources read from `ui node`; a fill colour and a difference from the base from made-up pictures), and what a reading costs | CI | 1 s |
| `highlight` | plain (or `DIR`, for pictures) | what an agent points out: a mark follows its node, a path goes on with the person and tells the agent each step, a step's own button, the agent's turn's end held once for each thing the person did and their question from a step (#237), where the outline and note go; a step's Markdown body as blocks, its before picture taken only from inside the worktree and kept small, the path's title, and the Session panel's walkthrough card made of them (#238). With `DIR`, the panel is drawn beside the phone too | CI | 1 s |
| `git` | plain | git's turns beside a scan, a timeout with the pool full; the worktree watcher on a repository it makes in a temporary folder: an unchanged `git status` and the app's own reads report nothing, a commit, a checkout or a push only its worktree, an index written only its own; which rows each reads again; a `git status` that times out or fails is never read as clean (issue 244) | CI | 35 s |
| `claude-scale` | plain | joining thousands of Claude Code sessions costs in step | CI | 1 s |
| `connect` | dir | Connect, against stand-in `claude`, `codex` and Cursor | CI | 13 s |
| `t3` | dir | T3 Code's threads through a stand-in `t3` | hand | 1 s |
| `map-store` | dir | the map history store on small walks | hand | 1 s |
| `map-history` | dir | map history wired into comparisons, no engine | hand | 4 s |
| `map-share` | dir | map sharing through git, a bare origin and clones | hand | 5 s |
| `map-git` | dir | map snapshots in git refs | hand | 17 s |
| `map-export` | dir | the HTML export | hand | 9 s |
| `walk-defaults` | dir | a walk's defaults, its events, what is kept | hand | 1 s |
| `sign-in` | dir (state in `DIR`) | the kept sign-in's store, the wall, the recorded script | hand | 1 s |
| `feedback` | agent, no `DIR` | Report Feedback's text, link and staged screenshots | hand | 1 s |
| `map-impact` | dir (state in `DIR`) | walking only what changed, on a stand-in crawler | hand | 7 s |
| `map-impact` with `APK` (`map-impact-live` in `scripts/checks.sh`) | dir, then `APK` | the same, then a full and a seeded walk on the engine | hand | 2 min, fails: see below |
| `map-surface` | view | the map's renderer on 2,000 made-up screens | hand | 43 s |
| `map-navigator` | view | getting around the map | hand | 6 s |
| `map-detail` | view | the map's detail column and time strip | hand | 6 s |
| `waiting` | agent | the stage with no device, first run's Connect screen | CI | 10 s |
| `attention` | agent | the sidebar by what sessions need; the one status of a session's commit by itself (building, failed, superseded, a result of the commit before) and on the cards (#250); its context menu right-clicked on each kind of row, photographed over the window; a checkout whose `git status` fails shows "changes unknown" and `session` says why (issue 244) | CI | 30 s |
| `review` | agent | the review side of the window, a stand-in `gh`, harness defaults and swaps, Codex and Claude Code draft links with a stand-in opener, a detached review worktree with separate feedback, edited briefs across worktrees and commits, feedback drafts and pins, Details, the independent brief and walkthrough offer. Waiting by job id after a timeout (#245). The panel, stage and card during a build, when the fetched APK is ready to launch, after failure on CI or here, in a narrow window and when a previous result arrives late (#250) | CI | 55 s |
| `summary` | agent | what the Summary window records of a session, a stand-in `gh` | CI | 1 s |
| `rail` | agent, `APK` optional | every button of the right rail leaves the window's shape alone | hand | 3 min |
| `claude` | win | Claude Code's sessions from fixture files, FSEvents | hand | 37 s |
| `resize` | win, `APK` optional | the window takes every width down to its minimum | hand | 16 s |
| `scripts` | apk | per-device app data, variables and scripts, the mute button | CI | 31 s |
| `sessions` | apk | worktrees as sessions, data slots, the warm limit | hand | 35 s |
| `builds` | apk | recipes run, logged, cancelled, queued; `local.sh` on a stand-in `gradlew` | hand | 45 s |
| `main` | apk | main's row, built by itself and kept built | hand | 15 s |
| `recipes` | apk | the `ci` and `remote` recipes on stand-in `gh` and `boat` | hand | 76 s |
| `recorder` | apk | File > Record Screen, read back with AVFoundation (a keyframe every two seconds of frames, #222), also over an app's restart of its own process; a screen stream the engine ends is asked for again, the picture going on, and the window says its picture is paused until it does | hand | 70 s |
| `devhooks` | apk, network | each developer hook on a real simulator | hand | 36 s |
| `evidence` | apk | a session's builds walked in the background, one at a time | hand | 5 min |
| `changes` | apk | the Changes view end to end, tours, the base's map | hand | 3 min |
| `replay` | apk, `OTHER.apk` optional | record, replay, find the first build that differs | hand | 19 s |
| `map` | apk | a walk, the map, "Go there", a comparison from history, pause and resume | hand | 2 min |
| `map-signin` | apk | walks that sign in with a script first | hand | 80 s |
| `shared` | apk, `PEER` | Home on a simulator alone shows the home screen with its one app, whose icon brings it back; then a device two apps share (SharedDevice): the test app's `apksim://crossapp` asks the peer (`testapps/peerapp`, the third argument) for a result and gets it across the two simulators, the device's one tile going from one app to the other and back in place; an activity that is not exported refused; the peer's service bound, its content provider used and its receiver pinged with the peer in the background, and started there for a bind; Back on an app's last screen; the home screen with both apps, and an icon opening one; then `launch` with `with`, `apps`, and the line an action's answer has when the other app comes to the front; with `quiet-app.apk` and `host-app.apk` beside `PEER` (an app with no launcher activity and one that binds its service in its first line, built with it), `apps open` by the package of an app that has not run, the app with no screen started in the background, left off the home screen and left there when chosen or resumed, the host app finding and binding it at its start, opening its one screen and Back from it, its bind kept until a device is made of it, Run Apps Together putting the host first, and an agent launching the companion with the host | hand | 40 s |
| `arrange` | apk | a device alone has its close button under the pointer; devices moved, resized, snapped and closed by hand; the arrangement made smaller and fitted as one, kept apart on a smaller window and when a device opens, spread apart with the Spread button; a name and a status under a device | hand | 27 s |
| `matrix` | apk | a wall of four phones, one mirrored tap. Looks | hand | 29 s |
| `extras` | apk | the Diagnostics pane, an audit, the clipboard. Looks | hand | 37 s |
| `palette` | apk | ⌘K over a running app. Looks | hand | 13 s |
| `stage` | apk | a phone, a foldable and a watch side by side. Looks | hand | 16 s |
| `visual` | apk | the window at each step of a short session. Looks | hand | 49 s |
| `compare` | apk, `X,Y` optional | compare mode, the same and after a tap. Looks | hand | 25 s |
| `inspect` | apk, `MENU` optional | the inspector: a click on the picture picks a node and shows its row and properties, hover, every node's bounds, the Views layer, a filter; with `MENU` (the View test app's `Menu`, `testapps/viewsapp`) a menu as a second window; without it and with an engine that has `ui` (apksim 0.77.0 and later), the Compose layer, then names and counts on the test app's `apksim://inspect?tick=1`, counting. Looks | hand | 45 s |
| `highlight-dialog` | apk | `highlight` steps over the test app's Compose dialog on a 1920x1080 device (#190): each outline round its node where the engine has it, a click on it through the view reaches the app and does the step, one just above it is a miss the note tells, and the agent hears how each step ended. The agent's turn's end is held while the steps are not walked, once for each step done, and a `highlight` wait of 1800 s answers at once when the person went on (#237). A narrated path on a simulator with no session opens the panel with its walkthrough alone, a `before` there is refused, and the pane goes back when it ends (#238). Looks | hand | 25 s |
| `record` | apk | a recording saved from the log panel. Looks | hand | 20 s |
| `bars` | apk | the status bar and gesture handle drawn over the app as the engine says them (`sysbars`), one taken away by `bars status off`, Back by a swipe in from the screen's edge (predictive: `backgesture` start, progress and commit, or cancel when it comes back), the cover of an app that went to the background, and a click that brings it back; Settings' switches for each bar; three-button navigation (`bars nav buttons`: the buttons drawn, no edge swipe, Home acts); the app's notifications (a heads-up for an urgent one, icons in the status bar, the shade from the status bar with quick settings, an action, dismissal, an ongoing one that stays). Looks | hand | 30 s |
| `motion` | apk, `GREENROOM_SLOW_MOTION=6` | the window in the middle of each transition. Looks | hand | 36 s |
| `mock` | apk, network | a request failed, then mocked, from the network pane. Looks | hand | 30 s |
| `network` | apk, network | the network pane and timeline. Looks | hand | 26 s |
| `perf` | agent, `APK` | footprint and processor time against budgets (`.claude/skills/perf`) | hand | 2 min |
| `inspector-perf` | agent, `APK`, `TEXT` optional | the open inspector against the app's frame rate and Greenroom's main thread, on a still and a moving screen, each layer, and the Compose layer with names and counts on where the engine has `ui` (`TEXT` is tapped to start it moving: `Shader` in the test app, `Scroll` in `testapps/viewsapp`; an `apksim://` link is opened: `apksim://inspect?spin=1&tick=1`, 1,048 nodes recomposing every frame) | hand | 2 min |
| `surface` | agent | the window's graphics memory against a budget, and Tab's round of the window (`.claude/skills/perf`) | hand | 64 s |
| `tests` | apk, then `TEST.apk` | the Tests pane on an androidTest APK | hand | not run |
| `snapshots` | apk, then `SPEC.json` | screenshot tests: record, compare, accept | hand | not run |
| `privacy` | `SECONDS APK`, the person's folder moved aside | every pane shown while packets are captured | CI, by `scripts/network-check.sh` | 45 s and more |
| `reports` | agent, `APK`, no `DIR` | the opt-in reports' fields | hand, by `scripts/reports-check.sh` | 1 min |

"network": the test app fetches `https://www.apple.com/`, as an app under test would. Greenroom itself connects to
nothing.

`--map-history-live DIR APK` (comparisons answered from map history, on the engine) keeps its state in `DIR` and is
refused without one, but it is not a check to the rest of the app: it reads the person's own Claude Code and T3
Code sessions, their kept variables and `gh`, as the app does. It is run by hand, by the person. So are
`--t3-live REPO` and `--real-harness`, which read their T3 Code and harnesses on purpose.

## Failing on main, and ones that fail now and then

- `--map-impact-check DIR APK`, the live part, fails every run on engine 0.72.0: "the seeded walk's result equals
  the full walk's apart from origin". The one screen the seeded walk walks again records one source file and two
  resources more than the full walk did (`ui/theme/Color.kt`, `string/app_name`, `style/Theme.ComposeApp`: what the
  app resolves at start, which the seeded walk reaches the screen straight from). More is the safe side for
  `MapImpact`, which walks a screen again when a file it names changes; whether the two must be equal is the
  engine's to say. The rest of the check, on the stand-in crawler, passes: that is `map-impact` in
  `scripts/checks.sh`, and the live part is `map-impact-live`.
- `evidence` often fails "a build against itself differs on no screen": one screen comes out changed, or is reached
  on one side of the engine's pair walk and not on the other. The cause is not known. It was first seen with
  another Greenroom's simulators busy on the Mac (two `evidence` checks started together both fail it), but it has
  failed on a quiet Mac too, on this branch and on `main` alike, and it has passed three runs in a row. No time
  limit is hit, so the engine's walk is not the same twice, and the check is right to say so.
- `map-surface` holds every frame of a scripted pan and zoom under 16 ms, and what it measures is this Mac at
  that moment as much as the map. It passed four runs of five (the other 142 ms, started while the engines of the
  check before it were still quitting; `scripts/checks.sh` now waits for them). An hour later, with other agents'
  copies of the app at work on the same screen, it failed eight runs of eight at 25 to 34 ms in the zoom, on the
  same code that had passed. Run it with nothing else at work, and read a failure of a few milliseconds over as
  the Mac's before the map's.
- `recipes` was seen to fail once on a wait for the stand-in CI's build and not in four runs since. Its waits are
  all for a condition, with limits from 15 s up that a busy Mac can pass.
- `jobs` leaves an empty `greenroom.jobs-check.<pid>.plist` in `~/Library/Preferences` each run: the preferences
  daemon writes one for a suite that was emptied, whichever way it is emptied.
- `sessions` exits with a background walk still writing into its `DIR`. `scripts/checks.sh` ends what a check
  left running before it removes the folder; by hand, do the same.

## The scripts

| Script | What it needs | Run by |
| --- | --- | --- |
| `scripts/mcp-check.py EXE APK` | `GREENROOM_STATE` set to an empty folder: without it, and without a mode, it talks to the person's own Greenroom | CI |
| `scripts/mcp-check.py EXE APK --sessions` (`--tools`, `--history`, `--restart`) | nothing: a state folder of its own | CI (`--sessions`; `--tools` is its part for the panes' tools, `inspect` and `tree` among them) |
| `scripts/plugin-check.py APP` | a built `.app` | CI |
| `scripts/network-check.sh` | root for the capture, no Greenroom running, a built `.app` | CI |
| `scripts/pr-screenshots.py self-test` | nothing | `screenshots.yml`, on every pull request |
| `scripts/promote-release.py self-test` | git, Python 3: made-up commits, runs and files | CI (in `scripts/bundle.sh --check`), 5 s |
| `scripts/reports-check.sh` | a built `.app`. It crashes its copy of the app on purpose, which macOS reports on screen | hand |
| `scripts/update-check.sh IDENTITY` | a signing identity with a team, two builds | hand, before a release |
| `scripts/map-snapshot-check.sh` | Python 3 | hand |

## What cannot run on a Mac as it comes

- `tests` needs an androidTest APK and the app it tests: `GREENROOM_TEST_APK` and `GREENROOM_TEST_APP` for
  `scripts/checks.sh`. The repository has none.
- `snapshots` needs a screenshot spec, a JSON file in a folder of its own: `GREENROOM_SNAPSHOT_SPEC`. The
  repository has none.
- `scripts/network-check.sh` needs root and no Greenroom running, so it is CI's on a Mac where the person's copy is
  open.
- `scripts/update-check.sh` needs a signing identity with a team.
