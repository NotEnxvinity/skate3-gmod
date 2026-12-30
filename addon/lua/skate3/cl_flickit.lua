-- The flick-it widget: Skate 3's Trick Analyzer (pause menu, Learn, On
-- Screen Help), drawn as the retail game does, read off Enx's capture of it:
-- a round stick well at the bottom of the screen (the analyzer movie's own
-- spot, centre 640, 571.5 of the 1280x720 canvas) in which an orange line
-- draws the path the trick stick takes, and, when the flick makes a trick,
-- the disc's white arrow for that trick pops in over it (1.75x and faint,
-- settling to 1.5x in 6 frames, the analyzer's gestureOn clip). Line and arrow
-- stay until the skater lands (or a few seconds pass), then both clear.
--
-- The well and the 56 trick arrows come from the player's disc (setup makes
-- them: trickanalyser and gesture_item). The arrows are drawn for a regular
-- skater and turned to the side the stick actually flicked, so the arrow
-- always matches the line, in either stance.
-- Without the disc's art, or in the minimal and Half-Life 2 looks, a drawn
-- gate shows the same line.
--
-- skate3_ui_flickit 0 turns it off. It sits bottom right by default;
-- skate3_ui_flickit_pos center puts it bottom middle, where Skate 3 has it.

local UI = S3GM_UI

local FlickIt = {}

local cv_on = CreateClientConVar("skate3_ui_flickit", "1", true, false,
	"Show the flick-it Trick Analyzer while skating (1 on, 0 off)")
local cv_pos = CreateClientConVar("skate3_ui_flickit_pos", "right", true, false,
	"Where the Trick Analyzer sits: right (bottom right) or center (bottom middle, where Skate 3 has it)")

-- Below this the stick counts as resting.
local DEADZONE = 0.08
-- Resting this long ends a path: the next push starts a new one. (An ollie's
-- pull back and flick up crosses the middle quicker than this.)
local REST_SPLIT = 0.25
local MAX_POINTS = 240
local FADE = 0.25 -- seconds for the whole widget to fade in or out
local FRAME = 0.016
-- The arrow's pop (the analyzer's gestureOn clip) and how it goes.
local POP_IN, POP_FROM, POP_TO = 6 * FRAME, 1.75, 1.5
local CLEAR_OUT = 6 * FRAME
-- Line and arrow clear this long after landing, or after this long at most
-- (grinds, reverts and anything that never leaves the ground).
local AFTER_LANDING, LONGEST = 0.4, 2.5

local stick = { x = 0, y = 0 }
local path = {} -- { x, y } stick positions, -1..1, up is +y
local restSince = 0
local usedAt = -math.huge -- when the trick stick was last pushed
local alpha, lastDraw = 0, nil
-- The trick's arrow: the disc's g_<name>, mirrored or not, when it came in,
-- whether the skater has been in the air since, and when it clears.
local arrow = nil
local lastLabel, lastCount

-- One axis of the pad (XInput's signed 16 bits) as -1..1.
local function Axis(v)
	return math.Clamp((tonumber(v) or 0) / 32767, -1, 1)
end

-- The radial dead zone: the stick's own jitter at rest stays in the middle,
-- and the rest is stretched so the edge is still the edge.
local function Dead(x, y)
	local len = math.sqrt(x * x + y * y)
	if len <= DEADZONE then return 0, 0 end
	local k = math.min((len - DEADZONE) / (1 - DEADZONE), 1) / len
	return x * k, y * k
end

function FlickIt.Reset()
	stick.x, stick.y = 0, 0
	path = {}
	restSince = 0
	usedAt = -math.huge
	alpha, lastDraw = 0, nil
	arrow = nil
	lastLabel, lastCount = nil, nil
end

-- For tests: the stick, how many points the line has, the widget's opacity.
function FlickIt.State() return stick.x, stick.y, #path, alpha end
-- For tests: the arrow shown (nil for none) and whether it is mirrored.
function FlickIt.Shown()
	if not arrow then return nil, false, #path end
	return arrow.gesture, arrow.mirror, #path
end

---------------------------------------------------------------------------
-- Which arrow a trick is done with
---------------------------------------------------------------------------

-- The engine's trick IDs (ID_TRICK_FLIP_..., without the nollie part) to the
-- disc's gesture names (after "ollie_" or "nollie_"). A true second value: the
-- trick is the mirror image of that arrow (the game itself maps a mirrored
-- 360 Flip to a Laser Flip, a mirrored Kickflip to a Heelflip and so on).
local FLIPS = {
	KICKFLIP = "kickflip", DOUBLE_KICKFLIP = "kickflip", TRIPLE_KICKFLIP = "kickflip",
	QUADRUPLE_KICKFLIP = "kickflip", EXTRA_KICKFLIPS = "kickflip", EXTRA_KICKFLIP = "kickflip",
	HEELFLIP = "heelflip", DOUBLE_HEELFLIP = "heelflip", TRIPLE_HEELFLIP = "heelflip",
	QUADRUPLE_HEELFLIP = "heelflip", EXTRA_HEELFLIPS = "heelflip", EXTRA_HEELFLIP = "heelflip",
	POP_SHUVIT = "popshuvit", FS_POP_SHUVIT = "fs_popshuvit",
	LATE_SHUVIT = "popshuvit_late", LATE_FS_SHUVIT = "fs_popshuvit_late",
	["360_POP_SHUVIT"] = "360popshuvit", FS_360_POP_SHUVIT = "fs_360popshuvit",
	VARIAL_KICKFLIP = "varial_kickflip", VARIAL_HEELFLIP = "varial_heelflip",
	HARDFLIP = "hardflip", INWARD_HEELFLIP = "inward_heelflip",
	["360_FLIP"] = "360_flip", LASER_FLIP = "360_heelflip",
	["360_HARDFLIP"] = "360_hardflip", ["360_INWARD_HEELFLIP"] = "360_inward_heelflip",
	KICKFLIP_UNDERFLIP = "underflip_kickflip", KICKFLIP2_UNDERFLIP = "underflip_kickflip",
	KICKFLIP3_UNDERFLIP = "underflip_kickflip", KICKFLIP4_UNDERFLIP = "underflip_kickflip",
	HEELFLIP_UNDERFLIP = "underflip_heelflip", HEELFLIP2_UNDERFLIP = "underflip_heelflip",
	HEELFLIP3_UNDERFLIP = "underflip_heelflip", HEELFLIP4_UNDERFLIP = "underflip_heelflip",
	POPSHUV_UNDERFLIP = "underflip_shuv", FSPOPSHUV_UNDERFLIP = { "underflip_shuv", true },
	-- Dark catches (ID_TRICK_DARKCATCH_...).
	["360FLIP"] = "360_flip", ["360HARDFLIP"] = "360_hardflip", ["360INWARDHEEL"] = "360_inward_heelflip",
	LASERFLIP = "360_heelflip",
	HEELFLIP2 = "heelflip", HEELFLIP3 = "heelflip", HEELFLIP4 = "heelflip",
	KICKFLIP2 = "kickflip", KICKFLIP3 = "kickflip", KICKFLIP4 = "kickflip",
}
-- The disc spells a few of the nollie ones differently.
local NOLLIE_NAMES = { varial_kickflip = "varial_flip", ["360_inward_heelflip"] = "360_inward_heel" }

-- Grinds and slides: the disc has the frontside ones (and the 5-0 and nose
-- grind), and the analyzer shows those for either side. First match wins.
local GRINDS = {
	{ "NOSE_BLUNT", "grind_fs_noseblunt" }, { "BLUNT", "grind_fs_bluntslide" },
	{ "FEEBLE_WILLIE", "grind_fs_overwillie" }, { "WILLIE", "grind_fs_willie" },
	{ "FEEBLE", "grind_fs_feeble" }, { "SMITH", "grind_fs_smith" },
	{ "NOSE_SLIDE", "grind_fs_noseslide" }, { "NOSESLIDE", "grind_fs_noseslide" },
	{ "TAIL", "grind_fs_tailslide" }, { "BOARD", "grind_fs_boardslide" }, { "LIP", "grind_fs_lipslide" },
	{ "OVER_KROOKS", "grind_fs_overcrooks" }, { "OVERCROOKS", "grind_fs_overcrooks" },
	{ "KROOK", "grind_fs_crooks" }, { "CROOK", "grind_fs_crooks" }, { "SALAD", "grind_fs_salad" },
	{ "NOSE_GRIND", "grind_nose_grind" }, { "NOSEGRIND", "grind_nose_grind" },
	{ "5_0", "grind_5_0_grind" },
}

-- The engine's trick label (an ID, maybe with numbers after it, such as
-- "ID_TRICK_FLIP_KICKFLIP 360") to the disc's gesture sprite ("g_ollie_kickflip")
-- and whether the trick mirrors it; nil for a trick the analyzer has no arrow for.
function FlickIt.Gesture(label)
	if type(label) ~= "string" or label == "" then return nil end
	local id = (label:match("^(%S+)") or ""):upper():gsub("^ID_", ""):gsub("^TRICK_", "")
	if id:find("REVERT") or id:find("180_POWERSLIDE") then return "g_revert", false end
	local grind = id:match("^GRIND_(.*)")
	if grind and not grind:find("^METRICS") then
		-- A grab on top (..._TAIL_GRAB, ..._RIGHT_HAND) is still the same grind.
		grind = grind:gsub("^GRAB_", ""):gsub("_%u+_GRAB$", ""):gsub("_RIGHT_HAND$", ""):gsub("_LEFT_HAND$", ""):gsub("^[FB]S_", "")
		if grind == "NOSE" then return "g_grind_nose_grind", false end
		for _, rule in ipairs(GRINDS) do
			if grind:find(rule[1], 1, true) then return "g_" .. rule[2], false end
		end
		return nil
	end
	local rest = id:match("^FLIP_(.*)") or id:match("^DARKCATCH_(.*)")
	if not rest then return nil end
	if rest == "OLLIE" then return "g_ollie", false end
	if rest == "NOLLIE" then return "g_nollie", false end
	local nollie = false
	local body = rest:match("^NOLLIE_(.*)") or rest:match("^N_(.*)")
	if body then nollie, rest = true, body end
	local entry = FLIPS[rest]
	if not entry then return nil end
	local name, mirror = entry, false
	if type(entry) == "table" then name, mirror = entry[1], entry[2] end
	if nollie then return "g_nollie_" .. (NOLLIE_NAMES[name] or name), mirror end
	return "g_ollie_" .. name, mirror
end


local function Clear()
	arrow = nil
	path = {}
end

-- A new trick from the engine (pose.score's label or its counter changed)
-- brings its arrow in; landing clears line and arrow a moment later.
function FlickIt.Watch(pose, now)
	local sc = pose and pose.score
	if not sc then return end
	local label, count = sc.trick or "", sc.tricks
	-- The first look after a reset only learns what the engine still holds
	-- (its last trick stays named): that's no new trick.
	local new = lastLabel ~= nil and label ~= "" and (label ~= lastLabel or (count ~= nil and count ~= lastCount))
	lastLabel, lastCount = label, count
	if new and not (pose.state or ""):find("^Biped") then
		local gesture, mirror = FlickIt.Gesture(label)
		if gesture then
			-- Which way round: the way the stick actually went. The flick's
			-- end (the latest point well out from the middle) says left or
			-- right, and the arrow is turned to the same side when drawn, so
			-- it always matches the line, whatever the stance.
			local side
			for i = #path, 1, -1 do
				local p = path[i]
				if p[1] * p[1] + p[2] * p[2] > 0.36 then
					if math.abs(p[1]) > 0.3 then side = p[1] > 0 and 1 or -1 end
					break
				end
			end
			arrow = { gesture = gesture, mirror = mirror, side = side, at = now, air = sc.air and true or false,
				clear = now + LONGEST }
		end
	end
	if arrow then
		if sc.air then
			arrow.air = true
		elseif arrow.air then
			arrow.air = false
			arrow.clear = math.min(arrow.clear, now + AFTER_LANDING)
		end
		if now >= arrow.clear + CLEAR_OUT then Clear() end
	end
end

-- Each step: this frame's trick stick (the pad's, from skate3.GetInput, and
-- the keyboard's analog[3], analog[4], whichever of each axis is pushed
-- further, the way the module merges them for the simulation), onto the line.
function FlickIt.Feed(input, analog, now, pose)
	now = now or RealTime()
	local px, py = 0, 0
	if input then px, py = Axis(input.rx), Axis(input.ry) end
	local kx, ky = analog and analog[3] or 0, analog and analog[4] or 0
	local x = math.abs(kx) > math.abs(px) and kx or px
	local y = math.abs(ky) > math.abs(py) and ky or py
	x, y = Dead(x, y)
	-- On foot the right stick is the camera's: the well shows, empty.
	if pose and pose.state and pose.state:find("^Biped") then x, y = 0, 0 end
	stick.x, stick.y = x, y
	if x ~= 0 or y ~= 0 then
		-- A push after a rest starts a new line, and takes the last trick's
		-- arrow with it: the well always shows the flick being done now.
		if restSince and now - restSince >= REST_SPLIT then
			path = {}
			arrow = nil
		end
		local last = path[#path]
		if not last or math.abs(last[1] - x) + math.abs(last[2] - y) > 0.01 then
			if #path < MAX_POINTS then path[#path + 1] = { x, y } end
		end
		restSince = nil
		usedAt = now
	elseif not restSince then
		restSince = now
	end
	if pose then FlickIt.Watch(pose, now) end
end

---------------------------------------------------------------------------
-- Drawing
---------------------------------------------------------------------------

-- The drawing reuses its vertex tables: a fresh table per vertex every frame
-- is the kind of throwaway memory that made Lua's cleanup freeze the game.
local DISC_N, RING_N = 32, 48
local discPoly, ringQuads, segQuad = {}, {}, {}
local discCos, discSin, ringCos, ringSin = {}, {}, {}, {}
for i = 0, DISC_N - 1 do
	local t = i / DISC_N * math.pi * 2
	discCos[i + 1], discSin[i + 1] = math.cos(t), math.sin(t)
	discPoly[i + 1] = { x = 0, y = 0 }
end
for i = 0, RING_N do
	local t = i / RING_N * math.pi * 2
	ringCos[i + 1], ringSin[i + 1] = math.cos(t), math.sin(t)
end
for i = 1, RING_N do
	ringQuads[i] = { { x = 0, y = 0 }, { x = 0, y = 0 }, { x = 0, y = 0 }, { x = 0, y = 0 } }
end
for i = 1, 4 do segQuad[i] = { x = 0, y = 0 } end
local function Lerp(k, from, to) return from + (to - from) * k end

local function Disc(cx, cy, r, color, a)
	for i = 1, DISC_N do
		local v = discPoly[i]
		v.x, v.y = cx + discCos[i] * r, cy + discSin[i] * r
	end
	surface.SetDrawColor(color.r, color.g, color.b, (color.a or 255) * a)
	draw.NoTexture()
	surface.DrawPoly(discPoly)
end

local function Ring(cx, cy, inner, outer, color, a)
	surface.SetDrawColor(color.r, color.g, color.b, (color.a or 255) * a)
	draw.NoTexture()
	for i = 1, RING_N do
		local c0, s0, c1, s1 = ringCos[i], ringSin[i], ringCos[i + 1], ringSin[i + 1]
		local q = ringQuads[i]
		q[1].x, q[1].y = cx + c0 * outer, cy + s0 * outer
		q[2].x, q[2].y = cx + c1 * outer, cy + s1 * outer
		q[3].x, q[3].y = cx + c1 * inner, cy + s1 * inner
		q[4].x, q[4].y = cx + c0 * inner, cy + s0 * inner
		surface.DrawPoly(q)
	end
end

-- A thick line from (x0, y0) to (x1, y1), width w, round where pieces meet.
local function Segment(x0, y0, x1, y1, w)
	local dx, dy = x1 - x0, y1 - y0
	local len = math.sqrt(dx * dx + dy * dy)
	if len < 0.01 then return end
	local nx, ny = -dy / len * w / 2, dx / len * w / 2
	-- Clockwise on screen: Garry's Mod drops polygons wound the other way,
	-- which is why the line never showed.
	local q = segQuad
	q[1].x, q[1].y = x0 - nx, y0 - ny
	q[2].x, q[2].y = x1 - nx, y1 - ny
	q[3].x, q[3].y = x1 + nx, y1 + ny
	q[4].x, q[4].y = x0 + nx, y0 + ny
	surface.DrawPoly(q)
end

-- The stick's line, around (cx, cy) on screen, reaching `reach` at the edge.
local function Line(cx, cy, reach, w, color, a)
	if #path < 2 then return end
	draw.NoTexture()
	surface.SetDrawColor(color.r, color.g, color.b, (color.a or 255) * a)
	for i = 2, #path do
		local p0, p1 = path[i - 1], path[i]
		Segment(cx + p0[1] * reach, cy - p0[2] * reach, cx + p1[1] * reach, cy - p1[2] * reach, w)
	end
end

local NUB_EDGE = Color(0, 0, 0, 150)

local ORANGE = Color(235, 145, 50) -- the retail line's colour, off the capture

-- How the arrow and the line show now: the arrow's size and opacity (nil
-- while there's none) and the line's opacity as they clear.
local function Arrow(now)
	if not arrow then return nil, nil, 1 end
	local out = 1
	if now > arrow.clear then out = math.Clamp(1 - (now - arrow.clear) / CLEAR_OUT, 0, 1) end
	local t = now - arrow.at
	if t < POP_IN then
		local k = math.Clamp(t / POP_IN, 0, 1)
		return Lerp(k, POP_FROM, POP_TO), Lerp(k, 0.6, 1) * out, out
	end
	return POP_TO, out, out
end

---------------------------------------------------------------------------
-- Skate 3's own Trick Analyzer (the disc's art)
---------------------------------------------------------------------------

-- The analyzer movie's spot on Skate 3's 1280x720 canvas, and the radius
-- the stick's line reaches (the well's fill, inside its ring).
local TA_X, TA_Y, REACH, LINE_W = 640, 571.5, 45, 2.5
local mirrored = {}

-- One shape of the disc's art around (dx, dy) on the canvas, scaled by k and
-- turned left for right when `mirror` (the corners go the other way round
-- too, so the polygon still faces the screen).
local function Art(id, dx, dy, k, a, mirror)
	local art = UI.Art()
	local shape = art and art.shapes[id]
	if not shape then return false end
	for i, piece in ipairs(shape) do
		local q = piece.quad
		if mirror then
			local key = id .. "#" .. i
			q = mirrored[key]
			if not q then
				local p = piece.quad
				q = {}
				for j = 1, 4 do
					local v = p[5 - j]
					q[j] = { -v[1], v[2], v[3], v[4] }
				end
				mirrored[key] = q
			end
		end
		UI.Quad(piece.tex, q, dx, dy, k, 255, 255, 255, 255 * a * ((piece.color and piece.color[4]) or 1))
	end
	return true
end

-- Which side of the middle an arrow's art leans to (-1 left, 1 right, nil
-- for one that goes straight up or down), from its quads' corners.
local artSide = {}
local function ArtSide(id)
	if artSide[id] ~= nil then return artSide[id] or nil end
	local art = UI.Art()
	local shape = art and art.shapes[id]
	if not shape then return nil end
	local sum, n, lo, hi = 0, 0, math.huge, -math.huge
	for _, piece in ipairs(shape) do
		for j = 1, 4 do
			local x = piece.quad[j][1]
			sum, n = sum + x, n + 1
			lo, hi = math.min(lo, x), math.max(hi, x)
		end
	end
	local mean = n > 0 and sum / n or 0
	local side = math.abs(mean) > 0.08 * math.max(hi - lo, 1) and (mean > 0 and 1 or -1) or false
	artSide[id] = side
	return side or nil
end

local function HasAnalyzer()
	local art = UI.Art()
	return art ~= nil and art.shapes ~= nil and art.shapes.ta_backer ~= nil and art.shapes.g_ollie ~= nil
end

local function Right() return cv_pos:GetString() == "right" end

local function DrawAnalyzer(a, now, drop)
	local x, y
	if Right() then
		UI.BeginBottomRight()
		x, y = 1280 - 140, 590 + drop
	else
		-- The canvas centred along the bottom, as the game lays it out.
		local s = math.min(ScrH() / 720, ScrW() / 1280)
		UI.Begin((ScrW() - 1280 * s) / 2, ScrH() - 720 * s, s)
		x, y = TA_X, TA_Y + drop
	end
	Art("ta_backer", x, y, 1, a)
	local size, arrowA, lineA = Arrow(now)
	local cx, cy = UI.P(x, y)
	local s = UI.Scale()
	-- The arrow first, so the stick's line and its tip stay on top of it.
	if size then
		local mirror = arrow.mirror
		local side = arrow.side and ArtSide(arrow.gesture)
		if side then mirror = side ~= arrow.side end
		Art(arrow.gesture, x, y, size, a * arrowA, mirror)
	end
	Line(cx, cy, REACH * s, math.max(1, LINE_W * s), ORANGE, a * lineA)
	-- Where the stick is now: a small orange tip, while it's pushed.
	if stick.x ~= 0 or stick.y ~= 0 then
		local nx, ny = cx + stick.x * REACH * s, cy - stick.y * REACH * s
		Disc(nx, ny, math.max(2, 4 * s) + s, NUB_EDGE, a)
		Disc(nx, ny, math.max(2, 4 * s), ORANGE, a)
	end
end

---------------------------------------------------------------------------
-- The drawn gate (no disc art, or the other looks)
---------------------------------------------------------------------------

local LOOKS = {
	skate3 = {
		gate = Color(0, 0, 0, 120), rim = Color(243, 237, 210, 70), lit = Color(243, 237, 210, 220),
		cross = Color(243, 237, 210, 28), line = ORANGE, nub = Color(255, 254, 236),
	},
	minimal = {
		gate = Color(0, 0, 0, 150), rim = Color(255, 255, 255, 50), lit = Color(255, 255, 255, 230),
		cross = Color(255, 255, 255, 22), line = Color(255, 255, 255, 220), nub = Color(255, 255, 255),
	},
	hl2 = {
		gate = Color(0, 0, 0, 76), rim = Color(255, 220, 0, 50), lit = Color(255, 220, 0, 230),
		cross = Color(255, 220, 0, 22), line = Color(255, 220, 0, 200), nub = Color(255, 220, 0, 230),
	},
}

-- Where the gate goes and how big, in screen pixels: its centre and radius.
local function Place(style)
	local s = ScrH() / 720
	local r = 44 * s
	if Right() then return ScrW() - 150 * s, ScrH() - 130 * s, r, s end
	return ScrW() / 2, ScrH() - 148.5 * s, r, s
end

local function DrawGate(style, a, now, drop)
	local look = LOOKS[style] or LOOKS.minimal
	local cx, cy, R, s = Place(style)
	cy = cy + drop * s
	local nubR = R * 0.16
	local reach = R - 3 * s
	Disc(cx, cy, R, look.gate, a)
	surface.SetDrawColor(look.cross.r, look.cross.g, look.cross.b, look.cross.a * a)
	surface.DrawRect(cx - reach, cy - s * 0.5, reach * 2, math.max(1, s))
	surface.DrawRect(cx - s * 0.5, cy - reach, math.max(1, s), reach * 2)
	-- The rim lights up when the stick hits the edge, the flick's moment.
	local push = math.sqrt(stick.x * stick.x + stick.y * stick.y)
	local lit = math.Clamp((push - 0.85) / 0.15, 0, 1)
	local rimW = 2 * s
	Ring(cx, cy, R - rimW, R, look.rim, a * (1 - lit))
	if lit > 0 then Ring(cx, cy, R - rimW * 1.5, R, look.lit, a * lit) end
	local _, _, lineA = Arrow(now)
	Line(cx, cy, reach, math.max(1, 3 * s), look.line, a * lineA)
	local nx, ny = cx + stick.x * reach, cy - stick.y * reach
	Disc(nx, ny, nubR + 1.5 * s, NUB_EDGE, a)
	Disc(nx, ny, nubR, look.nub, a)
end

-- How long it stays after the stick was last pushed (with no arrow up).
local LINGER = 0.6

-- Shown only while there's something in it: the stick pushed, a line or an
-- arrow up, and a moment after. Never in a bail or under the L1 menu.
local function Shown(pose, now)
	if not cv_on:GetBool() or not pose then return false end
	if S3GM_Menu and S3GM_Menu.Visible() then return false end
	if (pose.state or ""):find("^Wipeout") then return false end
	return arrow ~= nil or now - usedAt < LINGER
end

-- `drop`: how far down the landing thump has the score this frame (canvas
-- pixels, 720 high); the widget goes down and back with it.
function FlickIt.Draw(pose, drop)
	local now = RealTime()
	drop = tonumber(drop) or 0
	local dt = lastDraw and math.Clamp(now - lastDraw, 0, 0.1) or 0
	lastDraw = now
	local target = Shown(pose, now) and 1 or 0
	if alpha < target then alpha = math.min(target, alpha + dt / FADE)
	elseif alpha > target then alpha = math.max(target, alpha - dt / FADE) end
	if alpha <= 0 then
		if target == 0 then Clear() end
		return
	end
	local style = UI.Style()
	if style == "skate3" and HasAnalyzer() then return DrawAnalyzer(alpha, now, drop) end
	DrawGate(style, alpha, now, drop)
end

S3GM_FlickIt = FlickIt
return FlickIt
