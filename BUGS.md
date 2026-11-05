# Reporting a problem

TypeTrack is a small tool with one author, so a good report is most of a fix.

Open an issue with:

1. **What you did** — the settings in the window, and what you clicked.
2. **What happened** — the exact text from the status box at the bottom of the
   TypeTrack window. Copy it, don't paraphrase.
3. **A frame** — a screenshot or an exported still, if it's a look problem.
4. **Resolve version and OS** — *DaVinci Resolve → About*.
5. **Whether you reused a timeline or left the TypeTrack window open.** Include
   the TypeTrack version, source subtitle track, range mode, and any timeline or
   subtitle-track changes made between runs.

For a giant or blank clip, also include its start, end and duration and a
screenshot of the Fusion node graph. If the status says **CLEANUP NEEDS
ATTENTION**, include that whole message. Do not assume a stopped run left no
clips behind.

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
* **The destination must be completely empty.** Clips before or after the requested
  range count too. This protects them if Resolve inserts at an unexpected point.
  Choose an empty destination or move/remove earlier generated output yourself.
* **A single subtitle cannot exceed Maximum Duration.** Split the item or raise
  the setting (up to 60 seconds); overlapping subtitle items must be repaired.
* **Resolve's own subtitle styles cannot be applied to a Fusion clip.** They
  attach only to subtitle items. The *Look* presets rebuild the same effects out
  of Text+ shading elements instead.
* **Validation is on macOS.** It includes Resolve Studio 21.0.4 measurements and
  21.1.1.10 API checks. See `TESTING.md` for the scope; Windows and Linux have not
  been run.

