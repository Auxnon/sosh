-- paint — paintings: a canvas that shows one picture, for good.
--
-- A `painting` is furniture (furniture.lua) made blank at the bench. Clicking
-- a blank one in reach opens the picker: our pictures (Sosh.Media.shelf),
-- or a new one from the page or app around the game. What's picked stays
-- till it's broken for its parts. It stands on a little easel
-- (assets/painting.glb), or hangs flat where there's a wall behind it.
--
-- The game can't open a picture itself, so the server sends it small, in at
-- most 64 colours, a letter a pixel (`picture` on user:<id>:
-- server/native/universe/src/picture.rs). It's painted into a texture a
-- few rows a frame, and hung on a mesh its shape. Textures come from a small
-- pool and go back when nobody's near the picture. A moving picture has all
-- its frames in one texture and a mesh for each; only the one showing is in
-- place, the others parked out of sight, so nothing's uploaded as it plays
-- (and on the web only an entity's place follows once it's made).
--
-- A `portrait` is the same canvas made somebody's window instead: it shows
-- them, live, to whoever's in a call with them (calls.lua). Their frames
-- come from the call's own page on this device, never the server, so anyone
-- who isn't in the call sees a blank canvas with their name.

Paint = {}

PAINT_NEAR = 26 -- tiles: pictures this close are fetched and shown
PAINT_STILLS = 14 -- textures in the pool, for still and for moving pictures
PAINT_MOVING = 5
PAINT_CELL = 64 -- a frame's place in its texture
PAINT_COLS = 4
PAINT_ROWS = 3
PAINT_RUNS = 500 -- strips of colour painted a frame
PAINT_SCALE = 4 -- meshes are made this much too big: corners go by 1/16
PAINT_SIDE = 0.94 -- a picture's longer side, in tiles
PAINT_EDGE = 0.045 -- its frame
PAINT_EASEL_Z = 0.44 -- the easel's ledge
-- how far back a picture leans on it (radians, 11 degrees), as its front legs
-- do: 4 in 21 (gen_assets.py). On a wall it hangs straight
PAINT_LEAN = 0.188
PAINT_RETRY = 20 -- seconds before asking again for one that didn't come
PAINT_LETTERS = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-_"
C_PAINT_FRAME = "8A5A3C"

-- pictures by key: {key, small, slot, at (when last near), asked}
Paint.pics = {}
-- the textures: {name, moving, pic, img}
Paint.slots = {}
-- people showing live, by handle: pictures like those in `pics`
Paint.lives = {}
Paint.live_slots = {} -- {name, handle}
Paint.job = nil -- what's being painted into its texture now
Paint.clock = 0
-- the picker, while it's open: {id, list, page}
Paint.picker = nil

-- -- a picture, from the server to a texture

function Paint.pic(key)
	local p = Paint.pics[key]
	if p == nil then
		p = {}
		p.key = key
		p.at = 0
		Paint.pics[key] = p
	end
	return p
end

function Paint.fetch(p)
	if p.small ~= nil or p.bad or USER == nil or not USER.joined then
		return
	end
	if p.asked ~= nil and Paint.clock - p.asked < PAINT_RETRY then
		return
	end
	p.asked = Paint.clock
	local payload = {}
	payload.key = p.key
	PHX:push(USER, "picture", payload, function(status, r)
		if status == "ok" then
			p.small = r
		else
			p.bad = true
		end
	end)
end

-- A texture for `p`: a free one, a new one while the pool isn't full, or
-- the one whose picture was last near longest ago. nil if all are in use.
function Paint.slot_for(p)
	local moving = #p.small.frames > 1
	local n = 0
	local oldest = nil
	for i = 1, #Paint.slots do
		local s = Paint.slots[i]
		if s.moving == moving then
			n = n + 1
			if s.pic == nil then
				return s
			end
			if s.pic.at < Paint.clock - 2 and (oldest == nil or s.pic.at < oldest.pic.at) then
				oldest = s
			end
		end
	end
	local most = PAINT_STILLS
	if moving then
		most = PAINT_MOVING
	end
	if n < most then
		local s = {}
		s.moving = moving
		s.name = "painted" .. tostring(#Paint.slots + 1)
		table.insert(Paint.slots, s)
		return s
	end
	if oldest ~= nil then
		oldest.pic.slot = nil
		oldest.pic.ready = nil
		oldest.pic = nil
	end
	return oldest
end

-- Start painting `p`, if nothing else is being painted.
function Paint.start(p)
	if Paint.job ~= nil then
		return
	end
	local s = Paint.slot_for(p)
	if s == nil then
		return
	end
	s.pic = p
	p.slot = s
	p.ready = nil
	local w = PAINT_CELL
	local h = PAINT_CELL
	if s.moving then
		w = PAINT_CELL * PAINT_COLS
		h = PAINT_CELL * PAINT_ROWS
	end
	local im = nimg(w, h)
	im:fill(C_PAINT_FRAME)
	local j = {}
	j.pic = p
	j.slot = s
	j.im = im
	j.frame = 1
	j.at = 0 -- pixels of this frame done
	Paint.job = j
end

-- Where frame `i` (from 1) is in its texture.
function Paint.corner(s, i)
	if not s.moving then
		return 0, 0
	end
	local col = (i - 1) % PAINT_COLS
	local row = flr((i - 1) / PAINT_COLS)
	return col * PAINT_CELL, row * PAINT_CELL
end

-- Paint some more of the one being painted.
function Paint.work()
	local j = Paint.job
	if j == nil then
		return
	end
	local small = j.pic.small
	local w = small.w
	local total = w * small.h
	local runs = 0
	while runs < PAINT_RUNS do
		if j.at >= total then
			j.frame = j.frame + 1
			j.at = 0
			if j.frame > #small.frames then
				Paint.finish(j)
				return
			end
		end
		local text = small.frames[j.frame]
		local cx, cy = Paint.corner(j.slot, j.frame)
		local x = j.at % w
		local y = flr(j.at / w)
		local c = text:sub(j.at + 1, j.at + 1)
		local n = 1
		while x + n < w and text:sub(j.at + 1 + n, j.at + 1 + n) == c do
			n = n + 1
		end
		local col = small.colors[Paint.letter(c)]
		j.im:rect(cx + 2 + x, cy + 2 + y, n, 1, col)
		j.at = j.at + n
		runs = runs + 1
	end
end

function Paint.letter(c)
	if Paint.letters == nil then
		local t = {}
		for i = 1, #PAINT_LETTERS do
			t[PAINT_LETTERS:sub(i, i)] = i
		end
		Paint.letters = t
	end
	return Paint.letters[c] or 1
end

function Paint.finish(j)
	Paint.job = nil
	local p = j.pic
	local s = j.slot
	if s.pic ~= p then
		return
	end
	tex(s.name, j.im)
	-- (two results straight into fields lose the first)
	local tall, wide = Paint.size(p.small.w, p.small.h)
	p.tall = tall
	for i = 1, #p.small.frames do
		Paint.mesh(s, i, p.small.w, p.small.h, wide, tall)
	end
	p.ready = s
	s.turn = (s.turn or 0) + 1
	p.turn = s.turn
end

-- How tall and wide a w x h picture hangs, in tiles.
function Paint.size(w, h)
	local k = PAINT_SIDE / math.max(w, h)
	return h * k, w * k
end

-- Frame `i`'s mesh, named for its texture: a slab facing -y, its foot at
-- z = 0, the picture on its front and its frame's wood all round.
function Paint.mesh(s, i, pw, ph, wide, tall)
	local cx, cy = Paint.corner(s, i)
	local tw = PAINT_CELL
	local th = PAINT_CELL
	if s.moving then
		tw = PAINT_CELL * PAINT_COLS
		th = PAINT_CELL * PAINT_ROWS
	end
	local m = {}
	m.p = {}
	m.f = {}
	m.ft = {}
	m.fc = {}
	local u0 = cx / tw
	local v0 = cy / th
	local u1 = (cx + pw + 4) / tw
	local v1 = (cy + ph + 4) / th
	local hx = (wide / 2 + PAINT_EDGE) * PAINT_SCALE
	local top = (tall + PAINT_EDGE * 2) * PAINT_SCALE
	local d = 0.03 * PAINT_SCALE
	-- the front, then the other sides in the frame's own colour
	local a = { -hx, -d, top }
	local b = { hx, -d, top }
	local c = { hx, -d, 0 }
	local e = { -hx, -d, 0 }
	local a2 = { -hx, d, top }
	local b2 = { hx, d, top }
	local c2 = { hx, d, 0 }
	local e2 = { -hx, d, 0 }
	Paint.quad(m, s.name, a, b, c, e, u0, v0, u1, v1)
	local w0 = (cx + 0.25) / tw
	local w1 = (cx + 0.75) / tw
	local z0 = (cy + 0.25) / th
	local z1 = (cy + 0.75) / th
	Paint.quad(m, s.name, b2, a2, e2, c2, w0, z0, w1, z1)
	Paint.quad(m, s.name, a2, b2, b, a, w0, z0, w1, z1)
	Paint.quad(m, s.name, e, c, c2, e2, w0, z0, w1, z1)
	Paint.quad(m, s.name, a2, a, e, e2, w0, z0, w1, z1)
	Paint.quad(m, s.name, b, b2, c2, c, w0, z0, w1, z1)
	mod(s.name .. "_" .. tostring(i), m)
end

-- Corners from its top left as seen from outside, clockwise.
function Paint.quad(m, name, a, b, c, d, u0, v0, u1, v1)
	local n = #m.p
	table.insert(m.p, a)
	table.insert(m.p, b)
	table.insert(m.p, c)
	table.insert(m.p, d)
	local f = { n + 1, n + 4, n + 3, n + 2 }
	local ta = { u0, v0 }
	local tb = { u1, v0 }
	local tc = { u1, v1 }
	local td = { u0, v1 }
	local uv = { ta, td, tc, tb }
	table.insert(m.f, f)
	table.insert(m.ft, name)
	table.insert(m.fc, uv)
end

-- -- somebody live

PAINT_LIVE_MAX = 6
PAINT_LIVE_LASTS = 4 -- seconds without a frame before the canvas is blank

function Paint.is(kind)
	return kind == "painting" or kind == "portrait"
end

-- The 64 set colours of a live frame: four steps each of red, green, blue.
function Paint.live_color(i)
	if Paint.cube == nil then
		local steps = { "00", "55", "AA", "FF" }
		local t = {}
		for r = 1, 4 do
			for g = 1, 4 do
				for b = 1, 4 do
					local c = steps[r] .. steps[g] .. steps[b]
					table.insert(t, c)
				end
			end
		end
		Paint.cube = t
	end
	return Paint.cube[i]
end

-- A texture for `handle`'s frames: theirs, a new one, or one gone quiet.
function Paint.live_slot(handle)
	local free = nil
	for i = 1, #Paint.live_slots do
		local s = Paint.live_slots[i]
		if s.handle == handle then
			return s
		end
		local l = Paint.lives[s.handle]
		if l == nil or Paint.clock - l.seen > PAINT_LIVE_LASTS then
			free = s
		end
	end
	if free == nil and #Paint.live_slots < PAINT_LIVE_MAX then
		free = {}
		free.name = "live" .. tostring(#Paint.live_slots + 1)
		free.im = nimg(PAINT_CELL, PAINT_CELL)
		free.im:fill(C_PAINT_FRAME)
		table.insert(Paint.live_slots, free)
	end
	if free ~= nil then
		Paint.lives[free.handle or ""] = nil
		free.handle = handle
		free.shape = nil
	end
	return free
end

-- A frame of `handle` from the call (call_frame): w 0 is camera off.
function Paint.live_frame(handle, w, h, px)
	local l = Paint.lives[handle]
	if w == 0 or #px ~= w * h or w > PAINT_CELL - 4 or h > PAINT_CELL - 4 then
		if l ~= nil then
			l.seen = -1000
		end
		return
	end
	local s = Paint.live_slot(handle)
	if s == nil then
		return
	end
	local im = s.im
	local at = 0
	for y = 0, h - 1 do
		local x = 0
		while x < w do
			local c = px:sub(at + 1, at + 1)
			local n = 1
			while x + n < w and px:sub(at + 1 + n, at + 1 + n) == c do
				n = n + 1
			end
			local col = Paint.live_color(Paint.letter(c))
			im:rect(2 + x, 2 + y, n, 1, col)
			x = x + n
			at = at + n
		end
	end
	tex(s.name, im)
	local shape = tostring(w) .. "x" .. tostring(h)
	if l == nil or s.shape ~= shape then
		s.shape = shape
		l = {}
		local tall, wide = Paint.size(w, h)
		Paint.mesh(s, 1, w, h, wide, tall)
		l.tall = tall
		local small = {}
		small.w = w
		small.h = h
		small.ms = 0
		local one = { "" }
		small.frames = one
		l.small = small
		l.ready = s
		s.turn = (s.turn or 0) + 1
		l.turn = s.turn
		Paint.lives[handle] = l
	end
	l.seen = Paint.clock
end

-- Whose portraits hang near us: "ada,bob".
function Paint.wanted()
	local me = APP.me
	if me == nil then
		return ""
	end
	local seen = {}
	local list = ""
	for id, f in pairs(Furn.pieces) do
		if f.live ~= nil and not seen[f.live] and f.ent ~= nil then
			local dx = (f.ent.x or 0) - me.x
			local dy = (f.ent.y or 0) - me.y
			if dx * dx + dy * dy < PAINT_NEAR * PAINT_NEAR then
				seen[f.live] = true
				if list == "" then
					list = f.live
				else
					list = list .. "," .. f.live
				end
			end
		end
	end
	return list
end

-- -- a painting in the world

-- Its picture's entities, made or let go of as its picture comes and goes.
function Paint.dress(f, p)
	if f.art ~= nil and (p == nil or p.ready == nil or f.art.pic ~= p or f.art.turn ~= p.turn) then
		Paint.strip(f)
	end
	if f.art == nil and p ~= nil and p.ready ~= nil then
		local art = {}
		art.pic = p
		art.turn = p.turn
		art.ents = {}
		for i = 1, #p.small.frames do
			local name = p.ready.name .. "_" .. tostring(i)
			local e = make(name, 0, 0, -1000, 1 / PAINT_SCALE)
			e.zyx = true -- lean, then turn
			e.unlit = true -- they're magic: as bright by night
			table.insert(art.ents, e)
		end
		f.art = art
	end
	if f.art == nil and f.blank == nil then
		local e = make("canvas", 0, 0, -1000, 1)
		e.zyx = true
		f.blank = e
	end
end

function Paint.strip(f)
	if f.art ~= nil then
		for i = 1, #f.art.ents do
			f.art.ents[i]:kill()
		end
		f.art = nil
	end
end

-- Its furniture's gone (Furn.gone).
function Paint.gone(f)
	Paint.strip(f)
	if f.blank ~= nil then
		f.blank:kill()
		f.blank = nil
	end
end

-- Is there a wall right behind it, to hang on? (Blocks, not furniture.)
function Paint.walled(f)
	local r = f.rot % 4
	local dx = 0
	local dy = 1
	if r == 1 then
		dx = -1
		dy = 0
	elseif r == 2 then
		dy = -1
	elseif r == 3 then
		dx = 1
		dy = 0
	end
	local o = f.origin
	local x = o[1] + dx
	local y = o[2] + dy
	local frame = Ships.get(f.on)
	return Blocks.get_in(frame, x, y, o[3]) ~= 0 and Furn.at(f.on, x, y, o[3]) == nil
end

-- Once a frame for each painting, after its furniture's entity (the easel)
-- is in place (Furn.update).
function Paint.place(f)
	local e = f.ent
	local me = APP.me
	local p = nil
	if f.picture ~= nil and f.picture.key ~= nil and me ~= nil and e.z > -900 then
		local dx = e.x - me.x
		local dy = e.y - me.y
		if dx * dx + dy * dy < PAINT_NEAR * PAINT_NEAR then
			p = Paint.pic(f.picture.key)
			p.at = Paint.clock
			if p.small == nil then
				Paint.fetch(p)
			elseif p.slot == nil then
				Paint.start(p)
			end
		end
	end
	if f.live ~= nil then
		local l = Paint.lives[f.live]
		if l ~= nil and Paint.clock - l.seen < PAINT_LIVE_LASTS then
			p = l
		end
	end
	Paint.dress(f, p)
	local tall = 0.72
	if f.art ~= nil then
		tall = p.tall
	end
	local x = e.x
	local y = e.y
	local z = e.z
	local rz = e.rz
	local lean = 0
	local on_wall = not f.lifted and Paint.walled(f)
	if z < -900 then
		x = 0
		y = 0
	elseif on_wall then
		-- flat on the wall, the middle of its cell; the easel's put away
		local c = cos(rz)
		local s = sin(rz)
		x = x - s * 0.46
		y = y + c * 0.46
		z = z + 0.5 - tall / 2
		e.z = -1000
	else
		z = z + PAINT_EASEL_Z
		lean = -PAINT_LEAN
	end
	local show = nil
	if f.art ~= nil then
		local n = #f.art.ents
		local i = 1
		if n > 1 then
			i = flr(Paint.clock * 1000 / p.small.ms) % n + 1
		end
		for k = 1, n do
			local a = f.art.ents[k]
			if k == i then
				show = a
			else
				a.z = -1000
			end
		end
		if f.blank ~= nil then
			f.blank.z = -1000
		end
	else
		show = f.blank
	end
	show.x = x
	show.y = y
	show.z = z
	show.rx = lean
	show.rz = rz
end

-- Which way a painting placed at `cell` against the side of the block at
-- `wall` faces: out from it. nil if that isn't a side.
function Paint.rot_on(cell, wall)
	if cell[3] ~= wall[3] then
		return nil
	end
	local dx = cell[1] - wall[1]
	local dy = cell[2] - wall[2]
	if dy == -1 then
		return 0
	elseif dx == 1 then
		return 1
	elseif dy == 1 then
		return 2
	elseif dx == -1 then
		return 3
	end
	return nil
end

-- Once a frame, before the furniture.
function Paint.update(dt)
	Paint.clock = Paint.clock + dt
	Paint.work()
end

-- -- the picker

PAINT_PICK_COLS = 6
PAINT_PICK_ROWS = 2
PAINT_THUMB = 32

-- Clicked: a blank one asks for its picture; a painted one's for breaking.
function Paint.click(f)
	if f.picture ~= nil or f.live ~= nil then
		ask_break(f)
		return
	end
	local k = {}
	k.id = f.id
	k.list = {}
	k.page = 0
	Paint.picker = k
	Paint.refresh()
end

function Paint.refresh()
	local k = Paint.picker
	if k == nil then
		return
	end
	local p = {}
	Account.ask("shelf", p, function(r)
		k.list = r.media
		k.loaded = true
	end)
end

-- `shelf` on user:<id>: one we just sent from the page or app is kept.
function Paint.arrived()
	Paint.refresh()
end

-- The app has sent one in (called by name: client/web/bridge.js, the apps).
function paint_arrived()
	Paint.refresh()
end

-- Ask whoever's around us for a new picture: the page's file picker, or
-- the app's own.
function Paint.ask_new()
	if APP.web and not APP.embedded then
		Web.pick()
		return
	end
	if host ~= nil and host.call ~= nil then
		host.call("pick_picture", "")
	end
end

function Paint.can_ask()
	if APP.web and not APP.embedded then
		return Web.ticket ~= nil
	end
	return host ~= nil and host.call ~= nil
end

function Paint.box()
	local B = {}
	B.w = PAINT_PICK_COLS * (PAINT_THUMB + 4) + PAD * 4
	B.h = PAINT_PICK_ROWS * (PAINT_THUMB + 4) + LH * 2 + 14 + PAD * 6
	B.x = flr((VIEW_W - B.w) / 2)
	B.y = flr((gui.h - B.h) / 2)
	return B
end

function Paint.hit(x, y)
	if Paint.picker == nil then
		return false
	end
	local B = Paint.box()
	return x >= B.x and x < B.x + B.w and y >= B.y and y < B.y + B.h
end

-- A picture's thumbnail: drawn from its small self, a pixel in two.
function Paint.thumb(p, x, y)
	if p.small == nil then
		Paint.fetch(p)
		local say = "..."
		if p.bad then
			say = "?"
		end
		UI.text(say, x + 8, y + 12, C_DIM)
		return
	end
	if p.thumb == nil then
		if Paint.thumbed then
			return -- one a frame
		end
		Paint.thumbed = true
		local w = flr(p.small.w / 2)
		local h = flr(p.small.h / 2)
		w = math.max(w, 1)
		h = math.max(h, 1)
		local im = nimg(w, h)
		local text = p.small.frames[1]
		for j = 0, h - 1 do
			for i = 0, w - 1 do
				local at = j * 2 * p.small.w + i * 2 + 1
				local c = text:sub(at, at)
				local col = p.small.colors[Paint.letter(c)]
				im:rect(i, j, 1, 1, col)
			end
		end
		p.thumb = im
		p.thumb_w = w
		p.thumb_h = h
	end
	local tx = x + flr((PAINT_THUMB - p.thumb_w) / 2)
	local ty = y + flr((PAINT_THUMB - p.thumb_h) / 2)
	gui:img(p.thumb, tx, ty)
end

function Paint.draw()
	local k = Paint.picker
	if k == nil then
		return
	end
	local f = Furn.pieces[k.id]
	local done = f == nil or f.picture ~= nil or f.live ~= nil or APP.me == nil or not Bag.near(APP.me, f)
	if done or key("escape", true) then
		Paint.picker = nil
		return
	end
	Paint.thumbed = false
	local B = Paint.box()
	UI.panel(B.x, B.y, B.w, B.h)
	if UI.inside(B.x, B.y, B.w, B.h) then
		UI.hot = true
	end
	UI.text("what will it show?", B.x + PAD * 2, B.y + PAD * 2, C_TEXT)
	UI.text("for good, till it's broken", B.x + PAD * 2, B.y + PAD * 2 + LH, C_DIM)
	local gx = B.x + PAD * 2
	local gy = B.y + PAD * 3 + LH * 2
	local each = PAINT_PICK_COLS * PAINT_PICK_ROWS
	local chosen = nil
	for i = 1, each do
		local m = k.list[k.page * each + i]
		if m ~= nil then
			local x = gx + (i - 1) % PAINT_PICK_COLS * (PAINT_THUMB + 4)
			local y = gy + flr((i - 1) / PAINT_PICK_COLS) * (PAINT_THUMB + 4)
			local over = UI.inside(x, y, PAINT_THUMB, PAINT_THUMB)
			local col = C_GROUND
			if over then
				col = C_ACCENT
			end
			gui:rect(x - 1, y - 1, PAINT_THUMB + 2, PAINT_THUMB + 2, col)
			Paint.thumb(Paint.pic(m.key), x, y)
			if over and UI.tapped then
				chosen = m
			end
		end
	end
	if #k.list == 0 then
		local say = "looking..."
		if k.loaded then
			say = "no pictures yet: add one"
		end
		UI.text(say, gx, gy + 12, C_DIM)
	end
	local by = B.y + B.h - 14 - PAD
	local bx = B.x + PAD
	if Paint.can_ask() then
		if UI.button("new picture", bx, by, 96, 14, "go") then
			Paint.ask_new()
		end
		bx = bx + 96 + PAD
	end
	if #k.list > (k.page + 1) * each or k.page > 0 then
		if UI.button("more", B.x + B.w - PAD - 44, B.y + PAD, 44, 14) then
			k.page = k.page + 1
			if k.page * each >= #k.list then
				k.page = 0
			end
		end
	end
	-- or us, live
	if UI.button("me, live", bx, by, 68, 14) then
		local payload = {}
		payload.furniture = k.id
		payload.live = true
		act("paint_action", payload, "make it your window", function()
			add_chat(nil, "it shows you, live, to whoever's in a call with you", C_OK)
		end)
		Paint.picker = nil
		return
	end
	if UI.button("close", B.x + B.w - PAD - 44, by, 44, 14) then
		Paint.picker = nil
		return
	end
	if chosen ~= nil then
		local payload = {}
		payload.furniture = k.id
		payload.media = chosen.key
		act("paint_action", payload, "paint that")
		Paint.picker = nil
	end
end
