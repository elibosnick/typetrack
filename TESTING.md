# TypeTrack — validation and acceptance checks (v0.9.2)

## 0.9.2 validation — 2026-12-06

386 original assertions and 328 timeline assertions pass. The new regressions
produce 13 failed assertions against 0.9.1, including the exact error wording in
Morgan's screenshots under simulated combined-clear refusal and false returns.

In Resolve Studio 21.2.1.7 on macOS, the actual Generate button completed an
In/Out run and a second Whole timeline run with the same window left open.
The first test output was removed before the second run. Each created a
134-frame composition. Audio/subtitle timings, timeline end, both original
In/Out pairs, and all track locks were preserved. Exported output was inspected.

The original 0.9.1 button also succeeds in this local test project. Morgan's exact
Resolve build/project failure has NOT been reproduced; this is a verified repair
of the implicated compatibility paths, awaiting confirmation in his project.

## Previous validation scope

The original typography, highlight, and fitting measurements were made in Resolve
Studio 21.0.4 on macOS. They are recorded in `RESEARCH.md`.

For 0.9.1, ordinary marked inserts and repeated Fusion imports were checked in an
isolated Resolve Studio **21.1.1.10** project on macOS. Relative In/Out marks created
clips at the requested absolute positions with the requested durations. Importing
again replaced the existing composition; the imported MediaOut connection could
be inspected from Lua.

Offline tests exercise the shipping Lua functions with simulated Resolve
responses. Those tests can establish that TypeTrack handles a refused deletion,
wrong clip length, or failed import safely; they do not establish that a particular
Resolve build produced Morgan's original failure. The precise trigger of the
reported 1,756-minute clip has not been reproduced.

## Completed validation — 2026-11-04

- Offline: 386 original assertions and 274 timeline regression assertions passed.
- Live Resolve Studio 21.1.1.10, macOS: 12 consecutive generate/delete/regenerate
  cycles using the same loaded generation function and one timeline with real
  auto-generated subtitles. Each run made three verified clips at exclusive
  ranges 86400–86453, 86453–86492, and 86492–86534. Timeline end stayed 86543.
- Audio and subtitle boundaries were unchanged; original video/audio In/Out
  marks and all track locks were restored. Occupied-destination refusal also
  preserved the existing clip and settings without a leftover probe.
- Earlier single-clip runs rendered visible text, advancing highlights, and
  quote/attribution output; exported frames were inspected visually.
- The repeated test called the production generation function directly in the
  same Lua session. Native window refresh interactions, Windows/Linux, and
  Morgan's original project were not exercised.

## Offline checks

Run the pure-logic suite from the repository root:

```bash
lua5.1 tests/run_tests.lua TypeTrack.lua
lua5.1 tests/timeline_regressions.lua TypeTrack.lua
```

The first suite covers grouping, word timing, text fitting, and generated Fusion
document syntax. The second models timeline insertion and ripple behavior, parses
the actual generated composition into a simulated node graph, and injects API
failures. Neither substitutes for the live timeline checks below.

On a Mac with Resolve in its standard installation location, the included helper
can use Resolve's LuaJIT library without launching the application:

```bash
python3 tests/run_with_luajit.py run_tests.lua
python3 tests/run_with_luajit.py timeline_regressions.lua
```

## Repeat-generation acceptance test

Use a duplicate or disposable timeline with real footage/audio and subtitles.
Start at a nonzero timeline timecode, such as `01:00:00:00`.

1. Open TypeTrack and confirm its title shows **0.9.1**. Select an empty destination
   video track and choose a short subtitle passage.
2. Note the source clip and subtitle positions, the timeline end, In/Out points,
   and track locks. Generate typography.
3. Confirm every output begins and ends with its sentence. Scrub the whole clip:
   text should be visible, and the highlighted word should advance. Check the
   Fusion page for the expected Text+ nodes and connected MediaOut.
4. Confirm source positions, In/Out points, and track locks are unchanged. The
   timeline should contain no distant temporary generator. If **Hide source
   subtitles** is checked, the source subtitle track should be disabled.
5. Leave the TypeTrack window open. Remove only the generated typography, replace
   the source passage, regenerate its subtitles, and generate again.
6. Repeat at least ten times. Confirm settings remain selected, each run uses the
   current subtitle text, and the timeline end does not creep out after cleanup.
7. With the same window still open, switch to another timeline and verify its
   source-track choices before generating. Use **Refresh**, or let Preview or
   Generate refresh automatically. If the changed list has multiple subtitle
   tracks, verify the selection and click again. Confirm style settings persist.

A new timeline should not be required for every shot. Previously generated clips
must still be removed or a different empty destination selected before writing
into the same range.

## Destination-track protection

Try each case in a disposable timeline:

* A destination clip overlaps the requested typography range.
* A destination clip sits later than all requested typography ranges.
* A destination clip ends before the first requested typography range.

All three cases must stop without moving the existing clips: the destination
must be completely empty at the start of a run. In every case, any temporary
destination probe must be removed and the original In/Out points and locks restored.

## Timing validation

Check a zero-length or reversed subtitle, overlapping subtitle items, and one
subtitle that exceeds **Maximum Duration**. Generation must stop before inserting
anything and explain which timing needs attention. A single long subtitle must
not bypass the duration setting simply because there is no second fragment.

For a deliberately long but valid caption, split it or raise Maximum Duration
(up to 60 seconds). Do not use a multi-hour subtitle to test the live insert path;
that case belongs in the simulated regression suite.

## Failure reporting and cleanup

In the simulated regression tests, make Resolve reject mark-setting, return the
wrong clip range, fail an import, refuse a deletion, or fail a lock restoration.
Check both the result and the resulting timeline state:

* The first failed operation stops generation.
* Temporary and failed clips are removed when the API permits deletion.
* Earlier completed output is retained and counted accurately.
* Restoration attempts run even when a different cleanup operation fails.
* A remaining clip or unrestored setting is reported, never described as a clean
  success or as “nothing was written.”

Do not force-close Resolve to test cleanup. A script cannot guarantee recovery
from application termination.

## What to report

Include the exact TypeTrack status text, Resolve version and OS, source-track and
range settings, whether the window was already open, and whether the timeline was
being reused. For bad output, include the actual clip start, end and duration plus
a screenshot of its Fusion node graph. See `BUGS.md`.
