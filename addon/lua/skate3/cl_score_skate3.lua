-- The trick score in Skate 3's own look: the multiplier disc with the line
-- timer running round it, the score in Futura beside it and the trick's name
-- above, all from the game's trickdisplay2 movie (art made from the player's
-- disc by setup). Laid out where the movie puts them, bottom left of a
-- 1280x720 canvas. The movie's intro and outro are not replayed (it fades in
-- and out instead); the rows, boxes, big number, CLEAN / SKETCHY and the
-- multiplier's glow, flash and x3 flicker use its timings.

local UI = S3GM_UI

local S3 = {}

-- Where the movie places the disc's centre, the score and the trick name.
local CX, CY = 164, 604
local SCORE_X, SCORE_Y, SCORE_H = 232, 564, 44
local TRICK_X, TRICK_Y, TRICK_H = 100, 517, 26.4

local WHITE = Color(255, 255, 255)
local LINE = Color(145, 199, 219) -- the movie's line-score blue
local OLDER = Color(205, 205, 200) -- earlier tricks of the line, greyer and smaller
-- The trick stack, newest at the bottom: top, height and opacity of each row
-- (measured off the retail game's 720p layout).
local STACK = { { 517, 26.4, 0.9 }, { 492, 21, 0.62 }, { 470, 18, 0.4 } }
local LINE_X, LINE_Y, LINE_H = 233, 617, 19
local TRICK = Color(255, 254, 236)
local RED = Color(255, 90, 80)
local CREAM = Color(243, 237, 210) -- the D-pad menu's text colour

-- Ring picture, by multiplier: x1, x2, x3.
local RINGS = { "36", "38", "40" }
local GLOWS = { nil, "61", "57" }
local GLOW_SCALE = { nil, 1.2, 0.86 } -- the movie sizes them 1.2x and 0.86x
local MULTIPLIER_ART = { nil, "72", "68" }

-- The movie's dark track quadrant (top left), mirrored to the other three.
local function Mirror(q, mx, my)
	local pts = {}
	for i = 1, 4 do pts[i] = { q[i][1] * mx, q[i][2] * my, q[i][3], q[i][4] } end
	if mx * my < 0 then pts[2], pts[4] = pts[4], pts[2] end
	return pts
end

local function Track(a)
	local art = UI.Art()
	local piece = art and art.shapes["43"] and art.shapes["43"][1]
	if not piece then return end
	for _, m in ipairs({ { 1, 1 }, { -1, 1 }, { 1, -1 }, { -1, -1 } }) do
		UI.Quad(piece.tex, Mirror(piece.quad, m[1], m[2]), CX, CY, 1, 255, 255, 255, 255 * a)
	end
end

local function Multiplier(m)
	return (m == math.floor(m) and "x%d" or "x%.1f"):format(m)
end

-- The movie's own timings, in frames of 16 ms (read off the disc's trickdisplay2):
-- a trick name shifts to the next row over 9 frames, a distance box fades in
-- over 16 frames (from 40%) and the boxes above it move up over 5, the big
-- number fades in over 10 (from 80%). The ease is a quick start, slow finish.
local FRAME = 0.016
local SHIFT, BOX_IN, BOX_MOVE, SCORE_IN, POP = 9 * FRAME, 16 * FRAME, 5 * FRAME, 10 * FRAME, 10 * FRAME

local function Ease(t)
	t = math.Clamp(t, 0, 1)
	return 1 - (1 - t) * (1 - t)
end

local function Lerp(k, from, to) return from + (to - from) * k end

-- The stance labels' pictures (shapes 28 and 31 of the movie) and how long they take to fade in.
local STANCE_ART = { SWITCH = "28", FAKIE = "31" }
local STANCE_IN = 5 * FRAME
local stanceNow, stanceAt

-- What happens when the multiplier reaches x2 or x3 (the movie's multiplier
-- labels, counted in frames since the tier came in): the glow behind the disc
-- fades in over 19 frames, a white flash goes off (in three or four quick
-- steps up, then a straight fall), the x2 picture fades in over 4 frames and
-- the x3 one drops in from 1.5x, faint, over 23. Flashes: size, first
-- opacity, peak, frames to peak, frames to fall to nothing.
local GLOW_IN, X2_IN, X3_IN = 19, 4, 23
local FLASHES = {
	nil,
	{ { 7.5, 0.25, 0.6, 2, 14 } },
	{ { 12.5, 0.5, 1, 2, 20 }, { 10.75, 0, 1, 4, 20 } },
}

-- At x3 the movie's script makes the blue glow and the x3 picture flicker:
-- every 4 frames the glow takes a random 80-100% opacity and the picture
-- 90-100% (mBlueGlow and mFlicker in trickdisplay2).
local FLICKER_EVERY = 4 * FRAME
local flickerAt, glowFlicker, artFlicker = -math.huge, 1, 1
local function Flicker(now)
	if now >= flickerAt + FLICKER_EVERY or now < flickerAt then
		flickerAt = now
		glowFlicker = 0.8 + 0.2 * math.random()
		artFlicker = 0.9 + 0.1 * math.random()
	end
	return glowFlicker, artFlicker
end

-- CLEAN and SKETCHY after a landing (the movie's score text, labels clean
-- and sketchy, counted in frames from the landing). CLEAN fades in over 6
-- frames sliding right, holds and is gone by 26, while a blue glow washes
-- over the number (peak at 6, gone by 29). SKETCHY comes on at once in red
-- and fades out from 20 to 38 drifting right, while the number starts red
-- and turns back to white over 30. The tag sits just right of the number.
local CLEAN = Color(70, 205, 240)
local CLEAN_SCORE = Color(150, 230, 255)
local SKETCHY = Color(240, 60, 55)
local SKETCHY_SCORE = Color(240, 95, 85)
local TAG_H = 19
local SEQ_HOLD, SEQ_FADE, NAME_LEAD = 1.4, 0.3, 0.15

local function Tag(v, now)
	local f = (now - (v.landAt or -math.huge)) / FRAME
	if f < 0 or f > 40 then return end
	if v.landing == 1 then
		local alpha = f < 6 and f / 6 or math.Clamp(1 - (f - 16) / 10, 0, 1)
		local glow = f < 6 and f / 6 or math.Clamp(1 - (f - 6) / 23, 0, 1)
		return "CLEAN", CLEAN, alpha, Lerp(Ease(f / 26), -4, 16), CLEAN_SCORE, glow
	elseif v.landing == 2 then
		local alpha = math.Clamp(1 - (f - 20) / 18, 0, 1)
		return "SKETCHY", SKETCHY, alpha, Lerp(Ease(f / 38), 0, 13), SKETCHY_SCORE, math.Clamp(1 - f / 30, 0, 1)
	end
end

local function Mix(from, to, k)
	return Color(Lerp(k, from.r, to.r), Lerp(k, from.g, to.g), Lerp(k, from.b, to.b))
end

local function Flash(f, first, peak, rise, fall)
	if f < 0 then return 0 end
	if f < rise then return Lerp(f / rise, first, peak) end
	return math.Clamp(peak * (1 - (f - rise) / fall), 0, 1)
end

-- The distance boxes ("Air Distance 30.2 ft") stacked above the trick stack,
-- newest at the bottom: dark translucent boxes with a thin light edge.
local BOX_X, BOX_BOTTOM, BOX_STEP, BOX_H, BOX_TEXT = 120, 420, 32, 25, 19
local function Readouts(rows, a, now)
	for i, row in ipairs(rows) do
		local text = row.text
		local y = BOX_BOTTOM - (#rows - i) * BOX_STEP - BOX_H / 2
		-- A new box fades in; the ones above it were a row lower a moment ago.
		local newer = rows[i + 1]
		if newer then y = y + (1 - Ease((now - newer.since) / BOX_MOVE)) * BOX_STEP end
		local a = a * Lerp(Ease((now - row.since) / BOX_IN), 0.4, 1)
		local w = UI.FuturaWidth(text, BOX_TEXT) + 22
		UI.Rounded(4, BOX_X, y, w, BOX_H, Color(120, 140, 175, 150 * a))
		UI.Rounded(3, BOX_X + 1, y + 1, w - 2, BOX_H - 2, Color(18, 28, 52, 205 * a))
		UI.Futura(text, BOX_X + 11, y + 2, BOX_TEXT, TRICK, a, TEXT_ALIGN_LEFT)
	end
end

-- Hall of Meat's score, as the retail game draws it: a frosted panel bottom
-- left (the disc's own, red-tinted) with the magazine's logo (from the disc) and the "Hall of Meat" caption
-- over the bail's score in cream.
local LOGO = { 78, 545 } -- the logo sprite's origin, so its lettering spans x 126..286
local LOGO_TINT = Color(180, 235, 250)
local function Meat(v)
	local a = v.alpha
	local _, panel = UI.Logo(LOGO[1], LOGO[2], 1, LOGO_TINT.r, LOGO_TINT.g, LOGO_TINT.b, 255 * a)
	-- The disc's own panel (red-tinted, from setup); a plain frosted one without it.
	if not panel then UI.Rounded(6, 104, 604, 203, 62, Color(235, 240, 255, 38 * a)) end
	UI.Futura("Hall of Meat", 208, 582, 17, CREAM, a, TEXT_ALIGN_CENTER)
	UI.Futura(v.points, 208, 604, 40, CREAM, a, TEXT_ALIGN_CENTER)
end

-- One frame of the widget. `v` is the score's view (cl_score.lua's Update).
function S3.Draw(v)
	local a = v.alpha
	local now = v.now or RealTime()
	if a <= 0 then return end
	if v.meat then return Meat(v) end
	-- A finished line keeps the multiplier it got to on the disc.
	local m = v.live and v.multiplier or (v.banked and v.lineMult) or 1
	local tier = m >= 3 and 3 or m >= 2 and 2 or 1
	-- At x1 the retail game shows the empty disc: frosted, with the dark
	-- track and the line timer's ring round it, but no label.
	do
		local f = (now - (v.tierAt or -math.huge)) / FRAME -- frames since x2 or x3 came in

		UI.Shape("51", CX, CY, 1, 255, 255, 255, 255 * a)
		Track(a)
		if v.live then
			UI.Sector(RINGS[tier], CX, CY, 0, math.Clamp(v.timer, 0, 1), 255, 255, 255, 255 * a)
		end
		if tier > 1 then
			local glow = math.Clamp(f / GLOW_IN, 0, 1)
			local glowFlick, artFlick = 1, 1
			if tier == 3 then glowFlick, artFlick = Flicker(now) end
			glow = glow * glowFlick
			UI.Shape(GLOWS[tier], CX, CY, GLOW_SCALE[tier], 255, 255, 255, 255 * a * glow)
			for _, spec in ipairs(FLASHES[tier]) do
				UI.Shape("64", CX, CY, spec[1], 255, 255, 255, 255 * a * Flash(f, spec[2], spec[3], spec[4], spec[5]))
			end
			if tier == 2 then
				UI.Shape(MULTIPLIER_ART[2], CX, CY, 1, 255, 255, 255, 255 * a * math.Clamp(f / X2_IN, 0, 1))
			else
				local k = math.Clamp(f / X3_IN, 0, 1)
				local drop = 1 - k * k
				UI.Shape(MULTIPLIER_ART[3], CX, CY, 1 + 0.5 * drop, 255, 255, 255, 255 * a * Lerp(k * k, 0.4, 1) * artFlick)
			end
		elseif m >= 1.01 then
			-- x1.5 and the like: the number pops when it goes up.
			local pop = 1 + 0.25 * (1 - Ease((now - (v.multAt or -math.huge)) / POP))
			UI.Futura(Multiplier(m), CX, CY - 14 * pop, 27 * pop, WHITE, a, TEXT_ALIGN_CENTER) -- ID_TRICKDISPLAY_15 is 27 high
		end
	end

	-- The trick sequence's number (and the names over it) hold a moment after
	-- landing, then fade, leaving the disc and LINE with the timer running
	-- round it (the game's own clips: about 1.5 s, names a touch first).
	local landed = v.live and v.seqEndAt and now - v.seqEndAt or -1
	local numberA = math.Clamp(1 - (landed - SEQ_HOLD - NAME_LEAD) / SEQ_FADE, 0, 1)
	local namesA = math.Clamp(1 - (landed - SEQ_HOLD) / SEQ_FADE, 0, 1)
	-- A line that just finished shows no number of its own (the game just
	-- lets it go): the disc and LINE with the total, fading with the widget.
	local finished = not v.live and v.banked ~= nil
	if finished then namesA = 0 end
	if not finished and numberA > 0 then
		local color = v.live and WHITE or (v.good and LINE or RED)
		local big = v.live and v.sequence or v.points
		local setAlpha = v.live and Lerp(Ease((now - (v.scoreAt or -math.huge)) / SCORE_IN), 0.8, 1) or 1
		local tag, tagColor, tagAlpha, tagX, scoreColor, wash = Tag(v, now)
		if tag then color = Mix(color, scoreColor, wash) end
		UI.Futura(big or v.points, SCORE_X, SCORE_Y, SCORE_H, color, a * setAlpha * numberA, TEXT_ALIGN_LEFT)
		if tag and tagAlpha > 0 then
			local x = SCORE_X + UI.FuturaWidth(big or v.points, SCORE_H) + 4 + tagX
			UI.Futura(tag, x, SCORE_Y + 7, TAG_H, tagColor, a * tagAlpha * numberA, TEXT_ALIGN_LEFT)
		end
	end
	-- The line's total shows once there is a multiplier (at x1 the game
	-- shows just the sequence's number beside the empty disc).
	local total = v.live and v.line or finished and v.banked
	if total and m >= 1.01 then
		UI.Futura("LINE: " .. total, LINE_X, LINE_Y, LINE_H, LINE, a * 0.9, TEXT_ALIGN_LEFT)
	end

	if v.readouts and #v.readouts > 0 then Readouts(v.readouts, a, now) end

	local stack = v.tricks
	if stack and #stack > 0 then
		for row = 1, math.min(#stack, #STACK) do
			local spec = STACK[row]
			local idx = #stack - row + 1
			local y, size, alpha = spec[1], spec[2], spec[3]
			local newer = v.trickAt and v.trickAt[idx + 1]
			if newer and STACK[row - 1] then
				-- It was a row nearer the disc until the next trick came in.
				local k, from = Ease((now - newer) / SHIFT), STACK[row - 1]
				y, size, alpha = Lerp(k, from[1], y), Lerp(k, from[2], size), Lerp(k, from[3], alpha)
			elseif row == 1 and v.trickAt and v.trickAt[idx] then
				-- The newest comes in a little bigger and fainter.
				local k = Ease((now - v.trickAt[idx]) / SHIFT)
				size, alpha = Lerp(k, size * 1.25, size), Lerp(k, alpha * 0.5, alpha)
			end
			UI.Futura(stack[idx], TRICK_X, y, size, row == 1 and TRICK or OLDER, a * alpha * namesA, TEXT_ALIGN_LEFT)
		end
	elseif v.live and v.trick and v.trick ~= "" then
		UI.Futura(v.trick, TRICK_X, TRICK_Y, TRICK_H, TRICK, a * 0.8 * namesA, TEXT_ALIGN_LEFT)
	end

	-- FAKIE and SWITCH: the movie's curved labels on their dark arc left of
	-- the disc (the movie's stance clip sits 73 left and 34 above the disc's
	-- centre; the label fades in over 5 frames). Plain turned text without the art.
	if v.stance ~= stanceNow then stanceNow, stanceAt = v.stance, now end
	if v.stance then
		local art = UI.Art()
		local label = STANCE_ART[v.stance]
		if art and label and art.shapes[label] and art.shapes["26"] then
			local k = Ease((now - stanceAt) / STANCE_IN)
			UI.Shape("26", CX - 73, CY - 34, 1, 255, 255, 255, 255 * a)
			UI.Shape(label, CX - 73, CY - 34, 1, 255, 255, 255, 255 * a * k)
		else
			UI.Rotate(106, CY, -90)
			UI.Futura(v.stance, 106, CY - 9, 17, OLDER, a * 0.8, TEXT_ALIGN_CENTER)
			UI.Rotate()
		end
	end
end

-- The toast line (marker set, back at marker ...), over the score.
function S3.Toast(text, alpha)
	UI.Futura(text, SCORE_X, 528, 20, CREAM, alpha, TEXT_ALIGN_LEFT)
end

return S3
