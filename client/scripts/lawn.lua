-- lawn — what grows on the ground and softens it: low steps and ridges in
-- the turf, tufts, ferns and flowers, ragged edges where grass meets a path
-- or a shore, reeds, lily pads, and water falling off the edge.
--
-- None of it is blocks. It's worked out here from the blocks and noise that
-- only depends on where it is, so everyone sees the same, it costs the
-- server nothing, and it dresses old islands and the wilderness as well as
-- new ones. Rays, reach and walking go by the blocks as ever; feet are only
-- drawn on the steps (Lawn.lift).
--
-- Each 16x16 column of chunks has one mesh (mod()), made again a little
-- after its blocks last changed, one a frame at most. The steps and the
-- edges are marching squares between cells' middles, as the smooth ground
-- under them is: each cell is on or off, a line is drawn between, and where
-- it crosses an edge depends only on that edge, so neighbours' meet.

Lawn = {}

GRASS = 1
MEADOW = 35
SAND = 34
MOSS = 33
STEP_H = 0.375 -- a step in the turf
STEP2_H = 0.3125 -- and another on it
STEP_AT = 0.5 -- noise past which there's one
STEP2_AT = 0.68
SKIN = 0.0625 -- how far what lies flat is off the ground (a mesh's finest unit)
LAWN_WAIT = 0.35 -- seconds after a column's last change
-- grass gives way to these with a fringe over them
BARE = {}
BARE[2] = true
BARE[3] = true
BARE[5] = true
BARE[6] = true
BARE[32] = true
BARE[33] = true
BARE[34] = true
FLOWERS = { "daisy", "tulip", "bluebell", "buttercup" }

function Lawn.reset()
	if Lawn.cols ~= nil then
		for k, c in pairs(Lawn.cols) do
			if c.ent ~= nil then
				c.ent:kill()
				table.insert(Lawn.names, c.name)
			end
		end
	else
		Lawn.names = {} -- meshes' names to use again
		Lawn.named = 0
	end
	Lawn.cols = {}
	Lawn.dirty = {}
	Lawn.tops = {} -- per cell column with any, the z of each turf, water and sand block in it
	Lawn.t = 0
end

-- A number for a cell column.
function Lawn.at(x, y)
	return (x + 32768) * 65536 + y + 32768
end

function Lawn.is_top(id)
	return id == GRASS or id == MEADOW or id == WATER or id == SAND or id == MOSS
end

-- Cell (x, y, z) went from `was` to `id`.
function Lawn.touch(x, y, z, id, was)
	local now = Lawn.is_top(id)
	if now ~= Lawn.is_top(was) then
		local k = Lawn.at(x, y)
		local t = Lawn.tops[k]
		if t == nil then
			t = {}
			Lawn.tops[k] = t
		end
		if now then
			t[z] = true
		else
			t[z] = nil
		end
	end
	-- a step looks at cells up to three away, and a square at its next
	local x0 = flr((x - 4) / CHUNK)
	local x1 = flr((x + 3) / CHUNK)
	local y0 = flr((y - 4) / CHUNK)
	local y1 = flr((y + 3) / CHUNK)
	for cx = x0, x1 do
		for cy = y0, y1 do
			local k = Lawn.at(cx, cy)
			local d = Lawn.dirty[k]
			if d == nil then
				d = {}
				d.x = cx
				d.y = cy
				Lawn.dirty[k] = d
			end
			d.t = Lawn.t
		end
	end
end

function Lawn.update(dt)
	Lawn.t = Lawn.t + dt
	if mod == nil then
		return
	end
	-- the nearest that's settled
	local best = nil
	local near = 0
	local mx = 0
	local my = 0
	if APP.me ~= nil then
		mx = APP.me.x / CHUNK - 0.5
		my = APP.me.y / CHUNK - 0.5
	end
	for k, d in pairs(Lawn.dirty) do
		if Lawn.t - d.t >= LAWN_WAIT then
			local dx = d.x - mx
			local dy = d.y - my
			local far = dx * dx + dy * dy
			if best == nil or far < near then
				best = k
				near = far
			end
		end
	end
	if best ~= nil then
		local d = Lawn.dirty[best]
		Lawn.dirty[best] = nil
		Lawn.build(best, d.x, d.y)
	end
end

-- -- what the ground is

-- Smooth noise over the ground, 0..1, its lumps `size` cells across.
function Lawn.noise(x, y, size, salt)
	local fx = x / size
	local fy = y / size
	local ix = flr(fx)
	local iy = flr(fy)
	local tx = fx - ix
	local ty = fy - iy
	tx = tx * tx * (3 - 2 * tx)
	ty = ty * ty * (3 - 2 * ty)
	local a = Woods.any(ix, iy, salt)
	local b = Woods.any(ix + 1, iy, salt)
	local c = Woods.any(ix, iy + 1, salt)
	local d = Woods.any(ix + 1, iy + 1, salt)
	local low = a + (b - a) * tx
	local high = c + (d - c) * tx
	return low + (high - low) * ty
end

-- Is (x, y, z) turf with nothing on it but maybe a tree or a mushroom?
function Lawn.is_turf(x, y, z)
	local id = Blocks.get(x, y, z)
	if id ~= GRASS and id ~= MEADOW then
		return false
	end
	local over = Blocks.get(x, y, z + 1)
	return over == 0 or Woods.is_tree(over)
end

-- Does the smooth ground go up a step there?
function Lawn.is_up(x, y, z)
	return SMOOTH[Blocks.get(x, y, z + 1)] == true
end

-- How many steps there are in the turf at (x, y, z), kept in `b.steps`.
function Lawn.steps(b, x, y, z)
	local k = Lawn.at(x, y) * 64 + z + 32
	local v = b.steps[k]
	if v ~= nil then
		return v
	end
	v = 0
	if Lawn.step_one(b, x, y, z) then
		v = 1
		if Lawn.rise(b, x, y) > STEP2_AT then
			v = 2
			for dy = -1, 1 do
				for dx = -1, 1 do
					if not Lawn.is_up(x + dx, y + dy, z) and not Lawn.step_one(b, x + dx, y + dy, z) then
						v = 1
					end
				end
			end
		end
	end
	b.steps[k] = v
	return v
end

-- How much the turf would like to be raised there: broad swells, and long
-- ridges winding between them.
function Lawn.rise(b, x, y)
	local k = Lawn.at(x, y)
	local v = b.rise[k]
	if v == nil then
		local swell = Lawn.noise(x, y, 7, 41)
		local ridge = 1 - math.abs(Lawn.noise(x, y, 10, 42) - 0.5) * 7
		v = math.max(swell, ridge * 0.75)
		b.rise[k] = v
	end
	return v
end

function Lawn.step_one(b, x, y, z)
	if not Lawn.could(b, x, y, z) then
		return false
	end
	-- (not a cell on its own, nor the end of a line: that's a pedestal)
	local n = 0
	for d = -1, 1, 2 do
		if Lawn.could(b, x + d, y, z) or Lawn.is_up(x + d, y, z) then
			n = n + 1
		end
		if Lawn.could(b, x, y + d, z) or Lawn.is_up(x, y + d, z) then
			n = n + 1
		end
	end
	return n >= 2
end

-- Is it raised enough there, and level turf all round, or a bank up?
function Lawn.could(b, x, y, z)
	local k = Lawn.at(x, y) * 64 + z + 32
	local v = b.ones[k]
	if v == nil then
		v = Lawn.rise(b, x, y) > STEP_AT
		if v then
			for dy = -1, 1 do
				for dx = -1, 1 do
					if v and not Lawn.is_turf(x + dx, y + dy, z) and not Lawn.is_up(x + dx, y + dy, z) then
						v = false
					end
				end
			end
		end
		b.ones[k] = v
	end
	return v
end

-- How far the turf is over the block at (x, y) whose top is at z.
function Lawn.lift(x, y, z)
	if Lawn.cols == nil then
		return 0
	end
	local ix = flr(x)
	local iy = flr(y)
	local c = Lawn.cols[Lawn.at(flr(ix / CHUNK), flr(iy / CHUNK))]
	if c == nil or c.steps == nil then
		return 0
	end
	local bz = flr(z + 0.01) - 1
	local a = Lawn.known(c, ix, iy, bz)
	local b = Lawn.known(c, ix + 1, iy, bz)
	local d = Lawn.known(c, ix, iy + 1, bz)
	local e = Lawn.known(c, ix + 1, iy + 1, bz)
	if a + b + d + e == 0 then
		return 0
	end
	local fx = x - ix
	local fy = y - iy
	local low = a + (b - a) * fx
	local high = d + (e - d) * fx
	local v = low + (high - low) * fy
	-- a step's face is steep: up it in the third of the way about the middle
	local one = U.clamp((v - 0.35) * 3.3, 0, 1)
	local two = U.clamp((v - 1.35) * 3.3, 0, 1)
	return one * STEP_H + two * STEP2_H
end

function Lawn.known(c, x, y, z)
	return c.steps[Lawn.at(x, y) * 64 + z + 32] or 0
end

-- -- making a column's mesh

function Lawn.build(k, cx, cy)
	local b = {}
	b.x = cx * CHUNK
	b.y = cy * CHUNK
	b.steps = {}
	b.ones = {}
	b.rise = {}
	b.p = {} -- the mesh: corners, faces, their textures and uvs
	b.f = {}
	b.ft = {}
	b.fc = {}
	for ly = 0, CHUNK - 1 do
		for lx = 0, CHUNK - 1 do
			Lawn.cell(b, b.x + lx, b.y + ly)
			Lawn.square(b, b.x + lx, b.y + ly)
		end
	end
	local c = Lawn.cols[k]
	if #b.f == 0 then
		if c ~= nil then
			if c.ent ~= nil then
				c.ent:kill()
				table.insert(Lawn.names, c.name)
			end
			Lawn.cols[k] = nil
		end
		return
	end
	if c == nil then
		c = {}
		c.name = table.remove(Lawn.names)
		if c.name == nil then
			Lawn.named = Lawn.named + 1
			c.name = "lawn" .. tostring(Lawn.named)
		end
		Lawn.cols[k] = c
	end
	c.steps = b.steps
	local mesh = {}
	mesh.p = b.p
	mesh.f = b.f
	mesh.ft = b.ft
	mesh.fc = b.fc
	mod(c.name, mesh)
	if c.ent == nil then
		local e = make(c.name, b.x, b.y, DRAW_DZ, 1)
		c.ent = e
	end
end

function Lawn.point(b, x, y, z)
	local p = { x - b.x, y - b.y, z }
	table.insert(b.p, p)
	return #b.p
end

-- A four-cornered face, anticlockwise from outside, the texture's bottom
-- left at the first, repeated across from `u0` to `u1`.
function Lawn.quad(b, name, p1, p2, p3, p4, u0, u1, v0, v1)
	local f = { p1, p2, p3, p4 }
	local a1 = { u0, v1 }
	local a2 = { u1, v1 }
	local a3 = { u1, v0 }
	local a4 = { u0, v0 }
	local uv = { a1, a2, a3, a4 }
	table.insert(b.f, f)
	table.insert(b.ft, name)
	table.insert(b.fc, uv)
end

-- A flat triangle of ground over square (i, j), its texture lined up with
-- the ground's.
function Lawn.tri(b, name, i, j, z, ax, ay, bx, by, cx, cy)
	local p1 = Lawn.point(b, i + ax, j + ay, z)
	local p2 = Lawn.point(b, i + bx, j + by, z)
	local p3 = Lawn.point(b, i + cx, j + cy, z)
	local f = { p1, p2, p3 }
	local a1 = { ax, 1 - ay }
	local a2 = { bx, 1 - by }
	local a3 = { cx, 1 - cy }
	local uv = { a1, a2, a3 }
	table.insert(b.f, f)
	table.insert(b.ft, name)
	table.insert(b.fc, uv)
end

-- Two upright cards crossed at (x, y), seen from both sides.
function Lawn.cards(b, name, x, y, z, w, h, turn)
	for i = 0, 1 do
		local a = turn + i * math.pi / 2
		local dx = cos(a) * w / 2
		local dy = sin(a) * w / 2
		local p1 = Lawn.point(b, x - dx, y - dy, z)
		local p2 = Lawn.point(b, x + dx, y + dy, z)
		local p3 = Lawn.point(b, x + dx, y + dy, z + h)
		local p4 = Lawn.point(b, x - dx, y - dy, z + h)
		Lawn.quad(b, name, p1, p2, p3, p4, 0, 1, 0, 1)
		Lawn.quad(b, name, p2, p1, p4, p3, 1, 0, 0, 1)
	end
end

-- What grows in cell column (x, y).
function Lawn.cell(b, x, y)
	local t = Lawn.tops[Lawn.at(x, y)]
	if t == nil then
		return
	end
	for z, _ in pairs(t) do
		if Blocks.get(x, y, z + 1) == 0 then
			local id = Blocks.get(x, y, z)
			if id == WATER then
				Lawn.wet(b, x, y, z)
			elseif id == SAND then
				Lawn.shore(b, x, y, z)
			else
				Lawn.grow(b, x, y, z, id)
			end
		end
	end
end

function Lawn.grow(b, x, y, z, id)
	-- grass comes in drifts
	local c = Woods.any(x, y, 51)
	local drift = Lawn.noise(x, y, 4, 52)
	local want = 0.06 + drift * drift * 0.5
	if id == MEADOW then
		want = 0.35 + drift * 0.6
	elseif id == MOSS then
		want = 0.12
	end
	if c >= want then
		return
	end
	local kind = Woods.any(x, y, 53)
	local name = "tuft_short"
	local w = 0.75
	local h = 0.6
	if id == MOSS then
		name = "fern"
		w = 0.9
		h = 0.65
	elseif id == MEADOW and kind < 0.45 then
		-- one sort of flower to a drift
		local sort = flr(Lawn.noise(x, y, 7, 54) * 7.99) % 4 + 1
		name = FLOWERS[sort]
		h = 0.7
	elseif kind < 0.08 then
		name = "daisy"
		h = 0.6
	elseif kind > 0.93 then
		name = "fern"
		w = 0.95
		h = 0.7
	elseif kind > 0.62 then
		name = "tuft_long"
		h = 0.8
	end
	local ox = 0
	local oy = 0
	local level = true
	for d = -1, 1, 2 do
		if Blocks.get(x + d, y, z) == 0 or Blocks.get(x, y + d, z) == 0 then
			level = false
		end
		if Blocks.get(x + d, y, z + 1) ~= 0 or Blocks.get(x, y + d, z + 1) ~= 0 then
			level = false
		end
	end
	if level then
		-- (off the middle only where it's level: slopes start there)
		ox = Woods.any(x, y, 55) * 0.5 - 0.25
		oy = Woods.any(x, y, 56) * 0.5 - 0.25
	end
	local n = Lawn.steps(b, x, y, z)
	local up = 0
	if n > 0 then
		up = STEP_H
	end
	if n > 1 then
		up = up + STEP2_H
	end
	local k = 0.85 + Woods.any(x, y, 57) * 0.4
	Lawn.cards(b, name, x + ox, y + oy, z + 1 + up, w * k, h * k, kind * 40)
end

function Lawn.shore(b, x, y, z)
	if Woods.any(x, y, 58) > 0.3 then
		return
	end
	for d = -1, 1, 2 do
		-- level with it, or down a step in it
		local by_x = Blocks.get(x + d, y, z) == WATER or Blocks.get(x + d, y, z - 1) == WATER
		local by_y = Blocks.get(x, y + d, z) == WATER or Blocks.get(x, y + d, z - 1) == WATER
		if by_x or by_y then
			Lawn.cards(b, "reeds", x, y, z + 1, 0.9, 1.15, Woods.any(x, y, 59) * 3)
			return
		end
	end
end

function Lawn.wet(b, x, y, z)
	local round = 0
	for i = 0, 3 do
		local dx = Lawn.side_x(i)
		local dy = Lawn.side_y(i)
		local id = Blocks.get(x + dx, y + dy, z)
		if id == WATER then
			round = round + 1
		elseif id == 0 then
			Lawn.fall(b, x, y, z, dx, dy)
		end
	end
	if round >= 3 and Woods.any(x, y, 60) < 0.14 then
		local a = Woods.any(x, y, 61) * 6
		local r = 0.36 + Woods.any(x, y, 62) * 0.14
		local ids = {}
		for i = 0, 3 do
			local t = a + i * math.pi / 2
			local p = Lawn.point(b, x + cos(t) * r * 1.4, y + sin(t) * r * 1.4, z + 1 + SKIN)
			ids[i + 1] = p
		end
		Lawn.quad(b, "lily", ids[1], ids[2], ids[3], ids[4], 0, 1, 0, 1)
	end
end

-- The four sides: east, north, west, south.
function Lawn.side_x(i)
	if i == 0 then
		return 1
	elseif i == 2 then
		return -1
	end
	return 0
end

function Lawn.side_y(i)
	if i == 1 then
		return 1
	elseif i == 3 then
		return -1
	end
	return 0
end

-- Water going over side (dx, dy) of (x, y, z): down to what's below, or
-- into the air, where it comes apart.
function Lawn.fall(b, x, y, z, dx, dy)
	local ox = x + dx
	local oy = y + dy
	local deep = 0
	while deep < 7 and Blocks.get(ox, oy, z - deep) == 0 do
		deep = deep + 1
	end
	local open = deep >= 7
	-- across, to the right as it's looked at
	local ax = -dy
	local ay = dx
	for i = 0, deep - 1 do
		local out = 0.5625 + i * 0.03
		local low = 0.5625 + (i + 1) * 0.03
		local half = 0.5
		local name = "falls"
		if open then
			if i >= deep - 2 then
				name = "spray"
			end
		end
		local top = z + 1 - i
		local mx = x + dx * out
		local my = y + dy * out
		local nx = x + dx * low
		local ny = y + dy * low
		local p1 = Lawn.point(b, nx - ax * half, ny - ay * half, top - 1)
		local p2 = Lawn.point(b, nx + ax * half, ny + ay * half, top - 1)
		local p3 = Lawn.point(b, mx + ax * half, my + ay * half, top)
		local p4 = Lawn.point(b, mx - ax * half, my - ay * half, top)
		Lawn.quad(b, name, p1, p2, p3, p4, 0, 1, 0, 1)
		if open then
			Lawn.quad(b, name, p2, p1, p4, p3, 1, 0, 0, 1)
		end
	end
end

-- -- lines between cells

-- The square between the middles of (i, j) and (i + 1, j + 1), at each
-- height there's turf at a corner of it.
function Lawn.square(b, i, j)
	local done = {}
	for c = 0, 3 do
		local t = Lawn.tops[Lawn.at(i + Lawn.corner_x(c), j + Lawn.corner_y(c))]
		if t ~= nil then
			for z, _ in pairs(t) do
				if not done[z] then
					done[z] = true
					Lawn.square_at(b, i, j, z)
				end
			end
		end
	end
end

-- A square's corners, anticlockwise from (0, 0).
function Lawn.corner_x(c)
	if c == 1 or c == 2 then
		return 1
	end
	return 0
end

function Lawn.corner_y(c)
	if c >= 2 then
		return 1
	end
	return 0
end

function Lawn.square_at(b, i, j, z)
	local one = {}
	local two = {}
	local turf = {}
	local turfs = 0
	local bares = 0
	local ones = 0
	local twos = 0
	local lush = 0
	for c = 0, 3 do
		local x = i + Lawn.corner_x(c)
		local y = j + Lawn.corner_y(c)
		local id = Blocks.get(x, y, z)
		local up = Lawn.is_up(x, y, z)
		one[c] = up
		two[c] = up
		turf[c] = false
		if up then
			-- the ground's own slope covers it
		elseif id == GRASS or id == MEADOW then
			turf[c] = true
			turfs = turfs + 1
			if id == MEADOW then
				lush = lush + 1
			end
			local n = Lawn.steps(b, x, y, z)
			if n > 0 then
				one[c] = true
				ones = ones + 1
			end
			if n > 1 then
				two[c] = true
				twos = twos + 1
			end
		elseif BARE[id] then
			bares = bares + 1
		end
	end
	local name = "grass"
	if lush >= 2 then
		name = "meadow"
	end
	if ones > 0 then
		Lawn.patch(b, name, "bank", i, j, z + 1, STEP_H, one, 63)
	end
	if twos > 0 then
		Lawn.patch(b, name, "bank", i, j, z + 1 + STEP_H, STEP2_H, two, 64)
	end
	if turfs > 0 and bares > 0 and turfs + bares == 4 then
		Lawn.patch(b, name, "fringe", i, j, z + 1, 0, turf, 65)
	end
end

-- Where the line crosses the side of square (i, j) from corner c to the
-- next, 0..1 the way x or y goes: the same from the square across it.
function Lawn.cross(i, j, c, salt)
	local x = i
	local y = j
	local along = 0
	if c == 1 then
		x = i + 1
		along = 1
	elseif c == 2 then
		y = j + 1
	elseif c == 3 then
		along = 1
	end
	return 0.4 + Woods.any(x + along * 0.37, y, salt) * 0.2
end

-- Cover square (i, j) where `on` (by corner) with ground at z, raised by
-- `h` with a face of `side` round it; or lying on the ground if h is 0, with
-- `side` flat round it, reaching out over what's there.
function Lawn.patch(b, name, side, i, j, z, h, on, salt)
	local n = 0
	for c = 0, 3 do
		if on[c] then
			n = n + 1
		end
	end
	if n == 4 then
		if h > 0 then
			Lawn.tri(b, name, i, j, z + h, 0, 0, 1, 0, 1, 1)
			Lawn.tri(b, name, i, j, z + h, 0, 0, 1, 1, 0, 1)
		end
		return
	end
	local inner = -0.06 -- how far the top's edge is out from the line
	local outer = 0.14 -- and the foot of its face
	local bulge = 0.13 -- how much a corner rounds out
	local top = z + h
	local foot = z
	if h == 0 then
		inner = 0.14
		outer = 0.5
		bulge = 0.2
		top = z + SKIN
		foot = z + SKIN
	end
	for c = 0, 3 do
		local c1 = (c + 1) % 4
		local c2 = (c + 2) % 4
		local c3 = (c + 3) % 4
		if on[c] and not on[c1] then
			-- the line leaves by the side after c, and comes back in by the
			-- side before the first corner that's on again, going round
			local back = c3
			local first = c
			if on[c2] then
				-- one corner off, or this one and the one across from it on
				if on[c3] then
					back = c1
					first = c2
				end
			elseif on[c3] then
				back = c2
				first = c3
			end
			Lawn.edge(b, name, side, i, j, c, back, first, top, foot, inner, outer, bulge, salt)
		end
	end
end

-- One line across a square: out over side `s` (from corner s), back in over
-- side `r`, whose far corner is `e`; the ground's inside it.
function Lawn.edge(b, name, side, i, j, s, r, e, top, foot, inner, outer, bulge, salt)
	local sx = Lawn.corner_x(s)
	local sy = Lawn.corner_y(s)
	local ex = Lawn.corner_x(e)
	local ey = Lawn.corner_y(e)
	-- the way out along each side, from the corner that's on
	local s1 = (s + 1) % 4
	local ax = Lawn.corner_x(s1) - sx
	local ay = Lawn.corner_y(s1) - sy
	local bx = Lawn.corner_x(r) - ex
	local by = Lawn.corner_y(r) - ey
	local ta = Lawn.cross(i, j, s, salt)
	if ax + ay < 0 then
		ta = 1 - ta
	end
	local tb = Lawn.cross(i, j, r, salt)
	if bx + by < 0 then
		tb = 1 - tb
	end
	-- the middle of the line: rounded out about one corner on, in about one
	-- off, wandering a little between two
	local px = sx + ax * ta
	local py = sy + ay * ta
	local qx = ex + bx * tb
	local qy = ey + by * tb
	local nx = qy - py
	local ny = px - qx
	local l = sqrt(nx * nx + ny * ny)
	nx = nx / l
	ny = ny / l
	local by_how = bulge
	local corners = 1
	if s ~= e then
		by_how = (Woods.any(i, j, salt + 7) - 0.5) * 0.16
		corners = 2
		if (s + 2) % 4 == e then
			by_how = -bulge * 0.8
			corners = 3
		end
	end
	local mx = (px + qx) / 2 + nx * by_how
	local my = (py + qy) / 2 + ny * by_how

	-- the ground inside
	local ix = px + ax * inner
	local iy = py + ay * inner
	local jx = qx + bx * inner
	local jy = qy + by * inner
	local kx = mx + nx * inner
	local ky = my + ny * inner
	if corners == 3 then
		-- fanned from the corner across from the one that's off
		local o = (s + 3) % 4
		local ox = Lawn.corner_x(o)
		local oy = Lawn.corner_y(o)
		Lawn.tri(b, name, i, j, top, ox, oy, sx, sy, ix, iy)
		Lawn.tri(b, name, i, j, top, ox, oy, ix, iy, kx, ky)
		Lawn.tri(b, name, i, j, top, ox, oy, kx, ky, jx, jy)
		Lawn.tri(b, name, i, j, top, ox, oy, jx, jy, ex, ey)
	else
		Lawn.tri(b, name, i, j, top, sx, sy, ix, iy, kx, ky)
		Lawn.tri(b, name, i, j, top, sx, sy, kx, ky, jx, jy)
		if corners == 2 then
			Lawn.tri(b, name, i, j, top, sx, sy, jx, jy, ex, ey)
		end
	end

	-- and its side, in two
	local t1 = Lawn.point(b, i + ix, j + iy, top)
	local t2 = Lawn.point(b, i + kx, j + ky, top)
	local t3 = Lawn.point(b, i + jx, j + jy, top)
	local f1 = Lawn.point(b, i + px + ax * outer, j + py + ay * outer, foot)
	local f2 = Lawn.point(b, i + mx + nx * outer, j + my + ny * outer, foot)
	local f3 = Lawn.point(b, i + qx + bx * outer, j + qy + by * outer, foot)
	Lawn.quad(b, side, f1, f2, t2, t1, 0, 0.5, 0, 1)
	Lawn.quad(b, side, f2, f3, t3, t2, 0.5, 1, 0, 1)
end
