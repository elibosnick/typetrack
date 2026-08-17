# Reporting a problem

TypeTrack is a small tool with one author, so a good report is most of a fix.

Open an issue with:

1. **What you did** — the settings in the window, and what you clicked.
2. **What happened** — the exact text from the status box at the bottom of the
   TypeTrack window. Copy it, don't paraphrase.
3. **A frame** — a screenshot or an exported still, if it's a look problem.
4. **Resolve version and OS** — *DaVinci Resolve → About*.

If the script errored rather than misbehaved, open **Workspace → Console**,
switch to the **Lua** tab, run it again, and paste whatever prints there.

## Known limitations, not bugs

* **Long sentences get small type.** Fitting inside the frame is a guarantee;
  the size is a consequence of sentence length. Lower *Maximum Words* if you
  want bigger type.
* **Word timing is estimated.** Resolve exposes no per-word transcript timing to
  scripts (see `RESEARCH.md`, question 8). It is reconstructed from caption
  boundaries, so it can drift a beat on a long fragment.
* **The destination-track click is manual.** There is no scripting API for the
  Edit page's destination selector.
* **Resolve's own subtitle styles cannot be applied to a Fusion clip.** They
  attach only to subtitle items. The *Look* presets rebuild the same effects out
  of Text+ shading elements instead.
* **Tested on Resolve Studio 21.0.4, macOS.** The Windows and Linux paths follow
  Blackmagic's documented locations but have not been run.
