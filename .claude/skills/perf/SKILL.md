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

**A spike** lasts about a second: poll `footprint PID` in a loop from launch and read the kind that jumps.
`Owned physical footprint (unmapped) (graphics)` is window and layer pictures held by the system for us.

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
```
`--claude-scale-check` is in `scripts/bundle.sh --check`, so in CI. `--perf-check` takes two minutes and a quiet Mac,
so it is run by hand before a release and after a change this skill was used for: it prints `ok` or `FAIL` a step
against the budgets at the top of `PerfCheck.swift` and ends `perf check: PASS|FAIL`. ENGINE is
`/Applications/Greenroom.app/Contents/Resources/engine` and APK the `engine-testapp.apk` beside it (or the ones
`scripts/fetch-engine.sh` put in `build/engine-cache`).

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
- When the window first shows, about 110 MB of graphics memory is held for a second, then given back: the peak
  (190 MB at launch) is that, not the heap. The same happens for a moment now and then later; `--perf-check` reads
  a step's footprint again when it is over its budget.
- No leak was found in a copy that had run for an hour.
- The made-up files of the checks were too small to show what reading real ones costs. Their transcripts are one
  line of a few hundred bytes; Claude Code's are 1.6 MB at the median and 171 MB at the largest, with lines of
  several MB. A first read of 1,400 made-up ones of that shape (1.2 GB) held 350 MB at once: the app's peak was
  455 MB, and afterwards its heap was 192 MB dirty with 72 MB in use. Now the peak is the window's 234 MB, the heap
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
