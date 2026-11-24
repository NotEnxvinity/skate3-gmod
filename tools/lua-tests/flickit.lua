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
}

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

print(n .. " flick-it cases pass")
