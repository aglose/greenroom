---
name: perf
description: Measure what Greenroom itself costs in processor time and memory, find what is responsible, and hold a fix to a number. Use when the owner says the app is slow, hot, heavy or leaking, before and after any change to code that runs on a timer or at a file-system event, and when asked to profile, sample or check Greenroom's memory or CPU.
---

# Greenroom's own cost

Greenroom sits open all day beside working agents, so what it uses while nothing is asked of it is felt all day.
Measure first, change second, measure again with the same command: a guess is not a finding. Every tool here is
already on the Mac (`/usr/bin`, Xcode); install nothing.

Rules:
- A copy of the app that is running is the owner's. Reading it (`footprint`, `heap`, `leaks`, `sample`) pauses it for
  a moment and is fine; never quit, relaunch or attach a debugger to it for a measurement.
- A check that opens a window or a simulator runs with `--background --agent-check` and `GREENROOM_STATE` set to an
  empty folder, never on the owner's state (only `--agent-check` makes `GREENROOM_STATE` count).
- Report the figure with its command and build (debug or release), and say what was not measured.

## 1. What is running
```bash
ps -axo pid,rss,etime,time,command | grep '[G]reenroom.app/Contents/MacOS/Greenroom$\|[G]reenroom Debug.app/Contents/MacOS/Greenroom$'
```
`time` over `etime` is the average share of a core since launch. The `--mcp` rows are agents' helpers: leave them.

## 2. Processor: which code
```bash
top -l 4 -s 5 -pid PID -stats pid,cpu,time      # is it steady, or in bursts?
sample PID 22 1 -file OUT.txt                   # 22 s at 1 ms: long enough to hold a burst
grep -n '(in Greenroom)' OUT.txt | head -40     # our frames, with their sample counts (one count = 1 ms)
```
The counts beside a frame are milliseconds in it and everything it called. Look for our function whose count is
most of its parent's: that is the one to read. Work that follows a file-system event or a timer is the usual
finding: ask how it grows with the number of sessions, transcripts, worktrees and rows (a quadratic join of
1,271 transcripts was a second of processor time at every write Claude Code made).

## 3. Memory: how much, and of what
```bash
footprint PID | head -14            # the total, and by kind: MALLOC_* is our heap, the rest is pictures and the system
heap PID -sortBySize | head -40     # the heap by class; "Physical footprint (peak)" near the top is the most it ever took
heap PID -sortBySize | grep ' Greenroom$'   # our own classes: a count that only grows is a leak or a cache with no bound
leaks PID | grep -E 'leaks for|ROOT'        # unreachable memory only: still-referenced growth does not show here
```
Take `heap` twice, some minutes of use apart, and compare counts. A footprint well above the heap's live bytes means
spikes left pages behind: find the spike, do not chase the heap.

**Who allocated it** needs a launch of our own build with allocation stacks recorded:
```bash
MallocStackLogging=lite GREENROOM_STATE=EMPTY GREENROOM_ENGINE=ENGINE \
  .build/debug/Greenroom --background --agent-check --perf-check DIR APK &
malloc_history PID -allBySize > OUT.txt      # every live allocation with its stack, largest first
```
Leave out stacks whose single allocation is above 32 KB when ranking the heap: those are reserved address space,
not memory in use. Rank the rest by the innermost `(Greenroom)` frame.

**A spike** lasts about a second, which `footprint PID` in a loop mostly misses: read it inside the process, twenty
times a second (`Surfaces.Watch` in SurfaceCheck.swift keeps the most it was). `Owned physical footprint (unmapped)
(graphics)` is memory of the graphics card's counted against us, and `Surfaces.graphicsMB()` the same figure from
inside. It is not the window's pictures: on macOS 26 nearly all of it is what the system takes to draw a slider
or a switch ("What is known", below). `footprint -v PID | grep unmapped` lists its regions, in pages of 16 KB.

**What was held at the most**, and who made it, needs every allocation recorded, not only the live ones:
```bash
MallocStackLogging=full MallocStackLoggingNoCompact=1 .build/debug/Greenroom ... &
malloc_history PID -callTree -highWaterMark > OUT.txt   # what was allocated at the peak, by stack
```
Its first lines also give the bytes allocated in all ("Cumulative total"): a read that keeps 4 MB and allocated
1 GB on the way leaves the heap's pages dirty behind it. In `vmmap -summary PID`, the malloc zone's `FRAG SIZE` is
that: dirty and holding nothing.

## 4. A recording, when a sample is not enough
```bash
xcrun xctrace record --template 'Time Profiler' --attach PID --time-limit 30s --output OUT.trace
xcrun xctrace export --input OUT.trace --toc        # what the recording holds
open OUT.trace                                      # Instruments, for the owner to look at
```
Other templates: `Allocations`, `Leaks`, `Swift Concurrency`, `Power Profiler` (`xcrun xctrace list templates`).
The app marks its own stretches of work (`Signpost`, Sources/Greenroom/Signposts.swift): the Points of Interest row
shows "Claude sessions read", "T3 sessions read", "Sidebar scan", "Program run" (with `git status` and the like),
"Map layout", "Map picture" and "Map snapshots load" as bars on the timeline. Mark a new stretch the same way when
you add work that runs often or long; a name is a fixed word, never a path or a title.

## 5. The checks that hold a number
```bash
.build/debug/Greenroom --claude-scale-check     # the join and a re-read of 1,200 transcripts: seconds, no window
GREENROOM_STATE=EMPTY GREENROOM_ENGINE=ENGINE .build/debug/Greenroom --background --agent-check --perf-check DIR APK
GREENROOM_STATE=EMPTY GREENROOM_ENGINE=ENGINE .build/debug/Greenroom --background --agent-check --surface-check DIR
```
`--claude-scale-check` is in `scripts/bundle.sh --check`, so in CI. `--perf-check` takes two minutes and a quiet Mac,
so it is run by hand before a release and after a change this skill was used for: it prints `ok` or `FAIL` a step
against the budgets at the top of `PerfCheck.swift` and ends `perf check: PASS|FAIL`. ENGINE is
`/Applications/Greenroom.app/Contents/Resources/engine` and APK the `engine-testapp.apk` beside it (or the ones
`scripts/fetch-engine.sh` put in `build/engine-cache`).

`--surface-check` takes a minute and holds the window's graphics memory: at its first picture, and when the screens
change after each thing that has a slider or a switch was opened and closed. It makes those states itself (it says
the screens changed, and proves with a hidden slider of its own that saying so is answered), so the answer does not
depend on what else is on the screen; it reads the window in front and ordered out as well, and a bare window of
the same size beside it. DIR gets `layers.txt`, every layer that holds a picture of its own or is drawn apart, and
a still of each state. `--perf-check` reads each step's footprint without graphics memory, and holds that apart.

A fix for a cost that grows with a number gets a check of that growth beside it (four times the input, about four
times the time), not only a faster figure: the figure passes on a small Mac's small state and the growth does not.

## What is known (2026-11-30, debug build, this Mac)
- Idle with one device and every pane in turn: 0.3% to 1.0% of a core. Footprint 47 MB with the window up, 58 MB
  with a device, 90 MB once every pane has been opened (a pane stays built).
- A Claude session writing beside 1,200 transcripts: 0.4% to 1.2% of a core. It was 3.4% while every read listed
  300 folders and asked 1,230 files their time, and 22% with the join that looked at every group for every record.
  A read that follows the watcher's events asks only the files they name; everything is read again every 5 minutes.
- The right-hand panes and the full-stage sheets are built when first shown. Built with the window they were four
  fifths of its 11,700 layout constraints, and laying them all out at once was 37 MB of Auto Layout's own tables:
  the window was up at 99 MB. A pane's first opening costs 26 to 116 ms.
- Graphics memory is not the window's pictures, and not held while the window is visible. A bare window of the
  workbench's size has 0 to 3 MB of it, and so has the workbench when still: in front, covered or ordered out. The
  104 to 116 MB that came and went is what macOS 26 takes to draw the knob of one slider or one switch, AppKit's
  or SwiftUI's: regions of 4 MB, the same total whatever the size of the control or of the window, for about 1.2 s.
  macOS draws each when it first shows, and all of them again whenever the system says the screens or the power
  changed, which on this Mac, with other apps starting and quitting, was every few seconds; a hidden one and one
  in a closed window as well, one in no window not. A segmented control, a pop-up button, a checkbox, a search
  field, a table or a spinner costs none of it. A window opened with `--background` is drawn like any other, with
  the screen locked too.
- So a slider or a switch is in the window only while it shows (`WhileShown`), and Settings and Feedback drop what
  they show when closed. Before that, four sliders in panes nobody had opened were 116 MB at the first picture and
  108 to 185 MB at every such change; built when first shown, they were the same again once their pane had been
  opened and closed. Now 0 to 3 MB at each, and about 110 MB for a second when one comes on screen and at each
  change while it is there, which is the system's price for the control.
- The layers that hold a picture of their own are 19 MB of pixels at 1440x900 on a 2x display, 15.5 MB of them the
  stage's drop target, which overrides `draw(_:)`. It draws nothing unless a file is dragged over it, and a
  picture nothing was drawn into is not memory in use: a view like it in a bare window is 0.1 MB.
- No leak was found in a copy that had run for an hour.
- The inspector open (`--inspector-perf-check`, 2026-12-01): on a still screen 1 engine command in 10 s and 0.3% of a
  core; on a View screen of 469 nodes scrolling at 120 fps, the app 118.9 to 119.1 fps on the Accessibility layer
  (120.0 closed: each `nodes tree all` walk is a frame or so of the app's main thread, asked about once a second
  from its cost) and 120.0 on Views; Greenroom 4% to 6% of a core, its main thread at most 0.8 ms at a time.
  The flat list it replaced held the main thread up to 139 ms (a whole table reloaded every 1.5 s) and took 16%.
- The Compose layer (`ui tree`, apksim 0.77.0 built from main, 2026-12-02, load average 6 to 9): the test app at
  120.0 fps on every step, its Shader tab and its 1,048-node `inspect?spin=1&tick=1` screen, names and counts on too;
  a still screen asked `ui tree since=` once a second, answered "unchanged" without the app (0 frames, 0 trees).
  Greenroom 5 to 6 points of a core more than closed on the 1,048-node screen, read every 2 s: a reading there took
  up to 94 ms of its queue in a debug build under load, 16 to 25 ms alone (`--inspector-check` with
  `GREENROOM_UI_SAMPLE`). Half of it had been the control channel searching each 600 KB answer for its end from the
  start at every read: fixed in `ControlChannel.readLoop`.
- `SimulatorView.updateChips()` gave its chips their images in every layout, which asked for another: the view laid
  itself out without end, 30% to 90% of a core with a still screen. Measured by the check above.
- The made-up files of the checks were too small to show what reading real ones costs. Their transcripts are one
  line of a few hundred bytes; Claude Code's are 1.6 MB at the median and 171 MB at the largest, with lines of
  several MB. A first read of 1,400 made-up ones of that shape (1.2 GB) held 350 MB at once: the app's peak was
  455 MB, and afterwards its heap was 192 MB dirty with 72 MB in use. Now the peak is 234 MB (about 110 MB of it the sliders then still in panes nobody had opened, drawn once at launch; see below), the heap
  94 MB dirty, and the read takes 0.7 to 1.1 s where it took 1.5 to 2.5. Measure a reader on files of the size the
  real ones are, made up (`ClaudeLargeCheck.swift` writes some).
- The cause was not what was read (64 KB and 32 KB of each file) but when it was given back. What Foundation makes
  (`FileHandle`'s `Data`, `JSONSerialization`'s objects) is autoreleased, and a `DispatchQueue` gives that back only
  when its block ends: a loop over files, programs' answers or pieces of a file inside one block holds every turn's
  until the last. Such a loop has an `autoreleasepool` around each turn. It was the same in the T3 Code reader (24
  answers of 3 MB: 200 MB, now 20) and in the hash of an APK (200 MB for a 200 MB file, now 5).
- Of a transcript longer than 64 KB, 36 KB is read: 4 KB for the first line (more only when it does not end
  there) and the last 32 KB. `--claude-scale-check` holds a 50 MB one to 40,000 bytes and a read of 400 to 16 MB
  held when it ends; both fail on the reader as it was.
- A heap far more dirty than in use after launch is this: a spike that was freed. `malloc_zone_pressure_relief(nil, 0)`
  after the read gave back nothing, before the fix or after (0 bytes, twice): pages in a region that still holds
  something stay dirty. Lower the peak; there is nothing to call afterwards.
