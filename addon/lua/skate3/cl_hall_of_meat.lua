-- Injuries, and Hall of Meat after Skate 3's. Each body part is watched
-- while the skater tumbles; a hard hit on something counts, and enough of
-- them fracture or break it. That always runs: the server's bail damage
-- (skate3_bail_damage) charges for injuries and its blood (skate3_blood)
-- splats where the hard hits land. With Hall of Meat on, bails also score,
-- in red, and the hurt bones show through the skater: fractures white and
-- breaks light red, as retail. The skeleton is Skate 3's own (the disc's dem_bones_hom model,
-- read by setup into data/skate3/assets/skeleton; skate3_hom_look picks it
-- or the plain X-ray lines). The engine has no injuries of its own, so the
-- hits are read off the bail's bones here; the numbers are our tuning.
-- Bail on purpose: both triggers and both sticks clicked.
--
-- Every hit is also announced to the rest of the mod with the hook
-- "Skate3BodyHit" (cl_sounds.lua plays the impacts and bone breaks from it, so
-- what you hear is exactly what scored): one table with
--   part      the body part's id ("skull", "lshin"...)
--   bone      the engine bone it's read from
--   severity  how hard it hit, m/s of speed lost in one step
--   pos       where it hit; normal, matType: what it hit
--   level     the part's injury after this hit: 0 sound, 1 fractured, 2 broken
--   injury    set to the new level (1 or 2) when this hit is what hurt it

local Meat = {}

local cv_meat = CreateClientConVar("skate3_hall_of_meat", "1", true, false,
	"Hall of Meat: bails score points and break bones (1 on, 0 off)")

function Meat.Enabled()
	return cv_meat:GetBool()
end

local cv_look = CreateClientConVar("skate3_hom_look", "skeleton", true, false,
	"Hall of Meat's bones: skeleton (Skate 3's own, from your disc) or xray (plain bone lines)")
local cv_skull = CreateClientConVar("skate3_hom_skull", "1", true, false,
	"Hall of Meat's skeleton shows its skull (1 on, 0 off)")

local UNITS = 39.37 -- map units per metre
local TICK = 1 / 60 -- the simulation's step
-- A part's speed changing this much in one step (m/s), against something
-- solid, is a hit.
local HIT = 3.5
-- A part is fractured, then broken, by one hit this hard or by this much
-- damage added up over the bail.
local FRACTURE_HIT, FRACTURE_TOTAL = 6, 9
local BREAK_HIT, BREAK_TOTAL = 10, 18
-- Points: each hit by how hard it was, more for each new injury, and the
-- distance tumbled.
local HIT_POINTS = 12 -- times the hit squared
local FRACTURE_POINTS, BREAK_POINTS = 750, 2000
local TUMBLE_POINTS = 25 -- per metre
-- One part counts one hit at a time while it scrapes along.
local COOLDOWN = 0.2
-- Hits at least this hard (m/s) bleed, when the server allows blood.
local BLOOD_HIT = 6
local BLOOD_GAP = 0.15
local lastBlood = -math.huge

-- Body parts and the bones they're read from.
local PARTS = {
	{ id = "skull", bones = { "HEAD" } },
	{ id = "spine", bones = { "SPINE2", "SPINE3", "NECK" } },
	{ id = "ribs", bones = { "SPINE1" } },
	{ id = "pelvis", bones = { "HIPS", "SPINE" } },
	{ id = "lcollar", bones = { "LEFTSHOULDER" } },
	{ id = "rcollar", bones = { "RIGHTSHOULDER" } },
	{ id = "larm", bones = { "LEFTARM" } },
	{ id = "rarm", bones = { "RIGHTARM" } },
	{ id = "lforearm", bones = { "LEFTFOREARM" } },
	{ id = "rforearm", bones = { "RIGHTFOREARM" } },
	{ id = "lhand", bones = { "LEFTHAND" } },
	{ id = "rhand", bones = { "RIGHTHAND" } },
	{ id = "lfemur", bones = { "LEFTUPLEG" } },
	{ id = "rfemur", bones = { "RIGHTUPLEG" } },
	{ id = "lshin", bones = { "LEFTLEG" } },
	{ id = "rshin", bones = { "RIGHTLEG" } },
	{ id = "lfoot", bones = { "LEFTFOOT", "LEFTTOEBASE" } },
	{ id = "rfoot", bones = { "RIGHTFOOT", "RIGHTTOEBASE" } },
}

local bail -- the bail being scored: { points, parts = { id -> state }, ... }
local last -- the last bail, kept while its score shows
local lastTick
local lastBones -- the skater's bones this frame, for the X-ray
local lastPos -- where the skater is, for scaling the skeleton to the model
local track = {} -- id -> { pos, vel, coolUntil }
local hipsAt
local quietUntil = 0 -- no bail starts before this time (Meat.Quiet)

local function Pos(m)
	return Vector(m[4], m[8], m[12])
end

local function PartPos(bones, part)
	local sum, n = Vector(), 0
	for _, name in ipairs(part.bones) do
		local m = bones[name]
		if m then
			sum:Add(Pos(m))
			n = n + 1
		end
	end
	return n > 0 and sum / n or nil
end

local cv_blood = GetConVar("skate3_blood")

-- The server applies injury damage and draws blood for everyone.
local function Tell(index, level)
	net.Start("skate3_injury")
	net.WriteUInt(index, 5)
	net.WriteUInt(level, 2)
	net.SendToServer()
end

local function Bleed(tr, now)
	if not (cv_blood and cv_blood:GetBool()) or now - lastBlood < BLOOD_GAP then return end
	lastBlood = now
	net.Start("skate3_blood")
	net.WriteVector(tr.HitPos)
	net.WriteNormal(tr.HitNormal)
	net.SendToServer()
end

local function Hit(index, part, state, severity, now, tr)
	state.damage = state.damage + severity
	bail.points = bail.points + severity * severity * HIT_POINTS
	local level, injury = state.level, nil
	if severity >= BREAK_HIT or state.damage >= BREAK_TOTAL then
		level = 2
	elseif severity >= FRACTURE_HIT or state.damage >= FRACTURE_TOTAL then
		level = math.max(level, 1)
	end
	if level > state.level then
		-- The engine's own broken-bone shot: slow motion and a shake.
		if level == 2 and Meat.Enabled() and skate3 and skate3.BrokenBone then skate3.BrokenBone(1) end
		Tell(index, level)
		bail.points = bail.points + (level == 2 and BREAK_POINTS or FRACTURE_POINTS)
			- (state.level == 1 and FRACTURE_POINTS or 0)
		state.level = level
		injury = level
	end
	bail.hitAt = now
	hook.Run("Skate3BodyHit", {
		part = part.id, bone = part.bones[1], severity = severity, pos = tr.HitPos, normal = tr.HitNormal,
		matType = tr.MatType, level = state.level, injury = injury,
	})
end

local told -- the mode switch as the engine last heard it
-- Whether a pose that wasn't a wipeout has come since the last reset. A ride
-- restarted from a bail (the marker, a respawn) can open on the old ride's
-- last pose or on the standing-up pose of the wipeout, and neither is a bail:
-- one begins when the skater goes from riding into a wipeout.
local rideSeen = false

-- Follows the skater every frame while riding.
function Meat.Update(pose, ply)
	local now = RealTime()
	local prevPos = lastPos
	lastBones = pose and pose.bones or nil
	lastPos = pose and pose.pos or nil
	-- The engine's Hall of Meat switch: it lets the camera do its broken-bone shot.
	if told ~= Meat.Enabled() and skate3 and skate3.SetHallOfMeat then
		told = Meat.Enabled()
		skate3.SetHallOfMeat(told and 1 or 0)
	end
	if now < quietUntil then
		Meat.Reset()
		return
	end
	local bailing = pose and pose.state and pose.state:find("^Wipeout") ~= nil
	if pose and pose.state and not bailing then rideSeen = true end
	-- A respawn or a teleport, whatever the pose's state says: the engine's
	-- spawn invincibility is on, or the skater is suddenly somewhere far off.
	-- Either way the bail they were in is over, and the wipeout the pose may
	-- still read (the old ride's last) is not a new one.
	local jumped = false
	if pose and pose.pos and prevPos then
		local dx, dy, dz = pose.pos[1] - prevPos[1], pose.pos[2] - prevPos[2], pose.pos[3] - prevPos[3]
		jumped = dx * dx + dy * dy + dz * dz > 600 * 600
	end
	if pose and ((pose.invincible or 0) > 0 or jumped) then
		if bail then
			print(("[skate3] Hall of Meat: bail ended by a %s"):format(jumped and "teleport" or "respawn"))
			last, bail = bail, nil
			last.endedAt = now
		end
		if bailing then bailing, rideSeen = false, false end
	end
	-- The simulation's tick going backwards is a new ride (a marker, a respawn)
	-- whatever else was reset: its bail is over.
	if bail and lastTick and pose and pose.tick and pose.tick < lastTick then
		print(("[skate3] Hall of Meat: bail ended, tick went back (%d -> %d)"):format(lastTick, pose.tick))
		bail, last, rideSeen = nil, nil, false
		bailing = false
	end
	if not bailing or not pose.bones or (not bail and not rideSeen) then
		if bail then
			last, bail = bail, nil
			last.endedAt = now
			print(("[skate3] Hall of Meat: bail ended (state %s)"):format(tostring(pose and pose.state)))
			-- The engine's own respawn goes through Teleporting (test 5's log: every
			-- bail ended there): the skater is somewhere else already, so nothing
			-- of the bail stays on screen.
			if pose and pose.state and pose.state:find("^Teleport") then last = nil end
		end
		track, lastTick, hipsAt = {}, nil, nil
		return
	end
	if not bail then
		bail = { points = 0, parts = {}, startedAt = now, hitAt = now }
		for _, part in ipairs(PARTS) do bail.parts[part.id] = { damage = 0, level = 0 } end
		last = nil
		print(("[skate3] Hall of Meat: bail started (state %s, tick %s)"):format(pose.state, tostring(pose.tick)))
	end
	-- Only new simulation steps say anything about how the body moved.
	local tick = pose.tick
	if tick == lastTick then return end
	local steps = lastTick and math.Clamp(tick - lastTick, 1, 10) or 1
	lastTick = tick
	local dt = steps * TICK
	local hips = pose.bones.HIPS and Pos(pose.bones.HIPS)
	if hips and hipsAt then
		bail.points = bail.points + hips:Distance(hipsAt) / UNITS * TUMBLE_POINTS
	end
	hipsAt = hips
	for index, part in ipairs(PARTS) do
		local pos = PartPos(pose.bones, part)
		if pos then
			local t = track[part.id]
			if not t then
				track[part.id] = { pos = pos, coolUntil = 0 }
			else
				local vel = (pos - t.pos) / dt
				if t.vel and now >= t.coolUntil then
					local change = (vel - t.vel):Length() / UNITS
					if change >= HIT then
						-- Against something solid, not just the body flailing.
						local reach = t.vel:GetNormalized() * (t.vel:Length() * dt + 6)
						local tr = util.TraceLine({ start = t.pos, endpos = t.pos + reach, mask = MASK_SOLID, filter = ply })
						if tr.Hit then
							Hit(index, part, bail.parts[part.id], change, now, tr)
							if change >= BLOOD_HIT then Bleed(tr, now) end
							t.coolUntil = now + COOLDOWN
						end
					end
				end
				t.pos, t.vel = pos, vel
			end
		end
	end
end

-- The bail to show: the one going on, or the last one, with its points and
-- injuries; nil when there's none.
function Meat.Current()
	if not Meat.Enabled() then return nil end
	if bail then return bail, true end
	return last, false
end

function Meat.Reset()
	if bail or last then print("[skate3] Hall of Meat: cleared by a reset") end
	bail, last, track, lastTick, hipsAt, lastBones, lastPos = nil, nil, {}, nil, nil, nil, nil
	rideSeen = false
end

-- A fresh ride's first moments: no bail starts and none is kept, whatever the
-- first poses say (they can still be the last ride's wipeout).
function Meat.Quiet(seconds)
	quietUntil = RealTime() + seconds
	Meat.Reset()
end

-- Skate 3's X-ray: the skeleton drawn through the skater's body, while the
-- bail goes on and while its score shows after. Like retail (Enx's Hall of
-- Meat clip), a bone only shows once it's hurt: white when fractured, light
-- red when broken; the rest of the skeleton stays hidden. Each line looks like
-- Gmod's Edit Bones view.
local WHITE = Color(235, 235, 235)
local LIGHT_RED = Color(255, 140, 120)
local LEVEL_COLORS = { WHITE, LIGHT_RED }
-- How long the skeleton and the panel stay once the bail is over. The bail ends
-- when the skater is back on their feet (the engine's respawn, or a marker), so
-- they go with it at once, in a short fade, rather than lingering over the
-- respawned skater.
local SHOW_AFTER, FADE = 0, 0.35
Meat.AFTER, Meat.FADE = SHOW_AFTER, FADE
-- The bone pictures Edit Bones draws.
local BONE = Material("widgets/bone.png", "unlitsmooth")
local BONE_SMALL = Material("widgets/bone_small.png", "unlitsmooth")

local function LevelColor(level, alpha)
	local c = LEVEL_COLORS[level]
	return c and ColorAlpha(c, 255 * alpha) or nil
end

local function Bone(a, b, color)
	local length = a:Distance(b)
	if length < 0.5 then return end
	render.SetMaterial(length < 6 and BONE_SMALL or BONE)
	render.DrawBeam(a, b, math.Clamp(length * 0.3, 1, 5), 0, 1, color)
end

-- The playermodel's bones and the body part each belongs to: its own, or the
-- nearest parent's (fingers go with the hand, toes with the foot).
local BODY_PARTS = {
	["ValveBiped.Bip01_Pelvis"] = "pelvis", ["ValveBiped.Bip01_Spine"] = "spine",
	["ValveBiped.Bip01_Spine1"] = "ribs", ["ValveBiped.Bip01_Spine2"] = "ribs",
	["ValveBiped.Bip01_Spine4"] = "spine", ["ValveBiped.Bip01_Neck1"] = "spine",
	["ValveBiped.Bip01_Head1"] = "skull",
	["ValveBiped.Bip01_L_Clavicle"] = "lcollar", ["ValveBiped.Bip01_R_Clavicle"] = "rcollar",
	["ValveBiped.Bip01_L_UpperArm"] = "larm", ["ValveBiped.Bip01_R_UpperArm"] = "rarm",
	["ValveBiped.Bip01_L_Forearm"] = "lforearm", ["ValveBiped.Bip01_R_Forearm"] = "rforearm",
	["ValveBiped.Bip01_L_Hand"] = "lhand", ["ValveBiped.Bip01_R_Hand"] = "rhand",
	["ValveBiped.Bip01_L_Thigh"] = "lfemur", ["ValveBiped.Bip01_R_Thigh"] = "rfemur",
	["ValveBiped.Bip01_L_Calf"] = "lshin", ["ValveBiped.Bip01_R_Calf"] = "rshin",
	["ValveBiped.Bip01_L_Foot"] = "lfoot", ["ValveBiped.Bip01_R_Foot"] = "rfoot",
}
local skeletons = {} -- model -> { [bone] = { parent, part } }, ValveBiped bones only

local function SkeletonOf(ent)
	local model = ent:GetModel()
	if skeletons[model] then return skeletons[model] end
	local out, part = {}, {}
	for i = 0, ent:GetBoneCount() - 1 do
		local name = ent:GetBoneName(i) or ""
		local up = ent:GetBoneParent(i)
		part[i] = BODY_PARTS[name] or (up >= 0 and part[up]) or nil
		-- Only the body's own skeleton: hair, capes and tails aren't bones.
		if up >= 0 and part[i] and name:find("^ValveBiped%.Bip01_") then
			out[i] = { parent = up, part = part[i] }
		end
	end
	skeletons[model] = out
	return out
end

-- The body's own bones; false when it has none of the usual ones.
local function DrawBodyBones(body, parts, alpha)
	if not IsValid(body) then return false end
	local any = false
	for i, b in pairs(SkeletonOf(body)) do
		local m, pm = body:GetBoneMatrix(i), body:GetBoneMatrix(b.parent)
		if m and pm then
			local color = LevelColor(parts[b.part].level, alpha)
			if color then Bone(pm:GetTranslation(), m:GetTranslation(), color) end
			any = true
		end
	end
	return any
end

-- Without a playermodel: the skater's own bones, the same way.
local ENGINE_BONES = {
	{ "HIPS", "SPINE", "pelvis" }, { "SPINE", "SPINE1", "ribs" }, { "SPINE1", "SPINE2", "ribs" },
	{ "SPINE2", "SPINE3", "spine" }, { "SPINE3", "NECK", "spine" }, { "NECK", "HEAD", "skull" },
	{ "SPINE3", "LEFTSHOULDER", "lcollar" }, { "LEFTSHOULDER", "LEFTARM", "lcollar" },
	{ "LEFTARM", "LEFTFOREARM", "larm" }, { "LEFTFOREARM", "LEFTHAND", "lforearm" },
	{ "SPINE3", "RIGHTSHOULDER", "rcollar" }, { "RIGHTSHOULDER", "RIGHTARM", "rcollar" },
	{ "RIGHTARM", "RIGHTFOREARM", "rarm" }, { "RIGHTFOREARM", "RIGHTHAND", "rforearm" },
	{ "HIPS", "LEFTUPLEG", "pelvis" }, { "LEFTUPLEG", "LEFTLEG", "lfemur" },
	{ "LEFTLEG", "LEFTFOOT", "lshin" }, { "LEFTFOOT", "LEFTTOEBASE", "lfoot" },
	{ "HIPS", "RIGHTUPLEG", "pelvis" }, { "RIGHTUPLEG", "RIGHTLEG", "rfemur" },
	{ "RIGHTLEG", "RIGHTFOOT", "rshin" }, { "RIGHTFOOT", "RIGHTTOEBASE", "rfoot" },
}

local function DrawEngineBones(bones, parts, alpha)
	for _, b in ipairs(ENGINE_BONES) do
		local m, n = bones[b[1]], bones[b[2]]
		local color = m and n and LevelColor(parts[b[3]].level, alpha)
		if color then Bone(Pos(m), Pos(n), color) end
	end
end

---------------------------------------------------------------------------
-- Skate 3's own skeleton: the disc's Hall of Meat model, in rigid chunks
-- (setup/skeleton.py). Each chunk is built once as a mesh relative to the
-- skater's bone that carries it and drawn under that bone every frame, the
-- way the board is. Only hurt bones show, as retail: fractured white, broken
-- light red.
local SKELETON = "skate3/assets/skeleton/"
local skeleton -- nil: not tried yet; false: not there; else { groups, textured }
local skeletonNote -- why it isn't there, printed once

local function ReadSkeleton()
	local f = file.Open(SKELETON .. "hom.bin", "rb", "DATA")
	if not f then return nil, "setup hasn't made data/" .. SKELETON .. "hom.bin (run the S3GM setup again)" end
	local ok, groups = pcall(function()
		if f:Read(4) ~= "S3HM" or f:ReadByte() ~= 1 then error("it isn't a version 1 skeleton file") end
		local out = {}
		for _ = 1, f:ReadByte() do
			local g = {}
			g.bone = f:Read(f:ReadByte())
			g.part = f:Read(f:ReadByte())
			local nv, nt = f:ReadLong(), f:ReadLong()
			if nv < 0 or nt < 0 or nv > 65535 or nt > 100000 then error("its sizes make no sense") end
			local v = {}
			for i = 1, nv * 8 do v[i] = f:ReadFloat() end
			local t = {}
			for i = 1, nt * 3 do
				local n = f:ReadShort()
				t[i] = (n < 0 and n + 65536 or n) + 1
			end
			g.verts, g.tris = v, t
			out[#out + 1] = g
		end
		return out
	end)
	f:Close()
	if not ok then return nil, "data/" .. SKELETON .. "hom.bin is unreadable (" .. tostring(groups) .. ")" end
	return groups
end

local function BuildGroup(g)
	local v, t = g.verts, g.tris
	local triangles = #t / 3
	local m = Mesh()
	mesh.Begin(m, MATERIAL_TRIANGLES, triangles)
	for i = 1, #t do
		local o = (t[i] - 1) * 8
		mesh.Position(Vector(v[o + 1], v[o + 2], v[o + 3]))
		mesh.Normal(Vector(v[o + 4], v[o + 5], v[o + 6]))
		mesh.TexCoord(0, v[o + 7], v[o + 8])
		mesh.AdvanceVertex()
	end
	mesh.End()
	g.mesh, g.verts, g.tris = m, nil, nil
end

-- A tint per injury level (none for unhurt: those bones don't show); the
-- texture is mid grey, so the lighting runs bright.
local TINTS = { Vector(1, 1, 1), Vector(1, 0.55, 0.45) }
local builds = 0

local function Materials()
	-- A fresh name each time: Garry's Mod keeps CreateMaterial's across map changes.
	builds = builds + 1
	local png = "skate3/assets/skeleton/hom.png"
	local source = file.Exists(png, "DATA") and Material("../data/" .. png, "smooth mips") or nil
	local texture = source and not source:IsError() and source:GetTexture("$basetexture") or nil
	local out = {}
	for _, translucent in ipairs({ false, true }) do
		local set = {}
		for level = 1, 2 do
			local mat = CreateMaterial(("skate3_hom_%d_%d_%s"):format(builds, level, translucent and "t" or "o"),
				"VertexLitGeneric", {
					["$basetexture"] = "color/white", ["$model"] = 1, ["$nocull"] = 1,
					["$translucent"] = translucent and 1 or 0,
				})
			if texture then mat:SetTexture("$basetexture", texture) end
			mat:SetVector("$color2", TINTS[level])
			set[level] = mat
		end
		out[translucent and "fading" or "solid"] = set
	end
	return out
end

local function LoadSkeleton()
	if skeleton ~= nil then return skeleton end
	local groups, why = ReadSkeleton()
	if not groups then
		skeleton, skeletonNote = false, why
		return false
	end
	for _, g in ipairs(groups) do BuildGroup(g) end
	skeleton = { groups = groups, materials = Materials() }
	print(("[skate3] Hall of Meat skeleton ready: %d chunks"):format(#groups))
	return skeleton
end

-- Whether Skate 3's own skeleton is there to draw (the menu says so).
function Meat.SkeletonReady()
	return LoadSkeleton() ~= false
end

-- The skater's size against the model it wears, so the bones fit it too
-- (set by cl_skate3.lua; one without scaling), and the pose the body and board
-- are drawn from this frame. This file's own bones are read when the score
-- draws, a frame behind the body, so the skeleton goes by the drawn pose.
Meat.Scale = nil
Meat.Pose = nil

local function Mat(m)
	return Matrix({
		{ m[1], m[2], m[3], m[4] },
		{ m[5], m[6], m[7], m[8] },
		{ m[9], m[10], m[11], m[12] },
		{ 0, 0, 0, 1 },
	})
end

-- Draws the skeleton under the skater's bones; false when there's none to draw.
local function DrawSkeleton(parts, alpha)
	local s = LoadSkeleton()
	if not s then return false end
	-- The pose the body and board are drawn from, already scaled to the model.
	-- Without one (no body is shown), the bones this file read last.
	local shown = Meat.Pose and Meat.Pose()
	local bones, scale, origin
	if shown and shown.bones then
		bones, scale = shown.bones, shown.scale or 1
	else
		bones, scale, origin = lastBones, Meat.Scale and Meat.Scale() or 1, lastPos
	end
	if not bones then return false end
	local set = alpha < 1 and s.materials.fading or s.materials.solid
	local skull = cv_skull:GetBool()
	-- Over the body, bones in front of bones: the depth starts over for them.
	render.ClearDepth()
	render.SuppressEngineLighting(true)
	render.ResetModelLighting(1.1, 1.1, 1.1)
	render.SetModelLighting(BOX_TOP, 1.7, 1.7, 1.7)
	render.SetModelLighting(BOX_FRONT, 1.4, 1.4, 1.4)
	render.SetModelLighting(BOX_RIGHT, 1.2, 1.2, 1.2)
	if alpha < 1 then render.SetBlend(alpha) end
	-- Found: chunks whose bone the pose has, hurt or not. None found means the
	-- bones don't fit this skeleton, and the X-ray lines stand in.
	local found = 0
	for _, g in ipairs(s.groups) do
		local m = bones[g.bone]
		local state = parts[g.part]
		if m and state then found = found + 1 end
		if m and state and state.level > 0 and (skull or g.part ~= "skull") then
			local mm = Mat(m)
			if origin and scale ~= 1 then
				-- Bones that aren't scaled yet: about the skater, as the body's are.
				mm:SetTranslation(Vector(
					origin[1] + (m[4] - origin[1]) * scale,
					origin[2] + (m[8] - origin[2]) * scale,
					origin[3] + (m[12] - origin[3]) * scale))
			end
			if scale ~= 1 then mm:Scale(Vector(scale, scale, scale)) end
			render.SetMaterial(set[state.level] or set[1])
			cam.PushModelMatrix(mm)
			g.mesh:Draw()
			cam.PopModelMatrix()
		end
	end
	if alpha < 1 then render.SetBlend(1) end
	render.SuppressEngineLighting(false)
	return found > 0
end

hook.Add("PostDrawTranslucentRenderables", "skate3_meat_xray", function(depth, skybox)
	if depth or skybox or not lastBones or not Meat.Enabled() or (Meat.Skipped and Meat.Skipped()) then return end
	-- No ride, no skeleton: a bail can't outlive the ride it was in.
	if Meat.Active and not Meat.Active() then
		bail, last = nil, nil
		return
	end
	local b, going = bail, true
	if not b then b, going = last, false end
	if not b then return end
	local alpha = going and 1 or math.Clamp((SHOW_AFTER + FADE - (RealTime() - b.endedAt)) / FADE, 0, 1)
	if alpha <= 0 then return end
	if cv_look:GetString() == "skeleton" then
		if DrawSkeleton(b.parts, alpha) then return end
		if skeletonNote then
			print("[skate3] Hall of Meat: using the X-ray lines, " .. skeletonNote)
			skeletonNote = nil
		end
	end
	cam.IgnoreZ(true)
	if not (Meat.Body and DrawBodyBones(Meat.Body(), b.parts, alpha)) then
		DrawEngineBones(lastBones, b.parts, alpha)
	end
	cam.IgnoreZ(false)
end)

concommand.Add("skate3_hall_of_meat_toggle", function()
	RunConsoleCommand("skate3_hall_of_meat", Meat.Enabled() and "0" or "1")
	chat.AddText(Color(120, 200, 255), "[skate3] ", color_white,
		"Hall of Meat " .. (Meat.Enabled() and "off" or "on") .. (Meat.Enabled() and "" or ": bails score now. Both triggers and both sticks to bail on purpose."))
end, nil, "Turn Hall of Meat on or off")

-- The settings menu asks whether the skeleton is there.
S3GM_Meat = Meat

return Meat
