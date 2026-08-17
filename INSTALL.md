# TypeTrack — install and use

No installer. No account. One file. Five minutes.

---

## Step 1 — Download the file

Go to the [**Releases**](../../releases) page and download **`TypeTrack.lua`**.

That's the whole program. There is nothing else to download.

> If your browser opens the file as text instead of downloading it, right-click
> the link and choose *Download Linked File* / *Save Link As*.

---

## Step 2 — Put it in Resolve's Scripts folder

Copy `TypeTrack.lua` into this folder:

**macOS**

```
~/Library/Application Support/Blackmagic Design/DaVinci Resolve/Fusion/Scripts/Utility/
```

The `~/Library` folder is hidden by default. In Finder press **⇧⌘G**, paste the
path above, and hit Return — it will open the right folder. Drop the file in.

**Windows**

```
%APPDATA%\Blackmagic Design\DaVinci Resolve\Support\Fusion\Scripts\Utility\
```

Press **Win+R**, paste the path, hit Return.

**Linux**

```
~/.local/share/DaVinciResolve/Fusion/Scripts/Utility/
```

If the `Utility` folder doesn't exist, create it.

---

## Step 3 — Restart DaVinci Resolve

Quit it completely and open it again. Then check the menu:

**Workspace → Scripts → Utility → TypeTrack**

If it's there, you're installed.

---

## Using it

### What you need first

1. **A voiceover or a piece of footage of someone talking.**
2. **A subtitle track for it.** The easy way is Resolve's own transcription:
   **Timeline → Create Subtitles from Audio**. An imported SRT works too.
3. **An empty video track** for the typography to land on.

### The five-minute version

1. Open **Workspace → Scripts → Utility → TypeTrack**.

2. **Pick your subtitle track** at the top.

3. **Choose what to typeset.** Set *Range*:
   - `Whole timeline` — everything.
   - `Between In/Out points` — mark the passage on the timeline with **I** and
     **O** first. This is the usual one: find the bit where someone reads the
     quote you want, mark it, typeset only that.
   - `Current clip under playhead` — if the read is one clip, just park on it.

4. **Click *Add Empty Video Track*.** Then — and this bit is manual, because
   Resolve gives scripts no way to do it — **click that new track's destination
   selector** in the Edit page timeline header, so the little arrow points at it.

   <sub>The destination selector is the small numbered box on the left of each
   track header. Clicking it tells Resolve "put new things here."</sub>

5. **Click *Preview Grouping*.** Nothing is written to your timeline. You'll see
   how the caption fragments were reassembled into sentences:

   ```
   299 subtitle items -> 74 events

     1  [ 95166- 95400   9.8s]  AND THEN WE GET A SCENE OF KRISHNA ORDERING PIZZA.
     2  [ 95500- 95700   8.3s]  ...
   ```

   Read it. Does each line look like a sentence you'd put on screen? If one got
   cut in half, TypeTrack will tell you which setting did it and what to change.

6. **Click *GENERATE TYPOGRAPHY*.**

Generated clips are named `TT <first words>` and coloured **orange**, so you can
find them, select them all, and delete them in one pass if you want to start
over. Your subtitle track is never modified.

---

## The look

| Control | What it does |
|---|---|
| **Style Preset** | `Editorial` (big, centred), `Condensed` (tighter), `Lower Third` |
| **Font** | Times New Roman, Georgia, Didot, Helvetica Neue, Open Sans, Impact |
| **Look** | Paper, Yellow Box, Drop Shadow, Outline, Background Box, Box + Shadow |
| **Background** | What sits behind the type. `Auto` picks whatever the Look needs. `Transparent` if you're laying this over footage. Or type any hex colour |
| **Highlight Colour** | Which colour the spoken word turns |
| **Quote marks** + **Attribution** | Wraps it in quotes and adds a `— Source` line |

Everything is a normal, editable Fusion composition afterwards. Open any
generated clip on the **Fusion** page and you'll find plainly named nodes —
`TT_Base`, `TT_Hi`, `TT_BG` — that you can restyle by hand.

---

## Two things that will confuse you if nobody says them

**1. The type gets smaller as the sentence gets longer.** That's arithmetic, not
a bug — twenty words can't fill a frame at poster size. Fitting inside the frame
is guaranteed; how big it ends up is a consequence of sentence length. If you
want bigger type, lower *Maximum Words* so sentences break sooner.

**2. The highlight is an estimate, not lip-sync.** Resolve doesn't expose
per-word timing to scripts, so TypeTrack works out each word's moment from the
caption boundaries around it. With Resolve's auto-captions (3–5 words each) it
tracks speech closely, but it can drift a beat on a long fragment.

---

## If something goes wrong

**The menu item isn't there.** The file is in the wrong folder, or Resolve
wasn't fully restarted. Check the path in Step 2 character by character.

**"STOPPED — nothing was written."** The destination track already has clips in
the way. That's the safety guard doing its job. Add an empty track and point the
destination selector at it.

**The clips landed on the wrong track.** The destination selector is pointing
somewhere else. See step 4.

**A quote arrived as two screens.** One of the three limits at the bottom of the
window is set low. TypeTrack names the culprit in the status box — or click
**Reset Limits**.

**Something else.** Open **Workspace → Console**, switch to the **Lua** tab, and
run it again; errors print there. Copy that text into an issue.

---

## What it will never do to your timeline

- It never deletes or edits your subtitles.
- It never touches your source media.
- It refuses to write over existing clips — it checks first and stops.
- It puts your In/Out points and track locks back exactly as it found them.
- If it fails partway, what it already made stays valid and nothing else moves.

It also never talks to the internet. No account, no licence server, no
telemetry, no AI service. It works on a plane.
