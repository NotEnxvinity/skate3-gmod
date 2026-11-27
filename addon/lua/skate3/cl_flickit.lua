-- The flick-it widget, bottom right. In the Skate 3 look it is the game's own
-- Trick Analyzer (pause menu, Learn and On Screen Help), drawn from the
-- player's disc by setup: the stick well with its "RS" bubble, and for each
-- trick the arrow of the flick that does it (56 of them, from the disc's
-- gesture_item movie), mirrored for a goofy or switch skater the way the game
-- mirrors the flicks. A new trick's arrow pops in big and settles, the way the
-- analyzer's own gestureOn clip does, then stays in the well until the next.
--
-- Without the disc's art (or in the minimal and Half-Life 2 looks) it is a
-- drawn gate instead: a nub where the trick stick is and, after a trick, the
-- line the stick drew for it, held until the next one.
-- skate3_ui_flickit 0 turns it off.

local UI = S3GM_UI

local FlickIt = {}

local cv_on = CreateClientConVar("skate3_ui_flickit", "1", true, false,
	"Show the flick-it stick in the bottom right while skating (1 on, 0 off)")

-- How long the trail is (seconds) and the most points it keeps: long enough
-- for a 360 flip's whole scoop, which the trick's name follows.
local TRAIL, MAX_POINTS = 0.5, 64
-- Below this the stick counts as resting: no trail, nub in the middle.
local DEADZONE = 0.08
local FADE = 0.25 -- seconds to fade in or out

local stick = { x = 0, y = 0 }
local trail = {} -- { t, x, y }, oldest first
local alpha, lastDraw = 0, nil
-- The last trick: its gesture (the disc's g_<name>, nil if the disc has no
-- arrow for it), whether the arrow is mirrored, when it came in, and the line
-- the stick drew for it (the drawn gate's).
local shown = { gesture = nil, mirror = false, at = -math.huge, line = nil }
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

-- This frame's trick stick: the pad's (from skate3.GetInput) and the
-- keyboard's (analog[3], analog[4]), whichever of each axis is pushed
-- further, the way the module merges them for the simulation. Up is +y.
function FlickIt.Feed(input, analog, now, pose)
	local px, py = 0, 0
	if input then px, py = Axis(input.rx), Axis(input.ry) end
	local kx, ky = analog and analog[3] or 0, analog and analog[4] or 0
	local x = math.abs(kx) > math.abs(px) and kx or px
	local y = math.abs(ky) > math.abs(py) and ky or py
	x, y = Dead(x, y)
	stick.x, stick.y = x, y
	now = now or RealTime()
	if x ~= 0 or y ~= 0 then
		trail[#trail + 1] = { now, x, y }
		if #trail > MAX_POINTS then table.remove(trail, 1) end
	end
	while trail[1] and now - trail[1][1] > TRAIL do table.remove(trail, 1) end
	if pose then FlickIt.Watch(pose, now) end
end

function FlickIt.Reset()
	stick.x, stick.y = 0, 0
	trail = {}
	alpha, lastDraw = 0, nil
	shown = { gesture = nil, mirror = false, at = -math.huge, line = nil }
	lastLabel, lastCount = nil, nil
end

-- What the widget has now, for tests: the stick and how many trail points.
function FlickIt.State() return stick.x, stick.y, #trail, alpha end
function FlickIt.Shown() return shown.gesture, shown.mirror, shown.line and #shown.line or 0 end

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

-- Natural stance: the same reading as the score's (cl_score.lua).
local function Goofy()
	local want = GetConVar("skate3_stance")
	return not want or want:GetString() ~= "regular"
end

-- Each step: a new trick from the engine (pose.score's label or its counter
-- changed) takes the widget's arrow, and the stick's line for the drawn gate.
function FlickIt.Watch(pose, now)
	local sc = pose and pose.score
	if not sc then return end
	local label, count = sc.trick or "", sc.tricks
	local new = label ~= "" and (label ~= lastLabel or (count ~= nil and count ~= lastCount))
	lastLabel, lastCount = label, count
	if not new then return end
	local gesture, mirror = FlickIt.Gesture(label)
	-- The game draws the arrows for a regular skater and flips them for the
	-- other stance: goofy, or riding switch.
	local switch = sc.switch or sc.takeoff_switch
	if Goofy() ~= (switch and true or false) then mirror = not mirror end
	-- A manual, a grab, a powerslide: keep the last flip's arrow.
	if not gesture then return end
	local line = {}
	for i, p in ipairs(trail) do line[i] = { p[2], p[3] } end
	shown = { gesture = gesture, mirror = mirror, at = now or RealTime(), line = #line >= 2 and line or nil }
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

-- A thick line from (x0, y0) to (x1, y1), width w.
local function Segment(x0, y0, x1, y1, w)
	local dx, dy = x1 - x0, y1 - y0
	local len = math.sqrt(dx * dx + dy * dy)
	if len < 0.01 then return end
	local nx, ny = -dy / len * w / 2, dx / len * w / 2
	local q = segQuad
	q[1].x, q[1].y = x0 + nx, y0 + ny
	q[2].x, q[2].y = x1 + nx, y1 + ny
	q[3].x, q[3].y = x1 - nx, y1 - ny
	q[4].x, q[4].y = x0 - nx, y0 - ny
	surface.DrawPoly(q)
end

local NUB_EDGE = Color(0, 0, 0, 150)

-- Each look's colours: the gate, its rim, the rim lit at the edge, the trail
-- and the nub.
local LOOKS = {
	skate3 = {
		gate = Color(0, 0, 0, 120), rim = Color(243, 237, 210, 70), lit = Color(243, 237, 210, 220),
		cross = Color(243, 237, 210, 28), trail = Color(145, 199, 219), nub = Color(255, 254, 236),
	},
	minimal = {
		gate = Color(0, 0, 0, 150), rim = Color(255, 255, 255, 50), lit = Color(255, 255, 255, 230),
		cross = Color(255, 255, 255, 22), trail = Color(255, 255, 255, 200), nub = Color(255, 255, 255),
	},
	hl2 = {
		gate = Color(0, 0, 0, 76), rim = Color(255, 220, 0, 50), lit = Color(255, 220, 0, 230),
		cross = Color(255, 220, 0, 22), trail = Color(255, 220, 0, 170), nub = Color(255, 220, 0, 230),
	},
}

-- Where the gate goes and how big, in screen pixels: its centre and radius.
local function Place(style)
	if style == "skate3" then
		-- Skate 3's 1280x720 canvas pinned bottom right: the score disc's
		-- height (its centre is at y 604) mirrored to the right edge.
		local s = UI.BeginBottomRight()
		local cx, cy = UI.P(1280 - 120, 610)
		return cx, cy, 44 * s, s
	elseif style == "hl2" then
		-- On Half-Life 2's 480-line grid, in from the corner like its HUD rows.
		local s = ScrH() / 480
		local r = 22 * s
		return ScrW() - 12 * s - r, ScrH() - 12 * s - r, r, s * 1.5
	end
	local s = ScrH() / 1080
	return ScrW() - 130 * s, ScrH() - 150 * s, 66 * s, s * 1.5
end

local function Shown(pose)
	if not cv_on:GetBool() or not pose then return false end
	if S3GM_Menu and S3GM_Menu.Visible() then return false end
	local state = pose.state or ""
	return not state:find("^Biped") and not state:find("^Wipeout") and state ~= "OffBoardPushing"
end

---------------------------------------------------------------------------
-- Skate 3's own Trick Analyzer (the disc's art)
---------------------------------------------------------------------------

-- Where the analyzer sits on Skate 3's 1280x720 canvas: bottom right, level
-- with the score disc bottom left (the analyzer movie itself centres it at
-- 640, 571.5; its well is the gesture item at 0.95).
local TA_X, TA_Y, TA_WELL = 1280 - 150, 598, 0.95
local FRAME = 0.016
-- The analyzer's gestureOn clip (mGestureAnim, in frames of 16 ms): the arrow
-- comes in at 1.75 times the well's size and 60% opacity and settles to 1.5
-- over 6 frames, holds 20 frames, then fades out over 6. The well's own arrow
-- stays until the next trick.
local POP_IN, POP_HOLD, POP_OUT = 6 * FRAME, 20 * FRAME, 6 * FRAME
local POP_FROM, POP_TO = 1.75, 1.5
local LABEL = "RS" -- ID_CAC_RIGHTANALOG_ABBREVIATION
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

local function HasAnalyzer()
	local art = UI.Art()
	return art ~= nil and art.shapes ~= nil and art.shapes.ta_well ~= nil and art.shapes.g_ollie ~= nil
end

local function DrawAnalyzer(a, now)
	UI.BeginBottomRight()
	Art("ta_backer", TA_X, TA_Y, 1, a)
	Art("ta_well", TA_X, TA_Y, TA_WELL, a)
	local info = UI.Art().analyzer
	if info then
		local c = info.label_color or "#ff778594"
		local col = Color(tonumber(c:sub(4, 5), 16) or 119, tonumber(c:sub(6, 7), 16) or 133, tonumber(c:sub(8, 9), 16) or 148)
		UI.Futura(LABEL, TA_X + info.label_x * TA_WELL, TA_Y + info.label_y * TA_WELL, (info.label_h or 12) * TA_WELL,
			col, a, TEXT_ALIGN_CENTER)
	end
	if not shown.gesture then return end
	local t = now - shown.at
	-- The pop: the gesture item drawn bigger over the well, coming in and going.
	local popA, popK
	if t < POP_IN then
		local k = t / POP_IN
		popK, popA = Lerp(k, POP_FROM, POP_TO), Lerp(k, 0.6, 1)
	elseif t < POP_IN + POP_HOLD then
		popK, popA = POP_TO, 1
	elseif t < POP_IN + POP_HOLD + POP_OUT then
		popK, popA = POP_TO, 1 - (t - POP_IN - POP_HOLD) / POP_OUT
	end
	-- The well's arrow comes in as the pop goes.
	local wellA = math.Clamp((t - POP_IN - POP_HOLD) / POP_OUT, 0, 1)
	if wellA > 0 then Art(shown.gesture, TA_X, TA_Y, TA_WELL, a * wellA, shown.mirror) end
	if popA then Art(shown.gesture, TA_X, TA_Y, TA_WELL * popK / POP_TO, a * popA, shown.mirror) end
end

function FlickIt.Draw(pose)
	local now = RealTime()
	local dt = lastDraw and math.Clamp(now - lastDraw, 0, 0.1) or 0
	lastDraw = now
	local target = Shown(pose) and 1 or 0
	if alpha < target then alpha = math.min(target, alpha + dt / FADE)
	elseif alpha > target then alpha = math.max(target, alpha - dt / FADE) end
	if alpha <= 0 then
		-- Off the board: the next ride starts with an empty well.
		if target == 0 then shown = { gesture = nil, mirror = false, at = -math.huge, line = nil } end
		return
	end

	local style = UI.Style()
	if style == "skate3" and HasAnalyzer() then return DrawAnalyzer(alpha, now) end
	local look = LOOKS[style] or LOOKS.minimal
	local cx, cy, R, s = Place(style)
	local a = alpha
	local nubR = R * 0.24
	local reach = R - nubR - 2 * s -- how far the nub's centre travels

	Disc(cx, cy, R, look.gate, a)
	-- A faint cross marks the gate's middle.
	surface.SetDrawColor(look.cross.r, look.cross.g, look.cross.b, look.cross.a * a)
	surface.DrawRect(cx - reach, cy - s * 0.5, reach * 2, math.max(1, s))
	surface.DrawRect(cx - s * 0.5, cy - reach, math.max(1, s), reach * 2)
	-- The rim lights up when the stick hits the edge, the flick's moment.
	local push = math.sqrt(stick.x * stick.x + stick.y * stick.y)
	local lit = math.Clamp((push - 0.85) / 0.15, 0, 1)
	local rimW = 2 * s
	Ring(cx, cy, R - rimW, R, look.rim, a * (1 - lit))
	if lit > 0 then Ring(cx, cy, R - rimW * 1.5, R, look.lit, a * lit) end

	-- The trail: older points thinner and fainter.
	local n = #trail
	if n >= 2 then
		draw.NoTexture()
		local c = look.trail
		for i = 2, n do
			local p0, p1 = trail[i - 1], trail[i]
			local age = math.Clamp((now - p1[1]) / TRAIL, 0, 1)
			local k = 1 - age
			surface.SetDrawColor(c.r, c.g, c.b, (c.a or 255) * a * k)
			Segment(cx + p0[2] * reach, cy - p0[3] * reach, cx + p1[2] * reach, cy - p1[3] * reach,
				math.max(1, nubR * 0.9 * (0.35 + 0.65 * k)))
		end
	end

	-- The last trick's line, as the stick drew it, held until the next trick
	-- (and fading when the stick is moving again, so the live trail reads).
	local line = shown.line
	if line and #trail < 2 then
		draw.NoTexture()
		local c = look.trail
		local k = math.Clamp((now - shown.at) / 0.15, 0, 1)
		surface.SetDrawColor(c.r, c.g, c.b, (c.a or 255) * a * k * 0.9)
		for i = 2, #line do
			Segment(cx + line[i - 1][1] * reach, cy - line[i - 1][2] * reach, cx + line[i][1] * reach, cy - line[i][2] * reach,
				math.max(1, nubR * 0.6))
		end
	end

	-- The nub, with a dark edge so it reads over any map.
	local nx, ny = cx + stick.x * reach, cy - stick.y * reach
	Disc(nx, ny, nubR + 1.5 * s, NUB_EDGE, a)
	Disc(nx, ny, nubR, look.nub, a)
end

S3GM_FlickIt = FlickIt
return FlickIt
