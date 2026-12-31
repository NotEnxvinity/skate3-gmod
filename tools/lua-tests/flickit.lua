-- luajit tools/lua-tests/flickit.lua addon/lua/skate3/cl_flickit.lua
-- Garry's Mod stand-ins, just enough for the flick-it stick to run.
local cvars = {}
function CreateClientConVar(name, default)
	cvars[name] = default
	return { GetBool = function() return cvars[name] ~= "0" end, GetString = function() return cvars[name] end }
end
function math.Clamp(v, lo, hi) return math.min(math.max(v, lo), hi) end
function Color(r, g, b, a) return { r = r, g = g, b = b, a = a or 255 } end
local clock = 0
function RealTime() return clock end
function ScrW() return 1920 end
function ScrH() return 1080 end
local polys, rects = 0, 0
surface = {
	SetDrawColor = function(r, g, b, a) assert(type(r) == "number" and type(a) == "number", "bad colour") end,
	DrawPoly = function(p)
		for _, v in ipairs(p) do assert(v.x == v.x and v.y == v.y, "NaN vertex") end
		-- Garry's Mod only draws polygons wound clockwise on screen (y down).
		local area = 0
		for i = 1, #p do
			local a, b = p[i], p[i % #p + 1]
			area = area + a.x * b.y - b.x * a.y
		end
		assert(area >= -1e-6, "a polygon wound the wrong way (Garry's Mod would not draw it)")
		polys = polys + 1
	end,
	DrawRect = function() rects = rects + 1 end,
}
draw = { NoTexture = function() end }
local style = "skate3"
local T = { ox = 0, oy = 0, s = 1 }
S3GM_UI = {
	Style = function() return style end,
	BeginBottomRight = function()
		local s = math.min(ScrH() / 720, ScrW() / 1280)
		T.ox, T.oy, T.s = ScrW() - 1280 * s, ScrH() - 720 * s, s
		return s
	end,
	P = function(x, y) return T.ox + x * T.s, T.oy + y * T.s end,
	Art = function() return nil end,
}
local stance = "regular"
function GetConVar(name)
	if name == "skate3_stance" then return { GetString = function() return stance end } end
end
TEXT_ALIGN_CENTER = 1

local FlickIt = dofile(arg[1])
local n = 0
local function ok(cond, what) n = n + 1; if not cond then error(("case %d: %s"):format(n, what), 2) end end
local function near(a, b) return math.abs(a - b) < 1e-3 end

-- At rest (inside the dead zone) the stick stays in the middle and draws no line.
FlickIt.Feed({ rx = 1500, ry = -1200 }, nil, 0)
local x, y, points = FlickIt.State()
ok(x == 0 and y == 0 and points == 0, "jitter at rest is ignored")

-- Full up on the pad is the top edge (XInput's up is positive).
FlickIt.Feed({ rx = 0, ry = 32767 }, nil, 0.01)
x, y, points = FlickIt.State()
ok(near(x, 0) and near(y, 1) and points == 1, "pad up reaches the edge")

-- The keyboard's trick stick wins an axis when it's pushed further.
FlickIt.Feed({ rx = 3000, ry = 0 }, { 0, 0, -0.9, 0, 0, 0 }, 0.02)
x, y = FlickIt.State()
ok(x < -0.85 and near(y, 0), "keyboard stick merges by the further axis")

-- No pad at all (nil input) still reads the keyboard.
FlickIt.Feed(nil, { 0, 0, 0, -1, 0, 0 }, 0.03)
x, y = FlickIt.State()
ok(near(x, 0) and near(y, -1), "keyboard alone works")

-- An ollie's pull back and flick up crosses the middle quickly: one line.
FlickIt.Reset()
FlickIt.Feed({ rx = 0, ry = -32767 }, nil, 1)
FlickIt.Feed({ rx = 0, ry = 0 }, nil, 1.05)
FlickIt.Feed({ rx = 0, ry = 32767 }, nil, 1.1)
_, _, points = FlickIt.State()
ok(points == 2, "a quick pass through the middle keeps the line")
-- A rest, then a push: a new line.
FlickIt.Feed({ rx = 0, ry = 0 }, nil, 1.2)
FlickIt.Feed({ rx = 32767, ry = 0 }, nil, 1.6)
_, _, points = FlickIt.State()
ok(points == 1, "a push after a rest starts a new line")
-- On foot the stick is the camera's.
FlickIt.Feed({ rx = 0, ry = 32767 }, nil, 1.7, { state = "BipedWalk" })
x, y, points = FlickIt.State()
ok(x == 0 and y == 0 and points == 1, "on foot draws nothing")

-- Drawing: every look, fading in, with a flick's half circle, and out in a bail.
for _, look in ipairs({ "skate3", "minimal", "hl2" }) do
	style = look
	FlickIt.Reset()
	for i = 0, 30 do
		clock = i / 60
		local t = math.pi * i / 30
		FlickIt.Feed({ rx = math.cos(t) * 32767, ry = -math.sin(t) * 32767 }, nil, clock)
		polys = 0
		FlickIt.Draw({ state = "Skating" })
	end
	local _, _, pts, a = FlickIt.State()
	ok(a == 1 and pts > 10 and polys > 20, look .. ": draws the gate, the line and the nub")
	for i = 31, 60 do
		clock = i / 60
		FlickIt.Draw({ state = "WipeoutFall" })
	end
	_, _, _, a = FlickIt.State()
	ok(a == 0, look .. ": fades out in a bail")
	polys = 0
	FlickIt.Draw({ state = "WipeoutFall" })
	ok(polys == 0, look .. ": draws nothing once faded")
end

-- skate3_ui_flickit 0 hides it.
cvars.skate3_ui_flickit = "0"
FlickIt.Reset()
polys = 0
for i = 1, 30 do clock = 2 + i / 60; FlickIt.Draw({ state = "Skating" }) end
ok(polys == 0, "the switch turns it off")

cvars.skate3_ui_flickit = "1"

-- Which of the disc's arrows a trick is done with.
local cases = {
	{ "ID_TRICK_FLIP_KICKFLIP", "g_ollie_kickflip", false },
	{ "ID_TRICK_FLIP_KICKFLIP 360", "g_ollie_kickflip", false },
	{ "ID_TRICK_FLIP_TRIPLE_HEELFLIP", "g_ollie_heelflip", false },
	{ "ID_TRICK_FLIP_NOLLIE_VARIAL_KICKFLIP", "g_nollie_varial_flip", false },
	{ "ID_TRICK_FLIP_NOLLIE_360_INWARD_HEELFLIP", "g_nollie_360_inward_heel", false },
	{ "ID_TRICK_FLIP_LASER_FLIP", "g_ollie_360_heelflip", false },
	{ "ID_TRICK_FLIP_LATE_FS_SHUVIT", "g_ollie_fs_popshuvit_late", false },
	{ "ID_TRICK_FLIP_N_KICKFLIP2_UNDERFLIP", "g_nollie_underflip_kickflip", false },
	{ "ID_TRICK_FLIP_FSPOPSHUV_UNDERFLIP", "g_ollie_underflip_shuv", true },
	{ "ID_TRICK_FLIP_OLLIE", "g_ollie", false },
	{ "ID_TRICK_FLIP_NOLLIE", "g_nollie", false },
	{ "ID_TRICK_DARKCATCH_N_360FLIP", "g_nollie_360_flip", false },
	{ "ID_TRICK_GROUND_TRICK_FS_REVERT", "g_revert", false },
	{ "GRIND_BS_5_0", "g_grind_5_0_grind", false },
	{ "ID_TRICK_GRIND_BS_SMITH_GRIND", "g_grind_fs_smith", false },
	{ "ID_TRICK_GRIND_FS_NOSE_SLIDE", "g_grind_fs_noseslide", false },
	{ "ID_TRICK_GRIND_BS_NOSE_BLUNT", "g_grind_fs_noseblunt", false },
	{ "ID_TRICK_GRIND_GRAB_OVER_KROOKS_TAIL_GRAB", "g_grind_fs_overcrooks", false },
	{ "ID_TRICK_GRIND_NOSE", "g_grind_nose_grind", false },
	{ "ID_TRICK_GROUND_TRICK_MANUAL", nil, nil },
	{ "ID_TRICK_FLIP_LATE_KICKFLIP", nil, nil },
	{ "", nil, nil },
}
for _, c in ipairs(cases) do
	local g, m = FlickIt.Gesture(c[1])
	ok(g == c[2] and (c[2] == nil or m == c[3]), ("%s -> %s (got %s %s)"):format(c[1], tostring(c[2]), tostring(g), tostring(m)))
end

-- A new trick from the engine brings its arrow; the line stays with it;
-- stance never flips it (the engine's name is already the rider's trick);
-- landing clears both.
FlickIt.Reset()
for i = 0, 10 do
	clock = 3 + i / 60
	FlickIt.Feed({ rx = 0, ry = (i < 5 and -1 or 1) * 32767 }, nil, clock, { score = { trick = "", tricks = 0 } })
end
FlickIt.Feed({ rx = 0, ry = 32767 }, nil, clock, { score = { trick = "ID_TRICK_FLIP_KICKFLIP", tricks = 1, air = true } })
local g, m, line = FlickIt.Shown()
ok(g == "g_ollie_kickflip" and m == false and line >= 2, "a trick brings its arrow, the line stays")
FlickIt.Feed({ rx = 32767, ry = 0 }, nil, clock + 0.1, { score = { trick = "ID_TRICK_FLIP_KICKFLIP", tricks = 1, air = true } })
_, _, line = FlickIt.Shown()
local before = line
FlickIt.Feed(nil, nil, clock + 0.2, { score = { trick = "ID_TRICK_GROUND_TRICK_MANUAL", tricks = 2, air = true } })
g = FlickIt.Shown()
ok(g == "g_ollie_kickflip", "a manual keeps the flip's arrow")
FlickIt.Feed(nil, nil, clock + 0.5, { score = { trick = "ID_TRICK_GROUND_TRICK_MANUAL", tricks = 2, air = false } })
g = FlickIt.Shown()
ok(g == "g_ollie_kickflip", "the arrow stays a moment after landing")
FlickIt.Feed(nil, nil, clock + 1.2, { score = { trick = "ID_TRICK_GROUND_TRICK_MANUAL", tricks = 2, air = false } })
g, _, line = FlickIt.Shown()
ok(g == nil and line == 0, "landing clears the arrow and the line")
-- A trick that never leaves the ground still clears.
FlickIt.Feed(nil, nil, 10, { score = { trick = "ID_TRICK_GROUND_TRICK_FS_REVERT", tricks = 3 } })
ok(FlickIt.Shown() == "g_revert", "a revert shows its arrow")
FlickIt.Feed(nil, nil, 13, { score = { trick = "ID_TRICK_GROUND_TRICK_FS_REVERT", tricks = 3 } })
ok(FlickIt.Shown() == nil, "and it clears in time")
stance = "goofy"
FlickIt.Feed(nil, nil, 20, { score = { trick = "ID_TRICK_FLIP_KICKFLIP", tricks = 4 } })
g, m = FlickIt.Shown()
ok(g == "g_ollie_kickflip" and m == false, "goofy: a kickflip shows the kickflip arrow")
FlickIt.Feed(nil, nil, 20, { score = { trick = "ID_TRICK_FLIP_KICKFLIP", tricks = 5, switch = true } })
g, m = FlickIt.Shown()
ok(m == false, "riding switch: still the kickflip arrow")
stance = "regular"
FlickIt.Feed(nil, nil, 20, { score = { trick = "ID_TRICK_FLIP_KICKFLIP", tricks = 6, switch = true, takeoff_switch = true } })
g, m = FlickIt.Shown()
ok(m == false, "regular riding switch: still the kickflip arrow")

-- A new push after a rest starts a fresh line and drops the old arrow.
FlickIt.Reset()
FlickIt.Feed({ rx = 0, ry = 32767 }, nil, 30, { score = { trick = "", tricks = 0 } })
FlickIt.Feed({ rx = 0, ry = 32767 }, nil, 30.02, { score = { trick = "ID_TRICK_FLIP_KICKFLIP", tricks = 1, air = true } })
FlickIt.Feed({ rx = 0, ry = 0 }, nil, 30.1, { score = { trick = "ID_TRICK_FLIP_KICKFLIP", tricks = 1, air = true } })
FlickIt.Feed({ rx = 32767, ry = 0 }, nil, 30.5, { score = { trick = "ID_TRICK_FLIP_KICKFLIP", tricks = 1, air = true } })
g, _, line = FlickIt.Shown()
ok(g == nil and line == 1, "a new flick clears the last arrow and starts a new line")

-- The Skate 3 look draws the disc's analyzer when setup made it.
local quads = 0
local function piece(tex) return { tex = tex, quad = { { -10, -10, 0, 0 }, { 10, -10, 1, 0 }, { 10, 10, 1, 1 }, { -10, 10, 0, 1 } }, color = { 1, 1, 1, 1 } } end
local art = { shapes = { ta_backer = { piece("ta1"), piece("ta1") }, ta_well = { piece("gi129") },
	g_ollie = { piece("gi1") }, g_ollie_kickflip = { piece("gi6") }, g_ollie_underflip_shuv = { piece("gi7") } },
	analyzer = { label = "ID_CAC_RIGHTANALOG_ABBREVIATION", label_x = 28, label_y = 22.8, label_h = 12, label_color = "#ff778594" } }
S3GM_UI.Art = function() return art end
S3GM_UI.Quad = function(tex, q, dx, dy, k, r, g_, b, a)
	for i = 1, 4 do assert(q[i][1] == q[i][1], "NaN") end
	-- Every quad still goes round the same way after mirroring.
	local area = 0
	for i = 1, 4 do
		local p, n_ = q[i], q[i % 4 + 1]
		area = area + p[1] * n_[2] - n_[1] * p[2]
	end
	assert(area > 0, "a quad turned inside out")
	quads = quads + 1
end
S3GM_UI.Begin = function(ox, oy, s_) T.ox, T.oy, T.s = ox, oy, s_ end
S3GM_UI.Scale = function() return T.s end
style = "skate3"
FlickIt.Reset()
for i = 0, 40 do
	clock = 5 + i / 60
	local sc = { trick = i >= 20 and "ID_TRICK_FLIP_KICKFLIP" or "", tricks = i >= 20 and 1 or 0, air = true }
	FlickIt.Feed({ rx = 0, ry = (i < 10 and -1 or 1) * 32767 }, nil, clock, { state = "Skating", score = sc })
	quads, polys = 0, 0
	FlickIt.Draw({ state = "Skating" })
end
ok(quads == 3 and polys >= 1, "the analyzer draws the backer, the line and the arrow")
FlickIt.Reset()
FlickIt.Feed(nil, nil, clock, { state = "Skating", score = { trick = "ID_TRICK_FLIP_KICKFLIP", tricks = 1 } })
FlickIt.Feed(nil, nil, clock, { state = "Skating", score = { trick = "ID_TRICK_FLIP_FSPOPSHUV_UNDERFLIP", tricks = 2 } })
ok(select(2, FlickIt.Shown()) == true, "the FS underflip shuv is the mirrored arrow")
for i = 1, 40 do clock = clock + 1 / 60; quads = 0; FlickIt.Draw({ state = "Skating" }) end
ok(quads > 0, "a mirrored arrow still draws")

-- The arrow turns to the side the stick went: art leaning left, flick
-- ending up-right, so it's drawn mirrored (and not when the flick goes left).
art.shapes.g_ollie_heelflip = { { tex = "gi8", quad = { { -30, -40, 0, 0 }, { -20, -40, 1, 0 }, { 5, 10, 1, 1 }, { -5, 10, 0, 1 } } } }
local xs
S3GM_UI.Quad = function(tex, q) if tex == "gi8" then xs = q[1][1] + q[2][1] + q[3][1] + q[4][1] end end
for _, flick in ipairs({ { 0.7, 1 }, { -0.7, -1 } }) do
	FlickIt.Reset()
	clock = clock + 5
	FlickIt.Feed(nil, nil, clock, { state = "Skating", score = { trick = "", tricks = 20 } })
	FlickIt.Feed({ rx = -16000, ry = -32767 }, nil, clock + 0.02, { state = "Skating", score = { trick = "", tricks = 20 } })
	FlickIt.Feed({ rx = flick[1] * 32767, ry = 0.7 * 32767 }, nil, clock + 0.05, { state = "Skating", score = { trick = "ID_TRICK_FLIP_HEELFLIP", tricks = 21, air = true } })
	xs = nil
	for i = 1, 20 do clock = clock + 1 / 60; FlickIt.Draw({ state = "Skating" }) end
	ok(xs and (xs > 0) == (flick[2] > 0), "the arrow faces the way the stick flicked")
end

-- Right after a reset the engine's old trick name brings no arrow, and
-- nothing comes in on foot.
FlickIt.Reset()
FlickIt.Feed(nil, nil, clock, { state = "Skating", score = { trick = "ID_TRICK_FLIP_KICKFLIP", tricks = 3 } })
ok(FlickIt.Shown() == nil, "no arrow for the trick the engine still holds")
FlickIt.Feed(nil, nil, clock, { state = "BipedWalk", score = { trick = "ID_TRICK_FLIP_HEELFLIP", tricks = 4 } })
ok(FlickIt.Shown() == nil, "no arrow on foot")

-- Nothing to show: it fades away (no more always-on widget).
FlickIt.Reset()
for i = 1, 30 do clock = clock + 1 / 60; FlickIt.Feed(nil, nil, clock, { state = "Skating", score = { trick = "", tricks = 9 } }); FlickIt.Draw({ state = "Skating" }) end
ok(select(4, FlickIt.State()) == 0, "idle: hidden")
FlickIt.Feed({ rx = 32767, ry = 0 }, nil, clock, { state = "Skating", score = { trick = "", tricks = 9 } })
for i = 1, 20 do clock = clock + 1 / 60; FlickIt.Draw({ state = "Skating" }) end
ok(select(4, FlickIt.State()) > 0, "a push brings it up")
for i = 1, 90 do clock = clock + 1 / 60; FlickIt.Feed({ rx = 0, ry = 0 }, nil, clock, { state = "Skating", score = { trick = "", tricks = 9 } }); FlickIt.Draw({ state = "Skating" }) end
ok(select(4, FlickIt.State()) == 0, "and it goes again after a moment")

-- The landing thump takes it down with the score; the live stick tip draws.
local ys = {}
local realPoly = surface.DrawPoly
surface.DrawPoly = function(p) ys[#ys + 1] = p[1].y; realPoly(p) end
FlickIt.Feed({ rx = 32767, ry = 0 }, nil, clock, { state = "Skating", score = { trick = "", tricks = 9 } })
for i = 1, 20 do clock = clock + 1 / 60; FlickIt.Draw({ state = "Skating" }, 0) end
ys = {}
FlickIt.Draw({ state = "Skating" }, 0)
local still = ys[#ys]
ok(still, "the stick's tip draws")
ys = {}
FlickIt.Draw({ state = "Skating" }, 40)
ok(ys[#ys] > still + 30, "the thump moves it down")
surface.DrawPoly = realPoly
for i = 1, 40 do clock = clock + 1 / 60; FlickIt.Draw({ state = "WipeoutFall" }) end
ok(FlickIt.Shown() == nil, "a bail hides it and empties the well")

print(n .. " flick-it cases pass")
