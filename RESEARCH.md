# TypeTrack — API research findings

## 0.9.1 repair checks — 2026-11-04

In an isolated **Resolve Studio 21.1.1.10 on macOS** project, marked inserts at
relative ranges `0–23`, `48–71`, and `120–167` produced absolute ranges
`86400–86424`, `86448–86472`, and `86520–86568` respectively (exclusive ends).
`SetMarkInOut` returned true and its readback matched the requested marks.

Two imports of the same generated `.setting` left one composition named
`Composition 1`, with the expected text. The MediaOut input's connected tool was
`TT_Merge`; that connection was also read successfully from Lua using
`FindMainInput(1):GetConnectedOutput():GetTool()`.

These checks support the current insertion and verification mechanism. They do
not reproduce the precise trigger of Morgan's reported 1,756-minute clip.
The 0.9.0 failure-handling defects and their repairs are documented in
`CHANGELOG.md`; regression and acceptance coverage is in `TESTING.md`.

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

## Original 21.0.4 research

The original measurements below were made **live** against
**DaVinci Resolve Studio 21.0.4.0005 on macOS**,
by driving a running instance through the external scripting bridge
(`fusionscript.so` + `DaVinciResolveScript`), building real Fusion comps, rendering
frames, and measuring the rendered pixels. Where something is an estimate rather
than a measurement, it says so.

Primary source for the API surface: the scripting README shipped with Resolve at
`/Library/Application Support/Blackmagic Design/DaVinci Resolve/Developer/Scripting/README.txt`
(1150 lines) and its `CHANGELOG.txt`.

---

## Summary of the decisive findings

| # | Question | Answer |
|---|---|---|
| 1 | Best way to put a Fusion title on the timeline | `Timeline:InsertFusionCompositionIntoTimeline()` — at the playhead, on the **destination** track, as a **ripple** edit. Lock every other track or it desyncs the whole timeline |
| 2 | Arbitrary duration? | **Yes** — `Timeline:SetMarkInOut(in, out, "video")` first; the generator fills exactly that range |
| 3 | Can `.setting` files be loaded programmatically? | **Yes** — `TimelineItem:ImportFusionComp(path)` and it **replaces in place** |
| 4 | Modify `StyledText` from Lua | Yes, but generating the whole comp as text is far more robust |
| 5 | How Character Level Styling is serialized | As a **modifier** on the `StyledText` input — and it is a dead end for this project |
| 6 | Can CLS be keyframed? | Effectively no. **Not needed** — see the Write On approach below |
| 7 | Does Text+ expose text bounds? | **No** — `tool:GetOutput()` is not callable over the scripting bridge. Metrics fitted from renders instead: advance 0.605 em, line pitch 1.42 em |
| 8 | Per-word transcript timing API in Resolve 21? | **No. None. Confirmed.** |
| 9 | Is `GetName()` the right subtitle-text accessor? | **Yes** — officially fixed for exactly this in Resolve 20.2.1 |
| 10 | Cross-platform install paths | Documented in the shipped README; reproduced in `README.md` |

---

## The core mechanism (the thing that actually had to be invented)

The brief assumed per-word colouring would need Character Level Styling. It does not,
and CLS would have been the wrong road.

**Text+ has two plain float inputs, `Start` and `End` ("Write On Start" / "Write On
End"), which clip the rendered text to a normalised range of the character stream.**

So TypeTrack stacks two identical Text+ nodes through a Merge:

```
TT_Base (whole sentence, white)  ─┐
                                  ├─ TT_Merge ─ MediaOut1
TT_Hi   (whole sentence, red,     │
         Start/End clipped to     │
         the current word)  ──────┘
```

Because both nodes have identical layout inputs, the red copy sits in perfect
register on top of the white copy, and revealing characters *n…m* of the red copy
reveals exactly one word — **including across automatic line wraps**.
`Start` and `End` are ordinary numbers, so they keyframe trivially.

### Measured proof

Rendered `SHE DID NOT LIE, STAVER SAID.` at Size 0.14, wrapped to two lines, and
measured the red-pixel span per word directly out of the PNG:

```
word 0 SHE     frac 0.0000-0.1034  line1 red=(102,194)  line1 white=(101,537)
word 1 DID     frac 0.1379-0.2414  line1 red=(216,303)  line1 white=(101,537)
word 2 NOT     frac 0.2759-0.3793  line1 red=(325,433)  line1 white=(101,537)
word 3 LIE,    frac 0.4138-0.5517  line1 red=(454,537)  line1 white=(101,537)
word 4 STAVER  frac 0.5862-0.7931  line2 red=(150,340)  line2 white=(150,489)
word 5 SAID.   frac 0.8276-1.0000  line2 red=(358,488)  line2 white=(150,489)
```

The highlight advances monotonically left→right, each span is exactly word-width,
spans never overlap, the wrap to line 2 is handled correctly, and the white span
(the full sentence) is identical in every frame. That is the required behaviour,
confirmed numerically rather than by eye.

It was then confirmed by eye too: Resolve's viewer showed the full sentence in
white with a single word in red, filling the frame.

### Animation

Keyframes are written straight into the `.setting` document as stepped
`BezierSpline` modifiers:

```lua
TT_HiStart = BezierSpline {
    SplineColor = { Red = 220, Green = 40, Blue = 40 },
    NameSet = true,
    KeyFrames = {
        [0]  = { 0.000000, Flags = { StepIn = true, StepOut = true } },
        [6]  = { 0.137931, Flags = { StepIn = true, StepOut = true } },
        ...
    }
},
```

wired in with `Start = Input { SourceOp = "TT_HiStart", Source = "Value", }`.

After `ImportFusionComp`, values read back **exactly**:

```
Hi.Start @0 = 0.0       @90 = 0.413793   @170 = 0.827586
Hi.End   @0 = 0.103448  @90 = 0.551724   @170 = 1.0
```

Fusion renames the splines to `TT_HiWriteOnStart` / `TT_HiWriteOnEnd` on import
(it names modifiers after the input they drive). Harmless.

---

## Question 8 — per-word transcript timing: there is none

Grepping the whole shipped scripting README for `transcri|word|caption|subtitle`
returns only:

* `Folder.TranscribeAudio(useSpeakerDetection)` / `MediaPoolItem.TranscribeAudio(...)` — **write-only actions.** They start a transcription. There is no corresponding getter.
* `ClearTranscription()`
* `Timeline.CreateSubtitlesFromAudio({autoCaptionSettings})` — again an action, with settings for language, preset, chars-per-line, line break and gap. No timing output.
* Subtitle track/item enumeration, which gives per-**item** start/end only.

The 21.0 Beta changelog adds `useSpeakerDetection` and various AI analysis calls —
still nothing that returns a transcript, let alone word timings.

Separately: Resolve's built-in animated-subtitle templates (including *Word
Highlight*) are **not** on disk as `.setting` files. `grep -rl 'StyledTextCLS'`
across `DaVinci Resolve.app/Contents/Resources/Fusion/` returns nothing, and
`Templates/Edit/Titles/` contains only `HTML Titles`. This corroborates the
`GetFusionCompCount() == 0` result you already found: that feature is internal and
not reachable.

**Conclusion: Option A is closed.** TypeTrack v1 uses Option B.

### Option B as implemented

Rather than splitting a whole sentence evenly (which drifts badly over 7 seconds),
TypeTrack estimates word times **inside each source subtitle item**, so every
estimate is anchored between two real, measured boundaries that are only a few
words apart. Within an item, time is distributed by weight:

```
weight(word) = character count
             + 4 if it ends in . ? !
             + 2 if it ends in , ; :
```

Worked example — three real subtitle items becoming one sentence:

```
She did      1200 -> 1206     |  item 1: 1200-1212
did          1206 -> 1212     |
not          1212 -> 1218     |  item 2: 1212-1230
lie,         1218 -> 1230     |
Staver       1230 -> 1242     |  item 3: 1230-1260
said.        1242 -> 1260     |
```

The punctuation weighting is visible: `lie,` gets 12 frames against `not`'s 6.

---

## Question 5/6 — Character Level Styling, and why it is a dead end

CLS is not an input on Text+; it is a **modifier** attached to the `StyledText`
input (Fusion registers it as `StyledTextCLS`). That means:

* it lives in the comp as a separate operator holding per-character style overrides;
* the overrides are keyed to character ranges, not to time;
* there is no per-key animation curve to drive from a script.

To animate a highlight through CLS you would need either one Text+ per word-state
(N nodes per sentence) or runtime mutation of the modifier every frame. Both are
worse than the Write On approach in every dimension — node count, file size,
render cost, and robustness. TypeTrack does not use CLS at all.

---

## Question 7 — no text-bounds API, so auto-fit is a calibrated model

`tool:GetOutput(time)` is **not callable** over the Resolve scripting bridge:

```
OUT base ERR 'NoneType' object is not callable
```

so there is no way to read a rendered `DataWindow` and binary-search the size.

Instead, auto-fit uses a metric model **fitted to real rendered output** of Open
Sans Bold uppercase. `Size` is relative to image **height**, so `em = Size ×
frameHeight`.

**Line pitch = 1.42 em.** Measured directly, twice, at different scales:

| render | em | measured line pitch | ratio |
|---|---|---|---|
| 960×540, Size 0.06 | 32.4 px | 46 px | 1.420 |
| 1920×1080, Size 0.14 | 151.2 px | 215 px | 1.422 |

**Average advance = 0.605 em.** Fitted rather than measured, because a single
glyph's advance is not what governs wrapping. A 118-character, 20-word sentence
was rendered at three sizes in a layout box 0.88 frames wide:

| Size | em | observed lines |
|---|---|---|
| 0.06 | 32.4 px | 3 |
| 0.08 | 43.2 px | 4 |
| 0.10 | 54.0 px | 6 |

Sweeping `ADVANCE_EM`, only the range **0.58 – 0.63** reproduces all three line
counts; the midpoint 0.605 is used. Unit tests assert all three.

> **v0.1.0 shipped 0.54 / 1.10 and the line pitch was simply wrong** — I derived
> it from a text block's total height rather than the distance between baselines.
> Under-estimating line height by 30% let auto-fit stack about a third more lines
> than actually fit, which is why long sentences spilled off the top and bottom of
> frame. Corrected in v0.2.0, plus a per-preset line cap so a 20-word sentence
> resolves to readable editorial type rather than a wall of small text.

It remains an **estimate**, calibrated for Open Sans Bold. Other fonts will need
their own constants. Because Text+'s own `Wrap` does the real wrapping, a wrong
estimate produces type that is a bit small or a bit large — never type that
overflows unwrapped.

---

## Questions 1 & 2 — timeline placement, and the destructive-overwrite trap

`Timeline:InsertFusionCompositionIntoTimeline()` returns a `TimelineItem`. Verified
behaviour:

**Position** — it lands at the playhead. `SetCurrentTimecode("01:00:20:00")` on a
timeline starting at frame 86400 produced a clip at frame 86640, exactly +480.

**Duration** — by default it uses the *Standard generator duration* preference
(120 frames here), and that preference is **not** exposed through
`Project:GetSetting()` (`timelineDefaultTitleDuration` and
`standardGeneratorDuration` both return empty).

**But three-point editing works.** `SetMarkInOut(720, 899, "video")` followed by the
insert produced a clip at exactly frame 720, 180 frames long. The marks are
cleared automatically afterwards. Mark frames are **relative to the timeline start
frame**. This is how TypeTrack sets each clip's duration, and it is exact.

**Track** — there is no API to read or set the destination track. Every insert goes
to whatever the Edit page's destination selector points at. Locking other tracks
does **not** redirect it: with V1 and V2 locked, the insert returned `nil` rather
than falling through to V3.

**The trap — and it is worse than it first looks.** The call really is an *insert*:
it performs a **ripple edit across every unlocked track**, including audio and
subtitles. Everything to the right of the insert point moves right by the length of
the inserted clip.

First observation, on the destination track alone:

```
before:  V1 [ (1200, len 180) ]
insert at 1260 for 60 frames
after:   V1 [ (1200, len 60), (1260, len 60), (1320, len 120) ]
```

I originally read that as an overwrite. It is not — the tail moved from 1260 to
1320. The full damage only showed up on a real timeline with audio:

```
before:  A2 [ VO 0..223 ]                     S1 [ 47, 101, 163 ]
generate one 169-frame typography clip at frame 47
after:   A2 [ VO 0..47 ], [ VO 216..392 ]     S1 [ 216, 270, 332 ]
```

The voiceover was **cut in half at the insert point and the tail pushed 169 frames
downstream**, and the subtitle track went with it. The typography then sat where the
words used to be, so nothing lined up with anything.

**Locked tracks are not rippled**, and that is the fix. TypeTrack now:

1. snapshots the lock state of every video, audio and subtitle track;
2. locks all of them except its destination video track;
3. generates;
4. restores the locks exactly as it found them, including on failure (the write
   loop runs inside a `pcall`).

Verified on a real timeline:

```
BEFORE  A2 [('VO_001', 0, 223)]   S1 [(47,54),(101,60),(163,53)]   V1 []
        locked all tracks except V1
        insert -> (47, 169)
        locks restored
AFTER   A2 [('VO_001', 0, 223)]   S1 [(47,54),(101,60),(163,53)]   V1 [(47,169)]

=== VERDICT ===  audio + subtitles unchanged: True
```

The audio is not even split any more. On top of that, TypeTrack still pre-flights:
it inserts a throwaway generator past the end of the timeline, records which track it
landed on, deletes it, and refuses to run if that track has any clip overlapping any
range it is about to write to.

Also ruled out: `TimelineItem:GetMediaPoolItem()` returns `nil` for generator items,
so the `MediaPool:AppendToTimeline({clipInfo})` route — which *does* accept an
explicit `trackIndex` and `recordFrame` — is unavailable for Fusion compositions.

---

## Question 3 — `.setting` import replaces in place

The README says `ImportFusionComp(path)` works "by creating and adding a new
composition for the item", which reads as though you would end up with two comps
and have to clean up. In practice on 21.0.4 it **replaces**:

```
comps before: ['Composition 1']
import -> Composition (0x...)
comps after:  ['Composition 1']
tools: ['MediaOut1','TT_Base','TT_Hi','TT_HiWriteOnEnd','TT_HiWriteOnStart','TT_Merge']
```

So the flow is simply: insert generator → `ImportFusionComp(generated file)`. No
comp bookkeeping needed.

The `.setting` format is a plain Lua table. A generator-comp export looks like:

```lua
Composition {
    Tools = ordered() {
        MediaOut1 = Saver { Inputs = { Index = Input { Value = "0", } }, },
        Text1 = TextPlus { Inputs = { ... } },
    },
    CustomData = { TEMPLATE_ID = "Fusion Generator" },
}
```

A minimal `{ Tools = ordered() { ... } }` document imports fine — the surrounding
`Composition { }` wrapper and the `Prefs` block are optional.

---

## Question 9 — subtitle text via `GetName()`

`Scripting/CHANGELOG.txt`, under **20.2.1 → Addressed**:

> `TimelineItem.GetName` not returning subtitle text content.

That is Blackmagic explicitly making `GetName()` the subtitle-text accessor. There
is no `GetText()`. `GetStart()`, `GetEnd()` and `GetDuration()` behave normally on
subtitle items.

---

## Question 4 — setting `StyledText` at runtime

Attribute-style assignment works from a script (`tool.StyledText = "..."`,
`tool.Size = 0.14`, `tool.Red1 = 1.0`, `tool.Start = 0.25`), and reads back through
`tool.Start[frame]`. Useful for interactive tweaking.

TypeTrack does not use it for generation. Emitting one `.setting` document per
sentence and importing it is one API call instead of ~25, is atomic, and is the
same code path whether you are generating one clip or three hundred.

---

## Write On snaps to whole characters, and it rounds UP

This one produced a real, shipped bug, so it is worth stating precisely.

Feeding a range that lands even a rounding error **above** a character boundary
loses that whole character. Measured on `XXXX XXXX XXXX ...`, highlighting
characters 10–14:

| Start value | rendered red span |
|---|---|
| `10/29` exactly | (402, 475) — correct |
| `10/29 + 0.00005` | **(420, 475)** — first letter gone |
| `9.5/29` (half-space padded) | (402, 475) — correct |

v0.1.0 emitted keyframes with `%.6f`. For a 118-character sentence, that rounding
put **11 of 20 words fractionally over their boundary**:

```
THE         char  3   exact 0.0254237288  ->  0.025424  ->  3.000032  SKIPS FIRST LETTER
BERNSTEIN   char  7   exact 0.0593220339  ->  0.059322  ->  6.999996  ok
BEARS       char 17   exact 0.1440677966  ->  0.144068  -> 17.000024  SKIPS FIRST LETTER
...
```

which is exactly the reported symptom: roughly half the words rendered with their
first letter still white, apparently at random.

**The fix is not more decimal places.** It is to stop landing on boundaries at all:
each range is padded half a character outward, into the spaces either side of the
word. Spaces render nothing, so the padding is invisible; consecutive words meet
exactly at the space midpoint, so there is no overlap and no gap; and the value is
now half a character from the nearest boundary, which no rounding rule can cross.
Keys are also emitted at `%.9f` for good measure.

---

## Things that will bite you (found the hard way)

1. **Never call `comp:Render()` from a Resolve script.** It pops a modal
   *"Render completed!"* dialog, and **the dialogs stack** — one per Render call,
   queued. That blocks the entire scripting API: `GetCurrentPage()` starts
   returning `nil`, `LoadProject()` returns `nil`, `DeleteClips()` returns `nil`,
   and every generator insert fails until a human dismisses every one of them.
   After a 16-render calibration run it took twenty clicks to unwedge Resolve.
   TypeTrack never renders. (For measurement work, prefer setting the playhead and
   screenshotting the Edit viewer — that path is non-modal.)

2. **`GetCurrentPage() == nil` means the UI is blocked or sitting on the Project
   Manager**, and every Edit-page operation will fail. Worth checking before doing
   real work.

3. **Do not call `MediaPool:AppendToTimeline()` with a Subtitle-type media pool
   item.** Importing an `.srt` via `MediaPool:ImportMedia()` succeeds and creates a
   pool item of type `Subtitle`, but appending it to a timeline **hard-crashed
   Resolve 21.0.4**. There appears to be no scripted path to create subtitle items;
   use File → Import → Subtitle in the UI.

4. **`Timeline:SetMarkInOut` frames are relative to `GetStartFrame()`**, while
   `TimelineItem:GetStart()` returns absolute frames. Mixing them up puts every
   clip one hour off.

5. **Write On indexes characters, not bytes.** Fusion in Resolve is Lua 5.1, which
   has no `utf8` library, so any accented character makes `#string` disagree with
   the character count and shifts the highlight. TypeTrack counts UTF-8 codepoints
   by hand.

---

## Reproduction

External scripting bridge on macOS:

```bash
export RESOLVE_SCRIPT_API="/Library/Application Support/Blackmagic Design/DaVinci Resolve/Developer/Scripting"
export RESOLVE_SCRIPT_LIB="/Applications/DaVinci Resolve/DaVinci Resolve.app/Contents/Libraries/Fusion/fusionscript.so"
export PYTHONPATH="$RESOLVE_SCRIPT_API/Modules/"
python3 -c "import DaVinciResolveScript as d; print(d.scriptapp('Resolve'))"
```

Requires Resolve running with a project **open in the UI** (not the Project Manager),
and Preferences → System → General → External scripting using: Local.

