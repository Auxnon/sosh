-- wild — the wilderness (Sosh.Wilderness): falling into it, what lives
-- there, and getting out.
--
-- Off the edge of an island over wild land there's nothing to stop us:
-- keep walking at it (or tap the drop beside it and say so) and we fall
-- (Wild.leap). The server says which wilderness we land in and we join it
-- like any other universe, only its kind is "wild": forest without end,
-- made as we walk into it, seen a little way through the mist.
--
-- Its animals are simulated there and arrive like cows, as rows ten times
-- a second; `foe_strike` says one draws back, a moment before the blow, so
-- there's time to step away. Click one to hit it, with the best weapon in
-- our bag, walking up to it first if it's out of reach. Our health and how
-- long until the great beast comes show at the top. Wick, by the balloon,
-- explains it all and takes us home.

Wild = {}

WILD_RADIUS = 2 -- chunk columns loaded round us (the mist hides the rest)
WILD_KEEP = 4 -- and forgotten past this many
WILD_Z = { -1, 0 }
-- the mist: its colour, and how far past us until it's all there is. The
-- engine measures from the camera, sixteen to a block
MIST = { 122, 142, 134 }
MIST_FAR = 15
WILD_ALT = -0.95 -- the camera looks down on the woods more than elsewhere
EDGE_PUSH = 0.4 -- seconds walked at an edge before we're over it
LEAP_TIME = 1.1 -- seconds falling before we're somewhere else
LEAP_WAIT = 8 -- and the most to wait to hear where
LAND_FROM = 16 -- how high over the wilderness we come in
FOE_EASE = 12
FOE_ARM = 2.4 -- as on the server, from its edge
SWING_TIME = 0.35
CHASE_MAX = 5 -- seconds we walk after one we clicked
-- how each is hit and labelled: half its width, its middle's height, its
-- top, and how long it draws back
FOES = {
	elk = { r = 0.6, mid = 0.9, top = 2.1, back = 0.6 },
	boar = { r = 0.5, mid = 0.5, top = 1.1, back = 0.4 },
	serpent = { r = 0.7, mid = 0.7, top = 1.7, back = 0.7 },
	frog = { r = 0.35, mid = 0.2, top = 0.5, back = 0 },
	great_beast = { r = 1.6, mid = 1.8, top = 4.2, back = 0.7 },
}
WICK_SAYS = {
	["where?"] = "The wilderness! Nobody's found the end of it. Good timber, mushrooms, sacks others left, and frogs by the ponds.",
	["animals?"] = "Boars charge. Serpents bite hard. Elk are fine till you crowd them. They draw back first: step away!",
	["beast?"] = "Six minutes, then it comes. Trees won't stop it. Be back here before it is.",
	["dying?"] = "You wake up home, without what you found. Only your first three pockets and what's bound to you are safe.",
}
WICK_HELLO = "Ready to go home? Whatever you've found comes too. Or ask me anything."
WICK_ASKS = { "go home", "where?", "animals?", "beast?", "dying?", "bye" }

function Wild.init()
	if Wild.foes ~= nil then
		for id, f in pairs(Wild.foes) do
			f.ent:kill()
		end
	end
	Wild.foes = {}
	Wild.hp = nil
	Wild.max = 100
	Wild.due = nil -- U.clock when the beast is due; nil, it's here
	Wild.warned = false
	Wild.balloon = nil
	Wild.chase = nil -- the foe we're walking up to
	Wild.swing = nil
	Wild.hurt_t = 0
	Wild.push_t = 0
	Wild.stale = nil
	if Wild.on then
		Wild.on = false
		CAM.alt = Wild.alt_was or CAM.alt
	end
	Wild.on = false
end

-- The snapshot's `wild`, or nil anywhere else.
function Wild.sync(w)
	Wild.init()
	if w == nil then
		return
	end
	Wild.on = true
	Wild.alt_was = CAM.alt
	CAM.alt = math.min(CAM.alt, WILD_ALT)
	Wild.max = w.max or 100
	Wild.hp = Wild.max
	local list = w.health or {}
	for i = 1, #list do
		if list[i].user_id == APP.my_id then
			Wild.hp = list[i].hp
		end
	end
	Wild.beast(w)
	Wild.balloon = w.balloon
	local foes = w.foes or {}
	for i = 1, #foes do
		Wild.put_foe(foes[i])
	end
end

-- The mist's colour by the time of day, which is the sky's here too.
function Wild.mist_color()
	local by = 0.3 + 0.7 * Light.level
	local r = MIST[1] * by
	local g = MIST[2] * by
	local b = MIST[3] * by
	local c = { r, g, b }
	return c
end

-- The mist stays as far past us however far back the camera is.
function Wild.mist()
	Wild.mist_at = CAM.dist
	local c = Wild.mist_color()
	-- fog is mixed in linear light: this makes it the sky's own colour
	local r = (c[1] / 255) ^ 2.2
	local g = (c[2] / 255) ^ 2.2
	local b = (c[3] / 255) ^ 2.2
	local col = { r, g, b }
	local f = {}
	f.color = col
	f.dist = (CAM.dist + MIST_FAR) * 16
	fog(f)
end

-- -- its animals

-- `foe`: one appeared, or was hurt: {id, kind, x, y, z, heading, hp, max}.
function Wild.put_foe(p)
	local f = Wild.foes[p.id]
	if f == nil then
		f = {}
		f.id = p.id
		f.kind = p.kind
		f.shape = FOES[p.kind] or FOES.boar
		f.x = p.x
		f.y = p.y
		f.z = p.z
		f.h = p.heading or 0
		f.step = 0
		f.back = 0
		f.hit = 0
		f.hp = p.hp
		-- hoisted (SILT-BUGS.md #7)
		local ent = make(p.kind, p.x, p.y, p.z + DRAW_DZ, 1)
		f.ent = ent
		Wild.foes[p.id] = f
	end
	if p.hp < f.hp then
		f.hit = 0.25
	end
	f.hp = p.hp
	f.max = p.max
	f.sx = p.x
	f.sy = p.y
	f.sz = p.z
	f.sh = p.heading or 0
end

-- `foes`: rows {id, x, y, z, heading}.
function Wild.rows(p)
	local rows = p.rows
	for i = 1, #rows do
		local r = rows[i]
		local f = Wild.foes[r[1]]
		if f ~= nil then
			f.sx = r[2]
			f.sy = r[3]
			f.sz = r[4]
			f.sh = r[5]
		end
	end
end

function Wild.struck(p)
	local f = Wild.foes[p.id]
	if f ~= nil then
		f.back = f.shape.back + 0.2
	end
end

function Wild.foe_gone(p)
	local f = Wild.foes[p.id]
	if f == nil then
		return
	end
	if p.dead then
		for i = 1, 8 do
			local vx = (rnd() - 0.5) * 6
			local vy = (rnd() - 0.5) * 6
			Dust.kick(f.x, f.y, f.z + f.shape.mid, vx, vy)
		end
	end
	f.ent:kill()
	Wild.foes[p.id] = nil
end

-- `health` {user_id, hp, hurt}.
function Wild.health(p)
	if p.user_id == APP.my_id then
		Wild.hp = p.hp
		if p.hurt then
			Wild.hurt_t = 0.4
		end
	elseif p.hurt then
		local av = avatar_of(p.user_id)
		if av ~= nil then
			Dust.kick(av.x, av.y, av.z + 0.8, 1, 1)
		end
	end
end

-- `beast` {due_ms}: how long until it comes, nil once it's here.
function Wild.beast(p)
	Wild.warned = false
	if p.due_ms == nil then
		if Wild.due ~= nil then
			add_chat(nil, "the great beast is here. run!", C_BAD)
		end
		Wild.due = nil
	else
		Wild.due = U.clock + p.due_ms / 1000
	end
end

-- `fell`: someone died, and is back where they came from without what they
-- found.
function Wild.fell(p)
	if p.user_id ~= APP.my_id then
		add_chat(nil, (p.name or "someone") .. " didn't make it", C_BAD)
		return
	end
	local lost = ""
	for i = 1, #p.lost do
		local l = p.lost[i]
		if i > 1 then
			lost = lost .. ", "
		end
		local name = Recipes.pretty(l[1])
		lost = lost .. tostring(l[2]) .. " " .. name
	end
	if lost == "" then
		lost = "nothing"
	end
	add_chat(nil, "you died out there, and lost " .. lost, C_BAD)
	enter_universe(p.to)
end

function Wild.update(me)
	Wild.fall_on(me)
	if not Wild.on then
		return
	end
	if Wild.mist_at ~= CAM.dist then
		Wild.mist()
	end
	local dt = U.dt
	local k = U.rate(FOE_EASE, dt)
	for id, f in pairs(Wild.foes) do
		local mx = (f.sx - f.x) * k
		local my = (f.sy - f.y) * k
		f.x = f.x + mx
		f.y = f.y + my
		f.z = U.lerp(f.z, f.sz, k)
		f.h = f.h + U.angle_diff(f.h, f.sh) * k
		f.step = f.step + sqrt(mx * mx + my * my) * 3
		-- it draws back, then the blow: a lunge
		local off = 0
		local lift = math.abs(sin(f.step)) * 0.1
		if f.kind == "frog" then
			lift = lift * 4
		end
		if f.back > 0 then
			f.back = f.back - dt
			if f.back > 0.2 then
				off = -0.35
				lift = 0.15
			elseif f.back > 0 then
				off = 0.7
			end
		end
		if f.hit > 0 then
			f.hit = f.hit - dt
			lift = lift + 0.18
		end
		local e = f.ent
		e.x = f.x + cos(f.h) * off
		e.y = f.y + sin(f.h) * off
		e.z = f.z + lift + DRAW_DZ + Lawn.lift(f.x, f.y, f.z)
		e.rz = f.h
	end
	if Wild.hurt_t > 0 then
		Wild.hurt_t = Wild.hurt_t - dt
	end
	if Wild.due ~= nil and not Wild.warned and Wild.due - U.clock < 60 then
		Wild.warned = true
		add_chat(nil, "the ground shakes: something huge is a minute away", C_ACCENT)
	end
	if me ~= nil then
		Wild.swinging(me, dt)
		Wild.closing(me)
	end
end

-- The nearest foe the ray passes through within max_dist, or nil.
function Wild.under_ray(ox, oy, oz, dx, dy, dz, max_dist)
	local l = sqrt(dx * dx + dy * dy + dz * dz)
	if not Wild.on or l < 0.0001 then
		return nil
	end
	dx = dx / l
	dy = dy / l
	dz = dz / l
	local best = nil
	local best_t = max_dist
	for id, f in pairs(Wild.foes) do
		local r = f.shape.r + 0.25
		local cx = f.x - ox
		local cy = f.y - oy
		local cz = f.z + f.shape.mid - oz
		local t = cx * dx + cy * dy + cz * dz
		local miss = cx * cx + cy * cy + cz * cz - t * t
		-- (its near side may be in front of what the ray hit)
		if t > 0 and t - r < best_t and miss < r * r then
			best = f
			best_t = t
		end
	end
	return best
end

function Wild.dist(me, f)
	local dx = f.sx - me.x
	local dy = f.sy - me.y
	return sqrt(dx * dx + dy * dy)
end

-- Hit foe `f` (or catch it, a frog), or walk up to it and then do.
function Wild.attack(me, f)
	if Wild.dist(me, f) <= FOE_ARM + f.shape.r then
		Wild.chase = nil
		Wild.strike(me, f)
		return
	end
	Wild.chase = f.id
	Wild.chase_t = 0
	Wild.chase_till = U.clock + CHASE_MAX
end

-- Walking up to one we clicked.
function Wild.closing(me)
	if Wild.chase == nil then
		return
	end
	local f = Wild.foes[Wild.chase]
	if f == nil or me:driven() or U.clock > Wild.chase_till then
		Wild.chase = nil -- it's gone, or the keys have us, or there's no way
		return
	end
	if Wild.dist(me, f) <= FOE_ARM + f.shape.r - 0.2 then
		Wild.chase = nil
		me:stop()
		Wild.strike(me, f)
		return
	end
	Wild.chase_t = Wild.chase_t - U.dt
	if Wild.chase_t <= 0 then
		Wild.chase_t = 0.4
		me:walk_to(f.sx, f.sy, nil)
	end
end

-- A frog, into the bag.
function Wild.catch(f)
	local payload = {}
	payload.foe = f.id
	act("catch_action", payload, "catch it", function(r)
		add_chat(nil, "+1 frog", C_OK)
	end)
end

function Wild.strike(me, f)
	if f.kind == "frog" then
		Wild.catch(f)
		return
	end
	if Wild.swing ~= nil then
		return
	end
	if me.anim ~= 0 then
		set_my_anim(0)
	end
	Dig.clear()
	-- the arm comes down on it, as on a block being dug
	local at = { f.x, f.y, f.z + f.shape.mid }
	local d = {}
	d.t = 0
	d.at = at
	me.dig = d
	Wild.swing = d
	local payload = {}
	payload.foe = f.id
	PHX:push(ACTIONS, "strike_action", payload, function(status, r)
		if status == "ok" then
			Bag.set(r.bag)
			if r.loot ~= nil then
				Wild.got(r.loot)
			end
		elseif r ~= nil and r.reason ~= "too_soon" and r.reason ~= "nothing_there" then
			add_chat(nil, "missed: " .. say_reason(r.reason), C_DIM)
		end
	end)
end

function Wild.got(loot)
	local text = ""
	for i = 1, #loot do
		if i > 1 then
			text = text .. ", "
		end
		local name = Recipes.pretty(loot[i][1])
		text = text .. "+" .. tostring(loot[i][2]) .. " " .. name
	end
	if text ~= "" then
		add_chat(nil, text, C_OK)
	end
end

function Wild.swinging(me, dt)
	local d = Wild.swing
	if d == nil then
		return
	end
	d.t = d.t + dt
	if d.t >= SWING_TIME or me.dig ~= d then
		if me.dig == d then
			me.dig = nil
		end
		Wild.swing = nil
	end
end

-- Space: hit whatever's nearest, in reach.
function Wild.strike_near(me)
	local best = nil
	local best_d = 0
	for id, f in pairs(Wild.foes) do
		local d = Wild.dist(me, f) - f.shape.r
		local reach = d <= FOE_ARM
		if f.kind == "frog" then
			d = d + FOE_ARM -- anything that bites comes first
		end
		if reach and (best == nil or d < best_d) then
			best = f
			best_d = d
		end
	end
	if best ~= nil then
		Wild.strike(me, best)
	end
end

-- -- eating: hurt, food from the bag mends us

-- The food in the bag that heals the most, or nil.
function Wild.food()
	local best = nil
	local most = 0
	for i = 1, #Bag.slots do
		local item = Bag.slots[i][1]
		if item ~= nil then
			local info = Furn.item(item)
			if info ~= nil and info.heals ~= nil and info.heals > most then
				best = item
				most = info.heals
			end
		end
	end
	return best
end

function Wild.eat(item)
	if item == nil then
		add_chat(nil, "nothing to eat", C_DIM)
		return
	end
	local payload = {}
	payload.item = item
	act("eat_action", payload, "eat that", function(r)
		Wild.hp = r.hp
	end)
end

-- -- Wick, who keeps the balloon

-- Whether the block hit is part of the balloon home.
function Wild.is_balloon(hit)
	if not Wild.on or hit == nil or Wild.balloon == nil then
		return false
	end
	local dx = math.abs(hit.hit[1] - Wild.balloon[1])
	local dy = math.abs(hit.hit[2] - Wild.balloon[2])
	return hit.id >= 10 and hit.id <= 13 and dx <= 3 and dy <= 3
end

-- Wick's questions, under what they last said (`text`, or a greeting).
function Wild.talk(text)
	Choice.ask("Wick, who keeps the balloon", WICK_ASKS, "wick", nil)
	Choice.cur.lines = U.wrap(text or WICK_HELLO, 40)
	local av = Wild.wick()
	if av ~= nil then
		Voice.say(av, text or WICK_HELLO)
	end
end

function Wild.wick()
	for id, h in pairs(Helpers.list) do
		if h.golem == nil then
			return h.av
		end
	end
	return nil
end

function Wild.wick_says(text)
	local av = Wild.wick()
	if av == nil then
		return
	end
	av.bubbles = {}
	av:say(text)
	Voice.say(av, text)
end

function Wild.answer(opt)
	if opt == "go home" then
		act("escape_action", {}, "leave", function(r)
			add_chat(nil, "up and away, with everything you found", C_OK)
			enter_universe(r.universe)
		end)
		return
	end
	local text = WICK_SAYS[opt]
	if text ~= nil then
		Wild.talk(text)
	end
end

-- -- falling out of a universe

-- Nothing under column (x, y) from height z down: not a block, nor a ship.
function Wild.void(x, y, z)
	local cx = Blocks.cell(x)
	local cy = Blocks.cell(y)
	local bz = flr(z + 0.5)
	local low = CHUNKS_Z[1] * CHUNK
	while bz >= low do
		if Blocks.get(cx, cy, bz) ~= 0 then
			return false
		end
		bz = bz - 1
	end
	for id, s in pairs(Ships.list) do
		if Ships.ground(s, x, y, z) ~= nil then
			return false
		end
	end
	return math.abs(x) < UNIVERSE_HALF and math.abs(y) < UNIVERSE_HALF
end

-- Whether we could fall from here: over wild land, on our own feet.
function Wild.may_leap(me)
	return APP.kind == "land"
		and me.leap == nil
		and me.on == nil
		and Carry.of(APP.my_id) == nil
		and Carry.carrier_of(APP.my_id) == nil
end

-- The keys have us walking at (wx, wy) and there's no way on (Avatar.step):
-- if that's because there's nothing there, a moment more and we go over.
function Wild.at_edge(me, wx, wy, dt)
	if me ~= APP.me or not me:driven() or not Wild.may_leap(me) then
		return
	end
	local l = sqrt(wx * wx + wy * wy)
	if l < 0.0001 then
		return
	end
	local ux = wx / l
	local uy = wy / l
	local x = me.x + ux
	local y = me.y + uy
	if not Wild.void(x, y, me.z) then
		return
	end
	-- twice what a frame wears off (fall_on), so it counts up while we push
	Wild.push_t = Wild.push_t + dt * 2
	if Wild.push_t >= EDGE_PUSH then
		Wild.leap(me, x, y)
	end
end

-- A tap out over the drop, beside where we stand: {x, y} there, or nil.
function Wild.drop_at(me, m)
	if m.vz >= -0.05 or not Wild.may_leap(me) then
		return nil
	end
	local t = (me.z - CAM.z) / m.vz
	local dx = CAM.x + m.vx * t - me.x
	local dy = CAM.y + m.vy * t - me.y
	local d = sqrt(dx * dx + dy * dy)
	if t <= 0 or d > 6 or d < 0.5 then
		return nil
	end
	-- the first place that way with nothing under it, a stride off at most
	for i = 2, 6 do
		local r = i * 0.5
		local x = me.x + dx / d * r
		local y = me.y + dy / d * r
		if r <= d + 0.5 and Wild.void(x, y, me.z) then
			local spot = { x, y }
			return spot
		end
	end
	return nil
end

-- Over the edge, toward (x, y).
function Wild.leap(me, x, y)
	Wild.push_t = 0
	local from = { me.x, me.y, me.z }
	local at = { x, y, me.z }
	me:stop()
	me:settle()
	if me.anim ~= 0 then
		set_my_anim(0)
	end
	Dig.clear()
	local p = {}
	p.t = 0
	p.from = from
	p.vx = (x - me.x) * 2
	p.vy = (y - me.y) * 2
	me.vz = 5
	me.leap = p
	local payload = {}
	payload.at = at
	payload.from = from
	PHX:push(ACTIONS, "fall_action", payload, function(status, r)
		if me.leap ~= p then
			return
		end
		if status == "ok" then
			p.to = r.universe
		else
			local why = "something's in the way"
			if r ~= nil and r.reason ~= nil then
				why = say_reason(r.reason)
			end
			p.failed = why
		end
	end)
end

-- Falling: into the wilderness once we've heard which; back on the edge if
-- it won't have us.
function Wild.fall_on(me)
	-- walking away from an edge again: start over
	if Wild.push_t > 0 then
		Wild.push_t = Wild.push_t - U.dt
	end
	if me == nil or me.leap == nil then
		return
	end
	local p = me.leap
	if p.failed ~= nil or p.t > LEAP_WAIT then
		add_chat(nil, "you catch the edge: " .. (p.failed or "no answer"), C_DIM)
		me:teleport(p.from[1], p.from[2], p.from[3])
		return
	end
	if p.to ~= nil and p.t >= LEAP_TIME then
		Wild.landing = true
		add_chat(nil, "you fall, and fall, into the wilderness...", C_ACCENT)
		enter_universe(p.to)
	end
end

-- Joined: if we fell here, come in from the sky.
function Wild.arrive(me)
	if not Wild.landing then
		return
	end
	Wild.landing = false
	me.z = me.z + LAND_FROM
	Wild.greet_t = 2.5
end

-- -- on the screen

-- Health and the beast's clock, at the top; red round the edges when hurt.
function Wild.draw(L)
	if not Wild.on or Wild.hp == nil then
		return
	end
	if Wild.greet_t ~= nil then
		Wild.greet_t = Wild.greet_t - U.dt
		if Wild.greet_t <= 0 then
			Wild.greet_t = nil
			Wild.wick_says("Another one from the sky! Come and talk before you wander off.")
		end
	end
	if Wild.hurt_t > 0 then
		local e = 6
		local red = "E0302080"
		gui:rect(0, L.top_h, VIEW_W, e, red)
		gui:rect(0, gui.h - e, VIEW_W, e, red)
		gui:rect(0, L.top_h, e, gui.h - L.top_h, red)
		gui:rect(VIEW_W - e, L.top_h, e, gui.h - L.top_h, red)
	end
	local B = Wild.box(L)
	UI.panel(B.x, B.y, B.w, B.h)
	local bw = B.w - PAD * 4
	local share = U.clamp(Wild.hp / Wild.max, 0, 1)
	local col = C_OK
	if share < 0.35 then
		col = C_BAD
	elseif share < 0.7 then
		col = C_ACCENT
	end
	gui:rrect(B.x + PAD * 2, B.y + PAD * 2, bw, 6, 3, C_EDGE)
	local fill = flr(bw * share)
	if fill > 5 then
		gui:rrect(B.x + PAD * 2, B.y + PAD * 2, fill, 6, 3, col)
	end
	local ty = B.y + PAD * 3 + 6
	local hp = "health " .. tostring(Wild.hp)
	UI.text(hp, B.x + PAD * 2, ty, C_TEXT)
	local clock = "RUN!"
	local ccol = C_BAD
	if Wild.due ~= nil then
		local s = flr(Wild.due - U.clock)
		if s < 0 then
			s = 0
		end
		local sec = tostring(s % 60)
		if #sec < 2 then
			sec = "0" .. sec
		end
		clock = "beast " .. tostring(flr(s / 60)) .. ":" .. sec
		ccol = C_DIM
		if s < 60 then
			ccol = C_ACCENT
		end
	end
	local cw = UI.text_w(clock)
	UI.text(clock, B.x + B.w - PAD * 2 - cw, ty, ccol)
	if B.food ~= nil then
		local label = "v eat " .. Recipes.pretty(B.food)
		if UI.button(label, B.x + PAD * 2, ty + LH + PAD, bw, 14, "go") then
			Wild.eat(B.food)
		end
	end
end

function Wild.box(L)
	local B = {}
	B.w = UI.text_w("health 100  beast 6:00") + PAD * 4
	B.x = flr((VIEW_W - B.w) / 2)
	if B.x + B.w > L.col_x - PAD then
		B.x = L.col_x - PAD - B.w
	end
	if B.x < PAD then
		B.x = PAD
	end
	B.y = L.top_h + PAD * 2
	if Station.placing ~= nil then
		B.y = B.y + LH + PAD * 3 -- under what it says
	end
	B.h = LH + 6 + PAD * 4
	B.food = nil
	if Wild.hp < Wild.max then
		B.food = Wild.food()
	end
	if B.food ~= nil then
		B.h = B.h + 14 + PAD * 2
	end
	return B
end

function Wild.hit(x, y, L)
	if not Wild.on or Wild.hp == nil then
		return false
	end
	local B = Wild.box(L)
	return x >= B.x and x < B.x + B.w and y >= B.y and y < B.y + B.h
end

-- Bars over what's been hurt, for draw_world_labels.
function Wild.labels(labels)
	if not Wild.on then
		return
	end
	for id, f in pairs(Wild.foes) do
		if f.hp < f.max then
			local p = UI.project(f.x, f.y, f.z + f.shape.top)
			if p ~= nil then
				local l = {}
				l.p = p
				l.foe = f
				table.insert(labels, l)
			end
		end
	end
end

function Wild.foe_bar(f, p)
	local w = 30
	if f.kind == "great_beast" then
		w = 80
	end
	local x = p[1] - flr(w / 2)
	gui:rect(x - 1, p[2] - 1, w + 2, 5, C_EDGE)
	local fill = math.max(1, flr(w * f.hp / f.max))
	gui:rect(x, p[2], fill, 3, C_BAD)
end
