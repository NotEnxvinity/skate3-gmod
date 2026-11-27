-- luajit tools/lua-tests/melee-hold.lua addon/lua/skate3/cl_players.lua
-- Hold R1 on foot: punches only while someone (player or NPC) is in front.
local VM = {}
VM.__index = VM
function Vector(x, y, z) return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, VM) end
VM.__sub = function(a, b) return Vector(a.x - b.x, a.y - b.y, a.z - b.z) end
VM.__add = function(a, b) return Vector(a.x + b.x, a.y + b.y, a.z + b.z) end
VM.__div = function(a, n) return Vector(a.x / n, a.y / n, a.z / n) end
VM.__mul = function(a, n) return Vector(a.x * n, a.y * n, a.z * n) end
function VM:Length() return math.sqrt(self.x ^ 2 + self.y ^ 2 + self.z ^ 2) end
function VM:LengthSqr() return self.x ^ 2 + self.y ^ 2 + self.z ^ 2 end
function VM:Dot(b) return self.x * b.x + self.y * b.y + self.z * b.z end
function VM:Normalize() local l = self:Length(); self.x, self.y, self.z = self.x / l, self.y / l, self.z / l end
function VM:GetNormalized() local v = Vector(self.x, self.y, self.z); v:Normalize(); return v end

local cvars = { skate3_npc_hits = "1", skate3_player_hits = "1" }
function CreateClientConVar(name, default) cvars[name] = default; return { GetBool = function() return cvars[name] ~= "0" end } end
function GetConVar(name) return cvars[name] and { GetFloat = function() return tonumber(cvars[name]) end } end
OBS_MODE_NONE, MOVETYPE_NONE, MOVETYPE_STEP = 0, 0, 3
local clock = 0
function RealTime() return clock end
function IsValid(e) return e ~= nil and e.valid ~= false end
hook = { Add = function() end }
sound = { Play = function() end }
local swings = 0
local me = { EmitSound = function() swings = swings + 1 end }
function LocalPlayer() return me end
local sent = {}
local msg
net = {
	Start = function() msg = {} end, WriteUInt = function(v) msg.kind = v end,
	WriteEntity = function(e) msg.victim = e end, WriteFloat = function() end,
	SendToServer = function() sent[#sent + 1] = msg end, Receive = function() end,
}
local function Ent(name, pos, npc, wide)
	local e = { name = name, pos = pos }
	function e:IsPlayer() return false end
	function e:IsDormant() return false end
	function e:IsNPC() return npc end
	function e:IsNextBot() return false end
	function e:GetNoDraw() return false end
	function e:GetMoveType() return MOVETYPE_STEP end
	function e:GetClass() return npc and "npc_citizen" or "prop_physics" end
	function e:OBBMins() return Vector(-(wide or 16), -(wide or 16), 0) end
	function e:OBBMaxs() return Vector(wide or 16, wide or 16, 72) end
	function e:GetPos() return self.pos end
	return e
end
local world = {}
ents = { FindInSphere = function() return world end }
player = { GetAll = function() return { me } end }

local strikes = {}
local Anim = {
	STRIKES = { [0] = { hit = 0.10, total = 0.34 }, [1] = { hit = 0.34, total = 0.8 } },
	Carrying = function() return false end,
	Strike = function(kind, at, side) strikes[#strikes + 1] = side end,
}
local Skater = { Anim = Anim, Facing = function() return Vector(1, 0, 0) end }
local Players = dofile(arg[1])(Skater, nil, nil)

local pose = { state = "Biped_Walk", pos = { 0, 0, 0 }, forward = { 1, 0, 0 } }
local R1, B = 0x0200, 0x2000
local function Run(seconds, buttons)
	for _ = 1, math.floor(seconds * 60) do clock = clock + 1 / 60; Players.Think(clock, pose, buttons) end
end
local function check(c, m) if not c then error(m, 2) end; print("ok  " .. m) end

Run(1, R1)
check(#strikes == 0 and swings == 0, "R1 held with nobody near does nothing")
world = { Ent("cit", Vector(-40, 0, 0), true) }
Run(1, R1)
check(#strikes == 0, "R1 held with an NPC behind does nothing")
world = { Ent("crate", Vector(40, 0, 0), false) }
Run(1, R1)
check(#strikes == 0, "a prop in front isn't punched")
world = { Ent("cit", Vector(40, 0, 0), true) }
Run(1, R1)
check(#strikes >= 2, "R1 held with an NPC in front keeps punching (" .. #strikes .. " in 1 s)")
check(strikes[1] ~= strikes[2], "punches alternate hands")
check(#sent >= 2 and sent[1].victim == world[1] and sent[1].kind == 0, "punch hits reach the server for the NPC")
local n = #strikes
Run(1, 0)
check(#strikes == n, "letting go of R1 stops")
world = { Ent("guard", Vector(75, 0, 0), true, 50) }
Run(0.5, R1)
check(#strikes > n, "a wide NPC is reached at its edge")
world = {}
Run(1, 0)
n = #strikes
Run(0.2, B); Run(0.5, 0)
check(#strikes == n + 1, "a tap of B still throws one swing at the air")
cvars.skate3_npc_hits = "0"
world = { Ent("cit", Vector(40, 0, 0), true) }
n = #strikes
Run(1, R1)
check(#strikes == n, "skate3_npc_hits 0 leaves NPCs alone")
cvars.skate3_npc_hits = "1"
pose.state = "Biped_Air"
Run(1, R1)
check(#strikes == n, "no punches in the air")
pose.state = "Biped_Walk"
Anim.Carrying = function() return true end
sent = {}
Run(1, R1)
check(#sent >= 1 and sent[1].kind == 1, "with the board in hand it's a board smack")
print("all passed")
