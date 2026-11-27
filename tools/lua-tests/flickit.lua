-- luajit tools/lua-tests/flickit.lua addon/lua/skate3/cl_flickit.lua
-- Garry's Mod stand-ins, just enough for the flick-it stick to run.
local cvars = {}
function CreateClientConVar(name, default)
	cvars[name] = default
	return { GetBool = function() return cvars[name] ~= "0" end }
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

-- At rest (inside the dead zone) the nub stays in the middle and leaves no trail.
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

-- The trail forgets points older than its length.
FlickIt.Feed({ rx = 0, ry = 0 }, nil, 1)
_, _, points = FlickIt.State()
ok(points == 0, "old trail points drop")

-- Drawing: every look, fading in on the board, out on foot, with a flick's
-- half circle in the trail.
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
	ok(a == 1 and pts > 10 and polys > 20, look .. ": draws the gate, trail and nub")
	for i = 31, 60 do
		clock = i / 60
		FlickIt.Draw({ state = "BipedWalk" })
	end
	_, _, _, a = FlickIt.State()
	ok(a == 0, look .. ": fades out on foot")
	polys = 0
	FlickIt.Draw({ state = "BipedWalk" })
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

-- A new trick from the engine takes the arrow and keeps the stick's line;
-- goofy or switch mirrors it; a manual keeps the last flip's arrow.
FlickIt.Reset()
for i = 0, 10 do
	clock = 3 + i / 60
	FlickIt.Feed({ rx = 0, ry = (i < 5 and -1 or 1) * 32767 }, nil, clock, { score = { trick = "", tricks = 0 } })
end
FlickIt.Feed({ rx = 0, ry = 32767 }, nil, clock, { score = { trick = "ID_TRICK_FLIP_KICKFLIP", tricks = 1 } })
local g, m, line = FlickIt.Shown()
ok(g == "g_ollie_kickflip" and m == false and line > 5, "a trick takes its arrow and the stick's line")
FlickIt.Feed(nil, nil, clock, { score = { trick = "ID_TRICK_GROUND_TRICK_MANUAL", tricks = 2 } })
g = FlickIt.Shown()
ok(g == "g_ollie_kickflip", "a manual keeps the flip's arrow")
stance = "goofy"
FlickIt.Feed(nil, nil, clock, { score = { trick = "ID_TRICK_FLIP_KICKFLIP", tricks = 3 } })
g, m = FlickIt.Shown()
ok(g == "g_ollie_kickflip" and m == true, "goofy mirrors")
FlickIt.Feed(nil, nil, clock, { score = { trick = "ID_TRICK_FLIP_KICKFLIP", tricks = 4, switch = true } })
g, m = FlickIt.Shown()
ok(m == false, "goofy riding switch is the regular arrow")
stance = "regular"

-- The Skate 3 look draws the disc's analyzer when setup made it.
local quads = 0
local function piece(tex) return { tex = tex, quad = { { -10, -10, 0, 0 }, { 10, -10, 1, 0 }, { 10, 10, 1, 1 }, { -10, 10, 0, 1 } }, color = { 1, 1, 1, 1 } } end
local art = { shapes = { ta_backer = { piece("ta1"), piece("ta1") }, ta_well = { piece("gi129") },
	g_ollie = { piece("gi1") }, g_ollie_kickflip = { piece("gi6") } },
	analyzer = { label = "ID_CAC_RIGHTANALOG_ABBREVIATION", label_x = 28, label_y = 22.8, label_h = 12, label_color = "#ff778594" } }
local labels = 0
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
S3GM_UI.Futura = function(text) if text == "RS" then labels = labels + 1 end end
style = "skate3"
FlickIt.Reset()
for i = 0, 40 do
	clock = 5 + i / 60
	local sc = { trick = i >= 20 and "ID_TRICK_FLIP_KICKFLIP" or "", tricks = i >= 20 and 1 or 0 }
	if i == 30 then stance = "goofy" end
	FlickIt.Feed(nil, nil, clock, { state = "Skating", score = sc })
	quads, labels = 0, 0
	FlickIt.Draw({ state = "Skating" })
end
ok(quads >= 4 and labels == 1, "the analyzer draws the backer, the well, the label and the arrow")
stance = "regular"
FlickIt.Reset()
FlickIt.Feed(nil, nil, clock, { state = "Skating", score = { trick = "ID_TRICK_FLIP_KICKFLIP", tricks = 1 } })
stance = "goofy"
FlickIt.Feed(nil, nil, clock, { state = "Skating", score = { trick = "ID_TRICK_FLIP_KICKFLIP", tricks = 2 } })
for i = 1, 40 do clock = clock + 1 / 60; FlickIt.Draw({ state = "Skating" }) end
ok(quads > 0, "a mirrored arrow still draws")
stance = "regular"
for i = 1, 40 do clock = clock + 1 / 60; FlickIt.Draw({ state = "OffBoardPushing" }) end
ok(FlickIt.Shown() == nil, "pushing on foot hides it and empties the well")

print(n .. " flick-it cases pass")
