# The agent interface

Greenroom serves the [Model Context Protocol](https://modelcontextprotocol.io), so a coding agent can launch, drive
and check Android apps in the same simulators the person at the Mac is looking at.

## Connecting

Claude Code, two ways. Use one: with both, Claude Code lists the same tools twice.

**The plugin** brings the server and a skill that teaches the loop under "Verifying a change" below, also run by
hand as `/greenroom:verify`. This repository is its own marketplace; inside Claude Code:

```
/plugin marketplace add aglose/greenroom
/plugin install greenroom@greenroom
```

(From a shell: `claude plugin marketplace add aglose/greenroom`, then `claude plugin install greenroom@greenroom`.)
The plugin's server is a script, `plugin/scripts/greenroom-mcp.sh`, that runs `Greenroom --mcp` from
`/Applications/Greenroom.app`, else `~/Applications`, else the copy Spotlight finds by bundle id, and says so on
standard error when there is none. `GREENROOM_APP` names another copy (a build of your own). The plugin's `bin/`
holds the `greenroom` command (below), which Claude Code puts on its Bash tool's PATH. Its tools are named
`mcp__plugin_greenroom_greenroom__launch` and so on. The plugin's `hooks/hooks.json` is the session status (below).
The Connect screen shows the two lines; Greenroom does not
run them, but it counts an enabled plugin as connected (`claude plugin list`) and does not offer to add the server
a second time. `scripts/plugin-check.py` checks the manifests and runs
the script against a built app; to try the plugin from a checkout without installing it,
`claude --plugin-dir plugin` (not with `--strict-mcp-config`, which leaves out a plugin's servers too).

**Connect**: the Connect screen (first run, File > Connect Agents…, and the same list in Settings > Agents) lists
the harnesses found on this Mac, shows what connecting each would run or write, and connects the ticked ones on
one button. It says when Greenroom is already connected, when a harness is not installed, and shows the harness's
own words when a command fails; each row's details have Disconnect.

| Harness | Connect runs or writes | Found by |
| --- | --- | --- |
| Claude Code | `claude mcp add --scope user greenroom -- "<Greenroom>" --mcp`; removed with `claude mcp remove --scope user greenroom` | `claude` on your login shell's PATH, else where its installers put it (`~/.local/bin`, `~/.claude/local`, Homebrew's and npm's folders, the Claude desktop app's own copy) |
| Codex | `codex mcp add greenroom -- "<Greenroom>" --mcp`; read with `codex mcp get greenroom --json`, removed with `codex mcp remove greenroom` | `codex` on the PATH, else inside Codex.app or ChatGPT.app |
| Cursor | the `greenroom` entry under `mcpServers` in `~/.cursor/mcp.json` (the other entries are kept; a file that is not plain JSON is left alone) | Cursor.app, or `cursor-agent` on the PATH |
| any other | nothing: "Another agent" shows the stdio command and the JSON to paste | |

`<Greenroom>` is this copy's program, `/Applications/Greenroom.app/Contents/MacOS/Greenroom` when installed there.
If a harness already has a `greenroom` entry that runs another copy of the app, the row says so and offers
Reconnect. A harness that was not found keeps its row, with "add it yourself": the command to run (for Claude
Code the plugin's two as well) or the entry to paste, for a copy Greenroom could not see. The `claude mcp` lines and the shape of their answers were read from a real Claude Code (2.1), and
Codex's and Cursor's were run against a real Codex (0.172) and a real Cursor (3.32), below; every check runs
stand-ins (`--connect-check`). The command lines are in `ClaudeConnect.swift` and `Harnesses.swift`. Each call is
stopped at a deadline, and none runs on the app's main thread.

Disconnecting removes what connecting added. Cursor's `~/.cursor/mcp.json` is removed when Greenroom's entry was
all it held. Codex writes `~/.codex/config.toml` itself, in its own layout: after `codex mcp add` and
`codex mcp remove` the file says the same as before, but Codex may have re-sorted its keys and rewritten numbers
(`120` as `120.0`).

**Session status** comes from each harness's own hooks, which connecting adds and disconnecting removes:

| Harness | Hooks are in | For |
| --- | --- | --- |
| Claude Code | the plugin's `hooks/hooks.json`; `~/.claude/settings.json` when connected with `claude mcp add`, or when the installed plugin is from before it had hooks (the row then offers "Add the Hooks") | `SessionStart`, `UserPromptSubmit`, `PostToolUse`, `Notification` (a permission or a question; idle), `Stop`, `SessionEnd` |
| Codex | `~/.codex/hooks.json` | `SessionStart`, `UserPromptSubmit`, `PermissionRequest`, `PostToolUse`, `Stop` |
| Cursor | `~/.cursor/hooks.json` | `sessionStart`, `beforeSubmitPrompt`, `postToolUse`, `afterFileEdit`, `stop`, `sessionEnd` |

Each hook runs `"<Greenroom>" --cli hook EVENT --harness NAME` (the plugin's run its own `bin/greenroom`). Only the
`hooks` value of the file is touched: the hooks you have there stay, in their order, and every other byte of the
file is kept. A file that is not laid out as the harness documents is left alone and the row shows what to paste.
Greenroom recognises its own lines by their shape, rewrites them when this copy moved, and removes the file when
nothing else is left in it. Codex runs a new hook only after you trust it (`/hooks` in Codex, or Settings > Hooks
in its app), so Codex's status starts once you have. The Debug copy writes no hooks.

From the hooks every harness's session has one status, shown on its row and in `session` (`agent session: Codex
(working)`): **working** from a prompt or a tool call, **waiting** from a permission request or a question,
**idle** when the turn ends. What no harness says: that you allowed a permission (the session shows as waiting
until the tool finishes), and, except Claude Code a minute later, that you interrupted it (it shows as working
until 15 minutes pass with no hook). A session is known from its first hook after Greenroom opened, and by the
harness's name, its session id and its folder only. Claude Code's transcripts and T3 Code's threads are still
read for titles and pull requests, and for sessions from before the harness was connected (Settings > Agents).

**A walk can wait for the turn's end.** A session row's menu has Walk New Builds Automatically > Wait for the Agent's Turn to End
(`workspace` setting `auto: on_turn_end`): a build that lands while an agent is mid-turn in that worktree is not
walked until its turn ends, so the builds it makes along the way are not walked one by one. It starts no build,
and with no agent heard in the worktree it is the same as walking every build.

**Seen on real harnesses** (November 2026, with `Greenroom --real-harness`, below):

- **Codex 0.172.** `codex mcp add`, `mcp get --json` (the command sits under `transport`; a missing server makes
  `get` exit 1) and `mcp remove` work as the connector expects. Codex names itself `codex-mcp-client`, lists the
  skill in `~/.agents/skills/greenroom`, and calls Greenroom's tools from `codex exec`. A hook it does not trust
  yet is skipped without a word; once trusted (or with `codex exec --dangerously-bypass-hook-trust`),
  `SessionStart`, `UserPromptSubmit`, `PostToolUse` (after a shell command and after an MCP tool) and `Stop`
  arrive, and the session shows as working, then idle. Codex has no hook for a session's end.
- **Cursor 3.32.** Opening a window starts the server in `~/.cursor/mcp.json` without asking; Cursor names itself
  `cursor-vscode`. It loads all six hooks from `~/.cursor/hooks.json` and takes `{"continue":true}` and `{}` as
  valid answers; `beforeSubmitPrompt`, `postToolUse` (after an MCP tool) and `stop` arrive from its agent. It did
  not run `sessionStart` for a new conversation in the editor, and when the app quits it asks for `sessionEnd`
  but fails to run it (its log: "MainThreadShellExec not initialized"), so a session whose window closed stays
  shown as idle until it ages out.
- **Cursor also reads Claude Code's files**: the hooks in `~/.claude/settings.json` (they run beside its own;
  Greenroom hears a turn's end once) and Claude Code's installed plugins. With Greenroom's plugin installed in
  Claude Code, Cursor starts that plugin's server too, so a Cursor connected here lists Greenroom twice: turn one
  of the two off under Cursor's Settings > MCP.

`Greenroom --real-harness claude|codex|cursor look|connect|disconnect` does from a terminal what the Connect
screen's buttons do for one harness, against the real program and the real files, and prints what the harness
then says. `look` changes nothing. It is not a check and no script runs it. In the Debug copy it connects the
Debug copy, which the screen never does: disconnect it again afterwards.

Any other MCP client: run that program with `--mcp` as a stdio server. The toolbar's Agent button (✦) has the
command for this copy of the app, a log of what agents did, and a switch that pauses them.

**The Debug copy** (`scripts/bundle.sh --variant debug`) is for developing Greenroom itself, and is never added to
every project: this repository's `.mcp.json` registers it as `greenroom-debug` (through
`scripts/greenroom-debug-mcp.sh`, which finds the installed Greenroom Debug.app, else this checkout's build), so
agents working in the repository or one of its worktrees have it and no others. Claude Code asks once per worktree
whether to use a project's servers. Its Connect screen connects nothing; it looks for a `greenroom-debug` entry
at user scope left by an earlier build and offers to remove it. Its server instructions open with "This is
Greenroom Debug, the development build of Greenroom itself. Use it only when asked to test the debug build; for
testing an Android app use the greenroom server."

`Greenroom --mcp` holds no simulators itself. It answers `initialize`, `server/discover`, `tools/list` and `ping`
itself when the app is not open (connecting an agent never starts Greenroom until a tool is called), and passes tool
calls to the running app, starting Greenroom in the background if it is not open, so what an agent launches appears in
the window and what the person opened is there for the agent.

**When Greenroom restarts or updates.** `Greenroom --mcp` outlives the app: it finds the next one by itself, so the
agent's connection stays. Meanwhile it answers `initialize`, `server/discover`, `tools/list` and `ping` itself (an
error there makes a harness give the server up for the session), and a tool call that finds no app waits up to 20 s
for one and then fails with "Greenroom is restarting, try again in 10 s". The app leaves a note when it quits
(`agent-quit.json` in its state folder, until the next one listens): for 10 s after that, 60 s when it quit to install
an update, nothing is started, and nothing is while the app's files are not all in place, so that an update is not met
by the old copy. A call the app quit under is made again only when its tool only reads; any other fails saying that it
may have been done. An agent that began with `initialize` is told (`notifications/tools/list_changed`) when another
copy than the one that listed its tools answers. Simulators end with the app that ran them: `launch` again.

What ends the process is its agent, or an install that writes over the app's files where they are (`cp -R` or
`rsync --inplace` onto the installed app): macOS kills a program whose signed pages change under it. Sparkle, Finder,
Homebrew and `ditto` put new files in place and do not. A harness that lost the connection can be told to connect
again (`/mcp` in Claude Code; a new session elsewhere), and the `greenroom` command works throughout.

### The `greenroom` command

The same tools from a shell: for a harness that has a shell and weak MCP, for scripts, and for a harness's hooks.
It is a script inside the app (`Greenroom.app/Contents/Resources/bin/greenroom`) that runs the app's own program;
the Connect screen's "The greenroom command" row links it into a folder on your PATH (`~/.local/bin`, `~/bin`,
`/usr/local/bin` or `/opt/homebrew/bin`, the first that is on your login shell's PATH and can be written), shows
the `ln -sf` line before it runs, and removes the link again. A file there that is not Greenroom's link is left
alone, and when no folder can be written the row shows the `sudo ln -sf` line to run yourself. An agent needs no link:
the server's instructions say where the running app's own command is.

```
greenroom session                      any tool, by its name
greenroom launch app.apk --fresh       the first arguments can go without their flag
greenroom tap --text Add --sim s2
greenroom check Saved --absent Error   exit 0 for PASS, 1 for FAIL
greenroom sequence '{"tool": "tap", "text": "Add"}' '{"tool": "check", "visible": ["Saved"]}'
greenroom screenshot --out shot.png    a picture is saved, at device size, and its path printed
greenroom screenshot --text Save --out save.png   only that control, and 16 px round it
greenroom tools                        the tools, one line each
greenroom help check                   one tool's arguments
greenroom -C ../other-worktree build   as if run from that folder
greenroom mcp                          the stdio MCP server (what a harness's config runs)
greenroom open [APK | DIR | LINK]      the window; an APK run in it; a worktree's session; a link
greenroom hook EVENT                   for a harness's hooks (below)
```

A flag is the tool's argument, with `-` for `_` (`--sim s2`, `--timeout-ms=3000`); one that takes a list is repeated; `--json '{…}'`
gives the arguments as the tool takes them over MCP. A call is tied to the worktree it is run from, as an MCP
call is tied to its agent's. The answer is printed as the tool gives it, a failure on standard error. The exit
status is 0, 1 when the tool failed or `check` (or `sequence`) answered `FAIL`, 2 for a wrong argument, and 3 when Greenroom could
not be reached. A tool call starts Greenroom in the background if it is not open, as `--mcp` does. The pause
switch holds for the command as for any agent.

**`greenroom hook EVENT`** is what a harness's hook runs (`--harness NAME`, and `--session ID` and `--cwd DIR`
where the harness does not write them as JSON to the hook's standard input). It tells the running app four
things: the harness's name, its session id, the working folder and the event's name. It reads nothing else from
what the harness hands it (no prompt, no tool input, no transcript, and not the account Cursor names there),
always exits 0, and when Greenroom is not open it tells nobody: a hook never starts the app and never holds up an
agent's turn. It prints nothing, except with `--harness cursor`, because Cursor reads a hook's answer:
`{"continue":true}` for `beforeSubmitPrompt` and `{}` for the rest, app open or not. The app keeps the newest 200
in memory, lists them in `agent_activity` (those of the caller's worktree; `all: true` for every one) and builds
each session's status from them (above).

**Links.** `greenroom://` opens a place in the window, from a terminal (`greenroom open LINK`, `open LINK`), a pull
request's description or a chat: `greenroom://open` (the window), `greenroom://connect` (the Connect screen),
`greenroom://apk` (the APK screen) and `greenroom://session?path=DIR` (the session of that worktree, when
Greenroom has it). A link only navigates: it adds no repository, runs no APK and changes no setting, because a
link can come from anywhere. `greenroom open DIR` and `greenroom open app.apk` do add and run, as a command you
typed. The Debug copy's links are `greenroom-debug://`, so a `greenroom://` link always opens the release.

**The skill.** The loop under "Verifying a change" is one text, `plugin/skills/verify/SKILL.md`. Claude Code gets
it from the plugin. For the rest the Connect screen writes it as a file, when a harness is connected and with
"Add the Skill":

| Harness | Where the skill is |
| --- | --- |
| Claude Code with the plugin | in the plugin (`/greenroom:verify`); Greenroom writes none |
| Claude Code connected with `claude mcp add` | `~/.claude/skills/greenroom/SKILL.md` |
| Codex, Cursor | `~/.agents/skills/greenroom/SKILL.md`, one file for both |
| any other that reads `~/.agents/skills` (Copilot CLI, opencode, Gemini CLI, Goose, Amp) | the same file, with "Add the Skill" under "Another agent" |

The file ends with a line saying Greenroom wrote it and for which harnesses. Greenroom rewrites and removes only
a file with that line: a `SKILL.md` of your own in the same place is never touched, and the row says it is there.
Disconnecting a harness takes its name off; the file goes when the last name does. Looking (opening the screen,
launching the app) creates no file; it brings one Greenroom wrote up to date after an update. The Debug copy
writes no skill and links no command.

## How it is meant to be used

The answers are built to be cheap to read:

- **The screen is text.** `launch` and `screen` answer with one line per node: `e7 "Sign in" click`,
  `e9 "Email" field`. A reference (`e7`) stays the same node for as long as it is on screen.
- **Every action answers with what changed**, after the app has gone quiet: `~ e3 "0" -> "1"` (changed),
  `+ e12 "Saved" click` (new), `- e5 "Loading"` (gone). There is seldom a reason to read the whole screen again. Only text is compared: when an action changes
  colours or pictures alone (dark mode), the answer says the text did not change, and `screenshot` shows the rest.
- **Another screen is answered as a screen.** When the app goes to another one (another activity, or most of the
  nodes), a long diff is replaced by `screen changed: Home -> Classes (152 nodes):`, then what can be tapped or typed
  in and the first texts, at most 20 lines (a screen of 20 nodes or fewer is listed whole). In one activity the line
  says `most of the screen changed`, and a swipe or a scrolling key keeps the diff.
- **`changes` on an action** sets how much is listed: `none` (only counts), `summary` (at most 10 lines of either
  form), `full` (every change, at most 300). Without it, a diff lists up to 30 changes.
- **`check` verifies in one call**: texts that must be visible and texts that must not, answered `PASS` or
  `FAIL | ... | not on screen: "Saved"`. It reads the screen as it begins and again once it has settled (up to 2.5 s).
  A visible text counts in either, so one that goes meanwhile (a snackbar) passes:
  `PASS | ... | gone when the screen settled: "Saved"`, ticked at the moment it was read. What must be absent is asked
  of the settled screen.
- **`check`'s `properties`** verify what a node is beyond its text, read by Greenroom. Each names a node (`ref`,
  `text`, or `id` from `tree` kind `compose`), one thing to read, and for a text reading `equals` (whole, case kept),
  `contains` or `excludes` (any case):
  - `param`: a composable's argument as `inspect` shows it (`ui node`'s parameters, which are those of a node's
    innermost composable that can recompose by itself), on the node or the eight nodes above it; `MyButton.style`
    asks that composable's alone. `{"ref": "e12", "param": "style", "equals": "SUBTLE"}`.
  - `modifier`: a modifier on the node, whole as `inspect` writes it, or one of its values (`background.color`).
    A modifier that does not describe itself to Compose's inspector has no values (`background` on apksim 0.77.0).
  - `semantics`: a semantics property of the node (`Role`, `TestTag`, `Selected`, `ContentDescription`).
  - `description: true`: the content description of the node or of a node inside it (the icon in a button):
    `{"text": "Due date", "description": true, "contains": "check"}`, or `"excludes": "calendar"`.
  - `resource: true`: the resource id of the node or of one inside it, and for views their XML attributes and
    drawables (`ic_check`).
  - `color`: `#RRGGBB`, the node's fill: the colour most of its pixels have, each channel within `tolerance`
    (default 16).
  - `differs_from_base`: a percent: more of the node's pixels than that differ from the same node (by its text, else
    its place) on the base build's simulator (`base`, or the only other one that runs).

  The answer says what was read either way: `PASS | Activity | read: e12 MyButton.style=SUBTLE; "Due date" fill
  #2E7D32 (61% of it)`, or `FAIL | ... | "Count" fill #2D7C31 (62% of it), should be #1E88E5`. A node that is not
  there, or a value that is not what was asked, fails the check; a property that names no node, reads two things or
  says nothing of what it should be is refused before anything is read, as is one an engine without `ui` cannot read.
  With `criterion`, a criterion they decide is ticked as verified via properties (via texts and properties when
  `visible` or `absent` were checked beside them), not as the agent's word. `excludes` holds too when the node has no
  such modifier, parameter or semantics property at all.
- **`wait_for`** waits for a text to appear or go, instead of sleeping. In a sequence it does not wait for the screen
  to settle when the next step is a `check` or another `wait_for`.
- **`exact`** on `check` and `wait_for`: a text is a node's whole text, case kept (`"exact": true, "absent": ["SAVE"]`
  for a button that is gone). Without it, it is any part of one, in any case.
- **`sequence`** runs up to 20 steps one right after the other and answers once, for a flow that cannot wait for the
  model between steps (a sign-in code that expires). Below.
- **`screenshot`** is for what nodes do not show (pictures, canvases, layout). `annotate` draws each tappable
  node's reference on the picture. It is downscaled to 1000 px by default. `ref` or `text` answers only that node,
  with `padding` device pixels round it (16 by default), and `x`, `y`, `w`, `h` only that area: a crop comes at
  device size unless `max_size` says otherwise, and costs far fewer tokens than the whole screen when the question is
  one control. `out` writes the picture to a `.png` file instead of answering it (inside and relative to
  `worktree`, or the folder the agent runs in), at device size unless `max_size` says otherwise, and the answer says `picture: PATH`: evidence
  for a pull request in one call.
- **`logs`** gives the app's log lines since the last call, the latest 60 (`lines`, up to 500), each cut at 300
  characters (`full` for whole lines; a line kept by `filter` or `match` is cut around what was found). `tag` keeps one
  android.util.Log tag, `level` that level and above (`V` `D` `I` `W` `E` `F` `A` or the word, `W` keeps warnings and
  errors; a stack trace's lines go with theirs), `filter` lines that contain a text in any case, `match` lines a
  regular expression finds in (stopped after 2 s, as it holds the simulator's other calls while it runs). With `group` it answers only what `match` found (0 the whole match, 1 and on a
  capture group, each match on a line of its own, like `grep -o`), and `last` only the last of it:
  `match: "remote_.*?/([0-9a-f]{32})", group: 1, last: true` answers the one id.

| Tool | |
| --- | --- |
| `launch` | start an APK: `apk` (a path, or `sample` for the sample app that comes with Greenroom; left out inside a worktree of a repository added to Greenroom: see below), and optionally `device`, `appearance`, `locale`, `font_scale`, `fresh`, `data` (start on a checkpoint's app data: see Checkpoints below), `skin` (a stored device skin), `profile` (a launch profile saved with `launch_settings`) and `options` (further apksim options as one line; Greenroom's own `--headless`, `--window`, `--control`, `--data-slots` are left out). In a worktree the repository's own skin and options come first, then its default launch profile's (`launch_settings`), then the profile's, then the call's own. The session's simulator that is already running is selected as it is: nothing is applied. `with` (a list of `.apk` paths, or `sample`) makes the launched app share its device with those apps: see "Several apps on one device" below |
| `simulators`, `close` | what is running; stop one |
| `apps` | the apps of a device several share: which is in front, which run and as which simulators; `action` `open` with `app` (its label, its APK's name, its package or its simulator's id) brings one to the front, starting it when it does not run, and answers with its screen (one with no launcher activity has none: it is started in the background); `home` shows the device's home screen |
| `label` | a name and a status for a simulator, shown under it to the person (below) |
| `checkpoint` | app data kept under a name, to start later launches from: `save` (`name`, `sim`, `overwrite`), `list`, `delete` (`name`, `package`); see Checkpoints below |
| `tap` | by `ref`, by `text`, or at `x`,`y`; `ms` (100 to 10,000) holds the touch down that long, still, before lifting it: a long press (`held e3 "Item" for 1500 ms`), in a `sequence` too |
| `type` | `text`, into the field named by `ref` or `tap_text`; `enter` |
| `key`, `back`, `swipe`, `open_url` | keys, Back, a swipe by `direction` or coordinates (`ms`, 50 to 5,000, how long it takes; it answers once the finger is up), a deep link |
| `broadcast` | a broadcast intent to the running app, without a restart (below) |
| `notifications` | the notifications the app posted, and the person's touches on them: `open`, `action` with `key`, `dismiss`, `clear` (below) |
| `set` | appearance, locale, font scale, rotation, network, device, time zone, animation scale, permissions, GPS location (`"LAT LON"` or a moving route `run`/`bike`/`drive`, `none` clears it), `skin NAME` or `off` (this simulator only); home, resume, lock, unlock, recreate, restart, process-death |
| `screen`, `check`, `wait_for`, `screenshot`, `logs` | reading and verifying. `check` with `timeout_ms` (100 to 120,000) first waits for its texts to be as asked, then checks: `wait_for` and `check` in one call |
| `qr` | the QR codes on the screen, decoded on the Mac (an app's "scan to sign in" or "scan to activate" code meant for a phone): each code's text and where it is, top to bottom, `(link)` after an http(s) one. `open: true` also opens the first http(s) link in the Mac's default browser, as the person's Device > Open QR Code Link does; any other kind of code is only answered. Without `open` it only reads |
| `sequence` | `steps`, run in order on one simulator (below) |
| `highlight` | points something out on the screen to the person, or lays out `steps` for them to repeat what the agent verified; nothing is sent to the app (below) |
| `session` | this worktree's session: branch and commit, clean, changed or unknown (and why, when `git status` did not answer), its build (age, source, current, stale or not known to be current), the default recipe, the base, the repository's skin and launch options, whether its simulator runs, the Claude session's title when known |
| `launch_settings` | the repository's device skin and custom apksim launch options, used by every simulator Greenroom starts for it and by its walks and comparisons (a walk with other options is another map history). Without arguments it answers them and the stored skins; `skin` (a name, or `""`/`off`) and `options` (the whole line) change them. A running simulator takes a new skin at once, new options at its next launch. Reusable device skins can also be created and saved on this Mac from any folder: `save_skin` (a name) with `frame` (a local PNG) and optional `screen` (`"X,Y,W,H"` or `"auto"`), `corner_radius`, `device`, `kind`, `title`, `cutout`, `mask`, and `frame_land`; `skin_from` imports a local folder (`skin.json` + images) or `.zip` (never a URL); `remove_skin` removes a stored skin. It also keeps the launch profiles, named options for launches of any APK (`launch`'s `profile`), kept on this Mac and the same from any folder: listed without arguments, `profile` with `options` saves or replaces one, with `remove` removes it, alone answers it. `--fresh` and Greenroom's own options are left out of a profile. A profile changes no repository's settings and no walk. `default_profile` names the profile that every simulator Greenroom starts for the repository has, after the repository's own skin and options: the sessions' own (the one that starts by itself when the build it was opened for lands included), main's, pull requests' and those `launch` starts for a session; `""` names none, as at first. Walks, and the comparisons `changes` makes, do not have it. When the named profile is removed, simulators start without it, and `launch`, `session` and the person are told |
| `build` | run a recipe for the session and wait (`recipe`, `timeout_s`: 10 to 200 s, default 200, up to 600 for a client shown progress): answers the build's key and age, or the log's last error lines. When its time runs out the build goes on, and the answer names its job (`as job 22a15c8d`): `jobs` with `action: wait` and that `job` waits for it. Calling `build` again joins a build that still runs, but starts a new one once it has ended. `launch: true` then launches what it built (or reloads the session's simulator on it) and answers its first screen, as `launch` does |
| `help` | a tool in full: its whole description, and each argument's, the fields of an argument's objects included. The tool list gives each in short (its first sentences) |
| `link_apk` | link a local `.apk` file on disk (`apk`, optional `pr_number`, `open`) to the current worktree session and/or pull request (also callable from any shell script via `Greenroom --link-apk PATH.apk [--pr N] [--worktree DIR] [--open]`) |
| `changes` | the session's newest build against a base (`base`, `timeout_s`: 10 to 200 s, default 200): `+ Settings > Privacy (new) [s4]`, `~ Trips: 4,812 px differ (0.35%), 1 route added, 2 texts changed [s3]` (the reasons follow the colon: pixels, structure, routes, texts), `> Trips: "Open Home" now leads to Inbox` for a control that was redirected, `- Legacy import (gone) [s9]`, then counts, crashes (new, fixed or still there, when answered from history) and what the walk did not finish. When both builds have a stored map the first line says `changes from history, no walk started:` and a `baseline:` line says where the base came from; `base: snapshot:COMMIT` compares with the stored map of that commit, no build needed. `screenshot` takes `screen` (an id in brackets) and `side` `head`, `base` or `diff` for the pictures, which a comparison from history reads from the store |
| `history` | the maps stored for the session's repository and profile, newest first: commit, date, screens, and what changed against the one before. With `screen` (a title or id): that screen's lineage, a line per commit that changed it (`visual`, `structure`, routes, texts). `screenshot` with `screen` and `commit` answers the stored picture. It only reads |
| `compare` | how two simulators' screens differ: `-` only on the base, `+` only on the other, `>` moved, and the share of pixels that differ; `map` adds a picture of where |

### A broadcast to the app

```json
{"action": "com.example.app.SET_FLAG", "extras": ["es:user=Ann Lee", "ez:debug=true"]}
```

- `broadcast` does what `adb shell am broadcast` does, with no adb on the device, so the app is not restarted for it. An
  extra is `TYPE:KEY=VALUE`, the type `es` (string), `ez` (`true` or `false`), `ei` (int), `el` (long) or `ef` (float);
  a value is taken as it is, whatever is in it. `component` (`PACKAGE/CLASS`) names one receiver. It goes to the app
  alone: the engine refuses another package's component.
- It answers when the receivers are done, with the result they set (`result=7, data="..."`) and what changed on screen.
  `result=0` is also what a broadcast nobody hears has, so it does not say whether one did: the screen or `logs` does. A
  receiver that is not done after 10 s is no longer waited for.
- At launch: `launch` with `options` `--broadcast 'ACTION;es:KEY=VALUE;ez:KEY=true'` (repeatable, also in a
  repository's options or a profile) sends one after the app's `Application.onCreate` and before its first screen. A value there has
  no `;` in it and the action only letters, digits, `.`, `_` and `$`; the engine's `broadcast ACTION: result=N` line in `logs` says the result.

### The app's notifications

```json
{"action": 1, "key": "2"}
```

- `notifications` with no arguments lists what the app has posted, newest first, a line each, as the notification shade
  has them (apksim 0.80.0 and later): `1 "Downloading maps" — "Lisbon, 40%" | progress 40% | actions 1 "Pause", 2
  "Cancel" | key "0|com.example|12|null|10123"`, with the expanded text and sub text when there are, `ongoing (cannot
  be dismissed)` and `heads-up` (one that pops up over the screen). The small icon is not answered.
- A notification is named by its key or by its number in the list as it is now (`"1"` is the newest). `open` taps it
  (`last`: the last one shown as a heads-up), `action` with `key` taps its action button of that number (from 1),
  `dismiss` swipes it away and `clear: true` removes them all. Each answers with what changed on screen, as the other
  actions do. An ongoing one cannot be dismissed, and the answer says so; `clear` removes it too, as the app's own
  `cancelAll` would. One the app made to cancel itself goes when it is opened.
- An app that targets Android 13 or later shows none without `POST_NOTIFICATIONS`, and the list is then empty: `set
  permission grant android.permission.POST_NOTIFICATIONS`, or `launch` with `options` `--permissions grant`. `set
  notification` still opens the last one shown, as the Device pane's button does.

### Several steps in one call

```json
{"steps": [{"tool": "tap", "text": "Send code"},
           {"tool": "run_script", "name": "type-code.sh"},
           {"tool": "wait_for", "text": "Welcome", "timeout_ms": 20000},
           {"tool": "check", "absent": ["Code expired"]}]}
```

- A step is a tool and its arguments beside it: `tap`, `type`, `key`, `swipe`, `back`, `open_url`, `broadcast`,
  `notifications` (to act on one, not to list them), `set`, `wait_for`, `check` or `run_script`, and nothing else. No step runs a command: `run_script` runs a script the owner allowed, as
  ever. The sequence takes `sim` and `changes`, its steps do not, and `check`'s own judgement (`passed`) is not a step.
- Every step is checked before the first one runs, so a wrong name or argument, or a script that is not allowed, is
  answered with `nothing was run`. A script is checked again when its turn comes.
- It stops at the first step that fails: a tool's failure, a `wait_for` that times out, a script's exit other than 0
  (the call fails), or a `check`'s `FAIL` (the answer begins `FAIL |`, as `check`'s does). It also ends when
  `timeout_s` (10 to 200, default 200) is over for all steps together.
- It answers a line per step (a script's last 10 output lines, masked), `not run: ...` for those it did not reach,
  and what changed on screen since the agent's last answer.
- A `ref` must be on screen when the sequence is called, and the step fails when it has passed to other text since
  (a field's own text aside): a step that acts on what appears later names it by its text.
- Pausing agents or taking the device over stops it before its next step, a `wait_for` at once, and it does not go on
  when the person resumes. While paused it is refused whatever its steps are. Each step is in the recording and in
  the list of calls as a call of its own, and its simulator's other calls wait until it is done.

### Pointing things out to the person

`highlight` draws over the simulator's picture in Greenroom's window: the rest of the screen dims, an outline with a
light running round it settles on the node, a note stands beside it, and a fingertip shows the gesture. Nothing is
sent to the app, and the picture an agent's `screenshot` answers does not have it.

```json
{"ref": "e12", "note": "The total now has two decimals"}
{"marks": [{"text": "Total", "note": "was 12.5"}, {"x": 40, "y": 300, "w": 400, "h": 160, "note": "new banner"}], "hold": true}
{"steps": [{"text": "Settings", "gesture": "tap", "note": "Open Settings"},
           {"gesture": "swipe_up", "note": "Scroll to the end"},
           {"text": "Version", "note": "Now says 2.4"}]}
{"steps": [{"text": "Total", "note": "The total now has two decimals", "button": "Next"},
           {"text": "Overview", "note": "The overview uses it too"}]}
{"title": "Walkthrough: two decimals in the total",
 "steps": [{"text": "Total", "note": "The total now has two decimals", "button": "Next",
            "body": "The old build rounded to **12.5**: `Money.format` dropped the last zero.\n\nThis one keeps it.",
            "before": "shots/total-before.png"},
           {"text": "Overview", "note": "The overview uses it too", "before_screen": "s3"}]}
{"wait": true}
```

- A mark is a node (`ref`, or `text` as `tap` finds it), an area (`x`, `y`, `w`, `h`; without `w` and `h` a point),
  a swipe with no place (shown in the middle of the screen) or a `note` alone. `gesture` is `tap`, `long_press`,
  `swipe_up`, `swipe_down`, `swipe_left` or `swipe_right`: the finger's way, as `swipe`'s direction is. A note is one
  line of at most 140 characters. `marks` takes up to 6 at once, all on the screen as it is now; a node that is not
  there is refused.
- **A mark follows its node.** While something is highlighted Greenroom reads the screen's nodes whenever the
  picture changed (at most 8 times a second, and once a second for a screen that keeps drawing with no mark
  moving), so the outline stays on its row while the person scrolls, goes when the node leaves the screen and comes
  back with it. A node is found again by its label, one without a label by its resource id, and one with neither
  only where it was.
- **`steps` is a path for the person**, up to 12 steps, one shown at a time with its number (`2/3`). A step is done
  when the person makes its gesture: a tap on its node, or a swipe its way that brings the next step's node into
  view. A tap counts where the app has the node as the finger comes down, not where the outline was drawn; a tap
  just beside it is no step done, and the note tells the person it missed. A step with no gesture ("look at
  this") has a Next button, the last one Done, and every other a Skip. `button` names a step's button itself (at most 24 characters): it goes on to the next step as Next does (on the
  last, it ends the path), and a step with a gesture keeps it beside the gesture instead of Skip. A step is also
  done when its own node is gone and the next step's is on screen: the person got there another way. Steps after
  the first name their node by `text`, since their screens are not there yet; a step whose node is not on screen
  shows its note alone.
- **A step can say more than its note** (#238). `body` is what the agent has to say at that stop, in Markdown (at
  most 2000 characters: headings, paragraphs, `-` and `1.` lists, `>` quotes, code fences, and inline bold, italics,
  code and web links; a link that is not `http` or `https` is shown as words). `before` is a PNG or JPEG of the
  screen before the change, a file in the agent's worktree (a path relative to it; one outside it, through `..` or a
  link, is refused), and `before_screen` instead a screen id from the agent's last `changes`, whose base capture is
  shown. `title` (with `steps`, at most 80 characters) names the path. While a step shows, the Session panel beside
  the simulator reads the path's title, `Step 2 of 3`, the step's note, its body and its before picture (a click opens
  that full size); the note on the screen stays the short label. A path with any of these opens the panel when the
  window's right side is free and the simulator is the one chosen. On a simulator with no session (an agent that
  launched an APK outside a worktree) the panel shows the walkthrough alone while it goes on, and `before` is refused,
  as there is no worktree to take it from. The answer says whether the panel is open beside the simulator. `body`,
  `before` and `before_screen` are for steps, not marks.
- It shows for `seconds` (1 to 600, default 8). With `hold`, and for `steps` unless `seconds` is given, it stays
  until `clear`, another `highlight`, the person's × on the note, or the simulator's end.
- Without arguments it answers what shows, and for a path how each step went on: by its gesture on its node (the
  app had it), by the note's button (nothing was sent to the app), or left behind as the screen moved on, with the
  taps beside the node: `s1 step 2 of 3 is showing ("Scroll to the end"); the person did 1: 1 tapped "Settings"
  (after 1 tap beside it)`, `s1 the person walked all 3 steps (1 tapped "Settings"; 2 swiped up; 3 seen, the note's
  button pressed): nothing is highlighted now`, `s1 nothing is highlighted`. The agent of a session is also told
  once, on its next answer, when the person walked its steps to the end or closed them (with how each step went
  on), and each time they go on from a step: `The person pressed "Next" on step 1 of 3 you highlighted on s1: step 2 shows
  now.` (or `did step 1`, by its gesture, or `The screen moved on past step 1`, when the step was left behind
  without either). Only the latest of these is kept until the agent's next answer, and a `highlight` call that
  reads how far the person is takes them back, as its answer says it.
- **The agent can drive the app between steps.** For a tour the person only watches, lay out the steps with
  `button`s and call `highlight` with `wait` (no marks or steps): the call answers when the person goes on from the
  step shown, asks something from it (below) or the path ends, at once if they did since the agent's last
  `highlight` call, or after `timeout_s` (1 to 1800, default 120, as `review` may wait) saying they did not, the
  steps staying. Then bring the app to the next step's screen (tap, `wait_for`) and wait again; the step's mark
  appears when its node does. A waiting call runs beside the simulator's other calls, so it holds up no other
  agent's taps, and the agent can cancel it as it can `review`. Running app actions for a step by itself (a `then`
  on a step) is not offered: the agent drives as it does anywhere else.
- **The agent's turn stays open while the person walks its steps** (#237). Once a turn had ended, a Next pressed in
  Greenroom reached nobody, and the person had to type "next" in the agent's chat. Now a turn's end, where the
  harness's hook can carry words back (below, "What the person writes"), is answered while a path the agent laid
  out shows and the person is not through it: `The person is walking the steps you highlighted on s1 and is not
  through them: step 2 of 4 is showing (...). Call highlight with sim s1, wait true and timeout_s up to 1800 ...`.
  So the agent waits, drives the app on, and ends its turn again. It is held once for each thing the person did
  since the last hold (a step on, a question): a path nobody touches lets the turn end after one wait, and so never
  keeps an agent going. Claude Code's `stop_hook_active` is not the guard, as it is true for every hold after the
  first and a tour holds once a step. A turn the person stopped is not held.
- **The person can ask from a step.** The step's note has an ask button beside Next: it opens a line to write in,
  and Return sends it to the agent that laid out the steps, as a comment of theirs is sent (the end of its next
  answer, its `highlight` wait, which it ends, or its turn's end): `On step 2 of 4 you highlighted on s1: why did
  this change?`. Escape closes the line.
- It is an action: refused while agents are paused or the session's device is taken over; asking what shows is not.
  The recording of the agent's session lists the call as `highlight`, without its notes.
- With reduced motion on (System Settings > Accessibility > Display) nothing turns or travels: the outline, the
  fingertip and the note stand still.

### Debugging: what the panes show

| Tool | |
| --- | --- |
| `network` | the app's HTTP traffic as the Network pane has it: `#12 GET 200 84 ms 3.1 KB https://...` (`mocked` when a rule answered; `(dropped)` when the engine no longer has its headers and bodies: it keeps the newest 300 exchanges at most, fewer when their bodies are large), `filter`, `failed`, `limit`. With `id`: that exchange's headers and bodies, JSON pretty-printed, cut at 8 KB (`headers: false` leaves the headers out; `path`, such as `data.items[0].name`, answers one value of the JSON; `[*]` or a slice, such as `items[*].name` or `items[10:20]` (20 not included; more than one may be in a path; in a shell, quoted), answers each element on a line of compact JSON after its index, `(not there)` for one without that field, and past 8 KB ends at a whole element and names the path that goes on; `[?status=='DONE']` keeps the elements that match instead (`==`, `!=`, `<`, `<=`, `>`, `>=` with a quoted string, a number, `true`, `false` or `null`, a key an element has not being null; `&&` joins; `[10:?n>3]` from the eleventh on), and the header says how many it kept; a path that ends in `.{id,status,start}` answers just those fields of each element, in that order, and names the ones an element has not; `first` answers only the first N lines and names the path to the next; `grep` only the lines containing a text, both looked for in the whole body the engine kept, and with them the headers come only with `headers: true`; `context` adds that many lines around each (fewer where they would leave no room for the line itself), `context_chars` sets how much of a line over 400 characters is kept on each side, 120 if not given). The engine keeps the first 256 KB of a body: JSON it cut is read as far as it goes, the answer says where the cut is, whether a value `path` found is whole, and that a value not found may be past it; a value the cut went through is a string that ends with `… (cut by the engine)`; `Authorization`, `Cookie`, `Set-Cookie` and any header named like a token, secret, password or API key are `••••`. A dropped exchange is answered from its row: address, status, time and sizes, and that the rest is gone (an error with `path` or `grep`, which have nothing to look in) |
| `network_rule` | the Network pane's rules: `list`, `add` (`method`, `pattern` with `*`, `status` or 0 to only delay, `body`, `patch` for a JSON merge patch over the server's answer, `content_type`, `latency_ms`), `remove` (`rule`), `clear`. The list ends with what the engine said about connections no rule reaches (one that is not HTTP, a socket made past the engine): `network` still lists their requests, and a rule on them stays at 0 hits |
| `perf` | frame rate, p50/p95 frame times and the share on pace since the last call, Java heap, footprint, CPU over `sample_ms`. It reads the same counter as the Diagnostics pane, so the pane's next sample starts from the agent's call |
| `accessibility` | the Diagnostics pane's audit: each finding with its bounds and the node it is on |
| `background` | scheduled jobs, services and alarms; `run_job` runs a job now |
| `clipboard` | the device's clipboard, or `text` to set it |
| `inspect` | one node (`ref` or `text`): kind, text (never a password field's), hint, content description, resource id, bounds, where a tap lands, the box that takes it, and accessibility problems (no label, under 48 dp). From the engine's trees it adds `class:`, `state:` (every flag, focusable and visibility too), `in:` (the classes above it, a window's root first), `children:` and, when a View has the node's bounds and its id or class, `view:` with the view's visibility, alpha, translate, scale, rotation and z. A Compose node has no view of its own and says it is drawn by its Compose host. With apksim 0.77.0 and later it also says what `ui node` has of it (below): `ui:` with its id, its composable and call site, `modifiers:` with their values, `parameters`, `semantics:` and `calls:` with their counts; for a view its layout XML, `layout params:`, `padding:`, `text:` attributes and drawables. `id` (`c220`, `v17` from `tree kind compose`) answers those lines alone |
| `tree` | the UI as a tree, two spaces a level, where `screen` is a flat list. `kind`: `accessibility` (default), `views`, `windows` or `compose` (below; `id` for one node's subtree there). `ref` or `text` answers one node's subtree and, on a line of its own, the path above it (`in: FrameLayout > ComposeView > View`); `up` starts that many levels higher (the row a text is in); `depth` shows that many levels below the start (`0`: the node alone) and counts what it cut on the line (`(+5 below)`). `all` adds the windows under the one on top; `bounds` adds each node's `[l,t,r,b]`. At most 200 lines: past them the answer says how many more nodes there are and how to narrow it. It asks the engine when called and keeps nothing |
| `recompositions` | where a Compose app recomposes (apksim 0.77.0 and later): `action` `counts` (default: the composables that ran most, with call sites and node ids), `on`, `off`, `reset`, `names_on`, `names_off`, `recreate`. Below, under Recompositions |
| `set` | also takes the Device pane's controls: `statusbar`, `navbar` (`gesture`, `buttons` for three-button navigation, or `off`), `keyboard`, `layoutbounds`, `clock` (ISO 8601 or `real`), `thermal`, `bluetooth`, `fold`, `tilt`, `shake`, `light`, `proximity`, `camera`, `biometrics`, `audio` (`mute` or `unmute`, at once; one started with `--audio off` refuses it), `lowmemory`, `push` (a notification's text), `notification` (opens the last) |
| `devtools` | the developer hooks: `status`, `adb_on` (answers `adb connect localhost:PORT`), `adb_off`, `debugger_on` (a JDWP port for Remote JVM Debug), `debugger_off`, `har_record`, `har_save`, `har_stop`, `har_list`, `har_replay` (`name` from `har_list`). Each but the reading ones restarts the app with the same options and data, and the answer starts with the restarted simulator's id. HARs are kept in the engine's `hars` folder; an agent replays only those, never a file it names |
| `recorder` | the flight recorder: `status`, `on`, `off`, `save` (answers the recording's name), `list` |
| `replay` | replays a saved recording headless on its own build or `apk`, and answers `same`, `diverged` (point, pixels), `crashed` or `cannot replay`. It waits up to `timeout_s` (200 s); calling again with the same recording joins it |
| `tests` | runs instrumentation tests headless: `test_apk`, `app_apk` (default: the worktree's build, else the only running simulator's APK), `filter`; answers passed, failed and ignored with each failure's first stack lines. Without `test_apk` it answers the last run; `stop` ends it |
| `snapshots` | the screenshot tests the owner set up in Snapshots: `status`, `run`, `record`, `accept` (`ids` as `screen/combo`). The spec is the owner's choice; `record` and `accept` write golden pictures in the repository |

### The UI as a tree

`screen` is a list of what can be read or tapped, `tree` is the structure behind it. Three kinds, each the engine's own
answer (`nodes tree`, `viewtree`, `windows`) in compact lines:

- **`accessibility`** (default): every node Views and Compose have (Compose through its semantics, as `View`), of the
  window on top, or of every window with `all`. A node's line is its class, `#id` (the resource's name), its text, its
  `desc=` and `hint=` when it has them, then what it can do: `click`, `longclick`, `field` (`pw-field`, `password`),
  `checkable` or `checked`, `scroll`, `disabled`, `hidden` (not visible to the user: scrolled away, covered), `cut`
  (its text is cut off). Focusable is left out of a line, as nearly every control is; `inspect` has it. A node that
  `screen` also lists starts with its ref, the same one (`e12 View desc="Save Item 1" click`), so what an agent reads it
  can tap or inspect. A box with no text that takes the taps of a row's or tab's text says `[tap box of e5]` (`screen`
  folds it into that text). `s1 accessibility tree | MainActivity | 137 nodes in 1 window`, then lines.
- **`views`**: the real View hierarchy of every window, one `window N` line each (class, size, place, `focused`, its
  activity and the activity's state), then its views in the engine's own form: `FrameLayout #content @0,0 822x1782`,
  followed only by what differs from a plain visible view (`invisible`, `gone`, `alpha=`, `translate=`, `scale=`,
  `rotation=`, `z=`, `click`, `longclick`, `focused`, `[compose]` for a Compose host, whose insides are in the
  accessibility tree, `[AndroidView]` for a view hosted inside Compose). Views have no text and no refs. With `ref` or
  `text` it answers the view that node is (a View-based screen: same bounds, and its id or class), or the smallest view
  that holds it (`has no view of its own: this view holds it`: a Compose node's host), with its subtree.
- **`windows`**: the windows alone: `window 1 PopupLayout 360x320 at 454,160 MainActivity{resumed}`. A menu or dialog is a
  window of its own, and the accessibility tree without `all` answers only the one on top.

- **`compose`** (apksim 0.77.0 and later, `ui tree`): windows, views and, inside each Compose host, its layout nodes
  as one tree, each with the engine's id, which stays with the node while it lives. A layout node's line:
  `c220 BasicText Home.kt:79 "Count 2" tag=count click {testTag clickable background padding} ×12/0`: the composable
  and its call site (with names on), its text, test tag and role, what it can do, `not-placed`/`detached`, the modifiers
  a person writes (Compose's own plumbing left out), and with counting on its compositions/skips. A view's:
  `v17 TextView #title "Hello" layout=header click`, `layout=` the XML it was inflated from, `[compose host]` and
  `[in compose]` (an `AndroidView`'s view). `id` answers one node's subtree with the path above it; `text` finds a
  node by its text, composable, call site, test tag, id or class. A minified app's hosts say `[compose host:
  accessibility]` (their nodes are what Compose publishes to accessibility) and the answer says what could not be had
  and why, in the engine's words. Names and counts are off until `recompositions` turns them on.

`tree` reads only: it is answered while agents are paused, and it makes no change on the device.

### Recompositions

`recompositions` (apksim 0.77.0 and later) is where a Compose app recomposes. `action`: `counts` (default) answers
the composables that ran since counting began or was reset, the most compositions first, each with its call site,
compositions, skips and the ids of its nodes (`tree kind compose` with that `id`, or `inspect` with it); `on` counts
from now and names every composable with its call site; `off`; `reset` zeroes the counts; `names_on` and `names_off`
the names alone; `recreate` composes the screen again (the activity is recreated, as on a rotation), so that what was
composed before names or counts were on has them. A minified app has neither, and the answer says why. Counting
costs the app one call through Compose's observer for each composable that runs (about 0.2 µs).

### Greenroom itself

| Tool | |
| --- | --- |
| `app` | the version, the engine's, the state folder, what the person sees on the stage (the devices, waiting for an agent, the Connect screen, the APK screen), and every app setting with its value. `setting` and `value` change `sessions_warm`, `complete_on_merge`, `jobs_at_once`, `evidence_cap_gb`, `build_timeout_minutes`, `reopen_last`, `start_muted` (simulators start muted, unless their launch options name `--audio`), `app_icon`, `update_checks`. `crash_reports`, `usage_reports`, `claude_sessions`, `t3_sessions`, `watch_ci`, `post_verdict` and `agents_paused` are answered and never set |
| `workspace` | a repository's settings (default: the connection's; `repo` names another by folder name or path, so an agent outside every worktree can use it). Settable: `base_ref`, `module`, `variant`, `default_recipe`, `auto`, `walk_with_data`, `quick_walk`, `keep_main`, `unsigned_baseline`, `skip_local_apk_scan`, `disable_local_builds`, `ci_workflow`, `ci_artifact`, `ci_apk`. `ci_url` and `ci_fetch` (where the `ci` recipe fetches the APK when CI leaves it in a store other than GitHub's artifacts) are answered and never set: they are the owner's, in Settings > Recipes. The skin, options and default launch profile are `launch_settings`. `base_ref` is followed by a note when there is no such branch here, or when the remote's default branch is another |
| `sessions` | every repository with its sessions (branch, title, build and whether it is stale, simulator, pull request, the walk of its newest build, and where the sidebar files it when that is not Quiet: `ready for review: 5 of 5 checks passed`, `needs you: Codex is waiting for you`, `working: …`), its main build and the pull requests Greenroom holds |
| `session_action` | by `session` (a branch, title or worktree path; default the connection's): `open`, `close`, `build` (queued, not waited for), `cancel_build`, `walk`, `stop_walk`, `show`, `hide`; and `add_repository` with `path` |
| `jobs` | the job queue, then the recent jobs; a running job says how far it is in what it works on ("23.1 of 48.0 MB · 3.2 MB/s", "214 of about 530 tasks", "9 of 23 screens") when it can; `wait` for one by its `job` id (`timeout_s` 1 to 200, default 200), starting nothing: a build answers as `build` does, from its stored verdict and log at once when it already ended, and an id Greenroom no longer holds (the queue keeps 25 finished jobs and a session its newest build, none from before Greenroom started) is said to be missing; `cancel`, `pause`, `resume`, `prioritize` one by its `job` id, `pause_all`, `resume_all` |
| `pull_requests` | `list`, `add` (a number or address, fetches its CI build), `fetch`, `open`, `close`, `remove` |
| `matrix` | one APK on every combination of `devices`, `appearances`, `locales` and `font_scales` (at most 16), side by side with input mirrored; answers each simulator's id. `close` ends it |
| `agent_activity` | the Agent popover's log: the newest calls, the client, whether agents are paused and which repositories record them |

Tools that both read and change (`app`, `workspace`, `launch_settings`, `jobs`, `pull_requests`, `network_rule`,
`checkpoint`, `recorder`, `devtools`, `snapshots`, `tests`, `clipboard`, `background`) answer while the agent is paused when the call
only reads (no `setting`, no `skin`, `options` or `remove`, a `list` or `status` action, `jobs` `wait`), and refuse otherwise.

With several simulators running, each tool takes `sim` (`s1`, `s2`...). A second `launch` puts its simulator
beside the first, so the same build can be driven on a phone and a tablet at once.

### Telling simulators apart

Under each simulator the person reads what it runs: the session's pull request and branch (`#366 Draft ·
feat-login`), or the APK's name, then the kind of device. The commit its build is of is not in that label: it is in
the caption's tooltip. `simulators` answers both for each one, with its session's worktree:

```
s2 /…/builds/9c1e/app.apk (session feat-login) running 1080x2400 | MainActivity [--data-slots …] | shown as "#366 Draft · feat-login" | commit 753faed | name "Checkout flow" | status "ready for review on the Pages screen" | worktree /…/wt/feat-login
```

`label` adds two things to that, for the person:

- **`name`**, a short name of the agent's own (at most 60 characters), shown first, before what the simulator runs.
  It stays when the app restarts on a new build. The person can give one too (the device's menu, Rename…).
- **`status`**, one line (at most 120 characters) on where the agent left the simulator: `ready for review on the
  Pages screen`. It is shown under the caption, and in the sidebar's row of a simulator that has one. Asked to walk
  to a screen and stop there, an agent sets it when it has arrived, and the person sees which of several simulators
  waits for them. A status goes by itself when an agent next acts on the simulator (`tap`, `type`, `set`…; reading
  leaves it) and when the app restarts (by itself too), so it never describes a screen the agent has since left. The person can
  clear it (the device's menu).

`""` clears either, and `label` with neither answers both. It is refused while the person has paused agents or
taken the device over, as every tool that changes something is.

### An app that restarts its own process

An app that restarts itself (a developer screen that switches a feature flag or the backend, ProcessPhoenix) comes
back in the same simulator, as on a device: the same name (`s1`), data slot, launch options, given name, log and
timeline, with a new process. It takes a second or so, and up to a minute is allowed. Meanwhile `simulators` says
`restarting`, the window shows it over the last picture, and calls on it wait. What looks at the app (`screen`,
`check`, `wait_for`, the answer of an action) is asked of the app that came back; an action that was under way is not
repeated, and fails with `the app restarted its own process`. The next answer says once that it happened, after a
line that begins `--- the app restarted its own process`.

What was the old process's is gone, for an agent to set again if it needs it: references, network rules and
conditions, device settings changed since the launch, the clock, the flight recorder, the status, a highlight. `adb`
has another port (`devtools` answers it). Sound that was muted or unmuted stays so once Greenroom is connected to
the new process. The exchanges `network` lists from before are `(dropped)`, and the new
ones are numbered on. A recording of the screen goes on.

### Several apps on one device

`launch` with `with` starts an app on a device it shares with other apps, as apps installed together are on a tablet
or a phone: a launcher and the app it starts, an app and the one it hands a screen to, the parts of one product that
ship as separate APKs. Each app runs in a simulator of its own (`s1`, `s2`), as an Android app has a process of its
own, so every tool works on each of them by its id: its screen, its log, its network traffic. The device has one
screen. The window shows one tile for it: the app in front, or the device's home screen, with each app's icon to open
it by.

- **The launched app is in front. The others start when they are first opened**: by an intent, by `apps` with
  `open`, or by the person from the home screen. An app that leaves the front goes to the background as on a device
  (onPause, onStop) and draws nothing; coming back is a resume, not a launch, and its state is kept.
- **An intent for another app's exported activity opens that app**, explicit or implicit (`startActivity`,
  `startActivityForResult`, the Activity Result APIs): it comes to the front as a simulator of its own, and when it
  finishes with a result, the result reaches the app that asked and that app comes back. An activity that is not
  exported is refused: the asker gets `RESULT_CANCELED`. Each app's PackageManager shows the others as its manifest's
  `<queries>` allow (all of them below target 30, or with `QUERY_ALL_PACKAGES`).
- **A service, a content provider or a broadcast of another app reaches it in the background** (apksim 0.79.0 and
  later): `bindService` for another app's exported service and AIDL calls on it, binders and
  ParcelFileDescriptors passed either way; a ContentResolver's query, insert, update, delete, `call` and file opens
  on another app's provider, with URI grants and the caller's identity; explicit broadcasts, and implicit ones for
  the apps that run. Nothing comes to the front for these. An app that does not run is started for a bind, a
  provider or an explicit broadcast, in the background, as a simulator of its own; an implicit broadcast starts
  nothing, as on a device. What is not exported is refused as a device refuses it.
- **The answer of an action says when the front changed, or an app was started**, after a line that begins `---`:
  `--- Peer (s2) is in front on this device now: ComposeApp (s1) started one of its activities and waits in the
  background`, later `--- ComposeApp (s1) is in front again: Peer (s2) answered and went to the background`, and
  `--- Peer (s2) was started in the background on this device: ComposeApp (s1) bound its service`.
  Read the other app's screen with its id (`screen` with `sim: s2`).
- **A call that names no simulator is the app in front's**, when the device is all that runs. On the home screen
  there is none, and such a call says so: `apps` with `open` brings one to the front. A call that names a simulator
  in the background is answered by it as it is: an app there has stopped drawing.
- **Back on an app's last screen leaves it**: the app that opened it comes back, or the home screen. `set` with
  `home` shows the home screen, `set` with `resume` on an app brings it to the front (one with no screen stays in the
  background), and `close` stops one app; the person's close button on the tile stops all of them.
- **`apps` with `open` takes an app by its label, its APK's file name, its package or its simulator's id**, whether
  it has run yet or not.
- **Each app knows the others from its first line** (apksim 0.81.0 and later): they are named at its launch, so an
  app that looks for a companion app or binds its service as it starts (`getPackageInfo`, `bindService` in
  `onCreate`) finds it, as on a device where both are installed. An app that was running before it shared a device
  is told of the others only then; `launch` says so, and `launch` with `apk`, its build, starts it again in its place
  knowing them, its data kept. Every new start of an app of the device (a new build, a reload, adb or the debugger
  turned on) names the device's apps as they are then.
- **An app with no launcher activity** (services, content providers and receivers alone, or a launcher alias the
  manifest disables) **has no screen**: it is not on the home screen, it starts with no activity when another app
  binds its service, uses its provider or sends it an explicit broadcast, and `apps` with `open` starts it in the
  background and says so. `apps` lists it as `not started (no launcher activity: another app's bind, or apps open,
  starts it in the background)` until then, and as `in the background (no launcher activity: no screen of its own)`
  once it runs. It comes to the front only with an activity another app's intent opens in it, and Back there brings
  that app back. Its log, its network traffic and every other tool work on it by its simulator's id. `launch` of
  such an app with `with` starts it with no activity under the device's home screen, where `apps` with `open` brings
  up the others; alone, the engine refuses it unless `options` has `--no-activity`, and then it shows nothing.
- **A new build of the session's app takes the old one's place** on the device when it is launched again; the other
  apps run on. A device keeps the apps it was started with.
- **A simulator alone has the home screen too, when the person presses Home**: its app goes to the background and the
  tile shows the home screen with its one icon. `simulators` says so (`under its device's home screen`), an action's
  answer on it ends with `--- the device shows its home screen: App (s1) is in the background (set with resume
  brings it to the front)`, and the person's click on the icon or `set` with `resume` brings it back. It is no shared
  device: `apps` does not list it, and a call still reaches the app, which draws nothing while it is there.

```
launch apk=app-debug.apk with=["companion-debug.apk"]
  s1 launched app-debug.apk 1600x2560 | MainActivity | shares its device with Companion: an intent for one of
  their exported activities opens it in front, as a simulator of its own, ...
tap text="Pair a sensor"
  ...
  --- Companion (s2) is in front on this device now: App (s1) started one of its activities and waits in the background
screen sim=s2
```

This is apksim's (its `system` commands, docs/multi-app.md there: activities from 0.78.0, services, providers and
broadcasts from 0.79.0); what it does not do yet, Greenroom does not either: two apps on screen at once (split
screen, picture-in-picture, overlays, the notification shade, a system bar drawn by an app), `getCallingPackage()`
in an activity that was asked, task flags (`NEW_TASK`, `CLEAR_TOP`) across apps, ContentObservers across apps,
sticky broadcasts, and an ordered broadcast's result from another app's receivers. An app the engine starts is on
its launcher activity before it is handed another's intent, so Back on the activity it was handed can show that one
first, where a device would be back in the app that asked. The home screen is Greenroom's own, not an app: a
launcher APK is one of the apps, opened as the others are. It shows each app's own icon and label once the app has
run (its initial until then; with apksim 0.78.0, which drew one stand-in for every app, the initial always).

The engine takes more than three restarts within a minute for a loop: the fourth ends the simulator, and `simulators`
and the next call on it say so. While `har_record` records the traffic the first one does. A walk, Changes'
comparison of two builds and a sign-in do not follow an app into its next process: there it ends its simulator.

### Checkpoints: sign in once

`checkpoint` with `action: save` keeps a simulator's app data (its files and databases, the keystore the engine keeps
there, /sdcard and the settings values) under a name, and `launch` with `data: NAME` starts on it, as often as you
like and with any build of the same package: sign in once, save, then launch the base and the change both signed in.

- **Saving stops the app.** A copy made while the app writes can be half of something, so Greenroom quits the
  simulator, copies the data and starts it again on the same data (never emptied, also when it was launched fresh).
  The answer says so and starts with the simulator's new id; the app is on its first screen again. What an app keeps
  only in memory is not in a checkpoint, as it is not after a restart.
- **A launch runs on a throwaway copy** of the checkpoint, dropped when its simulator is closed; `devtools` restarts
  keep it. The checkpoint, the session's data and the device's are never written. In a worktree it runs beside the
  session's simulator. `data` with `fresh` is an error. If the saved simulator had `--biometrics`, so has the launch.
- **The app finds its settings and its device again.** A launch has the `Settings.Global`, `Secure` and `System`
  values that differ from the engine's defaults, as the app left them, the `ANDROID_ID` among them, and reports the
  serial number (`Build.getSerial()`) the saved simulator did: an app, or its server, that knows its device by either
  finds it again. `save` answers the keys of the settings it keeps, never their values. Not kept, as they are the
  simulator's own controls: `global/animator_duration_scale`, `system/font_scale` and `global/bluetooth_on`. Nor are
  other launch options (`device`, `--build`, `--feature`...): give the launch the same ones where they matter. Launch
  options win, as at any launch: a `--serial` or `--setting` of the call, its profile or the repository is applied
  over the checkpoint's, and the answer names each setting that replaces one. A checkpoint saved before Greenroom kept
  the serial has none: its launches report one of their own, until it is saved again.
- **One app's.** A checkpoint belongs to a package. A name that package does not have is an error that lists those it
  has. An APK file that changed since the simulator started from it is not saved (launch it again first), nor is a
  simulator that records its traffic (`devtools` `har_stop` first). An APK with another signature than the one it was saved from is refused, as a device refuses to install it
  over the app. Greenroom compares the certificates of the v2 or v3 signature, and does not verify the signature
  itself; for an APK signed only the old way (v1), or not at all, it cannot tell who signed it: such an APK gets the
  data of a checkpoint saved from another such one, and of no other.
- A name is lower-case letters, digits, `-` and `_`. One that is taken is replaced only with `overwrite`. An app has at
  most 10 checkpoints and Greenroom at most 40; nothing but `delete` removes one.
- The owner's kept sign-in ("Sign In Once") is never saved from or written to. A session whose data was started from
  one is signed in, and a checkpoint of that session is too.

To check a change against the build before it: `launch` both APKs, do the same steps on each, and `compare`.
`s1 vs s2: SAME | same content, identical pixels` means the change did nothing visible on that screen; otherwise
the lines say exactly what moved, appeared or went.

## Worktrees and sessions

Each worktree of a git repository in Greenroom's Sessions is a session, with its own simulator and its own app
data. A repository gets there by itself: the first tool call from a worktree with an Android app in it (a Gradle
application module, or a built APK in its outputs) adds its repository, and the window says so, with Undo. Three
things are not added: a repository with no Android app (an agent that launches an APK by its path from some other
repository adds nothing), one the person removed from Sessions (only they can add it back, with File > Add
Repository…), and any repository while agents are paused. A repository an agent added does not fetch or build its
base branch by itself (`keep_main` starts off; `workspace` shows it), and the person is not asked for a skin or
launch options. The person can also add one by hand. The shim (`Greenroom --mcp`) tells the app where it was started, with every
request it forwards:

| Header | Value |
| --- | --- |
| `X-Greenroom-Cwd` | the shim's working folder, percent-encoded |
| `X-Greenroom-Parent` | the process id of the program that started the shim (the agent) |
| `X-Greenroom-Project` | `CLAUDE_PROJECT_DIR`, when Claude Code set it, percent-encoded |

The app ties the connection to the session whose worktree contains that folder (`git rev-parse --show-toplevel`,
symlinks resolved; a subfolder counts, and a folder in no added worktree ties to none). When that folder gives no
session, the project folder is tried next: Claude Code starts a server it restarts in the folder its own process is
in by then. A shim that can no longer read its folder (one removed and made again at the same path) sends the one
it was started in, and when that is not there either the answer says so, and that the server is to be reconnected from
the worktree (`/mcp` in Claude Code) or the `greenroom` command run from there. It keeps the folder and the
parent process id per connection, so several agents in different worktrees stay apart, and the Agent popover shows
one activity feed per session (and one for calls tied to none), each entry saying which session it came from.
Older shims send none of these headers and everything works as before.

**Working in another worktree than the one the agent was started in** (one it made itself, such as
`.claude/worktrees/x`): the shim's folder never changes, so the tools that act for a session take `worktree`, the
other worktree's path (a relative one is from the agent's own folder): `session`, `build`, `changes`, `history`,
`launch`, `launch_settings`, `link_apk`, `screenshot`, `check`, `sequence`, `spec`, `review`, `feedback`, `evidence`,
`tests`, `matrix` and `agent_activity`. It counts for that call alone, because subagents share one shim and a switch by one would move the
others: what the person said, the notices, the activity feed and a device taken over are then that session's. After
that, a call that drives the named worktree's simulator (`tap`, `check`, `screenshot`...) is that session's too,
without naming it again. Only the root of a worktree of the repository the agent was started in is accepted; anything
else is refused, saying so. A worktree Greenroom does not list yet is brought as a call made from inside it would be, under the same
rules. `check`, `sequence` and `screenshot` look at the named worktree's own simulator (`sim` names another): texts seen on another
session's tick nothing. The person's answer to its `review` comes with any later call that names it; a turn's end is
heard for the folder the agent was started in.

- `launch` **without `apk`** starts the connection's session's simulator from its newest build, with the session's
  data and as a click on its row does; if that simulator is already running it is selected (device and other
  options are not applied to a running one). Without a session it answers `this folder is not a worktree of a
  repository added to Greenroom: pass apk`, with the reason the folder's repository was not added in brackets when
  there is one (`(no Android app was found in tools, so it was not added)`); with a session that has no build, `no build yet for <branch>`.
- `launch` **with `apk`** that is the session's own build (its newest output or stored build) runs on the session's
  data and replaces the session's running simulator, if any: one simulator per data slot, and the old one exits
  first so its data is kept. Any other APK starts a simulator of its own, on its device's data (as a person's plain
  launch: see the README's "App data per device"), beside the session's.
- `launch` with **`fresh: true`** inside a session never touches the session's data: the build starts beside the
  session's simulator on a separate, empty data slot, and the answer says so.
- `launch` with **`data: NAME`** does not touch the session's data either: it starts beside the session's simulator, on
  a copy of that checkpoint.
- `simulators` lists each simulator with its session's branch, `(session feat-login)`, and at the end of its
  line what the person sees it as and the session's worktree (Telling simulators apart, above).

The headers are hints from a local program that already holds the token. They select a row and grant nothing: no
tool can reach a file or an app it could not before, and the folder is never read, only compared with the added
worktrees.

**Where the person sees a session.** The sidebar groups Ready for review and Needs you under **Your turn**.
Working sessions appear under **In progress**, followed by Quiet and Completed. The `sessions` tool still
distinguishes the five states.

- A turn that runs (its harness's hook), a build, or a call in the last minute: Working.
- A session whose agent called `review` is **Ready for review** from that call until the person answers.
- A `check` counts for the session whose simulator it looked at (else the caller's), on the build that session
  then had. When the turn ends with the build still current and at least one check on it, the session is **Ready
  for review**: the person is told (the top bar's count, the Dock badge, a notification if they turned those on)
  and its card says "5 of 5 checks passed" or "3 of 4 passed · 1 failed". A turn that ends with no check goes
  Quiet, so an agent that wants its work looked at checks what it changed before it stops.
- A session whose pull request merged is **Completed**, unless it is ready, needs the person or is working: those
  come first. A turn that ended before the merge no longer asks for a review. The person's Reopen, or a new pull
  request of the session, takes it back out. `complete_on_merge` (the `app` tool) turns this off.
- A harness waiting on a permission, a script its agent proposed (`propose_script`), the app on a sign-in screen the
  person has a script for, and `build` with the
  remote recipe refused for want of the person's yes: Needs you.

`sessions` says where each is filed. Hooks are what make this work for a harness (see "Session status"): without
them a session is Working while calls arrive and Quiet after.

## Spec, review, and what the person says

The loop has two ends an agent declares. Both need a session (a worktree of an added repository).

- **`spec`** (`title`, `text`, `criteria`, `link`) says what the session is for, before the work. The person sees
  it in the session panel, beside the simulator. Calling it again replaces it: a criterion whose words did not
  change keeps its tick, so a spec can be refined mid-task. With no arguments it answers the spec as it stands,
  each criterion `[ ]`, `[passed]` or `[FAILED]` (and "on an older build" when the build has changed
  since, or "on ci.apk, beside the session").
  A criterion that was checked and is then left out is not gone unseen: the person is shown it as taken out, with
  how it stood, and if its words come back it stands as it stood.
- **`spec` with `file`** reads the spec from a Markdown file of the worktree (`specs/HS-12.md`) in place of
  `title`, `text` and `criteria`: the spec the people who own the task wrote or accepted, in the repository
  beside the code. The first heading is the title, what stands before the first section the text, a line such as
  `Ticket: https://...` (or `Link:`, `Issue:`, `Jira:`, also in front matter) the link, and the criteria are the
  list under a heading that says "criteria" (or "acceptance", "done when", "definition of done"; a line that is
  only bold counts as a heading, as tickets pasted from a tracker have them). With no such heading, a list of
  boxes to tick (`- [ ]`) is the criteria. A file outside the worktree is refused. The answer and the panel say
  the file and whether it is `committed`, `with uncommitted changes` or `not committed yet`. The file is read
  again when it has changed: before `check` ticks a criterion, before `review` asks, and when `spec` is asked
  about. While the file is there, `title`, `text` and `criteria` are refused for that session (`link` is not):
  the criteria are changed in the file, where the person sees the diff. A spec holds 40 criteria; a file that
  names more gives the first 40 and says so.
- **`check`** takes `criterion`: the criterion's number (1 is the first; `"2,3"` for several) or its words. A
  `PASS` ticks it and a `FAIL` marks it failed with what was wrong, at that second of the session's recording, so
  the person can play the moment. A criterion the spec does not have adds a line to the answer and fails nothing.
  The answer's last line names the criteria left: `not checked yet: 1, 4; failed: 2`.
  On a simulator of no session (`launch` with an `apk` that is not the session's build, say one that CI made) `check`
  ticks the named `worktree`'s criteria, or with none named the calling session's, and the person, and the comment on
  the pull request, are told the APK's file name and that it ran beside the session: Greenroom does not take it for
  the session's build (unless it is the stored file of that build). Such a check does not count among the checks of
  that build, and has no moment in a recording.
  `link_apk`, then `launch` with no `apk`, makes an APK the session's build instead. With `worktree` named, texts seen
  on another session's simulator tick nothing; the agent's word given there is kept with what that simulator runs.
  What a node is beyond its text (a style, an icon, a colour) is checked with `properties` (above), which tick the
  criterion as verified via properties. For what neither can show, `check` with `criterion`, `passed` and `note`
  (and no `visible`, `absent` or `properties`; with them, `passed` is not taken) records
  the agent's own judgement: its answer reads `PASS | Activity | the agent's word: ...`, and the person is shown
  it as the agent's word. It needs no simulator: with no `sim` it ticks the named `worktree`'s criteria, else the
  calling session's, with the session's own simulator when that runs (or, with no worktree named, the only one that
  runs when it is no session's), and otherwise reads `PASS | no simulator | ...` and has no moment in a recording.
  Another session's simulator is never taken for it, except the only one that runs when that is of a worktree the
  agent named before: the call is then that session's. A caller in no session is told to name `worktree` or `sim`.
  Who ticked is kept too. An agent is told from another by its process (its id and when it started), which is what Greenroom can see: a
  second session or another harness is another agent, subagents of one harness are one. A criterion ticked by an
  agent that neither built the session's app (`build`) nor declared its spec, while one that did still runs, is
  shown as checked "by a second agent". So a verifier that is to count as one runs as a session of its own and
  only launches, drives and checks.
- **Tools that prove a criterion themselves.** `network` (with `expect_status`: a status a matching request must
  have had, or `0` for none to have failed; without it, a 2xx and no failure), `accessibility` (`max_issues`,
  default 0), `tests`, `snapshots`, `replay` and `changes` (`expect_unchanged`: no screen new, changed or gone) take
  `criterion`, and `phase: "repro"`, too. They tick it from what they found, never from the words of their answer:
  the requests the list matched, the run's results, the replay's outcome, the comparison's crashes and differences.
  One still running, or a comparison that offered a base instead, ticks nothing and says so. `tests`, `snapshots`,
  `replay` and `changes`, which name no simulator, tick only the calling session's criteria.
- **`review`** (`summary`, `timeout_s` 10 to 1800, default 200) says the agent is done. The session is filed as
  Ready for review at once, whatever else is true of it, and the call waits. It answers `approved`, or
  `changes requested:` followed by the person's comments, one a line; a pinned comment adds
  `pinned to "Total" [left,top,right,bottom] on CartActivity (picture 1)` and the picture is an image block of the
  same answer. When the wait ends first it answers `still waiting: ...`; calling it again joins the same request.
  A comment the person writes while the call waits, without answering, ends the wait with
  `the person has not answered yet, but wrote: ...`: the request stays open, and the agent calls `review` again
  when it has dealt with it.
  An approval is for the commit the session was at: an agent that commits more and asks again is asked about
  anew. If the person marks the session reviewed without answering, the call says the request was dismissed.
- **`feedback`** answers what the person said that the agent has not been given (`nothing new from the person`
  when there is nothing), and with `all` the review's answer and every comment again.
- **`evidence`** (`folder`, `crop`, `criterion`) writes the before and after of each criterion for the pull
  request's description: the still frame its `check` with `phase: "repro"` kept of the bug as
  `criterion-N-before.png`, the one its last `check` kept as `criterion-N-after.png`, PNG whatever they were stored
  as, and `before-after.md`, a table that shows them by names relative to the folder; the folder then holds no
  other `criterion-N-*.png`. `folder` is a path in the worktree (default `greenroom-evidence`, which gets a
  `.gitignore` of `*`, so the worktree stays clean and its build current), absolute or relative, and a folder outside
  the worktree is refused (copy the files there yourself); `criterion` picks
  some (`"1,3"`). The answer is the table, then a line for each criterion with no before (never
  reproduced, or its repro ran beside the session), no after (not checked, or last checked by the agent's word or a
  tool's proof, which keep no picture), a picture pruned with its build, a last check that failed, or one on an older
  build or beside the session. `crop` cuts both pictures to the same part of the screen, round the nodes the two
  checks matched (each `check` keeps where its texts were, as fractions of the screen), and outlines them; a picture
  with no such place stays whole. Nothing is uploaded: the agent uploads the pictures and pastes the table.

What the person writes reaches the agent by the first of these, once:

1. the answer of a `review` call that is waiting;
2. the turn's end, where the harness's hook can carry words back: `greenroom hook Stop` then prints
   `{"decision":"block","reason":"..."}` for Claude Code and Codex, and `{"followup_message":"..."}` for Cursor's
   own `stop` hook, which each harness documents as "carry on, with this as the next instruction". A pinned
   comment's picture is named by its path. A path of `highlight` steps the person is still walking is said there
   too, for the agent to wait for them (above, `highlight`). A turn the person stopped (Cursor's `status` not `completed`) is not
   continued, and Cursor running Claude Code's hooks is not answered through those (its own hook takes it);
3. the end of the next tool call's answer, as a block that begins `--- from the person at the Mac, in Greenroom`
   (pictures follow as image blocks).

An agent with no hooks and no `review` call still hears, by 3. Approve given while nobody waits is kept and
delivered the same way. `spec`, `review`, `feedback` and `evidence` work while agents are paused: they act on no simulator.

**On the pull request.** What was checked can be said where the rest of the team reads it: the session panel's
**Post What Was Checked** adds a comment to the session's pull request, as the person's GitHub account (`gh pr
comment`), for the commit the session is at. It holds the spec's title and text, its file linked at that commit
when it is committed, each criterion with how it stands (seen on screen, the agent's word, on an older build, on
an APK that ran beside the session), which were checked by a second agent, what was taken out of the spec after it was checked, and whether the
person approved that commit. It never holds what the person told the agent, a recording, a picture or a path of
the Mac. With Settings > Agents > "Post what was checked to the pull request" on (off unless turned on), Approve
posts it and Merge posts it first when what stands is more than was posted. The same is never posted twice. No
tool posts it: an agent cannot write its own verdict on the pull request through Greenroom.

Nothing here approves or merges. Approve, Request Changes and Merge are buttons in the session panel; Merge runs
`gh pr merge NUMBER --squash|--merge|--rebase --match-head-commit SHA` as the person's own GitHub account, for the
commit the session is at, after asking them (and saying so first when checks failed, when a criterion failed or
was not checked, or when they have not approved that commit).

## Verifying a change

From a worktree of a repository added to Greenroom, with the agent started in that folder (or naming it with `worktree`):

1. `session`: the branch, whether the build is `current` or `stale`, and the base. `spec` says what you are about
   to verify, so the person can follow it.
2. `build`: runs the workspace's recipe and waits. It answers `built <key> ...`, or the last error lines of the log
   to fix. The session's simulator reloads on the new build with its data kept.
3. `changes`: what differs from the base, screen by screen. A `~` line says why: a pixel count is a screen that looks
   different, and routes and texts say what a control or a string did (`> Screen: "Open Home" now leads to Inbox` is a
   redirected control). `history` lists the maps stored for earlier commits and one screen's lineage over time; `screenshot` with its `screen` id and `side: diff` shows where. `+` and `-` are screens the change
   added or removed.
4. `launch` (with no `apk`), then `tap`, `type`, `check` and `screenshot` on the screens the change touched.
   `check` answers `PASS` or says what is missing; with `criterion` it ticks the spec.
5. `review`, with a summary: the person approves or says what to change.

## What `build` and `changes` can and cannot start

- `build` runs a recipe through the same queue as the Build button, one build at a time per repository. The
  `remote` recipe uploads source code to the person's own boat.dev account, so it runs only after the person has
  allowed it for that repository in Greenroom; an agent that asks for it without that yes gets a failure telling it
  so, and can never give the yes itself. `ci` fetches what CI already built for the commit and never starts a
  workflow from an agent's call (the answer says so when there is no run); only the person's Build button may.
  When the owner has set an artifact address or script for the repository, `ci` fetches from that store instead of
  GitHub's artifacts, for the session's commit and for the base that `changes` and `launch` compare with: there is
  no need to look up a run number, download the APK and `link_apk` it.
  `build` counts as an action: it is refused while the agent is paused.
- `changes` answers from stored maps (history) when both builds' commits have one: no walk, no simulator, and its first line says so.
  Otherwise it starts a walk of the two builds (hidden simulators, a minute or two for a large app) when that pair has
  not been compared, and answers from the stored one otherwise. `history` never walks. It never starts a build of the base: a base nothing
  built (a branch, a commit or a pull request with no stored build, no CI build and no worktree with a fresh APK)
  is answered as text saying what would build it, and nothing runs. The base is the repository's base branch (`base_ref`: the
  remote's default branch, `origin/HEAD`, when the repository is added; the local branch of that name when the remote's is not there. A stored `origin/main` that is not there becomes the default
  branch; any other is left, and `session` and `workspace` say when it is not there or is not the remote's default branch) unless
  `base` says `session:BRANCH`, `pr:NUMBER`, a branch, tag or commit, or the full path of an `.apk` (anything else with a path is refused). It is also an action,
  refused while paused. `session` only reads, and works while paused.
- All three work only for a connection tied to a session, or with `worktree`; from any other folder they answer `this folder is not a
  worktree of a repository added to Greenroom`, and why it was not added.

**CI is watched for a pushed commit.** For a session on a branch whose head is what its upstream has, Greenroom
asks GitHub for that commit's runs by itself (`gh run list --commit`, the person's sign-in; every half minute
while a run goes). While one goes the session is Working and its loop strip reads `CI run 4812 · 3 min`; `session`
has a `ci:` line. When the runs pass, a repository that builds its APKs on CI (its default recipe is `ci`, an
artifact, a workflow or an artifact address or script is set for it, or a CI build of it was fetched before) has the APK fetched by the `ci`
recipe through the ordinary queue, and the session's simulator, when one runs, reloads on it; nothing is fetched for a worktree
with uncommitted changes or one that already has a build of that commit. The agent is told how it ended, once:
`CI built a1b2c3d: Greenroom fetched its APK ...` (and whether the session's simulator runs it), `CI passed for a1b2c3d.`, or `CI failed for a1b2c3d: run 4812
(Build) ended in failure. <the run's address>`. It reaches the agent as what the person says does: on its next
call's answer (a block that begins `--- from Greenroom`) or with its turn's end. So an agent that pushes can go
on working, or end its turn, instead of holding a `build` call open. The watch only reads: it never starts a
workflow, and the recipe it runs is told not to. The person can turn it off (Settings > Agents; `app` answers
`watch_ci`).

**Calls on different simulators run at the same time.** Each simulator has a lane of its own, each `launch` waits
in its target's, and an agent's other calls run in that agent's: an agent waiting in `wait_for` or `launch` does
not hold up another agent's device. Two calls on one simulator still take turns, in the order they arrived.
`build`, `changes`, `review`, `tests`, `snapshots`, `replay` and `highlight` with `wait` wait beside everything, as
before. One agent's own calls run side by side too: its `greenroom --mcp` helper sends each as it is asked (eight
at a time), so an agent holding a `build` or `review` call open is answered its other calls meanwhile. `devtools`,
`recorder` (`on`, `off`, `save`) and `apps` (`open`, `home`) take turns on their simulator like the other actions,
and wait while the person has it taken over.

**A call can be cancelled, and says how far it is.** The agent's `notifications/cancelled` ends the call's wait:
`build`, `changes`, `tests`, `snapshots`, `replay`, `review`, `wait_for` and `check` with `timeout_ms` stop waiting
and are not answered, and what they started goes on in Greenroom, as when their time is up (calling again joins
it). A call cancelled before its turn came is not made. A call whose request carries a `progressToken` is sent
`notifications/progress` every few seconds while it waits, with what it waits for ("building with local: > Task
:app:compileDebugKotlin", "3 of 12 tests done, 0 failed"); `build`, `changes`, `tests`, `snapshots` and `replay`
then wait up to 600 s in one call (200 s by default otherwise).

**Five tools answer data too.** `check`, `network`, `tests`, `changes` and `perf` declare an `outputSchema` and
answer `structuredContent` beside their text: `check` `passed` and the texts `missing`, `present` or gone when the
screen settled; `network` the requests (`id`, `method`, `status`, `ms`, `bytes`, `url`, `failed`, `mocked`);
`tests` the run's `state` and counts and the failed tests; `changes` the counts, `head_crashed` and the screens that
differ; `perf` `fps`, `p50_ms`, `p95_ms`, `heap_mb`, `footprint_mb` and `cpu_percent`. The criterion proofs are
ticked from the same data.

**What the person said reaches the agent, or stays.** Their answer and comments handed over with a call count as
given once that answer has left Greenroom. One the agent no longer waited for (its helper had given up, it was
cancelled, a harness's turn-end hook had stopped waiting: it waits up to 15 s) is put back, and the next call,
`feedback` or turn's end carries it.

**A slow call says where its time went.** A call that waited more than 2 s before its tool began (for its turn, for
git, for the app's main thread, or for its repository to be added), or took more than 30 s in all, leaves one line
in this Mac's system log: the tool's name and those times, and nothing of what the call was given or answered.
`log show --last 1h --predicate 'subsystem == "io.github.aglose.greenroom" AND category == "agent"'` reads them.
Git itself takes turns: a pass over every worktree of a large repository runs a few at a time, behind any call an
agent or the person waits for.

## The agent's session is recorded

While an agent drives a session's simulator, Greenroom records its screen: the first action starts
`evidence/<build key>/video/agent-<time>.mp4` in the state folder, with a chapter per tool call and `steps.jsonl`
beside it (one line per call: time, seconds into the video, tool, a short description, whether it failed).

What is written about a call is its shape, never its content: `type` is "typed 14 characters"; `open_url` is the
scheme alone for an app's own link and, for an http(s) link, host and path without query or fragment (a long or
token-looking path segment becomes "…"); `broadcast` is its action without the extras; `notifications` is what was done (listed, opened one, tapped an action, dismissed one, cleared) without which; `set` is the setting's name (only if it is one of the known settings) without
the value; `swipe` is its direction; `qr` is "read", or "read and open", never what a code holds; a tapped or awaited text is "text of N characters"; `check` is how many texts and properties it
looked for. Typed text, query strings and values are not in `steps.jsonl` or the chapter names. The video itself is
the screen as it was, so what was on screen is in it.

- It stops after 60 s without an agent action (a call still waiting, such as `wait_for`, counts as activity, but never
  for more than 10 minutes), when
  the simulator ends, when the repository's switch in the Agent popover goes off (at once, for every session of that repository), or when the app quits.
- A paused agent is not recorded: reading tools still answer while paused, but they neither start a recording nor
  add to one.
- It never starts while you are recording that simulator yourself. If you choose File > Record Screen while an agent
  recording runs, the agent's file is finished and kept and yours starts.
- A walk that `changes` or a new build starts uses its own hidden simulators; a live agent recording goes on, and an
  agent recording never holds a walk back (only your own recording does).
- The Agent popover says when it is recording and links the file. Files stay on this Mac under the build's evidence
  until the build is pruned; nothing leaves it. The switch is per repository, on by default.

Calls are handled one at a time, all agents' together, except `build` and `changes`, which wait for minutes and run
beside them: `session`, `screen` and the rest answer while one of those waits, but a long `launch` or `wait_for` holds
up the other ordinary calls, another agent's too. One `build` or `changes` call waits at most 200 s in all (resolving the base included), then says it is still going; calling again joins the
same build, base fetch or walk instead of starting another.

## Signing in: scripts

An agent never types a password (the instructions say so). The owner keeps sign-ins as variables in Greenroom's
Settings (in their login Keychain) and writes a script that types them (Device > Run Script > New Script…); once they
switch the script on for agents in Settings > Scripts, an agent can run it:

- `scripts` lists the scripts in Greenroom's scripts folder, whether the agent may run each, and the variables' names.
  No value is ever answered.
- `run_script` runs one on a simulator and waits (10-300 s, 120 by default): it answers the exit status, the last 40
  lines of output with every secret value as `••••`, and what changed on screen, as an action does.

The approval is the script's SHA-256, kept in the Keychain: a script that has changed since it was allowed is refused
until the owner allows it again, so an agent cannot edit an allowed script into one that prints a password. Scripts
in a worktree's `.greenroom/scripts` are the person's to run, never an agent's.

### Proposing a script

Where no script does what is needed, an agent may propose one: `propose_script` (`name`, `body`, `variables`, `reads`,
`why`). It is kept apart from the scripts that can run, its session is filed under **Needs you**, a toast gives its
name and `why` (and says when it replaced one that waited), the top bar shows what waits until each is answered, and
Settings > Scripts lists it. The person reads the whole of it in one window, opened from any of these, ticks which of the named
variables it gets (a secret one is never ticked for them) and which of the named fields of the app's traffic it reads
(none is ticked for them), and approves or declines. The agent hears which with its next answer,
and `scripts` says what still waits. The same proposal is not asked again once declined.

- What is written and approved is the text that was shown, by its SHA-256. A proposal edited meanwhile waits for an
  approval of its own, and one for a script already approved leaves that one as it is until then.
- The body is at most 16 KB and holds no character that cannot be seen (control, zero-width, reordering). A name that
  is one of the owner's own scripts, or a proposed one they changed since, is refused.
- Whoever starts it (an agent, Run Script, a quick sign-in, a walk), it gets only the ticked variables, a plain
  environment rather than the person's shell's, and a control channel that takes `tap`, `type`, `key`, `swipe`,
  `back`, `home`, `open`, `nodes` and `activity` and refuses the rest: no request of the app's, no file to write.
  Changed on disk, it does not run for anyone until the person has read it again.
- Of the app's traffic it reads only what `reads` named and the person ticked: `{address, field}`, one field of the
  JSON answers from one address (`https://login.example.com/device/code` and `device_code`; no query, a `*` may stand
  for the path's last part as in `…/v1/sessions/*`, dots step into the answer: `data.session.id`).
  `gr traffic ADDRESS FIELD [SECONDS]` prints the value from the newest such answer to a request the app made after
  the script started, waiting 20 s by default: one line of text, a number or true/false, of at most 4096 bytes.
  Greenroom looks it up and hands over that value alone: `gr` and the channel give it no header, nothing the app sent,
  no other field and nothing from before it ran. The value is masked in the script's output like a secret (three
  characters or more). This is what a device-code sign-in needs: the code is on screen, the id the server waits for
  is only in the answer.
- A read that `reads` named and the person left unticked is not refused when the script makes it: the person is
  asked, in the session's panel (its session is filed under **Needs you**), in Settings > Scripts and in a toast,
  and `gr traffic` waits for their answer, printing once that it does: up to 3 minutes (or its SECONDS, if longer),
  and never past the run's own time (`run_script`'s `timeout_s`). Allowed, the read is added to what the script, as
  approved, reads from then on; declined, it is refused for that script until Greenroom quits. A read the proposal
  did not name is refused without asking, and only the person's click answers: no agent can. `scripts` names, for
  each script, the reads still unticked and those declined.
- It is not sandboxed: it runs on the Mac as the person, with the network and their files, so it may itself approve
  a device code over the network (`curl`), and may send on what it was given. The window says so, and marks each line
  where the script names a network program or an address (`curl`, `nc`, `/dev/tcp`, `https://…`, `urllib`…). The
  marks are a reading aid, found in the script's words: lines without one are not thereby safe. What it is held to
  is what Greenroom hands it, and the person's reading of it: a program running as the person could look for more
  on the Mac (the state folder holds each simulator's control token while it runs), and such lines are there to be
  read before it is approved.

The person's own scripts are as before: every variable and the engine's own control channel, whole requests
included (`gr network detail ID`). `gr traffic` is for proposed scripts only.

A variable may be a 1Password secret reference (`op://Private/My App/password`, Settings > Variables). The value is
read by the 1Password CLI (`op read`) when the script starts, so the credentials stay in the owner's vault, and 1Password
asks the owner to approve. A reference that cannot be read stops `run_script` before the script runs, with the CLI's
reason, never the value. The agent's view is unchanged: names only, output masked.

## What an agent cannot do

- Name a file for the engine to write, or one to read other than an APK (`launch`, `tests`, `replay`, `matrix`) or a
  repository folder to add (`session_action add_repository`). `screenshot` and `logs` answer with their content; HARs
  and recordings are written in Greenroom's own state folder, and replayed by name only. `screenshot`'s `out` is
  written by the MCP server's own process, the agent's child, and only as a `.png` inside the worktree (or the
  folder the agent runs in), never over a file that is not a picture nor through a link: the app gets only the
  picture asked for. `evidence` writes its pictures and table only in a folder of the worktree. A skin's pictures
  are read from the local files `launch_settings` names (`save_skin`, `skin_from`): never a link, and kept as a skin.
- Send the engine a raw command. Settings and keys are checked against fixed patterns.
- Act while paused. The Agent popover's switch refuses every action, `build` and `changes` included, until it is
  lifted; reading (`session`, `screen`, `screenshot`, `logs`...) still works.
- Allow the remote recipe, or start a CI workflow, or build a base: see above.
- Change what is the owner's alone: telemetry, reading Claude Code's or T3 Code's sessions, the pause switch, whether
  agents are recorded, sharing maps through git, custom recipes and the PR fetch script (programs Greenroom runs).
  `app` and `workspace` answer them and refuse to set them.
- Read a variable, or run a script the owner has not allowed as it is now, its own proposals included: see "Signing in: scripts".
- Act on a session's device while the person has it. **Take Over** (the session's loop strip, the Window menu, ⌘K)
  is the pause for one session: that session's agent's actions are refused with `The person at the Mac took over
  this session's device ...`, whichever agent calls and whether the call names the simulator or not, while reading
  (`screen`, `check`, `screenshot`, `logs`...), `spec`, `review` and `feedback` still answer, and every other
  session's agent goes on. `session` has a `device:` line meanwhile, and the session is filed under Needs you so
  the person does not forget it. After **Hand Back** an agent that was refused is told with its next call's answer:
  `--- from Greenroom` / `The person handed the device back: you can act on it again.`
- Approve its own work, merge, or post what was checked to the pull request: see "Spec, review, and what the
  person says".

## Who can reach it

The app listens on the loopback interface only, on a port the system picks, and answers only requests carrying a
token it writes to `~/Library/Application Support/Greenroom/agent.json` (readable by you alone). A request with an
`Origin` header, which a browser adds to any page's cross-site request, is refused, as is one whose `Host` is not
this address: a web page cannot drive it. The `greenroom` command reaches the app the same way, with the same
token. `scripts/mcp-check.py` runs a session as an agent would (`--tools` checks the tools above and the command, `--restart` one shim across the app's quitting, replacement and next start);
`--connect-check` covers the skill files and the link on the PATH, in a home folder of its own.

An agent you connect sees the screens and logs of the apps you run, as you asked it to. Greenroom itself sends
nothing anywhere ([PRIVACY.md](../PRIVACY.md)).
