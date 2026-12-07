--[[
================================================================================
  TypeTrack  --  automatic editorial typography for DaVinci Resolve
  Version 0.9.2
  MIT License. See LICENSE.

  WHAT IT DOES
  ------------
  Reads a subtitle track, groups the fragments back into whole sentences, and
  builds one full-screen Fusion typography clip per sentence on a destination
  video track. The whole sentence stays on screen; the word currently being
  spoken is tinted (red by default) and the tint advances through the text.

  Workspace -> Scripts -> Utility -> TypeTrack

  HOW THE HIGHLIGHT WORKS (the important bit)
  -------------------------------------------
  Two identical Text+ nodes are stacked through a Merge:
     TT_Base  - the whole sentence, in the base colour
     TT_Hi    - the SAME sentence, same layout, in the highlight colour,
                clipped by Text+'s "Write On Start"/"Write On End" inputs.
  Write On Start/End are normalised character positions across the whole
  StyledText string, so setting them to a word's character range reveals
  exactly that word of the red copy, perfectly registered on top of the white
  copy -- including across automatic line wraps. They are plain float inputs,
  so they keyframe trivially with stepped BezierSplines.

  This avoids Character Level Styling entirely (which is a modifier and is not
  usefully keyframable) and needs no text-metrics API.

  NON-DESTRUCTIVE
  ---------------
  Resolve's InsertFusionCompositionIntoTimeline() writes to the timeline's
  DESTINATION video track and performs a RIPPLE INSERT -- it pushes everything
  to the right of the insert point, on every unlocked track including audio and
  subtitles, by the length of the inserted clip. Two guards:

    1. Every track except the destination is locked for the duration of
       generation (locked tracks are not rippled), then restored exactly.
    2. The destination must be completely empty. Occupied video tracks are
       protected before even the temporary destination probe is inserted.

  It never touches the subtitle track or source media.
================================================================================
]]

local TT = {
  NAME    = "TypeTrack",
  VERSION = "0.9.2",
}

--------------------------------------------------------------------------------
-- small utilities
--------------------------------------------------------------------------------

local function trim(s)
  return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Count UTF-8 codepoints (Fusion ships Lua 5.1, so no utf8 library).
-- Write On Start/End are fractions of the CHARACTER count, not the byte count,
-- so this matters the moment anyone types an accented character.
local function utf8len(s)
  local n = 0
  local i = 1
  local len = #s
  while i <= len do
    local c = s:byte(i)
    if c < 0x80 then i = i + 1
    elseif c < 0xE0 then i = i + 2
    elseif c < 0xF0 then i = i + 3
    else i = i + 4 end
    n = n + 1
  end
  return n
end

local function platform()
  local sep = package.config and package.config:sub(1, 1) or "/"
  if sep == "\\" then return "windows" end
  local probe = io.open("/System/Library/CoreServices/SystemVersion.plist", "r")
  if probe then probe:close() return "mac" end
  return "linux"
end

local function tempDir()
  local p = platform()
  if p == "windows" then
    return (os.getenv("TEMP") or os.getenv("TMP") or "C:\\Windows\\Temp")
  end
  return (os.getenv("TMPDIR") or "/tmp"):gsub("/$", "")
end

local function pathJoin(a, b)
  local sep = (platform() == "windows") and "\\" or "/"
  return a .. sep .. b
end

-- Escape a Lua/Fusion string literal for embedding in a .setting file.
local function escapeSetting(s)
  s = s:gsub("\\", "\\\\")
  s = s:gsub('"', '\\"')
  s = s:gsub("\r\n", "\\n")
  s = s:gsub("\n", "\\n")
  s = s:gsub("\r", "\\n")
  return s
end

local function round(x)
  return math.floor(x + 0.5)
end

local function validFrame(n)
  return type(n) == "number" and n == n and n >= 0
      and n < 2147483647 and n == math.floor(n)
end

-- Fusion supplies bmd.wait; fall back to a spin if it is missing.
local function sleep(sec)
  if bmd and bmd.wait then
    if pcall(bmd.wait, sec) then return end
  end
  local t0 = os.clock()
  while os.clock() - t0 < sec do end
end

--------------------------------------------------------------------------------
-- 1. SUBTITLE READER
--------------------------------------------------------------------------------

-- Resolve 20.2.1 fixed TimelineItem:GetName() so it returns subtitle text
-- content. That is the supported accessor; there is no separate GetText().
local function readSubtitleTrack(timeline, trackIndex)
  local items = timeline:GetItemListInTrack("subtitle", trackIndex) or {}
  local out = {}
  for _, it in ipairs(items) do
    local text = trim((it:GetName() or ""):gsub("[\r\n]+", " "))
    if text ~= "" then
      local startF, stopF = it:GetStart(), it:GetEnd()
      if not validFrame(startF) or not validFrame(stopF) or stopF <= startF then
        return nil, "A subtitle has invalid timing. Repair or regenerate the subtitle track before generating typography."
      end
      out[#out + 1] = {
        text  = text,
        start = startF,
        stop  = stopF,
      }
    end
  end
  table.sort(out, function(a, b) return a.start < b.start end)
  return out
end

-- The grouping limit cannot split a single subtitle item. Reject impossible or
-- unexpectedly long source items before any timeline edits instead of turning
-- corrupt subtitle bounds into a multi-hour Fusion composition.
local function validateSubtitleRanges(subs, tlStart, fps, maxSeconds)
  if not validFrame(tlStart) or type(fps) ~= "number" or fps ~= fps
      or fps <= 0 or fps > 240 or type(maxSeconds) ~= "number"
      or maxSeconds ~= maxSeconds or maxSeconds < 1 or maxSeconds > 60 then
    return false, "Cannot determine a safe timeline frame rate or duration limit."
  end
  local previousStop
  for i, s in ipairs(subs) do
    if not validFrame(s.start) or not validFrame(s.stop)
        or s.start < tlStart or s.stop <= s.start then
      return false, "Subtitle " .. i .. " has invalid start/end frames. Repair its timing first."
    end
    if s.stop - s.start > math.ceil(maxSeconds * fps) then
      return false, string.format("Subtitle %d lasts %.2f seconds, exceeding Maximum Duration (%.2fs). "
        .. "Check its end point, split the subtitle, or increase Maximum Duration (up to 60s).",
        i, (s.stop - s.start) / fps, maxSeconds)
    end
    if previousStop and s.start < previousStop then
      return false, "Subtitle " .. i .. " overlaps the previous subtitle. Repair the overlap before generating typography."
    end
    previousStop = s.stop
  end
  return true
end

--------------------------------------------------------------------------------
-- 1b. RANGE  (only typeset part of the timeline)
--------------------------------------------------------------------------------
-- The real workflow is: find the bit of footage where someone reads the quote
-- you want, and typeset only that. Two ways to say which bit:
--   In/Out points   -- mark it on the timeline with I and O
--   Current clip    -- whatever sits under the playhead on the current V track
local RANGE_WHOLE = "Whole timeline"
local RANGE_INOUT = "Between In/Out points"
local RANGE_CLIP  = "Current clip under playhead"
local RANGE_ORDER = { RANGE_WHOLE, RANGE_INOUT, RANGE_CLIP }

-- GetMarkInOut() returns frames RELATIVE to the timeline start, and `out` is
-- INCLUSIVE -- both verified against Resolve 21.0.4. Subtitle item frames are
-- absolute, so convert once here and work in absolute frames after that.
local function markRange(markInOut, tlStart)
  local v = markInOut and markInOut.video
  if not v or v["in"] == nil or v.out == nil then return nil end
  return tlStart + v["in"], tlStart + v.out + 1
end

-- Keep any subtitle item that OVERLAPS the range at all, rather than only the
-- fully-contained ones. A fragment straddling the In point belongs to the
-- sentence you are pointing at, and dropping it would chop the quote -- which
-- is the exact failure this feature exists to avoid.
local function filterToRange(subs, startF, stopF)
  if not startF or not stopF then return subs, false end
  local out = {}
  for _, s in ipairs(subs) do
    if s.start < stopF and s.stop > startF then out[#out + 1] = s end
  end
  return out, true
end

--------------------------------------------------------------------------------
-- 2. SENTENCE GROUPER
--------------------------------------------------------------------------------

local function splitWords(text)
  local words = {}
  for w in text:gmatch("%S+") do words[#words + 1] = w end
  return words
end

local function endsSentence(text)
  return text:match("[%.%?%!]['\"%)%]]?$") ~= nil
end

local EMDASH     = string.char(226, 128, 148)   -- U+2014, as bytes for Lua 5.1
local OPENQUOTE  = string.char(226, 128, 156)   -- U+201C
local CLOSEQUOTE = string.char(226, 128, 157)   -- U+201D
local function softBreak(text)
  return text:match("[;:]$") ~= nil
      or text:match("%-%-$") ~= nil
      or text:sub(-3) == EMDASH
end

-- opts: maxWords, maxChars, maxSeconds, gapSeconds, fps
local function groupSentences(subs, opts)
  local groups = {}
  local cur = nil

  local function flush()
    if cur and #cur.words > 0 then
      cur.text = table.concat(cur.parts, " ")
      groups[#groups + 1] = cur
    end
    cur = nil
  end

  for i, s in ipairs(subs) do
    local w = splitWords(s.text)
    if not cur then
      cur = { parts = {}, words = {}, items = {}, start = s.start, stop = s.stop }
    end

    -- would adding this fragment blow a limit? if so, close the group first.
    local projWords = #cur.words + #w
    local projChars = #(table.concat(cur.parts, " ")) + 1 + #s.text
    local projSecs  = (s.stop - cur.start) / opts.fps
    if #cur.words > 0 and (projWords > opts.maxWords
                        or projChars > opts.maxChars
                        or projSecs  > opts.maxSeconds) then
      -- Record WHICH limit fired. A sentence chopped in half mid-clause looks
      -- like a grouping bug; it is almost always one of these three set low.
      cur.cutBy = (projWords > opts.maxWords and "Maximum Words")
               or (projChars > opts.maxChars and "Maximum Characters")
               or "Maximum Duration"
      flush()
      cur = { parts = {}, words = {}, items = {}, start = s.start, stop = s.stop }
    end

    cur.parts[#cur.parts + 1] = s.text
    cur.items[#cur.items + 1] = s
    cur.stop = s.stop
    for _, word in ipairs(w) do cur.words[#cur.words + 1] = word end

    local nxt = subs[i + 1]
    local gap = nxt and ((nxt.start - s.stop) / opts.fps) or math.huge
    if endsSentence(s.text) or softBreak(s.text) or gap > opts.gapSeconds then
      flush()
    end
  end
  flush()
  return groups
end

-- Which limits actually chopped a sentence this run, and how many times.
-- The whole promise of the tool is "the quote fits on one screen", so when a
-- limit breaks that promise it has to say so out loud rather than silently
-- handing back two events.
local LIMIT_DEFAULTS = {
  ["Maximum Words"]      = 32,
  ["Maximum Characters"] = 220,
  ["Maximum Duration"]   = 15,
}
local function limitReport(groups, opts)
  local counts, order = {}, {}
  for _, g in ipairs(groups) do
    if g.cutBy then
      if not counts[g.cutBy] then
        counts[g.cutBy] = 0
        order[#order + 1] = g.cutBy
      end
      counts[g.cutBy] = counts[g.cutBy] + 1
    end
  end
  if #order == 0 then return nil end
  local now = {
    ["Maximum Words"]      = opts.maxWords,
    ["Maximum Characters"] = opts.maxChars,
    ["Maximum Duration"]   = opts.maxSeconds,
  }
  local lines = { "" }
  for _, name in ipairs(order) do
    lines[#lines + 1] = string.format(
      "NOTE: %d sentence%s split by %s (currently %s, default %s) -- not by "
      .. "punctuation or a pause. Raise it to keep whole quotes on one screen.",
      counts[name], counts[name] == 1 and " was" or "s were",
      name, tostring(now[name]), tostring(LIMIT_DEFAULTS[name]))
  end
  lines[#lines + 1] = ""
  return table.concat(lines, "\n")
end

--------------------------------------------------------------------------------
-- 3. WORD TIMING  (Option B -- reconstructed from subtitle segment boundaries)
--------------------------------------------------------------------------------
-- Resolve 21 exposes NO per-word transcript timing through any public API
-- (see RESEARCH.md). We therefore estimate word times *within each source
-- subtitle item*, which keeps every estimate anchored to real, measured
-- boundaries a few words apart rather than drifting across a whole sentence.
--
-- Weight per word = character count + a pause bonus for trailing punctuation.

local function wordWeight(word)
  local wt = utf8len(word)
  if word:match("[%.%?%!]$") then wt = wt + 4
  elseif word:match("[,;:]$") then wt = wt + 2 end
  if wt < 2 then wt = 2 end
  return wt
end

-- Returns a flat list of { word=, startFrame=, stopFrame= } in timeline frames.
local function estimateWordTimes(group)
  local out = {}
  for _, item in ipairs(group.items) do
    local words = splitWords(item.text)
    local total = 0
    for _, w in ipairs(words) do total = total + wordWeight(w) end
    local span = math.max(1, item.stop - item.start)
    local acc = 0
    for i, w in ipairs(words) do
      local wt = wordWeight(w)
      local s = item.start + round(span * (acc / total))
      acc = acc + wt
      local e = item.start + round(span * (acc / total))
      if e <= s then e = s + 1 end
      out[#out + 1] = { word = w, startFrame = s, stopFrame = e }
      if i == #words then out[#out].stopFrame = item.stop end
    end
  end
  return out
end

--------------------------------------------------------------------------------
-- 4. AUTO FIT
--------------------------------------------------------------------------------
-- Fusion exposes no text-bounds API to a Resolve script, so this is a metric
-- model FITTED to real rendered output of Open Sans Bold uppercase.
--
-- Calibration run (960x540, layout width 0.88, a 118-character 20-word
-- sentence) produced these line counts:
--     Size 0.06 -> 3 lines,  0.08 -> 4 lines,  0.10 -> 6 lines
-- Only ADVANCE_EM in 0.58..0.63 reproduces all three; midpoint taken.
--
-- Line pitch was measured directly twice and agreed:
--     46px at em 32.4  = 1.420 em
--    215px at em 151.2 = 1.422 em
--
-- (v0.1.0 shipped 0.54 / 1.10. The line height was badly wrong -- it let
--  auto fit stack ~30% more lines than actually fit, which is why long
--  sentences spilled off the top and bottom of frame.)
-- Text+ "Size" is relative to image HEIGHT.

-- Per-font metrics, each fitted the same way against real renders at 960x540.
-- Times New Roman is 31% wider per character than Open Sans, so a single
-- constant would break the fit guarantee the moment anyone changed font.
local FONTS = {
  ["Times New Roman"] = { style = "Bold",    advance = 0.792, lineHeight = 1.437 },
  ["Georgia"]         = { style = "Bold",    advance = 0.855, lineHeight = 1.419 },
  ["Didot"]           = { style = "Bold",    advance = 0.688, lineHeight = 1.427 },
  ["Helvetica Neue"]  = { style = "Bold",    advance = 0.688, lineHeight = 1.419 },
  ["Open Sans"]       = { style = "Bold",    advance = 0.605, lineHeight = 1.427 },
  ["Impact"]          = { style = "Regular", advance = 0.540, lineHeight = 1.419 },
}
local FONT_ORDER = { "Times New Roman", "Georgia", "Didot",
                     "Helvetica Neue", "Open Sans", "Impact" }

-- Text+ "shading elements". Element 1 is the fill; elements 2+ are extra passes
-- over the same glyphs. Measured enum for ElementShape:
--     0 = Text Fill      (the glyphs themselves -- offset it to make a shadow)
--     1 = Text Outline   (stroke around the glyphs, width = Thickness)
--     2 = Text Border    (FILLED box behind the block, padded by Extend*)
--     3 = Border Stroke  (that box as an outline only)
-- PriorityBack = 1 draws the element behind the fill. Fusion's Y is up-positive,
-- so a negative Y offset drops the shadow downward.
-- This is exactly how Resolve's own subtitle styles are built.
--
-- Every Look also declares `bg`: the backdrop it needs in order to be visible
-- at all. A black box drawn over black footage is not a bug in the box, it is
-- a missing backdrop -- see the BACKGROUNDS block below.
local LOOKS = {
  ["None"] = { bg = "Transparent (over footage)" },
  ["Drop Shadow"] = {
    { shape = 0, r = 0, g = 0, b = 0, a = 0.85, back = 1,
      offset = { 0.02, -0.02 }, softX = 0.6, softY = 0.6 },
    baseColor = { 0.09, 0.08, 0.07 },     -- dark ink: classic print drop shadow
    bg = "Cream (94%)",
  },
  ["Outline"] = {
    { shape = 1, r = 0, g = 0, b = 0, a = 1, back = 1, thickness = 0.12 },
    baseColor = { 1, 1, 1 },
    bg = "Slate (40%)",   -- a mid tone: light type AND a dark stroke both read
  },
  ["Background Box"] = {
    { shape = 2, r = 0, g = 0, b = 0, a = 0.85, back = 1,
      extendH = 0.35, extendV = 0.3, round = 0.15 },
    baseColor = { 1, 1, 1 },
    bg = "Cream (94%)",
  },
  ["Box + Shadow"] = {
    { shape = 2, r = 0, g = 0, b = 0, a = 0.9, back = 1,
      extendH = 0.35, extendV = 0.3, round = 0.15 },
    { shape = 0, r = 0, g = 0, b = 0, a = 0.7, back = 1,
      offset = { 0.02, -0.02 }, softX = 0.8, softY = 0.8 },
    baseColor = { 1, 1, 1 },
    bg = "Cream (94%)",
  },
  -- These two carry their own light panel, so they read over anything.
  ["Paper (white box)"] = {
    { shape = 2, r = 1, g = 1, b = 1, a = 1, back = 1,
      extendH = 0.4, extendV = 0.32, round = 0.06 },
    baseColor = { 0.08, 0.08, 0.08 },
    bg = "Transparent (over footage)",
  },
  ["Yellow Box"] = {
    { shape = 2, r = 0.98, g = 0.84, b = 0.10, a = 1, back = 1,
      extendH = 0.4, extendV = 0.32, round = 0.06 },
    baseColor = { 0.06, 0.06, 0.06 },
    bg = "Transparent (over footage)",
  },
}
-- Ordered so the two that read on ANY background come first after None.
local LOOK_ORDER = { "None", "Paper (white box)", "Yellow Box",
                     "Drop Shadow", "Outline", "Background Box", "Box + Shadow" }

--------------------------------------------------------------------------------
-- 4b. BACKGROUNDS AND AUTOMATIC CONTRAST
--------------------------------------------------------------------------------
-- A Look built from dark elements -- a black box, a black outline, a black
-- shadow -- is exactly right over footage and completely invisible over black,
-- which is what an empty video track shows. That made four of the seven Looks
-- appear to do nothing.
--
-- The fix is two parts:
--   1. TypeTrack can lay a solid backdrop into the comp, and by default it
--      lays the one the chosen Look actually needs ("Auto").
--   2. Whatever backdrop ends up there, a contrast pass re-colours the panel,
--      the decorative passes and the type itself so the result is never
--      invisible. No combination of Look and Background can silently fail.
-- The brightness is in the NAME on purpose. v0.6.0 shipped a "Charcoal" at
-- 0.11, which is 28/255 -- against black that is not a dark grey, it is black,
-- and picking it looked exactly like the control doing nothing. Every entry is
-- now far enough from its neighbours to be unmistakable, and the label says so.
local BACKGROUNDS = {
  ["Transparent (over footage)"] = { transparent = true },
  ["Black"]           = { 0.00, 0.00, 0.00 },
  ["Charcoal (18%)"]  = { 0.18, 0.18, 0.19 },
  ["Slate (40%)"]     = { 0.38, 0.39, 0.42 },
  ["Cream (94%)"]     = { 0.96, 0.94, 0.88 },
  ["White"]           = { 1.00, 1.00, 1.00 },
}
local BG_AUTO   = "Auto (match the Look)"
local BG_ORDER  = { BG_AUTO, "Transparent (over footage)",
                    "Black", "Charcoal (18%)", "Slate (40%)", "Cream (94%)", "White" }

-- "#1E3A5F" / "1e3a5f" -> 0.118, 0.227, 0.373. Anything else -> nil.
local function parseHexColor(s)
  s = trim(s or ""):gsub("^#", "")
  if not s:match("^%x%x%x%x%x%x$") then return nil end
  return tonumber(s:sub(1, 2), 16) / 255,
         tonumber(s:sub(3, 4), 16) / 255,
         tonumber(s:sub(5, 6), 16) / 255
end

local INK_LIGHT = { 1.00, 1.00, 1.00 }
local INK_DARK  = { 0.07, 0.07, 0.08 }

local function luminance(r, g, b) return 0.2126 * r + 0.7152 * g + 0.0722 * b end

-- Resolve the Background dropdown to a concrete entry. "Auto" defers to the
-- Look, which is what makes Drop Shadow / Outline / Box work out of the box.
-- A hex value, if it parses, beats the dropdown outright -- that is also the
-- fastest way for anyone to prove to themselves the control is live: type
-- FF0000 and the frame goes red.
local function resolveBackground(bgName, lookName, hex)
  local hr, hg, hb = parseHexColor(hex)
  if hr then
    return string.format("#%s", trim(hex):gsub("^#", ""):upper()), { hr, hg, hb }
  end
  if not bgName or bgName == BG_AUTO then
    bgName = (LOOKS[lookName or "None"] or {}).bg or "Transparent (over footage)"
  end
  return bgName, BACKGROUNDS[bgName] or BACKGROUNDS["Transparent (over footage)"]
end

-- Returns (elements, ink) for a Look drawn against a backdrop of luminance
-- backLum. backLum is nil for a transparent background -- we genuinely cannot
-- know what is underneath, so the Look's declared colours are left alone,
-- which is the correct behaviour over real footage.
-- Always returns COPIES; LOOKS is shared across runs and must not be mutated.
local MIN_PANEL_SEP = 0.15
local MIN_DECOR_SEP = 0.20
local MIN_INK_SEP   = 0.30

local function resolveLook(lookName, backLum)
  local spec = LOOKS[lookName or "None"] or {}
  local els = {}
  for i, e in ipairs(spec) do
    local c = {}
    for k, v in pairs(e) do c[k] = v end
    if e.offset then c.offset = { e.offset[1], e.offset[2] } end
    els[i] = c
  end
  local src = spec.baseColor or INK_LIGHT
  local ink = { src[1], src[2], src[3] }

  if backLum then
    local function flipTo(behind)
      return (behind > 0.5) and INK_DARK or INK_LIGHT
    end
    -- 1. a filled panel has to separate from the backdrop
    local panel
    for _, e in ipairs(els) do
      if e.shape == 2 and (e.a or 1) >= 0.5 then
        panel = e
        break
      end
    end
    if panel and math.abs(luminance(panel.r, panel.g, panel.b) - backLum) < MIN_PANEL_SEP then
      local f = flipTo(backLum)
      panel.r, panel.g, panel.b = f[1], f[2], f[3]
    end
    -- 2. the type has to separate from whatever it sits on
    local behind = panel and luminance(panel.r, panel.g, panel.b) or backLum
    if math.abs(luminance(ink[1], ink[2], ink[3]) - behind) < MIN_INK_SEP then
      local f = flipTo(behind)
      ink = { f[1], f[2], f[3] }
    end
    -- 3. each decorative pass is measured against the thing it actually shows
    --    up against. A shadow is offset and blurred, so it lands on the
    --    BACKDROP; an outline hugs the glyph, so it reads against the INK.
    --    Getting this backwards is how you end up with a white outline round
    --    white type, which is exactly as useless as a black box on black.
    local inkLum = luminance(ink[1], ink[2], ink[3])
    for _, e in ipairs(els) do
      local ref
      if e.shape == 0 then ref = backLum
      elseif e.shape == 1 then ref = inkLum end
      if ref and math.abs(luminance(e.r, e.g, e.b) - ref) < MIN_DECOR_SEP then
        local f = flipTo(ref)
        e.r, e.g, e.b = f[1], f[2], f[3]
      end
    end
  end
  return els, ink
end

-- Fallback for a font we have not measured.
local ADVANCE_EM    = 0.605
local LINEHEIGHT_EM = 1.42

local function fontMetrics(name)
  local f = FONTS[name]
  if f then return f.advance, f.lineHeight, f.style end
  return ADVANCE_EM, LINEHEIGHT_EM, "Bold"
end

local function wrapCount(words, charsPerLine)
  local lines, cur, longest = 1, 0, 0
  for _, w in ipairs(words) do
    local n = utf8len(w)
    if n > longest then longest = n end
    local add = (cur == 0) and n or (n + 1)
    if cur + add > charsPerLine and cur > 0 then
      lines = lines + 1
      cur = n
    else
      cur = cur + add
    end
  end
  return lines, longest
end

-- Returns the largest size whose wrapped block fits the layout box. lineCap
-- additionally refuses results taller than N lines, which is what keeps the
-- look editorial rather than a wall of text; if no size can satisfy the cap
-- we retry on height alone rather than failing.
local ABSOLUTE_MIN_SIZE = 0.020

local function fitPass(words, cfg, boxW, boxH, floor, lineCap)
  local adv, lh = fontMetrics(cfg.font)
  local size = cfg.maxSize
  while size >= floor do
    local em           = size * cfg.frameH
    local charsPerLine = math.floor(boxW / (adv * em))
    if charsPerLine >= 1 then
      local lines, longest = wrapCount(words, charsPerLine)
      if lines * lh * em <= boxH
         and longest <= charsPerLine
         and (not lineCap or lines <= lineCap) then
        return size, lines
      end
    end
    size = size - 0.002
  end
  return nil
end

-- Fitting the frame is a GUARANTEE, not a preference. The line cap and the
-- preset's minimum size are both tried first because they make the type look
-- editorial, but if a sentence cannot satisfy them it keeps shrinking rather
-- than spilling off frame.
local function autoFitSize(words, cfg, lineCap)
  local boxW = cfg.layoutWidth  * cfg.frameW
  local boxH = cfg.layoutHeight * cfg.frameH
  cfg.font = cfg.font or "Open Sans"
  local s, l = fitPass(words, cfg, boxW, boxH, cfg.minSize, lineCap)
  if s then return s, l end
  s, l = fitPass(words, cfg, boxW, boxH, ABSOLUTE_MIN_SIZE, nil)
  if s then return s, l end
  return ABSOLUTE_MIN_SIZE, nil
end

--------------------------------------------------------------------------------
-- 5. FUSION COMPOSITION GENERATOR
--------------------------------------------------------------------------------
-- Emits a complete Fusion .setting document. Verified against Resolve Studio
-- 21.0.4: TimelineItem:ImportFusionComp(path) REPLACES the clip's existing
-- composition in place (the comp name list does not grow), and stepped
-- BezierSplines written this way read back with exact values.

-- Serialise the extra shading passes for a Look, after resolveLook() has had
-- its say about contrast.
local function shadingInputs(els)
  if not els or #els == 0 then return "" end
  local out = {}
  for i, e in ipairs(els) do
    local n = i + 1                    -- element 1 is the fill
    local p = {}
    local function add(fmt, ...) p[#p + 1] = string.format("\t\t\t\t" .. fmt, ...) end
    add("Enabled%d = Input { Value = 1, },", n)
    add("ElementShape%d = Input { Value = %d, },", n, e.shape)
    add("Red%d = Input { Value = %.4f, },", n, e.r)
    add("Green%d = Input { Value = %.4f, },", n, e.g)
    add("Blue%d = Input { Value = %.4f, },", n, e.b)
    add("Alpha%d = Input { Value = %.4f, },", n, e.a or 1)
    add("PriorityBack%d = Input { Value = %d, },", n, e.back or 1)
    if e.offset then
      add("Offset%d = Input { Value = { %.4f, %.4f } },", n, e.offset[1], e.offset[2])
    end
    if e.softX then add("SoftnessX%d = Input { Value = %.3f, },", n, e.softX) end
    if e.softY then add("SoftnessY%d = Input { Value = %.3f, },", n, e.softY) end
    if e.thickness then add("Thickness%d = Input { Value = %.3f, },", n, e.thickness) end
    if e.extendH then add("ExtendHorizontal%d = Input { Value = %.3f, },", n, e.extendH) end
    if e.extendV then add("ExtendVertical%d = Input { Value = %.3f, },", n, e.extendV) end
    if e.round then add("Round%d = Input { Value = %.3f, },", n, e.round) end
    out[#out + 1] = table.concat(p, "\n")
  end
  return table.concat(out, "\n") .. "\n"
end

local function textPlusNode(name, cfg, styledText, r, g, b, extraInputs, applyLook)
  return string.format([[
		%s = TextPlus {
			CtrlWZoom = false,
			NameSet = true,
			Inputs = {
				GlobalIn = Input { Value = 0, },
				GlobalOut = Input { Value = %d, },
				Width = Input { Value = %d, },
				Height = Input { Value = %d, },
				UseFrameFormatSettings = Input { Value = 1, },
				LayoutType = Input { Value = 1, },
				Wrap = Input { Value = 1, },
				LayoutWidth = Input { Value = %.4f, },
				LayoutHeight = Input { Value = %.4f, },
				Center = Input { Value = { %.4f, %.4f } },
				StyledText = Input { Value = "%s", },
				Font = Input { Value = "%s", },
				Style = Input { Value = "%s", },
				Size = Input { Value = %.5f, },
				LineSpacingClone = Input { Value = %.3f, },
				Red1 = Input { Value = %.4f, },
				Green1 = Input { Value = %.4f, },
				Blue1 = Input { Value = %.4f, },
				Alpha1 = Input { Value = 1, },
				VerticalJustificationNew = Input { Value = 3, },
				HorizontalJustificationNew = Input { Value = 3, },
%s			},
		},
]],
    name, cfg.durFrames - 1, cfg.frameW, cfg.frameH,
    cfg.layoutWidth, cfg.layoutHeight,
    cfg.centerX, cfg.centerY,
    escapeSetting(styledText), cfg.font, cfg.fontStyle,
    cfg.size, cfg.lineSpacing,
    r, g, b, (extraInputs or "") .. (applyLook and shadingInputs(cfg.lookElements) or ""))
end

-- A solid backdrop laid under the whole comp. Present only when the Background
-- dropdown resolves to something other than transparent; without it the clip
-- stays an alpha-only overlay, which is what you want over footage.
--
-- Background's `Type` is a STRING enum -- "Solid", "Horizontal", "Vertical",
-- "FourCorner", ... -- NOT a number. v0.6.0 and v0.7.0 wrote Value = 0 here.
-- Fusion accepted the document without complaint, wired the node in correctly,
-- reported the input back as 0.0, and rendered PURE BLACK. That is why the
-- Background control looked dead for two releases. Proved by diffing this node
-- against a comp:AddTool("Background"), whose Type reads back "Solid", then
-- setting it live and re-grabbing a still: RGB 243/239/227 for Cream.
local function backgroundNode(cfg)
  return string.format([[
		TT_BG = Background {
			CtrlWZoom = false,
			NameSet = true,
			Inputs = {
				GlobalIn = Input { Value = 0, },
				GlobalOut = Input { Value = %d, },
				Width = Input { Value = %d, },
				Height = Input { Value = %d, },
				UseFrameFormatSettings = Input { Value = 1, },
				Type = Input { Value = "Solid", },
				TopLeftRed = Input { Value = %.4f, },
				TopLeftGreen = Input { Value = %.4f, },
				TopLeftBlue = Input { Value = %.4f, },
				TopLeftAlpha = Input { Value = 1, },
			},
		},
]], cfg.durFrames - 1, cfg.frameW, cfg.frameH,
    cfg.bgR, cfg.bgG, cfg.bgB)
end

-- The attribution line under a quote. It is a plain Text+ with no highlight,
-- parked below the type block using the block height auto fit already computed.
local ATTR_MIN_SIZE = 0.040     -- never smaller than 4% of frame height

-- "-New York Times" typed into a box renders as a mean little hyphen. Normalise
-- any leading dash (or none) to a proper em dash with a space.
local function attributionText(raw)
  local t = trim(raw or "")
  if t == "" then return "" end
  t = t:gsub("^" .. EMDASH .. "%s*", "")
  t = t:gsub("^[%-%s]+", "")
  return EMDASH .. " " .. t
end

local function attributionNode(cfg, text)
  local _, lh = fontMetrics(cfg.font)
  local blockH = (cfg.lines or 1) * lh * cfg.size          -- fraction of frame height
  local size   = cfg.size * 0.42
  if size < ATTR_MIN_SIZE then size = ATTR_MIN_SIZE end
  -- sit a clear line-gap below the bottom of the quote block, not touching it
  local attrH = lh * size
  local y = cfg.centerY - (blockH / 2) - (0.9 * size) - (attrH / 2)
  if y < 0.07 then y = 0.07 end
  return string.format([[
		TT_Attr = TextPlus {
			CtrlWZoom = false,
			NameSet = true,
			Inputs = {
				GlobalIn = Input { Value = 0, },
				GlobalOut = Input { Value = %d, },
				Width = Input { Value = %d, },
				Height = Input { Value = %d, },
				UseFrameFormatSettings = Input { Value = 1, },
				LayoutType = Input { Value = 1, },
				Wrap = Input { Value = 1, },
				LayoutWidth = Input { Value = %.4f, },
				LayoutHeight = Input { Value = 0.2000, },
				Center = Input { Value = { %.4f, %.4f } },
				StyledText = Input { Value = "%s", },
				Font = Input { Value = "%s", },
				Style = Input { Value = "%s", },
				Size = Input { Value = %.5f, },
				Red1 = Input { Value = %.4f, },
				Green1 = Input { Value = %.4f, },
				Blue1 = Input { Value = %.4f, },
				Alpha1 = Input { Value = 1, },
				VerticalJustificationNew = Input { Value = 3, },
				HorizontalJustificationNew = Input { Value = 3, },
			},
		},
		TT_AttrMerge = Merge {
			CtrlWZoom = false,
			NameSet = true,
			Inputs = {
				Background = Input { SourceOp = "TT_Merge", Source = "Output", },
				Foreground = Input { SourceOp = "TT_Attr", Source = "Output", },
				PerformDepthMerge = Input { Value = 0, },
			},
		},
]], cfg.durFrames - 1, cfg.frameW, cfg.frameH, cfg.layoutWidth,
    cfg.centerX, y, escapeSetting(text), cfg.font, cfg.fontStyle, size,
    cfg.attrR or 0.82, cfg.attrG or 0.82, cfg.attrB or 0.82)
end

local function bezierNode(name, keys, which)
  local parts = {}
  for _, k in ipairs(keys) do
    parts[#parts + 1] = string.format(
      "\t\t\t\t[%d] = { %.9f, Flags = { StepIn = true, StepOut = true } }",
      k.frame, (which == "start") and k.s or k.e)
  end
  return string.format([[
		%s = BezierSpline {
			SplineColor = { Red = 220, Green = 40, Blue = 40 },
			NameSet = true,
			KeyFrames = {
%s
			}
		},
]], name, table.concat(parts, ",\n"))
end

-- words: list of {word=, startFrame=, stopFrame=} in TIMELINE frames
-- clipStart: timeline frame the clip begins on
local function buildComp(displayText, words, clipStart, cfg)
  -- character offsets of each word inside displayText
  local total = utf8len(displayText)
  if total < 1 then total = 1 end

  local keys = {}
  -- A leading quotation mark shifts every word one character right. Count it
  -- rather than assuming, so smart quotes (multi-byte) work too.
  local cursor = utf8len(cfg.prefix or "")
  for i, w in ipairs(words) do
    local n = utf8len(w.word)
    local s = cursor
    local e = cursor + n
    cursor = e + 1             -- + the single space we join with
    local f = w.startFrame - clipStart
    if f < 0 then f = 0 end
    if f > cfg.durFrames - 1 then f = cfg.durFrames - 1 end
    -- keep frames strictly increasing so Fusion does not drop keys
    if #keys > 0 and f <= keys[#keys].frame then f = keys[#keys].frame + 1 end
    -- Pad the range half a character outward, into the spaces either side of
    -- the word. Fusion snaps Write On to whole characters and rounds UP, so a
    -- fraction that lands even 0.00005 of a character above a word boundary
    -- silently drops that word's first letter. (v0.1.0 emitted these at %.6f,
    -- which put 11 of 20 words fractionally over the line -- that is the
    -- "first letter stays white" bug.) Spaces render nothing, so padding into
    -- them is invisible, and consecutive words meet exactly at the space
    -- midpoint: no overlap, no gap, and immune to any rounding rule.
    local sFrac = (s <= 0)     and 0 or ((s - 0.5) / total)
    local eFrac = (e >= total) and 1 or ((e + 0.5) / total)
    if f <= cfg.durFrames - 1 then
      keys[#keys + 1] = { frame = f, s = sFrac, e = eFrac, i = i }
    end
  end
  if #keys == 0 then
    keys[1] = { frame = 0, s = 0, e = 0 }
  end
  -- hold the last word until the clip ends (stepped, so nothing more is needed)

  local hiExtra =
    '\t\t\t\tStart = Input { SourceOp = "TT_HiStart", Source = "Value", },\n' ..
    '\t\t\t\tEnd = Input { SourceOp = "TT_HiEnd", Source = "Value", },\n'

  local buf = {}
  buf[#buf + 1] = "{\n\tTools = ordered() {\n"
  if cfg.bgR then buf[#buf + 1] = backgroundNode(cfg) end
  -- The Look goes on the BASE layer only. TT_Hi paints one word on top; giving
  -- it its own box and shadow just double-darkens what TT_Base already drew.
  buf[#buf + 1] = textPlusNode("TT_Base", cfg, displayText,
                               cfg.baseR, cfg.baseG, cfg.baseB, nil, true)
  buf[#buf + 1] = textPlusNode("TT_Hi", cfg, displayText,
                               cfg.hiR, cfg.hiG, cfg.hiB, hiExtra)
  buf[#buf + 1] = bezierNode("TT_HiStart", keys, "start")
  buf[#buf + 1] = bezierNode("TT_HiEnd", keys, "end")
  buf[#buf + 1] = [[
		TT_Merge = Merge {
			CtrlWZoom = false,
			NameSet = true,
			Inputs = {
				Background = Input { SourceOp = "TT_Base", Source = "Output", },
				Foreground = Input { SourceOp = "TT_Hi", Source = "Output", },
				PerformDepthMerge = Input { Value = 0, },
			},
		},
]]
  local outSource = "TT_Merge"
  if cfg.attribution and cfg.attribution ~= "" then
    buf[#buf + 1] = attributionNode(cfg, cfg.attribution)
    outSource = "TT_AttrMerge"
  end
  if cfg.bgR then
    buf[#buf + 1] = string.format([[
		TT_BGMerge = Merge {
			CtrlWZoom = false,
			NameSet = true,
			Inputs = {
				Background = Input { SourceOp = "TT_BG", Source = "Output", },
				Foreground = Input { SourceOp = "%s", Source = "Output", },
				PerformDepthMerge = Input { Value = 0, },
			},
		},
]], outSource)
    outSource = "TT_BGMerge"
  end
  buf[#buf + 1] = string.format([[
		MediaOut1 = Saver {
			CtrlWZoom = false,
			Inputs = {
				Index = Input { Value = "0", },
				Input = Input { SourceOp = "%s", Source = "Output", },
			},
		}
	}
}
]], outSource)
  return table.concat(buf)
end

--------------------------------------------------------------------------------
-- 6. STYLE PRESETS
--------------------------------------------------------------------------------

local PRESETS = {
  ["Editorial"] = { font = "Open Sans", fontStyle = "Bold",
                    maxSize = 0.150, minSize = 0.045, lineSpacing = 1.0,
                    layoutWidth = 0.88, layoutHeight = 0.78, lineCap = 5 },
  ["Condensed"] = { font = "Open Sans", fontStyle = "Bold",
                    maxSize = 0.130, minSize = 0.040, lineSpacing = 0.92,
                    layoutWidth = 0.90, layoutHeight = 0.82, lineCap = 6 },
  ["Lower Third"] = { font = "Open Sans", fontStyle = "Bold",
                    maxSize = 0.075, minSize = 0.030, lineSpacing = 1.0,
                    layoutWidth = 0.70, layoutHeight = 0.25, lineCap = 3 },
}
local PRESET_ORDER = { "Editorial", "Condensed", "Lower Third" }

local COLORS = {
  ["Red"]    = { 0.92, 0.11, 0.14 },
  ["Yellow"] = { 1.00, 0.82, 0.10 },
  ["Cyan"]   = { 0.20, 0.85, 0.95 },
  ["Green"]  = { 0.30, 0.90, 0.35 },
  ["Magenta"]= { 0.95, 0.25, 0.75 },
}
local COLOR_ORDER = { "Red", "Yellow", "Cyan", "Green", "Magenta" }

--------------------------------------------------------------------------------
-- 7. TIMELINE WRITER
--------------------------------------------------------------------------------

-- Identify our exact item, not another clip with coincidentally equal timing.
local function itemId(item)
  local id = item and item:GetUniqueId()
  if not id or id == "" then error("Resolve did not identify the inserted clip.") end
  return id
end

local function trackOfItem(timeline, item)
  local target = itemId(item)
  for v = 1, timeline:GetTrackCount("video") do
    for _, it in ipairs(timeline:GetItemListInTrack("video", v) or {}) do
      if itemId(it) == target then return v end
    end
  end
  return nil
end

local function deleteItemVerified(timeline, item)
  -- Capture the identity before deletion: Resolve may invalidate the handle.
  local id = itemId(item)
  if timeline:DeleteClips({ item }, false) ~= true then
    return false, "Resolve refused to remove the temporary/failed Fusion clip."
  end
  for v = 1, timeline:GetTrackCount("video") do
    for _, it in ipairs(timeline:GetItemListInTrack("video", v) or {}) do
      if itemId(it) == id then
        return false, "Resolve reported deletion but the temporary/failed Fusion clip is still present."
      end
    end
  end
  return true
end

-- InsertFusionCompositionIntoTimeline performs a RIPPLE INSERT: it pushes
-- everything to the right of the insert point on every UNLOCKED track --
-- including audio and subtitles -- by the length of the inserted clip. Left
-- alone it walks the whole edit out of sync. Locked tracks are not rippled,
-- so TypeTrack locks every track except its destination for the duration of
-- generation, then puts the locks back exactly as it found them.
local TRACK_KINDS = { "video", "audio", "subtitle" }

-- TypeTrack drives In/Out itself to set each generator's exact duration, so a
-- run would otherwise wipe whatever the editor had marked -- including the very
-- marks that told it what to typeset. Snapshot, then put them back.
local function snapshotMarks(timeline)
  local m = timeline:GetMarkInOut()
  if type(m) ~= "table" then error("Cannot read timeline In/Out points; nothing was changed.") end
  local snap = {}
  for _, kind in ipairs({ "video", "audio" }) do
    if m[kind] then
      if (m[kind]["in"] ~= nil) ~= (m[kind].out ~= nil) then
        error("Complete or clear the " .. kind .. " In/Out points first. Resolve cannot reliably restore a single mark.")
      end
      snap[kind] = { ["in"] = m[kind]["in"], out = m[kind].out }
    end
  end
  return snap
end

-- Resolve's status return is not proof of the resulting timeline state.
-- Read back every mark operation, including no-op clears and restoration.
local function readMarksChecked(timeline)
  local ok, marks = pcall(function() return timeline:GetMarkInOut() end)
  if not ok or type(marks) ~= "table" then
    return nil, "Cannot read timeline In/Out points."
  end
  for _, kind in ipairs({ "video", "audio" }) do
    if marks[kind] ~= nil and type(marks[kind]) ~= "table" then
      return nil, "Cannot read " .. kind .. " In/Out points."
    end
  end
  return marks
end

local function hasMarks(marks, kind)
  local v = marks[kind] or {}
  return v["in"] ~= nil or v.out ~= nil
end

local function describeMarks(marks)
  if not marks then return "unreadable" end
  local parts = {}
  for _, kind in ipairs({ "video", "audio" }) do
    local v = marks[kind] or {}
    parts[#parts + 1] = kind .. "=" .. tostring(v["in"]) .. ".." .. tostring(v.out)
  end
  return table.concat(parts, ", ")
end

local function clearMarksVerified(timeline)
  local marks, err = readMarksChecked(timeline)
  if not marks then return false, err end
  if not hasMarks(marks, "video") and not hasMarks(marks, "audio") then return true end
  local ok, status = pcall(function() return timeline:ClearMarkInOut("all") end)
  marks, err = readMarksChecked(timeline)
  if not marks then return false, err end
  -- Some contexts refuse the combined operation. Clear only what remains,
  -- then verify both kinds; never proceed with an unverified audio range.
  for _, kind in ipairs({ "video", "audio" }) do
    if hasMarks(marks, kind) then
      pcall(function() timeline:ClearMarkInOut(kind) end)
    end
  end
  marks, err = readMarksChecked(timeline)
  if not marks then return false, err end
  if hasMarks(marks, "video") or hasMarks(marks, "audio") then
    return false, "Could not clear timeline In/Out points (combined call "
      .. (ok and tostring(status) or "raised an error") .. "; remaining "
      .. describeMarks(marks) .. "). No unverified insert will be attempted."
  end
  return true
end

local function setMarksVerified(timeline, a, b, kind)
  local ok, status = pcall(function() return timeline:SetMarkInOut(a, b, kind) end)
  local marks, err = readMarksChecked(timeline)
  if not marks then return false, err end
  local v = marks[kind] or {}
  if v["in"] ~= a or v.out ~= b then
    return false, "Could not set " .. kind .. " In/Out points (requested "
      .. tostring(a) .. ".." .. tostring(b) .. "; call "
      .. (ok and tostring(status) or "raised an error") .. "; read back "
      .. describeMarks(marks) .. ")."
  end
  return true
end

local function restoreMarks(timeline, snap)
  local errors = {}
  local cleared, clearError = clearMarksVerified(timeline)
  if not cleared then errors[#errors + 1] = clearError end
  for _, kind in ipairs({ "video", "audio" }) do
    local v = snap and snap[kind]
    if v and v["in"] ~= nil and v.out ~= nil then
      local ok, err = setMarksVerified(timeline, v["in"], v.out, kind)
      if not ok then errors[#errors + 1] = "Restoration: " .. err end
    end
  end
  local current, err = readMarksChecked(timeline)
  if not current then errors[#errors + 1] = err
  else
    for _, kind in ipairs({ "video", "audio" }) do
      local wanted, actual = (snap and snap[kind]) or {}, current[kind] or {}
      if wanted["in"] ~= actual["in"] or wanted.out ~= actual.out then
        errors[#errors + 1] = "Restored " .. kind .. " In/Out points do not match the original marks."
      end
    end
  end
  return errors
end

local function snapshotLocks(timeline)
  local snap = {}
  for _, kind in ipairs(TRACK_KINDS) do
    snap[kind] = {}
    for i = 1, timeline:GetTrackCount(kind) do
      local locked = timeline:GetIsTrackLocked(kind, i)
      if type(locked) ~= "boolean" then error("Cannot read " .. kind .. " track locks; nothing was changed.") end
      snap[kind][i] = locked
    end
  end
  return snap
end

local function restoreLocks(timeline, snap)
  local errors = {}
  for _, kind in ipairs(TRACK_KINDS) do
    for i, wasLocked in ipairs(snap[kind] or {}) do
      local ok, value = pcall(function()
        if timeline:SetTrackLock(kind, i, wasLocked) ~= true then return false end
        return timeline:GetIsTrackLocked(kind, i) == wasLocked
      end)
      if not ok or value ~= true then
        errors[#errors + 1] = "Could not restore " .. kind .. " track " .. i .. " lock."
      end
    end
  end
  return errors
end

local function lockAllExcept(timeline, destVideoTrack)
  for _, kind in ipairs(TRACK_KINDS) do
    for i = 1, timeline:GetTrackCount(kind) do
      local isDest = (kind == "video" and i == destVideoTrack)
      if timeline:SetTrackLock(kind, i, not isDest) ~= true
          or timeline:GetIsTrackLocked(kind, i) ~= not isDest then
        error("Could not protect " .. kind .. " track " .. i .. "; generation stopped.")
      end
    end
  end
end

local function protectSourceTracks(timeline)
  -- Protect EVERY existing clip before the destination is even known. A probe
  -- that ignores its marks must never split/ripple an occupied video track.
  -- This requires a completely empty destination, not a new timeline.
  for _, kind in ipairs(TRACK_KINDS) do
    for i = 1, timeline:GetTrackCount(kind) do
      local protect = kind ~= "video"
      if kind == "video" then
        local items = timeline:GetItemListInTrack(kind, i)
        if type(items) ~= "table" then error("Cannot inspect video track " .. i .. " before the destination probe.") end
        protect = #items > 0
      end
      if protect then
        if timeline:SetTrackLock(kind, i, true) ~= true
            or timeline:GetIsTrackLocked(kind, i) ~= true then
          error("Could not protect " .. kind .. " track " .. i .. " before the destination probe.")
        end
      end
    end
  end
end

-- Mark coordinates are relative, item coordinates absolute. Verify the marks
-- BEFORE insertion, then verify all three item measurements afterwards.
local function setVideoRangeVerified(timeline, startF, stopF)
  local origin = timeline:GetStartFrame()
  local a, b = startF - origin, stopF - origin - 1
  if not validFrame(a) or not validFrame(b) or b < a then
    error("Refusing an invalid Fusion clip range.")
  end
  local cleared, clearError = clearMarksVerified(timeline)
  if not cleared then error(clearError) end
  local set, setError = setMarksVerified(timeline, a, b, "video")
  if not set then error(setError .. " No clip was inserted.") end
  local marks, err = readMarksChecked(timeline)
  if not marks then error(err) end
  if hasMarks(marks, "audio") then
    error("Unexpected audio In/Out points after setting the video range; no clip was inserted.")
  end
end

local function verifyItemRange(item, startF, stopF)
  return item:GetStart() == startF and item:GetEnd() == stopF
      and item:GetDuration() == stopF - startF
end

-- The caller owns `pending`, so even a thrown API error leaves cleanup enough
-- information to remove the exact item. No other clip is ever deleted.
local function insertVerified(timeline, startF, stopF, state)
  setVideoRangeVerified(timeline, startF, stopF)
  local item = timeline:InsertFusionCompositionIntoTimeline()
  if not item then
    error("Resolve refused the Fusion insert. Select an unlocked, completely empty destination video track. "
      .. "Clear previous typography yourself or use Add Empty Video Track and select it in Resolve; no new timeline is needed.")
  end
  state.pending = item
  local cleared, clearError = clearMarksVerified(timeline)
  if not cleared then error(clearError) end
  if not verifyItemRange(item, startF, stopF) then
    error(string.format("Resolve inserted the wrong clip range (requested %d-%d; received %s-%s, duration %s).",
      startF, stopF - 1, tostring(item:GetStart()), tostring(item:GetEnd()), tostring(item:GetDuration())))
  end
  return item
end

-- Resolve exposes no destination-selector getter. Keep this probe short,
-- verify its exact identity and deletion, and include it in protected cleanup.
local function probeDestinationTrack(timeline, state)
  local at = timeline:GetEndFrame() + 48
  if not validFrame(at) or not validFrame(at + 24) then error("Timeline end is invalid; cannot safely detect the destination track.") end
  local item = insertVerified(timeline, at, at + 24, state)
  local v = trackOfItem(timeline, item)
  local removed, err = deleteItemVerified(timeline, item)
  if not removed then error(err) end
  state.pending = nil
  if not v then error("Could not determine the destination video track.") end
  return v
end

-- ImportFusionComp intermittently no-ops when called immediately after the
-- insert that created the clip -- it returns a Composition object but the comp
-- is left as the bare generator (MediaOut1 only). Retrying the identical import
-- on the identical clip a moment later always works, so this is a settle race,
-- not a malformed document. Never trust the return value: verify the tools
-- actually landed, and retry if they did not.
-- expectText is the StyledText the imported comp must actually contain.
-- Checking merely that a TT_Base node exists is not enough: if the clip already
-- holds a comp from an earlier run, that check passes on the STALE comp and the
-- failed import goes unnoticed. (Found exactly that way while testing v0.4.0.)
local function connectedFrom(tool, inputIndex, name)
  local input = tool and tool:FindMainInput(inputIndex)
  local output = input and input:GetConnectedOutput()
  local source = output and output:GetTool()
  return source and source.Name == name
end

local function compIsComplete(comp, expectText, cfg)
  if not comp then return false end
  local base, hi = comp:FindTool("TT_Base"), comp:FindTool("TT_Hi")
  if not base or not hi or tostring(base:GetInput("StyledText")) ~= expectText
      or tostring(hi:GetInput("StyledText")) ~= expectText then return false end
  if cfg and (base:GetInput("GlobalIn") ~= 0
      or base:GetInput("GlobalOut") ~= cfg.durFrames - 1) then return false end
  local merge = comp:FindTool("TT_Merge")
  if not connectedFrom(merge, 1, "TT_Base") or not connectedFrom(merge, 2, "TT_Hi") then return false end
  local source = "TT_Merge"
  if cfg and cfg.attribution and cfg.attribution ~= "" then
    local attr = comp:FindTool("TT_Attr")
    local attrMerge = comp:FindTool("TT_AttrMerge")
    if not attr or tostring(attr:GetInput("StyledText")) ~= cfg.attribution
        or not connectedFrom(attrMerge, 1, source)
        or not connectedFrom(attrMerge, 2, "TT_Attr") then return false end
    source = "TT_AttrMerge"
  end
  if cfg and cfg.bgR then
    local bg = comp:FindTool("TT_BGMerge")
    if not connectedFrom(bg, 1, "TT_BG") or not connectedFrom(bg, 2, source) then return false end
    source = "TT_BGMerge"
  end
  return connectedFrom(comp:FindTool("MediaOut1"), 1, source)
end

local function importCompVerified(item, path, expectText, attempts, cfg)
  local want = tostring(expectText or "")
  for attempt = 1, (attempts or 4) do
    item:ImportFusionComp(path)
    -- Some Resolve versions append a composition, others replace in place.
    -- Find and ACTIVATE the complete import instead of assuming index 1.
    local names = item:GetFusionCompNameList() or {}
    for i = #names, 1, -1 do
      local comp = item:GetFusionCompByName(names[i])
      local ok, complete = pcall(compIsComplete, comp, want, cfg)
      if ok and complete then
        local active = item:LoadFusionCompByName(names[i])
        local loaded, verified = pcall(compIsComplete, active, want, cfg)
        if loaded and verified then return true, attempt end
      end
    end
    sleep(0.25 * attempt)
  end
  return false
end

local function trackIsClearForRanges(timeline, trackIndex, ranges)
  local items = timeline:GetItemListInTrack("video", trackIndex) or {}
  if #items > 0 then return false, items[1] end
  return true
end

--------------------------------------------------------------------------------
-- 8. MAIN GENERATE
--------------------------------------------------------------------------------

local function generate(opts, log)
  local pm       = resolve:GetProjectManager()
  local project  = pm:GetCurrentProject()
  if not project then return false, "No project is open." end
  local timeline = project:GetCurrentTimeline()
  if not timeline then return false, "No timeline is open." end

  if resolve:OpenPage("edit") ~= true then return false, "Could not open Resolve's Edit page." end

  local fps = tonumber(timeline:GetSetting("timelineFrameRate"))
  if not fps or fps ~= fps or fps <= 0 or fps > 240 then
    return false, "Cannot read a valid timeline frame rate; nothing was changed."
  end
  local frameW = tonumber(project:GetSetting("timelineResolutionWidth")) or 1920
  local frameH = tonumber(project:GetSetting("timelineResolutionHeight")) or 1080
  local tlStart = timeline:GetStartFrame()

  ------------------------------------------------------------------ read
  local subs, subtitleError = readSubtitleTrack(timeline, opts.subtitleTrack)
  if not subs then return false, subtitleError end
  if #subs == 0 then
    return false, "Subtitle track " .. opts.subtitleTrack .. " has no subtitle items."
  end
  log(string.format("Read %d subtitle items at %.3f fps.", #subs, fps))

  ------------------------------------------------------------------ range
  -- Snapshot the marks BEFORE anything reads or writes them.
  local marksOK, markSnapshot = pcall(snapshotMarks, timeline)
  if not marksOK then return false, tostring(markSnapshot) end
  local rStart, rStop, rLabel
  if opts.range == RANGE_INOUT then
    rStart, rStop = markRange(markSnapshot, tlStart)
    if not rStart then
      return false, "No In/Out points are set on this timeline.\n"
        .. "Mark the section where the quote is read (I and O on the Edit page), "
        .. "then run again -- or set Range back to \"Whole timeline\"."
    end
    rLabel = "In/Out points"
  elseif opts.range == RANGE_CLIP then
    local item = timeline.GetCurrentVideoItem and timeline:GetCurrentVideoItem()
    if not item then
      return false, "No clip under the playhead on the current video track.\n"
        .. "Park the playhead over the clip of the quote being read, then run again."
    end
    rStart, rStop = item:GetStart(), item:GetEnd()
    rLabel = string.format("clip \"%s\"", tostring(item:GetName()):sub(1, 40))
  end

  local ranged
  subs, ranged = filterToRange(subs, rStart, rStop)
  if ranged then
    log(string.format("Range: %s, frames %d-%d -- %d subtitle items in range.",
                      rLabel, rStart, rStop - 1, #subs))
    if #subs == 0 then
      return false, "No subtitle items fall inside that range. Nothing was written."
    end
  end

  local valid, timingError = validateSubtitleRanges(subs, tlStart, fps, opts.maxSeconds)
  if not valid then return false, timingError end

  ------------------------------------------------------------------ group
  local groups = groupSentences(subs, {
    maxWords   = opts.maxWords,
    maxChars   = opts.maxChars,
    maxSeconds = opts.maxSeconds,
    gapSeconds = opts.gapSeconds,
    fps        = fps,
  })
  log(string.format("Grouped into %d typography events.", #groups))
  do
    local warn = limitReport(groups, opts)
    if warn then log(warn) end
  end
  if #groups == 0 then return false, "Grouping produced no events." end

  ------------------------------------------------------------------ preflight
  local ranges = {}
  for _, g in ipairs(groups) do
    ranges[#ranges + 1] = { start = g.start, stop = g.stop }
  end

  do
    local bgName, bgSpec = resolveBackground(opts.background, opts.look, opts.backgroundHex)
    if bgSpec and bgSpec.transparent then
      log(string.format("Look: %s, transparent background (nothing is drawn behind "
                        .. "the type -- an empty track will read as black).",
                        opts.look or "None"))
    else
      log(string.format("Look: %s, background %s = RGB %.3f/%.3f/%.3f, written as the "
                        .. "TT_BG node. The clip is opaque and covers anything below it.",
                        opts.look or "None", bgName, bgSpec[1], bgSpec[2], bgSpec[3]))
    end
  end

  local tmpFiles, state = {}, {}
  local made, destTrack = 0, nil
  local locksOK, lockSnapshot = pcall(snapshotLocks, timeline)
  if not locksOK then return false, tostring(lockSnapshot) end
  local runTag = tostring(os.time()) .. "_" .. tostring({}):gsub("[^%w]", "")

  -- EVERY mutation, including the destination probe and track locking, belongs
  -- to this protected block. Cleanup below runs on every return/error path.
  local runOK, runErr = pcall(function()
  protectSourceTracks(timeline)
  destTrack = probeDestinationTrack(timeline, state)
  log("Destination video track detected: V" .. destTrack)

  local clear, blocker = trackIsClearForRanges(timeline, destTrack, ranges)
  if not clear then
    error(string.format(
      "V%d contains a clip (\"%s\"). TypeTrack requires a completely empty destination "
      .. "so Resolve's ripple insert cannot move or split existing clips.\n\n"
      .. "Click \"Add Empty Video Track\" below, then in the Edit page timeline "
      .. "header click the destination selector so it points at that new empty "
      .. "track, then press Generate again.",
      destTrack, tostring(blocker:GetName())))
  end

  ------------------------------------------------------------------ build
  local preset = PRESETS[opts.preset] or PRESETS["Editorial"]
  local hi     = COLORS[opts.color] or COLORS["Red"]
  lockAllExcept(timeline, destTrack)

  for gi, g in ipairs(groups) do
    local words = estimateWordTimes(g)

    local displayWords = {}
    for _, w in ipairs(words) do
      displayWords[#displayWords + 1] = opts.uppercase and w.word:upper() or w.word
    end
    -- Quote mode wraps the sentence in typographic quotes. The marks are part
    -- of the string the highlight indexes into, so the prefix length is passed
    -- through to the key builder rather than guessed at.
    local prefix, suffix = "", ""
    if opts.quoteMode then
      prefix, suffix = OPENQUOTE, CLOSEQUOTE
    end
    local displayText = prefix .. table.concat(displayWords, " ") .. suffix
    local wordsForKeys = {}
    for i, w in ipairs(words) do
      wordsForKeys[i] = { word = displayWords[i], startFrame = w.startFrame, stopFrame = w.stopFrame }
    end

    local durFrames = g.stop - g.start

    local cfg = {
      durFrames   = durFrames,
      frameW      = frameW,
      frameH      = frameH,
      layoutWidth = preset.layoutWidth,
      layoutHeight= preset.layoutHeight,
      centerX     = 0.5,
      -- "Center text" off drops the type block into the lower third instead
      centerY     = opts.centerText and 0.5 or 0.28,
      font        = opts.font or preset.font,
      fontStyle   = select(3, fontMetrics(opts.font or preset.font)),
      look        = opts.look,
      prefix      = prefix,
      attribution = opts.quoteMode and attributionText(opts.attribution) or "",
      lineSpacing = preset.lineSpacing,
      minSize     = preset.minSize,
      maxSize     = preset.maxSize,
      size        = preset.maxSize,
      baseR = 1.0, baseG = 1.0, baseB = 1.0,
      hiR = hi[1], hiG = hi[2], hiB = hi[3],
    }

    -- Backdrop first, then let the contrast pass colour everything against it.
    local bgName, bgSpec = resolveBackground(opts.background, opts.look, opts.backgroundHex)
    local backLum
    if bgSpec and not bgSpec.transparent then
      backLum = luminance(bgSpec[1], bgSpec[2], bgSpec[3])
      cfg.bgR, cfg.bgG, cfg.bgB = bgSpec[1], bgSpec[2], bgSpec[3]
    end
    cfg.bgName = bgName
    local els, ink = resolveLook(opts.look, backLum)
    cfg.lookElements = els
    cfg.baseR, cfg.baseG, cfg.baseB = ink[1], ink[2], ink[3]
    -- The attribution sits BELOW the type block, so it lands on the backdrop
    -- rather than on the Look's panel. Colour it against the backdrop.
    local attrGrey = ((backLum or 0) > 0.5) and 0.35 or 0.82
    cfg.attrR, cfg.attrG, cfg.attrB = attrGrey, attrGrey, attrGrey

    -- An attribution line needs headroom, so fit the quote into a shorter box.
    if cfg.attribution ~= "" then
      cfg.layoutHeight = cfg.layoutHeight * 0.72
    end
    if opts.autoFit then
      cfg.size, cfg.lines = autoFitSize(displayWords, cfg, preset.lineCap)
    end
    if not cfg.lines then
      local adv = fontMetrics(cfg.font)
      cfg.lines = (wrapCount(displayWords,
        math.floor((cfg.layoutWidth * frameW) / (adv * cfg.size * frameH))))
    end

    local settingText = buildComp(displayText, wordsForKeys, g.start, cfg)

    -- unique path per clip, so nothing can be served from a stale read
    local tmp = pathJoin(tempDir(), string.format("typetrack_%s_%03d.setting", runTag, gi))
    tmpFiles[#tmpFiles + 1] = tmp
    local fh = io.open(tmp, "w")
    if not fh then error("Cannot write temp file: " .. tmp) end
    fh:write(settingText)
    fh:close()

    local item = insertVerified(timeline, g.start, g.stop, state)
    local ok, attempt = importCompVerified(item, tmp, displayText, 4, cfg)
    if not ok then error("Fusion typography import failed verification after four attempts; stopped this run.") end
    if not verifyItemRange(item, g.start, g.stop) then
      error("Fusion import changed the clip range; stopped this run.")
    end
    item:SetName("TT " .. displayText:sub(1, 40))
    item:SetClipColor("Orange")
    made = made + 1
    state.pending = nil
    if attempt > 1 then
      log(string.format("  [%d/%d] imported on attempt %d", gi, #groups, attempt))
    end

    if gi % 5 == 0 or gi == #groups then
      log(string.format("  %d/%d built...", gi, #groups))
    end
  end

  end)   -- pcall
  local cleanupErrors = {}
  if state.pending then
    local ok, removed, err = pcall(deleteItemVerified, timeline, state.pending)
    if not ok or not removed then
      cleanupErrors[#cleanupErrors + 1] = (ok and err or tostring(removed))
        .. " Inspect the destination track and timeline end for the leftover blank clip."
    end
  end
  -- Keep restoration independent: one failed cleanup operation must not prevent
  -- the remaining locks/marks from being restored.
  local function cleanup(fn, label)
    local ok, errors = pcall(fn)
    if not ok then cleanupErrors[#cleanupErrors + 1] = label .. ": " .. tostring(errors)
    else for _, e in ipairs(errors or {}) do cleanupErrors[#cleanupErrors + 1] = e end end
  end
  cleanup(function() return restoreLocks(timeline, lockSnapshot) end, "Track lock restoration failed")
  cleanup(function() return restoreMarks(timeline, markSnapshot) end, "In/Out restoration failed")
  for _, f in ipairs(tmpFiles) do pcall(os.remove, f) end

  -- The source subtitles would otherwise burn in on top of the typography.
  if runOK and #cleanupErrors == 0 and opts.hideSubs and made > 0 then
    if timeline:SetTrackEnable("subtitle", opts.subtitleTrack, false) then
      log(string.format("Hid subtitle track %d (re-enable it from the track header).",
                        opts.subtitleTrack))
    end
  end

  if not runOK or #cleanupErrors > 0 then
    return false, string.format(
      "Stopped. %d verified typography clip(s) remain. %s%s",
      made, not runOK and tostring(runErr) or "Generation finished, but cleanup needs attention.",
      #cleanupErrors > 0 and ("\nCLEANUP NEEDS ATTENTION:\n" .. table.concat(cleanupErrors, "\n")) or "\nTemporary/failed clips removed; original track locks and In/Out points restored.")
  end
  return true, string.format("Done. %d verified typography clips created on V%d.", made, destTrack)
end

--------------------------------------------------------------------------------
-- 9. UI
--------------------------------------------------------------------------------

local function main()
  if not resolve then
    print("TypeTrack must be run from inside DaVinci Resolve.")
    return
  end
  local pm = resolve:GetProjectManager()
  local project = pm and pm:GetCurrentProject()
  local timeline = project and project:GetCurrentTimeline()
  if not timeline then
    print("TypeTrack: open a project and a timeline first.")
    return
  end

  local subCount = timeline:GetTrackCount("subtitle") or 0
  local subNames, subTrackNames = {}, {}
  for i = 1, subCount do
    local name = timeline:GetTrackName("subtitle", i) or ("Subtitle " .. i)
    subTrackNames[i] = name
    subNames[#subNames + 1] = string.format("%d: %s", i, name)
  end
  if #subNames == 0 then subNames[1] = "(no subtitle tracks)" end
  local sourceTimelineId = timeline:GetUniqueId()

  local ui   = fu.UIManager
  local disp = bmd.UIDispatcher(ui)

  local win = disp:AddWindow({
    ID = "TypeTrackWin",
    WindowTitle = TT.NAME .. " " .. TT.VERSION,
    Geometry = { 200, 200, 480, 690 },
    ui:VGroup{
      ID = "root",
      ui:Label{ Text = "AUTOMATIC EDITORIAL TYPOGRAPHY",
                Alignment = { AlignHCenter = true },
                StyleSheet = "font-size: 15px; font-weight: bold;" },

      ui:HGroup{ Weight = 0, ui:Label{ Text = "Source Subtitle Track", Weight = 0.4 },
        ui:ComboBox{ ID = "SubTrack", Weight = 0.45 },
        ui:Button{ ID = "RefreshSubs", Text = "Refresh", Weight = 0.15 } },

      ui:HGroup{ Weight = 0, ui:Label{ Text = "Range", Weight = 0.5 },
        ui:ComboBox{ ID = "Range", Weight = 0.5 } },

      ui:HGroup{ Weight = 0, ui:Label{ Text = "Style Preset", Weight = 0.5 },
        ui:ComboBox{ ID = "Preset", Weight = 0.5 } },

      ui:HGroup{ Weight = 0, ui:Label{ Text = "Font", Weight = 0.5 },
        ui:ComboBox{ ID = "Font", Weight = 0.5 } },

      ui:HGroup{ Weight = 0, ui:Label{ Text = "Look", Weight = 0.5 },
        ui:ComboBox{ ID = "Look", Weight = 0.5 } },

      ui:HGroup{ Weight = 0, ui:Label{ Text = "Background", Weight = 0.5 },
        ui:ComboBox{ ID = "Background", Weight = 0.5 } },

      ui:HGroup{ Weight = 0, ui:Label{ Text = "   or hex colour", Weight = 0.5 },
        ui:LineEdit{ ID = "BgHex", Weight = 0.5,
                     PlaceholderText = "e.g. 1E3A5F -- overrides the above" } },

      ui:HGroup{ Weight = 0, ui:Label{ Text = "Highlight Colour", Weight = 0.5 },
        ui:ComboBox{ ID = "Color", Weight = 0.5 } },

      -- These are SAFETY VALVES for run-on speech, not sentence choppers. They
      -- are deliberately generous so a normal sentence is never cut in half;
      -- auto fit shrinks the type to suit instead.
      ui:HGroup{ Weight = 0, ui:Label{ Text = "Maximum Words", Weight = 0.5 },
        ui:SpinBox{ ID = "MaxWords", Minimum = 3, Maximum = 80, Value = 32, Weight = 0.5 } },

      ui:HGroup{ Weight = 0, ui:Label{ Text = "Maximum Characters", Weight = 0.5 },
        ui:SpinBox{ ID = "MaxChars", Minimum = 20, Maximum = 600, Value = 220, Weight = 0.5 } },

      ui:HGroup{ Weight = 0, ui:Label{ Text = "Maximum Duration (sec)", Weight = 0.5 },
        ui:DoubleSpinBox{ ID = "MaxSecs", Minimum = 1, Maximum = 60, Value = 15, Weight = 0.5 } },

      ui:HGroup{ Weight = 0, ui:Label{ Text = "Break on Pause (sec)", Weight = 0.5 },
        ui:DoubleSpinBox{ ID = "GapSecs", Minimum = 0.1, Maximum = 5, Value = 0.7, Weight = 0.5 } },

      ui:CheckBox{ ID = "AutoFit",   Text = "Auto Fit type size", Checked = true, Weight = 0 },
      ui:CheckBox{ ID = "Uppercase", Text = "Uppercase",          Checked = true, Weight = 0 },
      ui:CheckBox{ ID = "Center",    Text = "Center text",        Checked = true, Weight = 0 },
      ui:CheckBox{ ID = "HideSubs",  Text = "Hide source subtitles after generating",
                   Checked = true, Weight = 0 },
      ui:CheckBox{ ID = "QuoteMode", Text = "Quote marks", Checked = false, Weight = 0 },
      ui:HGroup{ Weight = 0, ui:Label{ Text = "Attribution", Weight = 0.5 },
        ui:LineEdit{ ID = "Attrib", Weight = 0.5,
                     PlaceholderText = "e.g. STAVER (same on every clip)" } },

      ui:HGroup{ Weight = 0,
        ui:Button{ ID = "ResetLimits", Text = "Reset Limits" },
        ui:Button{ ID = "AddTrack", Text = "Add Empty Video Track" },
        ui:Button{ ID = "Preview",  Text = "Preview Grouping" },
      },
      ui:Button{ ID = "Go", Text = "GENERATE TYPOGRAPHY", Weight = 0 },
      ui:TextEdit{ ID = "Log", ReadOnly = true, Weight = 1,
                   PlaceholderText = "Status" },
    },
  })

  local itm = win:GetItems()
  for _, n in ipairs(subNames)     do itm.SubTrack:AddItem(n) end
  for _, n in ipairs(RANGE_ORDER)  do itm.Range:AddItem(n)    end
  for _, n in ipairs(PRESET_ORDER) do itm.Preset:AddItem(n)   end
  for _, n in ipairs(FONT_ORDER)   do itm.Font:AddItem(n)     end
  for _, n in ipairs(LOOK_ORDER)   do itm.Look:AddItem(n)     end
  for _, n in ipairs(BG_ORDER)     do itm.Background:AddItem(n) end
  for _, n in ipairs(COLOR_ORDER)  do itm.Color:AddItem(n)    end

  -- Append to the status box and let the UI repaint. StepLoop's signature has
  -- varied between Fusion builds, so try it defensively and carry on if absent.
  local function log(msg)
    itm.Log:Append(tostring(msg))
    pcall(function() disp:StepLoop(0) end)
  end

  -- Refresh against the CURRENT timeline, even when this window has stayed
  -- open while the editor deletes/recreates subtitles or switches timelines.
  -- Style and grouping controls are deliberately left alone.
  local function refreshSubtitleTracks()
    local manager = resolve:GetProjectManager()
    local currentProject = manager and manager:GetCurrentProject()
    local tl = currentProject and currentProject:GetCurrentTimeline()
    if not tl then return nil, "Open a project and timeline first." end
    local id = tl:GetUniqueId()
    local count = tl:GetTrackCount("subtitle") or 0
    local names, labels = {}, {}
    for i = 1, count do
      names[i] = tl:GetTrackName("subtitle", i) or ("Subtitle " .. i)
      labels[i] = string.format("%d: %s", i, names[i])
    end
    local changed = id ~= sourceTimelineId or #names ~= #subTrackNames
    for i, name in ipairs(names) do if name ~= subTrackNames[i] then changed = true end end
    if changed then
      local selected = 0
      local oldName = id == sourceTimelineId and subTrackNames[itm.SubTrack.CurrentIndex + 1]
      if oldName then
        local found, matches = nil, 0
        for i, name in ipairs(names) do
          if name == oldName then found, matches = i, matches + 1 end
        end
        if matches == 1 then selected = found - 1 end
      end
      itm.SubTrack:Clear()
      if count == 0 then itm.SubTrack:AddItem("(no subtitle tracks)")
      else for _, label in ipairs(labels) do itm.SubTrack:AddItem(label) end end
      itm.SubTrack.CurrentIndex = selected
      subTrackNames, sourceTimelineId = names, id
      log("Subtitle track list refreshed for the current timeline.")
    end
    if count == 0 then return nil, "This timeline has no subtitle tracks." end
    return tl, nil, changed and count > 1
  end

  local function collect()
    return {
      subtitleTrack = itm.SubTrack.CurrentIndex + 1,
      range         = RANGE_ORDER[itm.Range.CurrentIndex + 1],
      preset        = PRESET_ORDER[itm.Preset.CurrentIndex + 1],
      color         = COLOR_ORDER[itm.Color.CurrentIndex + 1],
      maxWords      = itm.MaxWords.Value,
      maxChars      = itm.MaxChars.Value,
      maxSeconds    = itm.MaxSecs.Value,
      gapSeconds    = itm.GapSecs.Value,
      autoFit       = itm.AutoFit.Checked,
      uppercase     = itm.Uppercase.Checked,
      centerText    = itm.Center.Checked,
      hideSubs      = itm.HideSubs.Checked,
      font          = FONT_ORDER[itm.Font.CurrentIndex + 1],
      look          = LOOK_ORDER[itm.Look.CurrentIndex + 1],
      background    = BG_ORDER[itm.Background.CurrentIndex + 1],
      backgroundHex = itm.BgHex.Text,
      quoteMode     = itm.QuoteMode.Checked,
      attribution   = itm.Attrib.Text,
    }
  end

  function win.On.TypeTrackWin.Close(ev) disp:ExitLoop() end

  function win.On.RefreshSubs.Clicked(ev)
    local _, err = refreshSubtitleTracks()
    if err then log(err) end
  end

  -- A mouse wheel over a SpinBox silently changes it, and a low limit chops
  -- quotes in half. One click puts all four back.
  function win.On.ResetLimits.Clicked(ev)
    itm.MaxWords.Value = LIMIT_DEFAULTS["Maximum Words"]
    itm.MaxChars.Value = LIMIT_DEFAULTS["Maximum Characters"]
    itm.MaxSecs.Value  = LIMIT_DEFAULTS["Maximum Duration"]
    itm.GapSecs.Value  = 0.7
    log("Limits reset to defaults: 32 words / 220 characters / 15s / 0.7s pause.")
  end

  function win.On.AddTrack.Clicked(ev)
    local manager = resolve:GetProjectManager()
    local currentProject = manager and manager:GetCurrentProject()
    local tl = currentProject and currentProject:GetCurrentTimeline()
    if not tl then log("Open a project and timeline first.") return end
    if tl:AddTrack("video") ~= true then log("Resolve could not add the video track.") return end
    log("Added video track V" .. tl:GetTrackCount("video")
        .. ". Now click that track's destination selector in the Edit page timeline header.")
  end

  function win.On.Preview.Clicked(ev)
    itm.Log.PlainText = ""
    local tl, err, needsSelection = refreshSubtitleTracks()
    if not tl then log(err) return end
    if needsSelection then log("Check the refreshed source track selection, then press Preview again.") return end
    local o = collect()
    local fps = tonumber(tl:GetSetting("timelineFrameRate")) or 24.0
    local subs, subtitleError = readSubtitleTrack(tl, o.subtitleTrack)
    if not subs then log(subtitleError) return end
    if #subs == 0 then log("No subtitle items on that track.") return end
    local rStart, rStop, rLabel
    if o.range == RANGE_INOUT then
      local ok, marks = pcall(snapshotMarks, tl)
      if not ok then log(tostring(marks)) return end
      rStart, rStop = markRange(marks, tl:GetStartFrame())
      if not rStart then
        log("No In/Out points are set. Mark the section with I and O, then preview again.")
        return
      end
      rLabel = "In/Out points"
    elseif o.range == RANGE_CLIP then
      local item = tl.GetCurrentVideoItem and tl:GetCurrentVideoItem()
      if not item then
        log("No clip under the playhead on the current video track.")
        return
      end
      rStart, rStop = item:GetStart(), item:GetEnd()
      rLabel = string.format("clip \"%s\"", tostring(item:GetName()):sub(1, 40))
    end
    local ranged
    subs, ranged = filterToRange(subs, rStart, rStop)
    if ranged then
      log(string.format("Range: %s, frames %d-%d -- %d subtitle items in range.\n",
                        rLabel, rStart, rStop - 1, #subs))
      if #subs == 0 then log("Nothing falls inside that range.") return end
    end
    local valid, timingError = validateSubtitleRanges(subs, tl:GetStartFrame(), fps, o.maxSeconds)
    if not valid then log(timingError) return end
    local gs = groupSentences(subs, { maxWords = o.maxWords, maxChars = o.maxChars,
      maxSeconds = o.maxSeconds, gapSeconds = o.gapSeconds, fps = fps })
    log(string.format("%d subtitle items -> %d events\n", #subs, #gs))
    local warn = limitReport(gs, o)
    if warn then log(warn) end
    for i, g in ipairs(gs) do
      local t = o.uppercase and g.text:upper() or g.text
      log(string.format("%3d  [%6d-%6d  %4.1fs]  %s", i, g.start, g.stop,
        (g.stop - g.start) / fps, t))
      if i >= 40 then log("  ... (truncated)") break end
    end
  end

  function win.On.Go.Clicked(ev)
    itm.Log.PlainText = ""
    local tl, err, needsSelection = refreshSubtitleTracks()
    if not tl then log(err) return end
    if needsSelection then log("Check the refreshed source track selection, then press Generate again.") return end
    for _, id in ipairs({ "Go", "Preview", "AddTrack", "RefreshSubs" }) do itm[id].Enabled = false end
    local ok, success, msg = pcall(generate, collect(), log)
    if not ok then
      log("ERROR: " .. tostring(success))
    elseif not success then
      log("\nSTOPPED\n" .. tostring(msg))
    else
      log("\n" .. tostring(msg))
    end
    for _, id in ipairs({ "Go", "Preview", "AddTrack", "RefreshSubs" }) do itm[id].Enabled = true end
  end

  win:Show()
  disp:RunLoop()
  win:Hide()
end

main()

