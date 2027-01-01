-- world — spawn, and what lies far below the islands. The islands
-- themselves are server data (blocks.lua).

-- Spawn height: the plaza floor's top, before any chunk has arrived.
GROUND_Z = 0
-- the sea, or the wild land, far under every island
BELOW_Z = -44

function world_build()
	world_ground()
end

-- The land itself meshes together as smooth ground: marching cubes over the
-- tiles, so steps and edges turn into 45° slopes. Only the look changes;
-- heights, rays and the server still see whole blocks. (Needs an engine with
-- tileset(), from petrichor64's feat/tilesets.)
function world_ground()
	if tileset ~= nil then
		local land = { "grass", "dirt", "path", "cliff", "moss", "sand", "meadow" }
		local look = { look = "smooth" }
		tileset("ground", land, look)
	end
end

-- What lies far below this universe's islands: "sea" or "land" (the join
-- reply's `kind`).
function world_below(kind)
	if BELOW ~= nil then
		BELOW:kill()
		BELOW = nil
	end
	if kind == "wild" then
		return -- nothing's below the wilderness
	end
	local model = "sea"
	if kind == "land" then
		model = "land"
	end
	BELOW = make(model, 0, 0, BELOW_Z + DRAW_DZ, 1)
end
