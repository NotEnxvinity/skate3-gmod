-- lua5.1 tools/lua-tests/score-landing.lua addon/lua/skate3/cl_score.lua
-- The score number after a landing is what the engine paid, the landing's own
-- points included, whether the jump joined a line or stood on its own.
local now = 100
function RealTime() return now end
CurTime = RealTime
math.Clamp = function(v, a, b) return math.max(a, math.min(b, v)) end
string.Comma = function(n) return tostring(n) end
function Color(r, g, b, a) return { r = r, g = g, b = b, a = a or 255 } end
function CreateClientConVar(_, default)
	return { GetBool = function() return default ~= "0" end, GetString = function() return default end,
		GetInt = function() return tonumber(default) end, GetFloat = function() return tonumber(default) end }
end
function GetConVar() end
function LocalPlayer() end
function ScrW() return 1280 end
function ScrH() return 720 end
hook = { Add = function() end }
file = { Read = function() end }
util = { JSONToTable = function() end }
S3GM_UI = { Style = function() return "skate3" end, World = function() return true end,
	BeginBottomLeft = function() return 1 end, CurrentToast = function() end, DrawToast = function() end, Begin = function() end }
local meat = { Update = function() end, Enabled = function() return false end, Reset = function() end }
local path = arg[1]
function include(name)
	if name:find("hall_of_meat") then return meat end
	if name:find("score_spin") then return dofile((path:gsub("cl_score.lua$", "cl_score_spin.lua"))) end
	return {}
end
local Score = dofile(path)
local cases = 0
local function step(sc)
	now = now + 1 / 60
	local s = { trick = "ID_TRICK_KICKFLIP", sequence = 0, line = 0, banked = 0, multiplier = 1, timer = 0,
		active = false, tricks = 1, jump = 1, spin = 0, air = false, fakie = false, switch = false, landing = 0, landings = 0 }
	for k, v in pairs(sc) do s[k] = v end
	Score.Draw({ score = s, state = s.air and "PhysicsAir" or "PhysicsGround", pos = { 0, 0, 0 } })
	return Score.View()
end
local function eq(got, want, what)
	cases = cases + 1
	assert(got == want, ("%s: got %s, want %s"):format(what, tostring(got), tostring(want)))
end
-- On its own at x1: shown 230 in the air, 288 with the landing's points.
eq(step({ sequence = 230, active = true, air = true }).sequence, "230", "in the air")
local v = step({ sequence = 288 })
eq(v.sequence, "288", "lone jump landed")
eq(v.value, 288, "lone jump landed, plain number")
Score.Reset()
-- In a line.
step({ sequence = 230, active = true, air = true, line = 100, timer = 0.5, multiplier = 2 })
v = step({ sequence = 288, line = 388, timer = 0.6, multiplier = 2 })
eq(v.sequence, "288", "line jump landed")
eq(v.line, "388", "line total")
-- A bail shows no points.
Score.Reset()
step({ sequence = 230, active = true, air = true })
now = now + 1 / 60
Score.Draw({ score = { trick = "", sequence = 0, line = 0, banked = 0, multiplier = 1, timer = 0, active = false,
	tricks = 1 }, state = "WipeoutGround", pos = { 0, 0, 0 } })
eq(Score.View(), nil, "bail")
print(cases .. " landing score cases pass")
