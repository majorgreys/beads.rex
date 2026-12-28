package.path = "lua/?.lua;lua/?/init.lua;tests/?.lua;" .. package.path
local F = require("fake_rex")

local APP, DEMO = "yt.lotus.beads.app", "yt.lotus.beads.demo"

local function eq(got, want, what)
	if got ~= want then
		error((what or "") .. ": got " .. tostring(got) .. ", want " .. tostring(want), 2)
	end
end

local function raw(name)
	local file = assert(io.open("tests/fixtures/" .. name .. ".json"))
	local value = file:read("*a")
	file:close()
	return value
end

local REPLY = {
	version = '{"data":{"version":"1.4.1"},"schema_version":1}',
	context = '{"data":{"beads_dir":"/work/demo/.beads","repo_root":"/work/demo","project_id":"p-1"},'
		.. '"schema_version":1}',
	statuses = raw("statuses"),
	types = raw("types"),
	list = raw("list_open"),
	ready = raw("ready"),
	blocked = raw("blocked"),
	show = raw("show_w0z"),
}

-- The plugin process: block.lua loaded anew on a fresh fake Rex, with a helper that records what it is asked.
local types, helper, version_calls

local function load(settings, change, real_helper)
	F.install()
	types, version_calls = {}, 0
	helper = { registered = {}, registers = 0, unregisters = 0, sent = {} }
	function helper.set_bd(path)
		helper.bd = path
	end
	function helper.register(block)
		helper.registers = helper.registers + 1
		helper.registered[block.id] = true
	end
	function helper.unregister(block)
		helper.unregisters = helper.unregisters + 1
		helper.registered[block.id] = nil
	end
	function helper.status()
		return "running"
	end
	function helper.send(block, req)
		assert(helper.registered[block.id], "a request of a block that is not registered")
		helper.sent[#helper.sent + 1] = req
		return "h" .. #helper.sent
	end
	-- These tests are about Open, whatever a new viewer opens on.
	if type(settings) == "table" and settings.scope == nil then
		settings.scope = "open"
	end
	rex.settings = settings
	rex.block_type = function(spec)
		assert(not types[spec.name], spec.name .. " is registered twice")
		types[spec.name] = spec
		return spec
	end
	rex.call = function(method)
		version_calls = version_calls + 1
		assert(method == "server.version", method)
		return { rex_version = "1.1.0-preview.4", api_revision = 69 }
	end
	if change then
		change()
	end
	for name in pairs(package.loaded) do
		if name:find("^beads") then
			package.loaded[name] = nil
		end
	end
	package.loaded["beads.helper"] = not real_helper and helper or nil
	require("beads.block")
end

-- A block of a type, as Rex hands it to the callbacks.
local function block_of(id, options, state)
	local block = F.block(id)
	block.state, block.cache, block.options, block.focused = state or {}, {}, options or { dir = "/work/demo" }, true
	block.events = {}
	function block:emit(name, payload)
		self.events[#self.events + 1] = name .. " " .. tostring(payload.id)
	end
	function block:copy(value)
		self.copied = value
	end
	function block:close()
		self.asked_to_close = true
	end
	return block
end

local function waiting(command)
	for _, req in ipairs(helper.sent) do
		if not req.answered and req.args[1] == command then
			return req
		end
	end
end

local function answer(block, command, reply)
	local req = assert(waiting(command), "no " .. command .. " is waiting")
	req.answered = true
	req.on_reply(block, { ok = true, code = 0, stdout = reply or REPLY[command], stderr = "" })
	return req
end

-- create, the turn after it, and bd's answers to the first load.
local function open(kind, options, state)
	local block = block_of("b1", options, state)
	local type_of = types[kind or APP]
	type_of.create(block)
	F.fire()
	if (kind or APP) == APP then
		-- What was asked: a block after the first has some of it from the snapshot.
		for _, command in ipairs({ "version", "context", "list", "ready", "blocked", "statuses", "types" }) do
			if waiting(command) then
				answer(block, command)
			end
		end
	end
	return block, type_of
end

local function draw(block, type_of, width, height)
	local grid = F.grid(width or 104, height or 24)
	type_of.draw(block, grid)
	return F.dump(grid)
end

local function argv(req)
	return table.concat(req.args, " ")
end

local tests = {}

function tests.test_two_block_types()
	load({})
	local app, demo = types[APP], types[DEMO]
	assert(app and demo, "both are registered")
	eq(app.title, "Beads")
	eq(demo.title, "Beads Demo")
	for _, type_of in ipairs({ app, demo }) do
		for _, name in ipairs({ "create", "draw", "key", "close" }) do
			eq(type(type_of[name]), "function", name)
		end
		for _, name in ipairs({ "mouse", "paste", "focus", "resize" }) do
			eq(type(type_of.on[name]), "function", "on." .. name)
		end
		for _, name in ipairs({ "mode", "project", "dir", "beads_dir", "scope", "view", "select" }) do
			eq(type_of.options[name], "string?", "option " .. name)
		end
		eq(type_of.events.selected.id, "string")
		eq(type_of.events.opened.id, "string")
		eq(type_of.events.wrote.id, "string?")
		eq(type_of.events.wrote.command, "string")
		eq(type_of.events.wrote.ok, "boolean")
		eq(type_of.events.wrote.kind, "string?")
		eq(type_of.events.wrote.message, "string?")
		eq(type_of.events.wrote.may_have_run, "boolean?")
	end
end

function tests.test_block_registers_helper_once()
	load({ bd = "/opt/beads/bd" })
	eq(helper.bd, "/opt/beads/bd", "the bd setting reaches the helper")
	local block = block_of("b1")
	local app = types[APP]
	app.create(block)
	eq(helper.registers, 1)
	eq(#helper.sent, 0, "create asks bd for nothing: the load is in the turn after it")
	F.fire()
	eq(argv(helper.sent[1]), "version --readonly --json")
	eq(helper.sent[1].cwd, "/work/demo")
	eq(#helper.sent, 3, "version, context and the list; the statuses and types after the list")
	for _, command in ipairs({ "version", "context", "list", "ready", "blocked", "statuses", "types" }) do
		answer(block, command)
	end
	draw(block, app)
	app.key(block, { key = "j", text = "j" })
	app.on.focus(block, { focused = true })
	app.on.mouse(block, { kind = "press", button = "left", x = 3, y = 5 })
	app.on.paste(block, { text = "x" })
	app.on.resize(block, { width = 80, height = 20 })
	block.methods_run = app.methods.refresh.run(block, {})
	eq(helper.registers, 1, "once for a block")
	eq(helper.unregisters, 0)
	-- close also runs when the plugin restarts: the helper is told, and nothing of the block's is thrown away.
	local cursor = block.state.cursor
	app.close(block)
	eq(helper.unregisters, 1)
	eq(block.state.cursor, cursor)
	eq(block.state.project.dir, "/work/demo")
	eq(block.asked_to_close, nil)

	-- After a restart of the plugin: the saved state, a new cache, and create again.
	local state = block.state
	load({})
	local again = block_of("b1", nil, state)
	types[APP].create(again)
	eq(helper.registers, 1)
	F.fire()
	eq(#helper.sent, 3, "and it loads again")
	eq(again.state.cursor, cursor, "where it was")

	-- The demo has no bd, and no helper.
	load({})
	local demo = block_of("d1", {})
	types[DEMO].create(demo)
	F.fire()
	types[DEMO].close(demo)
	eq(helper.registers, 0)
	eq(helper.unregisters, 0)
	eq(#helper.sent, 0)
end

function tests.test_draw_and_keys_reach_the_app()
	load({})
	local block, app = open()
	local screen = draw(block, app)
	assert(screen:find("Build the garden shed", 1, true), screen)
	assert(screen:find("demo", 1, true), "the folder's name is in the header")
	eq(block.state.cursor, "demo-e1")
	eq(app.key(block, { key = "j", text = "j" }), true, "a key that was taken")
	eq(block.state.cursor, "demo-e1.2")
	eq(app.key(block, { key = "f5" }), false, "a key that is no command")
	-- A key that is refused says why in the footer. It is the viewer's all the same: nothing else may act on it.
	app.key(block, { key = "j", text = "j" })
	eq(block.state.cursor, "demo-e1.3")
	app.key(block, { key = "k", text = "k" })
	eq(app.key(block, { key = "a", text = "a" }), true, "a refused key is taken")
	eq(block.cache.app.cache.toast.text, "demo-e1.2 has an assignee")
	eq(#helper.sent, 7, "and nothing was sent")
	-- Focus: the list is read again when it is old.
	F.advance(3)
	app.on.focus(block, { focused = false })
	eq(block.cache.app.cache.focused, false)
	app.on.focus(block, { focused = true })
	eq(argv(helper.sent[8]), "list --limit 0 --readonly --json")
	-- A press on a row selects it.
	draw(block, app)
	local redraws = block.redraws
	app.on.mouse(block, { kind = "press", button = "left", x = 5, y = 3 })
	eq(block.state.cursor, "demo-e1")
	assert(block.redraws > redraws, "and it is drawn")
	app.on.resize(block, { width = 50, height = 20 })
	assert(draw(block, app, 50, 20):find("Build the garden", 1, true))
	-- q asks Rex to close the block.
	app.key(block, { key = "q", text = "q" })
	eq(block.asked_to_close, true)
end

function tests.test_sticky_message_goes_with_a_tap()
	load({})
	local block, app = open()
	draw(block, app)
	block.cache.app:say("bd said no", { error = true, sticky = true })
	draw(block, app)
	app.on.mouse(block, { kind = "release", button = "left", x = 5, y = 4 })
	eq(block.cache.app.cache.toast.text, "bd said no", "letting go is not input")
	app.on.mouse(block, { kind = "press", button = "left", x = 5, y = 4 })
	eq(block.cache.app.cache.toast, nil)
end

-- bd's refusal of a write comes when it comes: with the search prompt in the footer's row or help over the block
-- it is not on screen, and the keys typed there must not take it away unread.
function tests.test_sticky_message_waits_until_it_was_seen()
	load({})
	local block, app = open()
	local cache = block.cache.app.cache
	local function refused()
		block.cache.app:say("bd said no", { error = true, sticky = true })
	end
	draw(block, app)
	app.key(block, { key = "/", text = "/" })
	refused()
	assert(not draw(block, app):find("bd said no", 1, true), "the prompt has the row")
	app.key(block, { key = "d", text = "d" })
	app.key(block, { key = "esc" })
	eq(cache.toast and cache.toast.text, "bd said no", "typing and leaving the search")
	assert(draw(block, app):find("bd said no", 1, true), "now it is on screen")
	app.key(block, { key = "j", text = "j" })
	eq(cache.toast, nil, "seen, and a key was pressed")
	-- Under help.
	app.key(block, { key = "?", text = "?" })
	refused()
	assert(not draw(block, app):find("bd said no", 1, true), "help has the block")
	app.key(block, { key = "j", text = "j" })
	app.on.mouse(block, { kind = "wheel", dy = 1, x = 5, y = 4 })
	eq(cache.toast and cache.toast.text, "bd said no", "scrolling help")
	app.key(block, { key = "esc" })
	eq(cache.toast and cache.toast.text, "bd said no", "leaving help")
	assert(draw(block, app):find("bd said no", 1, true))
	app.key(block, { key = "esc" })
	eq(cache.toast, nil)
	-- One that was never drawn at all stays too.
	refused()
	app.key(block, { key = "j", text = "j" })
	eq(cache.toast and cache.toast.text, "bd said no", "not drawn yet")
	draw(block, app)
	app.key(block, { key = "j", text = "j" })
	eq(cache.toast, nil)
end

function tests.test_paste_goes_to_the_open_field()
	load({})
	local block, app = open()
	app.key(block, { key = "/", text = "/" })
	app.on.paste(block, { text = "slab" })
	eq(block.cache.app:overlay().field.text, "slab")
	app.on.paste(block, {})
	eq(block.cache.app:overlay().field.text, "slab", "a paste with no text")
end

function tests.test_popup_mode()
	load({})
	local block, app = open(APP, { dir = "/work/demo", mode = "popup" })
	eq(block.cache.app:in_popup(), true)
	app.key(block, { key = "esc" })
	eq(block.asked_to_close, true, "the last esc closes a popup")
	local pane = open(APP, { dir = "/work/demo", mode = "pane" })
	eq(pane.cache.app:in_popup(), false)
end

function tests.test_settings_reach_the_app()
	load({ scope = "ready", view = "list", poll = false, show_on_rest = false, projects = { shed = { dir = "/s" } } })
	local block = open(APP, { project = "shed" })
	local app = block.cache.app
	eq(app.settings.poll, false)
	eq(app.settings.show_on_rest, false)
	eq(block.state.scope, "focus", "the old name of Focus")
	eq(block.state.view, "list")
	eq(block.state.project.name, "shed")
	eq(helper.sent[1].cwd, "/s")
	-- Settings that did not go through setup are checked here too: the defaults stand in for a bad one.
	load({ scope = "mine", bd = "bin/bd" })
	eq(helper.bd, "bd")
	eq(open().state.scope, "focus")
	-- The block option, under the old name too.
	load({})
	eq(open().state.scope, "open", "this file's harness")
	eq(open(APP, { dir = "/work/demo", scope = "ready" }).state.scope, "focus")
	-- No settings at all, as for `rex block new` on a config that never called setup with options.
	load(nil)
	eq(helper.bd, "bd")
	eq(open().cache.app.settings.show_on_rest, true)
end

function tests.test_no_folder()
	load({})
	local block = block_of("b1", {})
	types[APP].create(block)
	F.fire()
	eq(#helper.sent, 0)
	local screen = draw(block, types[APP])
	assert(screen:find("No beads project is open.", 1, true), screen)
end

-- A write method says only that the write was sent. What bd made of it comes in the `wrote` event.
function tests.test_wrote_event_carries_the_result()
	load({})
	local block, app = open()
	local wrote = {}
	function block:emit(name, payload)
		if name == "wrote" then
			wrote[#wrote + 1] = payload
		end
	end
	local function fields(payload)
		local names = {}
		for name, value in pairs(payload) do
			names[#names + 1] = name .. "=" .. tostring(value)
		end
		table.sort(names)
		return table.concat(names, ",")
	end
	local function reply(command, result)
		local req = assert(waiting(command), "no " .. command .. " is waiting")
		req.answered = true
		req.on_reply(block, result)
	end
	local methods = app.methods
	-- bd made it: no more than before.
	eq(methods.set_priority.run(block, { id = "demo-d1", priority = 1 }), true)
	local row = '[{"id":"demo-d1","title":"Dig the drain","status":"open","priority":1,"issue_type":"task"}]'
	reply("update", { ok = true, code = 0, stdout = row, stderr = "" })
	eq(fields(wrote[1]), "command=set_priority,id=demo-d1,ok=true")
	-- bd refused: its first line, cleaned, and that nothing was made.
	eq(methods.close.run(block, { id = "demo-d1" }), true)
	reply("close", { ok = true, code = 1, stdout = "", stderr = "Error: cannot close\7 demo-d1\nsecond line\n" })
	eq(
		fields(wrote[2]),
		"command=close,id=demo-d1,kind=refused,may_have_run=false,message=Error: cannot close demo-d1,ok=false"
	)
	-- The guard on the status no longer held.
	eq(methods.set_status.run(block, { id = "demo-d1", status = "in_progress" }), true)
	reply("update", { ok = true, code = 13, stdout = "", stderr = "Error: demo-d1 is closed, not open\n" })
	eq(wrote[3].kind, "stale")
	eq(wrote[3].ok, false)
	eq(wrote[3].may_have_run, false)
	-- No answer: it may have been made, and a script must not send it again.
	eq(methods.claim.run(block, { id = "demo-d1" }), true)
	reply("update", { ok = false, error = "timeout", message = "no answer from bd in 15 s", may_have_run = true })
	eq(
		fields(wrote[4]),
		"command=claim,id=demo-d1,kind=timeout,may_have_run=true,message=no answer from bd in 15 s,ok=false"
	)
	-- A create that bd took and did not name.
	eq(methods.new.run(block, { title = "Paint the door" }), true)
	reply("create", { ok = true, code = 0, stdout = "{}", stderr = "" })
	eq(wrote[5].ok, false)
	eq(wrote[5].id, nil)
	eq(wrote[5].may_have_run, true)
	eq(type(wrote[5].kind), "string")
	eq(type(wrote[5].message), "string")
end

-- The age in the footer is right for as long as it is on screen: nothing else draws a viewer that does not poll.
function tests.test_age_in_the_footer_keeps_moving()
	load({ poll = false })
	local block, app = open()
	local function tick(seconds)
		F.advance(seconds)
		F.fire()
	end
	tick(0.3) -- the cursor's `show` goes out
	assert(draw(block, app):find("fresh · 0 s", 1, true), draw(block, app))
	local redraws = block.redraws
	tick(0.5)
	eq(block.redraws, redraws, "still 0 s")
	tick(0.2)
	eq(block.redraws, redraws + 1, "1 s by now")
	tick(3)
	tick(3)
	eq(block.redraws, redraws + 1, "asked for once until it is drawn")
	assert(draw(block, app):find("fresh · 7 s", 1, true), draw(block, app))
	-- Without the focus too.
	app.on.focus(block, { focused = false })
	draw(block, app)
	redraws = block.redraws
	tick(1)
	eq(block.redraws, redraws + 1, "unfocused")
	-- As often as the text changes, and no more.
	tick(60)
	assert(draw(block, app):find("fresh · 1 min", 1, true), draw(block, app))
	redraws = block.redraws
	for _ = 1, 30 do
		tick(1)
	end
	eq(block.redraws, redraws, "1 min for a minute")
	tick(30)
	eq(block.redraws, redraws + 1)
	-- The age of a list that could not be read again.
	block.cache.app.cache.error = { kind = "timeout", message = "no answer from bd in 10 s" }
	assert(draw(block, app):find("stale · 2 min", 1, true), draw(block, app))
	redraws = block.redraws
	tick(60)
	eq(block.redraws, redraws + 1, "stale")
	block.cache.app.cache.error = nil
	-- A narrow footer shows no age while all is well, and is left alone.
	assert(not draw(block, app, 50, 20):find("fresh", 1, true))
	redraws = block.redraws
	tick(120)
	eq(block.redraws, redraws, "no age on screen")
end

-- The app on the real helper.lua, with only the helper process faked: a claim made while a read holds the helper
-- is still waiting when the popup closes, and bd gets it all the same.
function tests.test_claim_then_close_at_once()
	load({}, nil, true)
	F.exec.script = function()
		return { live = true }
	end
	local block, app = block_of("b1"), types[APP]
	app.create(block)
	for _ = 1, 3 do
		F.fire()
	end
	local call = assert(F.exec.calls[1], "no helper was started")
	local answered = 0
	-- The request the helper has and has not answered: its id and bd's arguments.
	local function asked()
		local lines = {}
		for line in call.handle.input:gmatch("([^\n]*)\n") do
			lines[#lines + 1] = line
		end
		local line = lines[answered + 1]
		if line then
			local rid, args = line:match("^(%S+)\t[^\t]+\t[^\t]+\t(.*)$")
			return rid, args:gsub("\t", " "), args:match("^[^\t]+")
		end
	end
	local function answer_as_bd(stdout)
		local rid, _, command = asked()
		stdout = stdout or REPLY[command]
		answered = answered + 1
		call.out(
			string.format("%s %s start\n%s %s done 0 %d 0\n%s", call.argv[3], rid, call.argv[3], rid, #stdout, stdout)
		)
		for _ = 1, 3 do
			F.fire()
		end
	end
	for _ = 1, 7 do
		answer_as_bd()
	end
	eq(block.state.cursor, "demo-e1", "the first load is in")
	-- The cursor rests on a row: its `show` goes out and holds the helper.
	F.advance(0.3)
	F.fire()
	eq(select(3, asked()), "show")
	eq(app.methods.claim.run(block, { id = "demo-d1" }), true)
	eq(select(2, asked()), "show demo-e1 --include-comments --readonly --json", "the claim waits behind it")
	app.close(block)
	block.closed = true
	eq(call.handle.stdin_closed, nil, "the helper stays for the claim")
	answer_as_bd()
	eq(select(2, asked()), "show demo-d1 --readonly --json", "a queued write checks the exact ID first")
	answer_as_bd('[{"id":"demo-d1","revision":"2"}]')
	eq(select(2, asked()), "update demo-d1 --claim --json")
	answer_as_bd('[{"id":"demo-d1"}]')
	eq(call.handle.stdin_closed, true, "and ends after it")
	eq(F.logs[#F.logs], "info: beads.rex: after its viewer closed, bd update demo-d1: exit 0")
end

-- frame:hints can only be looked for in draw. A Rex without it is too old from then on, for every callback.
function tests.test_rex_without_hints()
	load({})
	local block = block_of("b1")
	local app = types[APP]
	app.create(block)
	F.fire()
	eq(helper.registers, 1, "nothing said so before the first draw")
	local sent = #helper.sent
	local grid = F.grid(104, 5)
	local frame = setmetatable({}, {
		__index = function(_, name)
			if name ~= "hints" then
				return grid[name]
			end
		end,
	})
	app.draw(block, frame)
	eq(F.dump(grid):match("[^\n]*"), "beads.rex: this Rex is too old. It needs Rex Server 1.1.0-preview.4 or newer.")
	eq(helper.unregisters, 1, "the helper is let go")
	eq(helper.registered.b1, nil)
	-- No callback reaches the app, the helper or bd after that.
	eq(app.key(block, { key = "j", text = "j" }), false)
	app.on.mouse(block, { kind = "press", button = "left", x = 3, y = 3 })
	app.on.paste(block, { text = "x" })
	app.on.focus(block, { focused = true })
	eq(app.methods.refresh.run(block, {}), nil)
	F.advance(30)
	F.fire()
	eq(#helper.sent, sent, "nothing is asked of bd")
	eq(app.key(block, { key = "q", text = "q" }), true)
	eq(block.asked_to_close, true)
	app.close(block)
	eq(helper.unregisters, 1, "and it is not let go twice")
	-- A block that opens later never registers.
	local later = block_of("b2")
	app.create(later)
	F.fire()
	eq(helper.registers, 1)
	app.close(later)
	eq(helper.unregisters, 1)
end

local RESERVED = {
	"clear",
	"format",
	"input",
	"reset",
	"resize",
	"size",
	"title",
	"write",
	"modes",
	"pwd",
	"process",
	"program_status",
	"set_theme",
	"blob_read",
	"clipboard_read",
}

function tests.test_methods_list()
	load({})
	local block, app = open()
	local methods = app.methods
	local keymap = require("beads.keymap")
	local count = 0
	for name, declared in pairs(keymap.build():methods()) do
		count = count + 1
		local method = methods[name]
		assert(method, "no method " .. name)
		eq(method.title, declared.title, name)
		eq(type(method.description), "string", name)
		eq(type(method.args), "table", name)
		eq(type(method.run), "function", name)
	end
	assert(count > 30, "every command of the key table")
	for name in pairs(methods) do
		count = count - 1
	end
	eq(count, 0, "and nothing else")
	for _, name in ipairs(RESERVED) do
		eq(methods[name], nil, name .. " is Rex's")
	end
	eq(methods.select.args.id, "string")
	eq(methods.scope.args.name, "string")
	eq(methods.search.args.query, "string?")
	eq(methods.set_status.args.id, "string?")
	eq(methods.refresh.keys[1].key, "ctrl+r", "only keys that are never text go to a method")
	eq(methods.claim.keys, nil)
	eq(types[DEMO].methods.claim.title, "Claim", "the demo has them too")

	-- select {id}, scope {name}, search {query}, refresh
	local redraws = block.redraws
	eq(methods.select.run(block, { id = "demo-r1" }), true)
	eq(block.state.cursor, "demo-r1")
	assert(block.redraws > redraws, "a method is drawn")
	local result, why = methods.select.run(block, {})
	eq(result, nil)
	eq(why, "an id is required")
	result, why = methods.select.run(block, { id = "demo-nope" })
	eq(result, nil)
	eq(why, "demo-nope is not in this list")
	eq(methods.search.run(block, { query = "slab" }), true)
	eq(block.state.query, "slab")
	eq(methods.search.run(block, { query = "" }), true)
	eq(methods.scope.run(block, { name = "closed" }), true)
	eq(block.state.scope, "closed")
	result, why = methods.scope.run(block, { name = "mine" })
	eq(why, "unknown scope: mine")
	eq(methods.scope.run(block, { name = "ready" }), true, "the old name of Focus")
	eq(block.state.scope, "focus")
	eq(methods.scope.run(block, { name = "open" }), true)
	eq(methods.scope.run(block, { name = "focus" }), true)
	eq(block.state.scope, "focus")
	eq(type(methods.scope_focus.run), "function")
	eq(methods.scope_ready, nil, "the method has the new name only")
	result, why = block.cache.app:scope("ready")
	eq(result, nil)
	eq(why, "unknown scope: ready")
	eq(methods.scope.run(block, { name = "open" }), true)
	eq(block.state.scope, "open")
	local before = #helper.sent
	eq(methods.refresh.run(block), true, "Rex may leave the args out")
	eq(#helper.sent > before, true, "refresh reads again")
end

-- Methods that write take an id, or act on the selection, and say what bd was sent or why not.
function tests.test_write_methods()
	load({})
	local block, app = open()
	local methods = app.methods
	local function last()
		return argv(helper.sent[#helper.sent])
	end
	eq(methods.claim.run(block, { id = "demo-d1" }), true)
	eq(last(), "update demo-d1 --claim --json")
	local result, why = methods.claim.run(block, { id = "demo-d1" })
	eq(result, nil)
	eq(why, "still writing demo-d1")
	result, why = methods.claim.run(block, { id = "demo-nope" })
	eq(result, nil)
	eq(why, "no such issue: demo-nope")
	result, why = methods.claim.run(block, { id = "demo-e1.2" })
	eq(why, "demo-e1.2 has an assignee")
	-- Without an id: the selection.
	eq(block.state.cursor, "demo-e1")
	eq(methods.set_priority.run(block, { priority = 0 }), true)
	eq(last(), "update demo-e1 -p 0 --json")
	eq(methods.set_status.run(block, { id = "demo-r1", status = "in_progress" }), true)
	eq(last(), "update demo-r1 --status in_progress --if-status open --json")
	eq(methods.close.run(block, { id = "demo-c1", reason = "done; rm -rf" }), true)
	eq(last(), "close demo-c1 --reason=done; rm -rf --json")
	eq(helper.sent[#helper.sent].args[3], "--reason=done; rm -rf", "the reason is one element of the argv")
	eq(methods.new.run(block, { title = "Paint the door", type = "task", priority = 1 }), true)
	eq(last(), "create Paint the door -t task -p 1 --json")
	result, why = methods.reopen.run(block, { id = "demo-r2" })
	eq(why, "demo-r2 is not closed")
end

function tests.test_select_option_opens_issue()
	load({})
	local block, app = open(APP, { dir = "/work/demo", select = "demo-w0z" })
	eq(block.state.cursor, "demo-w0z")
	eq(block.state.focus, "detail")
	eq(block.state.detail.id, "demo-w0z")
	-- Before the statuses and types, which wait for the list round to end.
	eq(argv(waiting("show")), "show demo-w0z --include-comments --readonly --json")
	eq(block.events[#block.events], "opened demo-w0z")
	answer(block, "show")
	local screen = draw(block, app)
	assert(screen:find("A stable door.", 1, true), screen)
	-- An id that cannot be one is not sent anywhere, and the list opens as it would.
	load({})
	block = open(APP, { dir = "/work/demo", select = "--force" })
	eq(block.state.cursor, "demo-e1")
	eq(block.state.focus, "list")
	-- The option is for the first run: after a restart the saved place wins.
	local state = block.state
	load({})
	block = open(APP, { dir = "/work/demo", select = "demo-w0z" }, state)
	eq(block.state.cursor, "demo-e1")
end

function tests.test_help_shows_the_versions()
	load({})
	local block, app = open()
	eq(version_calls, 1, "Rex is asked once")
	app.key(block, { key = "?", text = "?" })
	local screen = draw(block, app, 104, 40)
	local tasks = require("beads")
	assert(screen:find("beads.rex " .. tasks.VERSION, 1, true), screen)
	assert(screen:find("Rex 1.1.0-preview.4", 1, true), screen)
	assert(screen:find("bd 1.4.1", 1, true), screen)
	open()
	eq(version_calls, 1, "and not again for the next block")
	-- A Rex that will not say.
	load({}, function()
		rex.call = function()
			return nil, "no such method"
		end
	end)
	block, app = open()
	app.key(block, { key = "?", text = "?" })
	assert(draw(block, app, 104, 40):find("Rex (version not known)", 1, true))
	load({}, function()
		rex.call = nil
	end)
	block, app = open()
	app.key(block, { key = "?", text = "?" })
	assert(draw(block, app, 104, 40):find("Rex (version not known)", 1, true))
end

-- A Rex without the widgets the viewer draws with: one line, and nothing is asked of bd.
function tests.test_rex_too_old()
	load({}, function()
		rex.tui.field = nil
	end)
	local block = block_of("b1")
	local app = types[APP]
	app.create(block)
	F.fire()
	eq(#helper.sent, 0)
	eq(helper.registers, 0)
	local screen = draw(block, app, 104, 5)
	eq(screen:match("[^\n]*"), "beads.rex: this Rex is too old. It needs Rex Server 1.1.0-preview.4 or newer.")
	eq(app.key(block, { key = "j", text = "j" }), false)
	app.on.mouse(block, { kind = "press", button = "left", x = 1, y = 1 })
	app.on.paste(block, { text = "x" })
	app.on.focus(block, { focused = true })
	eq(app.methods.refresh.run(block, {}), nil)
	app.key(block, { key = "q", text = "q" })
	eq(block.asked_to_close, true, "q still closes it")
	app.close(block)
	eq(helper.unregisters, 0)
end

-- The phone's keyboard (keyboard.lua): a tap on the phone asks Rex to hide it, a tap on the Mac asks nothing, and
-- the setting turns it off.
local function keyboard_asks(owner, settings)
	load(settings or {}, function()
		rex.session = rex.session or {}
		rex.session.list_blocks = function()
			return { blocks = { { block_id = "b1", owner = owner } } }
		end
		local call = rex.call
		rex.call = function(method, args)
			if method == "client.list" then
				return {
					clients = {
						{ client_id = "client:phone", info = { platform = "ios" } },
						{ client_id = "client:mac", info = { platform = "macos" } },
					},
				}
			end
			return call(method, args)
		end
	end)
	local block, app = open()
	F.exec.calls = {}
	app.on.mouse(block, { kind = "press", button = "left", x = 3, y = 5 })
	F.fire()
	local asked = {}
	for _, c in ipairs(F.exec.calls) do
		if c.argv[1] == "rex" then
			asked[#asked + 1] = table.concat(c.argv, " ")
		end
	end
	return table.concat(asked, "\n")
end

function tests.test_a_tap_on_the_phone_hides_its_keyboard()
	eq(
		keyboard_asks("client:phone"),
		"rex --autostart=false -C client:phone --timeout 1s do client.keyboard.hide",
		"the phone"
	)
	eq(keyboard_asks("client:mac"), "", "the Mac")
	eq(keyboard_asks("client:phone", { phone_keyboard = false }), "", "turned off")
end

local names = {}
for name in pairs(tests) do
	names[#names + 1] = name
end
table.sort(names)
for _, name in ipairs(names) do
	local ok, err = pcall(tests[name])
	if not ok then
		error(name .. ": " .. tostring(err), 0)
	end
end
print("block ok")
