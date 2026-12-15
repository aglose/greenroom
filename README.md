# Greenroom

A Mac app where coding agents run and verify the Android apps they are working on, while you watch. An agent builds
your app and opens it in Greenroom; it is running in under a second, as an ordinary Mac process, on a device you can
see, click and judge. No emulator, no virtual machine.

The loop it is built for: the agent says what it set out to do, builds, runs the app, checks each thing it
promised, and asks you to look; you see what was checked and when, tell it what to change (pointing at the screen
if you like), approve, and merge. Many agents can do this at once, each in its own git worktree, and the window
puts the ones that need you on top. [docs/AGENT-FIRST-SPEC.md](docs/AGENT-FIRST-SPEC.md) is the design and says how
each part was built. Running an APK by hand is still there: File > Run an APK… (⌘O).

Greenroom is the app around [apksim](https://github.com/aglose/apksim), the open-source engine that runs unmodified
APKs on Apple Silicon. apksim stays a command-line tool with every switch it has; Greenroom bundles a released
version of it and adds the workbench.

**Status: early.** Today:

- **Connect your agents.** On first run, and from File > Connect Agents…, Greenroom lists the agent programs it
  found on this Mac (Claude Code, Codex and Cursor have a connector; any other MCP client gets the command to
  paste), shows what connecting each would run, and connects the ticked ones on one button. Then it gives you the
  words to paste into your agent, for your own project or for the sample app that comes with Greenroom, and
  listens for the agent’s first call. If the Greenroom server is disabled in Codex, enable it in Codex’s MCP settings
  and choose **Refresh** in Greenroom. Connecting a harness also gives it a skill that teaches the loop and
  hooks that tell Greenroom whether its session is working, waiting for you or finished (the same status for
  every harness), and the same screen can put the `greenroom` command on your PATH.
- **An agent brings the work.** With nothing running, the window waits for an agent and shows the words to give
  yours. The first call an agent makes from a git worktree with an Android app in it adds that repository to
  Sessions (the window says so, with Undo), so nothing is prepared by hand. A repository you removed is never added
  again by an agent, nothing is added while agents are paused, and a repository an agent added does not fetch or
  build its base branch until you turn "Keep main built" on.
- **Sessions.** **Your turn** groups review requests and sessions that need you. **In progress** and **Quiet**
  follow, with merged work under **Completed**. Each row shows the thread title when the harness supplies one,
  with the harness icon beside the project folder. A Claude Code thread in T3 Code shows the Claude Code icon.
  Hook-only sessions have no title, so the row uses its pull request or branch. Click the session name in the
  review panel to open its agent’s app. Window > Group Sessions by Repository restores the repository view.
- **Build status.** The sidebar and stage show the current commit and build time. A failure links to the build
  log or CI run. When CI delivers an APK without a simulator set to open, choose **Launch Simulator**.
  A new build or a failed APK takes precedence over an outstanding review request. Open **Details** for the six
  steps (Spec, Code, Build, Run, Verify, Review), previous builds, the spec, pull request and recent agent calls.
  A build for a previous commit is marked superseded. **Merge** in Details runs \`gh pr merge\` as you for the
  commit you looked at. Only you can approve and merge.
- **Review and feedback.** A session is ready when its agent asks for a review or finishes a turn with checks
  on the current build. The top bar counts ready sessions, the Dock icon carries a badge and ⌘' goes to the next
  one. Notifications are optional. Open Review (⇧⌘') to see the agent’s summary, failed checks and evidence
  for each acceptance criterion. A clock marks results from another build or device. They stay out of the
  pass count. **Start walkthrough** appears for a saved path when the current checks passed.
  Pin a comment to a node on the simulator to include a picture. **Send comment** sends feedback separately.
  **Request Changes** includes your draft. **Approve** answers for the current commit. The agent gets feedback
  with its review answer, at turn end or on its next call. Drafts stay with their worktree while Greenroom is open.
- **Task brief and Second opinion.** Both start with the session’s harness marked **Default**. Choose another
  harness without losing edits. Each worktree keeps its edited briefs in memory for the same commit and requirements.
  With no known harness, choose one to begin. **Open in Codex** starts a
  [new desktop chat](https://developers.openai.com/codex/app/commands#deep-links). **Open in Claude Code**
  starts a [new terminal session](https://code.claude.com/docs/en/deep-links). Review and send the draft there.
  **Task brief** opens the current worktree. **Second opinion** leaves earlier results, discussion and screenshots
  out of the brief and asks where to create a separate Git worktree at the displayed commit. This keeps the
  original agent’s pending feedback separate. Uncommitted files stay in the original checkout. The review
  worktree remains until you remove it with `git worktree remove`.
  **Copy** works for an existing conversation, T3 Code, other harnesses and briefs beyond Claude Code’s
  5,000-character link limit. When pasting a review brief, choose a separate checkout yourself. Agents working
  in the same checkout share its feedback.
- **A spec from the repository, and the verdict on the pull request.** `spec` with `file` reads the spec from a
  Markdown file of the worktree (the first heading, and the list under "Acceptance criteria"), so the criteria an
  agent is held to are the ones the task's owners wrote or accepted beside the code, and are changed in that
  file, where the diff shows. A criterion taken out after it was checked is shown as taken out; one only the
  agent vouches for is shown as its word; one ticked by a second agent (another session or harness than the one
  that built the app) says so. **Post What Was Checked** in the session panel adds all of that to the pull
  request as a comment from your GitHub account, with your approval for the commit, for the people who do not
  have Greenroom open; Settings > Agents can do it whenever you approve or merge. No agent tool posts it.
- **Summary** (Window > Summary, ⇧⌘Y, or "Summary" in ⌘K) says what each session took, so a way of working can be judged by
  numbers: your time on it (the minutes it was the chosen session with Greenroom in front, while you were at the
  Mac; time in the agent's own window is not Greenroom's to see), the rounds of rework (the times you asked for
  changes, and how many of those came after every criterion had passed), what the checks missed (your own count,
  set in the row), the issues you filed about Greenroom meanwhile, and the spec's criteria as they last stood. A
  session stays in it after its worktree is gone. Refresh asks GitHub (`gh`, your sign-in) for the issues you
  filed in Greenroom's repository and how many are solved; nothing asks until you press it. Copy as Markdown
  gives the table and the totals for a report.
- **Take Over.** The strip over a session's device says who is driving it. Take Over makes that one session's
  agent wait (it can still read the screen) while every other session's goes on; Hand Back lets it act again and
  tells it so. Agents on different devices never wait for each other.
- **CI, watched.** When a session's commit is pushed, Greenroom follows its GitHub Actions runs by itself (through
  `gh`, your sign-in), shows them in the session's loop, fetches the APK for a repository that builds on CI (the
  session's simulator, when one runs, reloads on it), and tells the agent how it ended. It never starts a workflow. Settings > Agents
  turns it off.
- Run an APK yourself from the APK screen: File > Run an APK… (⌘O) puts it on the stage, with a drop target, a file
  picker, the recent APKs and the sample app; Escape gives the stage back. An APK double-clicked in Finder opens too.
  Each runs as a simulator inside the Greenroom window.
- An app from source, by hand: File > Open Project Folder… adds an Android app's repository
  to Sessions and builds its working copy, and File > Clone from GitHub… clones a repository into `~/Developer` and does
  the same. The app opens when the build lands. For large repositories where local Gradle builds are expensive, each
  repository in Settings > Build Recipes (or its `+` menu) can skip local APK scanning (or stop an in-flight scan from
  the sidebar header), disable local Gradle builds, and run a local **PR APK script** of your own (receiving
  `GREENROOM_PR_NUMBER`, `GREENROOM_REF`, `GREENROOM_SHA`, `GREENROOM_OUT`) to fetch from Artifactory or custom
  storage with your own credentials—Greenroom never contacts Artifactory itself. Your script can write to
  `$GREENROOM_OUT` or print `GREENROOM_APK=/path/to/app.apk` (and `GREENROOM_PR=N`), or you can link any local APK to
  a session/PR from its menu, the command palette, or `Greenroom --link-apk PATH.apk --pr N`.
- The mouse is the finger, the scroll wheel scrolls, the keyboard types, ⌘V pastes.
- Toolbar: Back, Home, Rotate, light/dark, the device (phone, foldable, tablet, desktop, TV, switched while the app
  runs), Screenshot, Restart, Close.
- **Several apps on one device** (File > Run Apps Together…, or an agent's `launch` with `with`): the APKs you choose
  are the apps of one device, as apps installed together are. Each runs in a process of its own, and the stage shows
  the device as one tile: the app in front, or a home screen with every app to open it by. An app's intent for
  another's screen opens that app in the same tile, and its result comes back to the app that asked
  (`startActivityForResult`); an app binds another's service, uses its content provider and sends it broadcasts, the
  other started in the background when it does not run. Each app knows the others from its first line, so one that
  looks for a companion app or binds its service as it starts finds it. An app with no launcher activity (services
  alone) has no icon and runs in the background, for the others. Home (⇧⌘H) shows the home screen and Back on an
  app's last screen leaves it. A simulator alone has the home screen too: Home shows it with its one app, and the
  app's icon brings it back. The log, the network pane and the inspector follow the app in front. Not yet, as the
  engine has none of it: two apps on screen at once (split screen, overlays, a system bar drawn by an app).
- **A phone's system around the app**: the status bar and the gesture handle are drawn over it (Settings > General
  turns either off). Back swipes in from either edge and is predictive: the app gets the swipe as it goes, so its
  own back animation (Compose's PredictiveBackHandler, Navigation's pop) follows the pointer, and Back that leaves
  the app shrinks it toward home. The Device pane's Navigation chooses Gestures, 3-button (Back, Home and Recents
  drawn and clickable) or None. The app's notifications show as on a phone: their icons in the status bar, an
  urgent one dropping in as a heads-up, and the shade (a click or pull on the status bar, or Device > Notifications)
  with each notification's text, progress and actions, ✕ and Clear all, and quick settings (Internet, mobile data,
  Bluetooth, airplane mode, dark theme, Do Not Disturb) that the app follows. With apksim 0.80.0 and later.
- **Side by Side** (⌘\\) shows every running simulator at once, sized so a phone and a tablet get about the same
  area. Device > Open Beside As starts the same APK again as another device. Drag a device by its body to move it
  (it snaps to the stage's edges and the other devices), by the grip at its corner to resize it (its shape kept, never
  too small to use, and as large as the stage from wherever it stands), or close it from the button at its other
  corner; VoiceOver has the same as actions. Moved devices keep their places, also across launches, until Tidy Up
  (⌥⌘\\) tiles them again. A pinch, or ⌘ and the scroll wheel, makes them all smaller or larger together, their
  places among each other kept (⌘- and ⌘= do it in steps), and Zoom to Fit (⌘9, or a two-finger double tap) makes
  the arrangement as large as the stage holds. A stage that gets smaller (the window, a pane opening) shrinks the
  arrangement as one rather than pushing the devices over each other, and a device that opens takes free room.
  While one device is over another a **Spread** button stands at the stage's top: it moves them apart, each near
  where it was, and makes the arrangement as large as the stage holds.
- Under each simulator is what it runs: the session's pull request and branch, or the APK, then the kind of device,
  and first of all the name it was given, by an agent (`label`) or by you (right-click its body, Rename…). An agent
  can also say where it left a simulator ("ready for review on the Pages screen"): that status is shown under the
  caption until the agent acts on the simulator again, so with several open you see which one waits for you.
- **Memory**: once the simulators and Greenroom together take 2 GB (or a fifth of the Mac's memory if that is less),
  the stage's top left says how much.
- **Mirror Input** (⇧⌘M) sends each touch, key and toolbar command to every simulator, at the same place on each
  screen whatever its size.

- **Compare** (⇧⌘D, or File > Compare With APK… for a second build) marks what differs between the chosen
  simulator and the others as you use them: boxes around content that is only on one side or has moved, shading
  over pixels that differ, and a summary under the pictures. With Mirror Input, two builds are driven as one.
- **Changes** (⌘D, "Changes…" in a session row's menu, or the command palette) shows what a session's build did to the
  app, against a base you pick: the repository's base branch, another session, a pull request, a branch or commit, or
  an APK file. Against the base branch nothing of the base is walked: the project's map of it (made by walking it
  once; until that walk is done the sheet says so and compares nothing) is what the build is compared with, and only
  the screens the branch's changed files reach are walked. A session's row then shows "N changed". Against anything
  else Greenroom walks both builds on hidden devices. It shows, in tabs, **Summary** (screens new, changed
  and gone, crashes on either side, what the walk did not finish), **Screens** (added, changed and removed screens in groups; base, head and a difference map side
  by side or under a wipe slider, how the screen is reached, why it was walked again and the texts and controls that changed, and "Go there" to open the screen on the session's simulator), **Map** (the head's
  screen map with new screens green, changed amber and gone red: first only the changes and what is next to them,
  then, in the whole app, with everything else dimmed, the view on the place where screens changed and a stepper
  between such places), **Video** (a recorded tour: both builds taken to
  each screen that differs, played together with a chapter per screen) and **Live** (both builds side by side with
  mirrored input). "Copy summary" puts a Markdown summary on the clipboard and "Open report" opens the crawler's own
  report. The base is never built for you: with no build of it stored or on CI the sheet says so and offers to check
  the commit out as a worktree, and you build it from its row. Closing the sheet does not stop a comparison that
  is running; reopen it to see the result. A tour is recorded on this Mac by two hidden simulators and kept with
  the comparison; nothing leaves the Mac.
- **App data per device**: an app opened plainly keeps its data (sign-ins, databases, settings) per device kind, so
  sign in once on a phone and every later phone of that app is signed in, across restarts of the simulator and of
  Greenroom; a tablet has its own. A second copy on the same device while the first runs starts from a copy of the
  first one's data, dropped when it closes. A fresh launch never touches it. A session's simulator keeps its own.
- **Variables and scripts** for sign-ins and test set-up: add variables (LOGIN_EMAIL, LOGIN_PASSWORD...) in Settings,
  kept in your login Keychain, secret ones masked as `••••` in any output; Device > Run Script (or ⌘K) runs a script
  of yours on the chosen simulator with them in its environment and `gr` on its PATH to drive it
  (`gr tap-text "Sign in"`, `gr type "$LOGIN_PASSWORD"`, `gr wait "Welcome"`). Scripts live in
  `~/Library/Application Support/Greenroom/scripts` (and a session's `.greenroom/scripts`); New Script… writes an
  example. Once a script has signed in from a screen, that screen shows a "Sign in" button on the device whenever
  it comes back (known by its activity and texts, never by what was typed): one click runs the script again, × stops
  offering it there. A variable can also be a 1Password reference (`op://Private/My App/password`): it is read with the 1Password
  CLI each time a script starts, after you approve in 1Password, so credentials never leave your vault for Greenroom's
  Keychain (needs `brew install 1password-cli` with 1Password > Settings > Developer > Integrate with 1Password CLI;
  Test in Settings checks a reference). Build recipes get the other variables too. An agent can run a script you have switched on for agents in
  Settings, as it was then, and never sees a value. An agent can also propose a script, which you read in full and
  approve before it can run; it gets only the variables you tick and, of the app's traffic, only the response fields
  you tick (it is not sandboxed: the review marks where it uses the network).
- **Sign in once**: when a walk stops at a sign-in (its row reads "needs sign-in" and says why), "Sign In Once…" in
  the session row's menu or the Screen Map's sign-in menu opens the app on a device you can see. Sign in as you would
  on a phone and press "Use This Sign-In": that device's data is kept as the repository's sign-in, and every walk
  starts from a copy of it, so the kept one never changes. What you did is recorded as a script in your scripts
  folder, with what you typed kept as variables in the Keychain and never in the script; when a later walk opens on
  the sign-in screen again, Greenroom runs that script on a hidden device, keeps the new sign-in and walks again.
  "Forget Sign-In" deletes the kept data.
- **Signed-in screen map**: in the Screen Map, pick "Sign in with <script>" and the walk first runs that script on a
  hidden device of its own, then walks the whole app on that device's signed-in data (several devices, each on its own
  copy). Your own devices' data is never used or changed, and the walk's copy is removed when it ends.
  A script that fails stops the walk with its last line.
- **Map history**: a walk covers the whole app by default, with no depth or time limit (it stops by itself after four
  hours and says so), on several hidden devices at once: the Mac's performance cores less two, six at most. A walk
  on signed-in data does the same, each device on its own copy of the data. The Screen Map's menus still offer a shallower or shorter walk, and a
  repository's "Quick Walks Only" (a session row's menu) keeps its own walks to two taps and two minutes. While a
  walk runs, the row and the Screen Map say how many screens are found and how many are still to open, and the map's
  placeholder cards take each screen's title as it is explored. A whole-app walk of the base branch's build (the main row) started in the Screen Map
  is the project's map: it records what each screen depends on, pull request diffs start from it and are compared
  with it, and the sheet says so while it runs and after; the automatic walk does not make it a second time. Only a walk made signed in counts as that map, since only it reaches every screen; "Count Walks
  That Are Not Signed In" in the repository's + menu changes that for an app with no sign-in. A long walk can be
  paused ("Pause walk") and gone on with later ("Resume walk"), also after Greenroom was quit. A walk
  started in the Screen Map goes on when the
  sheet closes: the top bar shows how far it has got (click it to reopen the map), asking for another walk joins the
  running one, and stopping one that has run a while asks first. Before an app's first walk the Screen Map shows the
  three things that decide it (the app, signing in, how far) with Walk under them. A finished walk says whether it was saved to the
  history; one of a build made with uncommitted changes is not, until "Save Map to History Anyway" says the changes
  were to files the app is not built from. Every walk of a
  committed, clean build is kept as a snapshot of the app's screens for that commit,
  with each capture stored once however many commits show it. The Screen Map opens a branch's map against the
  snapshot of its merge base with the base branch (or the nearest earlier commit that has one, and says how far
  behind it is): screens added in green, removed in red, modified in amber with why (pixels, structure, text,
  routes). A screen whose layout changed is followed as the same screen, not as one gone and one new. A strip across
  the top holds the stored snapshots; drag its two handles to compare any two, a release candidate against the last
  one included. The map opens on what changed and its neighbours, folds the rest, groups screens by the section they
  hang from, and has filters, search (⌘F) and a minimap; it stays quick at a few thousand screens and zooms from the
  whole map, every card a small picture of its screen, to the capture's own pixels. A screen's column shows base, head and the difference, what text and controls changed, and
  the screen's captures over time. Changes answers from stored snapshots with no walk when both builds have one.
  "Export…" writes a folder with one `index.html` that shows the same comparison in any browser, for people without
  Greenroom. With "Share screen maps through git" on for a workspace (off by default), snapshots are kept in the
  repository under `refs/greenroom/maps` and pushed to origin: outside every branch and pull request, not fetched by
  a normal clone, and found by teammates' Greenroom, also for a squash-merged commit with the same tree.
  `action/` holds a GitHub Action that walks the base branch on CI and pushes the same refs. With an engine that
  records what each screen depends on (apksim 0.58 and later), a walk redoes only the screens a commit's changed
  files could touch and carries the rest, falling back to a full walk for build files, the manifest, app start-up
  code and release builds whose classes name no source file (docs/MAP-IMPACT.md). docs/MAP-HISTORY-PLAN.md has the
  design.
- **Jobs** (⌥⌘J, or the chip in the top bar): every build, walk of an app, comparison and fetched build the app is
  making, for all sessions at once, in the order they run. Nothing is lost by switching sessions: what runs, what
  waits and why, and what ended lately (with its reason when it failed) are in one list. Each job can be cancelled;
  one that waits can be held in its place or moved to the front; a running walk can be paused where it is (its
  hidden simulators are frozen and use no processor) and a running build is stopped and built again when resumed.
  "At once" sets how many jobs run at the same time across the app; one build per repository and one walk at a time
  hold whatever it says. Every running job has a bar that follows the work itself, with the count beside it: a
  build's Gradle tasks against how many the last build like it ran ("214 of about 530 tasks"), the megabytes of a
  CI artifact as it downloads and its speed, the steps of a CI run that is waited for, the screens a walk has
  opened of those it has found. A job that has nothing to count yet has a bar that moves without filling. A script
  of your own gets the same bar by printing `greenroom: progress DONE/TOTAL UNIT` (`greenroom: progress
  1048576/52428800 bytes`, `3/12 steps`, `7/? files` for an unknown total, `7/~19 steps` for one that may grow,
  `40%`, and `-` to take it back); those lines stay out of the log.
- **Inspector** (⌥⌘I): the chosen simulator's UI as a tree that follows the screen, as Android Studio's Layout
  Inspector shows it: every window's accessibility nodes (Views and Compose's semantics), or its Views with their
  visibility, alpha and transforms. Search by text, class or id, or show only what is tappable or has an
  accessibility problem. The pointer over the picture outlines what it is on; a click picks it, opens the tree to its
  row and shows its properties (bounds and size in px and dp, text, state, problems, the same node in the other
  tree). "Show all bounds" boxes every node. While it is open, clicks pick instead of tapping. The **Compose** layer
  (with apksim 0.77.0 and later) is views and Compose's layout nodes as one tree, as Layout Inspector's component tree:
  each composable with its call site, the view's layout XML, a node's modifiers with their values, the composable's
  parameters and semantics. **Counts** shows each composable's recompositions and skips beside it, rows recomposing now
  lit and boxed on the picture; **Reset** zeroes them. A minified app says plainly what it cannot show.
- **Log** (⇧⌘L): the chosen simulator's log as it is written, with a filter.
- **Can't reach**: when the app keeps failing to connect to an address (two failed connects or lookups within a
  minute, and nothing to that host working since), the stage names it and the likely reason, in this Mac's terms:
  nothing on this Mac listening on that port, a local network this Mac isn't on, Tailscale off on this Mac, or a
  name that doesn't resolve. Network opens the network pane; × hides it until another address fails.
  Don't Warn stops warning about the address it names in this app (its package), also on later launches; the network
  pane lists those addresses under Not warned about, each with an × that warns again.
- **Record** (⌥⌘R) turns the engine's flight recorder on: input, log, network, database and screen for the last
  minutes. File > Save Recording writes a `.apkrec` bundle; Save Recording and Open Timeline shows it in the
  engine's trace viewer, as does opening a `.apkrec` file. Bundles replay with `apksim replay`.
- **Agents** drive the same simulators over the Model Context Protocol: the screen as compact text with stable
  references, every action answered with what changed, checks and waits in one call, several steps in one
  (`sequence`), a view pointed out on the screen for you or the steps to repeat what the agent verified laid out on
  it (`highlight`; you can ask the agent about a step from its note, and each step's explanation and a picture of the
  screen before the change read in the Session panel), the whole UI as a tree of nodes, Views or windows (`tree`), app data saved as checkpoints to start later launches on, and named launch settings (one of which can be a
  repository's default launch profile, also in Settings, that every simulator of its sessions, main and pull
  requests starts with)
  ([docs/AGENTS-INTERFACE.md](docs/AGENTS-INTERFACE.md)). The toolbar's Agent button (⌥⌘A) shows the chosen session's
  panel, or every agent's calls, and can pause them all. For Claude Code there is a plugin, with the tools, the status hooks and a skill that verifies a change with them:
  `/plugin marketplace add aglose/greenroom`, then `/plugin install greenroom@greenroom`.
- **From a shell**, the same tools are the `greenroom` command: `greenroom launch app.apk`,
  `greenroom tap --text Add`, `greenroom check Saved` (exit 1 on `FAIL`), `greenroom screenshot --out shot.png`,
  for scripts and for agents without MCP. `greenroom open` shows the window, an APK, a worktree's session or a
  `greenroom://` link.

Still to come: differences in network calls and frame timings.

How a simulator gets on screen: the engine runs headless, sends its screen as H.264 over a loopback connection, and
the app shows it with `AVSampleBufferDisplayLayer`; input goes back over the engine's control channel
(`Simulator.swift`, `Control.swift`, `VideoDecoder.swift`).

## Your APKs stay on your Mac

Greenroom never uploads an APK, and collects nothing about one: not its name, package, contents, screens, network
traffic or logs. Crash reports and usage counts are off until you turn them on, hold no APK data, and wait on your
Mac a day before they are sent, so you can read or discard each one; debug builds never send them.
[PRIVACY.md](PRIVACY.md) has the details and how to check them.

## Requirements

An Apple Silicon Mac, macOS 14 or later.

## Installing

Download the disk image from the [latest release](https://github.com/aglose/greenroom/releases/latest), or with
Homebrew:

```bash
brew tap aglose/apksim
brew trust aglose/apksim      # once: Homebrew 7 loads casks only from taps you trust
brew install --cask greenroom
```

Greenroom updates itself either way, so `brew upgrade` leaves it alone. `brew uninstall --zap greenroom` removes it
along with its settings and state.

## Building

Xcode 26 (or its command-line tools) is all that is needed.

```bash
scripts/bundle.sh --check
```

This downloads the apksim release named in `engine.lock` (checked against the SHA-256 there), builds
`build/Greenroom.app` with the engine inside, signs it (with this Mac's Apple Development identity if it has one, else ad hoc) and runs a bundled test app headless through it.

| Option | |
| --- | --- |
| `--identity NAME` | sign with this identity (`-` for ad hoc). By default: the Mac's Apple Development identity, else ad hoc. A team identity lets the Keychain keep trusting each new build with your variables; an ad hoc build asks for every variable again after each rebuild |
| `--engine DIR --testapp APK` | bundle an unpacked apksim release of your own |
| `--version X.Y.Z` | the app's version |
| `--check` | verify the signatures and run the smoke test |
| `--smoke` | only the first half minute of `--check` (`scripts/smoke.sh`): the signatures, and the test app run through the app (what the release build runs, CI having run the rest) |
| `--variant debug` | build `build/Greenroom Debug.app` instead: a copy to keep beside the release, with its own name and bundle id, an orange icon and an orange line along the top of its window, its own state folder (`~/Library/Application Support/Greenroom Debug`, so both run at once without sharing simulators, data or the agent endpoint) and no in-app updates |

A release is cut by pushing a `v*` tag: [docs/RELEASING.md](docs/RELEASING.md) has the certificate and secrets it needs.

`swift build` alone gives the bare executable, which is for the checks ([AGENTS.md](AGENTS.md) says how one is run): it
needs `GREENROOM_ENGINE=/path/to/an/apksim/release`, and it does not open as the app on your own state folder unless
`GREENROOM_OWN_STATE=1` is set. To run the app from source, build the debug copy.

## How it is put together

- `Sources/Greenroom`: the app (Swift, AppKit). `Engine.swift` is the only place that starts the engine.
- `Contents/Resources/engine` in the built app: the apksim release, unchanged, with its own Java runtime.
- Signing: every binary has the hardened runtime. Only the engine's `java` has entitlements (JIT, executable
  memory for the Android libraries it loads, and dyld variables for apksim's `--no-network`); the app itself has none.
- State: `~/Library/Application Support/Greenroom`, readable by you alone.
- [docs/PLAN.md](docs/PLAN.md) is the plan: what is built, what is next, and what was measured on the way.
