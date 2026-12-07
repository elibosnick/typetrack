# TypeTrack 0.9.2 — In/Out compatibility repair

Morgan's screenshots show subtitle reading and grouping succeeding, followed by
failure while clearing or setting timeline In/Out points. Version 0.9.1 used one
strict Boolean check for both operations, obscuring which step failed.

This repair checks the actual marks after each operation. Already-clear marks
need no clearing call. If the combined clear leaves marks, TypeTrack tries video
and audio separately and checks both again. A false return after a successful
operation no longer creates a false failure. A true return with incorrect marks
never permits insertion. Restoration uses the same checks, and errors distinguish
clearing, setting, unreadable state, and incomplete restoration.

## Verification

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

## Morgan's next test

Replace TypeTrack.lua using the included installation guide. Close any open
TypeTrack window and launch it again; the title must say 0.9.2. Use an empty
destination video track and try the same passage that failed, preferably in a
duplicate timeline. If it stops, send the complete new status log and the exact
Resolve version from About DaVinci Resolve. The new log distinguishes actual
remaining marks from a rejected setting operation.
