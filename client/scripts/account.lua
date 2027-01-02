-- account — signing in, the home screen, and the chat beyond the world.
--
-- The socket starts signed out and can only use `auth:lobby` (sign in, sign
-- up with an emailed code, reset a password). Signing in answers a token;
-- the socket is made again with it (`&token=`) and joins our own
-- `user:<id>`, whose join reply is everything: who we are, the servers and
-- our place in each, friends, conversations, the bag and the character
-- catalog. It also tells us when any of that changes.
--
-- Servers are universes. The home screen lists them: enter one we're a
-- member of (the server moves us there, `enter`), or ask to join the rest.
-- In a server's world its chat is `server:<id>`: everyone's messages, from
-- the world or from the Android app, land in the chat log (said in the
-- world they're also a bubble over the speaker; main.lua).
--
-- Chat commands (tools.lua sends anything starting with / here):
--   /dm @name text       a direct message (/w too)
--   /give @name item [n] items for them, in the server chat; only they can
--                        open it (/open <id>), you can take it back (/unsend)
--   /edit text, /delete  change or remove your latest message
--   /react +1|<3|lol|wow|sad|yay   on the latest message (again: off)
--   /voice               this server's voice and video call
--   /pin                 a sign of the latest message, for your bag
--   /marbles [in | out n] how many in the wallet; bags of them into it, or
--                        n out of it into the bag
--   /friend @name, /accept @name, /unfriend @name, /friends
--   /home                back to the server list
--
-- The engine keeps nothing between runs, so the game signs in each time: on
-- the web the page does it (client/web/signin.js, which remembers people),
-- over our "auth" screen, and hands us the session (web_sign_in).

Account = {}

HOME_MAX_W = 620 -- gui pixels: the home screen's card on a big screen
HOME_MAX_H = 380
HOME_STACK_W = 330 -- narrower than this, friends go under the servers

AUTH_TITLES = {
	login = "sign in",
	register = "make an account",
	confirm = "check your email",
	forgot = "forgot password",
	reset = "new password",
}

function Account.init()
	local a = {}
	a.mode = "login"
	a.email = UI.field("", 64)
	a.password = UI.field("", 64)
	a.handle = UI.field("", 16)
	a.code = UI.field("", 6)
	a.focus = 1
	a.status = ""
	a.status_col = C_DIM
	a.busy = false
	APP.auth = a
	APP.token = nil
	APP.account = nil
	APP.servers = {}
	APP.friends = nil
	APP.server = nil
	APP.friend_field = UI.field("", 16)
	APP.home_focus = false
	APP.home_status = ""
	APP.home_scroll = 0
	USER = nil
	AUTH = nil
	SERVER = nil
end

-- Connect, signed out, and show the sign-in screen.
function Account.start(url)
	APP.url = url
	PHX = Phx.new(url)
	AUTH = PHX:channel("auth:lobby", {})
	-- already signed in? (the Android app's world view signs its socket in
	-- by user agent, and says which server to open)
	AUTH.on_join = function(r)
		PHX:push(AUTH, "whoami", {}, function(status, w)
			if status == "ok" and w.user ~= nil and w.token ~= nil then
				APP.enter_id = w.enter
				-- in the app: it has chat, the creator and the way home
				-- as its own screens, so the HUD leaves them out
				APP.embedded = w.app == true
				Account.signed_in(w)
			end
		end)
	end
	PHX:connect()
	APP.screen = "auth"
end

-- Signed in: connect again with the token and join our own channel.
function Account.signed_in(session)
	APP.token = session.token
	APP.account = session.user
	APP.auth.password.text = ""
	APP.auth.code.text = ""
	if PHX ~= nil then
		PHX:disconnect()
	end
	local url = APP.url .. "&token=" .. session.token
	PHX = Phx.new(url)
	USER = PHX:channel("user:" .. tostring(session.user.id), {})
	Account.bind_user(USER)
	PHX:connect()
	APP.screen = "home"
	APP.home_status = "signing in..."
end

-- Called by the page (soshCall): it signs people in, so our own form stays
-- out of its way...
function web_signin_here(on)
	APP.page_signin = on == true
end

-- ...and this is who did.
function web_sign_in(token, id, handle)
	if type(token) ~= "string" or APP.url == nil or APP.screen ~= "auth" then
		return
	end
	local user = {}
	user.id = flr(id)
	user.handle = handle
	local session = {}
	session.token = token
	session.user = user
	Account.signed_in(session)
end

function Account.sign_out()
	if USER ~= nil and USER.joined then
		PHX:push(USER, "logout", {})
	end
	if APP.screen == "world" then
		Account.leave_world()
	end
	if PHX ~= nil then
		PHX:disconnect()
	end
	APP.token = nil
	APP.account = nil
	USER = nil
	Account.start(APP.url)
end

function Account.bind_user(ch)
	ch.on_join = function(r)
		APP.account = r.user
		APP.servers = r.servers or {}
		APP.friends = r.friends
		APP.catalog = r.catalog
		APP.convos = r.conversations or {}
		Bag.set(r.bag or {})
		Bag.wallet = r.wallet or 0
		APP.home_status = ""
		if APP.me ~= nil then
			APP.me:set_character(r.user.character)
		end
		-- the recipes we're partway through, and the stations near us
		Recipes.fetch()
		-- the app asked for a server: straight in (not in book mode, which
		-- never joins a universe)
		if APP.enter_id ~= nil and APP.screen == "home" and not APP.book_mode then
			local want = APP.enter_id
			APP.enter_id = nil
			for i = 1, #APP.servers do
				if APP.servers[i].id == want then
					server_clicked(APP.servers[i])
				end
			end
		end
	end
	ch.on_error = function(r)
		-- a dead token: sign in again
		APP.auth.status = "signed out"
		APP.auth.status_col = C_BAD
		Account.start(APP.url)
	end
	ch.on["servers"] = function(p)
		Account.refresh("servers")
	end
	ch.on["friends"] = function(p)
		Account.refresh("friends")
	end
	ch.on["shelf"] = Paint.arrived
	ch.on["calling"] = Calls.ring
	ch.on["bag"] = function(p)
		Bag.set(p.bag)
	end
	ch.on["wallet"] = function(p)
		Bag.wallet = p.wallet
	end
	ch.on["crafting"] = on_crafting
	ch.on["stations"] = on_stations
	-- the item in hand, chosen in another of our clients (the app's pockets)
	ch.on["hold"] = function(p)
		APP.held_sent = p.item
		if p.item ~= nil then
			pick_build_item(p.item)
		end
	end
	ch.on["character"] = function(p)
		APP.account.character = p.character
		if APP.me ~= nil then
			APP.me:set_character(p.character)
		end
	end
	ch.on["dm"] = function(p)
		local m = p.message
		local who = "@" .. p.from.handle
		if m ~= nil and m.body ~= "" then
			add_chat("[dm] " .. who, m.body, C_ACCENT)
		end
		if m ~= nil and m.gift ~= nil then
			add_chat(nil, who .. " sent you a gift: /open " .. tostring(m.id), C_ACCENT)
		end
	end
	ch.on["gift"] = function(p)
		if APP.server == nil then
			add_chat(nil, "@" .. p.from.handle .. " sent you a gift: /open " .. tostring(p.message_id), C_ACCENT)
		end
	end
	ch.on["removed"] = function(p)
		if APP.server ~= nil and APP.server.id == p.server_id and APP.screen == "world" then
			Account.leave_world()
			APP.home_status = "you're no longer a member of that server"
		end
		Account.refresh("servers")
	end
end

-- `crafting` and `stations` pushes (recipes.lua).
function on_crafting(p)
	Recipes.got_crafting(p.crafting)
end

function on_stations(p)
	Recipes.got_stations(p.stations)
end

-- Ask again for a list that changed.
function Account.refresh(what)
	if USER == nil or not USER.joined then
		return
	end
	PHX:push(USER, what, {}, function(status, r)
		if status ~= "ok" then
			return
		end
		if what == "servers" then
			APP.servers = r.servers
		elseif what == "friends" then
			APP.friends = r
		end
	end)
end

-- Do something on our own channel; `done(response)` on success, else the
-- reason in the chat log (or the home screen's status).
function Account.ask(event, payload, done)
	if USER == nil or not USER.joined then
		Account.say("not connected", C_BAD)
		return
	end
	PHX:push(USER, event, payload, function(status, r)
		if status == "ok" then
			if done ~= nil then
				done(r)
			end
		else
			local why = "failed"
			if r ~= nil and r.message ~= nil then
				why = r.message
			elseif r ~= nil and r.reason ~= nil then
				why = r.reason
			end
			Account.say(event .. ": " .. tostring(why), C_BAD)
		end
	end)
end

function Account.say(text, col)
	if APP.screen == "world" then
		add_chat(nil, text, col or C_DIM)
	else
		APP.home_status = text
	end
end

-- ---------------------------------------------------------------------------
-- the sign-in screen

function auth_fields(mode)
	if mode == "login" then
		return { "email", "password" }
	elseif mode == "register" then
		return { "email", "handle", "password" }
	elseif mode == "confirm" then
		return { "email", "code" }
	elseif mode == "forgot" then
		return { "email" }
	end
	return { "email", "code", "password" }
end

FIELD_LABELS = {
	email = "email",
	password = "password (10+ characters)",
	handle = "handle: what everyone sees",
	code = "6-digit code from the email",
}

function auth_screen()
	PHX:update()
	CAM.az = CAM.az + 0.0015
	place_camera(0, 0, GROUND_Z)
	if APP.page_signin then
		return
	end

	local a = APP.auth
	local fields = auth_fields(a.mode)
	local w = 300
	local h = 70 + #fields * 38 + 40
	local x = flr((gui.w - w) / 2)
	local y = flr((gui.h - h) / 2)
	UI.panel(x, y, w, h)
	UI.text("sosh", x + PAD * 3, y + PAD * 3, C_ACCENT)
	UI.text(AUTH_TITLES[a.mode], x + PAD * 3 + 48, y + PAD * 3, C_TEXT)

	local fx = x + PAD * 3
	local fw = w - PAD * 6
	local fy = y + 26
	if a.focus > #fields then
		a.focus = 1
	end
	for i = 1, #fields do
		local name = fields[i]
		local f = a[name]
		local shown = f
		if name == "password" then
			shown = UI.field(string.rep("*", #f.text), 64)
		end
		if UI.draw_field(FIELD_LABELS[name], shown, fx, fy, fw, a.focus == i) then
			a.focus = i
		end
		fy = fy + 38
	end

	local go_label = "sign in"
	if a.mode == "register" then
		go_label = "sign up"
	elseif a.mode == "confirm" then
		go_label = "confirm"
	elseif a.mode == "forgot" then
		go_label = "send code"
	elseif a.mode == "reset" then
		go_label = "set it"
	end
	local by = y + h - PAD * 3 - 18
	local go = UI.button(go_label, x + w - PAD * 3 - 80, by, 80, 18)

	-- the other modes, as links along the bottom
	local lx = fx
	local links = {}
	if a.mode == "login" then
		links = { "register", "forgot" }
	elseif a.mode == "register" then
		links = { "login", "confirm" }
	elseif a.mode == "confirm" then
		links = { "login", "resend" }
	else
		links = { "login" }
	end
	local link_labels = {
		register = "new here?",
		forgot = "forgot?",
		login = "sign in",
		confirm = "have a code?",
		resend = "send again",
	}
	for i = 1, #links do
		local label = link_labels[links[i]]
		local lw = UI.text_w(label) + 8
		if UI.button(label, lx, by, lw, 18) then
			if links[i] == "resend" then
				auth_push("resend")
			else
				a.mode = links[i]
				a.focus = 1
				a.status = ""
			end
		end
		lx = lx + lw + 4
	end
	if a.status ~= "" then
		UI.text(a.status, fx, y + h - PAD * 3 - 34, a.status_col)
	end

	local field_name = fields[a.focus]
	local res = UI.type_into(a[field_name])
	if key("tab", true) then
		a.focus = a.focus % #fields + 1
	end
	if res == "enter" then
		if a.focus < #fields then
			a.focus = a.focus + 1
		else
			go = true
		end
	end
	if go and not a.busy then
		auth_push(a.mode)
	end
end

function auth_push(mode)
	local a = APP.auth
	if not AUTH.joined then
		a.status = "connecting..."
		a.status_col = C_DIM
		return
	end
	local payload = {}
	payload.email = U.trim(a.email.text)
	if mode == "login" or mode == "register" or mode == "reset" then
		payload.password = a.password.text
	end
	if mode == "register" then
		payload.handle = U.trim(a.handle.text)
	end
	if mode == "confirm" or mode == "reset" then
		payload.code = U.trim(a.code.text)
	end
	a.busy = true
	a.status = "..."
	a.status_col = C_DIM
	PHX:push(AUTH, mode, payload, function(status, r)
		a.busy = false
		if status == "ok" then
			if r.token ~= nil then
				a.status = ""
				Account.signed_in(r)
			elseif mode == "register" or mode == "resend" then
				a.mode = "confirm"
				a.focus = 2
				a.status = "we emailed you a code"
				a.status_col = C_OK
			elseif mode == "forgot" then
				a.mode = "reset"
				a.focus = 2
				a.status = "if that's an account, a code is on its way"
				a.status_col = C_OK
			end
		else
			a.status = auth_error(r)
			a.status_col = C_BAD
			if r ~= nil and r.reason == "unconfirmed" then
				a.mode = "confirm"
				a.focus = 2
			end
		end
	end)
end

AUTH_ERRORS = {
	bad_login = "wrong email or password",
	unconfirmed = "confirm your email first: we sent a new code",
	bad_code = "that code didn't work",
	rate_limited = "too many tries: wait a few minutes",
}

function auth_error(r)
	if r == nil then
		return "failed"
	end
	if r.message ~= nil then
		return r.message
	end
	return AUTH_ERRORS[r.reason] or tostring(r.reason)
end

-- ---------------------------------------------------------------------------
-- the home screen: servers and friends

STATUS_LABELS = {
	member = "enter",
	pending = "asked",
	invited = "accept",
	banned = "banned",
}

function home_screen()
	PHX:update()
	CAM.az = CAM.az + 0.0015
	place_camera(0, 0, GROUND_Z)

	-- the whole screen on a small one; on a big one a card in the middle,
	-- so the list doesn't stretch across it
	local w = gui.w - 16
	local h = gui.h - 12
	if w > HOME_MAX_W then
		w = HOME_MAX_W
	end
	if h > HOME_MAX_H then
		h = HOME_MAX_H
	end
	local x = flr((gui.w - w) / 2)
	local y = flr((gui.h - h) / 2)
	UI.panel(x, y, w, h)
	local me = APP.account
	UI.text("sosh", x + PAD * 2, y + PAD * 2, C_ACCENT)
	if me ~= nil then
		UI.text("@" .. me.handle, x + PAD * 2 + 40, y + PAD * 2, C_TEXT)
	end
	if UI.button("look", x + w - 82, y + 4, 38, 14) then
		Creator.open()
	end
	if UI.button("out", x + w - 42, y + 4, 36, 14) then
		Account.sign_out()
		return
	end

	-- side by side, or on a narrow screen (a phone held upright) friends
	-- under the servers
	local stacked = w < HOME_STACK_W
	local col_w = flr(w * 0.6)
	local list_end = y + h - 14
	if stacked then
		col_w = w - PAD * 4
		list_end = y + flr(h * 0.55)
	end
	local sx = x + PAD * 2
	local top = y + 24
	UI.text("worlds", sx, top, C_DIM)
	if UI.button("+ make your own", sx + 56, top - 4, 15 * CH + 10, 13) then
		new_world_open()
		return
	end
	local rows = home_servers()
	local ry = top + LH + 4
	-- a page at a time, if they don't fit
	local fit_rows = flr((list_end - ry) / 15)
	if fit_rows < 1 then
		fit_rows = 1
	end
	local first = 1
	if #rows > fit_rows then
		local pages = math.ceil(#rows / fit_rows)
		if APP.home_scroll >= pages then
			APP.home_scroll = pages - 1
		end
		local px = sx + col_w - 48
		if UI.button("<", px, top - 4, 20, 13) and APP.home_scroll > 0 then
			APP.home_scroll = APP.home_scroll - 1
		end
		if UI.button(">", px + 24, top - 4, 20, 13) and APP.home_scroll < pages - 1 then
			APP.home_scroll = APP.home_scroll + 1
		end
		first = APP.home_scroll * fit_rows + 1
	end
	local name_w = col_w - 44 - 50
	local name_chars = flr(name_w / CH)
	for i = first, math.min(#rows, first + fit_rows - 1) do
		local s = rows[i]
		local label = STATUS_LABELS[s.status or ""] or "join"
		if s.status == nil and s.policy ~= "open" then
			label = "ask"
		end
		local name = s.name
		if #name > name_chars then
			name = name:sub(1, name_chars)
		end
		UI.text(name, sx, ry + 3, C_TEXT)
		local count = tostring(s.members or 0)
		UI.text(count, sx + name_w + 4, ry + 3, C_DIM)
		-- ours: its settings
		if s.role == "owner" and UI.button("*", sx + col_w - 64, ry, 13, 13) then
			new_world_open(s)
			return
		end
		if UI.button(label, sx + col_w - 48, ry, 44, 13) then
			server_clicked(s)
		end
		ry = ry + 15
	end

	-- friends, on the right (or below)
	local fx = sx + col_w + PAD
	local ftop = top
	if stacked then
		fx = sx
		ftop = ry + 6
	end
	local fw = x + w - fx - PAD * 2
	UI.text("friends", fx, ftop, C_DIM)
	local fy = ftop + LH + 2
	local f = APP.friends
	if f ~= nil then
		fy = friend_rows(f.incoming or {}, "asks", fx, fy, fw, true)
		fy = friend_rows(f.friends or {}, nil, fx, fy, fw, false)
		fy = friend_rows(f.outgoing or {}, "asked", fx, fy, fw, false)
	end
	local ay = y + h - 50
	local field_label = "add friend"
	if fw < #field_label * CH + 36 then
		field_label = "friend"
	end
	if UI.draw_field(field_label, APP.friend_field, fx, ay, fw, APP.home_focus) then
		APP.home_focus = true
	end
	local add = UI.button("add", fx + fw - 30, ay, 30, 11)
	if APP.home_focus then
		local res = UI.type_into(APP.friend_field)
		if res == "enter" then
			add = true
		elseif res == "escape" then
			APP.home_focus = false
		end
	end
	if add then
		local handle = U.trim(APP.friend_field.text)
		handle = handle:gsub("^@", "")
		if handle ~= "" then
			local p = {}
			p.handle = handle
			Account.ask("friend_add", p, function(r)
				APP.home_status = "asked @" .. handle
			end)
			APP.friend_field.text = ""
		end
	end

	if APP.home_status ~= "" then
		local status = APP.home_status
		local fit = flr((w - PAD * 4) / CH)
		if #status > fit then
			status = status:sub(1, fit)
		end
		UI.text(status, sx, y + h - 12, C_DIM)
	end
end

-- The worlds we're in (or asked into) first, then the rest, as listed.
function home_servers()
	local all = APP.servers or {}
	local out = {}
	for i = 1, #all do
		if all[i].status ~= nil and all[i].status ~= "banned" then
			table.insert(out, all[i])
		end
	end
	for i = 1, #all do
		if all[i].status == nil or all[i].status == "banned" then
			table.insert(out, all[i])
		end
	end
	return out
end

-- ---------------------------------------------------------------------------
-- making a world of our own (Sosh.Servers.create)

WORLD_POLICIES = { "open", "friends", "approval" }
WORLD_POLICY_LABELS = {
	open = "anyone",
	friends = "friends",
	approval = "by asking",
}
WORLD_CALLS = { "on", "off" }
WORLD_CALL_LABELS = { on = "on", off = "off" }
WORLD_KINDS = { "sea", "land" }
WORLD_KIND_LABELS = { sea = "the sea", land = "wild land" }
WORLD_WHY = {
	too_many_worlds = "you've made as many worlds as you can",
	world_full = "the grid is full for now",
	invalid = "that name won't do",
}

-- `s`: one of ours whose settings to change, or nil for a new one.
function new_world_open(s)
	local n = {}
	n.name = UI.field("", 32)
	n.about = UI.field("", 200)
	n.policy = 1
	n.calls = 1
	if s ~= nil then
		if s.calls == false then
			n.calls = 2
		end
		n.id = s.id
		n.name = UI.field(s.name, 32)
		n.about = UI.field(s.description or "", 200)
		for i = 1, #WORLD_POLICIES do
			if WORLD_POLICIES[i] == s.policy then
				n.policy = i
			end
		end
	end
	n.kind = 1
	n.focus = 1
	n.status = ""
	n.busy = false
	APP.new_world = n
	APP.screen = "new_world"
end

-- A row of choices; which one's on after this frame.
function choices(label, list, labels, on, x, y)
	UI.text(label, x, y, C_DIM)
	local cx = x
	for i = 1, #list do
		local text = labels[list[i]]
		local w = UI.text_w(text) + 10
		local tone = nil
		if i == on then
			tone = "on"
		end
		if UI.button(text, cx, y + LH + 2, w, 15, tone) then
			on = i
		end
		cx = cx + w + 4
	end
	return on
end

function new_world_screen()
	PHX:update()
	CAM.az = CAM.az + 0.0015
	place_camera(0, 0, GROUND_Z)
	local n = APP.new_world
	local w = math.min(320, gui.w - 16)
	local h = 210
	local x = flr((gui.w - w) / 2)
	local y = flr((gui.h - h) / 2)
	UI.panel(x, y, w, h)
	local title = "make a world"
	local go_label = "make it"
	if n.id ~= nil then
		title = "world settings"
		go_label = "save"
	end
	UI.text(title, x + PAD * 3, y + PAD * 3, C_ACCENT)
	local fx = x + PAD * 3
	local fw = w - PAD * 6
	local fy = y + 26
	if UI.draw_field("name", n.name, fx, fy, fw, n.focus == 1) then
		n.focus = 1
	end
	if UI.draw_field("what it's about (or nothing)", n.about, fx, fy + 36, fw, n.focus == 2) then
		n.focus = 2
	end
	n.policy = choices("who can come in", WORLD_POLICIES, WORLD_POLICY_LABELS, n.policy, fx, fy + 74)
	if n.id == nil then
		n.kind = choices("under its islands", WORLD_KINDS, WORLD_KIND_LABELS, n.kind, fx, fy + 106)
	else
		n.calls = choices("voice and video calls", WORLD_CALLS, WORLD_CALL_LABELS, n.calls, fx, fy + 106)
	end
	if n.status ~= "" then
		UI.text(n.status, fx, y + h - 40, C_BAD)
	end
	local by = y + h - PAD * 3 - 18
	if UI.button("back", fx, by, 50, 18) then
		APP.screen = "home"
		return
	end
	local go = UI.button(go_label, x + w - PAD * 3 - 80, by, 80, 18, "go")
	if key("tab", true) then
		n.focus = 3 - n.focus
	end
	local f = n.name
	if n.focus == 2 then
		f = n.about
	end
	local res = UI.type_into(f)
	if res == "enter" then
		go = true
	elseif res == "escape" then
		APP.screen = "home"
		return
	end
	if go and not n.busy then
		new_world_make(n)
	end
end

function new_world_make(n)
	if USER == nil or not USER.joined then
		n.status = "not connected"
		return
	end
	local p = {}
	p.name = U.trim(n.name.text)
	p.description = U.trim(n.about.text)
	p.policy = WORLD_POLICIES[n.policy]
	local event = "server_create"
	if n.id ~= nil then
		event = "server_update"
		p.id = n.id
		p.calls = n.calls == 1
	else
		p.kind = WORLD_KINDS[n.kind]
	end
	n.busy = true
	n.status = ""
	PHX:push(USER, event, p, function(status, r)
		n.busy = false
		if status == "ok" then
			APP.screen = "home"
			APP.home_scroll = 0
			if n.id ~= nil then
				APP.home_status = "saved"
			else
				APP.home_status = "made " .. r.server.name .. ": enter it whenever you like"
			end
			Account.refresh("servers")
			return
		end
		n.status = "that didn't work"
		if r ~= nil then
			n.status = r.message or WORLD_WHY[r.reason or ""] or tostring(r.reason)
		end
	end)
end

function friend_rows(list, note, x, y, w, incoming)
	for i = 1, #list do
		local u = list[i]
		local label = "@" .. u.handle
		if note ~= nil then
			label = label .. " " .. note
		end
		local fit = flr((w - 34) / CH)
		if incoming and #label > fit then
			label = label:sub(1, fit)
		end
		UI.text(label, x, y + 3, C_TEXT)
		if incoming then
			if UI.button("y", x + w - 30, y, 14, 13) then
				local p = {}
				p.handle = u.handle
				Account.ask("friend_accept", p)
			end
			if UI.button("n", x + w - 14, y, 14, 13) then
				local p = {}
				p.handle = u.handle
				Account.ask("friend_remove", p)
			end
		end
		y = y + 15
	end
	return y
end

function server_clicked(s)
	local p = {}
	p.id = s.id
	if s.status == "member" then
		Account.ask("enter", p, function(r)
			Account.enter(s, r.universe)
		end)
	elseif s.status == "banned" then
		APP.home_status = "you're banned from " .. s.name
	else
		Account.ask("join_server", p, function(r)
			if r.status == "member" then
				APP.home_status = "joined " .. s.name
			else
				APP.home_status = "asked to join " .. s.name .. ": someone there has to let you in"
			end
			Account.refresh("servers")
		end)
	end
end

-- ---------------------------------------------------------------------------
-- a server's world and chat

function Account.enter(s, u)
	APP.server = s
	APP.chat = {}
	APP.screen = "world"
	APP.tool = "walk"
	CAM.az = 0.6
	SERVER = PHX:channel("server:" .. tostring(s.id), {})
	SERVER.on_join = function(r)
		if r.server ~= nil then
			s.calls = r.server.calls
		end
		local list = r.messages or {}
		for i = 1, #list do
			chat_message(list[i], true)
		end
		local now = {}
		now.people = r.call
		Calls.heard(now)
		add_chat(nil, "in " .. s.name .. " (" .. universe_name(u) .. ")", C_OK)
	end
	Calls.reset()
	SERVER.on["call"] = Calls.heard
	SERVER.on["calls"] = Calls.switched
	SERVER.on["message"] = function(m)
		chat_message(m, false)
	end
	SERVER.on["gift"] = function(m)
		gift_settled(m)
	end
	SERVER.on["edited"] = function(p)
		local l = chat_line(p.id)
		if l ~= nil then
			l.raw = p.body
			l.edited = true
			chat_dress(l)
		end
	end
	-- a message's links were looked up (Sosh.Embeds): a link's shape on its
	-- line, unless it carries a picture or cart
	SERVER.on["embeds"] = function(p)
		local l = chat_line(p.id)
		if l ~= nil and (l.media == nil or l.media.kind == "link") then
			l.media = Media.from_embeds(p.embeds)
			l.pane_cols = nil
		end
	end
	SERVER.on["deleted"] = function(p)
		for i = #APP.chat, 1, -1 do
			if APP.chat[i].id == p.id then
				table.remove(APP.chat, i)
			end
		end
	end
	SERVER.on["reactions"] = function(p)
		local l = chat_line(p.id)
		if l ~= nil then
			l.reactions = p.reactions
			chat_dress(l)
		end
	end
	SERVER.on["pins"] = function(p)
		local l = chat_line(p.id)
		if l ~= nil then
			l.pins = p.pins
			chat_dress(l)
		end
	end
	SERVER.on["removed"] = function(p)
		Account.leave_world()
		APP.home_status = "you're no longer a member of " .. s.name
	end
	PHX:open(SERVER)
	enter_universe(u)
end

function Account.leave_world()
	if LOBBY ~= nil then
		PHX:leave(LOBBY)
		LOBBY = nil
	end
	if ACTIONS ~= nil then
		PHX:leave(ACTIONS)
		ACTIONS = nil
	end
	if SERVER ~= nil then
		PHX:leave(SERVER)
		SERVER = nil
	end
	clear_world()
	if not APP.book_mode then
		Book.close()
	end
	if APP.me ~= nil then
		APP.me:remove()
		APP.me = nil
	end
	APP.my_id = nil
	APP.server = nil
	APP.typing = false
	APP.screen = "home"
	Account.refresh("servers")
end

-- A message of the server's chat into the log. From the world it was
-- already a bubble over them; the log is where everyone's goes.
function chat_message(m, old)
	local who = "?"
	if m.author ~= nil then
		who = m.author.handle
	end
	local col = C_TEXT
	if m.author ~= nil then
		col = U.hex_for(who)
	end
	local media = m.media
	if media == nil then
		media = Media.from_embeds(m.embeds)
	end
	if (m.body ~= nil and m.body ~= "") or media ~= nil then
		local l = add_chat(who, m.body, col, media)
		l.id = m.id
		l.who = who
		l.raw = m.body or ""
		l.edited = m.edited_at ~= nil
		l.reactions = m.reactions
		l.pins = m.pins
		chat_dress(l)
	end
	if m.gift ~= nil then
		local to = "someone"
		if m.gift.to ~= nil then
			to = "@" .. m.gift.to.handle
		end
		local line = who .. " left a gift for " .. to
		if m.gift.to ~= nil and APP.account ~= nil and m.gift.to.handle == APP.account.handle and m.gift.state == "sealed" then
			line = line .. ": /open " .. tostring(m.id)
		elseif m.gift.state ~= "sealed" then
			line = line .. " (" .. m.gift.state .. ")"
		end
		add_chat(nil, line, C_ACCENT)
	end
end

-- The emoji reactions are, as the game's font can write them.
REACTION_WORDS = {}
REACTION_WORDS["👍"] = "+1"
REACTION_WORDS["❤️"] = "<3"
REACTION_WORDS["😂"] = "lol"
REACTION_WORDS["😮"] = "wow"
REACTION_WORDS["😢"] = "sad"
REACTION_WORDS["🎉"] = "yay"

function chat_line(id)
	for i = #APP.chat, 1, -1 do
		if APP.chat[i].id == id then
			return APP.chat[i]
		end
	end
	return nil
end

-- A message line's text: what it says, then (edited), reactions and pins.
function chat_dress(l)
	local t = l.raw or ""
	if l.edited then
		t = t .. " (edited)"
	end
	local rs = l.reactions or {}
	for i = 1, #rs do
		local word = REACTION_WORDS[rs[i].emoji] or "?"
		local n = #rs[i].users
		t = t .. " [" .. word
		if n > 1 then
			t = t .. " " .. tostring(n)
		end
		t = t .. "]"
	end
	if l.pins ~= nil and l.pins > 0 then
		t = t .. " [pinned]"
	end
	l.body = t
	-- chatpane.lua lays it out again
	l.pane_cols = nil
end

-- The latest message line in the log, ours only if `mine`.
function chat_latest(mine)
	local me = nil
	if APP.account ~= nil then
		me = APP.account.handle
	end
	for i = #APP.chat, 1, -1 do
		local l = APP.chat[i]
		if l.id ~= nil and (not mine or l.who == me) then
			return l
		end
	end
	return nil
end

-- Push `event` about message line `l` to the server's chat.
function chat_act(event, p, done)
	if SERVER == nil then
		add_chat(nil, "only in a server", C_DIM)
		return
	end
	PHX:push(SERVER, event, p, function(status, r)
		if status ~= "ok" then
			local why = "failed"
			if r ~= nil and r.reason ~= nil then
				why = r.reason
			end
			add_chat(nil, event .. ": " .. why, C_BAD)
		elseif done ~= nil then
			done(r)
		end
	end)
end

function gift_settled(m)
	if m.gift == nil then
		return
	end
	local to = "someone"
	if m.gift.to ~= nil then
		to = "@" .. m.gift.to.handle
	end
	add_chat(nil, "the gift for " .. to .. " was " .. m.gift.state, C_DIM)
end

-- ---------------------------------------------------------------------------
-- chat commands

CALL_USAGE = "/call book_open | book_close | book_search <text> | book_show <item> | book_mode true|false"

-- `/call <name> <rest>`: one of the book's host calls, by hand. Only those
-- five; the rest of the line is the one argument (a boolean for book_mode).
function Account.call_book(name, rest)
	if name == "book_open" then
		book_open()
	elseif name == "book_close" then
		book_close()
	elseif name == "book_search" then
		book_search(rest)
	elseif name == "book_show" then
		book_show(rest)
	elseif name == "book_mode" then
		local on = rest == "true" or rest == "on" or rest == "1"
		book_mode(on)
	else
		add_chat(nil, CALL_USAGE, C_DIM)
	end
end

-- `text` began with /: true if it was one of ours.
function Account.command(text)
	local words = U.words(text)
	local cmd = words[1]
	local who = nil
	if words[2] ~= nil then
		local stripped = words[2]:gsub("^@", "")
		who = stripped
	end

	if cmd == "/share" then
		if Web.can_share() then
			Web.pick()
		elseif APP.web then
			add_chat(nil, "not ready to share yet: try again in a moment", C_DIM)
		else
			add_chat(nil, "share pictures from the web or the app: drop one on the page", C_DIM)
		end
		return true
	end
	if cmd == "/home" then
		Account.leave_world()
		return true
	end
	-- the calls an app hosting us would make (book.lua), typed:
	-- /call book_open, /call book_search be, /call book_show bed,
	-- /call book_mode true
	if cmd == "/call" then
		local rest = text:match("^%S+%s+%S+%s+(.+)$") or ""
		Account.call_book(words[2], rest)
		return true
	end
	-- the server's voice and video call
	if cmd == "/voice" then
		Calls.open(nil)
		return true
	end
	-- the book itself
	if cmd == "/book" then
		Book.toggle()
		return true
	end
	if cmd == "/edit" or cmd == "/delete" then
		local l = chat_latest(true)
		if l == nil then
			add_chat(nil, "nothing of yours to " .. cmd:sub(2), C_DIM)
			return true
		end
		local p = {}
		p.id = l.id
		if cmd == "/edit" then
			p.body = text:match("^%S+%s+(.+)$")
			if p.body == nil then
				add_chat(nil, "/edit new text (for your latest message)", C_DIM)
				return true
			end
		end
		chat_act(cmd:sub(2), p, nil)
		return true
	end
	if cmd == "/react" then
		local l = chat_latest(false)
		local emoji = nil
		for e, word in pairs(REACTION_WORDS) do
			if word == words[2] then
				emoji = e
			end
		end
		if l == nil or emoji == nil then
			add_chat(nil, "/react +1, <3, lol, wow, sad or yay (on the latest message)", C_DIM)
			return true
		end
		-- again takes it off
		local on = true
		local rs = l.reactions or {}
		for i = 1, #rs do
			if rs[i].emoji == emoji then
				for j = 1, #rs[i].users do
					if APP.account ~= nil and rs[i].users[j] == APP.account.id then
						on = false
					end
				end
			end
		end
		local p = {}
		p.id = l.id
		p.emoji = emoji
		p.on = on
		chat_act("react", p, nil)
		return true
	end
	if cmd == "/pin" then
		local l = chat_latest(false)
		if l == nil then
			add_chat(nil, "no message to pin", C_DIM)
			return true
		end
		local p = {}
		p.id = l.id
		chat_act("pin", p, function(r)
			add_chat(nil, "a sign of it is in your bag: place it like furniture", C_OK)
		end)
		return true
	end
	if cmd == "/marbles" then
		if words[2] == "in" then
			Bag.deposit_all()
		elseif words[2] == "out" then
			local n = flr(tonumber(words[3] or "") or 0)
			if n < 1 then
				add_chat(nil, "/marbles out <how many>", C_DIM)
			else
				Bag.withdraw(n)
			end
		else
			add_chat(nil, tostring(Bag.wallet or 0) .. " marbles in your wallet (/marbles in, /marbles out n)", C_DIM)
		end
		return true
	end
	if cmd == "/dm" or cmd == "/w" then
		if who == nil or words[3] == nil then
			add_chat(nil, "/dm @name message", C_DIM)
			return true
		end
		local body = text:match("^%S+%s+%S+%s+(.+)$") or ""
		local p = {}
		p.handle = who
		p.body = body
		Account.ask("dm_post", p, function(r)
			add_chat("[dm] to @" .. who, body, C_DIM)
		end)
		return true
	end
	if cmd == "/give" then
		local item = words[3]
		local n = 1
		if words[4] ~= nil then
			n = flr(tonumber(words[4]) or 1)
		end
		if who == nil or item == nil or SERVER == nil then
			add_chat(nil, "/give @name item [count], in a server", C_DIM)
			return true
		end
		local gift = {}
		gift.item = item
		gift.count = n
		gift.to = who
		local p = {}
		p.body = "@" .. who
		p.gift = gift
		PHX:push(SERVER, "post", p, function(status, r)
			if status ~= "ok" then
				local why = "failed"
				if r ~= nil and r.reason ~= nil then
					why = r.reason
				end
				add_chat(nil, "gift not sent: " .. why, C_BAD)
			else
				add_chat(nil, "sent " .. tostring(n) .. " " .. item .. " to @" .. who .. " (/unsend " .. tostring(r.message.id) .. " to take it back)", C_DIM)
			end
		end)
		return true
	end
	if cmd == "/open" or cmd == "/unsend" then
		local id = flr(tonumber(words[2] or "") or 0)
		local p = {}
		p.id = id
		local event = "claim"
		if cmd == "/unsend" then
			event = "cancel"
		end
		Account.ask(event, p, function(r)
			local g = r.message.gift
			if g ~= nil and g.item ~= nil then
				add_chat(nil, tostring(g.count) .. " " .. g.item .. ": in your bag", C_OK)
			end
		end)
		return true
	end
	if cmd == "/friend" or cmd == "/accept" or cmd == "/unfriend" then
		if who == nil then
			add_chat(nil, cmd .. " @name", C_DIM)
			return true
		end
		local events = {}
		events["/friend"] = "friend_add"
		events["/accept"] = "friend_accept"
		events["/unfriend"] = "friend_remove"
		local p = {}
		p.handle = who
		Account.ask(events[cmd], p, function(r)
			add_chat(nil, "ok", C_OK)
		end)
		return true
	end
	if cmd == "/friends" then
		local f = APP.friends
		if f == nil or #f.friends == 0 then
			add_chat(nil, "no friends yet: /friend @name", C_DIM)
		else
			local names = ""
			for i = 1, #f.friends do
				names = names .. " @" .. f.friends[i].handle
			end
			add_chat(nil, "friends:" .. names, C_DIM)
		end
		return true
	end
	add_chat(nil, "commands: /dm /give /open /unsend /edit /delete /react /pin /share /friend /accept /unfriend /friends /book /home", C_DIM)
	return true
end
