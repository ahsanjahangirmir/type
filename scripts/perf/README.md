# Type Performance Measurement Harness (`scripts/perf`)

An out-of-tree live performance harness for measuring Type in a real Release window at 120 Hz without modifying the shipped app (`Type/`, `TypeTests/`, `Type.xcodeproj/`) or touching the user's library, preferences, or installed `/Applications/Type.app`.

## Safety Invariants (Enforced Fail-Closed)

Every script and `PerfDriver.swift` itself refuses to run if any safety rule is violated:

- **Isolated bundle ID:** always `com.ajm.type.perf.<name>`, with `CFBundleDocumentTypes` stripped from `Info.plist`. Refuses `com.ajm.type` and `/Applications/Type.app`.
- **Explicit scratch library:** `-libraryPath <scratch>` is ALWAYS passed on the command line, and both `run-live.sh` and `PerfDriver.swift` refuse missing `-libraryPath` or any path resolving under `~/Documents` (including symlinks). A library holding a symlink that leads out of it is refused too.
- **Guards on every launch:** the perf binary checks all of this on each launch and exits 2, even with no arguments at all.
- **Contained page and notebook names:** absolute paths, `..`, and links that escape the library are refused.
- **Clean exit:** on success, failure, Ctrl-C or TERM, `run-live.sh` stops only the app it started and removes its library copy, preferences and LaunchServices entry.
- **Non-intrusive window:** opacity (`-TypePerfAlpha` / `LIVE_ALPHA`) defaults to `0.02` and is refused above `0.05`. The window sets `ignoresMouseEvents = true`, runs as an accessory app, overrides `canBecomeKey`/`canBecomeMain` to `false`, and never steals system focus.
- **No checkout mutation:** `build-perf-app.sh` copies or exports the target source into `/tmp/type-perf-build/<name>` and builds into `/tmp/type-perf-dd/<name>` (never `build/` or `build-release/`).
- **Serialized timing:** `lock.py` takes a shared lock for builds and an exclusive lock for timed runs so timings never overlap builds or other timings.

## Quick Start

### 1. Build an isolated perf app

Build from the current checkout (or specify `--source <worktree>` or `--ref <git-ref>`):

```zsh
APP=$(scripts/perf/build-perf-app.sh baseline)
# Or build a specific git commit/ref:
APP=$(scripts/perf/build-perf-app.sh main --ref 2a0ec870)
```

### 2. Generate a synthetic (or scaled) scratch library

Generate a self-contained synthetic library with zero private data (`Small`, `Large` with 219 / 1,000 / 5,000 pages, and `Extra` containing a 200 KB page):

```zsh
python3 scripts/perf/mklib.py --dst /tmp/type-perf-libs/synth-219 --count 219
python3 scripts/perf/mklib.py --dst /tmp/type-perf-libs/synth-1000 --count 1000
python3 scripts/perf/mklib.py --dst /tmp/type-perf-libs/synth-5000 --count 5000
```

Or scale an existing read-only scratch library copy (never `~/Documents/Type`):

```zsh
python3 scripts/perf/mklib.py --source /tmp/my-scratch-lib --notebook Large --dst /tmp/type-perf-libs/scaled-1000 --count 1000
```

### 3. Run a benchmark suite

```zsh
scripts/perf/run-live.sh \
  /tmp/type-perf-libs/synth-219 \
  scripts/perf/benchmarks/review-suite.json \
  /tmp/type-perf-out/baseline-219.json \
  --app "$APP"
```

Available benchmarks in `scripts/perf/benchmarks/`:

- `review-suite.json` — Full performance target check: notebook list toggle (Symptom A), sidebar drag/drop reorder (Symptom B), opening pages, holding Down arrow at 30/s, tag filter, flicking sidebar, and typing on typical + 200 KB pages.
- `ab.json` — Detailed Symptom A & B comparisons across small and large notebooks (top, scrolled, and autoscroll).
- `everyday.json` — Opening pages, toggling sidebar, hover, right-click menu, tag filter, and dropping onto a notebook.
- `smoke.json` — Fast smoke run covering all major actions in ~20 seconds.

To run the same generic scripts against a local scratch copy with custom notebook/page names and optional cloned prefs:

```zsh
scripts/perf/run-live.sh \
  /tmp/my-scratch-lib \
  scripts/perf/benchmarks/review-suite.json \
  /tmp/type-perf-out/custom.json \
  --app "$APP" \
  --prefs /tmp/my-scratch-prefs.plist \
  --small "My Small Notebook" \
  --large "My Large Notebook" \
  --extra "My Extra Notebook" \
  --page-large "My Large Notebook/Sample.md"
```

### 4. Read the output table

`run-live.sh` prints a summary via `table.py` (or re-print any saved JSON with `python3 scripts/perf/table.py <out.json>`):

- **Header:** confirms `visible=True`, `frontmost=False`, `covered=0`, `done=True`, refresh rate (`120.0 Hz`), and window frame. `table.py` (and so `run-live.sh`) exits non-zero when the run did not finish, was covered, or has hidden samples; `--allow-incomplete` prints such a file for debugging.
- **first p50 / p95 / max:** time in ms from the action (or due key event) until the first Core Animation commit (or first presentation-layer movement for `motion` actions).
- **first 300 ms %** (`motion` actions): share of 120 Hz refreshes showing visible movement in the first 300 ms after motion begins (the primary smoothness metric for notebook list toggle).
- **frames delivered/expected %** (`motion` actions): refreshes showing visible movement across the whole animation (primary metric for drag reorder).
- **busy p50 / p95:** main-thread busy time per action in ms (excluding the driver's own measurement overhead).
- **long p50 / max:** longest uninterrupted main-thread block in ms (> 8.3 ms drops a 120 Hz frame; > 100 ms is a hitch).
- **drop / hitch:** dropped display-link frames and cumulative hitch time in ms.

### 5. Run the safety guard tests

```zsh
python3 -m unittest -v scripts/perf/test_perf_guards.py
```

Pass `PERF_TEST_APP="$APP"` to also verify the compiled perf binary's in-process Swift safety guards fail closed with exit code 2.

### 6. Clean up LaunchServices and preferences

When finished measuring, unregister the perf app, delete its `com.ajm.type.perf.<name>` preferences domain, and remove its `/tmp` build/DerivedData directories:

```zsh
scripts/perf/cleanup-perf.sh baseline "$APP"
```
