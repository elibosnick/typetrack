-- Offline test harness for TypeTrack's pure logic.
-- Loads TypeTrack.lua with the trailing main() call stripped, then appends
-- assertions into the SAME chunk so the file-scope locals are in scope.

local src = assert(io.open(arg[1] or "TypeTrack.lua")):read("*a")
src = src:gsub("\nmain%(%)%s*$", "\n")

local TESTS = [[
--============================ test body =====================================
local fails, passes = 0, 0
local function ok(cond, name, extra)
  if cond then passes = passes + 1
  else fails = fails + 1; print("FAIL: " .. name .. (extra and ("  -> " .. tostring(extra)) or "")) end
end

---------------------------------------------------------------- utf8len
ok(utf8len("SHE DID NOT LIE, STAVER SAID.") == 29, "utf8len ascii")
ok(utf8len("CAF" .. string.char(195,137)) == 4, "utf8len 2-byte")
ok(utf8len(string.char(226,128,148)) == 1, "utf8len 3-byte em dash")

---------------------------------------------------------------- escaping
ok(escapeSetting('a"b') == 'a\\"b', "escape quote", escapeSetting('a"b'))
ok(escapeSetting("a\nb") == "a\\nb", "escape newline")
ok(escapeSetting("a\\b") == "a\\\\b", "escape backslash")

---------------------------------------------------------------- sentence end
ok(endsSentence("ordering pizza.") == true,  "endsSentence period")
ok(endsSentence('he said "no!"') == true,    "endsSentence bang+quote")
ok(endsSentence("and then we get a") == false, "endsSentence none")
ok(softBreak("wait" .. string.char(226,128,148)) == true, "softBreak em dash")

---------------------------------------------------------------- grouping
local fps = 24
local subs = {
  { text = "And then we get a",   start = 1000, stop = 1024 },
  { text = "scene of fucking",    start = 1024, stop = 1048 },
  { text = "Krishna",             start = 1048, stop = 1060 },
  { text = "ordering pizza.",     start = 1060, stop = 1096 },
  { text = "She did",             start = 1200, stop = 1212 },
  { text = "not lie,",            start = 1212, stop = 1230 },
  { text = "Staver said.",        start = 1230, stop = 1260 },
}
local gs = groupSentences(subs, { maxWords = 20, maxChars = 140,
                                  maxSeconds = 7, gapSeconds = 0.7, fps = fps })
ok(#gs == 2, "grouped into 2 sentences", #gs)
ok(gs[1].text == "And then we get a scene of fucking Krishna ordering pizza.",
   "group 1 text", gs[1].text)
ok(gs[1].start == 1000 and gs[1].stop == 1096, "group 1 bounds")
ok(gs[2].text == "She did not lie, Staver said.", "group 2 text", gs[2].text)
ok(gs[2].start == 1200 and gs[2].stop == 1260, "group 2 bounds")

-- max-words limit forces a split even without punctuation
local long = {}
for i = 1, 12 do
  long[i] = { text = "word" .. i .. " word" .. i, start = 100 + i * 10, stop = 110 + i * 10 }
end
local gl = groupSentences(long, { maxWords = 6, maxChars = 999,
                                  maxSeconds = 99, gapSeconds = 9, fps = fps })
ok(#gl == 4, "maxWords splits", #gl)
for i, g in ipairs(gl) do ok(#g.words <= 6, "group " .. i .. " respects maxWords", #g.words) end

-- a long pause breaks the group
local gapped = {
  { text = "one two",   start = 0,   stop = 24 },
  { text = "three four", start = 100, stop = 124 },
}
local gg = groupSentences(gapped, { maxWords = 30, maxChars = 999,
                                    maxSeconds = 99, gapSeconds = 0.7, fps = 24 })
ok(#gg == 2, "pause splits groups", #gg)

---------------------------------------------------------------- range
-- GetMarkInOut returns frames RELATIVE to timeline start with an INCLUSIVE
-- out; subtitle frames are absolute. Get that conversion wrong and you typeset
-- the wrong section, silently.
do
  local a, b = markRange({ video = { ["in"] = 120, out = 260 } }, 86400)
  ok(a == 86520, "in point converts to an absolute frame", a)
  ok(b == 86661, "out point is inclusive, so stop is out+1", b)
  ok(markRange({ video = {} }, 86400) == nil, "no marks -> no range")
  ok(markRange({ audio = { ["in"] = 1, out = 2 } }, 0) == nil,
     "audio-only marks do not count as a video range")
  ok(markRange(nil, 0) == nil, "nil is handled")
  ok(select(1, markRange({ video = { ["in"] = 0, out = 0 } }, 0)) == 0,
     "a one-frame range at frame 0 is still a range")

  local items = {
    { text = "before",   start = 100, stop = 200 },
    { text = "straddle", start = 190, stop = 260 },  -- overlaps the in point
    { text = "inside",   start = 300, stop = 400 },
    { text = "straddle2",start = 480, stop = 560 },  -- overlaps the out point
    { text = "after",    start = 600, stop = 700 },
  }
  local kept, ranged = filterToRange(items, 250, 500)
  ok(ranged == true, "a range was applied")
  ok(#kept == 3, "overlapping items are kept, not just contained ones", #kept)
  ok(kept[1].text == "straddle" and kept[3].text == "straddle2",
     "the straddling fragments survive so the sentence is not chopped")
  local all, none = filterToRange(items, nil, nil)
  ok(none == false and #all == 5, "no range means no filtering")
  ok(#(select(1, filterToRange(items, 900, 1000))) == 0, "a range past the end keeps nothing")
  -- touching but not overlapping must NOT be kept
  ok(#(select(1, filterToRange({ { start = 100, stop = 200 } }, 200, 300))) == 0,
     "an item that ends exactly at the in point is out")
  ok(#(select(1, filterToRange({ { start = 300, stop = 400 } }, 200, 300))) == 0,
     "an item that starts exactly at the out point is out")

  ok(RANGE_ORDER[1] == RANGE_WHOLE, "whole timeline is the default")
  ok(#RANGE_ORDER == 3, "three range modes", #RANGE_ORDER)
end

---------------------------------------------------------------- limit reporting
-- A sentence chopped mid-clause by a low limit looked like a grouping bug.
-- Every split now records WHICH limit did it, and says so.
do
  local one = { { text = "one two three four five six seven eight nine ten.",
                  start = 0, stop = 240 } }
  local o = { maxWords = 3, maxChars = 999, maxSeconds = 99, gapSeconds = 9, fps = 24 }
  local g = groupSentences(one, o)
  ok(#g == 1, "a single subtitle item is never split", #g)

  local many = {}
  for i = 1, 6 do many[i] = { text = "alpha bravo", start = (i-1)*24, stop = i*24 } end
  local byWords = groupSentences(many, { maxWords = 4, maxChars = 999,
                                         maxSeconds = 99, gapSeconds = 9, fps = 24 })
  ok(byWords[1].cutBy == "Maximum Words", "word limit is named", tostring(byWords[1].cutBy))
  local r = limitReport(byWords, { maxWords = 4, maxChars = 999, maxSeconds = 99 })
  ok(r and r:find("Maximum Words", 1, true) ~= nil, "report names the limit")
  ok(r:find("currently 4", 1, true) ~= nil, "report quotes the current value")
  ok(r:find("default 32", 1, true) ~= nil, "and the default")

  local byChars = groupSentences(many, { maxWords = 99, maxChars = 20,
                                         maxSeconds = 99, gapSeconds = 9, fps = 24 })
  ok(byChars[1].cutBy == "Maximum Characters", "char limit is named", tostring(byChars[1].cutBy))
  ok(select(1, limitReport(byChars, { maxWords = 99, maxChars = 20, maxSeconds = 99 }))
       :find("Maximum Characters", 1, true) ~= nil, "char report names the limit")

  local bySecs = groupSentences(many, { maxWords = 99, maxChars = 999,
                                        maxSeconds = 1, gapSeconds = 9, fps = 24 })
  ok(bySecs[1].cutBy == "Maximum Duration", "duration limit is named", tostring(bySecs[1].cutBy))

  -- and a clean run says nothing at all
  local clean = groupSentences(many, { maxWords = 99, maxChars = 999,
                                       maxSeconds = 99, gapSeconds = 9, fps = 24 })
  for i, gg in ipairs(clean) do ok(gg.cutBy == nil, "clean group " .. i .. " has no cut reason") end
  ok(limitReport(clean, { maxWords = 99, maxChars = 999, maxSeconds = 99 }) == nil,
     "no note when no limit fired")

  -- the defaults the Reset button restores must match the UI defaults
  ok(LIMIT_DEFAULTS["Maximum Words"] == 32, "reset default: words")
  ok(LIMIT_DEFAULTS["Maximum Characters"] == 220, "reset default: characters")
  ok(LIMIT_DEFAULTS["Maximum Duration"] == 15, "reset default: duration")
end

---------------------------------------------------------------- word timing
local wt = estimateWordTimes(gs[2])
ok(#wt == 6, "6 word timings", #wt)
ok(wt[1].word == "She" and wt[6].word == "said.", "word order")
ok(wt[1].startFrame == 1200, "first word starts at group start", wt[1].startFrame)
ok(wt[#wt].stopFrame == 1260, "last word ends at group end", wt[#wt].stopFrame)
local mono = true
for i = 2, #wt do
  if wt[i].startFrame < wt[i-1].startFrame then mono = false end
  if wt[i].stopFrame <= wt[i].startFrame then mono = false end
end
ok(mono, "word times monotonic and non-empty")
-- every word must fall inside its own source subtitle item
ok(wt[1].startFrame >= 1200 and wt[2].stopFrame <= 1212, "words anchored to item 1")
ok(wt[3].startFrame >= 1212 and wt[4].stopFrame <= 1230, "words anchored to item 2")

---------------------------------------------------------------- auto fit
local cfg = { frameW = 1920, frameH = 1080, layoutWidth = 0.88, layoutHeight = 0.80,
              maxSize = 0.150, minSize = 0.045 }
local sz, lines = autoFitSize({"SHE","DID","NOT","LIE,","STAVER","SAID."}, cfg)
ok(sz > 0.10, "short sentence gets large type", sz)
local many = {}
for i = 1, 40 do many[i] = "LONGISHWORD" end
local sz2 = autoFitSize(many, cfg)
ok(sz2 < sz, "long sentence gets smaller type", sz2 .. " vs " .. sz)
ok(sz2 >= cfg.minSize, "never below minSize", sz2)
-- calibration check: the measured case must wrap to 2 lines at Size 0.14
local l14 = select(1, wrapCount({"SHE","DID","NOT","LIE,","STAVER","SAID."},
                                math.floor((0.88*1920) / (0.54 * 0.14 * 1080))))
ok(l14 == 2, "metric model reproduces the measured 2-line wrap", l14)

---------------------------------------------------------------- comp builder
local words = {}
for i, w in ipairs(wt) do
  words[i] = { word = w.word:upper(), startFrame = w.startFrame, stopFrame = w.stopFrame }
end
local ccfg = {
  durFrames = 60, frameW = 1920, frameH = 1080,
  layoutWidth = 0.88, layoutHeight = 0.80, centerX = 0.5, centerY = 0.5,
  font = "Open Sans", fontStyle = "Bold", lineSpacing = 1.0, size = 0.14,
  baseR = 1, baseG = 1, baseB = 1, hiR = 0.92, hiG = 0.11, hiB = 0.14,
}
local comp = buildComp("SHE DID NOT LIE, STAVER SAID.", words, 1200, ccfg)
ok(comp:find("TT_Base", 1, true) ~= nil, "comp has base text node")
ok(comp:find("TT_Hi ", 1, true) ~= nil or comp:find("TT_Hi =", 1, true) ~= nil, "comp has highlight node")
ok(comp:find("TT_HiStart", 1, true) ~= nil, "comp has start spline")
ok(comp:find("TT_HiEnd", 1, true) ~= nil, "comp has end spline")
ok(comp:find("MediaOut1", 1, true) ~= nil, "comp has MediaOut")
ok(comp:find("StepIn = true", 1, true) ~= nil, "keys are stepped")
ok(select(2, comp:gsub("StyledText", "")) == 2, "exactly two StyledText inputs")

-- the generated document must be valid Lua table syntax (that is what Fusion parses)
local chunk, err = loadstring("return " .. comp)
ok(chunk ~= nil, "generated .setting parses as a Lua table", err)

-- keyframe values must be increasing fractions inside [0,1]
local prev = -1
local nkeys = 0
for f, v in comp:gmatch("%[(%d+)%] = { ([%d%.]+),") do
  local fv = tonumber(v)
  ok(fv >= 0 and fv <= 1, "key fraction in range", fv)
  nkeys = nkeys + 1
end
ok(nkeys == 12, "12 keyframes (6 words x 2 splines)", nkeys)

-- first key must be frame 0 and start-fraction 0
ok(comp:find("%[0%] = { 0%.000000") ~= nil, "first start key is 0 at frame 0")

---------------------------------------------------------------- REGRESSION: highlight padding
-- v0.1.0 emitted exact word boundaries at %.6f. Fusion snaps Write On to whole
-- characters and rounds UP, so ~half the words lost their first letter.
-- Keys must now sit half a character INSIDE the surrounding spaces.
local S3 = "AAA BBB CCC"                 -- 11 chars: AAA=0..3 BBB=4..7 CCC=8..11
local c3 = buildComp(S3, {
  { word = "AAA", startFrame = 0,  stopFrame = 10 },
  { word = "BBB", startFrame = 10, stopFrame = 20 },
  { word = "CCC", startFrame = 20, stopFrame = 30 } }, 0, ccfg)
local starts, ends = {}, {}
do
  local segA, segB = c3:match("(TT_HiStart = BezierSpline.-)(TT_HiEnd = BezierSpline.*)")
  for v in segA:gmatch("%[%d+%] = { ([%d%.]+),") do starts[#starts + 1] = tonumber(v) end
  for v in segB:gmatch("%[%d+%] = { ([%d%.]+),") do ends[#ends + 1] = tonumber(v) end
end
ok(#starts == 3 and #ends == 3, "3 start keys and 3 end keys", #starts .. "/" .. #ends)
local N3 = 11
ok(math.abs(starts[1] - 0) < 1e-9,           "first word starts at exactly 0", starts[1])
ok(math.abs(starts[2] - 3.5/N3) < 1e-9,      "middle word start padded into preceding space", starts[2])
ok(math.abs(ends[2]   - 7.5/N3) < 1e-9,      "middle word end padded into following space", ends[2])
ok(math.abs(ends[3] - 1) < 1e-9,             "last word ends at exactly 1", ends[3])
-- consecutive words must meet exactly: no overlap, no gap
ok(math.abs(ends[1] - starts[2]) < 1e-12,    "word 1 end meets word 2 start")
ok(math.abs(ends[2] - starts[3]) < 1e-12,    "word 2 end meets word 3 start")
-- and every interior key must be a clean half-integer of a character, so no
-- amount of decimal rounding can push it across a character boundary
-- The safety property: no interior key may sit near a character boundary,
-- because that is where decimal rounding flipped v0.1.0 to the wrong letter.
local function distToBoundary(x)
  return math.abs(x - math.floor(x + 0.5))
end
for i = 2, #starts do
  ok(distToBoundary(starts[i] * N3) > 0.4,
     "start key " .. i .. " sits clear of a character boundary", starts[i] * N3)
end
for i = 1, #ends - 1 do
  ok(distToBoundary(ends[i] * N3) > 0.4,
     "end key " .. i .. " sits clear of a character boundary", ends[i] * N3)
end
ok(c3:find("%.%d%d%d%d%d%d%d%d%d") ~= nil, "keys emitted at 9dp, not 6")

---------------------------------------------------------------- REGRESSION: auto fit metrics
-- Fitted against real renders at 960x540, layout width 0.88:
--   Size 0.06 -> 3 lines, 0.08 -> 4 lines, 0.10 -> 6 lines
local REAL = "IF THE BERNSTEIN BEARS WERE THE BEARS IN QUESTION, THEN THE QUESTION "
          .. "ONLY BECAME WHICH BEARS WERE THE BERNSTEIN BEARS?"
local realWords = {}
for w in REAL:gmatch("%S+") do realWords[#realWords + 1] = w end
ok(#REAL == 118, "calibration sentence is 118 chars", #REAL)
local function linesAt(size, frameW, frameH, boxW)
  local cpl = math.floor((boxW * frameW) / (ADVANCE_EM * size * frameH))
  return (wrapCount(realWords, cpl))
end
ok(linesAt(0.06, 960, 540, 0.88) == 3, "model reproduces 3 lines at 0.06", linesAt(0.06, 960, 540, 0.88))
ok(linesAt(0.08, 960, 540, 0.88) == 4, "model reproduces 4 lines at 0.08", linesAt(0.08, 960, 540, 0.88))
ok(linesAt(0.10, 960, 540, 0.88) == 6, "model reproduces 6 lines at 0.10", linesAt(0.10, 960, 540, 0.88))
ok(math.abs(LINEHEIGHT_EM - 1.42) < 1e-9, "measured line pitch 1.42 em", LINEHEIGHT_EM)

-- the sentence that overflowed the frame in v0.1.0 must now fit inside it
local fitCfg = { frameW = 1920, frameH = 1080, layoutWidth = 0.88,
                 layoutHeight = 0.78, maxSize = 0.150, minSize = 0.045 }
local fsz, flines = autoFitSize(realWords, fitCfg, 5)
local cpl = math.floor((fitCfg.layoutWidth * 1920) / (ADVANCE_EM * fsz * 1080))
local gotLines = (wrapCount(realWords, cpl))
local blockH = gotLines * LINEHEIGHT_EM * fsz * 1080
ok(blockH <= fitCfg.layoutHeight * 1080,
   "20-word sentence now fits the safe box", string.format("%.0fpx of %.0fpx", blockH, fitCfg.layoutHeight * 1080))
ok(gotLines <= 5, "line cap respected", gotLines)
ok(fsz < 0.12, "auto fit stepped the size down", fsz)
-- a short sentence must still get big type
local shortSz = autoFitSize({"SHE","DID","NOT","LIE,","STAVER","SAID."}, fitCfg, 5)
ok(shortSz > fsz, "short sentence gets larger type than long one", shortSz .. " vs " .. fsz)

---------------------------------------------------------------- REGRESSION: whole quote stays whole
-- Eli's real subtitle items. At 24fps the sentence spans 169 frames = 7.04s,
-- which the old 7-second default chopped in half mid-clause. With the v0.3.0
-- safety-valve defaults it must survive as ONE event.
local bern = {
  { text = "If the Bernstein Bears were the bears in", start = 47,  stop = 101 },
  { text = "question, then the question",             start = 101, stop = 161 },
  { text = "which bears were the Bernstein Bears?",   start = 163, stop = 216 },
}
local DEFAULTS = { maxWords = 32, maxChars = 220, maxSeconds = 15, gapSeconds = 0.7, fps = 24 }
local bg = groupSentences(bern, DEFAULTS)
ok(#bg == 1, "whole quote stays as one event on the defaults", #bg)
ok(bg[1] and bg[1].text:sub(-20) == "the Bernstein Bears?",
   "group runs through to the question mark", bg[1] and ("..." .. bg[1].text:sub(-24)))
ok(bg[1] and bg[1].start == 47 and bg[1].stop == 216, "group spans the whole quote")
-- and the old default really did split it, so this test is meaningful
local oldSplit = groupSentences(bern, { maxWords = 20, maxChars = 140,
                                        maxSeconds = 7, gapSeconds = 0.7, fps = 24 })
ok(#oldSplit == 2, "the v0.2.0 defaults did split it (test is load-bearing)", #oldSplit)

---------------------------------------------------------------- REGRESSION: fit is a guarantee
-- Fitting inside frame must never be traded away, no matter how long the line.
local hugeWords = {}
for i = 1, 60 do hugeWords[i] = "ABSOLUTELY" end
local hugeCfg = { frameW = 1920, frameH = 1080, layoutWidth = 0.88,
                  layoutHeight = 0.78, maxSize = 0.150, minSize = 0.045 }
local hsz = autoFitSize(hugeWords, hugeCfg, 5)
local hcpl = math.floor((hugeCfg.layoutWidth * 1920) / (ADVANCE_EM * hsz * 1080))
local hlines = (wrapCount(hugeWords, hcpl))
ok(hcpl >= 1, "pathological sentence still yields a usable line width", hcpl)
ok(hlines * LINEHEIGHT_EM * hsz * 1080 <= hugeCfg.layoutHeight * 1080,
   "60-word sentence still fits inside frame",
   string.format("%d lines at size %.3f", hlines, hsz))
ok(hsz < hugeCfg.minSize, "fit guarantee overrode the preset minimum", hsz)
-- every sentence length from short to absurd must fit
for n = 1, 80, 7 do
  local ws = {}
  for i = 1, n do ws[i] = "MISUNDERSTANDING" end
  local sz = autoFitSize(ws, hugeCfg, 5)
  local cpl2 = math.floor((hugeCfg.layoutWidth * 1920) / (ADVANCE_EM * sz * 1080))
  local ln = (wrapCount(ws, cpl2))
  ok(ln * LINEHEIGHT_EM * sz * 1080 <= hugeCfg.layoutHeight * 1080,
     "fits at " .. n .. " long words", string.format("%d lines @ %.3f", ln, sz))
end

---------------------------------------------------------------- fonts
ok(fontMetrics("Times New Roman") == 0.792, "Times New Roman advance measured")
ok(select(3, fontMetrics("Impact")) == "Regular", "Impact ships a Regular weight only")
ok(fontMetrics("Nonexistent Font") == ADVANCE_EM, "unknown font falls back")
-- a wide serif must produce more lines than a narrow sans at the same size
local fcfgT = { frameW=1920, frameH=1080, layoutWidth=0.88, layoutHeight=0.78,
                maxSize=0.150, minSize=0.045, font="Times New Roman" }
local fcfgO = { frameW=1920, frameH=1080, layoutWidth=0.88, layoutHeight=0.78,
                maxSize=0.150, minSize=0.045, font="Open Sans" }
local szT = autoFitSize(realWords, fcfgT, 5)
local szO = autoFitSize(realWords, fcfgO, 5)
ok(szT < szO, "Times New Roman is sized down relative to Open Sans",
   string.format("%.3f vs %.3f", szT, szO))
-- and every shipped font must still fit the frame
for _, fname in ipairs(FONT_ORDER) do
  local c = { frameW=1920, frameH=1080, layoutWidth=0.88, layoutHeight=0.78,
              maxSize=0.150, minSize=0.045, font=fname }
  local sz = autoFitSize(realWords, c, 5)
  local adv, lh = fontMetrics(fname)
  local cpl3 = math.floor((0.88*1920) / (adv * sz * 1080))
  local ln3 = (wrapCount(realWords, cpl3))
  ok(ln3 * lh * sz * 1080 <= 0.78 * 1080, "fits in " .. fname,
     string.format("%d lines @ %.3f", ln3, sz))
end

---------------------------------------------------------------- looks
local lookCfg = {
  durFrames = 60, frameW = 1920, frameH = 1080, layoutWidth = 0.88,
  layoutHeight = 0.78, centerX = 0.5, centerY = 0.5, lines = 2,
  font = "Open Sans", fontStyle = "Bold", lineSpacing = 1.0, size = 0.10,
  baseR = 1, baseG = 1, baseB = 1, hiR = 0.92, hiG = 0.11, hiB = 0.14,
}
-- mirrors what generate() does: resolve the Look against its backdrop first
local function setLook(cfg, lname, bgName)
  local resolvedName, bgSpec = resolveBackground(bgName, lname)
  local backLum
  cfg.bgR, cfg.bgG, cfg.bgB = nil, nil, nil
  if bgSpec and not bgSpec.transparent then
    backLum = luminance(bgSpec[1], bgSpec[2], bgSpec[3])
    cfg.bgR, cfg.bgG, cfg.bgB = bgSpec[1], bgSpec[2], bgSpec[3]
  end
  local els, ink = resolveLook(lname, backLum)
  cfg.look, cfg.bgName, cfg.lookElements = lname, resolvedName, els
  cfg.baseR, cfg.baseG, cfg.baseB = ink[1], ink[2], ink[3]
  return backLum
end

for _, lname in ipairs(LOOK_ORDER) do
  setLook(lookCfg, lname)
  local lc = buildComp("HELLO THERE", {
    { word = "HELLO", startFrame = 0,  stopFrame = 20 },
    { word = "THERE", startFrame = 20, stopFrame = 40 } }, 0, lookCfg)
  ok(loadstring("return " .. lc) ~= nil, "look '" .. lname .. "' parses")
  if lname == "None" then
    ok(lc:find("Enabled2", 1, true) == nil, "look None adds no shading elements")
  else
    ok(lc:find("Enabled2", 1, true) ~= nil, "look '" .. lname .. "' enables element 2")
    ok(lc:find("PriorityBack2", 1, true) ~= nil, "look '" .. lname .. "' draws behind")
  end
end
-- The Look must be written to the BASE layer only. Putting it on TT_Hi as well
-- draws the box and shadow twice, double-darkening a semi-transparent box.
setLook(lookCfg, "Background Box")
local one = buildComp("HELLO THERE", { { word="HELLO", startFrame=0, stopFrame=20 },
                                       { word="THERE", startFrame=20, stopFrame=40 } }, 0, lookCfg)
ok(select(2, one:gsub("Enabled2 = Input", "")) == 1,
   "shading element written exactly once, not once per Text+ node",
   select(2, one:gsub("Enabled2 = Input", "")))
local baseSeg = one:match("(TT_Base = TextPlus.-)TT_Hi = TextPlus")
ok(baseSeg and baseSeg:find("Enabled2", 1, true) ~= nil, "the Look is on TT_Base")

-- Paper and Yellow Box must darken the type so it reads on a light panel
for _, ln in ipairs({ "Paper (white box)", "Yellow Box" }) do
  ok(LOOKS[ln].baseColor ~= nil, ln .. " inverts the text colour")
  ok(LOOKS[ln].baseColor[1] < 0.2, ln .. " text is dark", LOOKS[ln].baseColor[1])
  ok(LOOKS[ln][1].r > 0.9, ln .. " panel is light", LOOKS[ln][1].r)
end
ok(LOOK_ORDER[2] == "Paper (white box)",
   "a look that reads on black is offered first", LOOK_ORDER[2])

---------------------------------------------------------------- attribution polish
ok(attributionText("-New York Times") == EMDASH .. " New York Times",
   "leading hyphen becomes an em dash", attributionText("-New York Times"))
ok(attributionText("  New York Times ") == EMDASH .. " New York Times", "bare name gets a dash")
ok(attributionText(EMDASH .. " NYT") == EMDASH .. " NYT", "existing em dash not doubled")
ok(attributionText("") == "", "empty stays empty")
ok(attributionText(nil) == "", "nil stays empty")

-- the line must be legible and must not collide with the quote block
do
  local acfg = {
    durFrames = 100, frameW = 1920, frameH = 1080, layoutWidth = 0.88,
    layoutHeight = 0.56, centerX = 0.5, centerY = 0.5,
    font = "Helvetica Neue", fontStyle = "Bold", lineSpacing = 1.0,
    size = 0.084, lines = 5, attribution = EMDASH .. " New York Times",
  }
  local node = attributionNode(acfg, acfg.attribution)
  local sz = tonumber(node:match("Size = Input { Value = ([%d%.]+)"))
  local cy = tonumber(node:match("Center = Input { Value = { [%d%.]+, ([%d%.]+)"))
  ok(sz >= ATTR_MIN_SIZE, "attribution never smaller than the floor", sz)
  ok(sz >= 0.040, "attribution is readable at 1080 (>=43px)", sz * 1080)
  local _, lh = fontMetrics(acfg.font)
  local blockBottom = acfg.centerY - (acfg.lines * lh * acfg.size) / 2
  local attrTop = cy + (lh * sz) / 2
  ok(attrTop < blockBottom, "attribution sits clear below the quote, not touching",
     string.format("attrTop %.4f vs blockBottom %.4f", attrTop, blockBottom))
  ok(blockBottom - attrTop > 0.015, "with a real gap",
     string.format("%.4f of frame height", blockBottom - attrTop))
  ok(cy > 0.05, "attribution stays on screen", cy)
end
-- v0.4.0 put it at 0.75 grey and 45%; both were too timid
ok(select(2, attributionNode({ durFrames=10, frameW=1920, frameH=1080, layoutWidth=0.88,
   centerX=0.5, centerY=0.5, size=0.084, lines=5, font="Open Sans", fontStyle="Bold" },
   "X"):gsub("0%.7500", "")) == 0, "old dim grey no longer hard-coded")

setLook(lookCfg, "Box + Shadow")
local bs = buildComp("HELLO THERE", { { word="HELLO", startFrame=0, stopFrame=20 },
                                      { word="THERE", startFrame=20, stopFrame=40 } }, 0, lookCfg)
ok(bs:find("Enabled3", 1, true) ~= nil, "Box + Shadow uses two shading elements")
setLook(lookCfg, "None")

---------------------------------------------------------------- backgrounds
-- The v0.5.0 complaint: everything below Yellow Box "doesn't work". They were
-- dark elements over black. No Look/Background pair may now be invisible.
local BEHIND_ALWAYS = 0.30   -- must match MIN_INK_SEP

-- every Look declares the backdrop it needs, and Auto uses it
for _, lname in ipairs(LOOK_ORDER) do
  ok(LOOKS[lname].bg ~= nil, "look '" .. lname .. "' declares a backdrop")
  ok(BACKGROUNDS[LOOKS[lname].bg] ~= nil,
     "look '" .. lname .. "' names a real backdrop", tostring(LOOKS[lname].bg))
  local nm = resolveBackground(nil, lname)
  ok(nm == LOOKS[lname].bg, "Auto picks the look's own backdrop for " .. lname, nm)
end

-- the four dark Looks must NOT default to a dark backdrop any more
for _, lname in ipairs({ "Drop Shadow", "Outline", "Background Box", "Box + Shadow" }) do
  local _, spec = resolveBackground(nil, lname)
  ok(not spec.transparent, lname .. " gets a solid backdrop by default")
  local L = luminance(spec[1], spec[2], spec[3])
  local els, ink = resolveLook(lname, L)
  local inkL = luminance(ink[1], ink[2], ink[3])
  local worst = 99
  for _, e in ipairs(els) do
    -- same references resolveLook uses: panel vs backdrop, shadow vs backdrop,
    -- outline vs ink
    local ref = (e.shape == 1) and inkL or L
    local sep = math.abs(luminance(e.r, e.g, e.b) - ref) / ((e.shape == 2) and MIN_PANEL_SEP or MIN_DECOR_SEP)
    if sep < worst then worst = sep end
  end
  ok(worst >= 1.0, lname .. " has a visible element on its default backdrop",
     string.format("%.2fx the minimum", worst))
end

-- and it holds for EVERY combination, not just the defaults
for _, lname in ipairs(LOOK_ORDER) do
  for _, bname in ipairs(BG_ORDER) do
    local _, spec = resolveBackground(bname, lname)
    if not spec.transparent and #(LOOKS[lname]) > 0 then
      local L = luminance(spec[1], spec[2], spec[3])
      local els, ink = resolveLook(lname, L)
      local inkL = luminance(ink[1], ink[2], ink[3])
      for i, e in ipairs(els) do
        local ref  = (e.shape == 1) and inkL or L
        local need = (e.shape == 2) and MIN_PANEL_SEP or MIN_DECOR_SEP
        ok(math.abs(luminance(e.r, e.g, e.b) - ref) >= need,
           string.format("%s element %d visible on %s", lname, i + 1, bname))
      end
    end
  end
end

-- and the type is legible against every single Look x Background combination
for _, lname in ipairs(LOOK_ORDER) do
  for _, bname in ipairs(BG_ORDER) do
    local _, spec = resolveBackground(bname, lname)
    if not spec.transparent then
      local L = luminance(spec[1], spec[2], spec[3])
      local els, ink = resolveLook(lname, L)
      local behind = L
      for _, e in ipairs(els) do
        if e.shape == 2 and (e.a or 1) >= 0.5 then behind = luminance(e.r, e.g, e.b) end
      end
      local sep = math.abs(luminance(ink[1], ink[2], ink[3]) - behind)
      ok(sep >= BEHIND_ALWAYS, "type readable: " .. lname .. " on " .. bname,
         string.format("%.2f", sep))
    end
  end
end

-- transparent leaves the Look exactly as authored (correct over real footage)
do
  local els = resolveLook("Background Box", nil)
  ok(els[1].r == 0 and els[1].g == 0 and els[1].b == 0,
     "a transparent background does not repaint the Look")
end

-- resolveLook must never mutate the shared LOOKS table
do
  resolveLook("Background Box", 0.0)
  resolveLook("Background Box", 0.0)
  ok(LOOKS["Background Box"][1].r == 0, "LOOKS is not mutated by the contrast pass",
     LOOKS["Background Box"][1].r)
  ok(LOOKS["Background Box"].baseColor[1] == 1, "nor is its baseColor")
end

-- a solid background writes a real Background node, wired under everything
do
  setLook(lookCfg, "Background Box", "Cream (94%)")
  local c = buildComp("HELLO THERE", { { word="HELLO", startFrame=0, stopFrame=20 },
                                       { word="THERE", startFrame=20, stopFrame=40 } }, 0, lookCfg)
  ok(loadstring("return " .. c) ~= nil, "comp with a background parses")
  ok(c:find("TT_BG = Background", 1, true) ~= nil, "a Background node is written")
  ok(c:find("TT_BGMerge", 1, true) ~= nil, "and merged in")
  ok(c:match('Input = Input { SourceOp = "TT_BGMerge"') ~= nil,
     "MediaOut reads from the background merge")
  local bgv = tonumber(c:match("TopLeftRed = Input { Value = ([%d%.]+)"))
  ok(bgv and bgv > 0.9, "Cream is light", bgv)

  -- THE bug of v0.6.0/v0.7.0: Background's Type is a string enum, not a
  -- number. Writing Value = 0 parses fine, reads back as 0.0, and renders
  -- pure black -- the control looked dead for two releases because of it.
  ok(c:find('Type = Input { Value = "Solid", }', 1, true) ~= nil,
     "Background Type is the STRING \"Solid\", not a number")
  ok(c:find("Type = Input { Value = 0", 1, true) == nil,
     "and never a bare numeric Type")
  -- every Input we emit is either a number, a { } pair, a SourceOp link or a
  -- quoted string -- nothing else round-trips through Fusion's parser
  for k, v in c:gmatch("(%w+) = Input { Value = ([^,]*)") do
    ok(v:match("^%-?[%d%.]+$") ~= nil or v:match('^".*"$') ~= nil or v:match("^{") ~= nil,
       "input " .. k .. " has a well-formed value", v)
  end

  -- v0.6.0's Charcoal was 0.11 -- 28/255, indistinguishable from black, which
  -- is exactly why the control read as dead. Every step must be far apart.
  local ladder = { "Black", "Charcoal (18%)", "Slate (40%)", "Cream (94%)" }
  local prev = -1
  for _, n in ipairs(ladder) do
    local L = luminance(BACKGROUNDS[n][1], BACKGROUNDS[n][2], BACKGROUNDS[n][3])
    ok(L - prev >= 0.15, n .. " is visibly different from the step below it",
       string.format("%.3f (prev %.3f)", L, prev))
    prev = L
  end
  -- Cream and White are deliberately close (both are paper); everything else
  -- must be far apart. The one that mattered: Charcoal must not read as black.
  local ch = luminance(BACKGROUNDS["Charcoal (18%)"][1], BACKGROUNDS["Charcoal (18%)"][2],
                       BACKGROUNDS["Charcoal (18%)"][3])
  ok(ch * 255 >= 40, "Charcoal is a real grey on screen, not near-black",
     string.format("%d/255", math.floor(ch * 255 + 0.5)))

  -- a hex value overrides the dropdown outright
  local r1, g1, b1 = parseHexColor("#1E3A5F")
  ok(r1 and math.abs(r1 - 30/255) < 1e-9 and math.abs(g1 - 58/255) < 1e-9
        and math.abs(b1 - 95/255) < 1e-9, "hex parses with or without a hash")
  ok(select(1, parseHexColor("1e3a5f")) ~= nil, "lower case hex parses")
  ok(parseHexColor("nope") == nil, "junk is rejected")
  ok(parseHexColor("") == nil, "empty is rejected")
  ok(parseHexColor(nil) == nil, "nil is rejected")
  ok(parseHexColor("#12345") == nil, "wrong length is rejected")
  local hn, hs = resolveBackground("Black", "None", "FF0000")
  ok(hs[1] == 1 and hs[2] == 0 and hs[3] == 0, "hex beats the dropdown")
  ok(hn == "#FF0000", "and is reported back by name", hn)
  local dn = select(1, resolveBackground("Black", "None", "garbage"))
  ok(dn == "Black", "junk hex falls back to the dropdown", dn)

  setLook(lookCfg, "Background Box", "Transparent (over footage)")
  local t = buildComp("HELLO THERE", { { word="HELLO", startFrame=0, stopFrame=20 },
                                       { word="THERE", startFrame=20, stopFrame=40 } }, 0, lookCfg)
  ok(t:find("TT_BG", 1, true) == nil, "transparent writes no Background node")
  ok(t:match('Input = Input { SourceOp = "TT_Merge"') ~= nil,
     "and MediaOut still reads from the text merge")
end

-- background + attribution still chains in the right order
do
  local acfg = {}
  for k, v in pairs(lookCfg) do acfg[k] = v end
  acfg.attribution = EMDASH .. " NYT"
  setLook(acfg, "Paper (white box)", "Charcoal (18%)")
  local c = buildComp("HELLO THERE", { { word="HELLO", startFrame=0, stopFrame=20 },
                                       { word="THERE", startFrame=20, stopFrame=40 } }, 0, acfg)
  ok(loadstring("return " .. c) ~= nil, "background + attribution parses")
  ok(c:match('Foreground = Input { SourceOp = "TT_AttrMerge"') ~= nil,
     "the background merge sits UNDER the attribution merge")
  ok(c:match('Input = Input { SourceOp = "TT_BGMerge"') ~= nil,
     "and MediaOut is last in the chain")
end

setLook(lookCfg, "None")

---------------------------------------------------------------- quote mode
-- The opening quote shifts every character index by one. If the prefix is not
-- accounted for, every word highlights one character early.
local QT = OPENQUOTE .. "AAA BBB" .. CLOSEQUOTE
local qcfg = {}
for k, v in pairs(ccfg) do qcfg[k] = v end
qcfg.prefix = OPENQUOTE
qcfg.lines = 1
local qc = buildComp(QT, { { word = "AAA", startFrame = 0,  stopFrame = 10 },
                           { word = "BBB", startFrame = 10, stopFrame = 20 } }, 0, qcfg)
ok(loadstring("return " .. qc) ~= nil, "quoted comp parses")
ok(utf8len(QT) == 9, "quoted string is 9 codepoints", utf8len(QT))
local qstarts = {}
do
  local segA = qc:match("(TT_HiStart = BezierSpline.-)TT_HiEnd = BezierSpline")
  for v in segA:gmatch("%[%d+%] = { ([%d%.]+),") do qstarts[#qstarts + 1] = tonumber(v) end
end
-- AAA occupies codepoints 1..4 of 9 (0 is the quote), so its padded start is 0.5/9
ok(math.abs(qstarts[1] - 0.5/9) < 1e-6, "first word starts AFTER the opening quote", qstarts[1])
ok(math.abs(qstarts[2] - 4.5/9) < 1e-6, "second word offset by the quote too", qstarts[2])

-- attribution
qcfg.attribution = "STAVER"
local ac = buildComp(QT, { { word = "AAA", startFrame = 0, stopFrame = 10 },
                           { word = "BBB", startFrame = 10, stopFrame = 20 } }, 0, qcfg)
ok(loadstring("return " .. ac) ~= nil, "attributed comp parses")
ok(ac:find("TT_Attr = TextPlus", 1, true) ~= nil, "attribution node present")
ok(ac:find('Input = Input { SourceOp = "TT_AttrMerge"', 1, true) ~= nil,
   "MediaOut is rewired through the attribution merge")
ok(select(2, ac:gsub("MediaOut1", "")) == 1, "still exactly one MediaOut")
qcfg.attribution = nil
local nc = buildComp(QT, { { word = "AAA", startFrame = 0, stopFrame = 10 } }, 0, qcfg)
ok(nc:find('SourceOp = "TT_Merge", Source = "Output", },\n\t\t\t},\n\t\t}', 1, true) ~= nil
   or nc:find("TT_Attr", 1, true) == nil, "no attribution node when unset")

-- a one-word group must still produce a valid comp
local one = buildComp("HELLO", { { word = "HELLO", startFrame = 0, stopFrame = 10 } }, 0, ccfg)
ok(loadstring("return " .. one) ~= nil, "single-word comp parses")

-- quotes inside the sentence must not break the document
local q = buildComp('HE SAID "GO"', { { word = 'HE', startFrame = 0, stopFrame = 5 },
                                      { word = 'SAID', startFrame = 5, stopFrame = 10 },
                                      { word = '"GO"', startFrame = 10, stopFrame = 20 } }, 0, ccfg)
ok(loadstring("return " .. q) ~= nil, "quoted text comp parses")

print(string.format("\n%d passed, %d failed", passes, fails))
os.exit(fails == 0 and 0 or 1)
]]

local chunk, err = loadstring(src .. TESTS, "TypeTrack+tests")
if not chunk then error(err) end
chunk()
