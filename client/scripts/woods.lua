-- woods — trees, bushes, logs, rocks, mushrooms and sails: blocks that
-- aren't cubes.
--
-- They're blocks like any other to the server and to Blocks.solid, but each
-- is drawn as a model here instead of a tile (Blocks.set hands them over
-- with Woods.touch). In the wilderness there are thousands, so only those
-- the mist doesn't hide have entities: a chunk of them is looked over each
-- frame, nearest chunks round us in turn.
--
-- A tree is a column of trunk blocks whose top block says what kind it is
-- (terrain.rs, `CROWNS`). It's drawn whole: a root, an eight-sided trunk
-- stretched to its height, and a crown, which takes up no cells. A crown
-- over us, or between us and the camera, shrinks to a tuft, so the canopy
-- is thick everywhere but where we're looking.
--
-- Sails hang in upright sheets. One with nothing over it and nothing beside
-- it on one side has that corner cut away, so a stair of them is a triangle
-- with a taut edge (Woods.sail).
--
-- On the web only an entity's place, turn and `scale` follow it after the
-- frame it was made in, so a trunk's `size` is set as it's made.

Woods = {}

LEAVES = 15
TREE_LO = 16 -- a trunk block, then the tops: oak, pine, birch
TREE_HI = 19
LOG_X = 20
LOG_Y = 21
SHROOM_LO = 22
SHROOM_HI = 26
SAIL = 27
ROCK = 28
TOP_LO = 29 -- and the islands' own tops: cherry, maple, toadstool
TOP_HI = 31
TREE_KINDS = {}
TREE_KINDS[17] = "oak"
TREE_KINDS[18] = "pine"
TREE_KINDS[19] = "birch"
TREE_KINDS[29] = "cherry"
TREE_KINDS[30] = "maple"
TREE_KINDS[31] = "toadstool"
ROCK_TOP = 0.55 -- where you sit on one, over its cell's base

WOODS_NEAR = 20 -- tiles: drawn this near, in the wilderness
WOODS_FAR = 23 -- and dropped past this
WOODS_WORK = 160 -- changed cells worked out a frame, at most
CROWN_CLEAR = 6.5 -- crowns this near us are out of the way, in the wilderness
CROWN_CLEAR_HOME = 2.4 -- and on the islands, where they're further apart
CROWN_LINE = 2.6 -- and those this near the line to the camera
CROWN_TUFT = 0.22 -- what's left of one
CROWN_TUFT_HOME = 0.5 -- and on the islands
CROWN_EASE = 5

function Woods.reset()
	if Woods.live ~= nil then
		for k, p in pairs(Woods.live) do
			Woods.drop(p)
		end
	end
	Woods.live = {} -- those with entities, by key
	Woods.by = {} -- all of them, by chunk column, by key
	Woods.todo = {} -- cells changed, to be looked at
	Woods.queued = {}
	Woods.turn = 0
end

function Woods.is_tree(id)
	return (id >= TREE_LO and id <= TREE_HI) or (id >= TOP_LO and id <= TOP_HI)
end

function Woods.is_shroom(id)
	return id >= SHROOM_LO and id <= SHROOM_HI
end

function Woods.owns(id)
	return id >= LEAVES and id <= TOP_HI
end

-- Cell (x, y, z) went from `was` to `id`.
function Woods.touch(x, y, z, id, was)
	-- (keys hoisted: a call in the first argument miscompiles, SILT-BUGS.md #1)
	if Woods.is_tree(id) or Woods.is_tree(was) then
		local tk = "t" .. tostring(x) .. "," .. tostring(y)
		Woods.queue(tk, x, y, nil)
	end
	local k = Blocks.key(x, y, z)
	Woods.queue(k, x, y, z)
	if id == SAIL or was == SAIL then
		-- its neighbours may be cut differently now
		for d = -1, 1, 2 do
			Woods.queue_sail(x + d, y, z)
			Woods.queue_sail(x, y + d, z)
			Woods.queue_sail(x, y, z + d)
		end
	end
end

function Woods.queue_sail(x, y, z)
	if Blocks.get(x, y, z) == SAIL then
		local k = Blocks.key(x, y, z)
		Woods.queue(k, x, y, z)
	end
end

function Woods.queue(k, x, y, z)
	if Woods.queued[k] then
		return
	end
	Woods.queued[k] = true
	local c = {}
	c.k = k
	c.x = x
	c.y = y
	c.z = z
	table.insert(Woods.todo, c)
end

function Woods.column(x, y)
	return tostring(flr(x / CHUNK)) .. "," .. tostring(flr(y / CHUNK))
end

-- Look again at a cell (or a tree's column, no z): what's there now.
function Woods.look(c)
	Woods.queued[c.k] = nil
	local ck = Woods.column(c.x, c.y)
	local by = Woods.by[ck]
	if by == nil then
		by = {}
		Woods.by[ck] = by
	end
	if c.z ~= nil then
		local p = Woods.thing_at(c.x, c.y, c.z)
		Woods.keep(by, c.k, p)
		return
	end
	-- every tree up this column: there may be an island over another
	local n = 0
	local base = nil
	local low = 0
	local high = CHUNK - 1
	if not Wild.on then
		low = -CHUNK * 2
		high = CHUNK * 2 - 1
	end
	for z = low, high do
		local id = Blocks.get(c.x, c.y, z)
		if Woods.is_tree(id) then
			if base == nil then
				base = z
			end
			local over = Blocks.get(c.x, c.y, z + 1)
			if id ~= TREE_LO or not Woods.is_tree(over) then
				n = n + 1
				local p = Woods.tree_at(c.x, c.y, base, z, id)
				local tk = c.k .. ":" .. tostring(n)
				Woods.keep(by, tk, p)
				base = nil
			end
		end
	end
	-- and those that were there and aren't
	n = n + 1
	local gone = c.k .. ":" .. tostring(n)
	while by[gone] ~= nil do
		Woods.keep(by, gone, nil)
		n = n + 1
		gone = c.k .. ":" .. tostring(n)
	end
end

-- What's known by `k` in this chunk column is `p` now (or nothing).
function Woods.keep(by, k, p)
	local old = by[k]
	if old ~= nil then
		Woods.drop(old)
		by[k] = nil
	end
	if p == nil then
		return
	end
	p.k = k
	by[k] = p
	if Woods.in_range(p, WOODS_NEAR) then
		Woods.show(p)
	end
end

function Woods.tree_at(x, y, base, top, kind)
	local p = {}
	p.x = x
	p.y = y
	p.z = base
	p.h = top - base + 1
	p.tree = TREE_KINDS[kind] or "oak"
	p.rz = Woods.any(x, y, 1) * math.pi * 2
	p.big = 0.88 + Woods.any(x, y, 2) * 0.3
	return p
end

function Woods.thing_at(x, y, z)
	local id = Blocks.get(x, y, z)
	if not Woods.owns(id) or Woods.is_tree(id) then
		return nil
	end
	local p = {}
	p.x = x
	p.y = y
	p.z = z
	local model, rz = Woods.model(id, nil, x, y, z)
	p.model = model
	p.rz = rz
	p.big = 1
	if id == LEAVES then
		p.big = 0.9 + Woods.any(x, y, 3) * 0.25
	end
	return p
end

-- The model a block of these is drawn with, and how it's turned: in the
-- world, or on `ship`, in its frame.
function Woods.model(id, ship, x, y, z)
	if id == SAIL then
		local m, r = Woods.sail(ship, x, y, z)
		return m, r
	end
	if id == LOG_X then
		return "log", 0
	end
	if id == LOG_Y then
		return "log", math.pi / 2
	end
	local rz = Woods.any(x, y, 1) * math.pi * 2
	if id == LEAVES then
		return "bush", rz
	end
	return BLOCK_NAMES[id], rz
end

-- A sheet of canvas: along x, or along y if that's how it's joined up.
function Woods.sail(ship, x, y, z)
	local l = Blocks.get_in(ship, x - 1, y, z) ~= 0
	local r = Blocks.get_in(ship, x + 1, y, z) ~= 0
	local rz = 0
	if not l and not r then
		l = Blocks.get_in(ship, x, y - 1, z) ~= 0
		r = Blocks.get_in(ship, x, y + 1, z) ~= 0
		if l or r then
			rz = math.pi / 2
		end
	end
	local up = Blocks.get_in(ship, x, y, z + 1) ~= 0
	if up or (l and r) then
		return "sail", rz
	end
	if l then
		return "sail_cut", rz
	end
	if r then
		return "sail_cut", rz + math.pi
	end
	return "sail_peak", rz
end

-- 0..1, always the same for the same place: how things there are turned.
function Woods.any(x, y, salt)
	local v = sin(x * 12.9898 + y * 78.233 + salt * 37.719) * 43758.5453
	return v - flr(v)
end

function Woods.in_range(p, r)
	if not Wild.on then
		return true
	end
	local me = APP.me
	if me == nil then
		return false
	end
	local dx = p.x - me.x
	local dy = p.y - me.y
	return dx * dx + dy * dy <= r * r
end

function Woods.show(p)
	if p.ents ~= nil then
		return
	end
	local z = p.z + DRAW_DZ
	p.ents = {}
	if p.tree == nil then
		local e = make(p.model, p.x, p.y, z, p.big)
		e.rz = p.rz
		p.ents[1] = e
	else
		local root = make("root_" .. p.tree, p.x, p.y, z, 1)
		root.rz = p.rz
		p.ents[1] = root
		local trunk = make("trunk_" .. p.tree, p.x, p.y, z, 1)
		local size = { 1, 1, p.h }
		trunk.size = size
		trunk.rz = p.rz
		p.ents[2] = trunk
		p.open = Woods.crown_open(p)
		local crown = make("crown_" .. p.tree, p.x, p.y, z + p.h, p.big * p.open)
		crown.rz = p.rz
		p.ents[3] = crown
		p.crown = crown
	end
	Woods.live[p.k] = p
end

function Woods.drop(p)
	if p.ents ~= nil then
		for i = 1, #p.ents do
			p.ents[i]:kill()
		end
	end
	p.ents = nil
	p.crown = nil
	if p.k ~= nil then
		Woods.live[p.k] = nil
	end
end

-- How big a crown should be: whole, or a tuft if it's in the way.
function Woods.crown_open(p)
	local me = APP.me
	if me == nil then
		return 1
	end
	local dx = p.x - me.x
	local dy = p.y - me.y
	local near = CROWN_CLEAR_HOME
	local line = 1.7
	local tuft = CROWN_TUFT_HOME
	if Wild.on then
		near = CROWN_CLEAR
		line = CROWN_LINE
		tuft = CROWN_TUFT
	end
	if dx * dx + dy * dy < near * near then
		return tuft
	end
	-- near the line from us to the camera, over the ground
	local cx = CAM.x - me.x
	local cy = CAM.y - me.y
	local l2 = cx * cx + cy * cy
	if l2 > 0.01 then
		local t = U.clamp((dx * cx + dy * cy) / l2, 0, 1.2)
		local ox = dx - cx * t
		local oy = dy - cy * t
		if ox * ox + oy * oy < line * line then
			return tuft
		end
	end
	return 1
end

function Woods.ease_crown(p, dt)
	if p.crown == nil then
		return
	end
	local want = Woods.crown_open(p)
	if math.abs(want - p.open) > 0.01 then
		p.open = p.open + (want - p.open) * U.rate(CROWN_EASE, dt)
		p.crown.scale = p.open * p.big
	end
end

function Woods.update(dt)
	local n = #Woods.todo
	if n > WOODS_WORK then
		n = WOODS_WORK
	end
	while n > 0 do
		local c = table.remove(Woods.todo)
		Woods.look(c)
		n = n - 1
	end
	if APP.me == nil then
		return
	end
	if not Wild.on then
		for k, p in pairs(Woods.live) do
			Woods.ease_crown(p, dt)
		end
		return
	end
	-- a chunk column a frame, of the twenty-five round us
	local cx = flr((APP.me.x + 0.5) / CHUNK)
	local cy = flr((APP.me.y + 0.5) / CHUNK)
	local ox = Woods.turn % 5 - 2
	local oy = flr(Woods.turn / 5) - 2
	Woods.turn = (Woods.turn + 1) % 25
	local by = Woods.by[tostring(cx + ox) .. "," .. tostring(cy + oy)]
	if by ~= nil then
		for k, p in pairs(by) do
			if p.ents == nil and Woods.in_range(p, WOODS_NEAR) then
				Woods.show(p)
			end
		end
	end
	local far = {}
	for k, p in pairs(Woods.live) do
		Woods.ease_crown(p, dt)
		if not Woods.in_range(p, WOODS_FAR) then
			table.insert(far, p)
		end
	end
	for i = 1, #far do
		Woods.drop(far[i])
	end
end
