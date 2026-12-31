-- luajit tools/lua-tests/hit-burst.lua addon/lua/skate3/sv_skate3.lua
-- The server's skate3_hit receiver: only a board smack may land on more than
-- one target at once (up to three, each once); a punch is one per cooldown.
local src = io.open(arg[1]):read("*a")
local body = src:match('(net%.Receive%("skate3_hit".-\nend%))')
assert(body, "receiver not found")
function math.Clamp(v, lo, hi) return math.min(math.max(v, lo), hi) end
local VM = {}
VM.__index = VM
function Vector(x, y, z) return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, VM) end
VM.__sub = function(a, b) return Vector(a.x - b.x, a.y - b.y, a.z - b.z) end
VM.__add = function(a, b) return Vector(a.x + b.x, a.y + b.y, a.z + b.z) end
VM.__mul = function(a, n) return Vector(a.x * n, a.y * n, a.z * n) end
function VM:Length() return math.sqrt(self.x ^ 2 + self.y ^ 2 + self.z ^ 2) end
function VM:LengthSqr() return self.x ^ 2 + self.y ^ 2 + self.z ^ 2 end
function VM:Distance(b) return (self - b):Length() end
function VM:Normalize() local l = self:Length(); if l > 0 then self.x, self.y, self.z = self.x / l, self.y / l, self.z / l end end
local function CV(v) return { GetBool = function() return v ~= 0 end, GetFloat = function() return v end } end
local cv = { skate3_player_collision = CV(1), skate3_player_collision_speed = CV(4), skate3_player_hits = CV(1),
	skate3_hit_damage = CV(0), skate3_npc_hits = CV(1), skate3_npc_hit_damage = CV(10) }
local env = setmetatable({}, { __index = _G })
env.GetConVar = function(n) return cv[n] end
local clock = 0
env.CurTime = function() return clock end
env.IsValid = function(e) return e ~= nil end
env.DMG_CLUB = 128
env.hook = { Run = function() end }
local damage = {}
env.DamageInfo = function()
	local d = {}
	for _, k in ipairs({ "SetDamageType", "SetAttacker", "SetInflictor", "SetDamageForce", "SetDamagePosition" }) do d[k] = function() end end
	d.SetDamage = function(_, n) d.n = n end
	return d
end
local recv
local queue
env.net = {
	Receive = function(_, f) recv = f end,
	ReadUInt = function() return table.remove(queue, 1) end,
	ReadEntity = function() return table.remove(queue, 1) end,
	ReadFloat = function() return table.remove(queue, 1) end,
}
local function Npc(name)
	local e = { name = name, hp = 100 }
	function e:IsPlayer() return false end
	function e:IsNPC() return true end
	function e:IsNextBot() return false end
	function e:Health() return self.hp end
	function e:GetPos() return Vector(30, 0, 0) end
	function e:OBBMins() return Vector(-16, -16, 0) end
	function e:OBBMaxs() return Vector(16, 16, 72) end
	function e:EmitSound() end
	function e:SetVelocity() end
	function e:TakeDamageInfo(d) damage[self.name] = (damage[self.name] or 0) + d.n; self.hp = self.hp - d.n end
	return e
end
local me = { Skate3 = true }
function me:Alive() return true end
function me:GetPos() return Vector(0, 0, 0) end
function me:GetForward() return Vector(1, 0, 0) end
function me:GetActiveWeapon() return nil end
setfenv(assert(loadstring(src:match("\nlocal HITS = .-\n}\n") .. src:match("\nlocal HIT_SLACK = %d+\n") ..
	src:match("\nlocal HIT_SOUNDS = .-\n}\n") .. src:match("local cv_collision = .-\n\n") .. body)), env)()
local function Hit(kind, victim) queue = { kind, victim, 0 }; recv(nil, me) end
local function check(c, m) if not c then error(m, 2) end; print("ok  " .. m) end

local a, b, c, d = Npc("a"), Npc("b"), Npc("c"), Npc("d")
Hit(0, a); Hit(0, a); Hit(0, a)
check(damage.a == 10, "three punches sent at once land once")
Hit(0, b)
check(not damage.b, "a punch at someone else in the same moment doesn't land either")
clock = clock + 0.31
Hit(0, a)
check(damage.a == 20, "a punch after the cooldown lands")
clock = clock + 1
Hit(1, a); Hit(1, a)
check(damage.a == 40, "a board smack hits the same one once")
Hit(1, b); Hit(1, c); Hit(1, d)
check(damage.b == 20 and damage.c == 20 and not damage.d, "one smack lands on up to three")
clock = clock + 0.1
Hit(1, d)
check(not damage.d, "after the moment, no more until the cooldown")
clock = clock + 0.6
Hit(1, d)
check(damage.d == 20, "the next smack lands")
print("all passed")
