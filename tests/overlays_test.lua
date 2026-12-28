package.path = "lua/?.lua;lua/?/init.lua;tests/?.lua;" .. package.path
local F = require("fake_rex")
F.install()
local App = require("beads.app")
local draw = require("beads.draw")
local overlays = require("beads.overlays")

-- The version help shows, pinned so that a release, which changes it, leaves the golden screens as they are.
require("beads").VERSION = "0.0.0"

-- 2026-12-02T12:00:00Z, two hours after the fixtures' updates: the detail's ages are counted from the clock.
local NOW = 1796212800
os.time = function()
	return NOW
end

local function eq(got, want, what)
	assert(got == want, (what or "") .. ": got\n" .. tostring(got) .. "\nwant\n" .. tostring(want))
end

local function has(screen, piece)
	assert(screen:find(piece, 1, true), "no [" .. piece .. "] in\n" .. screen)
end

local function hasnt(screen, piece)
	assert(not screen:find(piece, 1, true), "[" .. piece .. "] in\n" .. screen)
end

local function raw(path)
	local file = assert(io.open(path))
	local value = file:read("*a")
	file:close()
	return value
end

local function fixture(name)
	return raw("tests/fixtures/" .. name .. ".json")
end

local REPLY = {
	version = '{"data":{"version":"1.4.1"},"schema_version":1}',
	context = '{"data":{"beads_dir":"/work/demo/.beads","repo_root":"/work/demo","project_id":"p-1"},'
		.. '"schema_version":1}',
	statuses = fixture("statuses"),
	types = fixture("types"),
	list = fixture("list_open"),
	list_all = fixture("list_all"),
	ready = fixture("ready"),
	blocked = fixture("blocked"),
	show = fixture("show_w0z"),
}
local READS = { "version", "context", "list", "ready", "blocked", "statuses", "types" }

local function ran(code, stdout, stderr)
	return { ok = true, code = code, stdout = stdout or "", stderr = stderr or "" }
end

-- The open list with some rows changed (`change[id]` is a table of fields) or left out (`false`).
local function list_with(change)
	local kept = {}
	for _, row in ipairs(rex.json.decode(REPLY.list)) do
		local to = change[row.id]
		if to ~= false then
			for key, value in pairs(to or {}) do
				row[key] = value
			end
			kept[#kept + 1] = row
		end
	end
	return rex.json.encode(kept)
end

-- A block, an app on it and the requests the app made, which the test answers when it likes.
local T = {}
T.__index = T

local function setup(opts)
	opts = opts or {}
	local block = F.block("b1")
	block.state, block.cache, block.focused = {}, {}, true
	block.options = opts.options or { dir = "/work/demo" }
	function block.emit() end
	function block:copy(value)
		self.copied = value
	end
	function block.close() end
	local t = setmetatable({ block = block, sent = {} }, T)
	local settings = opts.settings or {}
	-- These tests are about Open, whatever a new viewer opens on.
	settings.scope = settings.scope or "open"
	settings.show_on_rest = false
	t.app = App.of(block, {
		settings = settings,
		runner = function(req)
			t.sent[#t.sent + 1] = req
			-- As in slow mode: bd has answered before the call that asked returns.
			if opts.at_once then
				req.answered = true
				local reply = opts.at_once(req) or REPLY[req.args[1]]
				req.on_reply(block, type(reply) == "string" and ran(0, reply) or reply)
			end
			return "t" .. #t.sent
		end,
	})
	return t
end

-- How many times a bd command was sent, answered or not.
function T:count(command)
	local n = 0
	for _, req in ipairs(self.sent) do
		if req.args[1] == command then
			n = n + 1
		end
	end
	return n
end

function T:waiting(command)
	local out = {}
	for _, req in ipairs(self.sent) do
		if not req.answered and (not command or req.args[1] == command) then
			out[#out + 1] = req
		end
	end
	return out
end

-- The requests not yet answered, as command lines.
function T:argvs(command)
	local out = {}
	for i, req in ipairs(self:waiting(command)) do
		out[i] = table.concat(req.args, " ")
	end
	return table.concat(out, " | ")
end

function T:answer(command, reply)
	local req = assert(self:waiting(command)[1], "no " .. command .. " is waiting; waiting: " .. self:argvs())
	req.answered = true
	reply = reply or REPLY[command]
	req.on_reply(self.block, type(reply) == "string" and ran(0, reply) or reply)
	return req
end

-- The first load, then the issue with that ID selected.
function T:load(id, replies)
	replies = replies or {}
	self.app:start()
	for _, command in ipairs(READS) do
		if #self:waiting(command) > 0 then
			self:answer(command, replies[command])
		end
	end
	if id then
		assert(self.app:select(id))
	end
	return self.app
end

-- A list that says something else, with what follows it.
function T:relist(list)
	self.app:reload()
	self:answer("list", list)
	self:answer("ready")
	self:answer("blocked")
end

-- A key, long enough after the last one to be no repeat of it.
function T:press(key, text)
	F.advance(1)
	if text == nil and #key == 1 then
		text = key
	end
	return self.app:key({ key = key, text = text })
end

function T:type(value)
	for char in value:gmatch(".") do
		if char == " " then
			self:press("space", " ")
		else
			self:press(char)
		end
	end
end

function T:screen(width, height)
	local grid = F.grid(width, height)
	draw.draw(self.app, grid)
	return grid, F.dump(grid)
end

function T:toast()
	return self.app.cache.toast and self.app.cache.toast.text
end

local function golden(name, screen)
	-- GOLDEN=write takes the screen as the golden one.
	if os.getenv("GOLDEN") == "write" then
		local file = assert(io.open("tests/golden/" .. name .. ".txt", "w"))
		file:write(screen .. "\n")
		file:close()
		return
	end
	local want = raw("tests/golden/" .. name .. ".txt"):gsub("\n$", "")
	if screen ~= want then
		local got, wanted = {}, {}
		for line in (screen .. "\n"):gmatch("(.-)\n") do
			got[#got + 1] = line
		end
		for line in (want .. "\n"):gmatch("(.-)\n") do
			wanted[#wanted + 1] = line
		end
		local diff = {}
		for i = 1, math.max(#got, #wanted) do
			if got[i] ~= wanted[i] then
				diff[#diff + 1] = ("%2d got  [%s]\n   want [%s]"):format(i, tostring(got[i]), tostring(wanted[i]))
			end
		end
		error(name .. " is not the golden screen:\n" .. table.concat(diff, "\n"), 2)
	end
end

local function styles(grid, x, y)
	return table.concat(F.styles(grid, x, y), " ")
end

-- The row of the screen, as text.
local function line(screen, y)
	local n = 0
	for text in (screen .. "\n"):gmatch("(.-)\n") do
		n = n + 1
		if n == y then
			return text
		end
	end
end

local function issue_rows(app)
	local out = {}
	for _, row in ipairs(app.cache.rows) do
		if row.kind == "issue" then
			out[#out + 1] = row.key
		end
	end
	return table.concat(out, " ")
end

local function pad(value, cells)
	return value .. string.rep(" ", cells - rex.text.width(value))
end

local tests = {}

-- Search

function tests.test_search_live_narrows()
	local t = setup()
	local app = t:load()
	t:press("/")
	eq(app:overlay().kind, "prompt")
	eq(app:overlay().what, "search")
	t:type("gut")
	eq(app:query(), "gut", "every letter is the query at once")
	eq(issue_rows(app), "demo-r2")
	eq(app:overlay().kind, "prompt", "the prompt stays while typing")
	local grid, screen = t:screen(72, 20)
	-- The field is the footer row; the header counts what it found.
	eq(line(screen, 20), pad(" / gut", 60) .. "fresh · 4 s")
	eq(styles(grid, 7, 20), "reverse", "the cursor")
	has(line(screen, 1), '"gut" · 1 of 14')
	t:press("backspace")
	t:press("backspace")
	eq(app:query(), "g")
	assert(#app.cache.rows > 1, "a shorter query finds more")
	-- The letters of commands are text here.
	t:press("backspace")
	t:type("sax")
	eq(app:query(), "sax")
	eq(t:argvs(), "", "nothing was written")
	eq(app:overlay().what, "search")
end

-- On the phone the keyboard follows this (keyboard.lua): up for a line to type, down for anything else.
function tests.test_wants_typing()
	local t = setup()
	local app = t:load()
	eq(app:wants_typing(), false, "the list")
	t:press("/")
	eq(app:wants_typing(), true, "search")
	app:open_overlay("help")
	eq(app:overlay().kind, "help")
	eq(app:wants_typing(), false, "help over the search takes the keys")
	t:press("esc")
	eq(app:wants_typing(), true, "help gives the search back")
	t:press("esc")
	eq(app:wants_typing(), false, "the search was cancelled")
	t:press("s")
	eq(app:overlay().kind, "picker")
	eq(app:wants_typing(), false, "a picker is chosen from")
	t:press("esc")
	t:press("n")
	eq(app:wants_typing(), true, "the form for a new issue")
	t:press("esc")
	eq(app:wants_typing(), false)
end

function tests.test_search_enter_keeps_esc_clears()
	local t = setup()
	local app = t:load()
	t:press("/")
	t:type("gut")
	t:press("enter")
	eq(app:overlay(), nil)
	eq(app:query(), "gut", "Enter keeps the filter")
	eq(issue_rows(app), "demo-r2")
	-- Asked for again, the kept query is there to change.
	t:press("/")
	t:type("t")
	eq(app:query(), "gutt")
	t:press("esc")
	eq(app:overlay(), nil)
	eq(app:query(), "", "Esc clears it")
	assert(#app.cache.rows > 1)
	-- The step back that a method or a tap asks for does the same.
	t:press("/")
	t:type("gut")
	app:close_overlay()
	eq(app:query(), "")
end

-- Pickers

local function hotkeys(app)
	local out = {}
	for i, item in ipairs(app:overlay().items) do
		out[i] = (item.key or "-") .. "=" .. item.label .. (item.now and "*" or "")
	end
	return table.concat(out, " ")
end

function tests.test_picker_hotkeys_and_now()
	local t = setup()
	local app = t:load("demo-w0z")
	t:press("s")
	eq(app:overlay().kind, "picker")
	-- The first letter of each name that no status before it took.
	eq(
		hotkeys(app),
		"o=open* i=in progress b=blocked d=deferred c=closed… p=pinned h=hooked a=bare r=parked e=review s=shipped"
			.. " t=testing"
	)
	eq(app:overlay().at, 2, "the cursor starts on the first value that can be chosen")
	-- The value it has cannot be chosen again.
	t:press("o")
	eq(app:overlay().kind, "picker")
	eq(t:argvs(), "")
	t:press("up")
	eq(app:overlay().at, 12, "up goes round, past the current value")
	t:press("down")
	eq(app:overlay().at, 2)
	t:press("down")
	t:press("enter")
	eq(app:overlay(), nil)
	eq(t:argvs(), "update demo-w0z --status blocked --if-status open --json")
	t:answer("update", ran(1, "", "Error: no\n"))

	t:press("s")
	t:press("i")
	eq(app:overlay(), nil)
	eq(t:argvs(), "update demo-w0z --status in_progress --if-status open --json", "a hotkey chooses at once")
	t:answer("update", ran(1, "", "Error: no\n"))

	t:press("p")
	eq(hotkeys(app), "0=P0 1=P1* 2=P2 3=P3 4=P4")
	eq(app:overlay().at, 1)
	t:press("1")
	eq(t:argvs(), "", "P1 is what it has")
	t:press("3")
	eq(app:overlay(), nil)
	eq(t:argvs(), "update demo-w0z -p 3 --json")
	t:answer("update", ran(1, "", "Error: no\n"))

	-- The actions menu: what applies to this issue, each under its own key. It has an assignee, so no claim.
	t:press(".")
	eq(
		hotkeys(app),
		"b=Go to the blocker s=Set the status p=Set the priority x=Close n=New issue y=Copy the ID Y=Copy a brief for an agent t=show as list"
	)
	t:press("y")
	eq(app:overlay(), nil)
	eq(t.block.copied, "demo-w0z")
	t:press(".")
	t:press("s")
	eq(app:overlay().what, "status", "an action that asks opens its own box")
	eq(app:overlay().id, "demo-w0z")
	t:press("esc")
	eq(app:overlay(), nil)
	-- An issue that waits on nothing has no way to its blocker.
	assert(app:select("demo-d1"))
	t:press(".")
	eq(
		hotkeys(app),
		"a=Claim s=Set the status p=Set the priority x=Close n=New issue y=Copy the ID Y=Copy a brief for an agent t=show as list"
	)
	t:press("a")
	eq(t:argvs(), "update demo-d1 --claim --json")
end

function tests.test_actions_menu_shows_in_tree_from_focus()
	local t = setup({ settings = { scope = "focus" } })
	local app = t:load("demo-w0z")
	t:press(".")
	has(hotkeys(app), " t=show in tree")
	t:press("t")
	eq(app:overlay(), nil)
	eq(app.state.scope .. " " .. app.state.view, "open tree")
	eq(app.state.cursor, "demo-w0z")
	-- Outside Focus it is named by what it switches to.
	t:press(".")
	has(hotkeys(app), " t=show as list")
end

function tests.test_picker_closed_continues()
	local t = setup()
	local app = t:load("demo-w0z")
	t:press("s")
	t:press("c")
	local box = app:overlay()
	eq(box.kind .. " " .. box.what .. " " .. box.id, "prompt close demo-w0z")
	eq(t:argvs(), "", "nothing is written until the prompt is accepted")
	t:press("enter")
	eq(t:argvs(), "close demo-w0z --json")
end

function tests.test_picker_screens()
	F.clock(0)
	local t = setup()
	local app = t:load("demo-w0z")
	t:press("s")
	local grid, screen = t:screen(104, 24)
	-- Twelve statuses fit neither under the row nor above it: the box shows fewer, and the row stays in sight.
	has(line(screen, 11), "○ demo-w0z  ! Choose the door")
	has(line(screen, 12), "┌ Status · demo-w0z ")
	golden("overlays/picker_status", screen)
	eq(styles(grid, 2, 12), "fg:4", "the box has the accent")
	eq(styles(grid, 4, 14), "fg:4", "and so has the cursor")
	eq(styles(grid, 6, 13), "bold dim", "the value it has is dim")
	-- Low on the screen, the box goes above the row.
	t:press("esc")
	assert(app:select("demo-c2"))
	t:press("p")
	local _, low = t:screen(72, 20)
	golden("overlays/picker_priority_above", low)
	-- A block too short for all of it shows the part with the cursor.
	t:press("esc")
	t:press("s")
	for _ = 1, 9 do
		t:press("down")
	end
	local _, short = t:screen(40, 10)
	has(short, "demo-c2")
	has(short, "▸ s  ✓ shipped")
	golden("overlays/picker_short", short)
	t:press("esc")
	t:press(".")
	local _, narrow = t:screen(40, 22)
	hasnt(narrow, "Go to the blocker")
	has(narrow, "Copy a brief for an agent ")
	golden("overlays/picker_actions_narrow", narrow)
end

-- The close prompt and the confirm

function tests.test_close_prompt_copy()
	F.clock(0)
	local t = setup()
	local app = t:load("demo-w0z")
	t:press("x")
	local _, screen = t:screen(72, 20)
	eq(line(screen, 17), string.rep("─", 72))
	eq(line(screen, 18), ' Close demo-w0z "Choose the door"')
	eq(line(screen, 19), " reason (optional):")
	eq(line(screen, 20), pad(" ↩ close · esc cancel", 60) .. "fresh · 1 s")
	t:type("done in a867aec")
	local grid
	grid, screen = t:screen(72, 20)
	eq(line(screen, 19), " reason (optional): done in a867aec")
	eq(styles(grid, 36, 19), "reverse", "the cursor")
	golden("overlays/close_prompt", screen)
	-- Narrow, the field has a full line and both controls remain.
	_, screen = t:screen(24, 12)
	eq(line(screen, 9), ' Close demo-w0z "Choo…"')
	has(line(screen, 11), "done in a867aec")
	has(line(screen, 12), "esc cancel")
	t:press("enter")
	eq(app:overlay(), nil)
	eq(t:argvs(), "close demo-w0z --reason=done in a867aec --json")
	eq(#t:waiting("close")[1].args, 4, "the reason is one argument")
end

function tests.test_definite_async_failures_keep_drafts_without_replacing_another_box()
	local t = setup()
	local app = t:load("demo-w0z")
	t:press("x")
	t:type("landed yesterday")
	t:press("enter")
	t:press("n")
	t:type("An unrelated draft")
	t:answer("close", ran(1, "", "Error: blocker is still open"))
	eq(app:overlay().title.text, "An unrelated draft")
	t:press("esc")
	t:press("x")
	eq(app:overlay().field.text, "landed yesterday")
	t:press("enter")
	t:answer("close", { ok = false, error = "timeout", may_have_run = true })
	eq(app:overlay(), nil, "an uncertain write must not reopen for blind retry")
end

function tests.test_close_empty_reason()
	local t = setup()
	local app = t:load("demo-w0z")
	t:press("x")
	t:press("enter")
	eq(app:overlay(), nil)
	eq(t:argvs(), "close demo-w0z --json")
	t:answer("close", ran(1, "", "Error: no\n"))
	-- The refused prompt is restored, and spaces are no reason.
	eq(app:overlay().field.text, "")
	t:type("  ")
	t:press("enter")
	eq(t:argvs(), "close demo-w0z --json")
	t:answer("close", ran(1, "", "Error: no\n"))
	-- Esc writes nothing.
	t:type("no")
	t:press("esc")
	eq(app:overlay(), nil)
	eq(t:argvs(), "")
	-- A close that could not be sent leaves the prompt and its text.
	app:write("claim", { id = "demo-d1" })
	assert(app:select("demo-d1"))
	t:press("x")
	t:type("built")
	t:press("enter")
	eq(t:toast(), "still writing demo-d1")
	eq(app:overlay().field.text, "built")
end

function tests.test_confirm_reopen()
	F.clock(0)
	local t = setup()
	local app = t:load()
	app:scope("all")
	t:answer("list", REPLY.list_all)
	t:answer("ready")
	t:answer("blocked")
	assert(app:select("demo-x9"))
	t:press("x")
	eq(app:overlay().kind, "confirm")
	local _, screen = t:screen(72, 20)
	eq(line(screen, 20), pad(' Reopen demo-x9 "Measure the path"?  ↩ reopen · esc cancel', 60) .. "fresh · 1 s")
	golden("overlays/confirm", screen)
	-- Where the question and its keys do not fit on one row, the question has the row above.
	_, screen = t:screen(40, 22)
	eq(line(screen, 20), string.rep("─", 40))
	eq(line(screen, 21), ' Reopen demo-x9 "Measure the path"?')
	eq(line(screen, 22), " ↩ reopen · esc cancel")
	_, screen = t:screen(30, 22)
	eq(line(screen, 21), ' Reopen demo-x9 "Measure t…"?')
	-- Other keys neither answer nor leave.
	t:press("y")
	eq(app:overlay().kind, "confirm")
	eq(t:argvs(), "")
	t:press("enter")
	eq(app:overlay(), nil)
	eq(t:argvs(), "reopen demo-x9 --json")
end

function tests.test_paste_newlines()
	local t = setup()
	local app = t:load("demo-w0z")
	eq(app:paste("lost"), false, "with no box open a paste is not the viewer's")
	t:press("x")
	eq(app:paste("two\nlines\r\nhere\n"), true)
	eq(app:overlay().field.text, "two lines here")
	app:paste("\27[31m!")
	eq(app:overlay().field.text, "two lines here[31m!", "nothing that drives the terminal gets in")
	t:press("esc")
	-- Into the search, where it narrows the list like typing does.
	t:press("/")
	app:paste("gut\n")
	eq(app:query(), "gut")
	eq(issue_rows(app), "demo-r2")
	t:press("esc")
	-- Into the title of a new issue, whichever of its fields has the focus.
	t:press("n")
	t:press("tab")
	app:paste("Hang\nthe door")
	eq(app:overlay().title.text, "Hang the door")
	eq(app:overlay().focus, "title")
	-- A picker has nowhere to put it.
	t:press("esc")
	t:press("s")
	eq(app:paste("i"), true, "the box takes it")
	eq(app:overlay().kind, "picker")
	eq(t:argvs(), "")
end

-- The form for a new issue

local MADE = '{"data":{"id":"demo-n1","title":"Hang the door","status":"open","priority":2,"issue_type":"task"},'
	.. '"schema_version":1}'

function tests.test_create_defaults_and_parent()
	F.clock(0)
	local t = setup()
	local app = t:load("demo-e1.3")
	t:press("n")
	local form = app:overlay()
	eq(form.kind, "create")
	eq(form.types[form.type], "task")
	eq(form.priority, 2)
	eq(form.parent, "demo-e1", "inside an epic, the new issue starts as its child")
	eq(form.focus, "title")
	t:type("Hang the door")
	local _, screen = t:screen(72, 20)
	golden("overlays/create", screen)
	t:press("enter")
	eq(app:overlay(), nil)
	eq(t:argvs(), "create Hang the door -t task -p 2 --parent demo-e1 --json")
	local sent = t:waiting("create")[1].args
	eq(#sent, 9, "the title is one argument")
	eq(sent[2], "Hang the door")
	t:answer("create", MADE)
	eq(app.state.cursor, "demo-n1", "the new issue is selected")
	t:answer("list")
	t:answer("ready")
	t:answer("blocked")

	-- The chips, and a parent taken away. The letters of commands are text in the title.
	assert(app:select("demo-e1.3"))
	t:press("n")
	t:type("sax")
	t:press("tab")
	eq(app:overlay().focus, "type")
	t:press("right")
	t:press("x")
	t:press("tab")
	t:press("left")
	t:press("left")
	t:press("left")
	t:press("tab")
	eq(app:overlay().focus, "parent")
	t:press("backspace")
	eq(app:overlay().parent, nil)
	t:press("tab")
	eq(app:overlay().focus, "title", "tab goes round")
	t:press("shift+tab")
	t:press("up")
	eq(app:overlay().focus, "priority", "and back")
	t:press("enter")
	eq(t:argvs(), "create sax -t bug -p 0 --json")
	t:answer("create", ran(1, "", "Error: no\n"))
	eq(app:overlay().title.text, "sax")
	t:press("esc")

	-- An issue at the top has no parent to offer. Without a title nothing is sent and the form stays.
	assert(app:select("demo-r1"))
	t:press("n")
	eq(app:overlay().parent, nil)
	t:type("  ")
	t:press("enter")
	eq(app:overlay().kind, "create")
	eq(t:toast(), "a new issue needs a title")
	eq(t:argvs(), "")
	t:press("esc")
	eq(app:overlay(), nil)

	-- bd names its default type; without that it is the first.
	local types = '{"core_types":[{"name":"bug","description":"A defect"},'
		.. '{"name":"task","description":"General work item (default)"}],"schema_version":1}'
	t = setup()
	app = t:load(nil, { types = types })
	t:press("n")
	eq(app:overlay().types[app:overlay().type], "task")
	-- Of two that say so, the first.
	types = '{"core_types":[{"name":"bug","description":"A defect"},{"name":"task","description":"Work (default)"},'
		.. '{"name":"chore","description":"Upkeep (default)"}],"schema_version":1}'
	t = setup()
	app = t:load(nil, { types = types })
	t:press("n")
	eq(app:overlay().types[app:overlay().type], "task")
	-- With no types read, a task.
	t = setup()
	app = t:load(nil, { types = ran(1, "", "Error: no\n") })
	t:press("n")
	eq(table.concat(app:overlay().types, " "), "task")
end

function tests.test_create_narrow_layout()
	F.clock(0)
	local t = setup()
	t:load("demo-e1.3")
	t:press("n")
	t:type("Hang the door")
	local grid, screen = t:screen(40, 22)
	golden("overlays/create_narrow", screen)
	eq(styles(grid, 23, 3), "reverse", "the cursor is in the title")
	-- The chosen chip stays in sight among more types than fit.
	t:press("tab")
	for _ = 1, 7 do
		t:press("right")
	end
	_, screen = t:screen(40, 22)
	has(line(screen, 5), "▏story▕")
	-- A short block has no room for the gaps: a field on every row.
	_, screen = t:screen(40, 9)
	eq(line(screen, 3), " Title   Hang the door")
	eq(line(screen, 4):sub(1, 9), " Type    ")
	eq(line(screen, 5), " Prio     P0  P1 ▏P2▕ P3  P4")
	eq(line(screen, 6), " Parent  demo-e1  Build the …  (⌫ none)")
end

function tests.test_create_form_is_kept()
	local t = setup()
	local app = t:load("demo-w0z")
	t:press("n")
	t:type("Ab")
	local form = app:overlay()
	-- ctrl+n and F1 reach their methods before key() does, whatever is open.
	eq(app.keymap:run(app, "new", {}), true)
	eq(app:overlay(), form, "the form is not started again")
	eq(form.title.text, "Ab")
	app.keymap:run(app, "set_status", {})
	eq(app:overlay(), form, "another box does not take its place")
	eq(t:toast(), "the new issue is not done: ↩ creates it, esc cancels")
	-- Help goes over it and gives it back.
	app.keymap:run(app, "help", {})
	eq(app:overlay().kind, "help")
	t:press("x")
	eq(app:overlay(), form)
	eq(form.title.text, "Ab")
	eq(t:argvs(), "")
	-- So does a close prompt with a reason typed into it.
	t:press("esc")
	t:press("x")
	t:type("why")
	local prompt = app:overlay()
	app.keymap:run(app, "new", {})
	eq(app:overlay(), prompt)
	eq(prompt.field.text, "why")
	-- A create that could not be sent leaves the form and what was typed.
	t:press("esc")
	app:write("create", { title = "First" })
	t:press("n")
	t:type("Second")
	t:press("enter")
	eq(t:toast(), "still creating an issue")
	eq(app:overlay().title.text, "Second")
end

function tests.test_held_key_does_not_type()
	local t = setup()
	local app = t:load("demo-w0z")
	-- The key that opened the form, still down.
	t:press("n")
	for _ = 1, 4 do
		F.advance(0.1)
		app:key({ key = "n", text = "n" })
	end
	eq(app:overlay().title.text, "")
	-- Pressed again, it is a letter.
	t:press("n")
	F.advance(0.1)
	app:key({ key = "n", text = "n" })
	eq(app:overlay().title.text, "nn", "a double letter can be typed")
	t:press("esc")
	-- The hotkey that went on from the picker to the close prompt.
	t:press("s")
	t:press("c")
	F.advance(0.1)
	app:key({ key = "c", text = "c" })
	eq(app:overlay().field.text, "")
	t:press("esc")
	t:press("/")
	F.advance(0.1)
	app:key({ key = "/", text = "/" })
	eq(app:query(), "")
end

-- Slow mode: bd has answered before app:write returns.

local LATE = { ok = false, error = "timeout", message = "no answer from bd in 15 s", may_have_run = true }

function tests.test_a_write_that_may_have_been_made_is_not_armed_again()
	local reply
	local t = setup({
		at_once = function(req)
			if req.args[1] == "create" or req.args[1] == "close" then
				return reply
			end
		end,
	})
	local app = t:load("demo-w0z")
	-- No answer in time: bd may have made the issue. The form goes, so Enter cannot make another.
	reply = LATE
	t:press("n")
	t:type("Hang")
	t:press("enter")
	eq(t:count("create"), 1)
	eq(app:overlay(), nil, "the form is gone")
	assert(t:toast():find("may have been made", 1, true), t:toast())
	t:press("enter")
	eq(t:count("create"), 1, "Enter again creates nothing")
	app:leave_detail()
	-- The same for the reason of a close.
	reply = LATE
	t:press("x")
	t:type("built")
	t:press("enter")
	eq(app:overlay(), nil, "the prompt is gone")
	t:press("enter")
	eq(t:count("close"), 1)
end

function tests.test_a_write_that_bd_refused_keeps_what_was_typed()
	local reply = ran(1, "", "Error: no such type\n")
	local t = setup({
		at_once = function(req)
			if req.args[1] == "create" or req.args[1] == "close" then
				return reply
			end
		end,
	})
	local app = t:load("demo-w0z")
	-- bd answered and did nothing: the form stays, to be put right and sent again.
	t:press("n")
	t:type("Hang")
	local form = app:overlay()
	t:press("enter")
	eq(t:count("create"), 1)
	eq(app:overlay(), form, "the form is still open")
	eq(form.title.text, "Hang")
	eq(t:toast(), "Error: no such type")
	reply = '{"data":{"id":"demo-n1","title":"Hang","status":"open","priority":2,"issue_type":"task"},'
		.. '"schema_version":1}'
	t:press("enter")
	eq(t:count("create"), 2, "sent again by the user")
	eq(app:overlay(), nil)
	eq(t:toast(), "created demo-n1")
	-- And the reason of a close.
	reply = ran(1, "", "Error: demo-w0z has open blockers\n")
	assert(app:select("demo-w0z"))
	t:press("x")
	t:type("built")
	t:press("enter")
	eq(app:overlay().field.text, "built")
	eq(t:toast(), "Error: demo-w0z has open blockers")
	eq(t:count("close"), 1)
end

function tests.test_picker_leaves_its_row_in_sight()
	F.clock(0)
	local t = setup()
	local app = t:load("demo-c2")
	-- Twelve statuses, the last row of the list selected, 24 lines.
	t:press("s")
	local _, screen = t:screen(104, 24)
	has(line(screen, 16), "○ demo-c2   Loop two")
	has(line(screen, 3), "┌ Status · demo-c2 ")
	has(line(screen, 15), "└")
	t:press("esc")
	-- A block of 8 lines has two under the row or two above it: one item, over the rule.
	assert(app:select("demo-e1.2"))
	t:press("s")
	_, screen = t:screen(40, 8)
	has(line(screen, 4), "◐ .2  Pour the slab")
	has(line(screen, 5), "┌ Status · demo-e1.2 ")
	has(line(screen, 6), "▸ o  ○ open")
	has(line(screen, 7), "↑↓ 1 of 12")
	t:press("esc")
	assert(app:select("demo-p1"))
	t:press("s")
	_, screen = t:screen(40, 8)
	has(line(screen, 5), "● p1  Paint the fence")
	has(line(screen, 2), "┌ Status · demo-p1 ")
	has(line(screen, 4), "└")
	t:press("esc")
	-- What demo-e1.3 waits on takes the list's last line, and the row moves up: the box goes under it.
	assert(app:select("demo-e1.3"))
	t:press("s")
	_, screen = t:screen(40, 8)
	has(line(screen, 4), "○ .3 ! Frame the walls")
	has(line(screen, 5), "┌ Status · demo-e1.3 ")
	-- Under 8 lines there is nowhere else: the box may be over the row.
	t:screen(40, 7)
end

function tests.test_own_close_is_not_called_someone_elses()
	local closed
	for _, row in ipairs(rex.json.decode(REPLY.list)) do
		if row.id == "demo-w0z" then
			row.status = "closed"
			closed = rex.json.encode({ row })
		end
	end
	local t = setup({
		at_once = function(req)
			return req.args[1] == "close" and closed or nil
		end,
	})
	local app = t:load("demo-w0z")
	t:press("x")
	t:press("enter")
	eq(app:overlay(), nil)
	eq(t:toast(), "closed demo-w0z")
end

function tests.test_picker_with_nothing_to_choose()
	local none = {}
	for _, name in ipairs({
		"blocker",
		"claim",
		"set_status",
		"set_priority",
		"close",
		"new",
		"copy_id",
		"copy_brief",
		"toggle_view",
		"toggle_layout",
	}) do
		none[name] = {}
	end
	local t = setup({ settings = { keys = none } })
	local app = t:load("demo-w0z")
	t:press(".")
	eq(app:overlay(), nil, "no box for no actions")
	eq(t:toast(), "nothing to choose")
	-- One that is emptied under the user goes.
	local km = app.keymap
	app.keymap = require("beads.keymap").build()
	t:press(".")
	eq(app:overlay().kind, "picker")
	app.keymap = km
	t:relist(list_with({ ["demo-r1"] = { title = "Mend the water butt" } }))
	eq(app:overlay(), nil)
end

-- Help

function tests.test_help_generated()
	F.clock(0)
	local t = setup({ settings = { keys = { close = "X" } } })
	local app = t:load("demo-w0z")
	t:press("?")
	eq(app:overlay().kind, "help")
	local _, screen = t:screen(104, 24)
	golden("overlays/help_wide", screen)
	-- From the key table, so a rebound key shows. All of it, on a block that is tall enough.
	has(screen, "X            Close, or reopen")
	_, screen = t:screen(104, 40)
	golden("overlays/help_tall", screen)
	for _, piece in ipairs({
		"Anywhere",
		"Selected issue",
		"Detail",
		"Overlay",
		"Legend",
		"○ waiting",
		"P0",
		"bd 1.4.1",
	}) do
		has(screen, piece)
	end
	hasnt(screen, "demo-w0z")
	-- Narrow, one column that scrolls.
	_, screen = t:screen(40, 12)
	golden("overlays/help_narrow", screen)
	eq(line(screen, 3), " Anywhere")
	t:press("j")
	_, screen = t:screen(40, 12)
	eq(app:overlay().kind, "help", "a scroll key does not close it")
	hasnt(screen, "Anywhere")
	t:press("G")
	_, screen = t:screen(40, 12)
	has(line(screen, 12), "bd 1.4.1")
	t:press("pagedown")
	_, screen = t:screen(40, 12)
	has(line(screen, 12), "bd 1.4.1", "no further than the end")
	t:press("g")
	_, screen = t:screen(40, 12)
	eq(line(screen, 3), " Anywhere")
	-- Any other key closes it and does nothing else.
	t:press("a")
	eq(app:overlay(), nil)
	eq(t:argvs(), "")
	-- F1 is a method on preview.4: asked for while it is open, help goes.
	app.keymap:run(app, "help", {})
	eq(app:overlay().kind, "help")
	app.keymap:run(app, "help", {})
	eq(app:overlay(), nil)
	-- Before bd has said its version.
	t = setup()
	t.app:start()
	t:press("?")
	t:screen(72, 40)
	t:press("G")
	_, screen = t:screen(72, 40)
	has(screen, "bd (version not known)")
end

-- A server below the floor is said in help, in one line. A version that is not known, or not understood,
-- says nothing.
function tests.test_help_warns_below_the_floor()
	local function help_with(version)
		local t = setup()
		t:load()
		t.app.cache.rex_version = version
		t:press("?")
		t:screen(104, 40)
		t:press("G")
		local _, screen = t:screen(104, 40)
		return screen
	end
	local warning = "is older than 1.1.0-preview.4; some things may not work"
	for _, version in ipairs({
		"1.1.0-preview.3",
		"1.1.0-preview.2",
		"1.0.2",
		"1.0.9-preview.12",
		"0.9.0",
		"v1.1.0-preview.1",
	}) do
		has(help_with(version), "Rex " .. version .. " " .. warning)
	end
	for _, version in ipairs({ "1.1.0-preview.4", "1.1.0-preview.10", "1.1.0", "1.2.0", "1.1.1-preview.1", "2.0.0" }) do
		local screen = help_with(version)
		hasnt(screen, "older than")
		has(screen, "Rex " .. version)
	end
	-- Not known, or a kind of version that cannot be placed.
	for _, version in ipairs({ "1.1.0-snapshot.7", "nightly", "1.1" }) do
		hasnt(help_with(version), "older than")
	end
	local unknown = help_with(nil)
	hasnt(unknown, "older than")
	has(unknown, "Rex (version not known)")
	-- Where one line has no room, it goes on in the next and loses no word.
	local narrow = setup()
	narrow:load()
	narrow.app.cache.rex_version = "1.1.0-preview.3"
	narrow:press("?")
	narrow:screen(44, 60)
	narrow:press("G")
	local _, wrapped = narrow:screen(44, 60)
	has(wrapped, " Rex 1.1.0-preview.3 is older than\n 1.1.0-preview.4; some things may not work")
	-- The line is a warning, not dim text.
	local t = setup()
	t:load()
	t.app.cache.rex_version = "1.1.0-preview.3"
	t:press("?")
	t:screen(104, 40)
	t:press("G")
	local grid, screen = t:screen(104, 40)
	local y
	for i = 1, 40 do
		y = y or ((line(screen, i) or ""):find("older than", 1, true) and i)
	end
	local x = line(screen, y):find("Rex 1.1.0", 1, true)
	eq(styles(grid, x, y), "fg:#8a5a00/3")
end

-- What bd says meanwhile

function tests.test_overlay_closes_when_issue_vanishes()
	local t = setup()
	local app = t:load("demo-d1")
	t:press("s")
	-- A list that is the same leaves it alone.
	t:relist(list_with({ ["demo-r1"] = { title = "Mend the water butt" } }))
	eq(app:overlay().kind, "picker")
	t:relist(list_with({ ["demo-d1"] = false }))
	eq(app:overlay(), nil)
	eq(t:toast(), "demo-d1 was closed or removed")

	for _, key in ipairs({ "x", "p", "." }) do
		t = setup()
		app = t:load("demo-d1")
		t:press(key)
		t:relist(list_with({ ["demo-d1"] = false }))
		eq(app:overlay(), nil, key)
		eq(t:toast(), "demo-d1 was closed or removed")
	end

	-- Changed by someone else: the picker marks what it has now, and the cursor leaves that value.
	t = setup()
	app = t:load("demo-d1")
	t:press("s")
	eq(hotkeys(app):sub(1, 21), "o=open* i=in progress")
	t:relist(list_with({ ["demo-d1"] = { status = "in_progress" } }))
	eq(hotkeys(app):sub(1, 21), "o=open i=in progress*")
	eq(app:overlay().at, 3)
	t:press("o")
	eq(t:argvs(), "update demo-d1 --status open --if-status in_progress --json")

	-- The parent of a new issue went: the form stays, without it.
	t = setup()
	app = t:load("demo-e1.3")
	t:press("n")
	t:type("Hang")
	t:relist(list_with({ ["demo-e1"] = false }))
	eq(app:overlay().kind, "create")
	eq(app:overlay().parent, nil)
	eq(app:overlay().title.text, "Hang")
	eq(t:toast(), "demo-e1 was closed or removed")

	-- Search has no issue to lose, and help none either.
	t = setup()
	app = t:load("demo-d1")
	t:press("/")
	t:relist(list_with({ ["demo-d1"] = false }))
	eq(app:overlay().what, "search")

	-- Help over a box whose issue went: the box is gone when help is.
	t = setup()
	app = t:load("demo-d1")
	t:press("x")
	app.keymap:run(app, "help", {})
	t:relist(list_with({ ["demo-d1"] = false }))
	eq(app:overlay().kind, "help")
	t:press("q")
	eq(app:overlay(), nil)
end

function tests.test_draws_at_any_size()
	local t = setup()
	local app = t:load("demo-e1.3")
	local opens = {
		function()
			t:press("s")
		end,
		function()
			t:press("x")
		end,
		function()
			t:press("n")
		end,
		function()
			t:press("?")
		end,
		function()
			t:press("/")
		end,
		function()
			t:press(".")
		end,
	}
	for _, open in ipairs(opens) do
		open()
		assert(app:overlay())
		for _, size in ipairs({ { 0, 0 }, { 1, 1 }, { 3, 2 }, { 8, 4 }, { 20, 5 }, { 40, 8 }, { 59, 15 }, { 200, 60 } }) do
			local grid = F.grid(size[1], size[2])
			draw.draw(app, grid)
		end
		overlays.close(app)
	end
	-- With the detail in front, a box is on the detail's side.
	app:open_detail()
	t:press("p")
	local _, screen = t:screen(104, 24)
	has(line(screen, 3), "│ ┌ Priority · demo-e1.3 ")
end

local names = {}
for name in pairs(tests) do
	names[#names + 1] = name
end
table.sort(names)
for _, name in ipairs(names) do
	F.install()
	local ok, err = pcall(tests[name])
	if not ok then
		error(name .. ": " .. tostring(err), 0)
	end
end
print("overlays ok")
