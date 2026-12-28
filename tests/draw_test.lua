package.path = "lua/?.lua;lua/?/init.lua;tests/?.lua;" .. package.path
local F = require("fake_rex")
F.install()
local App = require("beads.app")
local draw = require("beads.draw")
local paint = require("beads.paint")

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
	ready = fixture("ready"),
	blocked = fixture("blocked"),
	show = fixture("show_w0z"),
}
local READS = { "version", "context", "list", "ready", "blocked", "statuses", "types" }

local function ran(code, stdout, stderr)
	return { ok = true, code = code, stdout = stdout or "", stderr = stderr or "" }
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
	function block.copy() end
	function block.close() end
	local t = setmetatable({ block = block, sent = {} }, T)
	local settings = opts.settings or {}
	-- These tests are about Open, whatever a new viewer opens on.
	settings.scope = settings.scope or "open"
	if settings.show_on_rest == nil then
		settings.show_on_rest = false
	end
	local function runner(req)
		t.sent[#t.sent + 1] = req
		return "t" .. #t.sent
	end
	t.app = App.of(block, {
		settings = settings,
		helper = opts.helper,
		runner = not opts.helper and runner or nil,
		copies = {},
	})
	return t
end

-- Answers the oldest waiting request of a command; with no reply given, as the fixtures have it.
function T:answer(command, reply)
	for _, req in ipairs(self.sent) do
		if not req.answered and req.args[1] == command then
			req.answered = true
			reply = reply or REPLY[command]
			req.on_reply(self.block, type(reply) == "string" and ran(0, reply) or reply)
			return req
		end
	end
	error("no " .. command .. " is waiting")
end

-- The first load, with `replies` in place of the fixtures' for the commands it names. A list that fails is not
-- followed by ready and blocked.
function T:load(replies)
	replies = replies or {}
	self.app:start()
	for _, command in ipairs(READS) do
		local reply = replies[command]
		local failed_list = type(replies.list) == "table"
		if not (failed_list and (command == "ready" or command == "blocked")) then
			self:answer(command, reply)
		end
	end
	return self.app
end

function T:step(seconds)
	F.advance(seconds)
	F.fire()
end

function T:screen(width, height)
	local grid = F.grid(width, height)
	draw.draw(self.app, grid)
	return grid, F.dump(grid)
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

local function pad(value, cells)
	return value .. string.rep(" ", cells - rex.text.width(value))
end

local function cell(grid, x, y)
	return grid.buffer[y][x].char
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

-- The app with demo-w0z selected and what `show` says of it, four seconds after the list came.
local function with_door(open)
	local t = setup({ settings = { show_on_rest = true } })
	local app = t:load()
	assert(app:select("demo-w0z"))
	if open then
		app:open_detail()
	else
		t:step(0.25)
	end
	t:answer("show")
	F.advance(4 - rex.time.monotonic() % 4)
	return t, app
end

local function test_golden_wide()
	F.clock(0)
	local t = with_door()
	local _, screen = t:screen(104, 24)
	golden("wide", screen)
end

local function test_golden_medium()
	F.clock(0)
	local t = setup()
	t:load()
	F.advance(4)
	local _, screen = t:screen(72, 20)
	golden("medium", screen)
end

local function test_golden_narrow()
	F.clock(0)
	local t = setup()
	t:load()
	F.advance(4)
	local _, screen = t:screen(40, 22)
	golden("narrow_list", screen)

	F.clock(0)
	t = with_door(true)
	_, screen = t:screen(40, 22)
	golden("narrow_detail", screen)
end

local function test_focus_scope_sections()
	F.clock(0)
	local t = setup()
	local app = t:load()
	app:scope("focus")
	F.advance(4)
	local grid, screen = t:screen(72, 20)
	golden("focus", screen)
	-- A heading is a row like any other to a tap.
	eq(app.cache.hits.list[3], "#in_progress")
	eq(app.cache.hits.list[4], "demo-e1.2")
	eq(styles(grid, 3, 3), "bold")
	-- Selected, it draws, and folds as a parent does.
	app:edge("first")
	eq(app.state.cursor, "#in_progress")
	app:fold(true)
	eq(app.state.folds["#in_progress"], true)
	_, screen = t:screen(72, 20)
	has(line(screen, 3), "In progress · 1")
	has(line(screen, 3), "▌In progress · 1 ▸")
	has(line(screen, 4), "Ready to assign · 5")
	for _, key in ipairs({ "enter", "a", "s", "x", "y", "tab", "l" }) do
		require("beads.keys").dispatch(app, { key = key, text = #key == 1 and key or nil })
		t:screen(72, 20)
		t:screen(104, 30)
	end
	eq(app.state.folds["#in_progress"], false, "l unfolds it")
end

-- Focus counts the assignable section, not bd's generally ready issues.
local function test_header_counts_in_focus()
	F.clock(0)
	local t = setup()
	local app = t:load()
	app:scope("focus")
	local _, screen = t:screen(72, 20)
	has(line(screen, 1), "5 assignable")
	hasnt(line(screen, 1), "6 ready")
	_, screen = t:screen(62, 20)
	has(line(screen, 1), "5 assignable")
	app:search("slab")
	_, screen = t:screen(72, 20)
	has(line(screen, 1), '"slab" · 1 of 14')
	-- A wide header names the view, which in Focus is a list whatever the other scopes show.
	app:search("")
	eq(app.state.view, "tree")
	_, screen = t:screen(104, 24)
	has(line(screen, 1), "5 assignable")
	has(line(screen, 1), "list")
	local hits = app.cache.hits.header
	eq(hits[#hits].command, "toggle_view")
	eq(hits[#hits].x2 - hits[#hits].x1 + 1, 4)
end

local function test_blocker_hint_in_the_footer()
	F.clock(0)
	local t = setup({ settings = { scope = "focus" } })
	local app = t:load()
	assert(app:select("demo-e1.3"))
	local _, screen = t:screen(104, 24)
	has(line(screen, 24), " · b blocker · ")
	assert(app:select("demo-r2"))
	_, screen = t:screen(104, 24)
	hasnt(line(screen, 24), "blocker")
end

-- On a heading ↩ folds, and there is no issue to do anything to.
local function heading_footer(folded)
	F.clock(0)
	local t = setup({ settings = { scope = "focus" } })
	local app = t:load()
	F.advance(4)
	app:edge("first")
	eq(app.state.cursor, "#in_progress")
	if folded then
		app:fold(true)
	end
	local _, screen = t:screen(80, 24)
	return line(screen, 24), t, app
end

local function test_footer_on_an_unfolded_heading()
	local footer, t, app = heading_footer(false)
	eq(footer, " ↩ fold · / search · n new · ? help" .. string.rep(" ", 33) .. "fresh · 4 s")
	-- The narrow footer has no menu there either, and a wide one says the same of ↩.
	local _, screen = t:screen(48, 24)
	eq(line(screen, 24), " ↩ fold · / find · n new · ? help")
	_, screen = t:screen(104, 24)
	has(line(screen, 24), " ↩ fold · / search · n new · ? help ")
	-- Back on an issue, the footer is the issue's again.
	app:move(1)
	_, screen = t:screen(80, 24)
	has(line(screen, 24), " ↩ open · / search · ")
end

local function test_footer_on_a_folded_heading()
	local footer = heading_footer(true)
	eq(footer, " ↩ unfold · / search · n new · ? help" .. string.rep(" ", 31) .. "fresh · 4 s")
end

local function focused_on(id, replies)
	F.clock(0)
	local t = setup({ settings = { scope = "focus" } })
	local app = t:load(replies)
	assert(app:select(id))
	return t, app
end

-- Where there is no detail, the last line of the body says what the selected issue waits on.
local function test_peek_line()
	for _, size in ipairs({ { 50, 20 }, { 80, 20 } }) do
		local t, app = focused_on("demo-r2")
		local _, screen = t:screen(size[1], size[2])
		local height = app.cache.list_height
		eq(height, size[2] - 4)
		hasnt(screen, "waits on")
		assert(app:select("demo-e1.3"))
		local grid
		grid, screen = t:screen(size[1], size[2])
		eq(line(screen, size[2] - 2), " demo-e1.3  waits on demo-e1.2")
		eq(styles(grid, 2, size[2] - 2), "dim")
		eq(app.cache.list_height, height - 1)
		has(screen, "▌○ ")
	end
	local t = focused_on("demo-e1.3")
	local _, screen = t:screen(130, 30)
	hasnt(screen, "demo-e1.3  waits on")
end

-- The line takes the last row of the list, so a list that ends on the selected row moves up.
local function test_peek_line_keeps_the_row_on_screen()
	local t, app = focused_on("demo-r2")
	t:screen(50, 12)
	assert(app:select("demo-e1.3"))
	local _, screen = t:screen(50, 12)
	eq(line(screen, 10), " demo-e1.3  waits on demo-e1.2")
	has(screen, "▌○ ")
	-- A press on the last row holds the list, which must not leave the row under the line.
	t, app = focused_on("demo-r2")
	app.state.list_top = "#in_progress"
	app:select("#in_progress")
	t:screen(50, 14)
	local y
	for at, key in pairs(app.cache.hits.list) do
		if key == "demo-w0z" then
			y = at
		end
	end
	eq(y, app.cache.hits.panes.list.y2, "the row to press is the last one")
	app:mouse({ kind = "press", button = "left", x = 10, y = y })
	eq(app.state.cursor, "demo-w0z")
	_, screen = t:screen(50, 14)
	eq(line(screen, 12), " demo-w0z  waits on demo-e1.2")
	has(screen, "▌○ ")
end

-- With the line already there, a press on another blocked row or on the selected one must not move the list.
local function test_press_on_the_last_row_under_a_peek_line()
	-- demo-w0z selected, so the line is shown, and the list wheeled back to its top.
	local function at_top(height)
		local t, app = focused_on("demo-w0z")
		t:screen(50, height)
		for _ = 1, 20 do
			app:mouse({ kind = "wheel", dy = -1, x = 10, y = 5 })
			t:screen(50, height)
		end
		eq(app.cache.hits.list[3], "#in_progress")
		return t, app
	end
	local function press_at(app, y)
		app:mouse({ kind = "press", button = "left", x = 10, y = y })
	end

	local t, app = at_top(16)
	local y = app.cache.hits.panes.list.y2
	eq(app.cache.hits.list[y], "demo-e1.3", "another blocked row is the last one")
	press_at(app, y)
	eq(app.state.cursor, "demo-e1.3")
	local _, screen = t:screen(50, 16)
	eq(line(screen, 14), " demo-e1.3  waits on demo-e1.2")
	eq(app.cache.hits.list[y], "demo-e1.3", "it stays under the pointer")
	press_at(app, y)
	eq(app:focus(), "detail")
	eq(app.state.detail.id, "demo-e1.3")

	t, app = at_top(15)
	y = app.cache.hits.panes.list.y2
	eq(app.cache.hits.list[y], "demo-w0z", "the selected row is the last one")
	press_at(app, y)
	eq(app:focus(), "detail")
	app:leave_detail()
	t:screen(50, 15)
	eq(app.cache.hits.list[y], "demo-w0z", "the list is where it was")
end

local function test_peek_line_fork()
	local blocked = assert(rex.json.decode(fixture("blocked")))
	for _, row in ipairs(blocked) do
		if row.id == "demo-e1.3" then
			row.blocked_by = { "demo-e1.2", "demo-d1" }
		end
	end
	local t = focused_on("demo-e1.3", { blocked = rex.json.encode(blocked) })
	local _, screen = t:screen(50, 20)
	eq(line(screen, 18), " demo-e1.3  waits on demo-e1.2 +1")
	-- Cut where it does not fit.
	_, screen = t:screen(24, 20)
	eq(line(screen, 18), " demo-e1.3  waits on de…")
end

local OLD = '{"data":{"version":"1.3.0"},"schema_version":1}'

-- demo-h1 asks for somebody, so that every section is there.
local function test_golden_focus_sizes()
	local list = assert(rex.json.decode(fixture("list_open")))
	for _, row in ipairs(list) do
		if row.id == "demo-h1" then
			table.insert(row.labels, "human")
		end
	end
	for _, size in ipairs({ { 64, 30 }, { 104, 30 }, { 130, 30 } }) do
		F.clock(0)
		local t = setup({ settings = { scope = "focus" } })
		local app = t:load({ list = rex.json.encode(list) })
		assert(app:select("demo-e1.3"))
		F.advance(4)
		local _, screen = t:screen(size[1], size[2])
		golden("focus_" .. size[1] .. "x" .. size[2], screen)
	end
end

local function test_error_screens()
	local function failed(stderr, code)
		return ran(code or 1, "", stderr)
	end
	local function screen_of(replies)
		F.clock(0)
		local t = setup()
		t:load(replies)
		local grid, screen = t:screen(72, 20)
		return screen, grid, t
	end
	local function all(reply)
		return { version = reply, context = reply, statuses = reply, types = reply, list = reply }
	end
	local function reads(reply)
		return { statuses = reply, types = reply, list = reply }
	end

	local screen, grid = screen_of(all(failed("sh: bd: not found\n", 127)))
	golden("errors/not_found", screen)
	eq(styles(grid, 2, 4), "fg:1", "the first line is an error")
	eq(styles(grid, 2, 5), "")

	local none = failed("Error: no beads database found\n")
	local replies = reads(none)
	replies.context = none
	golden("errors/not_project", (screen_of(replies)))

	local down = "Error: failed to open database: dial tcp 127.0.0.1:3307: connection refused\n"
		.. "Hint: start the server with bd dolt start\n"
	golden("errors/unreachable", (screen_of(reads(failed(down)))))

	replies = reads(failed("Error: schema version 9 is newer than this bd\n"))
	replies.version = OLD
	golden("errors/old_bd", (screen_of(replies)))

	local late = { ok = false, error = "timeout", message = "no answer from bd in 15 s", may_have_run = true }
	golden("errors/timeout", (screen_of({ list = late })))

	golden("errors/bad_json", (screen_of({ list = ran(0, "Warning: something else entirely\nand more\n") })))

	-- The helper cannot run: bd runs in the callback, the list is there and the footer says why it is slow.
	F.clock(0)
	local helper = {
		status = function()
			return "failed", "sh is missing"
		end,
	}
	local script = F.exec.script
	F.exec.script = function(argv)
		return { stdout = assert(REPLY[argv[5]], argv[5]) }
	end
	local t = setup({ helper = helper })
	t.app:start()
	F.exec.script = script
	F.advance(4)
	grid, screen = t:screen(72, 20)
	golden("errors/slow_mode", screen)
	eq(styles(grid, 40, 20), "fg:#8a5a00/3")
end

local function test_no_project()
	F.clock(0)
	local t = setup({ options = {} })
	t.app:start()
	local _, screen = t:screen(72, 20)
	eq(line(screen, 1), " beads")
	eq(line(screen, 4), " No beads project is open.")
	eq(line(screen, 5), " no folder to look for a beads project in")
	eq(line(screen, 6), " Open the viewer from a pane inside a project, then press r.")
end

local function test_first_frame()
	F.clock(0)
	local t = setup()
	t.app:start()
	local _, screen = t:screen(72, 20)
	eq(line(screen, 1), " beads  demo   Focus ▏Open▕ All  Closed")
	eq(line(screen, 4), " Reading beads…")
	eq(line(screen, 20), " ↩ open · / search · n new · ? help" .. string.rep(" ", 28) .. "reading…")
end

-- With Closed chosen, its bar is the last thing before the counts, and two blanks still part them, at any width.
local function test_closed_bar_keeps_its_gap()
	local t = setup()
	local app = t:load()
	app:scope("closed")
	for width = 60, 140 do
		local grid = t:screen(width, 20)
		local bar = app.cache.hits.header[4].x2 + 1
		eq(cell(grid, bar, 1), "▕", "at " .. width)
		for x = bar + 1, math.min(bar + 2, width) do
			eq(cell(grid, x, 1), " ", "blank at " .. x .. " of " .. width)
		end
	end
end

-- Choosing a scope moves no other: its bars stand in the gaps beside it, at every width that shows them all.
local function test_scopes_stay_put()
	for _, case in ipairs({
		{ width = 100 },
		{ width = 72 },
		{ width = 72, dir = "/work/the-allotment-society-shed-rebuilding-project-of-next-year" },
	}) do
		local t = setup(case.dir and { options = { dir = case.dir } } or nil)
		local app = t:load()
		local places
		for i, name in ipairs({ "focus", "open", "all", "closed" }) do
			app:scope(name)
			local grid, screen = t:screen(case.width, 20)
			local shown = ({ "▏Focus▕ Open  All  Closed", " Focus ▏Open▕ All  Closed" })[i]
			if shown then
				assert(line(screen, 1):find(shown, 1, true), name .. " at " .. case.width .. ": " .. line(screen, 1))
			end
			local hits, got = app.cache.hits.header, {}
			for i = 1, 4 do
				got[i] = hits[i].x1 .. "-" .. hits[i].x2
				if hits[i].args.name == name then
					eq(cell(grid, hits[i].x1 - 1, 1), "▏", name .. " at " .. case.width)
					eq(cell(grid, hits[i].x2 + 1, 1), "▕", name .. " at " .. case.width)
					if i == 4 and hits[i].x2 + 3 <= case.width then
						-- After the last bar, two blanks before the counts, as after a scope without one.
						eq(cell(grid, hits[i].x2 + 2, 1), " ", name .. " at " .. case.width)
						eq(cell(grid, hits[i].x2 + 3, 1), " ", name .. " at " .. case.width)
					end
				end
			end
			got = table.concat(got, " ")
			places = places or got
			eq(got, places, name .. " at " .. case.width)
		end
	end
end

local function test_empty_states()
	F.clock(0)
	local blocked = {}
	for _, row in ipairs(rex.json.decode(REPLY.list)) do
		if row.id == "demo-e1.3" or row.id == "demo-w0z" then
			blocked[#blocked + 1] = row
		end
	end
	local t = setup()
	-- Focus with no open issue says what Open says.
	local closed = {}
	for _, row in ipairs(rex.json.decode(fixture("list_all"))) do
		if row.status == "closed" then
			closed[#closed + 1] = row
		end
	end
	assert(#closed > 0)
	local app = t:load({ list = rex.json.encode(closed), ready = "[]", blocked = "[]" })
	app:scope("focus")
	local _, screen = t:screen(72, 20)
	eq(line(screen, 4), " No open issues. Press n to create one.")
	app:scope("open")
	_, screen = t:screen(72, 20)
	eq(line(screen, 4), " No open issues. Press n to create one.")

	t = setup()
	app = t:load({ list = rex.json.encode(blocked), ready = "[]" })
	app:search("polling")
	_, screen = t:screen(72, 20)
	eq(line(screen, 4), ' No issues match "polling". Esc clears the search.')
	eq(line(screen, 1), " beads  demo   Focus ▏Open▕ All  Closed" .. string.rep(" ", 14) .. '"polling" · 0 of 2')
	-- Narrow, it wraps.
	_, screen = t:screen(30, 20)
	eq(line(screen, 4), ' No issues match "polling".')
	eq(line(screen, 5), " Esc clears the search.")

	t = setup()
	app = t:load({ list = "[]", ready = "[]", blocked = "[]" })
	_, screen = t:screen(72, 20)
	eq(line(screen, 4), " No issues yet. Press n to create one.")
	app:scope("closed")
	_, screen = t:screen(72, 20)
	eq(line(screen, 4), " Reading closed issues…")
	hasnt(line(screen, 1), "0 closed")
	t:answer("list", "[]")
	t:answer("ready", "[]")
	t:answer("blocked", "[]")
	_, screen = t:screen(72, 20)
	eq(line(screen, 4), " No closed issues.")

	-- The keys named are the ones that are bound.
	t = setup({ settings = { keys = { new = "c", scope_open = "9" } } })
	app = t:load({ list = "[]", ready = "[]", blocked = "[]" })
	_, screen = t:screen(72, 20)
	eq(line(screen, 4), " No issues yet. Press c to create one.")
	t = setup({ settings = { keys = { new = "c" } } })
	app = t:load({ list = rex.json.encode(closed), ready = "[]", blocked = "[]" })
	app:scope("focus")
	_, screen = t:screen(72, 20)
	eq(line(screen, 4), " No open issues. Press c to create one.")
end

-- Draws with frame:hints recording what it was given.
local function hints_given(t, width, height)
	local grid = F.grid(width, height)
	local frame = getmetatable(grid)
	local hints, given = frame.hints, nil
	frame.hints = function(self, list)
		given = list
		return hints(self, list)
	end
	local ok, err = pcall(draw.draw, t.app, grid)
	frame.hints = hints
	assert(ok, err)
	return given, F.dump(grid)
end

local function test_footer_trims_by_prio()
	F.clock(0)
	local t = setup()
	local app = t:load()
	F.advance(4)
	local given, screen = hints_given(t, 104, 24)
	eq(
		line(screen, 24),
		" ↩ detail · / search · a claim · s status · p priority · x close · n new · ? help"
			.. string.rep(" ", 11)
			.. "fresh · 4 s"
	)
	-- Rex is given its own fields only, and drops the lowest priority first: the reverse of the key table's prio.
	local by_label = {}
	for _, hint in ipairs(given) do
		for field in pairs(hint) do
			assert(field == "key" or field == "label" or field == "priority", "frame:hints was given " .. field)
		end
		by_label[hint.label] = hint.priority
	end
	local order = { "help", "detail", "search", "claim", "close", "status", "priority", "new" }
	for i = 2, #order do
		assert(by_label[order[i - 1]] > by_label[order[i]], order[i] .. " goes before " .. order[i - 1])
	end

	-- What goes first as the block narrows: new, priority, status, close, claim.
	local function footer(width)
		local _, drawn = hints_given(t, width, 24)
		return (line(drawn, 24):gsub("%s+fresh · 4 s$", ""))
	end
	eq(footer(99), " ↩ open · / search · a claim · s status · p priority · x close · n new · ? help")
	eq(footer(90), " ↩ open · / search · a claim · s status · p priority · x close · ? help")
	eq(footer(80), " ↩ open · / search · a claim · s status · x close · ? help")
	eq(footer(66), " ↩ open · / search · a claim · x close · ? help")
	eq(footer(60), " ↩ open · / search · a claim · ? help")
	-- Narrow: the data state makes way while it is fresh, and the actions menu stands in for what went.
	eq(footer(48), " ↩ open · / find · a claim · . actions · ? help")
	eq(footer(40), " ↩ open · / find · . actions · ? help")
	for _, width in ipairs({ 22, 25, 26 }) do
		has(footer(width), ". actions")
	end
	-- The narrow detail keeps navigation and the menu before individual write shortcuts.
	app:open_detail()
	for _, width in ipairs({ 22, 30, 40, 49 }) do
		has(footer(width), ". more")
	end
	-- The header's ‹ back is the way back there, so the footer has none; an issue with an assignee has no claim.
	app:leave_detail()
	app:select("demo-w0z")
	app:open_detail()
	app.state.detail.back = { "demo-e1" }
	given = hints_given(t, 46, 24)
	by_label = {}
	for _, hint in ipairs(given) do
		assert(by_label[hint.priority] == nil, "two hints share a priority")
		by_label[hint.priority], by_label[hint.label] = true, hint.priority
	end
	eq(by_label.back, nil)
	eq(by_label.actions, nil)
	order = { "more", "blocker", "help", "follow", "next link", "status", "priority", "close", "new" }
	for i = 2, #order do
		assert(by_label[order[i - 1]] > by_label[order[i]], order[i] .. " goes before " .. order[i - 1])
	end
	for _, width in ipairs({ 20, 30, 40, 59 }) do
		has(footer(width), ". more")
	end
	has(footer(30), "b blocker")
	-- A wider detail is as it was: links first, and the way back.
	eq(footer(72), " ↩ follow · tab next link · ⌫ back · b blocker · ? help")
	given = hints_given(t, 72, 20)
	by_label = {}
	for _, hint in ipairs(given) do
		by_label[hint.label] = hint.priority
	end
	order = { "help", "back", "follow", "blocker", "next link", "close", "status", "priority", "new" }
	for i = 2, #order do
		assert(by_label[order[i - 1]] > by_label[order[i]], order[i] .. " goes before " .. order[i - 1])
	end
	-- The narrow list still calls the menu by its name.
	app.state.detail.back = {}
	app:leave_detail()
	eq(footer(40), " ↩ open · / find · . actions · ? help")
end

local function test_toasts_and_data_state()
	F.clock(0)
	local t = setup()
	local app = t:load()
	F.advance(4)
	app:say("copied demo-e1")
	local grid, screen = t:screen(72, 20)
	eq(line(screen, 20), " copied demo-e1" .. string.rep(" ", 45) .. "fresh · 4 s")
	eq(styles(grid, 2, 20), "")
	eq(app.cache.hits.footer, nil, "a message is no tap target")
	-- Gone after four seconds.
	t:step(4)
	_, screen = t:screen(72, 20)
	has(line(screen, 20), "? help")

	-- A refusal is red, has bd's hint and stays; a long one is cut, not wrapped.
	app:say(
		"close refused: demo-e1 has open blockers (bd exit 1)",
		{ error = true, hint = "close them first", sticky = true }
	)
	t:step(30)
	grid, screen = t:screen(72, 20)
	has(line(screen, 20), " close refused: demo-e1 has open blockers (bd exit 1) · clos…  reading…")
	eq(styles(grid, 2, 20), "fg:1")
	app:input()

	-- A list is being read.
	app:load_list()
	_, screen = t:screen(72, 20)
	has(line(screen, 20), "  reading…")
	-- It failed: the list stays, and the footer says how old it is and what bd said.
	t:answer("list", ran(1, "", "Error: failed to open database: no server\n"))
	F.clock(125)
	grid, screen = t:screen(104, 24)
	has(line(screen, 3), "Build the garden shed")
	local state = "stale · 2 min · bd: failed to open database: no server"
	eq(line(screen, 24):sub(-#state - 2), "  " .. state)
	eq(styles(grid, 103, 24), "fg:1")
	-- Narrow, it is cut to what the footer can spare.
	_, screen = t:screen(40, 22)
	has(line(screen, 22), "  stale · 2 min · bd: fai…")
	has(line(screen, 22), " . actions")
	-- Read again while it is stale: still stale, until a list comes.
	app:load_list()
	_, screen = t:screen(104, 24)
	has(line(screen, 24), state)
	t:answer("list")
	t:answer("ready")
	t:answer("blocked")
	_, screen = t:screen(104, 24)
	has(line(screen, 24), "fresh · 0 s")
end

local function test_wide_chars_align()
	F.clock(0)
	local list = {
		{ id = "demo-a1", title = "日本語のタイトル", priority = 1 },
		{ id = "demo-a2", title = "Plain", priority = 2 },
		{ id = "demo-a3", title = ("長い題名"):rep(20), priority = 3 },
		{ id = "demo-a4", title = "x" .. ("長い題名"):rep(20), priority = 4 },
	}
	local t = setup()
	t:load({ list = rex.json.encode(list), ready = "[]", blocked = "[]" })
	for _, size in ipairs({ { 104, 51 }, { 72, 71 }, { 40, 39 }, { 41, 40 } }) do
		local width, last = size[1], size[2]
		local grid = t:screen(width, 20)
		for y = 3, 6 do
			eq(cell(grid, last - 1, y) .. cell(grid, last, y), "P" .. (y - 2), "row " .. y .. " at " .. width)
			eq(cell(grid, last - 2, y), " ")
		end
		eq(
			cell(grid, last - 4, 5) == "…" or cell(grid, last - 5, 5) == "…",
			true,
			"the cut title ends before the gap"
		)
	end
end

local function test_selection_band()
	F.clock(0)
	local t, app = with_door()
	local grid = t:screen(104, 24)
	-- demo-w0z is the ninth row: a band behind it and an edge in its first cell; the text looks as in any row.
	eq(cell(grid, 1, 11), "▌")
	eq(styles(grid, 1, 11), "bg:#e8eef8/#283040 bold fg:4", "the edge")
	eq(styles(grid, 20, 11), "bg:#e8eef8/#283040", "the title")
	eq(cell(grid, 16, 11), "!")
	eq(styles(grid, 16, 11), "bg:#e8eef8/#283040 fg:1", "the ! keeps its colour")
	eq(styles(grid, 52, 11), "bg:#e8eef8/#283040", "to the last cell of the list")
	eq(styles(grid, 53, 11), "dim", "the divider is not the list's")
	eq(styles(grid, 20, 10), "")
	app:open_detail()
	grid = t:screen(104, 24)
	eq(cell(grid, 1, 11), " ", "no edge without the focus")
	eq(styles(grid, 20, 11), "bg:#f2f2f2/#262626")
	eq(styles(grid, 52, 11), "bg:#f2f2f2/#262626")
	-- The block lost the focus.
	app:leave_detail()
	app:on_focus(false)
	grid = t:screen(104, 24)
	eq(styles(grid, 20, 11), "bg:#f2f2f2/#262626")
end

local function test_rules_and_focus()
	F.clock(0)
	local t, app = with_door()
	local grid, screen = t:screen(104, 24)
	eq(styles(grid, 10, 2), "dim")
	eq(styles(grid, 53, 2), "dim")
	eq(styles(grid, 53, 5), "dim")
	eq(styles(grid, 53, 23), "dim")
	-- The current scope stands out; the others can be tapped too.
	eq(styles(grid, 26, 1), "bold fg:4")
	eq(styles(grid, 18, 1), "dim")
	-- The divider of the detail takes the accent when the detail has the focus.
	app:open_detail()
	grid = t:screen(104, 24)
	eq(styles(grid, 53, 5), "fg:4")
	eq(styles(grid, 53, 2), "fg:4")
	eq(styles(grid, 53, 23), "fg:4")
	eq(styles(grid, 10, 2), "dim")
	-- Text styles of the detail.
	eq(styles(grid, 55, 4), "bold", "the title")
	eq(styles(grid, 55, 5), "dim", "people and age")
	eq(styles(grid, 55, 7), "bold", "a section's name")
	has(line(screen, 3), "│ ○ open · feature · P1")
end

local function test_layout_below()
	F.clock(0)
	local t, app = with_door()
	eq(app.state.layout, "side")
	local _, screen = t:screen(104, 30)
	assert(line(screen, 3):find("│", 1, true), "side by side")
	-- v puts the detail under the list, across the whole width, where the block is tall enough.
	app.keymap:command("toggle_layout").run(app)
	eq(app.state.layout, "below")
	local grid
	grid, screen = t:screen(104, 30)
	assert(not line(screen, 3):find("│", 1, true), "no divider beside the list")
	eq(line(screen, 18), string.rep("─", 104))
	eq(app.cache.detail_width, 102)
	eq(app.cache.hits.list[11], "demo-w0z")
	eq(styles(grid, 1, 11), "bg:#e8eef8/#283040 bold fg:4", "the selection")
	assert(line(screen, 19):find("^ ○ open · "), "the detail's head under the rule: " .. line(screen, 19))
	-- A block too low for a detail below has it beside the list, as before.
	_, screen = t:screen(104, 20)
	assert(line(screen, 3):find("│", 1, true), "too low: side by side")
	-- And back, where there is the choice.
	t:screen(104, 30)
	app.keymap:command("toggle_layout").run(app)
	eq(app.state.layout, "side")
end

-- Where the layout changes nothing, v leaves the setting alone and says why, and the actions menu has no item for it.
local function test_layout_only_where_it_changes_something()
	F.clock(0)
	local t, app = with_door()
	local function menu_has_layout()
		app:open_overlay("picker", { what = "actions" })
		local found = false
		for _, item in ipairs(app:overlay().items) do
			found = found or item.value == "toggle_layout"
		end
		app:close_overlay()
		return found
	end
	for _, size in ipairs({ { 72, 30 }, { 40, 22 }, { 120, 20 } }) do
		t:screen(size[1], size[2])
		eq(menu_has_layout(), false, "no menu item at " .. size[1] .. "x" .. size[2])
		app.keymap:command("toggle_layout").run(app)
		eq(app.state.layout, "side", "v changes nothing at " .. size[1] .. "x" .. size[2])
		eq(app.cache.toast.text, "detail below needs a 100×24 block")
	end
	t:screen(104, 30)
	eq(menu_has_layout(), true, "the item where it matters")
end

local function test_layout_setting_and_option()
	local t = setup({ settings = { layout = "below" } })
	eq(t.app.state.layout, "below")
	local u = setup({ options = { dir = "/work/demo", layout = "below" } })
	u.app:start()
	eq(u.app.state.layout, "below")
end

local function test_medium_stacked()
	F.clock(0)
	local t, app = with_door()
	local grid, screen = t:screen(72, 30)
	-- 26 rows between the rules: the detail has the bottom 40%, under a rule of its own.
	eq(line(screen, 16), " ▾ └ ○ demo-c2   Loop two" .. string.rep(" ", 44) .. "P4")
	eq(line(screen, 17), "")
	eq(line(screen, 18), string.rep("─", 72))
	eq(line(screen, 19), " ○ open · feature · P1" .. string.rep(" ", 41) .. "demo-w0z")
	eq(line(screen, 27), " Oak or pine.")
	eq(line(screen, 28), "")
	eq(line(screen, 29), string.rep("─", 72))
	eq(styles(grid, 5, 18), "dim")
	eq(app.cache.list_height, 15)
	eq(app.cache.detail_height, 10)
	eq(app.cache.detail_width, 70)
	eq(app.cache.hits.list[11], "demo-w0z")
	app:open_detail()
	grid = t:screen(72, 30)
	eq(styles(grid, 5, 18), "fg:4")
	eq(styles(grid, 5, 2), "dim")
	-- One row less and there is the list alone, or the detail alone when it has the focus.
	_, screen = t:screen(72, 23)
	eq(line(screen, 1), " ‹ back" .. string.rep(" ", 56) .. "demo-w0z")
	eq(line(screen, 3), " ○ open · feature · P1" .. string.rep(" ", 41) .. "demo-w0z")
	app:leave_detail()
	_, screen = t:screen(72, 23)
	eq(line(screen, 3), " ▾ ● demo-e1     Build the garden shed" .. string.rep(" ", 22) .. "epic     P1")
end

local function test_tells_the_app_its_sizes()
	F.clock(0)
	local t, app = with_door()
	t:screen(104, 24)
	local cache = app.cache
	eq(cache.width, 104)
	eq(cache.list_height, 20)
	eq(cache.detail_height, 20)
	eq(cache.detail_width, 49)
	eq(cache.detail_lines, 28)
	eq(app:wide(), true)
	t:screen(40, 22)
	eq(app:narrow(), true)
	-- One of the lines goes to what demo-w0z waits on.
	eq(cache.list_height, 17)
	-- No smaller than nothing.
	t:screen(3, 2)
	t:screen(1, 1)
	t:screen(0, 0)
end

local function test_hit_maps()
	F.clock(0)
	local t, app = with_door()
	local grid = t:screen(104, 24)
	local hits = app.cache.hits
	eq(hits.list[3], "demo-e1")
	eq(hits.list[11], "demo-w0z")
	eq(hits.list[16], "demo-c2")
	eq(hits.list[17], nil)
	eq(hits.list[2], nil)
	eq(hits.detail[8].id, "demo-e1.2")
	eq(hits.detail[7], nil)
	-- The scopes of the header, each with the command that a tap runs.
	local names = {}
	for _, hit in ipairs(hits.header) do
		local shown = {}
		for x = hit.x1, hit.x2 do
			shown[#shown + 1] = cell(grid, x, 1)
		end
		names[#names + 1] = table.concat(shown) .. "=" .. hit.command .. (hit.args and ":" .. hit.args.name or "")
	end
	eq(table.concat(names, " "), "Focus=scope:focus Open=scope:open All=scope:all Closed=scope:closed tree=toggle_view")
	-- The footer's hints, by the command each one stands for.
	eq(hits.footer:at(2, 24).name, "open")
	eq(hits.footer:at(13, 24).name, "search")
	eq(hits.footer:at(13, 23), nil)
	eq(hits.footer:at(90, 24), nil)
	-- Rex 1.1.0-preview.4 answers hints:at with the key, a string. A Rex that answers with the hint is read too.
	F.hint_tables = true
	t:screen(104, 24)
	eq(app.cache.hits.footer:at(2, 24).name, "open", "hints:at gave a table with the key")
	eq(app.cache.hits.footer:at(13, 24).name, "search")
	eq(app.cache.hits.footer:at(90, 24), nil)
	F.hint_tables = nil
	-- Where the panes are, for a press that moves the focus and a wheel that scrolls what is under it.
	eq(
		hits.panes.list.x1 .. " " .. hits.panes.list.x2 .. " " .. hits.panes.list.y1 .. " " .. hits.panes.list.y2,
		"1 52 3 22"
	)
	eq(hits.panes.detail.x1 .. " " .. hits.panes.detail.x2, "54 104")
	eq(hits.fold.x1 .. " " .. hits.fold.x2, "2 3")

	-- Narrow: one scope chooser; in the detail, the way back.
	t:screen(40, 22)
	hits = app.cache.hits
	eq(#hits.header, 1)
	eq(hits.header[1].command, "scope_picker")
	eq(hits.header[1].x1 .. " " .. hits.header[1].x2, "9 14")
	eq(hits.panes.detail, nil)
	app:open_detail()
	t:screen(40, 22)
	hits = app.cache.hits
	eq(hits.header[1].command, "escape")
	eq(hits.header[1].x1 .. " " .. hits.header[1].x2, "2 7")
	eq(next(hits.list), nil)
	eq(hits.panes.list, nil)
	-- A flat list has no fold marks.
	app:leave_detail()
	app:toggle_view()
	t:screen(40, 22)
	eq(app.cache.hits.fold, nil)
end

local function test_detail_scroll_and_links()
	F.clock(0)
	local t, app = with_door(true)
	local grid, screen = t:screen(40, 22)
	eq(app.cache.detail_height, 18)
	eq(app.cache.detail_lines, 28)
	-- The first link is what the issue waits on. With it out of view, choosing it scrolls to it and marks it.
	app.state.detail.scroll = 10
	app:link(1)
	eq(app.state.detail.scroll, 5)
	grid, screen = t:screen(40, 22)
	eq(line(screen, 3), "▌ › ◐ demo-e1.2  Pour the slab  alex")
	for _, x in ipairs({ 1, 3, 17, 34 }) do
		has(styles(grid, x, 3), "bg:#e8eef8/#283040")
		hasnt(styles(grid, x, 3), "underline")
	end
	eq(app.cache.hits.detail[3].id, "demo-e1.2")
	-- A scroll past the end shows the end.
	app.state.detail.scroll = 999
	_, screen = t:screen(40, 22)
	eq(line(screen, 20), "   Get oak.")
	eq(line(screen, 3), " Design")
	eq(line(screen, 4), " A stable door.")
	-- The list does not mark a link.
	app:leave_detail()
	app.cache.link = 1
	grid = t:screen(104, 24)
	eq(styles(grid, 56, 22), "")
end

local function test_gone_issue()
	F.clock(0)
	local t, app = with_door(true)
	app.state.detail = { id = "demo-zz", scroll = 0, back = { "demo-w0z" } }
	app.cache.gone["demo-zz"] = 'Error: no issue found matching "demo-zz"'
	local grid, screen = t:screen(40, 22)
	eq(line(screen, 1), " ‹ back" .. string.rep(" ", 25) .. "demo-zz")
	eq(line(screen, 3), " demo-zz")
	eq(line(screen, 4), " Error: no issue found matching")
	eq(line(screen, 5), ' "demo-zz"')
	eq(line(screen, 6), "")
	eq(styles(grid, 2, 4), "fg:1")
	-- The header is the only place a narrow detail names the issue: an ID too long for it is cut, not left out.
	app.state.detail = { id = "demo-a-very-long-identifier-0001", scroll = 0, back = {} }
	_, screen = t:screen(30, 22)
	eq(line(screen, 1), " ‹ back  demo-a-very-long-id…")
	_, screen = t:screen(12, 22)
	eq(line(screen, 1), " ‹ back  d…")
	_, screen = t:screen(42, 22)
	eq(line(screen, 1), " ‹ back  demo-a-very-long-identifier-0001")
end

local function test_search_and_lost_cursor()
	F.clock(0)
	local t = setup()
	local app = t:load()
	app:search("slab")
	app:move(1)
	local grid, screen = t:screen(104, 24)
	has(line(screen, 1), '"slab" · 1 of 14   tree')
	hasnt(line(screen, 1), "ready")
	eq(styles(grid, 20, 3), "dim", "an ancestor that does not match")
	has(line(screen, 4), "Pour the slab")
	eq(line(screen, 5):sub(1, 10), string.rep(" ", 10))
	-- The row that the cursor was on was taken away: its line is marked, and no row is selected.
	app:search("")
	app.state.cursor, app.cache.lost_line = false, 3
	grid, screen = t:screen(104, 24)
	eq(cell(grid, 1, 5), "·")
	eq(cell(grid, 1, 4), " ")
	for y = 3, 16 do
		eq(styles(grid, 20, y), "", "row " .. y)
	end
	-- A write under way.
	app.cache.pending["demo-e1.3"] = "close"
	_, screen = t:screen(104, 24)
	has(line(screen, 5), "├ … .3")
	-- The closed count is there when the closed issues are loaded.
	app:scope("all")
	t:answer("list", fixture("list_all"))
	t:answer("ready")
	t:answer("blocked")
	_, screen = t:screen(104, 24)
	_, screen = t:screen(120, 24)
	has(line(screen, 1), "Focus  Open ▏All▕ Closed")
	has(line(screen, 1), "  1 in progress · 6 ready · 2 blocked · 14 open · 4 closed   tree")
	-- With less room the counts say it shorter.
	_, screen = t:screen(104, 24)
	has(line(screen, 1), "  1 doing · 6 ready · 2 blocked · 14 open · 4 closed   tree")
end

-- A list of 80 columns or more has the status word after the mark.
local function test_status_word_column()
	F.clock(0)
	local t = setup()
	t:load()
	local _, screen = t:screen(88, 20)
	eq(
		line(screen, 3),
		"▌▾ ● "
			.. pad("open", 11)
			.. "  "
			.. pad("demo-e1", 9)
			.. "   "
			.. pad("Build the garden shed", 44)
			.. "  epic     P1"
	)
	eq(
		line(screen, 4),
		"   ├ ◐ in progress  " .. pad(".2", 7) .. "   " .. pad("Pour the slab", 44) .. "  " .. pad("", 7) .. "  P1"
	)
	eq(
		line(screen, 5),
		"   ├ ○ " .. pad("open", 11) .. "  " .. pad(".3", 7) .. " ! " .. pad("Frame the walls", 53) .. "  P2"
	)
	has(line(screen, 13), "   ○ review       demo-s1     Check the drawings ")
	has(line(screen, 14), "   ◌ deferred     demo-f1     Plant the hedge ")
	-- One column less than 80 and the word is gone; the type stays.
	_, screen = t:screen(79, 20)
	eq(
		line(screen, 3),
		"▌▾ ● " .. pad("demo-e1", 9) .. "   " .. pad("Build the garden shed", 48) .. "  epic     P1"
	)
	-- Beside the detail the list is 52 columns at most, so a wide block has no word either.
	_, screen = t:screen(200, 20)
	has(line(screen, 3), "▾ ● demo-e1     Build the garden shed ")
end

-- What does not fit in the header is left out whole, the scopes last.
local function test_header_makes_room()
	F.clock(0)
	local t = setup()
	local app = t:load()
	-- No room for three counts: the one that the scope is about.
	local _, screen = t:screen(62, 20)
	eq(line(screen, 1), " beads  demo   Focus ▏Open▕ All  Closed" .. string.rep(" ", 15) .. "6 ready")
	_, screen = t:screen(46, 22)
	eq(line(screen, 1), " demo · Open ▾" .. string.rep(" ", 24) .. "6 ready")
	app:scope("all")
	t:answer("list", fixture("list_all"))
	t:answer("ready")
	t:answer("blocked")
	_, screen = t:screen(100, 24)
	eq(
		line(screen, 1),
		" beads  demo     Focus  Open ▏All▕ Closed"
			.. string.rep(" ", 22)
			.. "1 doing · 6 ready · 2 blocked   tree"
	)
	_, screen = t:screen(62, 20)
	eq(line(screen, 1), " beads  demo   Focus  Open ▏All▕ Closed" .. string.rep(" ", 15) .. "14 open")
	-- A search says what it found before it repeats the query.
	app:search("polling the servers far too often")
	_, screen = t:screen(72, 20)
	eq(line(screen, 1), " beads  demo   Focus  Open ▏All▕ Closed" .. string.rep(" ", 25) .. "0 of 18")
	_, screen = t:screen(40, 22)
	eq(line(screen, 1), " demo · All ▾" .. string.rep(" ", 19) .. "0 of 18")
	_, screen = t:screen(14, 22)
	eq(line(screen, 1), " demo · All ▾")

	-- A long project name is cut before a scope is pushed off the row.
	t = setup({ options = { dir = "/work/the-allotment-society-shed-rebuilding-project-of-next-year" } })
	app = t:load()
	local grid
	grid, screen = t:screen(72, 20)
	eq(line(screen, 1), " beads  the-allotment-society-shed-rebuild…   Focus ▏Open▕ All  Closed")
	eq(#app.cache.hits.header, 4)
	eq(app.cache.hits.header[4].x2, 70)
	eq(cell(grid, 70, 1), "d")
	-- Whole where it fits, and then the counts are left out, not cut.
	_, screen = t:screen(100, 24)
	eq(
		line(screen, 1),
		" beads  the-allotment-society-shed-rebuilding-project-of-next-year     Focus ▏Open▕ All  Closed"
	)
	-- Narrow, the header has the IDs' prefix, which is short.
	_, screen = t:screen(30, 22)
	eq(line(screen, 1), " demo · Open ▾" .. string.rep(" ", 8) .. "6 ready")
end

local function test_list_window_follows_the_cursor()
	F.clock(0)
	local t = setup()
	local app = t:load()
	local _, screen = t:screen(72, 10)
	-- Six rows of fourteen.
	eq(app.cache.list_height, 6)
	has(line(screen, 3), "demo-e1")
	app:edge("last")
	_, screen = t:screen(72, 10)
	has(line(screen, 8), "demo-c2")
	has(line(screen, 3), "demo-w0z")
	eq(app.cache.hits.list[8], "demo-c2")
	-- A block that grew shows no blank rows after the last one.
	_, screen = t:screen(72, 20)
	has(line(screen, 3), "demo-e1")
	has(line(screen, 16), "demo-c2")
end

local function test_draw_budget()
	F.clock(0)
	local list = {}
	for i = 1, 3000 do
		list[i] = { id = "big-" .. i, title = "Issue number " .. i, priority = i % 5, status = "open" }
		if i % 7 == 0 then
			list[i].parent = "big-" .. (i - 1)
		end
	end
	local t = setup()
	local app = t:load({ list = rex.json.encode(list), ready = "[]", blocked = "[]" })
	eq(#app.cache.rows, 3000)
	local row, calls = paint.row, 0
	paint.row = function(...)
		calls = calls + 1
		return row(...)
	end
	for _, size in ipairs({ { 104, 24 }, { 72, 40 }, { 40, 22 } }) do
		calls = 0
		local grid = F.grid(size[1], size[2])
		local ok, err = pcall(draw.draw, app, grid)
		if not ok then
			paint.row = row
			error(err)
		end
		assert(calls > 0 and calls <= size[2], calls .. " rows painted for " .. size[2] .. " lines")
	end
	app:edge("last")
	calls = 0
	local _, screen = t:screen(104, 24)
	paint.row = row
	assert(calls <= 24, calls)
	has(screen, "Issue number 2999")
end

-- Focus builds its rows when the list or the folds change, never to draw them.
local function test_focus_draw_budget()
	F.clock(0)
	local list, ready = {}, {}
	for i = 1, 500 do
		list[i] = { id = "big-" .. i, title = "Issue number " .. i, priority = i % 5, status = "open" }
		list[i].issue_type = "bug"
		ready[i] = { id = "big-" .. i }
	end
	local t = setup({ settings = { scope = "focus" } })
	local app = t:load({ list = rex.json.encode(list), ready = rex.json.encode(ready), blocked = "[]" })
	eq(#app.cache.rows, 501)
	local views = require("beads.views")
	local build, row, builds, calls = views.build, paint.row, 0, 0
	views.build = function(...)
		builds = builds + 1
		return build(...)
	end
	paint.row = function(...)
		calls = calls + 1
		return row(...)
	end
	local best, screen = math.huge, nil
	local ok, err = pcall(function()
		for _ = 1, 5 do
			calls = 0
			local grid = F.grid(130, 30)
			local from = os.clock()
			draw.draw(app, grid)
			best = math.min(best, os.clock() - from)
			assert(calls > 0 and calls <= 30, calls .. " rows painted for 30 lines")
			screen = F.dump(grid)
		end
	end)
	views.build, paint.row = build, row
	assert(ok, err)
	eq(builds, 0, "views.build during draw")
	has(screen, "Ready to assign · 500")
	has(screen, "bug  P0")
	assert(best < 0.02, ("the draw took %.1f ms"):format(best * 1000))
end

local function test_footer_of_a_read_copy()
	F.clock(0)
	local t = setup({ settings = { projects = { demo = { dir = "/work/demo", read_beads_dir = "/copies/demo" } } } })
	t:load()
	local _, screen = t:screen(72, 20)
	eq(
		line(screen, 20):match("%S.*$"):match("copy.*$"),
		"copy · pulling…",
		"before the first pull its age is not known"
	)
	t:answer("context")
	t:answer("dolt", "Pull complete.\n")
	t:answer("list")
	t:answer("ready")
	t:answer("blocked")
	F.advance(4)
	_, screen = t:screen(72, 20)
	eq(line(screen, 20):match("copy.*$"), "copy · 4 s", "as old as its last pull")
	t.app:refresh()
	t:answer("list")
	t:answer("ready")
	t:answer("blocked")
	t:answer("dolt", ran(1, "", "Error: remote unreachable"))
	t:answer("list")
	t:answer("ready")
	t:answer("blocked")
	_, screen = t:screen(72, 20)
	eq(line(screen, 20):match("copy.*$"), "copy · 4 s · pull: remote unreachable", "the age of the pull that worked")
end

test_golden_wide()
test_golden_medium()
test_golden_narrow()
test_focus_scope_sections()
test_golden_focus_sizes()
test_header_counts_in_focus()
test_blocker_hint_in_the_footer()
test_footer_on_an_unfolded_heading()
test_footer_on_a_folded_heading()
test_peek_line()
test_peek_line_keeps_the_row_on_screen()
test_press_on_the_last_row_under_a_peek_line()
test_peek_line_fork()
test_error_screens()
test_no_project()
test_first_frame()
test_scopes_stay_put()
test_closed_bar_keeps_its_gap()
test_empty_states()
test_footer_trims_by_prio()
test_toasts_and_data_state()
test_footer_of_a_read_copy()
test_wide_chars_align()
test_selection_band()
test_rules_and_focus()
test_medium_stacked()
test_layout_below()
test_layout_only_where_it_changes_something()
test_layout_setting_and_option()
test_tells_the_app_its_sizes()
test_hit_maps()
test_detail_scroll_and_links()
test_gone_issue()
test_search_and_lost_cursor()
test_status_word_column()
test_header_makes_room()
test_list_window_follows_the_cursor()
test_focus_draw_budget()
test_draw_budget()
print("draw ok")
