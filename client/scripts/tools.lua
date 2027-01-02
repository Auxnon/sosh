-- tools — what the keys and the pointer do in the world.
--
-- The tool decides what a click on the block under the pointer does:
--
--   walk   walk onto it; furniture that holds things, open it (bag.lua);
--          a crafting station, open its screen (stations.lua); a sheep,
--          shear it; other furniture, or an old blueprint's scaffolding,
--          offer to break it for its parts; a ship's helm, take it
--   dig    queue it to dig into the bag (up to 10; dig.lua walks over to
--          each and digs it); furniture breaks (some of what it was made
--          of and all it held come back); scaffolding comes down
--   build  place what's picked from the bag (Z/X, or click it in the bag)
--          on the face it was hit through; furniture that packs into a
--          bag goes down turned (R). Press and drag to draw a straight or
--          diagonal line of blocks (build.lua)
--   plant  plant carrots on grass or dirt, or pick them once ripe
--   carry  lift a pot, a cow or furniture over your head, and put it down
--          on a face; heavy furniture needs a second carrier: another
--          player, or a helper (click one, or press H)
--
-- Things are made with the book (O, book.lua) and at stations; furniture
-- too big for a bag is aimed like the build tool's (Station.placing).
--
-- Airships are blocks like any other: walk aboard, build on them, set
-- furniture down on deck. Every cell a tool aims at is in the world or in a
-- ship's own frame (`on`, its id), and goes to the server that way. At a
-- ship's helm (B) W/S drive it ahead and astern, A/D turn it, space/C climb
-- and sink.

TOOLS = { "walk", "dig", "build", "plant", "carry" }
EMOTE_KEYS = { "7", "8", "9", "0" }
STEER_HEARTBEAT = 1 -- seconds; restate the wanted velocity this often
CAM_TURN = 1.8 -- radians a second, Q/E
DRAG_TURN = 4 -- radians for a drag across the whole screen
DRAG_TILT = 2

-- WASD / arrows walk relative to the camera (or, at a helm, steer); Q/E
-- turn it; F is our look, N the next
-- face, G the next pose (or puts down what we carry); 1-5 pick
-- the tool, Z/X what it uses, R turns it; 7-0 emote; I opens the bag; O
-- the book; H
-- asks a helper for a hand; B takes the helm we stand at, or lets go;
-- Enter opens chat.
function world_keys(me)
	-- (in the apps chat is theirs: there's no line of ours to type on)
	if key("enter", true) and not APP.embedded then
		APP.typing = true
		APP.draft.text = ""
		cin() -- swallow anything typed this frame
		return
	end
	for i = 1, #TOOLS do
		local k = tostring(i)
		if key(k, true) then
			APP.tool = TOOLS[i]
		end
	end
	if key("z", true) then
		cycle_pick(-1)
	end
	if key("x", true) then
		cycle_pick(1)
	end
	if key("r", true) then
		APP.rot = (APP.rot + 1) % 4
	end
	if key("i", true) and not APP.embedded then
		if Bag.open then
			Bag.close()
		else
			Bag.open = true
		end
	end
	if key("escape", true) then
		Bag.close()
		Station.cancel_placing()
	end
	if key("o", true) then
		Book.toggle()
	end
	if key("h", true) then
		call_nearest_helper(me)
	end
	if key("b", true) then
		helm_pressed(me)
	end
	if Wild.on then
		if key("space", true) then
			Wild.strike_near(me)
		end
		if key("v", true) then
			local food = Wild.food()
			Wild.eat(food)
		end
	end
	for i = 1, #EMOTES do
		if key(EMOTE_KEYS[i], true) then
			do_emote(EMOTES[i])
		end
	end
	if key("n", true) then
		change_face(1)
	end
	if key("f", true) then
		Creator.open()
	end
	if key("g", true) then
		pose_pressed()
	end
	-- on real time, so it turns as fast at any frame rate
	if key("q") then
		CAM.az = CAM.az + CAM_TURN * U.dt
	end
	if key("e") then
		CAM.az = CAM.az - CAM_TURN * U.dt
	end

	-- at the helm, the keys are the ship's (steer_ship)
	if Ships.piloted_by(APP.my_id) ~= nil then
		if me:driven() then
			me:stop()
		end
		return
	end
	local dx, dy = move_keys()
	-- carried: the keys only wiggle, each new press once
	if Carry.carrier_of(APP.my_id) ~= nil then
		local pressed = dx ~= 0 or dy ~= 0
		if pressed and not APP.wiggling then
			wiggle()
		end
		APP.wiggling = pressed
		return
	end
	-- too heavy alone: stuck here until it's shared, put down or broken
	if Carry.is_pinned(APP.my_id) then
		if me:driven() then
			me:stop()
		end
		return
	end
	if dx == 0 and dy == 0 then
		if me:driven() then
			me:stop()
		end
		return
	end
	if me.anim ~= 0 then
		set_my_anim(0) -- stand up (or get out of bed) to walk
	end
	Dig.clear() -- walking off: never mind what was queued to dig
	me:drive(dx * AV_SPEED, dy * AV_SPEED)
end

-- Carried: wriggle in their arms; enough, quickly enough, and we're free.
function wiggle()
	act("wiggle", {}, "wiggle", function(r)
		if r.free then
			add_chat(nil, "you wiggled free!", C_OK)
		end
	end)
	APP.me:say("hey!")
end

-- The way WASD / the arrows point, relative to the camera: a unit vector,
-- or 0, 0.
function move_keys()
	local fwd = 0
	local side = 0
	if key("w") or key("up") then
		fwd = fwd + 1
	end
	if key("s") or key("down") then
		fwd = fwd - 1
	end
	if key("a") or key("left") then
		side = side + 1
	end
	if key("d") or key("right") then
		side = side - 1
	end
	if fwd == 0 and side == 0 then
		return 0, 0
	end
	local fx = cos(CAM.az)
	local fy = sin(CAM.az)
	local dx = fx * fwd - fy * side
	local dy = fy * fwd + fx * side
	local l = sqrt(dx * dx + dy * dy)
	return dx / l, dy / l
end

-- At the helm: tell the ship how we'd like to go when that changes (and
-- now and then regardless): W/S ahead and astern, A/D turn to port and
-- starboard, space/C climb and sink.
function steer_ship(me)
	local thrust = 0
	local turn = 0
	local lift = 0
	if not APP.typing then
		if key("w") or key("up") then
			thrust = thrust + 1
		end
		if key("s") or key("down") then
			thrust = thrust - 1
		end
		if key("a") or key("left") then
			turn = turn + 1
		end
		if key("d") or key("right") then
			turn = turn - 1
		end
		if key("space") then
			lift = 1
		elseif key("c") then
			lift = -1
		end
	end
	local last = APP.steer
	local changed = last == nil or last[1] ~= thrust or last[2] ~= turn or last[3] ~= lift
	local moving = thrust ~= 0 or turn ~= 0 or lift ~= 0
	if changed or (moving and U.clock - APP.steer_at >= STEER_HEARTBEAT) then
		local helm = { thrust, turn, lift }
		local payload = {}
		payload.helm = helm
		if PHX:push(ACTIONS, "steer", payload) then
			APP.steer = helm
			APP.steer_at = U.clock
		end
	end
end

-- Z/X: the next or previous thing for the tool in hand.
function cycle_pick(d)
	local items = Bag.placeable()
	if #items == 0 then
		return
	end
	local at = 0
	for i = 1, #items do
		if items[i] == APP.build_item then
			at = i
		end
	end
	if at == 0 then
		at = 1
	else
		at = (at - 1 + d) % #items + 1
	end
	APP.build_item = items[at]
	APP.tool = "build"
end

-- Build with `item` from now on (a click in the bag).
function pick_build_item(item)
	local info = Furn.item(item)
	if info ~= nil and (info.block ~= nil or info.furniture ~= nil or GOLEMS[item] ~= nil) then
		APP.build_item = item
		APP.tool = "build"
	end
end

-- The footprint of something `kind` at `cell`, turned the way R says.
function footprint(kind, cell)
	local k = Furn.kind(kind)
	if k == nil or cell == nil then
		return nil
	end
	return Furn.cells_of(cell, k.size, APP.rot)
end

function all_in_reach(me, cells, on)
	for i = 1, #cells do
		if not in_reach(me, cells[i], on) then
			return false
		end
	end
	return true
end

-- What a click would do, worked out every frame from the tool and what's
-- under the pointer: `cell` gets the cursor, `ghost` the green outline of
-- a footprint. Right-drag, or dragging the world with a finger, orbits;
-- scroll zooms. A tap (a click let go without dragging) acts.
function world_pointer(me)
	local m = UI.mouse
	-- buttons are drawn after this runs, so hit-test the HUD region directly
	local over_hud = hud_hit(UI.mx, UI.my)
	if UI.clicked then
		APP.press_world = not over_hud
	end
	-- from positions, as a left drag: the browser only reports motion
	-- deltas (m.dx) while the pointer's locked
	if m.m2 and not APP.prev_m2 then
		APP.right_world = not over_hud
	end
	APP.prev_m2 = m.m2
	if m.m2 and APP.right_world then
		CAM.az = CAM.az - UI.move_x * DRAG_TURN
		CAM.alt = U.clamp(CAM.alt + UI.move_y * DRAG_TILT, -1.3, -0.15)
	elseif m.m1 and UI.dragging and APP.press_world and Build.line == nil then
		CAM.az = CAM.az - UI.move_x * DRAG_TURN
		CAM.alt = U.clamp(CAM.alt + UI.move_y * DRAG_TILT, -1.3, -0.15)
	end
	if m.scroll ~= 0 then
		CAM.dist = U.clamp(CAM.dist - m.scroll * 1.5, 4, 22)
	end

	local tool = APP.tool
	local holding = Carry.of(APP.my_id)
	local hit = nil
	local cow = nil
	local helper = nil
	local person = nil
	local use = nil
	local sheep = nil
	local station = nil
	local breakable = nil
	local canvas = nil
	local site = nil
	local foe = nil
	local keeper = false
	local golem = nil
	-- heavy furniture being finished: aimed as the build tool aims
	local placing = Station.placing
	if placing ~= nil then
		tool = "place"
	end
	if not over_hud then
		hit = Blocks.raycast(CAM.x, CAM.y, CAM.z, m.vx, m.vy, m.vz, 64)
		local d = 64
		if hit ~= nil then
			d = hit.dist
		end
		foe = Wild.under_ray(CAM.x, CAM.y, CAM.z, m.vx, m.vy, m.vz, d)
		if Wild.on and tool ~= "place" then
			local who = Helpers.under_ray(CAM.x, CAM.y, CAM.z, m.vx, m.vy, m.vz, d)
			keeper = Wild.is_balloon(hit) or (who ~= nil and who.golem == nil)
		end
		if tool == "walk" or (tool == "carry" and holding == nil) then
			local who = Helpers.under_ray(CAM.x, CAM.y, CAM.z, m.vx, m.vy, m.vz, d)
			if who ~= nil and who.golem ~= nil then
				local at = { who.av.x, who.av.y, who.av.z }
				if in_reach(me, at, nil) then
					golem = who
				end
			end
		end
		if tool == "walk" then
			sheep = Flock.under_ray(CAM.x, CAM.y, CAM.z, m.vx, m.vy, m.vz, d)
		end
		if tool == "carry" and holding == nil then
			cow = Herd.under_ray(CAM.x, CAM.y, CAM.z, m.vx, m.vy, m.vz, d)
			if cow == nil then
				person = player_under_ray(CAM.x, CAM.y, CAM.z, m.vx, m.vy, m.vz, d)
			end
		end
		if tool == "carry" and holding ~= nil and holding.furniture ~= nil then
			helper = Helpers.under_ray(CAM.x, CAM.y, CAM.z, m.vx, m.vy, m.vz, d)
		end
	end

	-- the cell a tool would act on, and any footprint to outline, in the
	-- frame of what was hit (the world's, or a ship's)
	local on = nil
	local cell = nil
	local ghost = nil
	local box = nil
	local helm = false
	local rock = false -- one to sit on
	local shroom = false -- and one to pick
	if hit ~= nil then
		on = hit.on
		if tool == "walk" then
			local f = Furn.at(on, hit.hit[1], hit.hit[2], hit.hit[3])
			local piece = nil
			if f ~= nil then
				piece = Furn.pieces[f]
			end
			if piece ~= nil and #piece.slots > 0 then
				box = f
				cell = hit.hit
			elseif piece ~= nil and (piece.kind == "bed" or SEATS[piece.kind] ~= nil or PORTALS[piece.kind]) then
				use = piece
				cell = hit.hit
			elseif piece ~= nil and Recipes.is_station(piece.kind) then
				station = piece
				cell = hit.hit
			elseif piece ~= nil and piece.kind == "painting" and not piece.lifted then
				canvas = piece
				cell = hit.hit
			elseif piece ~= nil and Recipes.making[piece.kind] ~= nil and not piece.lifted then
				breakable = piece
				cell = hit.hit
			elseif hit.id == SCAFFOLD then
				site = Furn.site_at(on, hit.hit[1], hit.hit[2], hit.hit[3])
				if site ~= nil then
					cell = hit.hit
				end
			elseif hit.id == ROCK then
				rock = true
				cell = hit.hit
			elseif Woods.is_shroom(hit.id) then
				shroom = true
				cell = hit.hit
			elseif on ~= nil and hit.id == HELM then
				helm = true
				cell = hit.hit
			end
		elseif tool == "dig" then
			cell = hit.hit
		elseif tool == "build" then
			cell = hit.before
			local info = Furn.item(APP.build_item)
			APP.hang = nil
			if info ~= nil and info.furniture ~= nil then
				ghost = footprint(info.furniture, cell)
				if info.furniture == "painting" and cell ~= nil then
					APP.hang = Paint.rot_on(cell, hit.hit)
				end
			end
		elseif tool == "plant" then
			if on == nil then
				cell = plant_cell(hit)
			end
		elseif tool == "carry" then
			if holding ~= nil then
				cell = hit.before
				local f = nil
				if holding.furniture ~= nil then
					f = Furn.pieces[holding.furniture]
				end
				if f ~= nil and f.lifted then
					ghost = footprint(f.kind, cell)
				end
			elseif hit.id == FURNITURE or Carry.can_carry(hit.id) then
				cell = hit.hit
			end
		elseif tool == "place" then
			cell = hit.before
			ghost = footprint(placing.kind, cell)
		end
	end
	if sheep ~= nil then
		local at = { sheep.x, sheep.y, sheep.z }
		cell = at
		on = nil
	end
	if cow ~= nil then
		local at = { cow.x, cow.y, cow.z }
		cell = at
		on = nil
	end
	if person ~= nil then
		local at = { person.x, person.y, person.z }
		cell = at
		on = nil
	end
	if helper ~= nil or golem ~= nil then
		ghost = nil
		cell = nil
	end
	-- a block to dig can be further off: we walk over to it (dig.lua)
	local reach = false
	if cell ~= nil then
		if (tool == "dig" and cow == nil and person == nil) or shroom then
			reach = Dig.can_queue(me, cell, on)
		else
			reach = in_reach(me, cell, on)
		end
	end
	if cell ~= nil and not reach then
		cell = nil
		cow = nil
		person = nil
		box = nil
		use = nil
		sheep = nil
		station = nil
		breakable = nil
		canvas = nil
		site = nil
		helm = false
		rock = false
		shroom = false
	end
	if ghost ~= nil and not all_in_reach(me, ghost, on) then
		ghost = nil
		cell = nil
	end
	APP.target = cell
	-- where something dragged out of the bag would be set down
	APP.aim = nil
	if hit ~= nil and hit.before ~= nil and in_reach(me, hit.before, hit.on) then
		local aim = {}
		aim.cell = hit.before
		aim.on = hit.on
		APP.aim = aim
	end
	-- hoisted: a call in the first argument miscompiles (SILT-BUGS.md #1)
	local busy = box or use or station or breakable or canvas or site or sheep
	local taken = helm or rock or shroom
	local spot, spot_on = walk_spot(me, tool, hit, on, busy, taken)
	Marker.hover(spot, spot_on)
	if ghost ~= nil then
		show_cursor(nil)
	else
		show_cursor(cell, on)
	end
	Furn.show_ghost(ghost, on)
	-- a press and drag with a block draws a line of them (build.lua)
	if tool == "build" then
		Build.pointer(me, hit, over_hud)
	elseif Build.line ~= nil then
		Build.cancel()
	end

	if not UI.tapped or over_hud or not APP.press_world then
		return
	end
	if me.leap ~= nil then
		return
	end
	-- whatever's in hand, a foe under the pointer is there to be hit
	if foe ~= nil then
		Wild.attack(me, foe)
		return
	end
	Wild.chase = nil
	if keeper then
		Wild.talk()
		return
	end
	if helper ~= nil then
		call_helper(helper.id)
		return
	end
	if golem ~= nil then
		Golem.click(golem)
		return
	end
	if cow ~= nil then
		pick_up_cow(cow)
		return
	end
	if person ~= nil then
		pick_up_player(person)
		return
	end
	if sheep ~= nil then
		shear(sheep)
		return
	end
	if hit == nil then
		-- out over the drop: down there is the wilderness
		if tool == "walk" then
			local drop = Wild.drop_at(me, m)
			if drop ~= nil then
				local opts = { "jump", "stay" }
				Choice.ask("jump down into the wilderness?", opts, "leap", drop)
			end
		end
		return
	end
	if tool == "place" then
		if cell ~= nil and ghost ~= nil then
			Station.place_at(cell, on)
		end
		return
	end
	if tool == "walk" then
		if box ~= nil then
			Bag.open_box(box)
			return
		end
		if station ~= nil then
			Station.open_piece(station)
			return
		end
		if canvas ~= nil then
			Paint.click(canvas)
			return
		end
		if breakable ~= nil then
			ask_break(breakable)
			return
		end
		if site ~= nil then
			ask_break_site(site)
			return
		end
		if Carry.is_pinned(APP.my_id) then
			return
		end
		if use ~= nil then
			use_furniture(use, cell)
			return
		end
		if rock then
			sit_on(cell, on, nil)
			return
		end
		if shroom then
			Dig.click(cell, on)
			return
		end
		if helm then
			helm_action()
			return
		end
		if Ships.piloted_by(APP.my_id) ~= nil then
			return -- the keys steer; let go of the helm (B) to walk
		end
		local h = hit.hit
		-- hoisted: a call in the first argument miscompiles (SILT-BUGS.md #1)
		local frame = Ships.get(on)
		if Blocks.get_in(frame, h[1], h[2], h[3] + 1) == 0 then
			if me.anim ~= 0 then
				set_my_anim(0)
			end
			Dig.clear()
			me:walk_to(h[1], h[2], on)
			Marker.sent(h, on)
		end
	elseif cell == nil then
		return
	elseif tool == "plant" then
		farm_action(cell)
	elseif tool == "carry" then
		carry_action(cell, on)
	elseif tool == "build" then
		place_action(cell, on)
	elseif tool == "dig" then
		Dig.click(cell, on)
	end
end

-- The block a walk-tool click would walk onto (`hit`, in frame `on`), for
-- the hover marker: one with room to stand on it, and not a box or the helm
-- (those open or steer). nil if a click wouldn't walk.
function walk_spot(me, tool, hit, on, box, helm)
	if tool ~= "walk" or hit == nil or box ~= nil or helm then
		return nil
	end
	if Ships.piloted_by(APP.my_id) ~= nil then
		return nil
	end
	local h = hit.hit
	local frame = Ships.get(on)
	if Blocks.get_in(frame, h[1], h[2], h[3] + 1) ~= 0 then
		return nil
	end
	return h, on
end

-- The plant tool works on the cell above the soil under the pointer: harvest
-- what grows there, or plant in it.
function plant_cell(hit)
	local h = hit.hit
	local x = h[1]
	local y = h[2]
	local z = h[3] + 1
	if Farm.get(x, y, z) == nil then
		if hit.id ~= 1 and hit.id ~= 2 and hit.id ~= MEADOW then
			return nil -- grass or dirt only
		end
		if Blocks.get(x, y, z) ~= 0 then
			return nil
		end
	end
	local cell = { x, y, z }
	return cell
end

-- Push `event` and say what went wrong, if anything; a reply carrying the
-- bag updates ours. `then_fn(response)` runs on success.
function act(event, payload, verb, then_fn)
	PHX:push(ACTIONS, event, payload, function(status, response)
		if status == "ok" then
			if response ~= nil and response.bag ~= nil then
				Bag.set(response.bag)
			end
			if then_fn ~= nil then
				then_fn(response)
			end
		elseif response ~= nil and response.reason ~= nil then
			add_chat(nil, "can't " .. verb .. ": " .. say_reason(response.reason), C_BAD)
		end
	end)
end

-- The server's reasons, readable.
REASONS = {
	bag_full = "your bag is full",
	not_marbles = "that isn't a bag of marbles",
	wallet_full = "your wallet can't hold any more",
	invalid_amount = "that's not an amount you can use",
	empty_slot = "that pocket's empty",
	no_room = "there's no empty pocket for it",
	no_such_slot = "that pocket isn't there",
	no_room_to_drop = "there's no room to set it down",
	not_in_world = "you're not in the world",
	none_left = "you have none left",
	missing_ingredients = "you don't have what it needs",
	out_of_reach = "too far away",
	hands_full = "your hands are full",
	in_use = "someone has hold of it",
	edge_of_the_world = "that's the edge of the world",
	not_a_canvas = "that isn't a canvas",
	already_painted = "it has its picture already",
	bad_media = "that picture can't be read",
	no_such_media = "that picture's gone",
	not_yours = "it answers to someone else",
	no_such_golem = "it's gone",
	golem_hurt = "it's hurt: take it out of the wilderness first",
	golems_need_ground = "a golem needs solid ground to stand on",
	too_many_golems = "three golems is as many as you can mind in one place",
	busy = "it's busy",
	nothing_to_help_with = "pick up one end of something heavy first",
	no_helm_here = "stand at a ship's helm to steer it",
	someone_else_steers = "someone else is at the helm",
	last_block = "a ship needs at least one block",
	cows_stay_ashore = "cows go ashore or into rooms, not aboard",
	carried = "you're being carried: press a move key over and over to wiggle free",
	already_carried = "someone's already carrying them",
	cannot_carry = "you can't carry that",
	not_carried = "nobody's carrying you",
	the_walls_hold = "that's part of the room",
	no_room_in_a_room = "a hyperdoor can't lead anywhere from inside a room",
	others_holding_it = "someone else has the other end",
	not_a_door = "that isn't a door",
	no_station_near = "you're not near the right station",
	place_or_carry = "it's too big for your bag: build it or carry it",
	occupied = "something's in the way",
	bad_stroke = "that stroke didn't read",
	no_such_step = "nothing's made that way",
	bad_finish = "build it or carry it",
	overencumbered = "it's too heavy to move alone",
	not_empty = "empty it first",
	nothing_to_break = "there's nothing to break",
	already_shorn = "that one's already shorn",
	invalid_target = "that can't be broken",
	nothing_there = "there's nothing there",
	too_far = "too far away",
	in_the_wilderness = "not until you're out of the wilderness",
	too_far_from_the_balloon = "come closer to the balloon first",
	not_hungry = "you're not hurt",
	not_food = "you can't eat that",
	sea_below = "there's only sea below",
	on_the_ground = "there's something under you",
	cannot_dig = "that won't come loose",
	needs_ground = "it needs something to stand on",
	no_doors_here = "a hyperdoor finds nowhere to lead to out here",
}

function say_reason(r)
	return REASONS[r] or tostring(r)
end

-- A cell to send: in the world, or on ship `on` (in its frame).
function cell_payload(cell, on)
	local pos = { cell[1], cell[2], cell[3] }
	local payload = {}
	payload.position = pos
	if on ~= nil then
		payload.on = on
	end
	return payload
end

function farm_action(cell)
	local crop = Farm.get(cell[1], cell[2], cell[3])
	local payload = cell_payload(cell)
	if crop == nil then
		act("plant_action", payload, "plant")
	elseif crop.stage < CROP_RIPE then
		add_chat(nil, "not ripe yet", C_DIM)
	else
		act("harvest_action", payload, "harvest", function(r)
			add_chat(nil, "+1 carrot", C_OK)
		end)
	end
end

function place_action(cell, on)
	local item = APP.build_item
	if item == nil or Bag.count(item) == 0 then
		add_chat(nil, "nothing to build with: dig, or pick from your bag (I)", C_DIM)
		return
	end
	local payload = cell_payload(cell, on)
	payload.item = item
	payload.rot = APP.rot
	-- against a wall, a painting faces out from it
	local info = Furn.item(item)
	if info ~= nil and info.furniture == "painting" and APP.hang ~= nil then
		payload.rot = APP.hang
	end
	act("place_action", payload, "place that", function(r)
		if Bag.count(item) == 0 then
			APP.build_item = Bag.placeable()[1]
		end
	end)
end

-- -- breaking things for their parts (`break_action`): furniture in our
-- arms, empty furniture in reach, old blueprints. Three quarters of what
-- went into it comes back, into the bag or a sack at our feet.

-- Ask first: furniture piece `f`.
function ask_break(f)
	local data = {}
	data.furniture = f.id
	local o = f.origin
	local x, y, z = Ships.frame_pos(f.on, o[1], o[2], o[3])
	data.at = nil
	if x ~= nil then
		local at = { x, y, z + 0.5 }
		data.at = at
	end
	local name = Recipes.pretty(f.kind)
	local opts = { "break", "cancel" }
	Choice.ask("break the " .. name .. " for its parts?", opts, "break", data)
end

-- An old blueprint (from before recipes): everything put in comes back.
function ask_break_site(id)
	local s = Furn.sites[id]
	local data = {}
	data.site = id
	local name = "blueprint"
	if s ~= nil then
		name = Recipes.pretty(s.kind) .. " blueprint"
		local t = s.cs[1]
		local x, y, z = Ships.frame_pos(s.on, t[1], t[2], t[3])
		if x ~= nil then
			local at = { x, y, z + 0.5 }
			data.at = at
		end
	end
	local opts = { "break", "cancel" }
	Choice.ask("take the old " .. name .. " down?", opts, "break", data)
end

-- What's in our arms.
function ask_break_held()
	local data = {}
	local fid = Carry.furniture(APP.my_id)
	local f = Furn.pieces[fid]
	local name = "it"
	if f ~= nil then
		name = "the " .. Recipes.pretty(f.kind)
	end
	local opts = { "break", "cancel" }
	Choice.ask("break " .. name .. " for its parts?", opts, "break", data)
end

-- `data`: {furniture} or {site} or neither (what we hold), and where it
-- is (`at`) for the parts to fly from.
function break_action(data)
	local payload = {}
	if data.furniture ~= nil then
		payload.furniture = data.furniture
	elseif data.site ~= nil then
		payload.site = data.site
	end
	APP.breaking = data.at
	if APP.breaking == nil and APP.me ~= nil then
		local me = APP.me
		local at = { me.x, me.y, me.z + 1.6 }
		APP.breaking = at
	end
	act("break_action", payload, "break it", broken)
end

-- Its parts fly into the bag; what didn't fit is in a sack.
function broken(r)
	local list = r.returned or {}
	local at = APP.breaking
	local text = ""
	for i = 1, #list do
		local it = list[i]
		local name = Recipes.pretty(it[1])
		local part = tostring(it[2]) .. " " .. name
		if text == "" then
			text = part
		else
			text = text .. ", " .. part
		end
		if at ~= nil then
			Fly.launch(it[1], it[2], at[1], at[2], at[3])
		end
	end
	if text == "" then
		text = "nothing"
	end
	local msg = "broken: " .. text .. " back"
	if r.sack ~= nil then
		msg = msg .. " (what didn't fit is in a sack at your feet)"
	end
	add_chat(nil, msg, C_OK)
end

-- Shear a sheep in reach: its wool into the bag.
function shear(sh)
	if not sh.woolly then
		add_chat(nil, "that one's shorn: its wool grows back after a while", C_DIM)
		return
	end
	local payload = {}
	payload.sheep = sh.id
	local at = { sh.x, sh.y, sh.z + 0.8 }
	APP.shearing = at
	act("shear_action", payload, "shear it", sheared)
end

function sheared(r)
	local n = r.wool or 0
	local at = APP.shearing
	if at ~= nil and n > 0 then
		Fly.launch("wool", n, at[1], at[2], at[3])
	end
end

-- Pick up what's in `cell`, or put down what we hold there (furniture
-- turned as R says). The server's `carry` broadcast is what changes our
-- hands, for us as for everyone.
function carry_action(cell, on)
	local payload = cell_payload(cell, on)
	if Carry.of(APP.my_id) ~= nil then
		payload.rot = APP.rot
		act("put_down_action", payload, "put it down")
		return
	end
	act("pick_up_action", payload, "pick that up", function(r)
		if r.how == "gripped" then
			add_chat(nil, "it's heavy: someone has to take the other end (or press H for your golem)", C_DIM)
		elseif r.how == "pocketed" then
			add_chat(nil, "packed into your bag", C_OK)
		end
	end)
end

-- The player (not us) whose body is under the ray, or nil.
function player_under_ray(ox, oy, oz, dx, dy, dz, max_dist)
	local l = sqrt(dx * dx + dy * dy + dz * dz)
	if l < 0.0001 then
		return nil
	end
	dx = dx / l
	dy = dy / l
	dz = dz / l
	local best = nil
	local best_t = max_dist
	for i = 1, #APP.order do
		local av = APP.players[APP.order[i]]
		local cx = av.x - ox
		local cy = av.y - oy
		local cz = av.z + 0.8 - oz
		local t = cx * dx + cy * dy + cz * dz
		local miss = cx * cx + cy * cy + cz * cz - t * t
		if t > 0 and t < best_t and miss < 0.3 then
			best = av
			best_t = t
		end
	end
	return best
end

-- Pick player `av` up over our head. They can wiggle free.
function pick_up_player(av)
	local payload = {}
	payload.player = av.id
	act("pick_up_action", payload, "pick them up", function(r)
		add_chat(nil, "you picked up " .. av.name .. " (G to put them down)", C_OK)
	end)
end

-- Click a bed to lie on it, a seat to sit on it, a hyperdoor (or a room's way out) to go
-- through.
function use_furniture(f, cell)
	if f.kind == "bed" then
		lie_down(f)
	elseif SEATS[f.kind] ~= nil then
		-- facing out of its front (-y, turned with it)
		local rz = Furn.rz(f.rot) - math.pi / 2
		sit_on(cell, f.on, rz)
	else
		door_action(f.id)
	end
end

-- Onto the bed, feet at its foot end; any move key gets us up.
function lie_down(f)
	local me = APP.me
	if Carry.of(APP.my_id) ~= nil then
		add_chat(nil, say_reason("hands_full"), C_DIM)
		return
	end
	local x, y, z = Ships.frame_pos(f.on, f.origin[1], f.origin[2], f.origin[3])
	if x == nil then
		return
	end
	me:teleport(x, y, z + 1)
	me.on = f.on
	set_my_anim(ANIM_LIE)
	send_move()
end

-- Sit on what's in `cell` of frame `on`, facing `rz` in it (nil: the way we
-- came from); any move key gets us up.
function sit_on(cell, on, rz)
	local me = APP.me
	if Carry.of(APP.my_id) ~= nil then
		add_chat(nil, say_reason("hands_full"), C_DIM)
		return
	end
	local frame = Ships.get(on)
	local over = Blocks.get_in(frame, cell[1], cell[2], cell[3] + 1)
	local x, y, z, h = Ships.frame_pos(on, cell[1], cell[2], cell[3])
	if x == nil or over ~= 0 then
		return
	end
	local face = U.atan2(me.y - y, me.x - x)
	if rz ~= nil then
		face = h + rz
	end
	me:teleport(x, y, z + 1)
	me.on = on
	me.heading = face
	set_my_anim(ANIM_SIT)
	send_move()
end

-- Through door `id`; we land where the server says.
function door_action(id)
	APP.door_at = U.clock
	local payload = {}
	payload.furniture = id
	act("door_action", payload, "go through", arrive_through)
end

-- Through a door: at `r.at` in frame `r.on` (a ship or room we may not
-- know yet: then we wait in place for it, as on arriving aboard).
function arrive_through(r)
	local me = APP.me
	if me == nil then
		return
	end
	if me.anim ~= 0 then
		set_my_anim(0)
	end
	local at = r.at
	if r.on == nil or r.on == 0 then
		me:teleport(at[1], at[2], at[3])
	else
		local s = Ships.get(r.on)
		if s ~= nil then
			local x, y, z = Ships.to_world(s, at[1], at[2], at[3])
			me:teleport(x, y, z)
			me.on = r.on
		else
			me:teleport(me.x, me.y, me.z)
			me.on = r.on
			local w = { at[1], at[2], at[3] }
			me.wait = w
		end
	end
	me.heading = r.heading or me.heading
	APP.door_at = U.clock
	local room = Ships.get(r.on)
	if room ~= nil and room.pocket ~= nil then
		add_chat(nil, "in " .. room.pocket .. "'s room", C_ACCENT)
	end
	send_move()
end

-- Walked into a hyperdoor: through it, once in a while.
DOOR_BUMP_GAP = 1.5 -- seconds between goes

function bump_portal(me)
	if not me:driven() or Carry.carrier_of(APP.my_id) ~= nil then
		return
	end
	if APP.door_at ~= nil and U.clock - APP.door_at < DOOR_BUMP_GAP then
		return
	end
	local x = me.x + cos(me.heading) * 0.6
	local y = me.y + sin(me.heading) * 0.6
	local z = me.z + 0.5
	local s = Ships.get(me.on)
	local on = nil
	if s ~= nil then
		x, y, z = Ships.to_local(s, x, y, z)
		on = s.id
	end
	local cx = Blocks.cell(x)
	local cy = Blocks.cell(y)
	local cz = flr(z)
	local id = Furn.at(on, cx, cy, cz)
	if id == nil then
		return
	end
	local f = Furn.pieces[id]
	if f ~= nil and PORTALS[f.kind] then
		door_action(f.id)
	end
end

function pick_up_cow(cow)
	local payload = {}
	payload.cow = cow.id
	act("pick_up_action", payload, "pick it up")
end

function box_action(event, id, slot)
	local payload = {}
	payload.furniture = id
	payload.slot = slot
	act(event, payload, "move that")
end

-- Take the helm we stand at, or let go of the one we hold.
function helm_action()
	act("helm_action", {}, "take the helm", function(r)
		APP.steer = nil
		if r.ship ~= nil then
			APP.me:stop()
			add_chat(nil, "at the helm: W/S ahead and astern, A/D turn, space/C up and down, B to let go", C_DIM)
		else
			add_chat(nil, "you let go of the helm", C_DIM)
		end
	end)
end

-- B: the helm we hold, or the one we stand at.
function helm_pressed(me)
	if Ships.piloted_by(APP.my_id) == nil and Ships.helm_near(me.x, me.y, me.z) == nil then
		add_chat(nil, say_reason("no_helm_here"), C_DIM)
		return
	end
	helm_action()
end

function call_helper(id)
	local payload = {}
	payload.helper = id
	act("call_helper_action", payload, "call for help", function(r)
		add_chat(nil, "your golem is on its way", C_OK)
	end)
end

-- H: the nearest golem of ours, if we're holding one end of something.
function call_nearest_helper(me)
	if Carry.furniture(APP.my_id) == nil then
		add_chat(nil, say_reason("nothing_to_help_with"), C_DIM)
		return
	end
	local best = nil
	local best_d = 0
	for id, h in pairs(Helpers.list) do
		local dx = h.av.x - me.x
		local dy = h.av.y - me.y
		local d = dx * dx + dy * dy
		if Golem.mine(h) and (best == nil or d < best_d) then
			best = id
			best_d = d
		end
	end
	if best ~= nil then
		call_helper(best)
	else
		add_chat(nil, "you've no golem here to help: a clay one's made by hand (the book)", C_DIM)
	end
end

-- Stop carrying: put it down one cell ahead, where we face; on deck, in
-- the ship's frame.
function put_down_ahead()
	local me = APP.me
	local heading = me.heading
	local mx = me.x
	local my = me.y
	local mz = me.z
	local s = Ships.get(me.on)
	if s ~= nil then
		heading = heading - s.h
		local lx, ly, lz = Ships.to_local(s, me.x, me.y, me.z)
		mx = lx
		my = ly
		mz = lz
	end
	local fx = cos(heading)
	local fy = sin(heading)
	local x = Blocks.cell(mx)
	local y = Blocks.cell(my)
	if math.abs(fx) >= math.abs(fy) then
		if fx < 0 then
			x = x - 1
		else
			x = x + 1
		end
	elseif fy < 0 then
		y = y - 1
	else
		y = y + 1
	end
	local z = flr(mz + 0.01)
	local cell = { x, y, z }
	local on = nil
	if s ~= nil then
		on = s.id
	end
	carry_action(cell, on)
end

-- G and the pose button: let go of the helm, put down what we carry, else
-- sit or stand.
function pose_pressed()
	if Ships.piloted_by(APP.my_id) ~= nil then
		helm_action()
	elseif Carry.of(APP.my_id) ~= nil then
		put_down_ahead()
	elseif APP.me.anim ~= 0 then
		set_my_anim(0)
	else
		set_my_anim(ANIM_SIT)
	end
end

-- Sit, lie or stand, and tell everyone.
function set_my_anim(a)
	change_anim(a - APP.me.anim)
end

-- Is `cell` (of the world, or ship `on`'s) within reach of `me`?
function in_reach(me, cell, on)
	local x, y, z = Ships.frame_pos(on, cell[1], cell[2], cell[3] + 0.5)
	if x == nil then
		return false
	end
	local dx = x - me.x
	local dy = y - me.y
	local dz = z - me.z
	return dx * dx + dy * dy + dz * dz <= REACH * REACH
end

-- The outline models (cursor.glb, ghost.glb) span a cell from its base, but
-- blocks draw centred on it, so the outlines sit this much lower to match
-- (DRAW_DZ, util.lua),
-- and a hair higher than that so their bottom doesn't z-fight the ground.
OUTLINE_DZ = -0.5 + 0.0001

-- The outline cube around the targeted cell (of the world, or ship `on`'s),
-- parked far away when there is none (only transforms sync on the web, so
-- it's moved, never re-made).
function show_cursor(cell, on)
	if APP.cursor == nil then
		APP.cursor = make("cursor", 0, 0, -1000, 1)
	end
	local c = APP.cursor
	if cell == nil then
		c.z = -1000
		return
	end
	local x, y, z, rz = Ships.frame_pos(on, cell[1], cell[2], cell[3])
	if x == nil then
		c.z = -1000
		return
	end
	c.x = x
	c.y = y
	c.z = z + OUTLINE_DZ
	c.rz = rz
end

function do_emote(name)
	local me = APP.me
	me:play_emote(name)
	local payload = {}
	payload.emote = name
	PHX:push(LOBBY, "emote", payload)
end

function chat_typing()
	local res = UI.type_into(APP.draft)
	if res == "escape" then
		APP.typing = false
	elseif res == "enter" then
		local body = U.trim(APP.draft.text)
		APP.typing = false
		if body:sub(1, 1) == "/" then
			Account.command(body)
		elseif body ~= "" then
			local payload = {}
			payload.body = body
			if not PHX:push(LOBBY, "new_msg", payload) then
				add_chat(nil, "not connected, message not sent", C_BAD)
			end
		end
	end
end

function change_face(d)
	local me = APP.me
	me:set_face(me.face + d)
	local payload = {}
	payload.face = me.face
	LOBBY.params.face = me.face
	PHX:push(LOBBY, "face", payload)
end

function change_anim(d)
	local me = APP.me
	me:set_anim(me.anim + d)
	local payload = {}
	payload.animation = me.anim
	LOBBY.params.animation = me.anim
	PHX:push(LOBBY, "animation", payload)
end
