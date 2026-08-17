# TypeTrack — acceptance test procedure (v0.5.0)

What is already proven live (Resolve Studio 21.0.4, macOS) is in `RESEARCH.md`:
the write-on highlight mechanism, its per-word pixel accuracy across a line wrap,
stepped keyframe round-tripping through `ImportFusionComp`, exact clip durations via
`SetMarkInOut`, the ripple-insert behaviour and that locking every other track prevents it, and the
fitted type metrics.

What has **not** been run yet is `TypeTrack.lua` itself inside Resolve against a real
subtitle track — because there is no scripted way to create subtitle items, and the
one API path that looked promising (`AppendToTimeline` with a Subtitle media pool
item) hard-crashes Resolve. So the last mile is yours. It should take ten minutes.

Work in a **duplicate** timeline for the first pass.

---

## 0. Install

Copy `TypeTrack.lua` to:

```
~/Library/Application Support/Blackmagic Design/DaVinci Resolve/Fusion/Scripts/Utility/
```

Restart Resolve. Confirm **Workspace → Scripts → Utility → TypeTrack** exists.

---

## Test 1 — the window opens and finds your subtitles

1. Open a timeline that has a subtitle track.
2. Run TypeTrack.
3. **Expect:** a window titled `TypeTrack 0.2.0`; the *Source Subtitle Track* dropdown
   lists your subtitle tracks by name.

**If it fails:** open **Workspace → Console**, switch to Lua, and re-run — errors
print there.

---

## Test 2 — grouping (no timeline changes at all)

1. Click **Preview Grouping**.
2. **Expect** something like:

```
299 subtitle items -> 74 events

  1  [ 95166- 95400   9.8s]  AND THEN WE GET A SCENE OF FUCKING KRISHNA ORDERING PIZZA.
  2  [ 95500- 95700   8.3s]  ...
```

**Check:**
- Sentences reassemble the way you'd cut them.
- Nothing exceeds your Maximum Words / Duration.
- Nothing looks absurdly long or is a single stray word.

Tune *Maximum Words*, *Maximum Duration* and *Break on Pause* and re-preview until
the grouping reads right. This is free — nothing is written.

---

## Test 3a — audio and subtitles must NOT move  ← the big one for v0.2.0

Before generating, note where your VO starts and ends, and where the subtitle
fragments sit.

Generate. Then check them again.

**Expect:** identical. Not shifted, not split. In v0.1.0 the generate pushed
everything downstream of each clip to the right by the clip's length, which is what
knocked your audio out of sync. v0.2.0 locks every track except the destination for
the duration of the run and restores the locks afterwards.

If anything moved, stop and tell me immediately.

## Test 3b — the safety pre-flight actually stops

Deliberately point the destination selector at a track that **has footage on it**, then
press **GENERATE TYPOGRAPHY**.

**Expect:**

```
STOPPED -- nothing was written to the timeline.
V1 already has a clip ("...") inside the range TypeTrack would write to, and
Resolve's generator insert OVERWRITES.
```

**Then verify your timeline is untouched.** If the guard does not fire, stop and tell
me — Resolve's insert genuinely damages clips it lands on.

---

## Test 4 — first real generation

1. Click **Add Empty Video Track**.
2. In the Edit page timeline header, **click that new track's destination selector**
   so the destination indicator points at it.
3. Press **GENERATE TYPOGRAPHY**.

**Expect:**

```
Read 299 subtitle items at 23.976 fps.
Grouped into 74 typography events.
Destination video track detected: V4
  5/74 built...
  ...
Done. 74 typography clips created on V4.
```

**Check:**
- Clips appear on the new track, named `TT ...`, coloured Orange.
- Each clip spans exactly its sentence — start on the first word, end on the last.
- The original subtitle track is unchanged.
- Your footage tracks are unchanged.

---

## Test 5 — the look

Scrub through a generated clip.

**Expect:**
- The **whole sentence** on screen, filling most of the frame, for the clip's full length.
- Exactly **one word red** at a time, **including its first letter.** In v0.1.0 about
  half the words rendered as e.g. `B`**`EARS?`** — first letter left white. That was a
  rounding bug in the keyframe values and is fixed; if you still see it anywhere, note
  which words.
- Nothing spilling off the top or bottom of frame. Long sentences will be smaller
  type — that is arithmetic, not a bug — but the whole block must sit inside frame.
- The red advancing left→right, wrapping cleanly to the next line.
- No sentence appearing and disappearing word by word — that would be a bug.

Play it at speed against the audio. The highlight should feel locked to speech,
drifting at most a beat on long fragments. If it drifts badly, tell me which
sentences and I will tighten the weighting model.

---

## Test 6 — auto fit

Find your shortest and longest generated sentences.

**Expect:** short sentences get large type, long sentences step down, and nothing
spills outside roughly the middle 88% × 78% of frame. Editorial caps at 5 lines.

Toggle **Auto Fit** off and regenerate to compare against the preset's fixed maximum.

---

## Test 7 — it's editable

Open one generated clip on the **Fusion** page.

**Expect** six nodes: `TT_Base`, `TT_Hi`, `TT_HiWriteOnStart`, `TT_HiWriteOnEnd`,
`TT_Merge`, `MediaOut1`.

Select `TT_Hi` and open the keyframe editor — you should see stepped keys on Write On
Start/End, one per word. Change `TT_Base`'s font and confirm it updates. This proves
the output is a normal, editable Fusion comp and not a black box.

---

## Test 8 — non-destructive under failure

With the destination track empty, run **GENERATE TYPOGRAPHY** and press **Esc** or
close the window partway through.

**Expect:** clips created so far remain valid and Orange; the subtitle track and all
footage tracks are untouched.

---

## What to send back

For anything that fails:

1. Which test.
2. The exact text from the status box.
3. Anything printed in **Workspace → Console** (Lua tab).
4. For look problems, a screenshot or a frame export.

Two specifics I'd particularly like to know:

- **Does the pre-flight track detection get the right track?** It works by inserting a
  throwaway generator past the end of the timeline and seeing where it lands. On a
  long timeline with many tracks that is the likeliest thing to misbehave.
- **How far does word timing drift** on your longest sentences? That tells me whether
  the weighting model needs work or whether v1.1 should go straight to a Whisper
  sidecar.

---

## Housekeeping on your Mac

The scratch project **`TYPETRACK_SCRATCH`** in your Resolve database is mine — delete
it whenever. Your `Timeline 2` inside it has been restored to exactly the state you
left it in: VO intact as one clip, subtitles at their original positions, no
typography clips.

Resolve crashed once during research — the cause is documented in `RESEARCH.md`
(calling `AppendToTimeline` with a Subtitle media pool item, which TypeTrack never
does). There may be a macOS crash-report dialog waiting behind other windows.
