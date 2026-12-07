# TypeTrack

**Automatic editorial typography for DaVinci Resolve.**

TypeTrack reads a subtitle track, glues the fragments back into whole sentences, and
builds one full-screen Fusion typography clip per sentence. The entire sentence sits
on screen for as long as it is spoken; the word currently being said is tinted red,
and the tint advances through the static text.

This is not a subtitle tool. It makes the oversized documentary / comedy-news /
explainer look, where a whole quote fills the frame and the spoken word lights up.

```
SHE DID NOT LIE, STAVER SAID.
     ^^^                          <- red, then moves right, sentence never leaves
```

**One `.lua` file. No installer, no account, no dependencies, no network access.**
Drop it in Resolve's Scripts folder and it appears under
*Workspace → Scripts → Utility*.

### → [**Download it**](../../releases) · [**Install and use it**](INSTALL.md)

Free and MIT-licensed. Works offline, forever.

Status: **v0.9.2.** This release verifies actual In/Out marks, supports separate
video/audio clearing when the combined operation fails, and reports the specific
failed step. It retains the timeline protection from 0.9.1. The actual Generate
button was checked in Resolve Studio 21.2.1.7 on macOS; Morgan's exact original
failure remains unconfirmed. See `REPAIR-NOTES.md` and `TESTING.md` for evidence
and limitations, and `CHANGELOG.md` for release history.

---

## Install

1. Download `TypeTrack.lua`.
2. Drop it in Resolve's Fusion **Scripts/Utility** folder:

   | OS | Path |
   |---|---|
   | macOS | `~/Library/Application Support/Blackmagic Design/DaVinci Resolve/Fusion/Scripts/Utility/` |
   | Windows | `%APPDATA%\Blackmagic Design\DaVinci Resolve\Support\Fusion\Scripts\Utility\` |
   | Linux | `~/.local/share/DaVinciResolve/Fusion/Scripts/Utility/` |

   (System-wide equivalents also work: `/Library/Application Support/...` on macOS,
   `%PROGRAMDATA%\...` on Windows, `/opt/resolve/Fusion/Scripts/Utility/` on Linux.)

3. Restart Resolve.
4. **Workspace → Scripts → Utility → TypeTrack**

One file. No installer, no account, no Python packages, no network access, no
analytics. TypeTrack never talks to anything.

**New to it? [INSTALL.md](INSTALL.md) is the step-by-step version**, written for
an editor rather than a programmer.

---

## Use

1. Edit normally. Create a subtitle track — **Timeline → Create Subtitles from Audio**,
   or import an SRT.
2. Make an empty video track above your footage for the typography, and **click its
   destination selector** in the Edit page timeline header. (TypeTrack has an
   *Add Empty Video Track* button; Resolve gives no scripting API for the destination
   selector, so that one click is yours. See "Why the destination track matters".)
3. **Workspace → Scripts → Utility → TypeTrack**
4. Pick your subtitle track. To typeset one passage rather than the whole show —
   the usual case — mark it with **I** and **O** and set *Range* to
   **Between In/Out points**.
5. Hit **Preview Grouping** to sanity-check how sentences were assembled, adjust,
   then **GENERATE TYPOGRAPHY**.

Generated clips are named `TT <first words>` and coloured **Orange** in the timeline
so you can find, select, or delete them in one pass. Subtitle text and timing are
not edited; **Hide source subtitles** can disable the source track after success.

### Controls

| Control | What it does |
|---|---|
| Source Subtitle Track / Refresh | Which subtitle track to read. Refresh updates the list; Preview and Generate also check it automatically |
| Range | `Whole timeline`, `Between In/Out points` (mark the passage with I and O), or `Current clip under playhead`. Subtitle fragments that *overlap* the range are kept, so a sentence straddling the In point is not chopped. Your In/Out points survive the run |
| Style Preset | `Editorial` (big, centred), `Condensed` (tighter leading), `Lower Third` |
| Font | Times New Roman, Georgia, Didot, Helvetica Neue, Open Sans, Impact — each with its own measured metrics so Auto Fit stays accurate |
| Look | None, Paper (white box), Yellow Box, Drop Shadow, Outline, Background Box, Box + Shadow |
| Background | `Auto (match the Look)` (default), Transparent (over footage), Black, Charcoal (18%), Slate (40%), Cream (94%), White. Auto lays down whatever backdrop the chosen Look needs to be visible; anything other than Transparent makes the clip opaque |
| or hex colour | Type `1E3A5F` and that is the background, overriding the dropdown. Junk falls back to the dropdown |
| Highlight Colour | Red, Yellow, Cyan, Green, Magenta |
| Maximum Words | Safety valve for run-on speech (default 32). If one of these splits a sentence, TypeTrack says which one and what it is set to |
| Maximum Characters | Safety valve (default 220) |
| Maximum Duration | Grouping limit (default 15s). A single longer subtitle is rejected; split it or raise the setting, up to 60s |
| Break on Pause | Silence longer than this starts a new sentence (default 0.7s) |
| Auto Fit | Choose the largest type size that still fits the safe box |
| Uppercase | Uppercase everything |
| Center text | Off drops the type block into the lower third |
| Hide source subtitles | Disables the source subtitle track after generating, so Resolve's captions don't burn in over the typography (default on, reversible from the track header) |
| Quote marks | Wraps each sentence in typographic quotes |
| Attribution | Optional source line under the quote, set as `— Your Source` (the dash is added for you). One value for the whole run — for per-quote credits, edit `TT_Attr` on the Fusion page |

### Grouping rules

Fragments accumulate into one typography event until any of these hit:

* terminal punctuation — `.` `?` `!` (including through a closing quote or bracket)
* a soft break — `;` `:` `--` or an em dash
* a silent gap longer than *Break on Pause*
* the word / character / duration limits

Everything is deterministic and offline. No LLM, no network, no NLP model.

---

## How it works

Each sentence becomes one Fusion composition containing two identical `Text+` nodes
merged together:

* **`TT_Base`** — the whole sentence, white.
* **`TT_Hi`** — the *same* sentence with the *same* layout, red, clipped by Text+'s
  `Write On Start` / `Write On End` inputs to the character range of the current word.

Because both nodes lay out identically, the red copy lands in exact register on top
of the white one, so revealing characters *n…m* of the red copy highlights exactly
that word — and it keeps working across automatic line wraps. `Start` and `End` are
plain numbers, so the highlight is driven by two stepped keyframe splines.

TypeTrack writes the whole composition as a Fusion `.setting` document and loads it
with `TimelineItem:ImportFusionComp()`. Nothing is hand-assembled node by node, so
the result is identical whether you generate one clip or three hundred.

Open any generated clip in the Fusion page and you will find six readable nodes
(eight with an attribution line, plus `TT_BG` / `TT_BGMerge` when a solid
background is in use).
Everything is editable afterwards — change the font, add a glow, swap the colour.

### Word timing

Resolve 21 exposes **no per-word transcript timing through any public API** — this
was checked exhaustively (`RESEARCH.md`, question 8). TypeTrack reconstructs word
times from the subtitle segment boundaries you already have.

Crucially it estimates *within each source subtitle item*, not across a whole
sentence, so every estimate is pinned between two real measured boundaries a few
words apart. Inside an item, time is shared out by word length plus a pause bonus
for trailing punctuation.

In practice, with Resolve's auto-captions producing 3–5 word segments, the highlight
tracks speech closely. It is an estimate, not frame-accurate lip-sync — a
Whisper-backed word-timing importer is the obvious v2.

---

## Why the destination track matters

Resolve's `InsertFusionCompositionIntoTimeline()` writes to whichever video track the
Edit page's destination selector points at, and it performs a **ripple insert** — it
pushes everything downstream of the insert point, on every unlocked track, including
your audio and your subtitles. Left unguarded it walks the entire edit out of sync.
There is no scripting API to read or set the destination track.

TypeTrack locks every track except its destination for generation, checks that the
locks took effect, and restores the prior lock state and In/Out points on exit.
If Resolve refuses a restoration or deletion, the status message says so.

It also pre-flights every run:

1. Validates subtitle timing before writing.
2. Protects occupied video tracks, audio and subtitles before inserting a temporary
   generator to find the destination. The destination must be completely empty.
3. Checks that temporary clip's position and length, verifies its removal, and
   confirms the destination is still empty before generating typography.
4. Checks every output clip's position, duration, text and MediaOut connection.

On failure, generation stops and attempts to remove the failed output. The result
reports how many completed clips remain and whether cleanup succeeded. An error
never means “nothing was written” unless that has actually been established.

You can keep the TypeTrack window open while working through shots. Before redoing
the same range, remove the old typography yourself or select a fresh empty video
track. TypeTrack does not automatically delete earlier finished typography or
repair leftovers from an older version.

The source-track list refreshes without resetting style settings. If it changes
and there are multiple subtitle tracks, check the selected source and press
Preview or Generate again.

---

## Known limitations

* **Auto Fit is a calibrated estimate, not a measurement.** Fusion exposes no text
  bounds to a Resolve script, so sizing uses a metric model fitted to real renders of
  Open Sans Bold (0.605 em average advance, 1.42 em line pitch, both verified against
  measured output). Other fonts will size slightly off. Text+'s own wrapping still
  does the real work, so the failure mode is type that is a little small or large,
  never type that overflows.
* **Long sentences mean small type.** That is arithmetic, not a bug — 20 words cannot
  fill a frame at poster size. Fitting inside frame is guaranteed; how big the type
  ends up is a consequence of sentence length. If you want bigger type, lower
  *Maximum Words* so sentences break sooner.
* **Word timing is estimated.** See above.
* The destination-selector click is manual — Resolve gives no API for it.
* **Resolve's own subtitle styles cannot be applied to a Fusion clip.** They attach
  only to subtitle items and no API exposes them. The Look presets rebuild the same
  effects natively out of Text+ shading elements instead.
* **A Look made of dark elements needs something lighter behind it.** That is
  physics, not a bug — so *Background* defaults to Auto and supplies it. Over real
  footage, set Background to Transparent and the Look is used exactly as authored.
* Attribution text is one value per run, not per quote.
* Non-Latin scripts are counted correctly (UTF-8 codepoints), but the auto-fit metric
  model is calibrated for Latin text.
* `Uppercase` uses byte-wise `string.upper`, which does not uppercase accented
  characters (Fusion runs Lua 5.1).
* The destination must be completely empty at the start of a run. This protects
  existing clips even if Resolve inserts the temporary probe at the wrong point.
* Validation has been run on **macOS**, including Resolve Studio **21.1.1.10** API
  checks. See `TESTING.md` for the exact scope. Windows and Linux have not been run.

---

## Roadmap

* **v1.1** — optional Whisper JSON sidecar for true word-level timing
* **v1.2** — highlight styles beyond colour: rounded rectangle, underline, scale pop, weight
* **v1.3** — saved preferences, custom font picker, per-style calibration
* **v2** — measure real text bounds by rendering, for exact auto-fit

---

## Development

`TypeTrack.lua` is one file with no dependencies. The pure logic — grouping, word
timing, auto-fit, and `.setting` generation — is tested offline:

```bash
lua5.1 tests/run_tests.lua TypeTrack.lua
# 386 passed, 0 failed
lua5.1 tests/timeline_regressions.lua TypeTrack.lua
```

The harness loads `TypeTrack.lua` with the trailing `main()` call stripped and
appends assertions into the same chunk, so it exercises the shipping code rather
than a copy. Among other things it asserts that every generated `.setting`
document parses as a valid Lua table, which is exactly what Fusion's parser does.

The timeline regression suite models ripple insertion and injects failures in
mark-setting, clip insertion, Fusion import and cleanup. It verifies the resulting
timeline state as well as error reporting. See `TESTING.md` for live coverage and
the repeat-generation acceptance procedure.

---

## License

MIT — see `LICENSE`.

Original implementation. No third-party plugin code, no Snap Captions source, no
proprietary dependencies. Built against Blackmagic's publicly documented scripting
API only.

