package.path = "lua/?.lua;lua/?/init.lua;tests/?.lua;" .. package.path
local F = require("fake_rex")
F.install()
local App = require("beads.app")
local draw = require("beads.draw")

local function eq(got, want, what)
	assert(got == want, (what or "") .. ": got\n" .. tostring(got) .. "\nwant\n" .. tostring(want))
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
	t.app = App.of(block, { settings = settings, helper = opts.helper, runner = not opts.helper and runner or nil })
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

local WIDTH, HEIGHT = 104, 24

-- An app with its rows loaded and drawn. Presses come a second apart, so that none passes for a held key.
local function start(width, height, replies)
	F.clock(0)
	local t = setup()
	local app = t:load(replies)
	t.width, t.height = width or WIDTH, height or HEIGHT
	t:screen(t.width, t.height)
	return t, app
end

function T:draw()
	return self:screen(self.width, self.height)
end

function T:mouse(ev)
	F.advance(1)
	local taken = self.app:mouse(ev)
	self:draw()
	return taken
end

function T:tap(x, y)
	return self:mouse({ kind = "press", button = "left", mods = "", x = x, y = y })
end

function T:wheel(x, y, dy)
	return self:mouse({ kind = "wheel", dy = dy, x = x, y = y, mods = "" })
end

function T:key(key)
	F.advance(1)
	self.app:key({ key = key })
	self:draw()
end

-- The line of the screen that the row is on.
local function line_of(app, key)
	for y, one in pairs(app.cache.hits.list) do
		if one == key then
			return y
		end
	end
	error("no " .. key .. " on the screen")
end

local function relation_line(app, id)
	for y, link in pairs(app.cache.hits.detail) do
		if link.id == id then
			return y
		end
	end
	error("no relation " .. id .. " on the screen")
end

-- The first cell of the footer's hint for a command, or nil.
local function hint_at(t, name)
	local hits = t.app.cache.hits
	for x = 1, t.width do
		local command = hits.footer and hits.footer:at(x, t.height)
		if command and command.name == name then
			return x
		end
	end
end

local function tap_hint(t, name)
	t:tap(assert(hint_at(t, name), "no hint for " .. name), t.height)
end

local function sent(t, command)
	local n = 0
	for _, req in ipairs(t.sent) do
		if req.args[1] == command then
			n = n + 1
		end
	end
	return n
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

-- The cell where `value` starts on line y, from column `from` to `upto`; without a line, on any.
local function find(grid, value, y, from, upto)
	local wanted = {}
	for char in value:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
		wanted[#wanted + 1] = char
	end
	for line = y or 1, y or grid.height do
		for x = from or 1, (upto or grid.width) - #wanted + 1 do
			local i = 1
			while i <= #wanted and grid.buffer[line][x + i - 1].char == wanted[i] do
				i = i + 1
			end
			if i > #wanted then
				return x, line
			end
		end
	end
end

local function header(app, name)
	for _, hit in ipairs(app.cache.hits.header) do
		if hit.args and hit.args.name == name or hit.command == name then
			return hit
		end
	end
	error("no " .. name .. " in the header")
end

local function test_tap_select_then_open()
	local t, app = start()
	eq(app.state.cursor, "demo-e1")
	local y = line_of(app, "demo-w0z")
	t:tap(20, y)
	eq(app.state.cursor, "demo-w0z")
	eq(app:focus(), "list")
	t:tap(20, y)
	eq(app:focus(), "detail")
	eq(app.state.detail.id, "demo-w0z")
	-- A press on the list from the detail takes the focus back, and on another row selects it.
	t:tap(20, y)
	eq(app:focus(), "list")
	eq(app.state.cursor, "demo-w0z")
	t:tap(20, y)
	t:tap(20, line_of(app, "demo-p1"))
	eq(app:focus(), "list")
	eq(app.state.cursor, "demo-p1")
	eq(app.state.detail.id, "demo-p1")
end

local function test_only_a_left_press_acts()
	local t, app = start()
	local y = line_of(app, "demo-w0z")
	eq(t:mouse({ kind = "release", button = "left", x = 20, y = y }), false)
	eq(t:mouse({ kind = "press", button = "right", x = 20, y = y }), false)
	eq(t:mouse({ kind = "move", button = "left", x = 20, y = y }), false)
	eq(app.state.cursor, "demo-e1")
	-- Before anything was drawn there is nothing to hit.
	app.cache.hits = nil
	eq(app:mouse({ kind = "press", button = "left", x = 20, y = y }), false)
end

local function test_tap_in_the_detail_pane()
	local t, app = start()
	t:tap(20, line_of(app, "demo-w0z"))
	t:tap(70, 3)
	eq(app:focus(), "detail")
	eq(app.state.detail.id, "demo-w0z")
	-- A relation line follows it, from either pane.
	t:tap(70, relation_line(app, "demo-e1.2"))
	eq(app.state.detail.id, "demo-e1.2")
	eq(app.state.detail.back[1], "demo-w0z")
	app:back()
	app:leave_detail()
	t:draw()
	t:tap(70, relation_line(app, "demo-e1.2"))
	eq(app:focus(), "detail")
	eq(app.state.detail.id, "demo-e1.2")
	eq(app.state.detail.back[1], "demo-w0z")
end

local function test_tap_fold_mark()
	local t, app = start()
	local y = line_of(app, "demo-e1")
	local child = app.cache.hits.list[y + 1]
	eq(child, "demo-e1.2")
	t:tap(2, y)
	eq(app.state.folds["demo-e1"], true)
	eq(app:focus(), "list")
	assert(app.cache.hits.list[y + 1] ~= child)
	t:tap(3, y)
	eq(app.state.folds["demo-e1"], false)
	eq(app.cache.hits.list[y + 1], child)
	-- On a row with nothing to fold, those columns are the row.
	t:tap(2, line_of(app, "demo-p1"))
	eq(app.state.cursor, "demo-p1")
	t:tap(2, line_of(app, "demo-p1"))
	eq(app:focus(), "detail")
end

local function test_tap_on_a_heading_toggles()
	F.clock(0)
	local t = setup({ settings = { scope = "focus" } })
	local app = t:load()
	t.width, t.height = WIDTH, HEIGHT
	t:draw()
	local y = line_of(app, "#in_progress")
	-- One tap on a heading that was not selected, anywhere on its line.
	t:tap(20, y)
	eq(app.state.cursor, "#in_progress")
	eq(app.state.folds["#in_progress"], true)
	eq(app:focus(), "list")
	t:tap(2, y)
	eq(app.state.folds["#in_progress"], false)
	eq(app:focus(), "list")
	eq(app.cache.hits.list[y + 1], "demo-e1.2")
	-- An issue of Focus still selects, then opens.
	t:tap(2, y + 1)
	eq(app.state.cursor, "demo-e1.2")
	eq(app:focus(), "list")
	t:tap(2, y + 1)
	eq(app:focus(), "detail")
	-- From the detail too.
	t:tap(20, y)
	eq(app.state.folds["#in_progress"], true)
	eq(app:focus(), "list")
	-- During a search a tap folds nothing, and says why.
	app.state.folds["#in_progress"] = nil
	app:search("demo")
	t:draw()
	y = line_of(app, "#in_progress")
	t:tap(20, y)
	eq(app.state.folds["#in_progress"], nil, "no fold during a search")
	eq(app.cache.toast and app.cache.toast.text, "a search shows every section")
end

local function test_tap_keeps_the_row_under_the_pointer()
	local t, app = start(104, 10)
	-- The last line of the list: a key would scroll it up to keep two rows below the cursor.
	local y = app.cache.hits.panes.list.y2
	local key = app.cache.hits.list[y]
	t:tap(20, y)
	eq(app.state.cursor, key)
	eq(app.cache.hits.list[y], key)
	t:tap(20, y)
	eq(app:focus(), "detail")
	eq(app.state.detail.id, key)
end

local function test_tap_scope()
	local t, app = start()
	local hit = header(app, "focus")
	t:tap(hit.x1, 1)
	eq(app.state.scope, "focus")
	t:tap(header(app, "open").x2, 1)
	eq(app.state.scope, "open")
	-- From the detail, a tap on the list's header goes back to the list.
	app:open_detail()
	t:draw()
	t:tap(header(app, "focus").x1, 1)
	eq(app.state.scope, "focus")
	eq(app:focus(), "list")
	-- Beside the names there is nothing.
	t:tap(1, 1)
	eq(app.state.scope, "focus")
end

local function test_tap_back()
	local t, app = start(40, 22)
	app:open_detail()
	t:draw()
	t:tap(header(app, "escape").x1, 1)
	eq(app:focus(), "list")
end

local function test_focus_popup_sections_and_detail_drawer()
	local t, app = start(104, 28)
	app.opts.mode = "popup"
	app:scope("focus")
	t:draw()
	eq(app.cache.hits.panes.detail, nil, "the popup has no permanent detail pane")
	local blocked, ready = 9, 7
	eq(app.cache.hits.sections[blocked].key, "#blocked")
	eq(app.cache.hits.sections[blocked + 1], app.cache.hits.sections[blocked], "the spacer is part of the target")
	t:tap(4, blocked + 1)
	eq(app.state.cursor, "#blocked")
	t:key("right")
	assert(app:row().issue)
	local id = app:row().key
	t:tap(32, line_of(app, id))
	eq(app.state.focus, "detail", "one click activates a popup row")
	local drawer = assert(app.cache.hits.drawer)
	local detail = app:detail()
	local target = assert(detail.links[1].id)
	eq(detail.lines[1][1].text, app:target().title, "the drawer leads with the title")
	t:key("enter")
	eq(app.state.detail.id, target, "one Enter follows when no relation is selected")
	t:tap(drawer.x1 + 2, drawer.y1)
	eq(app.state.detail.id, id, "Back retraces the relation first")
	t:tap(drawer.x1 + 2, drawer.y1)
	eq(app.state.focus, "list")
	eq(app.state.cursor, id, "Back preserves the section and issue")
	t:key("enter")
	t:tap(4, ready)
	eq(app.state.focus, "list")
	eq(app.state.cursor, "#ready_to_assign", "one tap leaves the drawer and switches sections")
	assert(app:select(id))
	t:key("enter")
	t.width, t.height = 88, 18
	t:draw()
	eq(app.cache.hits.drawer, nil)
	assert(app.cache.hits.panes.detail and not app.cache.hits.panes.list, "smaller popup uses full-width detail")
	t:key("esc")
	assert(app.cache.hits.sections, "Esc returns to the sidebar")
	t.width, t.height = 112, 23
	app:search("slab")
	local grid, screen = t:draw()
	local _, blocked_row = find(grid, "Blocked")
	eq(blocked_row, blocked, "zero-count sections keep their place in search")
	assert(screen:find("1 here · 1 match", 1, true), screen)
	app:search("nothing-matches-123")
	grid, screen = t:draw()
	assert(find(grid, "Ready to assign", ready))
	assert(screen:find("0 here · 0 matches", 1, true), screen)
	assert(screen:find("No issues match", 1, true), screen)
	eq(next(app.cache.hits.sections), nil, "empty categories cannot be opened")
end

local function test_narrow_scope_menu_and_search_controls()
	local t, app = start(28, 14)
	t:tap(header(app, "scope_picker").x2, 1)
	eq(app.state.scope, "open", "the chevron does not cycle the scope")
	eq(app:overlay().what, "scope")
	local picker = app.cache.hits.overlay
	for y, value in pairs(picker.values) do
		if value == "focus" then
			t:tap(picker.x1 + 1, y)
			break
		end
	end
	eq(app.state.scope, "focus")
	t:key("/")
	app:paste("slab")
	t:draw()
	local done = app.cache.hits.controls[1]
	t:tap(done.x1, done.y1)
	eq(app:overlay(), nil)
	eq(app:query(), "slab")
	local clear = app.cache.hits.clear_query
	t:tap(clear.x1, clear.y1)
	eq(app:query(), "")
	app:select("demo-e1.3")
	app:open_detail()
	t.width = 22
	t:draw()
	assert(hint_at(t, "actions"), "Actions stays visible at the minimum touch width")
end

local function test_tap_hint()
	local t, app = start()
	tap_hint(t, "open")
	eq(app:focus(), "detail")
	app:leave_detail()
	t:draw()
	tap_hint(t, "set_status")
	eq(app:overlay().what, "status")
	-- The footer of a box is for the box.
	tap_hint(t, "cancel")
	eq(app:overlay(), nil)
	tap_hint(t, "close")
	eq(app:overlay().what, "close")
	eq(sent(t, "close"), 0)
	tap_hint(t, "accept")
	eq(sent(t, "close"), 1)
end

local function test_picker_controls_win_over_a_previous_toast()
	local t, app = start(40, 22)
	app:say("a previous write succeeded")
	t:key("s")
	eq(app:overlay().what, "status")
	assert(app.cache.toast, "the previous toast is still live")
	assert(hint_at(t, "accept"), "picker accepts despite the toast")
	tap_hint(t, "cancel")
	eq(app:overlay(), nil)
end

local function test_tap_hint_refusals_and_once()
	local t, app = start()
	-- What the hint was drawn for is no longer so: the key's refusal, and nothing is sent.
	t:tap(20, line_of(app, "demo-p1"))
	local x = assert(hint_at(t, "claim"))
	app:target().assignee = "kim"
	t:tap(x, t.height)
	eq(app.cache.toast.text, "demo-p1 has an assignee")
	eq(sent(t, "update"), 0)
	-- While a message has the footer there is nothing to tap.
	eq(app.cache.hits.footer, nil)
	t:tap(x, t.height)
	eq(app:focus(), "list")

	-- Two taps at once are one, as a held key is.
	t, app = start()
	x = assert(hint_at(t, "close"))
	app:mouse({ kind = "press", button = "left", x = x, y = t.height })
	app:close_overlay()
	app:mouse({ kind = "press", button = "left", x = x, y = t.height })
	eq(app:overlay(), nil)
end

local function test_tap_on_a_picker()
	local t, app = start()
	local cursor = app.state.cursor
	tap_hint(t, "set_priority")
	local hit = app.cache.hits.overlay
	-- The edge of the box, and the value the issue has, take nothing.
	t:tap(hit.x1, hit.y1)
	t:tap(hit.x1 + 3, hit.y1 + 2)
	eq(app:overlay().what, "priority")
	eq(sent(t, "update"), 0)
	t:tap(hit.x1 + 3, hit.y1 + 4)
	eq(app:overlay(), nil)
	eq(sent(t, "update"), 1)
	eq(app.state.cursor, cursor, "nothing under the box was tapped")
end

local function test_tap_outside_a_box()
	local t, app = start()
	local y = line_of(app, "demo-w0z")
	local function outside()
		t:tap(100, y)
		eq(app.state.cursor, "demo-e1")
		eq(app:focus(), "list")
	end
	for _, key in ipairs({ "s", "?" }) do
		t:key(key)
		assert(app:overlay())
		outside()
		eq(app:overlay(), nil, key)
	end
	-- A search keeps its filter.
	t:key("/")
	app:overlay_key({ key = "a", text = "a" })
	t:draw()
	t:tap(20, 5)
	eq(app:overlay(), nil)
	eq(app:query(), "a")
	app:clear_search()
	app:select("demo-e1")
	t:draw()
	-- What is being filled in stays.
	for _, key in ipairs({ "x", "n" }) do
		t:key(key)
		outside()
		assert(app:overlay(), key)
		tap_hint(t, "cancel")
		eq(app:overlay(), nil, key)
	end
	-- A confirm is put away, and nothing is written.
	app:open_overlay("confirm", { what = "reopen", id = "demo-e1" })
	outside()
	eq(app:overlay(), nil)
	eq(sent(t, "reopen"), 0)
end

local function test_tap_on_help_over_the_footer()
	local t, app = start()
	local x = assert(hint_at(t, "close"))
	t:key("?")
	t:tap(x, t.height)
	eq(app:overlay(), nil, "help closes, and no hint under it is taken")
end

local function test_a_hidden_picker_cannot_be_tapped()
	local t, app = start()
	tap_hint(t, "set_priority")
	local hit = app.cache.hits.overlay
	app:close_overlay()
	t:draw()
	eq(app.cache.hits.overlay, nil)
	-- Another box that has not been drawn yet is not the one that was tapped.
	app:open_overlay("picker", { what = "priority", id = "demo-e1" })
	app.cache.hits.overlay = hit
	app:mouse({ kind = "press", button = "left", x = hit.x1 + 3, y = hit.y1 + 4 })
	eq(sent(t, "update"), 0)
end

local function test_wheel_keeps_selection()
	local t, app = start(104, 10)
	local first = app.cache.hits.list[3]
	local second = app.cache.hits.list[4]
	t:wheel(20, 4, 1)
	eq(app.state.cursor, first)
	eq(app.cache.hits.list[3], second)
	for _ = 1, 40 do
		t:wheel(20, 4, 1)
	end
	eq(app.state.cursor, first)
	local last = app.cache.hits.list[app.cache.hits.panes.list.y2]
	eq(last, app.cache.rows[#app.cache.rows].key)
	t:wheel(20, 4, -1)
	assert(app.cache.hits.list[app.cache.hits.panes.list.y2] ~= last, "no rows were scrolled past the end")
	-- A key brings the cursor back into view.
	t:key("j")
	assert(line_of(app, app.state.cursor))
	eq(app.state.cursor, second)
end

local function test_wheel_scrolls_the_pane_under_the_pointer()
	local t, app = start(104, 14)
	t:tap(20, line_of(app, "demo-w0z"))
	local top = app.cache.hits.list[3]
	t:wheel(70, 5, 1)
	eq(app.state.detail.scroll, 1)
	eq(app:focus(), "list")
	eq(app.cache.hits.list[3], top)
	t:wheel(70, 5, -1)
	t:wheel(70, 5, -1)
	eq(app.state.detail.scroll, 0)
	-- Off the panes there is nothing to scroll.
	t:wheel(20, 1, 1)
	eq(app.cache.hits.list[3], top)
end

local function test_wheel_in_a_box()
	local t, app = start()
	t:key("s")
	local at = app:overlay().at
	t:wheel(20, 4, 1)
	assert(app:overlay().at ~= at)
	eq(app.state.cursor, "demo-e1")
	t:key("esc")
	t:key("?")
	t:wheel(20, 4, 1)
	eq(app:overlay().scroll, 1)
	t:wheel(20, 4, -1)
	eq(app:overlay().scroll, 0)
end

local function test_rows_are_one_based()
	local t, app = start()
	-- The header is line 1, the rule line 2, and the first row line 3.
	eq(app.cache.hits.list[3], "demo-e1")
	t:tap(20, 4)
	eq(app.state.cursor, "demo-e1.2")
	t:tap(20, 2)
	eq(app.state.cursor, "demo-e1.2")
	t:tap(20, 3)
	eq(app.state.cursor, "demo-e1")
end

local function test_actions_menu_lists_valid()
	local t, app = start(40, 22)
	app:select("demo-p1")
	t:draw()
	tap_hint(t, "actions")
	local function listed()
		local out = {}
		for i, item in ipairs(app:overlay().items) do
			out[i] = item.value
		end
		return table.concat(out, " ")
	end
	-- demo-p1 waits on nothing, so there is no way to a blocker.
	eq(listed(), "claim set_status set_priority close new copy_id copy_brief search toggle_view")
	t:key("esc")
	app:target().assignee = "kim"
	t:key(".")
	eq(listed(), "set_status set_priority close new copy_id copy_brief search toggle_view")
	-- A tap on an item runs it.
	local hit = app.cache.hits.overlay
	t:tap(hit.x1 + 3, hit.y1 + 1)
	eq(app:overlay().what, "status")
end

-- A new issue's form, opened beside demo-e1.3, so that it has a parent.
local function form_on(width, height)
	local t, app = start(width, height)
	app:select("demo-e1.3")
	t:draw()
	t:key("n")
	return t, app, app:overlay()
end

-- A tap on `value` in the row of the form that `label` names. The row is read off the screen.
local function tap_in_row(t, label, value, last)
	local grid = t:draw()
	local x, y = find(grid, label)
	assert(x, "no " .. label .. " in the form")
	local at
	for column = x + #label, math.min(t.width, x + 54) do
		if find(grid, value, y, column, column + rex.text.width(value) - 1) then
			at = column
			if not last then
				break
			end
		end
	end
	assert(at, "no " .. value .. " beside " .. label)
	t:tap(at, y)
end

local function taps_fill_the_form(width, height)
	local t, app, form = form_on(width, height)
	local cursor = app.state.cursor
	tap_in_row(t, "Type", "bug")
	eq(form.focus, "type")
	eq(form.types[form.type], "bug")
	-- The types that do not fit are reached by the dots at either end.
	for _ = 1, 12 do
		if form.types[form.type] == "milestone" then
			break
		end
		tap_in_row(t, "Type", "…", true)
	end
	eq(form.types[form.type], "milestone")
	-- From the far end, the dots on the left go back to the chip before the first one in sight.
	local far = form.type
	tap_in_row(t, "Type", "…")
	assert(form.type < far, form.types[form.type])
	for _ = 1, 12 do
		local grid = t:draw()
		local _, y = find(grid, "Type")
		-- While the first chip is out of sight there are dots on the left, the first on the row.
		if find(grid, "task", y) then
			break
		end
		tap_in_row(t, "Type", "…")
	end
	tap_in_row(t, "Type", "task")
	eq(form.types[form.type], "task")
	tap_in_row(t, "Prio", "P0")
	eq(form.focus, "priority")
	eq(form.priority, 0)
	tap_in_row(t, "Prio", "P4")
	eq(form.priority, 4)
	-- A tap on a field's name, or on its value, goes to it.
	local x, y = find(t:draw(), "Title")
	t:tap(x, y)
	eq(form.focus, "title")
	tap_in_row(t, "Parent", "demo-e1")
	eq(form.focus, "parent")
	eq(form.parent, "demo-e1")
	tap_in_row(t, "Parent", "(⌫ none)")
	eq(form.parent, nil)
	eq(app:overlay(), form)
	eq(app.state.cursor, cursor, "nothing under the form was tapped")
	t:key("tab")
	app:paste("Door")
	t:draw()
	tap_hint(t, "accept")
	eq(app:overlay(), nil)
	local req = t.sent[#t.sent]
	eq(table.concat(req.args, " "), "create Door -t task -p 4 --json")
end

local function test_tap_form_box()
	taps_fill_the_form(104, 24)
end

local function test_tap_form_full()
	taps_fill_the_form(40, 22)
	-- With no room between the fields either.
	taps_fill_the_form(40, 9)
end

local function test_tap_view_word()
	local t, app = start()
	local function tap_word(word)
		local x, y = find(t:draw(), word, 1)
		assert(x, "no " .. word .. " in the header")
		t:tap(x, y)
	end
	tap_word("tree")
	eq(app.state.view, "list")
	tap_word("list")
	eq(app.state.view, "tree")
	-- As the key, which is the list's: from the detail it goes there first.
	app:open_detail()
	t:draw()
	tap_word("tree")
	eq(app:focus(), "list")
	eq(app.state.view, "list")
	-- With a search too.
	app:search("e")
	t:draw()
	tap_word("list")
	eq(app.state.view, "tree")
end

local function test_wheeled_view_survives_a_poll()
	local t, app = start(104, 10)
	for _ = 1, 3 do
		t:wheel(20, 4, 1)
	end
	local top, cursor = app.cache.hits.list[3], app.state.cursor
	local rows = app.cache.rows
	eq(top, rows[4].key, "the view is away from the cursor")
	eq(cursor, rows[1].key)
	app:reload()
	-- One leaf below the view goes, and a title in it changes.
	t:answer("list", list_with({ [top] = { title = "Changed under the view" }, ["demo-f1"] = false }))
	t:answer("ready")
	t:answer("blocked")
	local _, screen = t:draw()
	eq(#app.cache.rows, #rows - 1)
	assert(screen:find("Changed under the view", 1, true), screen)
	eq(app.cache.hits.list[3], top)
	eq(app.state.cursor, cursor)
end

local function test_tap_fold_mark_of_a_nested_parent()
	local t, app = start(104, 24, { list = list_with({ ["demo-e1.3"] = { parent = "demo-e1.2" } }) })
	local y = line_of(app, "demo-e1.2")
	eq(app.cache.hits.list[y + 1], "demo-e1.3")
	t:tap(2, y)
	eq(app.state.folds["demo-e1.2"], true)
	eq(app.state.folds["demo-e1"], nil)
	eq(app.state.cursor, "demo-e1.2")
	assert(app.cache.hits.list[y + 1] ~= "demo-e1.3")
	t:tap(3, y)
	eq(app.state.folds["demo-e1.2"], false)
	eq(app.cache.hits.list[y + 1], "demo-e1.3")
end

local function test_tap_view_toggle_in_the_actions_menu()
	local t, app = start(40, 22)
	app:select("demo-p1")
	t:draw()
	local function tap_item(label)
		local x, y = find(t:draw(), label)
		assert(x, "no " .. label .. " in the menu")
		t:tap(x, y)
	end
	eq(app.state.view, "tree")
	tap_hint(t, "actions")
	tap_item("show as list")
	eq(app:overlay(), nil)
	eq(app.state.view, "list")
	tap_hint(t, "actions")
	tap_item("show as tree")
	eq(app.state.view, "tree")
	-- Its key in the menu, which is the key that was just pressed.
	t:key(".")
	t:key("t")
	eq(app.state.view, "list")
	-- From the detail it goes to the list, to be seen.
	app:open_detail()
	t:draw()
	tap_hint(t, "actions")
	tap_item("show as tree")
	eq(app:focus(), "list")
	eq(app.state.view, "tree")
	-- With nothing selected the menu still offers list-wide actions.
	app:search("no such thing")
	t:draw()
	eq(app:target(), nil)
	tap_hint(t, "actions")
	local items = app:overlay().items
	eq(#items, 2)
	eq(items[1].value, "search")
	eq(items[2].value, "toggle_view")
	local _, screen = t:draw()
	assert(screen:find("┌ Actions ─", 1, true), screen)
	tap_item("show as list")
	eq(app.state.view, "list")
	-- A script that names an issue that is not there is told so.
	local ok, why = app.keymap:run(app, "actions", { id = "demo-none" })
	eq(ok, nil)
	eq(why, "no such issue: demo-none")
	eq(app:overlay(), nil)
end

local function test_tap_on_a_waiting_on_line()
	local t, app = start()
	t:tap(20, line_of(app, "demo-e1.3"))
	eq(app.state.detail.id, "demo-e1.3")
	local grid = t:draw()
	local y = relation_line(app, "demo-e1.2")
	assert(find(grid, "Waiting on", y - 1), "the line is under its heading")
	t:tap(70, y)
	eq(app:focus(), "detail")
	eq(app.state.detail.id, "demo-e1.2")
	eq(app.state.detail.back[1], "demo-e1.3")
	app:back()
	eq(app.state.detail.id, "demo-e1.3")
end

test_tap_select_then_open()
test_only_a_left_press_acts()
test_tap_in_the_detail_pane()
test_tap_fold_mark()
test_tap_keeps_the_row_under_the_pointer()
test_tap_scope()
test_tap_back()
test_focus_popup_sections_and_detail_drawer()
test_narrow_scope_menu_and_search_controls()
test_tap_hint()
test_picker_controls_win_over_a_previous_toast()
test_tap_hint_refusals_and_once()
test_tap_on_a_picker()
test_tap_outside_a_box()
test_tap_on_help_over_the_footer()
test_a_hidden_picker_cannot_be_tapped()
test_wheel_keeps_selection()
test_wheel_scrolls_the_pane_under_the_pointer()
test_wheel_in_a_box()
test_rows_are_one_based()
test_actions_menu_lists_valid()
test_tap_form_box()
test_tap_form_full()
test_tap_view_word()
test_wheeled_view_survives_a_poll()
test_tap_fold_mark_of_a_nested_parent()
test_tap_view_toggle_in_the_actions_menu()
test_tap_on_a_heading_toggles()
test_tap_on_a_waiting_on_line()
print("mouse ok")
