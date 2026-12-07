# Changelog

## 0.9.2 — 2026-12-06

Morgan's screenshots show subtitle reading and grouping succeeding, followed by
failure while clearing or setting timeline In/Out points. Version 0.9.1 used one
strict Boolean check for both operations, obscuring which step failed.

This repair checks the actual marks after each operation. Already-clear marks
need no clearing call. If the combined clear leaves marks, TypeTrack tries video
and audio separately and checks both again. A false return after a successful
operation no longer creates a false failure. A true return with incorrect marks
never permits insertion. Restoration uses the same checks, and errors distinguish
clearing, setting, unreadable state, and incomplete restoration.

### Verification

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

### Morgan's next test

Replace TypeTrack.lua using the included installation guide. Close any open
TypeTrack window and launch it again; the title must say 0.9.2. Use an empty
destination video track and try the same passage that failed, preferably in a
duplicate timeline. If it stops, send the complete new status log and the exact
Resolve version from About DaVinci Resolve. The new log distinguishes actual
remaining marks from a rejected setting operation.


## 0.9.1 — 2026-11-04

### Fixed: repeated generation could leave blank clips and a stretched timeline

Morgan reported that reusing one timeline with the TypeTrack window left open
could produce an enormous Fusion clip, no visible typography, and apparently
invisible content far beyond the edit. Creating a fresh timeline worked around it.

Morgan, you timeline goblin, a 1,756-minute title is not a lower third. It is a
hostage situation.

The review found several real holes in the old writer:

* The destination-track probe created a blank Fusion clip beyond the timeline's
  end, then ignored whether deleting it actually worked. A failed delete could
  leave that clip behind, and the next probe would start beyond the new end.
* Both probe and output trusted the requested In/Out points without checking
  whether Resolve accepted them or whether the new clip had the right position
  and duration.
* A failed typography import left its empty Fusion clip on the timeline.
  Verification checked only a text node and the first 40 characters; it did not
  check the output connection.
* Early preflight exits could clear the editor's In/Out points without restoring
  them. Some failures still printed “nothing was written,” which was not true.
* The destination check protected overlapping clips but missed later clips that
  a ripple insert could push out of place.

Morgan, you bargain-bin timeline exorcist, “delete all to end” was a useful clue.
It should not have been part of your job description.

The repair checks mark-setting and inserted clip geometry, verifies the imported
text and its path to MediaOut, and verifies cleanup of temporary or failed output.
It stops on a failure and reports any cleanup problem instead of quietly carrying
on. Mark and lock restoration also covers preflight failures. Occupied video
tracks, audio and subtitles are protected before the probe; the destination must
be completely empty. That protects existing clips even if an insert ignores its
requested position.

Subtitle timing is validated before timeline writes, including individual items
that previously slipped past the group-duration limit. Source-track choices are
refreshed for a window that remains open across timeline changes.

If only an In or an Out point is set, generation asks for a complete pair or clear
marks before proceeding; it cannot reliably restore a single mark. A subtitle
longer than Maximum Duration must be split or the setting raised (up to 60 seconds).

**What this establishes:** these failure paths were present in TypeTrack 0.9.0.
They fit the reported symptoms. They do **not** establish the precise cause of
Morgan's 1,756-minute clip, or prove that Resolve 21.1.1 introduced an API regression.
Ordinary marked inserts and Fusion imports were checked in Resolve Studio
21.1.1.10 on macOS and behaved correctly. The final repair also passed 12
consecutive three-clip generations in one timeline, with source timing, marks,
locks, and timeline length preserved, plus 660 offline assertions. See
`TESTING.md` for the exact scope and remaining limitations.

The workflow was reasonable. The missing checks were our bugs. Morgan remains a
one-man quality-assurance department staffed entirely by a gremlin.

## 0.9.0

### Added: Range — typeset only part of the timeline

The actual workflow is: find the passage where someone reads the quote you
want, and typeset *that*, not the whole show. New **Range** dropdown, directly
under Source Subtitle Track:

| | |
|---|---|
| `Whole timeline` | default, unchanged behaviour |
| `Between In/Out points` | mark the passage with **I** and **O**, then generate |
| `Current clip under playhead` | park on the clip of the quote being read |

Both *Preview Grouping* and *Generate* honour it, and report what they found:

```
Range: In/Out points, frames 86520-86660 -- 12 subtitle items in range.
```

If the range is empty, or no In/Out is set, it stops and says so rather than
quietly doing the whole timeline.

**Overlapping items are kept, not just fully-contained ones.** A caption
fragment straddling the In point belongs to the sentence you are pointing at,
and dropping it would chop the quote — which is the exact failure this feature
exists to prevent.

Measured against Resolve 21.0.4 rather than assumed: `GetMarkInOut()` returns
`{video = {in = , out = }, audio = {...}}` with frames **relative to the
timeline start** and an **inclusive** `out`, while subtitle item frames are
absolute. That conversion is pinned by a test.

### Fixed: generating no longer wipes your In/Out points

TypeTrack drives In/Out itself to give each generator an exact duration, and
was clearing them on the way out — which, with the new Range mode, would have
destroyed the very marks that said what to typeset. Marks are now snapshotted
before the run and restored afterwards, video and audio, including when a run
fails partway.

## 0.8.0

### Added: TypeTrack now tells you which limit chopped a sentence

A quote arriving as two screens instead of one looks like a grouping bug. It
almost never is — it is one of the three safety valves set low, and until now
nothing said so. *Maximum Characters* nudged from 220 to 99 splits a
118-character quote in half, silently.

Both **Preview Grouping** and **GENERATE TYPOGRAPHY** now report it:

```
NOTE: 1 sentence was split by Maximum Characters (currently 99, default 220)
-- not by punctuation or a pause. Raise it to keep whole quotes on one screen.
```

Each split records which of the three limits fired, so the message names the
right one and quotes both your value and the default. A clean run says nothing.

### Added: Reset Limits

One button, next to *Add Empty Video Track*. Puts Maximum Words / Characters /
Duration / Break on Pause back to 32 / 220 / 15s / 0.7s. A mouse wheel over a
SpinBox changes it without a click, which is an easy way to lose a setting
without noticing.

## 0.7.1

### Fixed: the Background node rendered pure black — `Type` is a string, not a number

The real bug, found by rendering rather than reading. The Fusion Background
tool's `Type` input is a **string enum** — `"Solid"`, `"Horizontal"`,
`"Vertical"`, `"FourCorner"` … — and v0.6.0/v0.7.0 wrote:

```lua
Type = Input { Value = 0, },
```

Fusion accepts that document without complaint, reports the input back as
`0.0`, wires the node into the comp correctly — and renders **pure black**.
Everything I could inspect looked right, which is why this survived two
releases of "the background isn't working".

How it was finally pinned down, on the real timeline:

1. Grabbed a still of the actual program output and sampled it — `Cream (94%)`
   was rendering at RGB 0/0/0, so the palette was not the problem.
2. Rewired `MediaOut1` straight to `TT_BG`, bypassing the merge. Still black —
   so the Background tool itself was producing nothing.
3. Added a default `comp:AddTool("Background")` beside it and diffed every
   input. One line differed:

   | | `Type` |
   |---|---|
   | `TT_BG` | `0.0` |
   | fresh Background | `Solid` |

4. `bg:SetInput("Type", "Solid")` on the live node, re-grabbed the still —
   RGB 243/239/227. Cream.

Now written as `Type = Input { Value = "Solid", }`. Two tests pin it: one for
the exact string, and a general one asserting every `Input { Value = ... }`
TypeTrack emits is a number, a `{ }` pair or a quoted string — nothing else
round-trips through Fusion's parser.

The palette and label changes from 0.7.0 stand; they were a real improvement,
just not the fix.

## 0.7.0

### Fixed: the Background control looked dead because Charcoal was black

v0.6.0's `Charcoal` was `0.11` — **28/255**. Against black, that is not a dark
grey, it is black. Picking the darkest option on a timeline that was already
black produced no visible change, so the control read as broken for the second
release running.

Reading the comp Resolve actually generated confirmed the node was there and
correct: `TT_BG` = Background, RGB `0.11 / 0.11 / 0.12`, alpha 1, 1920×1080,
merged under the type via `TT_BGMerge`, with `MediaOut1` reading from it. The
mechanism was fine. The palette was useless.

The steps are now far enough apart to be unmistakable, and the brightness is in
the label so there is nothing to wonder about:

| | luminance | on screen |
|---|---|---|
| Black | 0.00 | 0 |
| Charcoal (18%) | 0.18 | 46 |
| Slate (40%) | 0.39 | 100 |
| Cream (94%) | 0.94 | 240 |
| White | 1.00 | 255 |

A test now asserts every step from Black to Cream separates by at least 0.15
luminance, and that Charcoal specifically lands above 40/255.

### Added: hex colour override

A new field under the dropdown. Type `1E3A5F` (or `#1E3A5F`) and that is the
background, whatever the dropdown says; junk falls back to the dropdown. Any
colour is now reachable, and it doubles as the fastest way to prove the control
is live — type `FF0000` and the frame goes red.

### Changed: the status box states exactly what it wrote

```
Look: None, background Charcoal (18%) = RGB 0.180/0.180/0.190, written as the
TT_BG node. The clip is opaque and covers anything below it.
```

Select `TT_BG` on the Fusion page to check or change it by hand.

## 0.6.0

### Fixed: four of the seven Looks appeared to do nothing

v0.5.0 diagnosed this correctly and then only half-fixed it. Drop Shadow,
Outline, Background Box and Box + Shadow are all built from black elements. A
black box drawn over black is not a broken box — it is a missing backdrop. The
v0.5.0 answer was to add two Looks that carry their own light panel, which
worked but left the other four still looking dead.

**New control: Background.** `Auto (match the Look)`, `Transparent (over
footage)`, `Black`, `Charcoal`, `Slate`, `Cream`, `White`. Every Look now
declares the backdrop it needs, and Auto — the default — lays that backdrop
into the comp:

| Look | ink | backdrop on Auto |
|---|---|---|
| None | white | transparent |
| Paper (white box) | near-black | transparent |
| Yellow Box | near-black | transparent |
| Drop Shadow | near-black | Cream |
| Outline | white | Slate |
| Background Box | white | Cream |
| Box + Shadow | white | Cream |

A non-transparent background writes a real `TT_BG` Background node merged under
everything, so the clip becomes opaque — the status box says so when it happens.

### Added: automatic contrast, so no combination can fail silently

Picking the backdrop by hand cannot produce invisible type any more. A contrast
pass runs over every generated comp and re-colours in this order:

1. **Panel vs backdrop** — a filled box within 0.15 luminance of what's behind
   it flips.
2. **Type vs what it sits on** — the panel if there is one, otherwise the
   backdrop; below 0.30 separation the ink flips.
3. **Decorative passes vs their own reference.** This one matters: a *shadow*
   is offset and blurred so it lands on the **backdrop**, but an *outline* hugs
   the glyph so it reads against the **ink**. Measuring both against the same
   thing is how you get a white outline round white type — exactly as useless
   as a black box on black.

Tested exhaustively: every Look × every Background is asserted legible, 7 × 6
combinations, plus the fact that a transparent background leaves the Look
untouched (which is the correct behaviour over real footage) and that the
contrast pass never mutates the shared Look table.

`Outline` moved from Charcoal to a new mid-tone **Slate** backdrop, because
white type needs a dark backdrop and a black stroke needs a light one — only a
mid tone satisfies both.

### Fixed: attribution was grey-on-black under the light Looks

v0.5.0 tied the attribution colour to the Look, so Paper and Yellow Box gave it
0.35 grey — correct on their white panel, except the attribution sits *below*
the panel, on the backdrop. It is now coloured against the backdrop instead.

## 0.5.0

### Fixed: the Look dropdown looked like it did nothing

It was working. It was a **black box and a black drop shadow on a black
background** — the destination track had no footage under it, so every shipped
Look was invisible on an empty timeline. Confirmed by reading the generated comp
directly: `Enabled2 = 1, ElementShape2 = 2, Red2/Green2/Blue2 = 0, Alpha2 = 0.9,
PriorityBack2 = 1`. All correct, all unseeable.

Two real bugs fell out of looking:

* The shading elements were being written to **both** `TT_Base` and `TT_Hi`.
  Two stacked boxes at 90% alpha is 99% alpha, and two stacked shadows.
  `textPlusNode` now takes an `applyLook` flag and only `TT_Base` gets it.
* Every shipped Look was dark-on-dark. Added **Paper (white box)** — near-black
  type on a white panel — and reworked **Yellow Box** the same way. Both carry a
  `baseColor` that inverts the type dark, so they read on any background,
  including no background. `Paper (white box)` is now second in the list, right
  after `None`.

### Fixed: the attribution line was tiny and dim

Measured off a real generated comp: `size 0.0378` — 41 px at 1080, mid-grey,
sitting almost against the bottom of the quote, and rendering as `-New York Times`
with a hyphen.

| | was | now |
|---|---|---|
| size factor | 0.45 of type size | 0.42, floored at 0.040 of frame height |
| dash | whatever you typed | normalised to a real em dash |
| colour | same grey as body | 0.82 grey (0.35 on light panels) |
| gap above | none to speak of | 0.9 × its own size, clear of the block |
| layout box | 0.78 height | 0.72 height when an attribution is present |

Type `New York Times`, `-New York Times` or `— New York Times` and all three
come out as `— New York Times`.

## 0.4.0

### Added: font choice, with metrics measured per font

Auto fit works off how wide a font actually is. Times New Roman is **31% wider
per character** than Open Sans, so shipping a font picker without measuring each
one would have broken the fit guarantee immediately. Every shipped font was
fitted the same way as the original — rendered at three sizes and matched against
the observed line counts:

| Font | Style | Advance (em) | Line pitch (em) |
|---|---|---|---|
| Times New Roman | Bold | 0.792 | 1.437 |
| Georgia | Bold | 0.855 | 1.419 |
| Didot | Bold | 0.688 | 1.427 |
| Helvetica Neue | Bold | 0.688 | 1.419 |
| Open Sans | Bold | 0.605 | 1.427 |
| Impact | Regular | 0.540 | 1.419 |

An unmeasured font falls back to the Open Sans figures. A test asserts the
20-word sentence fits in every shipped font.

### Added: Looks

Resolve's subtitle styles cannot be applied to a Fusion clip — they only attach
to subtitle items, and no API exposes them. But they are not magic: they are
Text+ "shading elements", and those TypeTrack can write directly.

The enum is undocumented, so it was measured by enabling element 2, sweeping the
value and counting pixels:

| ElementShape | Rendered result |
|---|---|
| 0 | Text Fill — the glyphs again (offset it and you have a drop shadow) |
| 1 | Text Outline — stroke around the glyphs, width = `Thickness` |
| 2 | Text Border — a **filled** box behind the block, padded by `Extend*` |
| 3 | Border Stroke — that box as an outline only |

`PriorityBack = 1` draws the element behind the fill, and Fusion's Y is
up-positive so a negative Y offset drops a shadow downward.

Ships as: **None, Drop Shadow, Outline, Background Box, Box + Shadow, Yellow Box.**
They bake into the generated comp, so they animate with the highlight instead of
sitting inert, and every element stays editable on the Fusion page.

### Added: quote mode

Wraps the sentence in typographic quotes and optionally adds an attribution line
beneath it, at 45% of the type size, positioned from the block height auto fit
already computed.

The opening quote shifts every character index by one — which, given Write On
indexes characters, would have thrown the highlight onto the wrong letter. The
prefix length is passed through to the key builder and asserted in a test:
the first word's highlight starts at character 0.5, i.e. after the quote.

### Fixed: the retry check could pass on a stale comp

v0.3.0 verified an import by looking for a `TT_Base` node. If the clip already
held a comp from an earlier run that node was already there, so a failed import
reported success. Found while testing this release — six retries all "succeeded"
against a comp that had not changed. It now compares the actual `StyledText`.

## 0.3.0

### Fixed: `comp import FAILED` on some clips

`ImportFusionComp` intermittently no-ops when called immediately after the insert
that created the clip. It returns a Composition object, but the comp is left as a
bare generator — one `MediaOut1` node and nothing else, which renders black.

It is a settle race, not a malformed document: re-importing the byte-identical
`.setting` into the byte-identical clip a moment later succeeded on every attempt,
including when reusing the same file path.

The return value is now ignored entirely. TypeTrack imports, then **verifies** the
comp actually contains `TT_Base`, and retries up to four times with a widening
delay. Each clip also gets its own temp file rather than sharing one path.

### Changed: a sentence is no longer chopped to fit a timer

The grouping limits were acting as sentence choppers rather than safety valves. A
7.04-second quote hit the 7-second default and got cut mid-clause. New defaults:

| | was | now |
|---|---|---|
| Maximum Words | 20 | 32 |
| Maximum Characters | 140 | 220 |
| Maximum Duration | 7s | 15s |

They exist now only to catch genuine run-on speech. Sentence boundaries and pauses
do the real work.

### Changed: fitting the frame is now a guarantee, not a preference

Auto fit used to stop at the preset's minimum size and let anything longer spill off
frame. It now tries the preferred range first (line cap + preset minimum), and if a
sentence cannot satisfy that it keeps shrinking to an absolute floor rather than
overflowing. Tested across sentences from 1 to 80 long words — every one fits.

The 20-word Bernstein Bears quote now resolves as **one** event: size 0.094, 5 lines,
67% of frame height, at both 1080p and 4K.

### Added: hide source subtitles after generating

Resolve was burning the original captions in on top of the typography. New checkbox,
on by default, disables the source subtitle track once generation succeeds. Re-enable
it any time from the track header — nothing is deleted.

## 0.2.0

Three bugs found in the first real-world run, all diagnosed by measurement rather
than inspection, and all now covered by regression tests.

### Fixed: generating typography desynced the whole timeline

`InsertFusionCompositionIntoTimeline()` is a **ripple** edit, not an overwrite. It
pushed everything downstream of each insert — audio and subtitles included — right
by the length of the inserted clip:

```
before:  A2 [ VO 0..223 ]                     S1 [ 47, 101, 163 ]
after:   A2 [ VO 0..47 ], [ VO 216..392 ]     S1 [ 216, 270, 332 ]
```

TypeTrack now snapshots the lock state of every video, audio and subtitle track,
locks all of them except its destination (locked tracks are not rippled), generates,
and restores the locks exactly — including when the run fails partway, via `pcall`.

Verified on a real timeline: audio and subtitle positions identical before and
after, and the voiceover is no longer even split at the insert point.

### Fixed: about half the words lost their first letter

Fusion's Write On snaps to whole characters and rounds **up**. Keyframes were being
emitted at `%.6f`, which put 11 of 20 words in a typical sentence a few
hundred-thousandths of a character *above* their boundary — enough to swallow the
first letter. Measured:

| Start value | rendered red span |
|---|---|
| `10/29` exactly | (402, 475) — correct |
| `10/29 + 0.00005` | (420, 475) — first letter gone |
| `9.5/29` half-space padded | (402, 475) — correct |

Ranges are now padded half a character outward into the spaces either side of each
word. Spaces render nothing, so it is invisible; consecutive words meet exactly at
the space midpoint, so there is no overlap or gap; and every value now sits half a
character from the nearest boundary, which no rounding rule can cross. Keys are also
emitted at `%.9f`.

### Fixed: long sentences overflowed the frame

The auto-fit line-height constant was wrong — 1.10 em where the real pitch is
**1.42 em**, measured twice at different scales (46 px at em 32.4; 215 px at em
151.2). Under-estimating by 30% let auto-fit stack about a third more lines than
actually fit.

The advance constant was also re-fitted against real renders: a 118-character
sentence produces 3 / 4 / 6 lines at Size 0.06 / 0.08 / 0.10, and only
`ADVANCE_EM` in 0.58–0.63 reproduces all three. Now **0.605**.

Added a per-preset line cap (Editorial 5, Condensed 6, Lower Third 3) so a long
sentence resolves to readable editorial type instead of a wall of small text, with
an automatic fallback to height-only fitting if the cap cannot be met.

### Also

* Layout box tightened from 0.80 to 0.78 of frame height for the Editorial preset.
* "Center text" unchecked now actually does something — it drops the type block into
  the lower third instead of centring it.
* Test suite grown from 56 to 77 assertions, including regression tests that pin the
  measured metrics and assert no keyframe can land near a character boundary.

## 0.1.0

First working version. Subtitle reader, sentence grouper, word-timing estimator,
Fusion `.setting` generation with stepped Write On keyframes, destination-track
pre-flight, and the UI.

