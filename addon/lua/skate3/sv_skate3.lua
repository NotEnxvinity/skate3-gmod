util.AddNetworkString("skate3_surface_do")
util.AddNetworkString("skate3_state")
util.AddNetworkString("skate3_move")
util.AddNetworkString("skate3_pose")
util.AddNetworkString("skate3_bail")
util.AddNetworkString("skate3_injury")
util.AddNetworkString("skate3_blood")
util.AddNetworkString("skate3_watched")
util.AddNetworkString("skate3_hit")
util.AddNetworkString("skate3_interact")
util.AddNetworkString("skate3_marker")
util.AddNetworkString("skate3_demo")
util.AddNetworkString("skate3_cam")

local Pose = include("skate3/sh_pose.lua")
local Interact = include("skate3/sh_interact.lua")

local cv_enabled = CreateConVar("skate3_enabled", "1", FCVAR_ARCHIVE + FCVAR_NOTIFY, "Allow players to use Skate 3 mode")

-- How far a skater may move between two position updates: MAX_STEP plus
-- MAX_SPEED for every second since the last one that was taken. A fixed
-- step (600) used to be the whole limit: bombing a hill (or mach 1, which
-- stays) outran it, or a hitch did, and from then on every update was
-- refused, so the player was left behind and their body vanished. The
-- allowance grows with time, so a skater always gets back in step.
local MAX_STEP = 600
local MAX_SPEED = 40000 -- units/s, about 3600 km/h: well past mach 1

local function Allowed(ply)
	local dt = math.min(CurTime() - (ply.skate3MoveAt or 0), 10)
	return MAX_STEP + dt * MAX_SPEED
end

local function SetSkating(ply, on)
	ply.Skate3 = on
	ply.skate3MoveAt = CurTime()
	ply:SetMoveType(on and MOVETYPE_NONE or MOVETYPE_WALK)
	-- Tells clients who is riding (their sounds and how they draw others).
	ply:SetNW2Bool("skate3_riding", on)
	ply:CollisionRulesChanged()
end

-- The skater's Garry's Mod body is put wherever the simulation says every
-- update, which to the engine is a teleport into whatever is there. A prop
-- that is frozen doesn't mind; one with free physics is hit by that body and
-- sent off, and a prop that is moving isn't solid for skating (cl_live_props
-- takes it over once it stops). So a riding skater's body passes through
-- props like the park pieces (sh_park.lua) and only the skate collision
-- touches them. It has to be on the prop's side: ShouldCollide is only asked
-- about entities that opted in.
local cv_props = GetConVar("skate3_spawned_props")

local function FlagProp(ent)
	if not IsValid(ent) or ent.skate3Prop then return end
	if ent:IsPlayer() or ent:IsNPC() or ent:IsNextBot() or ent:IsWeapon() or ent:IsRagdoll() then return end
	if ent:GetMoveType() ~= MOVETYPE_VPHYSICS then return end
	ent.skate3Prop = true
	ent:SetCustomCollisionCheck(true)
	ent:CollisionRulesChanged()
end

-- Its model and physics are set up only after it exists.
hook.Add("OnEntityCreated", "skate3_props", function(ent)
	timer.Simple(0, function() FlagProp(ent) end)
end)

hook.Add("InitPostEntity", "skate3_props", function()
	for _, ent in ipairs(ents.GetAll()) do FlagProp(ent) end
end)

hook.Add("ShouldCollide", "skate3_props", function(a, b)
	if not a:IsPlayer() then a, b = b, a end
	if a:IsPlayer() and b.skate3Prop and a:GetNW2Bool("skate3_riding") and cv_props:GetBool() then return false end
end)

local function ForceStop(ply)
	if not ply.Skate3 then return end
	SetSkating(ply, false)
	net.Start("skate3_state")
	net.WriteBool(false)
	net.Send(ply)
end

net.Receive("skate3_state", function(_, ply)
	local on = net.ReadBool()
	if on and (not cv_enabled:GetBool() or not ply:Alive() or ply:InVehicle()) then
		SetSkating(ply, false)
		net.Start("skate3_state")
		net.WriteBool(false)
		net.Send(ply)
		return
	end
	SetSkating(ply, on)
end)

net.Receive("skate3_move", function(_, ply)
	if not ply.Skate3 then return end
	local pos = net.ReadVector()
	-- Not a number (NaN, inf) would break the player for good.
	if not (pos.x == pos.x and pos.y == pos.y and pos.z == pos.z) or pos:Length() > 1e7 then return end
	local allowed = Allowed(ply)
	if pos:DistToSqr(ply:GetPos()) > allowed * allowed then return end
	ply.skate3MoveAt = CurTime()
	ply:SetPos(pos)
end)

-- Using doors and buttons with the board out (sh_interact.lua): the skater's
-- game says where they stand and which way they face; the server finds what
-- is there itself and uses it as the use key would.
net.Receive("skate3_interact", function(_, ply)
	local origin, dir = net.ReadVector(), net.ReadNormal()
	if not ply.Skate3 or not ply:Alive() then return end
	local now = CurTime()
	if now - (ply.skate3UseAt or -10) < 0.3 then return end
	ply.skate3UseAt = now
	-- Chest height above where the server has the skater, within a step.
	if not (origin.x == origin.x and origin.y == origin.y and origin.z == origin.z) then return end
	if origin:DistToSqr(ply:GetPos()) > 200 * 200 then return end
	local ent = Interact.Find(origin, dir, ply)
	if not IsValid(ent) or ent:NearestPoint(origin):DistToSqr(origin) > (Interact.REACH + 40) ^ 2 then return end
	-- Other addons' say (prop protection, locked doors).
	if hook.Run("PlayerUse", ply, ent) == false then return end
	ent:Use(ply, ply, USE_TOGGLE, 1)
end)

-- A skater's session marker (placed from the contextual menu), kept so modes
-- that run here, such as a game of S.K.A.T.E., know where to start. Read it
-- with S3GM_GetMarker(ply): { pos = Vector, yaw = number } or nil.
net.Receive("skate3_marker", function(_, ply)
	if not net.ReadBool() then
		ply.skate3Marker = nil
		ply:SetNW2Bool("skate3_has_marker", false)
		return
	end
	local pos, yaw = net.ReadVector(), net.ReadFloat()
	if not (pos.x == pos.x and pos.y == pos.y and pos.z == pos.z and yaw == yaw) or pos:Length() > 1e7 then return end
	ply.skate3Marker = { pos = pos, yaw = yaw }
	ply:SetNW2Vector("skate3_marker_pos", pos)
	ply:SetNW2Float("skate3_marker_yaw", yaw)
	ply:SetNW2Bool("skate3_has_marker", true)
end)

function S3GM_GetMarker(ply)
	return ply.skate3Marker
end

-- A skater's Garry's Mod body stands still or is moved by the simulation, so
-- its footsteps would sound in place; the skate sounds play the real ones.
hook.Add("PlayerFootstep", "skate3_quiet", function(ply)
	if ply.Skate3 then return true end
end)

-- A skater's pose, passed on to everyone near them (their game runs the
-- skating; the others pose that player's body from this).
local POSE_EVERY = 1 / 30
net.Receive("skate3_pose", function(len, ply)
	if not ply.Skate3 or len > 40000 then return end
	local now = SysTime()
	if now - (ply.skate3PoseAt or 0) < POSE_EVERY then return end
	ply.skate3PoseAt = now
	local f = Pose.Read()
	-- The pose can arrive before the move it goes with.
	local allowed = Allowed(ply) + MAX_STEP
	if not f or f.origin:DistToSqr(ply:GetPos()) > allowed * allowed then return end
	local to = RecipientFilter()
	to:AddPVS(f.origin)
	to:RemovePlayer(ply)
	local seen = to:GetCount() > 0
	-- Their own pose goes back to them while they record a demo, which is
	-- the only way it gets into the demo (see cl_demo.lua).
	if ply.skate3Demo then
		net.Start("skate3_pose", true)
		net.WriteEntity(ply)
		Pose.Write(f)
		net.Send(ply)
	end
	-- Nobody near enough to see them: their game sends far fewer poses
	-- until someone is, rather than 20 a second for nothing.
	local watched = seen or ply.skate3Demo == true
	if ply.skate3Watched ~= watched then
		ply.skate3Watched = watched
		net.Start("skate3_watched")
		net.WriteBool(watched)
		net.Send(ply)
	end
	if not seen then return end
	-- Unreliable: a late frame is useless, a newer one follows.
	net.Start("skate3_pose", true)
	net.WriteEntity(ply)
	Pose.Write(f)
	net.Send(to)
end)

-- A player recording a demo (cl_demo.lua): their pose and camera come back to
-- them so the demo can show their skater.
net.Receive("skate3_demo", function(_, ply)
	ply.skate3Demo = net.ReadBool()
	if ply.skate3Demo then
		-- Their game sends full-rate poses while someone is watching.
		ply.skate3Watched = true
		net.Start("skate3_watched")
		net.WriteBool(true)
		net.Send(ply)
	end
end)

local CAM_EVERY = 1 / 30
net.Receive("skate3_cam", function(len, ply)
	local pos, forward, up, fov = net.ReadVector(), net.ReadNormal(), net.ReadNormal(), net.ReadFloat()
	if not ply.skate3Demo or not ply.Skate3 or len > 1000 then return end
	local now = SysTime()
	if now - (ply.skate3CamAt or 0) < CAM_EVERY then return end
	if not (pos.x == pos.x and pos.y == pos.y and pos.z == pos.z and fov == fov) or pos:Length() > 1e7 then return end
	local allowed = Allowed(ply) + MAX_STEP
	if pos:DistToSqr(ply:GetPos()) > allowed * allowed then return end
	ply.skate3CamAt = now
	net.Start("skate3_cam", true)
	net.WriteVector(pos)
	net.WriteNormal(forward)
	net.WriteNormal(up)
	net.WriteFloat(math.Clamp(fov, 1, 179))
	net.Send(ply)
end)

-- Bail damage: a server setting, off unless the server turns it on. The
-- faster you were going into the bail, the more it hurts; small bails are
-- free. Your game says how fast you were going when you bail.
local cv_bail = CreateConVar("skate3_bail_damage", "0", FCVAR_ARCHIVE,
	"Bails hurt, by how fast you were going (0 = off, the default)", 0, 1)
local cv_bailGrace = CreateConVar("skate3_bail_damage_grace", "15", FCVAR_ARCHIVE,
	"Bails slower than this many km/h don't hurt", 0, 1000)
local cv_bailScale = CreateConVar("skate3_bail_damage_scale", "1", FCVAR_ARCHIVE,
	"How hard bails hit: 1 normal, 0.1 to 10; at 10 every bail past the grace kills", 0.1, 10)
-- At scale 1, each km/h past the grace is this much damage: a 40 km/h bail
-- with the default grace is 20 damage, 140 km/h kills from full health.
local DAMAGE_PER_KMH = 0.8

net.Receive("skate3_bail", function(_, ply)
	local speed = net.ReadFloat() -- metres a second
	if not cv_bail:GetBool() or not ply.Skate3 or not ply:Alive() then return end
	if not (speed == speed) or speed <= 0 then return end
	-- One bail is one hit, however the message arrives.
	local now = CurTime()
	if now - (ply.skate3BailAt or -10) < 1 then return end
	ply.skate3BailAt = now
	local over = math.min(speed * 3.6, 1e6) - cv_bailGrace:GetFloat()
	if over <= 0 then return end
	local scale = math.Clamp(cv_bailScale:GetFloat(), 0.1, 10)
	local amount = scale >= 10 and 1e6 or math.ceil(over * DAMAGE_PER_KMH * scale)
	local dmg = DamageInfo()
	dmg:SetDamage(amount)
	dmg:SetDamageType(DMG_FALL)
	dmg:SetAttacker(game.GetWorld())
	dmg:SetInflictor(game.GetWorld())
	ply:TakeDamageInfo(dmg)
end)

-- Injuries (cl_hall_of_meat.lua) cost health too while bail damage is on: a
-- fracture a little, a break a lot, on top of the bail's own hit.
local cv_fracture = CreateConVar("skate3_bail_damage_fracture", "5", FCVAR_ARCHIVE,
	"With bail damage on: health a fractured bone costs (times the scale)", 0, 100)
local cv_break = CreateConVar("skate3_bail_damage_break", "15", FCVAR_ARCHIVE,
	"With bail damage on: health a broken bone costs (times the scale)", 0, 100)
-- One bail can't hurt more than every part of the body breaking once.
local MAX_INJURIES = 36

net.Receive("skate3_injury", function(_, ply)
	local part, level = net.ReadUInt(5), net.ReadUInt(2)
	if not cv_bail:GetBool() or not ply.Skate3 or not ply:Alive() then return end
	if part < 1 or part > 18 or level < 1 or level > 2 then return end
	local now = CurTime()
	if now - (ply.skate3InjuryAt or -10) > 5 then ply.skate3Injuries = 0 end
	ply.skate3InjuryAt = now
	ply.skate3Injuries = (ply.skate3Injuries or 0) + 1
	if ply.skate3Injuries > MAX_INJURIES then return end
	local scale = math.Clamp(cv_bailScale:GetFloat(), 0.1, 10)
	local amount = math.ceil((level == 2 and cv_break or cv_fracture):GetFloat() * scale)
	if amount <= 0 then return end
	local dmg = DamageInfo()
	dmg:SetDamage(amount)
	dmg:SetDamageType(DMG_FALL)
	dmg:SetAttacker(game.GetWorld())
	dmg:SetInflictor(game.GetWorld())
	ply:TakeDamageInfo(dmg)
end)

-- Blood where a bail's hard hits land, for everyone to see. Skate 3 never
-- bled, so the server can turn it off.
local cv_blood = GetConVar("skate3_blood")
-- How far from where the server has the skater a splat may be.
local BLOOD_REACH = 256

net.Receive("skate3_blood", function(_, ply)
	local pos, normal = net.ReadVector(), net.ReadNormal()
	if not cv_blood:GetBool() or not ply.Skate3 or not ply:Alive() then return end
	local now = CurTime()
	if now - (ply.skate3BloodAt or -10) < 0.1 then return end
	ply.skate3BloodAt = now
	if pos:DistToSqr(ply:GetPos()) > BLOOD_REACH * BLOOD_REACH then return end
	util.Decal("Blood", pos + normal * 4, pos - normal * 8, ply)
	local fx = EffectData()
	fx:SetOrigin(pos)
	fx:SetNormal(normal)
	util.Effect("BloodImpact", fx, true, true)
end)

-- Hits between players (cl_players.lua). Punches and board swings come from
-- the game of whoever threw them, which finds who they reached; crashes into
-- a walking player come from the skater's game. The server checks the two
-- were close enough, then a skater's game bails them and a walking player is
-- shoved here. Skaters who crash into each other bail themselves, so those
-- never come this way.
local cv_collision = GetConVar("skate3_player_collision")
local cv_collisionSpeed = GetConVar("skate3_player_collision_speed")
local cv_hits = GetConVar("skate3_player_hits")
local cv_hitDamage = GetConVar("skate3_hit_damage")
local cv_npcHits = GetConVar("skate3_npc_hits")
local cv_npcDamage = GetConVar("skate3_npc_hit_damage")

-- kind 0 punch, 1 board swing, 2 crash. reach: how far apart the two may be
-- (units); gap: the least time between two from one player; push and lift:
-- how hard a walking player is thrown (a crash adds speed to the push).
local HITS = {
	[0] = { reach = 64, gap = 0.3, push = 260, lift = 140, damage = 1 },
	[1] = { reach = 96, gap = 0.6, push = 420, lift = 180, damage = 2 },
	[2] = { reach = 80, gap = 0.5, push = 220, lift = 120, damage = 1 },
}
-- Positions are a moment old by the time they arrive: this much more than
-- the reach still counts.
local HIT_SLACK = 96
local HIT_SOUNDS = {
	[0] = { "physics/body/body_medium_impact_hard1.wav", "physics/body/body_medium_impact_hard2.wav",
		"physics/body/body_medium_impact_hard3.wav" },
	[1] = { "physics/wood/wood_plank_impact_hard1.wav", "physics/wood/wood_plank_impact_hard2.wav",
		"physics/wood/wood_plank_impact_hard3.wav" },
	[2] = { "physics/body/body_medium_impact_hard4.wav", "physics/body/body_medium_impact_hard5.wav" },
}

net.Receive("skate3_hit", function(_, attacker)
	local kind, victim, closing = net.ReadUInt(2), net.ReadEntity(), net.ReadFloat()
	local def = HITS[kind]
	if not def or not attacker.Skate3 or not attacker:Alive() then return end
	if not IsValid(victim) or victim == attacker then return end
	-- NPCs and nextbots can be punched and smacked (not crashed into).
	local npc = not victim:IsPlayer()
	if npc then
		if kind == 2 or not cv_npcHits:GetBool() then return end
		if not (victim:IsNPC() or victim:IsNextBot()) or victim:Health() <= 0 then return end
	elseif not victim:Alive() then return end
	if not (closing == closing) then return end
	if not (kind == 2 and cv_collision:GetBool() or kind ~= 2 and (npc or cv_hits:GetBool())) then return end
	-- A crash with another skater is theirs to bail from, nothing to add.
	if kind == 2 and victim.Skate3 then return end
	local now = CurTime()
	attacker.skate3HitAt = attacker.skate3HitAt or {}
	-- Only a board smack (kind 1) reaches more than one: up to three, all
	-- arriving together, and never the same one twice. A punch or a crash is
	-- one hit per cooldown, so a client sending extras gets nothing for them.
	attacker.skate3HitBurst = attacker.skate3HitBurst or {}
	local last = attacker.skate3HitAt[kind] or -10
	local burst = attacker.skate3HitBurst[kind]
	if now - last < def.gap then
		if kind ~= 1 or now - last > 0.05 or not burst or burst.count >= 3 or burst.victims[victim] then return end
		burst.count = burst.count + 1
	else
		burst = { count = 1, victims = {} }
		attacker.skate3HitBurst[kind] = burst
	end
	local extra = 0
	if npc then
		local mins, maxs = victim:OBBMins(), victim:OBBMaxs()
		extra = math.max(math.max(maxs.x - mins.x, maxs.y - mins.y) * 0.5 - 16, 0)
	end
	if attacker:GetPos():Distance(victim:GetPos()) > def.reach + HIT_SLACK + extra then return end
	if burst.count == 1 then attacker.skate3HitAt[kind] = now end
	burst.victims[victim] = true
	-- Servers that keep players from hurting each other (Sandbox's
	-- sbox_playershurtplayers 0) keep punches, swings and shoves off them too.
	if not npc and (victim:HasGodMode() or hook.Run("PlayerShouldTakeDamage", victim, attacker) == false) then return end

	local away = victim:GetPos() - attacker:GetPos()
	away.z = 0
	if away:LengthSqr() < 1 then away = attacker:GetForward() end
	away.z = 0
	away:Normalize()
	closing = math.Clamp(closing, 0, 60)
	local sounds = HIT_SOUNDS[kind]
	victim:EmitSound(sounds[math.random(#sounds)], 75, math.random(94, 106))

	local damage = (npc and cv_npcDamage or cv_hitDamage):GetFloat() * def.damage
	if kind == 2 then damage = damage * math.Clamp(closing / math.max(cv_collisionSpeed:GetFloat(), 0.5), 1, 3) end
	if damage > 0 then
		local dmg = DamageInfo()
		dmg:SetDamage(math.ceil(damage))
		dmg:SetDamageType(DMG_CLUB)
		dmg:SetAttacker(attacker)
		local weapon = attacker:GetActiveWeapon()
		dmg:SetInflictor(IsValid(weapon) and weapon or attacker)
		dmg:SetDamageForce(away * 1000)
		dmg:SetDamagePosition(victim:GetPos())
		victim:TakeDamageInfo(dmg)
		if npc and victim:Health() <= 0 or not npc and not victim:Alive() then return end
	end

	if npc then
		-- Knocked back a little; a nextbot moves itself, so it only takes the hit.
		if victim:IsNPC() then victim:SetVelocity(away * def.push * 0.6 + Vector(0, 0, def.lift * 0.5)) end
	elseif victim.Skate3 then
		-- Their game takes them off the board.
		net.Start("skate3_hit")
		net.WriteEntity(attacker)
		net.WriteUInt(kind, 2)
		net.Send(victim)
	else
		local push = def.push + (kind == 2 and closing * 20 or 0)
		victim:SetGroundEntity(NULL)
		victim:SetVelocity(away * push + Vector(0, 0, def.lift))
	end
end)

hook.Add("PlayerDeath", "skate3_stop", ForceStop)
hook.Add("PlayerSpawn", "skate3_stop", ForceStop)
hook.Add("PlayerEnteredVehicle", "skate3_stop", ForceStop)

cvars.AddChangeCallback("skate3_enabled", function(_, _, new)
	if new ~= "0" then return end
	for _, ply in ipairs(player.GetAll()) do ForceStop(ply) end
end, "skate3")
