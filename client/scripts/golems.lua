-- golems — helpers somebody made, and how they look and are spoken to.
--
-- On the server they're helpers with an owner, health and pockets
-- (server/native/universe/src/sim/golems.rs); here one is a helper
-- (ships.lua) whose avatar wears a golem's body instead of a person's: the
-- body with its arms and head, and two legs that step under it
-- (assets/golem_*.glb, built GOLEM_SCALE times too big for their detail).
--
-- Placing a `golem_*` item wakes it, ours. Clicking ours opens its pockets
-- beside the bag, with what it can be told: follow or wait, and pack up.
-- Holding one end of something heavy, click it (or press H) for a hand.

Golem = {}

GOLEM_SCALE = 4
-- All shorter than most of us (AV_HEIGHT). `size` is how much of its model's
-- own size it's drawn at; the rest is at that full size: how tall (tiles),
-- how far apart the legs, how long a stride, how much it rolls from foot to
-- foot, how much it bobs, and steps a tile walked. The porcelain one scuttles
-- like an insect: short, very quick steps under a body held level
GOLEMS = {
	golem_clay = { name = "clay golem", size = 0.64, h = 1.6, hip = 0.17, stride = 0.16, roll = 0.1, bob = 0.04, pace = 1.5 },
	golem_porcelain = { name = "porcelain golem", size = 0.58, h = 2, hip = 0.21, stride = 0.15, roll = 0.015, bob = 0.01, pace = 2.8 },
	golem_stone = { name = "stone golem", size = 0.62, h = 2, hip = 0.2, stride = 0.2, roll = 0.07, bob = 0.04, pace = 1 },
	golem_metal = { name = "metal golem", size = 0.6, h = 2, hip = 0.16, stride = 0.2, roll = 0.05, bob = 0.04, pace = 1.2 },
}

-- The most of a stride's turn (radians) legs go in one frame: any more, on a
-- slow machine, and they'd seem to stand still or run backwards
GOLEM_TURN = 1.9

-- A body for avatar `av` (Avatar.spawn), in place of a Character.
function Golem.body(kind, x, y, z)
	local b = {}
	b.kind = kind
	local look = GOLEMS[kind] or GOLEMS.golem_clay
	b.look = look
	local k = look.size / GOLEM_SCALE
	local leg = kind .. "_leg"
	local trunk = make(kind, x, y, z, k)
	local left = make(leg, x, y, z, k)
	local right = make(leg, x, y, z, k)
	b.trunk = trunk
	b.left = left
	b.right = right
	b.phase = 0
	b.going = 0
	-- what an avatar asks of a Character
	b.k = 1
	b.lift = look.h * look.size - AV_HEIGHT
	b.hat_h = 0
	b.kill = Golem.kill
	b.wear_face = Golem.nothing
	b.restyle = Golem.nothing
	return b
end

function Golem.kill(b)
	b.trunk:kill()
	b.left:kill()
	b.right:kill()
end

function Golem.nothing() end

-- One leg of `b`, `side` -1 or 1, at `step` (-1..1 along the stride) and
-- `up` off the ground.
function Golem.leg(e, b, av, z, side, step, up)
	local h = av.heading
	local c = cos(h)
	local s = sin(h)
	local fwd = step * b.look.stride * b.look.size * b.going
	local out = side * b.look.hip * b.look.size
	e.x = av.bx + c * fwd - s * out
	e.y = av.by + s * fwd + c * out
	e.z = z + up * 0.1 * b.look.size * b.going
	e.rz = h
end

-- Avatar.pose, for a golem.
function Golem.pose(av)
	local b = av.char
	local dt = U.dt or 0
	local v = sqrt(av.bvx * av.bvx + av.bvy * av.bvy)
	local turn = v * b.look.pace / b.look.size * math.pi * dt
	b.phase = b.phase + math.min(turn, GOLEM_TURN)
	local want = U.clamp(v / 1.5, 0, 1)
	b.going = b.going + (want - b.going) * U.clamp(dt * 8, 0, 1)
	local a = b.phase
	local s = sin(a)
	local c = cos(a)
	local z = av:drawn_z() + DRAW_DZ
	Golem.leg(b.left, b, av, z, 1, s, math.max(0, c))
	Golem.leg(b.right, b, av, z, -1, -s, math.max(0, -c))
	-- standing, it only breathes
	local breath = sin(av.t * 0.04) * 0.008 * (1 - b.going)
	local t = b.trunk
	t.x = av.bx
	t.y = av.by
	t.z = z + breath + math.abs(c) * b.look.bob * b.going
	-- it swings its weight, turning a little with each step
	t.rz = av.heading + s * b.look.roll * b.going
	local hold = { av.bx, av.by, z + b.look.h * b.look.size, av.heading }
	av.hold = hold
end

function Golem.mine(h)
	return h ~= nil and h.golem ~= nil and APP.me ~= nil and h.owner == APP.me.name
end

-- A `helper` event or a snapshot entry, onto helper `h`.
function Golem.set(h, p)
	h.golem = p.golem
	h.kind = p.golem
	h.owner = p.owner
	h.follow = p.follow
	h.hp = p.hp or 0
	h.max = p.max or 1
	h.slots = p.slots or {}
	local name = p.name
	if h.hp < h.max then
		name = name .. " " .. tostring(h.hp) .. "/" .. tostring(h.max)
	end
	h.av.name = name
end

-- What its open pockets are headed.
function Golem.title(h)
	local look = GOLEMS[h.golem] or GOLEMS.golem_clay
	return look.name
end

-- Clicked: our own opens up, anyone else's only says whose it is.
function Golem.click(h)
	if Golem.mine(h) then
		Bag.open_box(h.id)
		return
	end
	add_chat(nil, "that golem answers to " .. tostring(h.owner), C_DIM)
end

-- The buttons over its pockets, ending at `right`.
function Golem.buttons(h, right, y)
	local label = "follow"
	if h.follow then
		label = "wait"
	end
	local x = right - 54
	if UI.button(label, x, y, 54, 12) then
		local payload = {}
		payload.golem = h.id
		payload.follow = not h.follow
		act("golem_action", payload, "tell it that")
	end
	if Bag.box_empty(h) then
		x = x - 42
		if UI.button("pack", x, y, 38, 12) then
			local payload = {}
			payload.golem = h.id
			payload.pack = true
			act("golem_action", payload, "pack it up")
		end
	end
end

-- `helper_gone`: packed, off with its owner, or fallen.
function Golem.gone(p)
	local h = Helpers.list[p.id]
	if h == nil then
		return
	end
	if p.fell then
		local av = h.av
		for i = 1, 6 do
			local a = i * math.pi / 3
			Dust.kick(av.x, av.y, av.z, cos(a) * 2, sin(a) * 2)
		end
		if Golem.mine(h) then
			add_chat(nil, "your golem has fallen: what's left of it is in a sack where it stood", C_BAD)
		end
	end
	h.av:remove()
	Helpers.list[p.id] = nil
end
