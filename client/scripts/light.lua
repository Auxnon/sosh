-- light — the one sun, its shadows, the sky and the haze, by the time of day.
--
-- The engine has a single light: `lum` with a sky and a ground tint to fill
-- the shade, `shdw` for a small shadow map ahead of the camera, `fog` for
-- distance. It shades in linear light, and takes any colour over 1 for one
-- out of 255, so nothing here is. Level ground in the sun should come to
-- about 1 (sky + colour x the sun's height), or the textures lose their
-- own colours.
--
-- The server says what time it is once, when we join (`day`: Sosh.Daylight),
-- and it's counted on from there.

-- What it's like at an hour; between two, it's between them.
LIGHTS = {}
LIGHTS.night = {
	color = { 0.24, 0.33, 0.52 },
	sky = { 0.13, 0.18, 0.33 },
	ground = { 0.07, 0.08, 0.15 },
	haze = { 0.02, 0.04, 0.12 },
	far = 190,
	top = { 10, 14, 40 },
	low = { 48, 66, 116 },
}
LIGHTS.dawn = {
	color = { 1, 0.62, 0.42 },
	sky = { 0.32, 0.31, 0.44 },
	ground = { 0.24, 0.17, 0.17 },
	haze = { 0.5, 0.3, 0.3 },
	far = 220,
	top = { 84, 104, 168 },
	low = { 246, 194, 178 },
}
LIGHTS.day = {
	color = { 1, 0.88, 0.62 },
	sky = { 0.33, 0.41, 0.54 },
	ground = { 0.26, 0.22, 0.2 },
	haze = { 0.3, 0.47, 0.66 },
	far = 260,
	top = { 70, 110, 170 },
	low = { 196, 216, 232 },
}
LIGHTS.evening = {
	color = { 1, 0.56, 0.22 },
	sky = { 0.34, 0.31, 0.44 },
	ground = { 0.27, 0.16, 0.13 },
	haze = { 0.6, 0.3, 0.15 },
	far = 230,
	top = { 86, 98, 160 },
	low = { 252, 186, 120 },
}
HOURS = {
	{ 0, "night" },
	{ 4.5, "night" },
	{ 6.2, "dawn" },
	{ 8.5, "day" },
	{ 16.5, "day" },
	{ 18.8, "evening" },
	{ 21.3, "night" },
	{ 24, "night" },
}
-- The sun's up between these, and the moon the rest. Each fades in and out
-- over SUN_FADE hours, so one can take over from the other unseen.
SUN_UP = 5.2
SUN_DOWN = 20.4
SUN_FADE = 0.9
-- what it is before anyone's told us, and anywhere but in a world
NOON_ISH = 13.5
-- the wilderness is dim and its mist (wild.lua) takes the sky's place
WILD_DIM = 0.5

-- The shadow map's texels a side, and how many blocks each way it covers.
-- Coarse on purpose: cheap on phones, and a finer one shows the gaps between
-- the lawn's pieces and stripes on the paths.
SHADOW_SIZE = 512
SHADOW_RANGE = 22

-- seconds between moving the sun: it goes a third of a degree in one
LIGHT_EVERY = 1

Light = { level = 1 }

-- The join reply's `day`: {at, length} in milliseconds.
function Light.sync(day)
	Light.day = day
	Light.since = U.clock
	Light.due = nil
end

-- The hour, 0 to 24.
function Light.hour()
	local d = Light.day
	if d == nil or APP.screen ~= "world" then
		return NOON_ISH
	end
	local ms = d.at + (U.clock - Light.since) * 1000
	return (ms % d.length) / d.length * 24
end

-- Once a frame: the light moves on now and then, and at once when we come
-- into a world or leave it.
function Light.update()
	local place = APP.screen
	if Wild.on then
		place = "wild"
	end
	if place == Light.place and Light.due ~= nil and U.clock < Light.due then
		return
	end
	Light.place = place
	Light.due = U.clock + LIGHT_EVERY
	Light.set(Light.hour())
end

function Light.mix(a, b, t, by)
	local r = U.lerp(a[1], b[1], t) * by
	local g = U.lerp(a[2], b[2], t) * by
	local q = U.lerp(a[3], b[3], t) * by
	local c = { r, g, q }
	return c
end

-- Which way the light goes at hour `h`, and how strong it is: the sun from
-- east to west, then the moon the same way, never so low that one tree
-- shades everything.
function Light.from(h)
	local up = SUN_DOWN - SUN_UP
	local into = h - SUN_UP
	if into < 0 or into > up then
		up = 24 - up
		into = (h - SUN_DOWN) % 24
	end
	local a = into / up * math.pi
	local dir = {}
	dir[1] = -math.cos(a) * 0.75
	dir[2] = 0.55
	dir[3] = -0.45 - 0.3 * math.sin(a)
	local strength = U.clamp(math.min(into, up - into) / SUN_FADE, 0, 1)
	return dir, strength
end

-- Light everything as at hour `h`.
function Light.set(h)
	local i = 1
	while i < #HOURS - 1 and h >= HOURS[i + 1][1] do
		i = i + 1
	end
	local from = HOURS[i]
	local to = HOURS[i + 1]
	local t = (h - from[1]) / (to[1] - from[1])
	local a = LIGHTS[from[2]]
	local b = LIGHTS[to[2]]
	local dir, strength = Light.from(h)
	local wild = Wild.on
	if wild then
		strength = strength * WILD_DIM
	end

	local p = {}
	p.shape = "sun"
	p.dir = dir
	p.color = Light.mix(a.color, b.color, t, strength)
	p.sky = Light.mix(a.sky, b.sky, t, 1)
	p.ground = Light.mix(a.ground, b.ground, t, 1)
	lum(p)
	local s = {}
	s.size = SHADOW_SIZE
	s.range = SHADOW_RANGE
	shdw(s)

	-- how light the sky is against midday's: the mist goes by it
	Light.level = U.clamp(p.sky[2] / LIGHTS.day.sky[2], 0, 1)
	Light.top = Light.mix(a.top, b.top, t, 1)
	Light.low = Light.mix(a.low, b.low, t, 1)
	if wild then
		Wild.mist()
		Light.top = Wild.mist_color()
		Light.low = Light.top
	else
		local f = {}
		f.color = Light.mix(a.haze, b.haze, t, 1)
		f.dist = U.lerp(a.far, b.far, t) * 16
		fog(f)
	end
	Light.paint(false)
end

-- The sky behind everything: a stepped gradient. Only painted when it's
-- changed, unless `again` (the engine wiped it).
function Light.paint(again)
	local a = Light.top
	local b = Light.low
	if a == nil then
		return
	end
	local key = flr(a[1]) .. "," .. flr(a[2]) .. "," .. flr(a[3]) .. "," .. flr(b[1]) .. "," .. flr(b[2]) .. "," .. flr(b[3])
	if key == Light.painted and not again then
		return
	end
	Light.painted = key
	local h = sky.h
	local steps = 24
	for i = 0, steps - 1 do
		local t = i / (steps - 1)
		local r = flr(U.lerp(a[1], b[1], t))
		local g = flr(U.lerp(a[2], b[2], t))
		local q = flr(U.lerp(a[3], b[3], t))
		local col = { r, g, q }
		local y0 = flr(i * h / steps)
		local y1 = flr((i + 1) * h / steps) + 1
		sky:rect(0, y0, sky.w, y1 - y0, col)
	end
end
