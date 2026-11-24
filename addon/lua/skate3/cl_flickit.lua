-- The flick-it stick: a small gate in the bottom right that shows the trick
-- stick (the right stick, or the mouse when skating on the keyboard) as the
-- simulation gets it. A nub sits where the stick is and a short trail behind
-- it draws the flick, so a 360 flip's half circle or a nollie's push up reads
-- at a glance. It follows the chosen look (skate3_ui_style): Skate 3's cream
-- and line blue, the minimal look's white, or Half-Life 2's yellow. Shown
-- while on the board; skate3_ui_flickit 0 turns it off.

local UI = S3GM_UI

local FlickIt = {}

local cv_on = CreateClientConVar("skate3_ui_flickit", "1", true, false,
	"Show the flick-it stick in the bottom right while skating (1 on, 0 off)")

-- How long the trail is (seconds) and the most points it keeps.
local TRAIL, MAX_POINTS = 0.35, 48
-- Below this the stick counts as resting: no trail, nub in the middle.
local DEADZONE = 0.08
local FADE = 0.25 -- seconds to fade in or out

local stick = { x = 0, y = 0 }
local trail = {} -- { t, x, y }, oldest first
local alpha, lastDraw = 0, nil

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
function FlickIt.Feed(input, analog, now)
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
end

function FlickIt.Reset()
	stick.x, stick.y = 0, 0
	trail = {}
	alpha, lastDraw = 0, nil
end

-- What the widget has now, for tests: the stick and how many trail points.
function FlickIt.State() return stick.x, stick.y, #trail, alpha end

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
	return not state:find("^Biped") and not state:find("^Wipeout")
end

function FlickIt.Draw(pose)
	local now = RealTime()
	local dt = lastDraw and math.Clamp(now - lastDraw, 0, 0.1) or 0
	lastDraw = now
	local target = Shown(pose) and 1 or 0
	if alpha < target then alpha = math.min(target, alpha + dt / FADE)
	elseif alpha > target then alpha = math.max(target, alpha - dt / FADE) end
	if alpha <= 0 then return end

	local style = UI.Style()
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

	-- The nub, with a dark edge so it reads over any map.
	local nx, ny = cx + stick.x * reach, cy - stick.y * reach
	Disc(nx, ny, nubR + 1.5 * s, NUB_EDGE, a)
	Disc(nx, ny, nubR, look.nub, a)
end

S3GM_FlickIt = FlickIt
return FlickIt
