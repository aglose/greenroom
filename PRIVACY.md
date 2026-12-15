# Privacy

## The promise

**Your APKs never leave your Mac, and nothing about them is collected.**

An APK you open is read, translated and run on your Mac by the bundled engine. Greenroom does not send, to us or to
anyone, an APK or anything derived from one: its file name or path, package name, classes, resources, screens,
recordings, logs, or the network traffic it makes. The one exception is yours to make: a repository's screen maps,
pushed to that repository's own git remote when you turn on "Share screen maps through git" (below).

## What Greenroom itself sends

One thing, and only after you say yes: **an update check.** On its second launch Greenroom asks whether to check for
updates automatically; until you agree (or choose Greenroom > Check for Updates…) it sends nothing. A check is one
HTTPS request to GitHub for the list of Greenroom versions (`appcast.xml` on the project's releases page). It carries
no identifier and no description of your Mac (Sparkle's system profile is off and cannot be turned on); its user agent
names Greenroom's and Sparkle's versions. GitHub (which redirects it to its download host) sees what any download
would: your IP address, and which Greenroom version asked. An update it downloads is installed only if it is
signed with the project's update key, or by the same developer as the copy you have (Sparkle accepts either). Settings > Updates turns the
checks off.

**Crash reports and usage statistics, if you turn them on.** Both are off until you choose: Greenroom asks once,
shortly after its first launch, and closing the question leaves them off. Settings > Privacy turns each on or off and
shows, word for word, every report waiting to be sent. A report holds only:

- Greenroom's version and build, the engine's version, macOS's version and the day (no time of day, no identifier of
  your Mac or of you);
- a crash report: the signal and the addresses in Greenroom's own code where it crashed (no system or app frames,
  no memory);
- an engine report: the exit status of a simulator's engine when it ends abnormally (a native crash, for instance:
  that may be the engine's or a library of the app's, and the number does not say which; never when the Android app
  itself throws, and never its log or stack, which would name the app's code);
- usage: a count per day of how often each Greenroom feature was used (opened the network pane, took a screenshot),
  from a fixed list of Greenroom's features.

Never anything from an APK: its file name or path, package name, classes, resources, screens, recordings, logs or
traffic cannot enter a report, because a report has no field that could hold them. A report waits a day on your Mac
(in `~/Library/Application Support/Greenroom/reports`, 50 at most) before it is sent, so you can read or discard it
first. Reports are sent with no cookies and no stored credentials over HTTPS to
`https://greenroom-reports-426613790001.us-central1.run.app/report` (the service in `backend/reports/`, hosted on
Google Cloud Run in `us-central1`). The receiver rejects any unexpected field or feature name, does not store your IP
address or request headers (an in-memory, salted hash is used only for short-term rate limiting), and writes only the
validated report fields into BigQuery in `us-central1`, where rows expire automatically after 365 days. Debug builds
(`Greenroom Debug`) omit this address and never send reports.

The engine's one download (a test app it trains its startup cache with) ships inside the app instead.

Network traffic you will see otherwise comes from the Android app you are running, which reaches the network as it
would on a phone.

## Agents

If you connect a coding agent ([docs/AGENTS-INTERFACE.md](docs/AGENTS-INTERFACE.md)), it reads the screens and logs
of the apps you run and acts on them, on this Mac, through a connection only programs running as you can open (a
token in a file only you can read; web pages are refused). What the agent's own provider receives is between you
and that agent; Greenroom sends it nothing by itself.

When you choose **Open in Codex** or **Open in Claude Code** for a task brief or second opinion, Greenroom
passes the edited text and the worktree’s full path to the selected app through a local macOS link. This opens
a draft. You decide when to send it in the other app. Its privacy and account settings apply there. Greenroom
does not log the link. A second opinion creates a separate Git worktree at the selected commit under the
folder you choose. It stays on your Mac until you remove it. **Copy** puts only the brief on the system clipboard.

While an agent drives a session's simulator, Greenroom records that screen to a video and a list of the agent's
calls (`agent-*.mp4` and `steps.jsonl`), kept on this Mac under that build's evidence until the build is pruned.
The list holds only the shape of each call: the tool, how many characters were typed, a link without its query,
the name of a setting without its value, the length of a text tapped or awaited; not the text itself. The video is
the screen, so it shows what was on screen. Nothing is sent anywhere. It can be turned off for each repository in
the Agent popover, which ends a running recording at once; a paused agent is not recorded. The Connect screen
(first run, File > Connect Agents…, Settings > Agents, and once at launch when nothing is running, so the window
can say which agents are connected) looks for the agent programs on this Mac: it asks your login
shell for its PATH, looks for their applications, and asks each one found whether it has a `greenroom` server
(`claude mcp get`, `claude plugin list`, `codex mcp get`; for Cursor it reads `~/.cursor/mcp.json`, of which it
uses only the `greenroom` entry). Connecting runs `claude mcp add` or `codex mcp add` with your own program, which
changes that program's own list of servers on this Mac, or adds the `greenroom` entry to `~/.cursor/mcp.json` and
leaves the rest of that file's contents as they were. The command or the change is shown before it happens, and
nothing is connected until you press the button. None of it is sent anywhere.

Connecting also writes a skill, a text file that teaches the agent Greenroom's loop: `~/.agents/skills/greenroom/SKILL.md`
for Codex and Cursor, `~/.claude/skills/greenroom/SKILL.md` for Claude Code when it is connected without the
plugin. It is the text in `plugin/skills/verify/SKILL.md` and holds nothing about you or your apps. Its last line
says Greenroom wrote it; Greenroom rewrites and removes only files with that line, keeps one it wrote up to date
when it looks, and removes it when you disconnect the last harness that asked for it. "The greenroom command" on
the same screen makes one symbolic link, in a folder on your PATH, to a script inside the app; the line it runs is
shown first, and the same row removes it.

The `greenroom` command talks to the running app over the same connection as an agent, and to nothing else. A
harness's hook that runs `greenroom hook` tells the app four things: the harness's name, its session id, the
working folder and the event's name. It does not read the transcript, the prompt or a tool's input, the app keeps
the newest 200 in memory only (never in a file), and none of it is sent anywhere. Cursor also writes your
account's address to a hook; Greenroom does not read it.

Connecting a harness adds those hooks, so Greenroom can show whether its session is working, waiting for you or
finished: to `~/.codex/hooks.json` for Codex, `~/.cursor/hooks.json` for Cursor, and `~/.claude/settings.json` for
Claude Code when it is connected without the plugin (the plugin carries its own). Only the `hooks` part of the
file is changed, the hooks you already have are kept, and disconnecting takes Greenroom's out again. The file and
the line each hook runs are shown on the Connect screen. Codex asks you to trust a new hook before it runs.

The sidebar files each session by what it needs from you. For that Greenroom keeps, in its state folder on this
Mac (`work/`, a small file a session), the first line of each `check` an agent ran ("PASS | MainActivity"), when it
ran and on which build, and when the agent's turn last ended. The same file holds what an agent declared with
`spec` (the task's title, text and criteria, and how each check of them went), the summary it gave when it asked
for your review, your answer, and the comments you wrote for it; a comment pinned to the screen has a small picture
of that part of the screen beside the file. Your answer and your comments go to the agent that works in that
session, over the connection it already has, and nowhere else: with the answer to its `review` call, at the end of
its next tool call's answer, or, where its harness's hook can carry it, when its turn ends (then the hook Greenroom
installed prints your words for the harness to continue with). Removing the session removes the file and the
pictures. Merge runs `gh pr merge` as the GitHub account you signed `gh` in with, only when you press it and say
yes. **Post What Was Checked** in the session panel adds a comment to the session's pull request, with `gh pr
comment` as that same account, only when you press it: the spec's title and text, the path of the spec's file in
the repository when it has one, each criterion with how it stands, and whether you approved that commit. Your
comments to the agent, recordings, pictures and paths of this Mac are never in it; the comment is written to a
file in Greenroom's state folder for `gh` to read and removed at once. With Settings > Agents > "Post what was
checked to the pull request" on, which it is not unless you turn it on, the same comment is posted when you
approve and before you merge. A spec read from a file (`spec` with `file`) is read from the worktree only, never
from outside it. The Summary window (Window > Summary) keeps, in `summary.json` in the state folder, a line a
session: its repository's and branch's names, the spec's title and link, counts (reviews asked for, the times you
asked for changes, criteria passed and failed, what you say the checks missed) and the seconds the session was
the chosen one with Greenroom in front. To leave out time you were away, Greenroom asks macOS how long ago the
Mac was last touched (a number of seconds, nothing about what was touched), once a minute while a session is
being counted. None of it is sent anywhere. Its Refresh button, and nothing else, runs `gh issue list` as your
GitHub account for the issues you filed in Greenroom's own repository, to show how many are solved. For a session whose commit is pushed, Greenroom asks GitHub for that commit's CI runs through `gh` (`gh run
list --commit`, your sign-in, every half minute while a run goes and for half an hour at most while none shows),
and for a repository that builds its APKs on CI it fetches the APK as the `ci` recipe does. It only reads, and
never starts a workflow. Settings > Agents > "Watch CI for pushed sessions" turns it off. If you say yes (first run's last step, or Settings >
Agents), Greenroom posts a notification on this Mac when a session becomes ready for review or comes to need you
while Greenroom is not in front: its text is the session's title, the count of its checks and the repository's
name. It is macOS's own notification, off until you turn it on, and nothing about it leaves this Mac.

A `greenroom://` link (which macOS hands to Greenroom from a browser, a chat or a terminal) only shows a place
in the window. It cannot add a repository, run an APK or change a setting.

## Repositories an agent brings

When an agent you connected calls Greenroom from a folder, Greenroom runs `git` in that folder (read-only) to find
its repository, as it always has. New: if the folder is a worktree with an Android app in it and its repository is
not in Sessions, Greenroom adds it, says so in the window and offers Undo. Adding looks through the repository's
folders for Gradle build files and built APKs, on this Mac, and nothing else: a repository an agent added does not
fetch its base branch, ask GitHub for a build or run a recipe until the agent or you ask for a build, or you turn
"Keep main built" on for it. A repository you removed from Sessions is not added again by an agent, and none is added
while agents are paused. The list of removed repositories is a file in the state folder (`sessions/removed.json`,
folder paths only).

## Build recipes

If you add a git repository (Sessions) and build it, Greenroom runs a **recipe**: a program that makes an APK, told
what to build through environment variables. The recipes that come with Greenroom are readable files in the app
(`Resources/recipes`), and you can choose any program of your own. A recipe runs *your* tools with *your*
credentials: `git` and Gradle for `local`, the GitHub CLI (`gh`) with your own sign-in for `ci`. Those tools talk to
the network as themselves, when you press Build, add a pull request or choose a recipe, and only then. Greenroom
makes no connection of its own for it, and shares your sign-ins with no one: it never sees them (`gh` keeps its own).
The **remote** recipe is the one that sends something away: it uploads this repository's source code (the committed
files, your uncommitted changes and the untracked files `.gitignore` does not ignore) to your own boat.dev account,
with the `boat` tool and your own sign-in. Untracked files named like secrets (`*.jks`, `*.keystore`, `*.p12`,
`.env*`, `keystore.properties`, `local.properties`, `google-services.json`, `*.pem`, `id_rsa*`) and nested
repositories are not sent and the build log says which; a secret in an untracked file with an ordinary name is. The
sandbox is stopped when a build ends normally or is cancelled, and at the next launch if the app was killed; the
source stays in the stopped sandbox until you delete it on boat.dev. Greenroom says all this in a sheet before the
first run and needs your yes for each repository; no run happens without it. The APK comes back; none is uploaded.

The **ci** recipe starts a GitHub Actions workflow (`gh workflow run`) only when you press Build on a session with a
workflow set in its settings, never when Greenroom looks for a base or a pull request's build.

The **ci** recipe fetches from GitHub and nowhere else, unless you name another place: an **artifact address** or
an **artifact script** for a repository, in Settings > Recipes, for a CI that leaves its APKs in a store of its own.
Then the recipe, wherever it runs (a Build, a base or a pull request's build, a pushed session whose CI passed),
asks that store for the commit's APK: with `curl` for an `https://`, `http://` or `file://` address, `aws` for
`s3://`, `gcloud` or `gsutil` for `gs://`, or your script for anything else. What the request carries is the address
you wrote with the commit, branch, pull request and run numbers filled in, your tools' own sign-ins (`curl` reads
`~/.netrc` when you have one) and, if you made a variable called `GREENROOM_CI_HEADER` in Settings > Variables, that
line as a header. It only downloads: nothing of the repository is sent but those names and numbers. Only you can set
either: an agent is told the address and whether a script is set, and is refused when it tries to change them.

Adding a pull request runs `gh` for that pull request's head commit and its CI artifact; the APK it fetches is
opened on this Mac like any other. What a build leaves comes back to this Mac; no APK is uploaded.

This file changes in the same commit as any change to what the app sends.

## Claude Code's sessions

If you turn on "Show my Claude Code sessions" in Settings (it is off until you do), Greenroom reads, on this Mac and
only reads, Claude Code's own session files: `~/.claude/sessions`, the Claude app's `claude-code-sessions` folder, and
the transcripts in `~/.claude/projects` touched in the last 30 days. A long transcript is read at its start and its
last 32 KB only; a small one (64 KB or less) is read whole, into memory, and not kept. It checks whether the process
named in a session file still exists (a signal-0 probe and its start time, nothing more). For a session whose folder
is not in a repository you added, it runs `git` in that folder (read-only) to find the repository, and the
repository's folder name is shown in the sidebar so you can add it. Titles and names are shown in the window and go
nowhere: not into crash reports, engine reports or usage counts. With the switch off, none of those folders is
opened and no process is probed.

## T3 Code's threads

If you turn on "Show my T3 Code threads" in Settings (it is off until you do), Greenroom runs your own `t3` command
(found on your login shell's PATH, or in `~/.t3/bin`, `~/.local/bin` or `~/bin`, where T3 Code installs it): `t3 thread list
--project <folder> --json` for each repository you added to Sessions, and `t3 thread show <id> --json` for threads
updated in the last 30 days, every 20 seconds while Greenroom is the app in front. `t3` asks the T3 Code server
running on this Mac, as it does when you type it; Greenroom opens none of T3 Code's files. "Open in T3 Code" on a
row runs `t3 app <folder>`. Thread titles, statuses and pull request links are shown in the window and go nowhere
else. With the switch off, `t3` is never run.

## Sharing screen maps through git

Each walk of a clean commit leaves a screen map on this Mac: the screens it reached, their captures (pictures of the
app's screens), their texts and routes. If you turn on "Share Screen Maps Through Git" for a repository (the session
row's menu; it is off until you do), Greenroom stores each walk's map in that repository under `refs/greenroom/maps`
and pushes it to `origin`, so teammates see a pull request's map without walking it. **Captures of the app's screens
are uploaded to your git remote**, with `git` and your own credentials for it, as a push of yours would be; whoever
can read that remote can read them. Greenroom also fetches `refs/greenroom/maps/*` from `origin` (at most every ten
minutes per repository, and before a walk looks for the map to compare with) and keeps the maps it finds on this Mac.
Nothing goes anywhere but that repository's `origin`; no branch, tag or file of yours is touched, and pushes are never
forced.

A map walked on your signed-in data ("Walk with My Signed-In Data") can show your account. It is written in the
repository on this Mac but not pushed, unless you also turn on "Also Share Maps Walked on Signed-In Data".

With sharing off, no ref is written, nothing is fetched or pushed, and maps make no connection at all. A failure to
push or fetch is said in the row's detail and never stops a walk.

## What stays on your Mac

`~/Library/Application Support/Greenroom`, readable only by your user: the engine's caches, the data of the apps you
ran (as a phone would keep it, one copy per device kind), your scripts, and logs. The recent-APKs list is in the
app's preferences. Deleting that folder removes all of it.

An agent can save the data of an app it runs as a **checkpoint** (`checkpoints/<package>/<name>` there, readable only
by your user) and start later simulators on a copy of it. A checkpoint is that app's data as it was: if the app was
signed in, so is the checkpoint. It stays until an agent deletes it or you delete its folder; forgetting a kept sign-in
does not remove it. It is never made from the kept
sign-in itself, though a session that was started signed in from one is saved signed in. It goes nowhere.

Variables you add in Settings (sign-ins for your scripts) are in your login Keychain, under
`<bundle id>.variables`, never in a file of Greenroom's; which scripts agents may run is there too, under
`<bundle id>.scripts`, with the variables you gave a script an agent proposed. Proposed scripts waiting for you, and
the last you declined, are in `script-proposals.json` in the state folder. Keychain Access shows and deletes them. Their values go only into the environment of the
scripts and build recipes you run on this Mac; secret ones are replaced by `••••` in the output Greenroom shows.

A script an agent proposed is given none of the app's traffic, except the fields you ticked when you approved it:
one field of the answers from one address each, from requests the app makes while that script runs. Greenroom hands
it that value and nothing else of the request, and masks it in the script's output. Like any script it is a program
running as you on your Mac, not in a sandbox: it can use the network itself, send on what it was given, and read
what you can read. The review says so and marks the lines where it names a network program or an address; read all
of it, the marks cannot be complete. Greenroom itself sends none of this anywhere.

A variable can instead name a 1Password item's field (`op://Vault/Item/field`). Greenroom keeps only that reference
and, when a script starts, asks the 1Password CLI on this Mac (`op read`) for the value. 1Password asks you to approve,
and the value goes only into that script's environment, masked like any secret. Greenroom keeps no 1Password token,
password or account, and build recipes never get these values.

## Checking this yourself

Greenroom and its engine are open source. The engine is started from `Sources/Greenroom/Engine.swift`; the app's
only request of its own is the update check, in `Sources/Greenroom/Updates.swift`. You can watch the app's
connections with any network monitor: with no APK running and no update check under way there are none.

CI checks it on every change: `scripts/network-check.sh` captures every packet leaving the Mac, tagged with the
process that sent it (or asked for the DNS lookup), while the app launches the engine, trains its startup cache,
streams a simulator, serves an agent and shows every pane, with updates not yet agreed to, and fails if one came from
Greenroom or its engine. You can run it yourself (`sudo -v && scripts/network-check.sh`). It starts from an empty
state folder, so no repository is added and map sharing is off, as it is for everyone until turned on; the git it
would start for sharing counts as Greenroom's if it ever ran.

`scripts/reports-check.sh` shows every kind of report and checks what it holds.
