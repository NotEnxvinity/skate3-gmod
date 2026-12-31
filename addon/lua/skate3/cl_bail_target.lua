-- Skate 3's bail target: when a bail throws the skater through the air, a
-- red and white bullseye lies on the ground where the body is going to hit,
-- and it goes the moment they land (Enx's retail Hall of Meat clip). The
-- engine has no such marker for us, so the landing is worked out here: the
-- body's middle (the average of its bones) and how fast it moves, carried on
-- under gravity until the path meets the world. Worked out again every
-- simulation step, so the tumble's own pushes keep it honest.
--
-- skate3_bail_target: 2 only with Hall of Meat on (the default: retail shows
-- it only there, Enx says), 1 every bail through the air, 0 never.

local Target = {}

local cv = CreateClientConVar("skate3_bail_target", "2", true, false,
	"Bail target: a bullseye where a bail through the air will land (2 only in Hall of Meat, the default, as Skate 3; 1 every bail; 0 off)", 0, 2)

local cv_opacity = CreateClientConVar("skate3_bail_target_opacity", "0.55", true, false,
	"How solid the bail target is drawn (0 invisible, 1 fully solid; Skate 3's lets the ground show through)", 0, 1)

local UNITS = 39.37 -- map units per metre
local GRAVITY = 9.8 * UNITS -- the bail's ragdoll falls at the engine's 9.8 m/s/s
local TICK = 1 / 60
local STEP = 1 / 30 -- the predicted path is traced in pieces this long...
local HORIZON = 4 -- ...up to this many seconds ahead
local SHOW_AFTER = 0.3 -- only a fall that lasts this long gets a target...
local SHOW_DROP = 1.2 * UNITS -- ...and drops at least this far
local HIT_AT = 0.06 -- the body this close (seconds) to the ground has landed
local REARM = 0.5 -- after a landing, only a new flight this long shows one again
local SIZE = 1.4 * UNITS -- across, matched by eye to the skater in the clip
local FADE_IN, FADE_OUT = 0.12, 0.15
local SNAP = 2 * UNITS -- a predicted spot further than this off jumps there
local FOLLOW = 12 -- otherwise the shown spot follows the predicted one this fast

-- The marker's rings from the clip, centre out: radius (of the whole) and colour.
local RED = Color(228, 66, 56)
local WHITE = Color(246, 238, 232)
local RINGS = {
	{ 0.2, RED },
	{ 0.48, WHITE },
	{ 0.84, RED },
	{ 1, WHITE },
}

local history = {} -- the body's middle over the last few steps: { tick, pos }
local lastTick
local shown -- { pos, normal, alpha, since } while a target is up
local landed = false -- this flight has landed: no target until a new one
local fading -- the last target, fading out after the landing

local function Pos(m)
	return Vector(m[4], m[8], m[12])
end

-- The body's middle: every bone the pose has, averaged. Steadier than the hips
-- alone, which swing about while the arms and legs flail.
local function Middle(bones)
	local sum, n = Vector(), 0
	for _, m in pairs(bones) do
		if istable(m) and m[12] then
			sum:Add(Pos(m))
			n = n + 1
		end
	end
	if n == 0 then return nil end
	return sum / n
end

-- Where a body at pos moving at vel meets the world, and how soon.
local function Predict(pos, vel, ply)
	local p, v, t = pos, Vector(vel), 0
	local down = Vector(0, 0, -GRAVITY)
	while t < HORIZON do
		local np = p + v * STEP + down * (0.5 * STEP * STEP)
		local tr = util.TraceLine({ start = p, endpos = np, mask = MASK_SOLID, filter = ply })
		if tr.Hit and not tr.StartSolid then
			return tr.HitPos, tr.HitNormal, t + STEP * tr.Fraction
		end
		p, t = np, t + STEP
		v:Add(down * STEP)
	end
	return nil
end

local function Clear()
	history, lastTick, landed = {}, nil, false
	if shown then
		fading, shown = shown, nil
		fading.since = RealTime()
	end
end

local function Wanted(meat)
	local mode = cv:GetInt()
	return mode == 1 or (mode == 2 and meat)
end

-- Every frame while riding, with the pose; meat says Hall of Meat is on.
function Target.Update(pose, ply, meat)
	local bailing = pose and pose.state and pose.state:find("^Wipeout") ~= nil
	if not Wanted(meat) or not bailing or not pose.bones or (pose.invincible or 0) > 0 then
		Clear()
		return
	end
	local tick = pose.tick
	if tick == nil or tick == lastTick then return end
	-- The ride started over (a marker, a respawn): a different bail.
	if lastTick and tick < lastTick then Clear() end
	lastTick = tick
	local mid = Middle(pose.bones)
	if not mid then return end
	history[#history + 1] = { tick = tick, pos = mid }
	while #history > 4 do table.remove(history, 1) end
	if #history < 3 then return end
	-- Speed over the last few steps, not one: one step is mostly flailing.
	local first, latest = history[1], history[#history]
	local dt = (latest.tick - first.tick) * TICK
	if dt <= 0 then return end
	local vel = (latest.pos - first.pos) / dt
	-- That speed is the one halfway back; gravity has had its say since.
	vel.z = vel.z - GRAVITY * dt * 0.5
	local at, normal, eta = Predict(mid, vel, ply)
	local now = RealTime()
	if shown then
		if not at or eta <= HIT_AT then
			-- Down: the target goes with the hit.
			fading, shown, landed = shown, nil, true
			fading.since = now
			return
		end
		if at:Distance(shown.pos) > SNAP then
			shown.pos, shown.normal = at, normal
		else
			shown.goal, shown.goalNormal = at, normal
		end
		return
	end
	if not at then return end
	if landed then
		-- Bounced back up: only a real new flight gets a target again.
		if eta >= REARM then landed = false else return end
	end
	if eta >= SHOW_AFTER and mid.z - at.z >= SHOW_DROP then
		shown = { pos = at, normal = normal, since = now }
		fading = nil
	end
end

-- Every frame: eases the shown target toward the latest landing spot.
local function Follow(frame)
	if not shown or not shown.goal then return end
	local k = math.min(1, frame * FOLLOW)
	shown.pos = LerpVector(k, shown.pos, shown.goal)
	shown.normal = LerpVector(k, shown.normal, shown.goalNormal):GetNormalized()
end

---------------------------------------------------------------------------
-- Drawing: flat rings on the ground, a touch above it so it doesn't flicker.

local material = CreateMaterial("skate3_bail_target", "UnlitGeneric", {
	["$basetexture"] = "color/white",
	["$vertexcolor"] = 1,
	["$vertexalpha"] = 1,
	["$translucent"] = 1,
	["$nocull"] = 1,
})

local SEGMENTS = 48
local circle = {}
for i = 0, SEGMENTS do
	local a = i / SEGMENTS * math.pi * 2
	circle[i] = { math.cos(a), math.sin(a) }
end

local function Ring(center, right, up, inner, outer, color, alpha)
	local r, g, b, a = color.r, color.g, color.b, color.a * alpha
	-- An extra soft band on the outside edge only, so the rim isn't jagged.
	for i = 0, SEGMENTS - 1 do
		local c0, c1 = circle[i], circle[i + 1]
		local i0 = center + right * (c0[1] * inner) + up * (c0[2] * inner)
		local i1 = center + right * (c1[1] * inner) + up * (c1[2] * inner)
		local o0 = center + right * (c0[1] * outer) + up * (c0[2] * outer)
		local o1 = center + right * (c1[1] * outer) + up * (c1[2] * outer)
		mesh.Position(i0) mesh.Color(r, g, b, a) mesh.AdvanceVertex()
		mesh.Position(o0) mesh.Color(r, g, b, a) mesh.AdvanceVertex()
		mesh.Position(o1) mesh.Color(r, g, b, a) mesh.AdvanceVertex()
		mesh.Position(i0) mesh.Color(r, g, b, a) mesh.AdvanceVertex()
		mesh.Position(o1) mesh.Color(r, g, b, a) mesh.AdvanceVertex()
		mesh.Position(i1) mesh.Color(r, g, b, a) mesh.AdvanceVertex()
	end
end

local function DrawAt(pos, normal, alpha)
	-- See-through like retail's, where the ground shows through the rings.
	alpha = alpha * math.Clamp(cv_opacity:GetFloat(), 0, 1)
	if alpha <= 0 then return end
	local right = normal:Cross(math.abs(normal.z) < 0.9 and Vector(0, 0, 1) or Vector(1, 0, 0)):GetNormalized()
	local up = normal:Cross(right)
	local center = pos + normal * 0.6
	local radius = SIZE / 2
	render.SetMaterial(material)
	mesh.Begin(MATERIAL_TRIANGLES, (#RINGS + 1) * SEGMENTS * 2)
	local inner = 0
	for _, ring in ipairs(RINGS) do
		Ring(center, right, up, inner * radius, ring[1] * radius, ring[2], alpha)
		inner = ring[1]
	end
	-- The soft edge: the outer white fading out over a few percent.
	local r, g, b = WHITE.r, WHITE.g, WHITE.b
	for i = 0, SEGMENTS - 1 do
		local c0, c1 = circle[i], circle[i + 1]
		local i0 = center + (right * c0[1] + up * c0[2]) * radius
		local i1 = center + (right * c1[1] + up * c1[2]) * radius
		local o0 = center + (right * c0[1] + up * c0[2]) * radius * 1.04
		local o1 = center + (right * c1[1] + up * c1[2]) * radius * 1.04
		mesh.Position(i0) mesh.Color(r, g, b, 255 * alpha) mesh.AdvanceVertex()
		mesh.Position(o0) mesh.Color(r, g, b, 0) mesh.AdvanceVertex()
		mesh.Position(o1) mesh.Color(r, g, b, 0) mesh.AdvanceVertex()
		mesh.Position(i0) mesh.Color(r, g, b, 255 * alpha) mesh.AdvanceVertex()
		mesh.Position(o1) mesh.Color(r, g, b, 0) mesh.AdvanceVertex()
		mesh.Position(i1) mesh.Color(r, g, b, 255 * alpha) mesh.AdvanceVertex()
	end
	mesh.End()
end

-- In PostDrawTranslucentRenderables, while riding.
function Target.Draw()
	local now = RealTime()
	Follow(FrameTime())
	if shown then
		DrawAt(shown.pos, shown.normal, math.Clamp((now - shown.since) / FADE_IN, 0, 1))
	end
	if fading and fading.since then
		local alpha = 1 - (now - fading.since) / FADE_OUT
		if alpha <= 0 then fading = nil else DrawAt(fading.pos, fading.normal, alpha) end
	end
end

-- Off the board for good (the ride ended): nothing stays on the ground.
function Target.Reset()
	Clear()
	fading = nil
end

return Target
