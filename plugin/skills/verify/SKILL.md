---
name: verify
description: Verify a change to an Android app in Greenroom's simulators - say what you set out to do, build this worktree, see which screens differ from the base, drive the app, check each criterion and ask the person to review. Use after changing an Android app's code or resources when the greenroom tools are available, or when asked to run, try, screenshot, compare or verify the app or an APK.
argument-hint: "[what to verify]"
---

# Verifying a change with Greenroom

Greenroom runs Android APKs in simulators on this Mac, and the person at the Mac sees the same simulators in its
window. Its tools are this plugin's `greenroom` server (`session`, `build`, `changes`, `history`, `launch`, `tap`, `type`,
`spec`, `check`, `review`, `screenshot`, `compare` and more). Use them instead of adb, an emulator or Gradle's install tasks.

What to verify: $ARGUMENTS

If that is empty, verify the change this worktree makes: read the diff, decide which screens it touches, and check
those.

## The loop

Work from the worktree you are changing (if it is not the one you were started in, pass its path as `worktree` to
every tool that takes it). Each worktree of a repository in Greenroom is a session, with its own
build, simulator and app data. Your first call from a worktree with an Android app in it adds its repository; the
person sees that and can undo it.

1. **`session`**: the branch, whether its build is `current` or `stale`, the default recipe and the base. It only
   reads.
2. **`spec`**: say what you are about to do, before you do it: a `title`, the `text`, and the `criteria` you will
   check, one checkable sentence each ("The total shows two decimals"). The person sees it beside the simulator and
   watches each criterion get ticked. Call it again when the task changes; a criterion whose words stay keeps its tick.
   When the task came as a spec file in the repository (`specs/HS-12.md`, an issue written up as Markdown), give
   `file` instead of your own words: its heading is the title and the list under "Acceptance criteria" the
   criteria. They are then the task's, not yours: to change one, change the file and say why. A criterion you
   take out after checking it is shown to the person as taken out. When the task came from a 3rd-party source (a
   Jira ticket, PRD, ERD, Linear/GitHub issue), pass `source` (e.g. `jira`, `prd`, `erd`), `source_id` (`PROJ-123`),
   and `link` so Greenroom shows its provenance beside the criteria.
3. **`build`**: runs the recipe and waits. It answers `built <key> ...`, or the last error lines of the build log:
   fix those and call it again. If it says `still building`, wait with **`jobs`** (`action: wait`, `job`: the id it
   names) rather than calling `build` again, which starts a new build once that one has ended. Skip it only when
   `session` says the build is `current`. With `launch: true` it also launches what it built and answers its first
   screen (step 5 in the same call).
4. **`changes`**: the new build against the base, screen by screen. `+ Name (new) [s4]` and `- Name (gone) [s9]` are
   screens the change added or removed; `~ Name: 4,812 px differ, 1 route added, 2 texts changed [s3]` is a screen that
   differs, with why after the colon, and `> Name: "Open Home" now leads to Inbox` is a control that was redirected.
   When both builds have a stored map the first line says `changes from history` and nothing was walked.
   `screenshot` with `screen: "s3"` and `side: "diff"` (or `head`, `base`) shows where. Screens you did not mean to
   change are the finding. A `not finished: ...` line means the walk of the app stopped early, and
   `? Name (not reached: ...)` is a screen it did not get to: the other lines stand, calling again gives the same
   answer, so cover the screens you care about yourself in steps 5 to 7. **`history`** lists the maps stored for earlier
   commits (what changed at each) and, with `screen`, one screen's lineage; `screenshot` with `screen` and `commit` shows
   a stored picture.
5. **`launch`** with no `apk`: the session's simulator, on its newest build, with its data kept.
6. **`tap`** and **`type`** to reach the screens the change touched. `tap` with `ms` (say 1500) is a long press: it holds
   the touch still that long, for a context menu, a drag handle or a "hold to" button.
7. **`check`**: texts that must be on screen (`visible`) and must not (`absent`), answered `PASS` or
   `FAIL | ... | not on screen: "Saved"`. This is the verdict; do not judge by eye what `check` can assert. After an
   action whose result takes a moment, give `timeout_ms` instead of calling `wait_for` first. Give
   `criterion` (its number in the spec, or its words): a `PASS` ticks it for the person and a `FAIL` marks it failed,
   at that moment of the recording. A text matches any part of a node's in any case; `exact` matches the whole text as
   written (for "this button is gone"). Check every criterion on the build you ended with. An APK CI built: **`link_apk`**
   it, then `launch` with no `apk`, so the checks are of the session's build (one launched beside it ticks as
   "beside the session"). For non-text criteria, pass `criterion` directly to `network` (with `expect_status`),
   `accessibility` (with `max_issues`), `tests`, `snapshots`, `replay`, or `changes` so Greenroom records
   machine-observed proof instead of your word alone. What a node is beyond its text goes in `check`'s
   `properties`, read by Greenroom: a composable's `param` (`{"ref": "e12", "param": "style", "equals": "SUBTLE"}`),
   a `modifier` value, a `semantics` property, the `description` or `resource` of an icon inside it (`"contains":
   "check"`, `"excludes": "calendar"`), its fill `color` (`"#2E7D32"`), or `differs_from_base` (a percent of its
   pixels, against the base build running beside it). When **fixing a bug (Red → Green)**, reproduce the bug on the
   base build first with `check` (or `replay`) passing `criterion` and `phase: "repro"` so Greenroom records
   `Reproduced ✗`, then after fixing run `check` again to prove `Reproduced ✗ → Fixed ✓` and `changes` for regressions.
   For the pull request, **`evidence`** writes each criterion's before (the repro's still) and after as PNG files and a
   Markdown table that shows them (`crop` cuts them to the checked nodes): upload the pictures, paste the table.
8. **`screenshot`**: only for what text does not show (pictures, layout, colours), or as evidence at the end. For
   one control, `ref` or `text` (or `x`, `y`, `w`, `h`) answers only that part, at a fraction of the tokens; `out`
   writes the picture to a file in the worktree and answers its path, for evidence. A
   criterion neither texts nor `properties` can settle is ticked with `check`'s `criterion`, `passed` and a `note` of what you saw:
   the person is shown it as your word, not as something Greenroom saw.
9. **`highlight`**: before you ask the person to look, show them where. `ref` or `text` puts a glowing outline
   round a node, with a `note` beside it ("The total now has two decimals") and a `gesture` shown on it (`tap`,
   `long_press`, `swipe_up`, `swipe_down`, `swipe_left`, `swipe_right`); `marks` takes several on one screen.
   `steps` lays out the way to repeat what you verified, one step shown at a time:
   `[{"text": "Settings", "gesture": "tap"}, {"gesture": "swipe_up", "note": "Scroll to the end"}, {"text": "Version", "note": "Now says 2.4"}]`.
   A step is done when the person makes its gesture, and later steps name their node by `text`, as their screens
   are not there yet: bring the simulator to the screen the first step starts on. Nothing is sent to the app. A
   mark shows for 8 seconds unless `hold` (steps stay until walked); `clear` takes it away, and without arguments
   it answers how far the person is. You are told when they go on from each step and when they have walked them.
   To walk the person through screens you drive yourself, give each step a `button` (`"Next"`), then call
   `highlight` with `wait` (`timeout_s` up to 1800): it answers when they press it, and you bring the app to the
   next step's screen. If your turn ends while they are still walking, it is answered with where they are: wait
   again. They can ask you something from a step; it comes as "--- from the person", and ends the wait.
   The note is a label; say the rest in the step's `body` (Markdown: what the old build showed here, what this one
   shows and why) and give its `before` picture (a PNG in your worktree, or `before_screen` with a screen id from
   `changes`), with a `title` for the path: Greenroom's Session panel shows them beside the simulator while the step
   does, so the person reads the walkthrough there rather than in your chat.
10. **`review`**: when you are done, with a `summary` of what you did and checked. The session is filed as ready for
   review and the call waits for the person. It answers `approved`, or `changes requested:` with their comments; one
   pinned to a node names the node, where it is, and comes with a picture. Make the changes, check again, call
   `review` again. If it answers `still waiting`, end your turn: the answer reaches you with your next call or when
   your turn ends.

Report what you checked and what each `check` answered. A `FAIL`, a crash in `changes` or an unexpected `~` line
is a result to report or fix, not to explain away.

**The person can speak to you at any time.** A block that begins `--- from the person at the Mac, in Greenroom` at
the end of a tool's answer is theirs: a comment, or their answer to your review. Act on it before going on.
`feedback` reads what you have not been given, and `feedback` with `all` everything again. Only the person approves
and merges: no tool does either.

## Reading the answers

- **Screens are text.** `launch` and `screen` answer one line per node: `e7 "Sign in" click`, `e9 "Email" field`.
  A reference (`e7`) stays the same node while it is on screen. Tap by `ref` or by `text`.
- **Every action answers with what changed**, once the app has gone quiet: `~ e3 "0" -> "1"` (changed),
  `+ e12 "Saved" click` (new), `- e5 "Loading"` (gone). Read that instead of calling `screen` again. Only text is
  compared: when an action changes colours or pictures alone, the answer says the text did not change.
- **On another screen** a long diff is replaced by its main nodes: what can be tapped or typed in, then texts.
  `changes` on an action asks for less or more: `none` while walking a known path, `summary`, or `full`.
- **`wait_for`** waits for a text to appear or go. Never sleep.
- **`sequence`** runs up to 20 steps (`tap`, `type`, `key`, `swipe`, `back`, `open_url`, `broadcast`, `notifications`, `set`,
  `wait_for`, `check`, `run_script`) one right after the other and answers once. Use it when steps cannot wait for you in between, as with
  a code that expires. It stops at the first that fails and says what did not run.
- **`broadcast`** sends the running app a broadcast intent (a debug receiver's action and typed extras) without
  restarting it.
- **`notifications`** lists what the app posted (titles, texts, progress, action buttons, keys), and `open`, `action`
  with `key`, `dismiss` or `clear` act on them as the person's touches on the shade do. An app that targets Android 13
  or later needs `set permission grant android.permission.POST_NOTIFICATIONS` first.
- **`logs`** gives the app's log lines since the last call: look there after a crash (`level: "E"`). `tag`, `level`, `filter` and `match` narrow them; `match` with `group` answers only what it found.
- With several simulators running, each tool takes `sim` (`s1`, `s2`...).
- **`label`** tells the person which simulator is which and which one waits for them: `name` is a short name of your
  own, `status` one line on where you left it (`ready for review on the Pages screen`). Set the status when you were
  asked to bring the app somewhere and stop; it goes by itself when you act on that simulator again.

## A/B against another build

`changes` compares whole builds. To compare one flow, `launch` the other APK as well (it starts beside the
session's simulator), do the same steps on each with `sim`, then **`compare`**: `-` is only on the base, `+` only on
the other, `>` moved, with the share of pixels that differ. `s1 vs s2: SAME` means the change did nothing visible on
that screen. `set` changes appearance, locale, font scale, rotation and more on either.

When the app needs a sign-in or set-up, do it once: **`checkpoint`** `save` keeps that simulator's app data under a name
(it restarts the app; the simulator has a new id), and `launch` with `data: NAME` starts either build on a copy of it.

## Debugging what you see

When something looks wrong, look before you guess:

- **`network`** lists the app's requests (`failed: true` for failures); `network` with `id` shows one exchange's
  headers and bodies, and `path` (`data.items[0].name`, or `items[*].name` and `items[10:20]` for one line an element, `items[?status=='DONE'].{id,start}` for some fields of the ones that match, `first` for the first N) or
  `grep` (with `context` lines around it) only that part of the bodies. **`network_rule`** mocks, fails, patches or
  slows a request to reproduce a server problem.
- **`perf`** answers frame rate, frame times, memory and CPU; **`accessibility`** audits the screen; **`inspect`**
  gives one node's resource id, bounds, tap box, class, state and the path above it.
- **`tree`** is the UI as a tree where `screen` is a list: the accessibility tree (refs as in `screen`, so you can tap
  what you read), `kind: "views"` for the real View hierarchy (visibility, alpha, transforms), `kind: "windows"` for the
  windows (a menu or dialog is a window of its own; `all: true` includes the ones under it). `ref` or `text` answers one
  subtree, `up` climbs to its row or container, `depth` cuts it. `kind: "compose"` is views and Compose's layout nodes
  as one tree, each with an id (`c220 BasicText Home.kt:79 {padding clickable} ×12/0`); `inspect` with that `id` gives
  its modifiers' values, the composable's parameters and the calls around it.
- **`recompositions`** finds what recomposes too often: `action: "on"` (names and counts; `recreate` for a screen
  composed before), use the app, then `recompositions` answers the composables that ran most, with their call sites
  and node ids; `reset` between tries.
- **`set`** also covers the Device pane: `clock`, `thermal`, `fold`, `keyboard`, `push`, `lowmemory` and more.
- **`devtools`** turns on adb or a debugger port, or records the app's traffic to a HAR and replays it. Each restarts
  the app with its data; the answer starts with the simulator's new id.
- **`recorder`** keeps the last while of a session; `save` it and **`replay`** it on another build to see whether the
  change altered behaviour. **`tests`** runs instrumentation tests; **`snapshots`** the owner's screenshot tests.
- **`sessions`**, **`jobs`**, **`workspace`** and **`app`** show (and change) what Greenroom is doing and how it is set up.

## From a shell

The same tools are the `greenroom` command. When it is not on the PATH (`command -v greenroom`), the server's
instructions say where the app's own copy is: run it by that path. For example `greenroom session`,
`greenroom build`, `greenroom launch app.apk`, `greenroom tap --text Add`, `greenroom check --visible Saved`.
`greenroom tools` lists them and `greenroom help TOOL` gives one tool's arguments. Run it from the worktree, or pass
`-C DIR`. An answer is printed as the tool gives it; a picture is saved and its path printed (`--out FILE` says
where). The exit status is 0, 1 when the tool failed or a `check` (or `sequence`) answered `FAIL`, 2 for a wrong argument and 3 when
Greenroom could not be reached. Prefer the tools themselves when you have them: the command is for scripts and for
a harness without them.

## What you cannot do, and what to do instead

- **Paused.** The person can pause the agent in Greenroom. While paused every action is refused (`build`,
  `changes`, `launch`, `tap`, `type`, `set`...); only reading works, and `spec`, `review`, `feedback` and `evidence` (`session`, `simulators`, `screen`, `check`,
  `wait_for`, `compare`, `screenshot`, `logs`, `network`, `perf`, `sessions`, and the other tools when they only list or answer a status). Do not retry an action: tell the person that Greenroom's Agent button (✦) has the switch, and wait.
- **Taken over.** The person can take one session's device (`The person at the Mac took over this session's
  device`): your actions on it wait, reading still works, and so do `spec`, `review`, `feedback` and `evidence`. Do not retry in
  a loop: the answer of your next call after they hand it back says so (`--- from Greenroom`).
- **`remote` builds need the person's consent.** The `remote` recipe uploads source code to the person's own
  account, so it runs only after they allowed it for that repository in Greenroom. You cannot give that yes: if
  `build` says so, ask them to allow it in the app, or use another recipe.
- **`ci`** fetches what CI already built for the commit and never starts a workflow. With no run, it says so.
  After you push, Greenroom watches that commit's runs by itself: you need not hold a `build` call open. `session`
  has a `ci:` line, and a block that begins `--- from Greenroom` tells you when CI built it (the session's simulator
  then runs that build), passed, or failed, with the run's address.
- **`changes` never builds the base.** For a base nothing has built it says what would build it; pass `base` as
  `session:BRANCH`, `pr:NUMBER`, a branch, tag or commit, or the full path of an `.apk`.
- **Not a session.** `this folder is not a worktree of a repository added to Greenroom` comes with the reason in
  brackets: no Android app was found in this repository, the person removed it from Greenroom (only they can add it
  back: do not try `session_action add_repository`), or agents are paused. `session`, `build` and `changes` need a
  session; without one, `launch` with the full path of an `apk` and the driving tools still work.
- `build` and `changes` wait at most 200 s per call, then say they are still going: call again, which joins the same
  run.
- Sign-ins are the person's: never ask for or type passwords. If the app needs one, call `scripts`: a sign-in script the person allowed can be run with `run_script` (it types their stored credentials, which you never see); otherwise ask the person to sign in, or offer one with `propose_script` (they read it in Greenroom and approve it before it can run; name the variables it needs, never a password, and in `reads` any field of the app's traffic it needs, such as a device-code sign-in's id: `gr traffic ADDRESS FIELD` prints it).
- While you drive a session's simulator its screen is recorded on this Mac, for the person to review.
- Some settings are the person's alone (telemetry, the pause switch, recording agents, sharing maps, custom recipes):
  `app` and `workspace` show them and refuse to change them. Ask the person instead.

If the tools are missing or the server failed to start, Greenroom.app is not installed where the plugin looks
(`/Applications`, `~/Applications`, Spotlight): say so instead of falling back to an emulator silently.
