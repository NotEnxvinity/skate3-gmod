-- lua5.1 tools/lua-tests/score-skate3.lua addon/lua/skate3/cl_score_skate3.lua
-- Skate 3's score look: the empty disc at x1, CLEAN / SKETCHY after a landing
-- and the x3 flicker, drawn through a stub of S3GM_UI that records each call.
local calls
function Color(r, g, b, a) return { r = r, g = g, b = b, a = a or 255 } end
TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER = 0, 1
math.Clamp = function(v, a, b) return math.max(a, math.min(b, v)) end
local now = 100
RealTime = function() return now end
S3GM_UI = {
	Art = function() return { shapes = {} } end,
	Quad = function() end, Rounded = function() end, Rotate = function() end,
	Shape = function(id, x, y, s, r, g, b, a) calls[#calls + 1] = { "shape", id, a = a } end,
	Sector = function(id) calls[#calls + 1] = { "sector", id } end,
	Futura = function(t, x, y, h, c, a) calls[#calls + 1] = { "text", t, x = x, c = c, a = a } end,
	FuturaWidth = function(t, h) return #t * h * 0.5 end,
}
local S3 = dofile(arg[1])
local n = 0
local function ok(cond, what) n = n + 1; if not cond then error(("case %d: %s"):format(n, what), 2) end end
local function draw(v)
	calls = {}
	v.alpha, v.now, v.points, v.tricks, v.good = 1, now, v.points or "1", {}, true
	S3.Draw(v)
	return calls
end
local function find(c, kind, id)
	for _, x in ipairs(c) do if x[1] == kind and x[2] == id then return x end end
end

-- x1, a trick from no score: the empty disc and its ring, no label, no LINE.
local c = draw({ live = true, multiplier = 1, timer = 1, sequence = "597", line = "597" })
ok(find(c, "shape", "51"), "x1 draws the disc")
ok(find(c, "sector", "36"), "x1 draws the x1 ring")
ok(not find(c, "text", "x1"), "x1 has no label")
ok(not find(c, "text", "LINE: 597"), "x1 has no LINE")
ok(find(c, "text", "597"), "x1 shows the number")

-- CLEAN: fading in a few frames after landing, number washed blue.
c = draw({ live = true, multiplier = 2, timer = 0.5, sequence = "110", line = "874", landing = 1, landAt = now - 3 * 0.016 })
local tag, num = find(c, "text", "CLEAN"), find(c, "text", "110")
ok(tag and tag.a > 0.3 and tag.a < 0.7, "CLEAN half in at frame 3")
ok(tag.x > num.x, "CLEAN right of the number")
ok(num.c.r < 255 and num.c.b == 255, "number washed blue")
ok(find(c, "text", "LINE: 874"), "x2 shows LINE")

-- SKETCHY: at once in red, number red, both gone by frame 40.
c = draw({ live = true, multiplier = 2, timer = 0.5, sequence = "764", line = "764", landing = 2, landAt = now })
tag, num = find(c, "text", "SKETCHY"), find(c, "text", "764")
ok(tag and tag.a == 1 and tag.c.r > 200 and tag.c.g < 100, "SKETCHY red at landing")
ok(num.c.g < 120, "number red at landing")
c = draw({ live = true, multiplier = 2, timer = 0.5, sequence = "764", line = "764", landing = 2, landAt = now - 41 * 0.016 })
ok(not find(c, "text", "SKETCHY"), "SKETCHY gone after 40 frames")
ok(find(c, "text", "764").c.g == 255, "number white again")
c = draw({ live = true, multiplier = 2, timer = 0.5, sequence = "50", line = "50", landing = 0, landAt = now })
ok(not find(c, "text", "CLEAN") and not find(c, "text", "SKETCHY"), "neither: no tag")

-- x3: the glow and the x3 picture flicker (80-100% and 90-100%).
local seen = {}
for i = 1, 20 do
	now = now + 0.07
	c = draw({ live = true, multiplier = 3, timer = 0.5, sequence = "9", line = "9", tierAt = 0 })
	local g, x3 = find(c, "shape", "57"), find(c, "shape", "68")
	ok(g.a >= 0.8 * 255 - 0.01 and g.a <= 255, "glow 80-100%")
	ok(x3.a >= 0.9 * 255 - 0.01 and x3.a <= 255, "x3 90-100%")
	seen[math.floor(g.a)] = true
end
local kinds = 0
for _ in pairs(seen) do kinds = kinds + 1 end
ok(kinds > 3, "the glow flickers")
-- x2 holds steady.
c = draw({ live = true, multiplier = 2, timer = 0.5, sequence = "9", line = "9", tierAt = 0 })
ok(find(c, "shape", "61").a == 255, "x2 glow steady")

-- After landing the number and the names hold, then fade; LINE stays.
local function drawStack(v) calls = {}; v.alpha, v.now, v.points, v.good = 1, now, v.points or "1", true; S3.Draw(v); return calls end
c = drawStack({ live = true, multiplier = 2, timer = 0.6, sequence = "764", line = "764", seqEndAt = now - 0.5, tricks = { "Kickflip 180" }, trickAt = {} })
ok(find(c, "text", "764").a == 1 and find(c, "text", "Kickflip 180").a > 0.8, "held just after landing")
c = drawStack({ live = true, multiplier = 2, timer = 0.4, sequence = "764", line = "764", seqEndAt = now - 2.5, tricks = { "Kickflip 180" }, trickAt = {} })
ok(not find(c, "text", "764") and find(c, "text", "LINE: 764"), "number gone, LINE stays")
ok(find(c, "text", "Kickflip 180").a == 0, "names gone")
ok(find(c, "sector", "38"), "the timer still runs round the disc")
-- A finished line: no blue number, the disc keeps its multiplier, LINE shows the total.
c = drawStack({ live = false, multiplier = 1, lineMult = 2, timer = 0, points = "+874", banked = "874", tricks = { "Kickflip" }, trickAt = {} })
ok(not find(c, "text", "874") and not find(c, "text", "+874"), "no blue banked number")
ok(find(c, "text", "LINE: 874"), "LINE shows the total")
ok(find(c, "shape", "72"), "x2 stays on the disc")
local name = find(c, "text", "Kickflip")
ok(not name or name.a == 0, "no old trick name")

print(n .. " score look cases pass")
