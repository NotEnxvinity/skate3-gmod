-- Which controller's button pictures the UI shows: Xbox (the game's own, from
-- the player's disc) or PlayStation (a PS3 copy's own when setup read one,
-- else S3GM's own pictures, so nothing of EA's is needed). "auto" goes by the pad's name, "xbox" and "playstation" force one.
--
-- Everything asks for a button by its Xbox name (A, B, X, Y, L_Bumper,
-- DPad_Up ...) through S3GM_UI.Button, which switches to the PlayStation
-- picture (Cross, Circle, Square, Triangle, L1, R1 ...) when that's the set.

local UI = S3GM_UI

local cv_glyphs = CreateClientConVar("skate3_ui_glyphs", "auto", true, false,
	"Button pictures: auto (by the pad's name), xbox or playstation")

---------------------------------------------------------------------------
-- Which set
---------------------------------------------------------------------------

local padName

-- The pad the simulation is reading (its name from the native module), nil
-- for none.
function UI.SetPad(name)
	padName = name
end

-- Names PlayStation pads go by (evdev, XInput-less SDL and Windows). Steam
-- Input can present any pad as an Xbox one, which can't be told from here:
-- that's what the setting is for.
local PLAYSTATION = { "dualsense", "dualshock", "ds4", "ds5", "playstation", "sony", "wireless controller", "ps3", "ps4", "ps5" }

function UI.IsPlayStationPad(name)
	name = string.lower(name or "")
	for _, word in ipairs(PLAYSTATION) do
		if string.find(name, word, 1, true) then return true end
	end
	return false
end

-- "xbox" or "playstation".
function UI.GlyphSet()
	local want = cv_glyphs:GetString()
	if want == "xbox" or want == "playstation" then return want end
	return UI.IsPlayStationPad(padName) and "playstation" or "xbox"
end

---------------------------------------------------------------------------
-- Drawing the PlayStation set
---------------------------------------------------------------------------

-- S3GM's own PlayStation pictures (addon/materials/skate3/glyphs, drawn by
-- tools/make_ps_glyphs.py, nothing of EA's): 64x64-unit buttons laid out like
-- the disc's Xbox ones, by Xbox name. The D-pad and the sticks are the same
-- shape on both pads, so those stay the disc's own.
local PICTURE = {
	A = "ps_cross", B = "ps_circle", X = "ps_square", Y = "ps_triangle",
	L_Bumper = "ps_l1", R_Bumper = "ps_r1", L_Trigger = "ps_l2", R_Trigger = "ps_r2",
	L3_Click = "ps_l3", R3_Click = "ps_r3", Start = "ps_options", Back = "ps_share",
}
-- The face buttons' symbols on their own (white, to tint), for the flat looks.
local BARE = { A = "ps_cross_bare", B = "ps_circle_bare", X = "ps_square_bare", Y = "ps_triangle_bare" }
-- What the hints call a button with this set.
local WORD = { A = "Cross", B = "Circle", X = "Square", Y = "Triangle", L_Bumper = "L1", R_Bumper = "R1" }

local mats = {}
local function Picture(file)
	local m = mats[file]
	if m == nil then
		m = Material("skate3/glyphs/" .. file .. ".png", "smooth mips")
		if m:IsError() then m = false end
		mats[file] = m
	end
	return m or nil
end

-- One of our pictures with its 64x64 square (times k) top left at (x, y).
local function Draw(file, x, y, r, g, b, a, k)
	local m = Picture(file)
	if not m then return false end
	local X, Y = UI.P(x, y)
	local s = 64 * (k or 1) * UI.Scale()
	surface.SetMaterial(m)
	surface.SetDrawColor(r, g, b, a)
	surface.DrawTexturedRect(X, Y, s, s)
	return true
end

-- A PlayStation picture for an Xbox button name, its 64x64 square's top left
-- at (x, y). False if there isn't one of ours (the D-pad and the sticks).
function UI.PlayStationGlyph(name, x, y, r, g, b, a)
	local file = PICTURE[name]
	return file ~= nil and Draw(file, x, y, r, g, b, a)
end

-- A face button's bare symbol, tinted, centred at (cx, cy) about `size`
-- units across. False when it isn't a face button.
function UI.PlayStationSymbol(name, cx, cy, size, color)
	local file = BARE[name]
	if not file then return false end
	local k = size / 16 -- the symbols are 16 units across in their 64-unit square
	return Draw(file, cx - 24 * k, cy - 24 * k, color.r, color.g, color.b, color.a, k)
end

-- The word for a button in hints ("B  Back" or "Circle  Back").
function UI.ButtonWord(name)
	if UI.GlyphSet() == "playstation" and WORD[name] then return WORD[name] end
	return ({ L_Bumper = "LB", R_Bumper = "RB" })[name] or name
end

-- A button of the game's own bank (A, B, X, Y, L_Bumper, DPad_Up ...) with
-- its 64x64 picture's top left at (x, y), or its PlayStation twin when that's
-- the set in use: the PS3 copy's picture if setup read one, else ours; the
-- D-pad and sticks are the disc's own either way.
local xboxButton = UI.Button
function UI.Button(name, x, y, r, g, b, a)
	if UI.GlyphSet() == "playstation" then
		if UI.ArtButton("buttons_ps", name, x, y, r, g, b, a) or UI.PlayStationGlyph(name, x, y, r, g, b, a) then return end
	end
	return xboxButton(name, x, y, r, g, b, a)
end
