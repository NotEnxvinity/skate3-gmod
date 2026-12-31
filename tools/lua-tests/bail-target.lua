-- luajit tools/lua-tests/bail-target.lua addon/lua/skate3/cl_bail_target.lua
-- Garry's Mod stand-ins, just enough for the bail target to run: a body
-- thrown off a 4 m ledge over flat ground at z = 0.
local V = {}
V.__index = V
function Vector(x, y, z)
	if type(x) == "table" then return setmetatable({ x = x.x, y = x.y, z = x.z }, V) end
	return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, V)
end
V.__add = function(a, b) return Vector(a.x + b.x, a.y + b.y, a.z + b.z) end
V.__sub = function(a, b) return Vector(a.x - b.x, a.y - b.y, a.z - b.z) end
V.__mul = function(a, b)
	if type(a) == "number" then a, b = b, a end
	return Vector(a.x * b, a.y * b, a.z * b)
end
V.__div = function(a, b) return Vector(a.x / b, a.y / b, a.z / b) end
function V:Add(b) self.x, self.y, self.z = self.x + b.x, self.y + b.y, self.z + b.z end
function V:Length() return math.sqrt(self.x ^ 2 + self.y ^ 2 + self.z ^ 2) end
function V:Distance(b) return (self - b):Length() end
function V:GetNormalized() local l = self:Length() return l > 0 and self / l or Vector() end
function V:Cross(b) return Vector(self.y * b.z - self.z * b.y, self.z * b.x - self.x * b.z, self.x * b.y - self.y * b.x) end
function LerpVector(k, a, b) return a + (b - a) * k end
function math.Clamp(v, lo, hi) return math.min(math.max(v, lo), hi) end
function istable(t) return type(t) == "table" end
function Color(r, g, b, a) return { r = r, g = g, b = b, a = a or 255 } end
local cvars = {}
function CreateClientConVar(name, default)
	cvars[name] = default
	return { GetInt = function() return tonumber(cvars[name]) end, GetFloat = function() return tonumber(cvars[name]) end }
end
local clock = 0
function RealTime() return clock end
function FrameTime() return 1 / 60 end
MASK_SOLID = 1
util = { TraceLine = function(t)
	local a, b = t.start, t.endpos
	if a.z >= 0 and b.z < 0 then
		local f = a.z / (a.z - b.z)
		return { Hit = true, Fraction = f, HitPos = a + (b - a) * f, HitNormal = Vector(0, 0, 1) }
	end
	return { Hit = false }
end }
function CreateMaterial() return {} end
local drawn = 0
render = { SetMaterial = function() end }
MATERIAL_TRIANGLES = 1
mesh = { Begin = function() drawn = drawn + 1 end, End = function() end, Position = function(p)
	assert(p.x == p.x and p.z == p.z, "NaN vertex") end, Color = function() end, AdvanceVertex = function() end }

local Target = dofile(arg[1])
assert(cvars.skate3_bail_target == "2", "default should be Hall of Meat only")
cvars.skate3_bail_target = "1"

-- The body's middle starts 4 m up, moving 5 m/s forward, falling freely.
local UNITS, G = 39.37, 9.8 * 39.37
local p0, v0 = Vector(0, 0, 4 * UNITS), Vector(5 * UNITS, 0, 0)
local landAt = math.sqrt(2 * 4 * UNITS / G) -- seconds
local expectX = v0.x * landAt
local function PoseAt(tick)
	local t = tick / 60
	local z = p0.z - 0.5 * G * t * t
	local pos = { 0, 0, 0, p0.x + v0.x * t, 0, 0, 0, 0, 0, 0, 0, math.max(z, 0) }
	return { state = "WipeoutAir", tick = tick, invincible = 0, bones = { HIPS = pos } }
end

local firstShown, lastDraw, landedTick
for tick = 1, 120 do
	clock = tick / 60
	Target.Update(PoseAt(tick), nil, false)
	drawn = 0
	Target.Draw()
	if drawn > 0 then
		firstShown = firstShown or tick
		lastDraw = tick
	end
end
assert(firstShown, "no target was shown for a 4 m fall")
print(("shown from tick %d, last drawn tick %d, lands at tick %.0f"):format(firstShown, lastDraw, landAt * 60))
assert(firstShown <= 5, "the target came up late")
assert(lastDraw <= landAt * 60 + 15, "the target outstayed the landing")

-- Where it was: probe one frame before the landing.
Target.Reset()
local spot
local realDraw = Target.Draw
mesh.Position = function(p) spot = spot or p end
for tick = 1, math.floor(landAt * 60) - 4 do
	clock = tick / 60
	Target.Update(PoseAt(tick), nil, false)
end
spot = nil
realDraw()
assert(spot, "nothing drawn just before the landing")
print(("target near x = %.0f units, the body lands at x = %.0f"):format(spot.x, expectX))
assert(math.abs(spot.x - expectX) < 0.5 * UNITS, "target is off the landing spot")

-- Off: nothing.
cvars.skate3_bail_target = "0"
Target.Reset()
drawn = 0
for tick = 1, 30 do clock = tick / 60 Target.Update(PoseAt(tick), nil, false) Target.Draw() end
assert(drawn == 0, "drew with skate3_bail_target 0")
-- Hall of Meat only: shows with meat on.
cvars.skate3_bail_target = "2"
Target.Reset()
for tick = 1, 30 do clock = tick / 60 Target.Update(PoseAt(tick), nil, false) Target.Draw() end
assert(drawn == 0, "mode 2 drew without Hall of Meat")
for tick = 31, 60 do clock = tick / 60 Target.Update(PoseAt(tick), nil, true) Target.Draw() end
assert(drawn > 0, "mode 2 drew nothing in Hall of Meat")
print("bail target ok")
