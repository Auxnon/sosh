-- calls — voice and video with whoever's in this server's chat.
--
-- The call itself isn't the game's: it's a page of its own (client/web/call.js)
-- that the web page lays over the game (bridge.js). We ask the server for a
-- ticket to it and hand that over; the page asks everyone to agree to what
-- a call gives away (their IP address) before anything else happens. In the
-- apps the button is the app's own.
--
-- The page tells the host, and the host us (by name, soshCall):
--   call_state("joined" | "left")
--   call_frame(handle, w, h, letters)  somebody in the call, small, for the
--                                      live paintings (paint.lua)
-- and we tell it whose frames we'd like: host.call("call_want", "ada,bob").

Calls = {}
Calls.people = {} -- handles in this server's call
Calls.joined = false
Calls.wanted = ""

CALL_LOOK = 0.5 -- seconds between looking who's on a wall near us

function Calls.reset()
	Calls.people = {}
end

-- `call` on server:<id>: who's in it now.
function Calls.heard(p)
	local before = #Calls.people
	Calls.people = p.people or {}
	if before == 0 and #Calls.people > 0 and not Calls.joined and not APP.embedded then
		add_chat(nil, Calls.people[1] .. " is in a call here: /voice to join", C_ACCENT)
	end
end

-- `calls` on server:<id>: the owner turned them on or off.
function Calls.switched(p)
	if APP.server ~= nil then
		APP.server.calls = p.on
	end
	if not APP.embedded then
		if p.on then
			add_chat(nil, "calls are on here", C_DIM)
		else
			add_chat(nil, "the owner turned calls off here", C_DIM)
		end
	end
end

-- Does the server we're in have them?
function Calls.on()
	return APP.server ~= nil and APP.server.calls ~= false
end

function Calls.label()
	if Calls.joined then
		return "in call"
	end
	if #Calls.people > 0 then
		return "call " .. tostring(#Calls.people)
	end
	return "call"
end

-- Can we open one from here?
function Calls.can()
	return APP.web and not APP.embedded and host ~= nil and host.call ~= nil
end

-- Open the call page for `place` ("server:<id>" or "dm:<id>"; nil is here).
function Calls.open(place)
	if not Calls.can() then
		add_chat(nil, "calls open from the chat in the app, or on the web", C_DIM)
		return
	end
	if place == nil then
		if APP.server == nil then
			return
		end
		if not Calls.on() then
			add_chat(nil, "the owner has turned calls off here", C_DIM)
			return
		end
		place = "server:" .. tostring(APP.server.id)
	end
	local p = {}
	p.place = place
	Account.ask("call_ticket", p, function(r)
		host.call("call_open", r.ticket)
	end)
end

-- `calling` on user:<id>: a friend rings.
function Calls.ring(p)
	if APP.embedded then
		return -- the app says so itself
	end
	add_chat(nil, "@" .. p.from .. " is calling you", C_ACCENT)
	if APP.screen == "world" and Calls.can() and not Calls.joined then
		local opts = { "answer", "not now" }
		Choice.ask("@" .. p.from .. " is calling", opts, "ring", p.place)
	end
end

function call_state(s)
	Calls.joined = s == "joined"
	Calls.wanted = ""
	if not Calls.joined then
		Paint.lives = {}
	end
end

function call_frame(handle, w, h, px)
	Paint.live_frame(handle, w, h, px)
end

-- Once a frame: in a call, ask for frames of whoever hangs near us.
function Calls.update(dt)
	if not Calls.joined or host == nil or host.call == nil then
		return
	end
	Calls.t = (Calls.t or 0) - dt
	if Calls.t > 0 then
		return
	end
	Calls.t = CALL_LOOK
	local want = Paint.wanted()
	if want ~= Calls.wanted then
		Calls.wanted = want
		host.call("call_want", want)
	end
end
