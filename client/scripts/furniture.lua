-- furniture — what's been built, what's being built, and where the next
-- thing would go.
--
-- The universe (Sosh.Sim) owns all of it. A piece of furniture fills its
-- footprint with FURNITURE cells in the block world (solid, not drawn as
-- tiles) and is drawn here as its model. Things are made from recipes now
-- (recipes.lua, the book, the stations); blueprints laid out before that
-- (`sites`) still stand, their footprint SCAFFOLD cells drawn as
-- scaffolding, until someone breaks them for what was put in.
--
-- Footprints run from the origin cell along +x (width), +y (depth) and +z,
-- turned `rot` quarter turns counter-clockwise about the origin cell, as on
-- the server; models are drawn the same way, so rz = rot * 90 degrees.
--
-- Furniture and blueprints can stand on an airship (`on`, its id): their
-- cells are in its frame, and their entities follow it every frame.
--
-- Lifted furniture rides over whoever carries it: one carrier's head, or
-- the middle of two, lying along the line between them.
--
-- On the web only transforms sync after the frame an entity was made in, so
-- entities are moved and parked (z = -1000), never retextured.
--
-- Doors: a `door`'s cells are solid on the server (nothing's built in
-- them) but walked through here (Furn.passable), and it swings open while
-- anyone's near. A `hyperdoor` leads into a pocket room of its own; walking
-- into it, or clicking it, goes through (tools.lua, `door_action`), as
-- does the room's way out (`hyperexit`). A `bed` is lain on, and SEATS (and
-- rocks) sat on (tools.lua, avatar.lua).

Furn = {}

SITE_LABEL_DIST = 12
SIGN_LABEL_DIST = 6 -- tiles: signs this close show what they say
SIGN_TEXT_MAX = 60
GHOST_MAX = 4
BED_TOP = 0.55 -- the mattress's top, over the bed's cell
DOOR_NEAR = 1.6 -- tiles: a door this near anyone stands open
DOOR_SWING = 8 -- rate a door swings, per second
-- kinds that are sat on, and how high their seats are
SEATS = { stool = 0.5625, chair = 0.625, sofa = 0.5625 }
-- kinds whose model isn't named after them
FURN_MODELS = { frog = "aquarium", portrait = "painting" }
-- kinds that are gone through rather than opened
PORTALS = { hyperdoor = true, hyperexit = true }

function Furn.init()
	if Furn.pieces ~= nil then
		for id, f in pairs(Furn.pieces) do
			f.ent:kill()
			Paint.gone(f)
		end
	end
	if Furn.sites ~= nil then
		for id, s in pairs(Furn.sites) do
			Furn.kill_site(s)
		end
	end
	-- furniture by id: {id, kind, origin, rot, lifted, carriers, helpers, slots, ent}
	Furn.pieces = {}
	-- blueprints by id: {id, kind, origin, rot, have, need, ents}
	Furn.sites = {}
	-- cell key -> furniture id / site id
	Furn.cells = {}
	Furn.site_cells = {}
	-- helper id -> furniture id they hold
	Furn.helper_holds = {}
	if Furn.kinds == nil then
		Furn.kinds = {}
		Furn.order = {}
		Furn.items = {}
	end
	if Furn.ghosts == nil then
		Furn.ghosts = {}
	end
end

-- What there is (the join reply's `catalog`): furniture kinds, those with
-- a recipe in order, and items; its recipe steps go to recipes.lua.
function Furn.set_catalog(c)
	if c == nil then
		return
	end
	Recipes.set_catalog(c)
	Furn.kinds = {}
	Furn.order = {}
	for i = 1, #c.kinds do
		local k = c.kinds[i]
		Furn.kinds[k.name] = k
		if #k.recipe > 0 then
			table.insert(Furn.order, k.name)
		end
	end
	Furn.items = {}
	for i = 1, #c.items do
		local it = c.items[i]
		Furn.items[it.name] = it
	end
end

-- What `item` is (the catalog's entry): a sign is `sign:<pin id>`, one of
-- a kind, but placed as any sign is; a painting with a picture is
-- `painting:<its id>`, one that shows somebody live `portrait:<their id>`; a bag of marbles `marbles:<n>`.
function Furn.item(item)
	if item == nil then
		return nil
	end
	local base = item:match("^(%a+):%d+$") or item
	return Furn.items[base]
end

function Furn.kind(name)
	return Furn.kinds[name]
end

-- The cells of something `size` ({w, d, h}) at `origin`, turned `rot`.
function Furn.cells_of(origin, size, rot)
	local out = {}
	local r = rot % 4
	for k = 0, size[3] - 1 do
		for j = 0, size[2] - 1 do
			for i = 0, size[1] - 1 do
				local dx = i
				local dy = j
				if r == 1 then
					dx = -j
					dy = i
				elseif r == 2 then
					dx = -i
					dy = -j
				elseif r == 3 then
					dx = j
					dy = -i
				end
				local c = { origin[1] + dx, origin[2] + dy, origin[3] + k }
				table.insert(out, c)
			end
		end
	end
	return out
end

function Furn.rz(rot)
	return (rot % 4) * math.pi / 2
end

-- A cell's key in the world (`on` nil), or on ship `on`.
function Furn.key(on, x, y, z)
	local k = Blocks.key(x, y, z)
	if on == nil then
		return k
	end
	return "s" .. tostring(on) .. ":" .. k
end

-- The furniture id in a cell of the world or of ship `on`, or nil.
function Furn.at(on, x, y, z)
	return Furn.cells[Furn.key(on, x, y, z)]
end

function Furn.site_at(on, x, y, z)
	return Furn.site_cells[Furn.key(on, x, y, z)]
end

-- Walked through, though its cells are solid: a door's.
function Furn.passable(on, x, y, z)
	local id = Furn.cells[Furn.key(on, x, y, z)]
	if id == nil then
		return false
	end
	local f = Furn.pieces[id]
	return f ~= nil and f.kind == "door"
end

-- The furniture under feet at world (x, y, z) standing in frame `on`, or
-- nil.
function Furn.under(on, x, y, z)
	local s = Ships.get(on)
	if s ~= nil then
		x, y, z = Ships.to_local(s, x, y, z)
	else
		on = nil
	end
	local cx = Blocks.cell(x)
	local cy = Blocks.cell(y)
	local cz = flr(z + 0.01) - 1
	local id = Furn.at(on, cx, cy, cz)
	if id == nil then
		return nil
	end
	return Furn.pieces[id]
end

-- A frame from the wire: 0 is the world (nil here).
function Furn.frame(on)
	if on == nil or on == 0 then
		return nil
	end
	return on
end

-- Put entity `e` at cell `c` of frame `on`, turned `rot` quarter turns in
-- it; parked out of sight if that ship isn't here.
function Furn.put(e, on, c, rot)
	local x, y, z, h = Ships.frame_pos(on, c[1], c[2], c[3])
	if x == nil then
		e.z = -1000
		return
	end
	e.x = x
	e.y = y
	e.z = z + DRAW_DZ
	e.rz = Furn.rz(rot) + h
end

function Furn.unmap(f)
	if f.mapped == nil then
		return
	end
	for i = 1, #f.mapped do
		local k = f.mapped[i]
		if Furn.cells[k] == f.id then
			Furn.cells[k] = nil
		end
	end
	f.mapped = nil
end

-- A `furniture` event or snapshot entry.
function Furn.set(p)
	local f = Furn.pieces[p.id]
	if f ~= nil then
		Furn.unmap(f)
		if f.kind ~= p.kind then
			f.ent:kill()
			f.ent = nil
		end
	else
		f = {}
		f.id = p.id
	end
	f.kind = p.kind
	f.on = Furn.frame(p.on)
	f.origin = p.origin
	f.rot = p.rot
	f.lifted = p.lifted
	f.carriers = p.carriers or {}
	f.helpers = p.helpers or {}
	f.slots = p.slots or {}
	-- a sign: what it says, {author, body, server} or {removed = true}
	f.sign = p.sign
	-- a painting: its picture, {key, w, h, animated}; nil while it's blank
	f.picture = p.picture
	-- or whose window it is (their handle), a portrait
	f.live = p.live
	-- a bag of marbles: how many
	f.marbles = p.marbles
	if f.ent == nil then
		local model = FURN_MODELS[p.kind] or p.kind
		local ent = make(model, 0, 0, -1000, 1)
		f.ent = ent
	end
	Furn.pieces[p.id] = f

	-- which helpers have hold of it now
	for hid, fid in pairs(Furn.helper_holds) do
		if fid == f.id then
			Furn.helper_holds[hid] = nil
		end
	end
	for i = 1, #f.helpers do
		Furn.helper_holds[f.helpers[i]] = f.id
	end

	if not f.lifted then
		local k = Furn.kinds[f.kind]
		local size = { 1, 1, 1 }
		if k ~= nil then
			size = k.size
		end
		local cs = Furn.cells_of(f.origin, size, f.rot)
		f.mapped = {}
		for i = 1, #cs do
			local key = Furn.key(f.on, cs[i][1], cs[i][2], cs[i][3])
			Furn.cells[key] = f.id
			table.insert(f.mapped, key)
		end
		Furn.put(f.ent, f.on, f.origin, f.rot)
	end
end

function Furn.gone(id)
	local f = Furn.pieces[id]
	if f == nil then
		return
	end
	Furn.unmap(f)
	f.ent:kill()
	Paint.gone(f)
	Furn.pieces[id] = nil
	for hid, fid in pairs(Furn.helper_holds) do
		if fid == id then
			Furn.helper_holds[hid] = nil
		end
	end
	if Bag.box == id then
		Bag.box = nil
	end
end

-- A blueprint: scaffolding in each cell.
function Furn.set_site(p)
	local old = Furn.sites[p.id]
	if old ~= nil then
		Furn.kill_site(old)
	end
	local s = {}
	s.id = p.id
	s.kind = p.kind
	s.on = Furn.frame(p.on)
	s.origin = p.origin
	s.rot = p.rot
	s.have = p.have or {}
	s.need = p.need or {}
	s.ents = {}
	s.mapped = {}
	local k = Furn.kinds[s.kind]
	local size = { 1, 1, 1 }
	if k ~= nil then
		size = k.size
	end
	local cs = Furn.cells_of(s.origin, size, s.rot)
	s.cs = cs
	for i = 1, #cs do
		local c = cs[i]
		local ent = make("scaffold", 0, 0, -1000, 1)
		Furn.put(ent, s.on, c, 0)
		table.insert(s.ents, ent)
		local key = Furn.key(s.on, c[1], c[2], c[3])
		Furn.site_cells[key] = s.id
		table.insert(s.mapped, key)
	end
	s.top = cs[#cs]
	Furn.sites[p.id] = s
end

function Furn.kill_site(s)
	for i = 1, #s.ents do
		s.ents[i]:kill()
	end
	for i = 1, #s.mapped do
		if Furn.site_cells[s.mapped[i]] == s.id then
			Furn.site_cells[s.mapped[i]] = nil
		end
	end
end

function Furn.site_gone(id)
	local s = Furn.sites[id]
	if s ~= nil then
		Furn.kill_site(s)
		Furn.sites[id] = nil
	end
end

-- Everything at once, from the join reply.
function Furn.sync(pieces, sites)
	Furn.init()
	for i = 1, #pieces do
		Furn.set(pieces[i])
	end
	for i = 1, #sites do
		Furn.set_site(sites[i])
	end
end

-- How many of `item` a site has, out of how many it needs.
function Furn.site_has(s, item)
	for i = 1, #s.have do
		if s.have[i][1] == item then
			return s.have[i][2]
		end
	end
	return 0
end

-- "wood 2/4 stone 0/1"
function Furn.site_progress(s)
	local out = ""
	for i = 1, #s.need do
		local n = s.need[i]
		local part = n[1] .. " " .. tostring(Furn.site_has(s, n[1])) .. "/" .. tostring(n[2])
		if out == "" then
			out = part
		else
			out = out .. "  " .. part
		end
	end
	return out
end

-- "wood 4, stone 1"
function Furn.recipe_text(name)
	local k = Furn.kinds[name]
	if k == nil then
		return ""
	end
	local out = ""
	for i = 1, #k.recipe do
		local part = k.recipe[i][1] .. " " .. tostring(k.recipe[i][2])
		if out == "" then
			out = part
		else
			out = out .. ", " .. part
		end
	end
	return out
end

-- Lifted pieces ride over their carriers, and whatever's on a ship goes
-- where it goes; call after the avatars pose.
function Furn.update()
	for id, f in pairs(Furn.pieces) do
		if f.lifted then
			Furn.carry(f)
		elseif f.kind == "door" then
			Furn.swing(f)
		elseif f.on ~= nil or Paint.is(f.kind) then
			Furn.put(f.ent, f.on, f.origin, f.rot)
		end
		if Paint.is(f.kind) then
			Paint.place(f)
		end
	end
	for id, s in pairs(Furn.sites) do
		if s.on ~= nil then
			for i = 1, #s.ents do
				-- hoisted: indexed userdata can't be passed on directly (SILT-BUGS.md #11)
				local e = s.ents[i]
				Furn.put(e, s.on, s.cs[i], 0)
			end
		end
	end
end

-- A door: open (a quarter turn) while anyone stands near it.
function Furn.swing(f)
	Furn.put(f.ent, f.on, f.origin, f.rot)
	local e = f.ent
	if e.z < -100 then
		return
	end
	local me = APP.me
	local near = me ~= nil and Furn.near(me, e)
	if not near then
		for i = 1, #APP.order do
			local av = APP.players[APP.order[i]]
			if Furn.near(av, e) then
				near = true
			end
		end
	end
	local want = 0
	if near then
		want = 1
	end
	f.open = f.open or 0
	f.open = f.open + (want - f.open) * U.rate(DOOR_SWING, U.dt)
	e.rz = e.rz + f.open * math.pi / 2
end

-- Is avatar `av` near enough entity `e` to open it?
function Furn.near(av, e)
	local dx = av.x - e.x
	local dy = av.y - e.y
	return dx * dx + dy * dy < DOOR_NEAR * DOOR_NEAR and math.abs(av.z - e.z) < 2
end

function Furn.carry(f)
	local sx = 0
	local sy = 0
	local sz = 0
	local n = 0
	local first = nil
	local last = nil
	for i = 1, #f.carriers + #f.helpers do
		local av = nil
		if i <= #f.carriers then
			av = avatar_of(f.carriers[i])
		else
			av = Helpers.avatar(f.helpers[i - #f.carriers])
		end
		if av ~= nil and av.hold ~= nil then
			local h = av.hold
			sx = sx + h[1]
			sy = sy + h[2]
			sz = sz + h[3]
			n = n + 1
			if first == nil then
				first = h
			end
			last = h
		end
	end
	local e = f.ent
	if n == 0 then
		e.z = -1000
		return
	end
	local cx = sx / n
	local cy = sy / n
	local heading = first[4]
	if n >= 2 then
		heading = U.atan2(last[2] - first[2], last[1] - first[1])
	end
	-- the model's origin is its first cell, off its middle
	local k = Furn.kinds[f.kind]
	local ox = 0
	local oy = 0
	if k ~= nil then
		ox = -(k.size[1] - 1) / 2
		oy = -(k.size[2] - 1) / 2
	end
	local c = cos(heading)
	local s = sin(heading)
	e.x = cx + ox * c - oy * s
	e.y = cy + ox * s + oy * c
	e.z = sz / n + DRAW_DZ
	e.rz = heading
end

-- How tall a piece is, for the name tag over whoever carries it.
function Furn.height(id)
	local f = Furn.pieces[id]
	if f == nil then
		return 0
	end
	local k = Furn.kinds[f.kind]
	if k == nil then
		return 1
	end
	return k.size[3]
end

-- The green outline of where something `size` big would go (cells of the
-- world, or of ship `on`), or nothing (cells nil).
function Furn.show_ghost(cells, on)
	local n = 0
	if cells ~= nil then
		n = #cells
	end
	if n > GHOST_MAX then
		n = GHOST_MAX
	end
	while #Furn.ghosts < n do
		local ent = make("ghost", 0, 0, -1000, 1)
		table.insert(Furn.ghosts, ent)
	end
	for i = 1, #Furn.ghosts do
		local g = Furn.ghosts[i]
		if i <= n then
			Furn.put(g, on, cells[i], 0)
			if g.z > -1000 then
				-- Furn.put has it down with the blocks: only the hair over the ground
				g.z = g.z + OUTLINE_DZ - DRAW_DZ
			end
		else
			g.z = -1000
		end
	end
end

-- Labels over signs nearby (the message pinned to each) and bags of
-- marbles (how many). {p, text, col} each.
function Furn.sign_labels(me)
	local out = {}
	if me == nil then
		return out
	end
	for id, f in pairs(Furn.pieces) do
		if (f.sign ~= nil or f.marbles ~= nil or f.live ~= nil) and not f.lifted then
			local o = f.origin
			local tx, ty, tz = Ships.frame_pos(f.on, o[1], o[2], o[3])
			if tx ~= nil then
				local dx = tx - me.x
				local dy = ty - me.y
				if dx * dx + dy * dy < SIGN_LABEL_DIST * SIGN_LABEL_DIST then
					local p = UI.project(tx, ty, tz + 1.2)
					if p ~= nil then
						local l = {}
						l.p = p
						if f.live ~= nil then
							l.text = f.live
						elseif f.marbles ~= nil then
							l.text = tostring(f.marbles) .. " marbles"
						else
							l.text = Furn.sign_text(f.sign)
						end
						l.col = C_TEXT
						table.insert(out, l)
					end
				end
			end
		end
	end
	return out
end

function Furn.sign_text(s)
	if s.removed then
		return "(this message was removed)"
	end
	local t = (s.author or "?") .. ": " .. (s.body or "")
	if #t > SIGN_TEXT_MAX then
		t = t:sub(1, SIGN_TEXT_MAX - 3) .. "..."
	end
	return t
end

-- Labels over old blueprints nearby: they can only be broken now. {p,
-- text} each.
function Furn.site_labels(me)
	local out = {}
	if me == nil then
		return out
	end
	for id, s in pairs(Furn.sites) do
		local t = s.top
		local tx, ty, tz = Ships.frame_pos(s.on, t[1], t[2], t[3])
		if tx == nil then
			tx = 10000
			ty = 0
			tz = 0
		end
		local dx = tx - me.x
		local dy = ty - me.y
		if dx * dx + dy * dy < SITE_LABEL_DIST * SITE_LABEL_DIST then
			local p = UI.project(tx, ty, tz + 1.3)
			if p ~= nil then
				local l = {}
				l.p = p
				l.text = "old " .. s.kind .. " blueprint: click to break it"
				table.insert(out, l)
			end
		end
	end
	return out
end
