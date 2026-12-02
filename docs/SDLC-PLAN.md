# Greenroom: Feature Inventory & Spec-/Agent-Driven SDLC Plan

A living plan (started 2026-12-01). It inventories everything Greenroom ships today, identifies where already-built
capabilities are under-surfaced, and lays out phased enhancements to make Greenroom a tighter workbench for a
**spec- and agent-driven feature delivery and bug-fixing SDLC**.

Update this file as steps land: move completed items in the [Step Tracker](#step-tracker), note what changed from
the plan ("As S*n* built it"), and record learnings in the [Iteration Log](#iteration-log).

## Goal & Invariants

Greenroom already completed the agent-first foundation ([docs/AGENT-FIRST-SPEC.md](AGENT-FIRST-SPEC.md), steps A1–A9,
plus repo-backed specs, PR verdicts, guided highlights, checkpoints, and `Summary`). The next phase closes the gaps
between:

- **Feature delivery:** Spec in repo → Agent builds & verifies every criterion (text, visual, network, a11y, tests,
  matrix) → Independent verifier checks → Human reviews with instant evidence & blast-radius diff → Verdict posted &
  merged → Escapes fed back into specs/skills.
- **Bug fixing:** Human or agent reproduces failing behavior on base (recording / checkpoint / failing check) →
  Agent fixes → Proves red → green on head + no unintended screen regressions (`changes`) → Human verifies & merges.

Every change in this plan keeps Greenroom's invariants:

1. **Local-first & private.** APKs, screens, logs, recordings, and traffic never leave the Mac (`PRIVACY.md`).
2. **Human owns judgment.** Only the person approves, requests changes, merges, posts PR verdicts, or approves scripts.
3. **One verb set.** Capabilities work for both the person in the UI and agents over MCP/CLI where appropriate.
4. **Evidence over claims.** Prefer Greenroom-observed assertions over *"the agent's word"*, and keep every check tied
   to a build and commit.
5. **Measured & checked.** New behavior lands with a `--<name>-check` (or step in one) and respects lazy pane loading
   and idle-cost budgets (`AGENTS.md`).

---

## 1. Complete Feature Inventory (Baseline: 2026-12-01)

Greenroom currently exposes **53 MCP tools** (`AgentTools.swift`, `AgentReviewTools.swift`, `AgentDebugTools.swift`,
`AgentAppTools.swift`, `AgentBroadcast.swift`, `AgentSequence.swift`, `AgentHighlightTools.swift`,
`ScriptProposals.swift`), a matching `greenroom` CLI (`CLI.swift`), a Claude Code plugin (`plugin/`), harness hooks
and skills, a native AppKit/SwiftUI workbench, and a CI screen-map Action (`action/`).

### A. Spec, Verification & Human Review Loop

| Feature | Key Files | Utility | Benefit |
| :--- | :--- | :--- | :--- |
| **Repo-backed & declared Specs (`spec`)** | `SpecFile.swift`, `AgentReviewTools.swift`, `Work.swift` | Declares task title, summary, issue link, and up to 40 acceptance criteria inline or live-parsed from a worktree Markdown file (`spec(file:)`). Tracks git status (`committed` / `changed` / `untracked`), auto-refreshes on edit, and displays criteria removed after being checked. | Anchors agent work to human-owned acceptance criteria in git; prevents silent scope dropping. |
| **Criterion-linked Verification (`check`, `wait_for`, `sequence`)** | `AgentTools.swift`, `AgentReviewTools.swift`, `AgentSequence.swift`, `Work.swift` | Asserts visible/absent text (including transient snackbars and `exact` whole-node matching), ticks spec criteria with build key and recording timestamp, flags older-build or beside-session checks, separates screen-observed checks from *"the agent's word"* (`passed` + `note`), and tracks **second-agent** checks (`checkedByAnother`). `sequence` runs up to 20 timing-sensitive steps atomically. | Turns vague "tested" claims into auditable, timestamped evidence bound to the exact build under review. |
| **Guided Walkthroughs (`highlight`)** | `Highlights.swift`, `HighlightOverlay.swift`, `AgentHighlightTools.swift` | Draws node-following outlines, notes, gesture indicators, and multi-step interactive paths (`steps`) on the live simulator; advances as the human taps/swipes and notifies the agent when completed or dismissed. | Cuts human review ramp-up time; lets agents walk you directly through what changed and how to reproduce verification. |
| **Review, Pinned Feedback & Merge (`review`, `feedback`)** | `Review.swift`, `SessionPanel.swift`, `Merge.swift` | Blocking `review` call (up to 1800 s), Approve / Request Changes buttons, **Pin to Screen** comments (node label, pixel bounds, activity name, cropped image), automatic feedback delivery (waiting `review`, Stop hook, or next tool answer), and commit-pinned `gh pr merge` (human-only, with pre-merge warnings). | Closes the steering loop inside Greenroom with unambiguous, visual UI feedback and one-click merge. |
| **PR Verdict Publishing (`Post What Was Checked`)** | `PullVerdict.swift`, `SessionPanel.swift` | Posts a sanitized Markdown table to GitHub (`gh pr comment`) with spec link, per-criterion verdicts, second-agent/agent's-word/beside-session notes, dropped criteria, and commit approval (manual button or auto on Approve/Merge). Deduplicated by signature. | Shares local verification evidence with teammates on GitHub without leaking recordings, screenshots, or local paths. |
| **SDLC Telemetry (`Summary`)** | `Summary.swift`, `SummaryWindow.swift` | Persists per-session metrics across worktree deletion: active attention minutes, review requests, rework rounds, **rework-after-all-green** (`reworkAfterGreen`), human-counted missed defects (`missed`), criteria counts (including agent's-word ratio), and Greenroom issues filed/solved; copies as Markdown. | Provides objective numbers to judge whether specs, checks, and agent loops are actually reducing rework and escapes. |

### B. Multi-Agent Orchestration & Attention Routing

| Feature | Key Files | Utility | Benefit |
| :--- | :--- | :--- | :--- |
| **One-Click Harness Setup, Hooks & Skill** | `ConnectScreen.swift`, `Harnesses.swift`, `ClaudeConnect.swift`, `Hooks.swift`, `HookSessions.swift`, `Skills.swift`, `plugin/` | Detects and connects Claude Code (plugin or user MCP), Codex, and Cursor (plus copyable stdio config for others); installs unified status & turn-end hooks (`greenroom hook`), installs `verify` skill (`plugin/skills/verify/SKILL.md`), and symlinks `greenroom` onto `PATH`. | Eliminates setup friction; gives every harness identical working/waiting/idle status and Stop-hook feedback continuation. |
| **Auto-Adopted Worktree Sessions & Parallel Lanes** | `AgentAdoption.swift`, `AgentServer.swift`, `SessionsController.swift`, `SessionStore.swift` | First MCP/CLI call from an Android git worktree auto-adds the repo/session (with Undo); `worktree` parameter supports sub-worktrees; per-simulator and per-agent execution lanes prevent blocking across agents; MCP shim outlives app restarts and Sparkle updates. | Zero manual repo setup; enables 5+ parallel agents in separate worktrees without cross-talk or stalls. |
| **Attention-Routed Sidebar & Per-Session Take Over** | `Attention.swift`, `AttentionUI.swift`, `Workbench.swift`, `Links.swift` | Files sessions under `Ready for review`, `Needs you`, `Working`, `Quiet`, and `Completed` (auto-moved on PR merge); shows harness badge, 6 loop pips, live simulator pill, mute/takeover quick buttons; top-bar counter chip, Dock badge, notifications, `⌘'` jump, `greenroom://` deep links, and per-session **Take Over / Hand Back**. | Routes human attention directly to blocked or ready agents; lets you manually drive one device while all other agents continue undisturbed. |
| **Passive CI Watching** | `CIWatch.swift`, `PullRequests.swift`, `PullSessions.swift` | Watches GitHub Actions (`gh run list`) for pushed session commits, shows active run in loop strip, auto-fetches CI APKs for CI-built repos, reloads running simulators, and notifies the agent on pass/fail. | Keeps agents moving asynchronously after push instead of polling CI or manually downloading artifacts. |

### C. Build Pipeline, State, Credentials & Scripts

| Feature | Key Files | Utility | Benefit |
| :--- | :--- | :--- | :--- |
| **Build Recipes, Custom PR Scripts & Job Queue** | `Recipes.swift`, `RecipeSettings.swift`, `Builds.swift`, `BuildWatcher.swift`, `Jobs.swift`, `JobsUI.swift`, `JobProgress.swift` | Local Gradle, CI fetch, remote (consent-gated), custom shell recipes, custom PR APK fetch scripts (`GREENROOM_PR_NUMBER`/`REF`/`SHA`/`OUT`), optional skip-local-scan & disable-local-builds, `link_apk` (MCP & `--link-apk`), and unified `Jobs` queue with pause/resume/prioritize/cancel and structured progress (`greenroom: progress`). | Handles both fast local repos and large monorepos that fetch APKs from Artifactory or CI. |
| **Checkpoints, Launch Profiles & Device Skins** | `Checkpoints.swift`, `LaunchProfiles.swift`, `LaunchSettings.swift`, `DeviceData.swift`, `DeviceShape.swift` | Named app-data snapshots (`checkpoint` save/list/delete) preserving `ANDROID_ID`, serial, keystore, and settings, launched as throwaway copies across builds; named launch profiles + repository default profiles; custom and agent-saved/imported device skins (`launch_settings`). | Enables instant signed-in/seeded starts and deterministic A/B comparisons without mutating persistent session data. |
| **Zero-Exposure Auth: Variables, 1Password, Sign-In Once & Proposed Scripts** | `Variables.swift`, `OnePassword.swift`, `SignIn.swift`, `SignInOffers.swift`, `Scripts.swift`, `ScriptProposals.swift`, `ScriptReview.swift`, `ScriptTraffic.swift` | Keychain variables + `op://` 1Password CLI resolution (secret output masked as `••••`), "Sign In Once" recorder & quick-sign-in prompt, SHA-256-approved agent scripts (`scripts`, `run_script`), and `propose_script` reviewed in full with explicit per-variable and per-JSON-traffic-field opt-in (`gr traffic`) and network-call highlighting. | Solves authenticated testing and device-code sign-in for agents without ever exposing passwords or tokens to LLMs. |

### D. Runtime, Multi-Device Canvas & Visual Diffing

| Feature | Key Files | Utility | Benefit |
| :--- | :--- | :--- | :--- |
| **Native Multi-Device Canvas & Process-Restart Survival** | `Engine.swift`, `Simulator.swift`, `SimulatorView.swift`, `SimulatorGrid.swift`, `VideoDecoder.swift`, `Control.swift`, `Memory.swift` | Sub-second Apple Silicon `apksim` execution; freeform drag/snap/resize/zoom/fit/spread Side-by-Side canvas; Mirror Input (`⇧⌘M`); live pixel & layout `Compare` (`⇧⌘D`); `Matrix Wall` (`⌥⌘X`, up to 16 device/theme/locale/font combos); in-place process-restart survival (e.g. ProcessPhoenix); audio mute/start-muted; `label` name & status captions; memory indicator. | Makes multi-form-factor, localization, theme, font-scale, and A/B verification instantaneous compared to traditional emulators. |

### E. Whole-App Screen Maps, Impact-Scoped Crawls & `Changes`

| Feature | Key Files | Utility | Benefit |
| :--- | :--- | :--- | :--- |
| **Screen Maps, History, Impact Crawls & `Changes`** | `Changes.swift`, `ChangesSheet.swift`, `ScreenMap.swift`, `CrawlRun.swift`, `MapStore.swift`, `MapSnapshot.swift`, `MapImpact.swift`, `MapPairing.swift`, `MapGit.swift`, `MapExport.swift`, `History.swift`, `action/` | Parallel headless crawls (pause/resume across quits), signed-in walks, impact-scoped incremental crawls (redoing only screens reachable from changed files), per-commit map snapshots & screen lineage (`history`), git-ref team sharing (`refs/greenroom/maps`) + CI GitHub Action, standalone HTML export, and 5-tab `Changes` viewer (Summary, Screens with wipe slider + "Go there", Map, synchronized Video tour, Live). | Detects unintended UI/route regressions across the whole app automatically and provides visual blast-radius review for every branch. |

### F. Deep Debugging, Time-Travel & Automated Testing

| Feature | Key Files | Utility | Benefit |
| :--- | :--- | :--- | :--- |
| **Network Inspector, Mocking, HAR & Unreachable Diagnostics** | `NetworkPane.swift`, `NetworkList.swift`, `NetworkBody.swift`, `NetworkKept.swift`, `CutJSON.swift`, `Unreachable.swift`, `AgentDebugTools.swift` | Live HTTP traffic waterfall & inspection (`network` with JSON path/wildcard/slice and `grep` even on engine-cut bodies, auth headers masked), live mock/patch/fail/delay rules (`network_rule`), HAR record/replay (`devtools`), and automatic host-unreachable diagnosis (port not listening, LAN, Tailscale, DNS) with per-app suppression. | Lets humans and agents reproduce backend errors, inspect API responses cleanly, and diagnose local connectivity issues without proxies or certs. |
| **Inspector, Accessibility, Diagnostics & Device Controls** | `Inspector.swift`, `ScreenTree.swift`, `DiagnosticsPane.swift`, `DevicePane.swift`, `AgentBroadcast.swift` | Interactive node picker & `inspect` tool, `accessibility` audit, `perf` (FPS, p50/p95, heap, footprint, CPU), `background` jobs/services/alarms (`run_job`), `clipboard`, full `set` controls (network profile, GPS/routes, clock, thermal, fold, tilt, shake, light, proximity, camera, biometrics, lowmemory, push, process-death, recreate), and `broadcast` intents without restart. | Surfaces root causes and lets agents deterministically trigger hard-to-reach Android lifecycle and edge-case states. |
| **Bottom Dock: Log, Live Timeline & Compare** | `BottomDock.swift`, `LogPanel.swift`, `TimelineDock.swift` | Filterable live logcat (`logs`), 4-track live Timeline scrubber (touches, frames, requests, logs) synced with Network pane, and live Compare summary. | Correlates user/agent actions with network calls and logs in real time. |
| **Flight Recorder, Replay, Bisect, Tests & Snapshots** | `Recorder.swift`, `Recordings.swift`, `RecordingsPane.swift`, `ReplayEngine.swift`, `AgentRecording.swift`, `TestsPane.swift`, `TestRun.swift`, `SnapshotReview.swift`, `SnapshotRun.swift`, `DevHooks.swift` | Flight recorder (`.apkrec` bundles + trace viewer), deterministic headless `replay` & multi-build **bisect**, automatic agent screen-recording MP4 + `steps.jsonl` chapters, headless `androidTest` runner (`tests`), golden screenshot test review (`snapshots`), and ADB/JDWP developer hooks (`devtools`). | Turns intermittent failures into replayable, bisectable artifacts and unifies unit/instrumentation/snapshot verification in one surface. |

### G. Platform, Privacy & Ergonomics

| Feature | Key Files | Utility | Benefit |
| :--- | :--- | :--- | :--- |
| **Workbench Chrome, Palette & Resilience** | `Workbench.swift`, `Palette.swift`, `SettingsWindow.swift`, `Updates.swift`, `Reports.swift`, `FeedbackWindow.swift` | Command Palette (`⌘K`) with fuzzy matching and recency, auto-expanding right rail, lazy-built panes/sheets (halves launch memory), opt-in redacted telemetry/crash reports with 24 h local review queue, Sparkle EdDSA updates, Debug/Release side-by-side isolation. | Stays fast and lightweight open all day alongside working agents. |

### Complete MCP Tool Inventory (53 Tools)

- **Core & Session Driving (30):** `launch`, `launch_settings`, `simulators`, `label`, `close`, `checkpoint`, `tap`, `type`, `key`, `swipe`, `back`, `open_url`, `broadcast`, `set`, `screen`, `check`, `wait_for`, `screenshot`, `compare`, `session`, `build`, `link_apk`, `changes`, `history`, `scripts`, `run_script`, `propose_script`, `sequence`, `highlight`, `logs`
- **Spec & Review Loop (3):** `spec`, `review`, `feedback`
- **Debugging, Replay & Testing (12):** `network`, `network_rule`, `perf`, `accessibility`, `background`, `clipboard`, `inspect`, `devtools`, `recorder`, `replay`, `tests`, `snapshots`
- **App & Workspace Orchestration (8):** `app`, `workspace`, `sessions`, `session_action`, `jobs`, `pull_requests`, `matrix`, `agent_activity`

---

## 2. Surfacing Gaps (Already Built, Currently Under-Surfaced)

These are high-leverage improvements because the underlying engines are already built and tested:

### Gap U1: Loop Strip steps are non-interactive
- **Where:** `Sources/Greenroom/SessionPanel.swift` (`LoopStripView`, lines 449–463); noted as unfinished in `docs/AGENT-FIRST-SPEC.md` (line 332).
- **Problem:** The 6-stage strip (`Spec · Code · Build · Run · Verify · Review`) over the simulator shows tooltips and status colors, but clicking a step does nothing.
- **Improvement:** Make each step clickable:
  - `Spec` → open Session Panel scrolled to Spec (or reveal/open spec file if present)
  - `Code` → open PR diff on GitHub (or show branch commits / dirty status)
  - `Build` → open active/last build log in `Jobs`, or open the GitHub Actions CI run URL
  - `Run` → focus/bring up the session's simulator
  - `Verify` → open Session Panel criteria or `Changes` sheet when a diff exists
  - `Review` → open Session Panel at Verdict

### Gap U2: Session Panel omits `Changes` summary and `Highlight` walkthroughs
- **Where:** `Sources/Greenroom/SessionPanel.swift` (lines 55–62, 130–155), `Sources/Greenroom/Review.swift`.
- **Problem:**
  1. The Verdict card shows check counts and Approve/Request Changes, but does not display the session's `Changes` blast radius (*"2 screens changed · 0 crashes"*) or offer a direct button to open the `Changes` sheet (even though `AGENT-FIRST-SPEC.md` line 293 planned it).
  2. When an agent leaves an interactive `highlight` walkthrough (`steps`), there is no Session Panel indicator showing step progress or a **Replay Walkthrough** / **Dismiss** button.
- **Improvement:** Add a compact **Changes** summary line + button in the Verdict card (or a dedicated card when a diff/crash exists), and a **Walkthrough** card/banner whenever the session's simulator has active or recently completed `highlight` steps.

### Gap U3: Criterion playback is unavailable right when `review` fires
- **Where:** `Sources/Greenroom/AgentRecording.swift`, `Sources/Greenroom/SessionPanel.swift` (line 272), `docs/AGENT-FIRST-SPEC.md` (line 323).
- **Problem:** Agent screen recordings auto-stop after 60 s of inactivity, and a recording still being written cannot be played. When an agent finishes verifying and immediately calls `review`, the human clicks into the Ready session and sees no play button yet for the criteria just checked.
- **Improvement:**
  1. Finalize/roll the active agent recording segment immediately when `review` is called (and on turn end when entering Ready), so criterion play buttons are live the instant a session becomes Ready.
  2. Capture a lightweight still-frame thumbnail on every `check(criterion:)` (stored under `evidence/<build key>/checks/`, pruned with the build) in a user-selectable format (**JPEG**, **PNG**, or **WebP**) so hovering or clicking a criterion shows instant visual proof even when screen recording is disabled or mid-segment.

### Gap U4: `Checkpoints` is 100% invisible to humans
- **Where:** `Sources/Greenroom/Checkpoints.swift`, `Sources/Greenroom/AgentTools.swift` (lines 995–1047).
- **Problem:** Checkpoints are an agent-only MCP tool; there is no menu item, popover, or command-palette action to view, save, launch from, or delete checkpoints. Humans cannot easily set up a bug repro or seeded state and hand its checkpoint name to an agent.
- **Improvement:** Surface Checkpoints in `Device > Checkpoints` (Save Checkpoint…, Launch From Checkpoint ▸, Manage/Delete) and in `⌘K`, with a one-click **"Copy checkpoint for agent"** (or auto-mention in Session Panel) for human → agent handoff.

### Gap U5: `Summary` is buried and docs are stale
- **Where:** `Sources/Greenroom/AppDelegate.swift` (line 790), `Sources/Greenroom/Workbench.swift` (line 2184), `README.md` (lines 54 and 227).
- **Problem:**
  1. `Summary` tracks your highest-signal SDLC metrics (`reworkAfterGreen`, human attention time, `missed`, agent's-word ratio), yet has no keyboard shortcut, no top-bar/sidebar/rail affordance, and `README.md:54` mistakenly says `(Window > Summary, or ⌘K)`.
  2. `README.md:227` still says *"Still to come: the timeline and network inspector inside the window, replay and bisect from the app"* even though `TimelineDock.swift`, `NetworkPane.swift`, and `RecordingsPane.swift` already ship them.
- **Improvement:** Give `Summary` a shortcut (e.g., `⇧⌘Y` or `⌥⌘S`), add a subtle entry point in the sidebar footer or top bar, and update `README.md` so documentation matches reality.

### Gap U6: Debugging panes evict the Session Panel during review/triage
- **Where:** `Sources/Greenroom/Workbench.swift` (lines 164–172).
- **Problem:** `RightPane` holds only one drawer at a time (`device`, `inspector`, `network`, `tests`, `diagnostics`, `recordings`, `agent`). Opening Network or Inspector while reviewing a session dismisses the Session Panel (spec criteria + feedback box).
- **Improvement:** Keep the Session Panel pinnable or switchable via a compact segmented header / back-to-review breadcrumb (or allow `Inspector` / `Network` to open without losing draft feedback or pinned comments, with a one-click "Back to Review" pill).

---

## 3. SDLC Enhancements (Closing the Spec- & Agent-Driven Feature & Bug-Fix Loops)

### Enhancement E1: First-Class Bug-Fix "Red → Green" Loop
**Why:** Feature delivery verifies *"new criteria pass"*, whereas bug fixing requires proving **(1) the bug reproduced before the fix**, **(2) the fix resolved it**, and **(3) no neighboring screens regressed**. Today `Work.Spec.Criterion` only tracks a single pass/fail state on the latest build.

**Design:**
- **Criterion repro tracking (`Work.swift`, `AgentReviewTools.swift`):**
  - Allow `check` (and `replay`) to record an optional `phase: "repro"` (or `on: "base"`) observation before a fix—recording that the criterion **failed as expected** on the base/pre-fix build (`repro: { build, commit, at, why, recording, second, frame }`).
  - Once fixed and verified on head, the criterion renders as **`Reproduced ✗ → Fixed ✓`** in `SessionPanel` and in `PullVerdict` (with side-by-side playback/frames when available).
- **Human-to-agent bug repro capture:**
  - Add **"Save Repro for Agent…"** (on the simulator / Recordings pane / Session Panel): saves the flight recorder `.apkrec` + optional `checkpoint` + current screen/network context, attaches it to the session's `Work`, and queues a notice or copies a ready prompt for the agent.
- **Skill update (`plugin/skills/verify/SKILL.md`):**
  - Add a short **"Fixing a bug"** loop alongside **"Verifying a change"**: declare spec/repro → reproduce failing on base (`check` with `phase: "repro"` or `recorder` save) → implement fix → verify `check` passes + `replay` confirms divergence-to-fixed + `changes` checks blast radius → `review`.

### Enhancement E2: Repo & 3rd-Party Spec Ingestion (PRDs, ERDs, Jira) + Criterion-Scoped Review
**Why:** Specs rarely live only in a worktree's Markdown files—real teams work from PRDs, ERDs, Jira tickets, Linear/GitHub issues, and Confluence/Notion docs. Meanwhile, the Spec card sits empty if an agent forgets to call `spec`, and humans can't interact directly with individual criteria during review.

**Design (strictly preserving `PRIVACY.md` — Greenroom itself makes zero network connections):**
- **3rd-party spec ingestion (`SpecFile.swift`, `AgentReviewTools.swift`, `Work.swift`, `SessionPanel.swift`):**
  1. **Agent-provided external spec (`spec` tool):** Extend `spec` with optional provenance fields (`source`: e.g. `jira`, `prd`, `erd`, `linear`, `notion`, `confluence`, `github-issue`, `doc`; `source_id`: e.g. `PROJ-1234`; `link`: canonical URL) so an agent that read a Jira ticket or PRD/ERD via its own MCP/CLI passes structured criteria + provenance. Greenroom displays `From Jira PROJ-1234` (with clickable link) and preserves dropped-criterion auditing just like repo files.
  2. **User-configured local Spec Fetch Script (mirrors PR APK scripts):** Per-repository or app-level local script in Settings (receiving `GREENROOM_SPEC_REF`, `GREENROOM_SPEC_URL`, `GREENROOM_BRANCH`) that fetches a Jira ticket, PRD, or ERD using the person's own CLI/credentials (`jira`, `acli`, `gh`, etc.) and prints Markdown or JSON on stdout. Greenroom never talks to third-party APIs directly.
  3. **Human attach / paste in `SessionPanel`:** Allow attaching a spec directly from the Spec card via:
     - **Auto-detected repo spec files** (changed/untracked `specs/*.md`, `docs/*spec*.md`, `*SPEC*.md`, or linked PR body checklists)
     - **Paste PRD / ERD / Jira text** (parsed by `SpecFile.parse`, which already handles bold headings like `**Acceptance criteria**`, `Jira:`/`Ticket:` links, bullet lists, and checkboxes)
     - **Fetch via local Spec Script** (enter a Jira key like `PROJ-1234` or PRD/ERD URL)
     - **Local file picker** (`.md` / `.txt`)
- **Read-only on repo files & external trackers:** Greenroom never writes to worktree files or external trackers. Clicking a repo spec file opens it in the user's editor (and shows a diff preview when `fileState == .changed`); clicking a 3rd-party spec opens its canonical URL.
- **Criterion-scoped human actions (`SessionPanel.swift`, `Work.swift`):**
  - Clicking a criterion offers:
    - **Challenge / Fail criterion** → pre-fills the Tell-the-Agent comment box tagged to `#N` (`Regarding criterion #3 ("…"): …`) and marks it disputed until re-checked on a newer build.
    - **Pin to Screen for criterion #N** → combines node pinning with the specific criterion.
  - **"+ Add criterion"** queues a comment for the agent to add/update the criterion (or edits inline agent-declared specs without mutating repo/3rd-party sources).

### Enhancement E3: True Maker–Checker Verification Inside Single-Harness Subagents
**Why:** `Work.checkedByAnother` (`Work.swift:167`) is a great trust signal, but because it distinguishes agents solely by `X-Greenroom-Parent` PID (`AgentReviewTools.swift:214`), a **QA / verifier subagent** spawned inside Claude Code, Codex, or T3 Code shares the same parent process and can never be credited as an independent verifier (`docs/AGENT-FIRST-SPEC.md:365`).

**Design:**
- **Subagent / role identity (`AgentServer.swift`, `Hooks.swift`, `CLI.swift`, `Work.swift`):**
  - Propagate subagent/session identity when available from harness hooks or an explicit `X-Greenroom-Agent-Id` / `GREENROOM_AGENT_ROLE=verifier` header/env var (settable in a verifier subagent's shell or MCP config).
  - Keep strict anti-spoofing rules: an agent ID that called `build` or declared/modified `spec` in that session is permanently added to `Work.authors` and cannot claim independent verification.
- **Surfacing (`SessionPanel.swift`, `PullVerdict.swift`):**
  - Show a crisp badge when all (or specific) criteria were verified independently (e.g., `Verified by second agent`).

### Enhancement E4: Machine-Verified Criteria Beyond Screen Text
**Why:** Today `check` only observes on-screen text natively. Verifying an API payload, zero accessibility regressions, frame-time budgets, `androidTest` suites, golden snapshots, `.apkrec` replays, or multi-config dark/RTL/font-scale behavior forces agents to fall back to `check(passed: true, note: ...)`—which lowers trust (*"the agent's word"*).

**Design:**
- **Criterion-linkable assertions across existing Greenroom tools (`AgentDebugTools.swift`, `AgentTools.swift`, `Work.swift`):**
  - Allow `criterion` to be passed to existing verification tools (or a unified `check` extension) so Greenroom itself observes pass/fail and records the proof type (`seen on screen`, `network`, `accessibility`, `perf`, `tests`, `snapshots`, `replay`, `changes`):
    - `network` assertion: e.g., `check` or `network` asserts an exchange matching method/URL pattern returned status `2xx` (or `0` failed requests since action).
    - `accessibility`: asserts 0 findings (or 0 new findings) on the current screen.
    - `tests` / `snapshots` / `replay`: links a passing `androidTest` filter, golden snapshot combo, or `.apkrec` replay directly to a criterion.
    - `changes`: links *"no unintended screen regressions"* or *"0 crashes in walk"* directly to a criterion.
    - **Condition / Matrix check:** allow verifying a criterion across a small set of `set` overrides (e.g., `appearance: dark`, `fontscale: 1.5`, `locale: ar-EG`, `network: offline`) so responsive/edge-case criteria are machine-checked instead of hand-waved.
- **Measured impact:** Directly drives down the `words` (*agent's-word*) count tracked in `Summary`.

### Enhancement E5: Richer, Evidence-Backed PR Verdicts
**Why:** `PullVerdict.swift` currently posts only the criteria table and approval stamp. Teammates reviewing on GitHub still don't see blast-radius or automated-gate results Greenroom already computed.

**Design:**
- **Enriched `PullVerdict.markdown` (`PullVerdict.swift`):**
  - Optionally include compact, privacy-safe summary lines (no local paths, no screenshots/traffic, no private comments) for the current commit when available:
    - **Blast radius (`Changes`):** e.g., `Screens: +1 added, ~2 modified, -0 removed, 0 crashes (impact-scoped walk vs main)`
    - **Bugfix proof:** `Reproduced ✗ on base → Fixed ✓ on head` for criteria with repro evidence
    - **Automated gates:** `Instrumentation tests: 14/14 passed`, `Accessibility: 0 findings`, `Snapshots: 6/6 matched`
    - **Verifier provenance:** clear distinction between author-verified, second-agent-verified, and agent's-word criteria.
  - Add `Post What Was Checked` to `⌘K` and `Window` menu for discoverability.

### Enhancement E6: Continuous-Improvement Flywheel in `Summary`
**Why:** `Summary` already captures your two highest-leverage SDLC quality signals: **`reworkAfterGreen`** (human requested changes even after every criterion was green) and **`missed`** (defects checks failed to catch). Turning those escapes into concrete spec/skill improvements closes the learning loop.

**Design:**
- **Escape reason tags (`Summary.swift`, `SummaryWindow.swift`):**
  - When a session records `reworkAfterGreen` or the human increments `missed`, offer optional one-click escape tags:
    - `Missing spec criterion`
    - `Visual / layout miss`
    - `Edge-case state (network / dark / font / lifecycle)`
    - `Agent's-word check was wrong`
    - `Regression on untouched screen`
  - Show a compact breakdown tile in `Summary` (e.g., *"Top escape: Edge-case state (4)"*).
  - Add **"Copy Retro for Agent / Skills"** (Markdown summary of escape categories & sessions, zero local paths) so you can paste it directly into a retro or ask an agent to tighten your repo's spec template and verification skill.

---

## 4. Step Tracker (Order of Work)

Each step is sized to land as an independent PR with its own check and zero regressions to existing checks.

| Step | Scope | Closes | Key Files | Verification Check | Size | Status |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **S1** | **Interactive Loop Strip & README Sync:** Clickable `LoopStripView` stages; fix `README.md` (`Summary` shortcut note + "Still to come" cleanup). | U1, U5 (docs) | `SessionPanel.swift`, `Review.swift`, `README.md` | `--review-check` | S | Done |
| **S2** | **Session Panel Review Completeness:** Add `Changes` summary + open button and `Highlight` walkthrough status/replay card to `SessionPanel`; add `Summary` shortcut & UI entry. | U2, U5 | `SessionPanel.swift`, `Review.swift`, `Highlights.swift`, `AppDelegate.swift`, `Workbench.swift` | `--review-check`, `--highlight-check`, `--summary-check` | S | Done |
| **S3** | **Instant Criterion Evidence:** Auto-finalize/roll agent recording segment on `review` / Ready transition; capture lightweight per-criterion still frame on `check(criterion:)` with configurable **JPEG / PNG / WebP** format. | U3 | `AgentRecording.swift`, `AgentReviewTools.swift`, `Work.swift`, `SessionPanel.swift`, `SettingsWindow.swift` | `--review-check`, `mcp-check.py` | M | Done |
| **S4** | **Human Checkpoints UI & Non-Evicting Review Flow:** `Device > Checkpoints` + `⌘K` actions (save, launch from, delete, copy name); keep single right-drawer slot with persistent **"← Review"** breadcrumb/tab & preserved comment drafts when hopping to Inspector/Network. | U4, U6 | `Checkpoints.swift`, `CheckpointsUI.swift`, `Workbench.swift`, `AppDelegate.swift`, `SessionPanel.swift` | `--review-check`, `--surface-check` | M | Done |
| **S5** | **Repo & 3rd-Party Specs (PRDs/ERDs/Jira) + Criterion-Scoped Review:** External spec provenance (`source`, `source_id`, `link`) on `spec`, local user-configured Spec Fetch Script (zero Greenroom network egress), auto-detected worktree/PR specs + paste/ticket attach in `SessionPanel`, read-only repo/tracker behavior, and per-criterion "Challenge / Fail" + pinned comment linking. | E2 | `SpecFile.swift`, `AgentReviewTools.swift`, `Review.swift`, `SessionPanel.swift`, `Work.swift`, `SettingsWindow.swift` | `--review-check`, `--answers-check` | M | Done |
| **S6** | **Bug-Fix Red → Green Loop:** Opt-in `phase: "repro"` on `check`/`replay`, `## Reproduction` heading parsing in `SpecFile`, `Reproduced ✗ → Fixed ✓` state in `Work` + `SessionPanel` + `PullVerdict`, "Save Repro for Agent…" action, and bugfix workflow in `SKILL.md`. | E1 | `Work.swift`, `SpecFile.swift`, `AgentReviewTools.swift`, `AgentDebugTools.swift`, `SessionPanel.swift`, `PullVerdict.swift`, `plugin/skills/verify/SKILL.md` | `--review-check`, `--replay-check`, `mcp-check.py` | M | Done |
| **S7** | **Machine-Verified Non-Text Criteria:** Add optional `criterion` parameter + compact assertion filters directly to `network`, `accessibility`, `tests`, `snapshots`, `replay`, and `changes` so Greenroom records machine-observed proofs (cutting *"the agent's word"* rate). | E4 | `AgentDebugTools.swift`, `AgentTools.swift`, `AgentReviewTools.swift`, `Work.swift`, `SessionPanel.swift`, `PullVerdict.swift` | `--review-check`, `mcp-check.py` | M | Done |
| **S8** | **Richer PR Verdicts:** Automatically fold `Changes` blast-radius counts, bugfix Red → Green proof, and automated gate pass counts (`tests`, `snapshots`, `accessibility`) into `PullVerdict.markdown` when present for the commit; add `Post What Was Checked` to `⌘K`/menus. | E5 | `PullVerdict.swift`, `Review.swift`, `Workbench.swift` | `--review-check` | S | Done |
| **S9** | **Subagent Verifier Identity:** Credit distinct subagent IDs (via hooks / `X-Greenroom-Agent-Id` / verifier role) while disqualifying any ID that called `build` or declared/modified `spec`; distinguish `verified by subagent` vs. `verified by second session` where possible. | E3 | `AgentServer.swift`, `AgentTools.swift`, `Work.swift`, `AgentReviewTools.swift`, `PullVerdict.swift` | `--review-check`, `--hooks-check`, `mcp-check.py` | M | Done |
| **S10** | **Summary Escape Taxonomy & Retro Export:** Escape reason tags on `reworkAfterGreen`/`missed`, breakdown tile in `SummaryWindow`, and "Copy Retro for Agent / Skills" export. | E6 | `Summary.swift`, `SummaryWindow.swift`, `SummaryCheck.swift` | `--summary-check` | S | Done |

---

## 5. Decisions (2026-12-01)

1. **Specs from 3rd-party sources (`S5`):** Support specs originating from PRDs, ERDs, Jira tickets, and other external trackers—while keeping `PRIVACY.md` intact (Greenroom makes zero network connections of its own). Delivered through three complementary paths: (a) structured provenance on the `spec` tool (`source`, `source_id`, `link`) when an agent fetches the ticket/doc, (b) an optional user-configured local Spec Fetch Script (mirroring PR APK scripts) that uses the person's own CLI/credentials, and (c) paste / file / ticket attach directly in `SessionPanel`. Greenroom remains read-only on worktree files and external trackers.
2. **Bug-fix Red → Green (`S6`):** Opt-in `phase: "repro"` per `check`/`replay`, plus recognizing `## Reproduction` in Markdown specs (no mandatory feature vs. bugfix gate blocking feature workflows).
3. **PR Verdict contents (`S8`):** Automatically include compact, privacy-safe `Changes`, Red → Green, and automated gate summaries (`tests`, `snapshots`, `accessibility`) in `PullVerdict.markdown` whenever already computed for that commit (no local paths, screenshots, or private comments).
4. **Subagent verifier identity (`S9`):** Credit subagents inside a single harness via distinct subagent IDs (hooks / header / env) while rejecting any ID that built or wrote the spec; label `verified by subagent` vs. `verified by second session` distinctly where observable. *(To verify before building S9: confirm which harnesses expose a distinct subagent ID in hooks or tool calls today.)*
5. **Instant criterion visual proof (`S3`):** Auto-finalize the active recording segment on `review` **and** capture a downscaled per-criterion still frame on `check(criterion:)` under `evidence/<build key>/checks/`, offering **JPEG, PNG, and WebP** format choices. *(To verify before building S3: confirm native `CGImageDestination` WebP encoding availability across macOS 14+ targets vs. fallback.)*
6. **Review panel vs. Debugging panes (`S4`):** Keep the single right-drawer slot (preserving lazy-pane memory budget and stage width) with a persistent **"← Review"** breadcrumb/tab and preserved comment drafts when switching to Inspector/Network mid-review.
7. **Machine-verified non-text criteria API (`S7`):** Add an optional `criterion` parameter (and compact assertion filters) directly onto existing tools (`network`, `accessibility`, `tests`, `snapshots`, `replay`, `changes`) rather than overloading `check` with a mode switch.

---

## 6. Iteration Log

- **2026-12-01:** Initial full feature inventory (53 MCP tools, CLI, plugin, hooks, skills, workbench panes/sheets, CI Action) and 10-step SDLC plan (`S1`–`S10`) created in `docs/SDLC-PLAN.md`.
- **2026-12-01:** Settled all 7 architectural/workflow decisions: added 3rd-party spec ingestion (PRDs/ERDs/Jira via MCP provenance, local Spec Fetch Script, and human paste/attach with zero Greenroom network egress), JPEG/PNG/WebP criterion still frames, opt-in Red → Green bug repro, auto-enriched PR verdicts, subagent verifier identity, single-drawer Review breadcrumb, and direct `criterion` parameters on existing debugging/test tools.
- **2026-12-01 (S1, S2, S3):** Implemented clickable `LoopStripView` stages (`Spec`/`Code`/`Build`/`Run`/`Verify`/`Review`), `Changes` summary + open action and `Highlight` walkthrough status/replay card in `SessionPanel`, `Highlights.replay()`, `⇧⌘Y` shortcut for `Summary`, updated `README.md`, auto-finalized active agent recordings on `review`, and added per-criterion still-frame capture (`EvidenceImageFormat`: JPEG / PNG / WebP via `cwebp` with PNG fallback) with thumbnail preview, `PictureViewer`, and `Settings > Agents` picker. Verified with `swift build` and isolated `--highlight-check`, `--summary-check`, and `--review-check` (all PASS).
- **2026-12-01 (S4–S10):** Implemented Human Checkpoints UI (`CheckpointsUI.swift`, `Device > Checkpoints`, `⌘K`) and non-evicting `"Back to Review"` breadcrumb pill (visually verified and fixed top-left anchor to avoid overlapping Network drawer); 3rd-party spec provenance (`source`, `source_id`, `link`), local Spec Fetch Script (`Settings > Agents`), auto-detected/pasted/file spec attach, clickable repo spec link, and per-criterion challenge action; Red → Green bug reproduction (`phase: "repro"`, `## Reproduction` parsing, `Reproduced ✗ → Fixed ✓`); direct `criterion` machine-verified proofs on `network`, `accessibility`, `tests`, `snapshots`, `replay`, and `changes`; auto-enriched `PullVerdict.markdown` + `⌘K` action; subagent verifier identity (`X-Greenroom-Agent-Id` / `GREENROOM_AGENT_ID` / `GREENROOM_AGENT_ROLE`); and `Summary` escape taxonomy pills + `"Copy Retro for Skills"`. Visually verified `review.png`, `review-spec-file.png`, `review-back-pill.png`, `strip.png`, and `summary.png`; all checks PASS.
