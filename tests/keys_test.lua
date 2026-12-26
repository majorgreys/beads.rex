package.path = "lua/?.lua;tests/?.lua;" .. package.path
local F = require("fake_rex")
F.install()
local keymap = require("beads.keymap")
local keys = require("beads.keys")

local function eq(got, want, what)
	assert(got == want, (what or "") .. ": got " .. tostring(got) .. ", want " .. tostring(want))
end

local function show(value)
	if type(value) ~= "table" then
		return tostring(value)
	end
	local names = {}
	for name in pairs(value) do
		names[#names + 1] = name
	end
	table.sort(names, function(a, b)
		return tostring(a) < tostring(b)
	end)
	local out = {}
	for _, name in ipairs(names) do
		out[#out + 1] = tostring(name) .. "=" .. show(value[name])
	end
	return "{" .. table.concat(out, ",") .. "}"
end

-- The app the commands are given: it answers the questions from plain fields and records what it is told.
local ACTIONS = {
	"move",
	"edge",
	"page",
	"fold",
	"fold_all",
	"toggle_view",
	"scope",
	"toggle_closed",
	"other_pane",
	"open_detail",
	"leave_detail",
	"scroll",
	"scroll_page",
	"link",
	"follow",
	"back",
	"clear_search",
	"search",
	"select",
	"copy_id",
	"copy_brief",
	"write",
	"open_overlay",
	"overlay_key",
	"close_overlay",
	"close_block",
	"refresh",
	"to_blocker",
}

local function fake(state)
	local app = { keymap = keymap.build(), calls = {} }
	app.state = state or {}
	app.state.issue = app.state.issue or { id = "demo-1", status = "open" }
	app.state.row = app.state.row or { kind = "issue" }
	for _, name in ipairs(ACTIONS) do
		app[name] = function(self, ...)
			local call = { name }
			for i = 1, select("#", ...) do
				call[#call + 1] = show((select(i, ...)))
			end
			self.calls[#self.calls + 1] = table.concat(call, " ")
			if name == "write" then
				return true
			end
		end
	end
	function app:say(message)
		self.said = message
	end
	function app:focus()
		return self.state.focus or "list"
	end
	function app:overlay()
		return self.state.overlay
	end
	function app:has_back()
		return self.state.back == true
	end
	function app:query()
		return self.state.query or ""
	end
	function app:in_popup()
		return self.state.popup == true
	end
	function app:wide()
		return self.state.wide == true
	end
	function app:narrow()
		return self.state.narrow == true
	end
	function app:heading()
		return self.state.heading
	end
	function app:waits()
		return self.state.waits == true
	end
	function app:closed(issue)
		return issue.status == "closed"
	end
	function app:target(id)
		if self.state.none or id and id ~= self.state.issue.id then
			return nil, self.state.none and self.state.row or nil
		end
		return self.state.issue, self.state.row
	end
	return app
end

local function press(app, key, text)
	F.advance(1)
	return keys.dispatch(app, { key = key, text = text })
end

local function last(app)
	return app.calls[#app.calls]
end

local function sorted_keys(km, context)
	local out = {}
	for _, command in ipairs(km.commands) do
		if command.context == context then
			for _, key in ipairs(command.keys) do
				out[#out + 1] = key
			end
		end
	end
	table.sort(out)
	return table.concat(out, " ")
end

local function spec(list)
	local out = {}
	for key in list:gmatch("%S+") do
		out[#out + 1] = key
	end
	table.sort(out)
	return table.concat(out, " ")
end

local function test_table_matches_spec()
	local km, errors = keymap.build()
	eq(#errors, 0, "defaults are clean")
	eq(sorted_keys(km, "any"), spec("? f1 r ctrl+r q esc v"))
	eq(
		sorted_keys(km, "list"),
		spec("j k up down g G home end ctrl+d ctrl+u pageup pagedown enter tab h l left right Z t 1 2 3 4 C /")
	)
	eq(sorted_keys(km, "issue"), spec("a b s p x n ctrl+n y Y ."))
	eq(sorted_keys(km, "detail"), spec("j k up down ctrl+d ctrl+u pageup pagedown tab shift+tab enter backspace"))
	eq(sorted_keys(km, "overlay"), spec("up down enter tab esc"))
end

local function test_list_and_detail_keys_call_the_app()
	local app = fake()
	local want = {
		{ "j", "move 1" },
		{ "k", "move -1" },
		{ "down", "move 1" },
		{ "up", "move -1" },
		{ "g", "edge first" },
		{ "G", "edge last" },
		{ "home", "edge first" },
		{ "end", "edge last" },
		{ "pagedown", "page 1" },
		{ "ctrl+u", "page -1" },
		{ "enter", "open_detail" },
		{ "tab", "other_pane" },
		{ "h", "fold true" },
		{ "right", "fold false" },
		{ "Z", "fold_all" },
		{ "t", "toggle_view" },
		{ "1", "scope focus" },
		{ "2", "scope open" },
		{ "3", "scope all" },
		{ "4", "scope closed" },
		{ "C", "toggle_closed" },
		{ "/", "open_overlay prompt {what=search}" },
		{ "a", "write claim {id=demo-1}" },
		{ "s", "open_overlay picker {id=demo-1,what=status}" },
		{ "p", "open_overlay picker {id=demo-1,what=priority}" },
		{ "x", "open_overlay prompt {id=demo-1,what=close}" },
		{ "n", "open_overlay create {}" },
		{ "y", "copy_id demo-1" },
		{ "Y", "copy_brief demo-1" },
		{ ".", "open_overlay picker {id=demo-1,what=actions}" },
		{ "?", "open_overlay help {}" },
		{ "r", "refresh" },
		{ "b", "to_blocker demo-1" },
		{ "q", "close_block" },
	}
	for _, case in ipairs(want) do
		eq(press(app, case[1], #case[1] == 1 and case[1] or nil), true, case[1])
		eq(last(app), case[2], case[1])
	end
	eq(press(app, "w", "w"), false, "an unbound key is not handled")
	eq(press(app, "backspace"), false, "a detail key does nothing in the list")

	app = fake({ focus = "detail" })
	want = {
		{ "j", "scroll 1" },
		{ "up", "scroll -1" },
		{ "ctrl+d", "scroll_page 1" },
		{ "pageup", "scroll_page -1" },
		{ "tab", "link 1" },
		{ "shift+tab", "link -1" },
		{ "enter", "follow" },
		{ "a", "write claim {id=demo-1}" },
		{ "r", "refresh" },
	}
	for _, case in ipairs(want) do
		eq(press(app, case[1], #case[1] == 1 and case[1] or nil), true, case[1])
		eq(last(app), case[2], case[1])
	end
	eq(press(app, "h", "h"), false, "a list key does nothing in the detail")
	eq(press(app, "backspace"), false, "nothing to go back to")
	app.state.back = true
	press(app, "backspace")
	eq(last(app), "back")
end

local function test_reopen_asks_first()
	local app = fake({ issue = { id = "demo-1", status = "closed" } })
	press(app, "x", "x")
	eq(last(app), "open_overlay confirm {id=demo-1,what=reopen}")
end

local function test_bound_reopen_asks_first()
	local km, errors = keymap.build({ reopen = "o" })
	eq(#errors, 0)
	local app = fake({ issue = { id = "demo-1", status = "closed" } })
	app.keymap = km
	eq(press(app, "o", "o"), true)
	eq(last(app), "open_overlay confirm {id=demo-1,what=reopen}")
	eq(#app.calls, 1, "nothing is written")
	F.advance(0.1)
	keys.dispatch(app, { key = "o", text = "o" })
	eq(#app.calls, 1, "held, it acts once")

	app.calls, app.state.issue.status = {}, "open"
	eq(press(app, "o", "o"), false, "not offered for an open issue")
	eq(#app.calls, 0)
end

-- A heading has no issue, and folds all the same.
local function test_fold_keys_on_a_heading()
	local app = fake({ none = true, row = { kind = "section" } })
	eq(press(app, "h", "h"), true)
	eq(last(app), "fold true")
	eq(press(app, "l", "l"), true)
	eq(last(app), "fold false")
	eq(app.said, nil)
end

local function test_method_only_commands_take_no_keys()
	local km, errors = keymap.build({ select = "o", scope = { "S" } })
	eq(#errors, 2)
	assert(errors[1]:find("scope", 1, true), errors[1])
	assert(errors[2]:find("select", 1, true), errors[2])
	eq(km:lookup("any", "o"), nil)
	eq(km:lookup("any", "S"), nil)
end

local function test_rebind_and_errors()
	local km, errors = keymap.build({ close = "X", claim = { "a", "c" } })
	eq(#errors, 0)
	eq(km:lookup("issue", "X").name, "close")
	eq(km:lookup("issue", "x"), nil)
	eq(km:lookup("issue", "c").name, "claim")
	eq(km:lookup("issue", "a").name, "claim")
	local app = fake()
	app.keymap = km
	press(app, "c", "c")
	eq(last(app), "write claim {id=demo-1}")

	-- The first scope's command under the name it had.
	km, errors = keymap.build({ scope_ready = "9" })
	eq(#errors, 0, errors[1])
	eq(km:lookup("list", "9").name, "scope_focus")
	eq(km:lookup("list", "1"), nil)
	eq(km.named.scope_ready, nil)
	km, errors = keymap.build({ scope_ready = "9", scope_focus = "8" })
	eq(#errors, 0, errors[1])
	eq(km:lookup("list", "8").name, "scope_focus", "its own name goes first")
	eq(km:lookup("list", "9"), nil)
	-- Even when it is false: the old name does not stand in for it.
	km, errors = keymap.build({ scope_ready = "9", scope_focus = false })
	eq(km:lookup("list", "9"), nil, "scope_ready is not taken")
	eq(km:lookup("list", "1").name, "scope_focus", "the bad value leaves the default")
	eq(errors[1], "keys.scope_focus: want a key or a list of keys")

	km, errors = keymap.build({ nonesuch = "z", close = "a" })
	eq(#errors, 2)
	assert(errors[1]:find("nonesuch", 1, true), errors[1])
	assert(errors[2]:find("close", 1, true) and errors[2]:find("claim", 1, true), errors[2])
	eq(km:lookup("issue", "x").name, "close", "a clashing override is dropped")
	eq(km:lookup("issue", "a").name, "claim")

	-- A list key that would shadow a key of every context.
	km, errors = keymap.build({ toggle_view = "r" })
	eq(#errors, 1)
	eq(km:lookup("list", "t").name, "toggle_view")

	-- Two commands may swap, and contexts that are never live together may share.
	km, errors = keymap.build({ claim = "s", set_status = "a", follow = "o", open = "o" })
	eq(#errors, 0)
	eq(km:lookup("issue", "s").name, "claim")

	-- A keys setting that is no table is said to be wrong, and the defaults stand.
	km, errors = keymap.build("x")
	eq(#errors, 1)
	eq(errors[1], "keys: want a table of command = key")
	eq(km:lookup("issue", "x").name, "close")

	km, errors = keymap.build({ claim = "7", accept = "o", new = 3 })
	eq(#errors, 3)
	eq(km:lookup("issue", "a").name, "claim", "digits are scopes only")
	eq(km:lookup("overlay", "enter").name, "accept")

	km, errors = keymap.build({ claim = "shift+c", help = "shift+/", new = "c" })
	eq(#errors, 1, "shift+c is C, which closes and opens")
	eq(km:lookup("any", "?").name, "help")
	eq(km:lookup("issue", "c").name, "new")
	eq(km:methods().new.keys, nil, "a letter is never a method key")
	eq(keymap.build({ new = "f5" }):methods().new.keys[1].key, "f5")

	eq(keymap.build():lookup("issue", "x").name, "close", "overrides do not stick")
end

local function test_letter_same_meaning_everywhere()
	local meaning = {
		j = "down",
		k = "up",
	}
	local km = keymap.build()
	local seen = {}
	for _, command in ipairs(km.commands) do
		for _, key in ipairs(command.keys) do
			if key:match("^%a$") or key:match("^%p$") then
				local says = meaning[key] and (command.name:find(meaning[key], 1, true) and meaning[key])
					or command.name
				eq(says, seen[key] or says, key)
				seen[key] = says
			end
		end
	end
	eq(seen.j, "down")
end

local function test_repeat_guard()
	for _, key in ipairs({ "x", "a", "enter" }) do
		local app = fake()
		F.advance(1)
		local ev = { key = key, text = #key == 1 and key or nil }
		eq(keys.dispatch(app, ev), true)
		for _ = 1, 5 do
			F.advance(0.1)
			eq(keys.dispatch(app, ev), true, "a repeat is swallowed")
		end
		eq(#app.calls, 1, key .. " held acts once")
		F.advance(1)
		keys.dispatch(app, ev)
		eq(#app.calls, 2, key .. " pressed again acts")
	end

	local app = fake()
	press(app, "j", "j")
	F.advance(0.05)
	keys.dispatch(app, { key = "j", text = "j" })
	eq(#app.calls, 2, "moving repeats")

	-- The held key that opened a prompt does not type into it, nor accept it.
	for _, key in ipairs({ "x", "enter" }) do
		app = fake()
		press(app, key, key == "x" and "x" or nil)
		app.state.overlay = true
		F.advance(0.1)
		eq(keys.dispatch(app, { key = key, text = key == "x" and "x" or nil }), true)
		eq(#app.calls, 1, key .. " held into an overlay")
	end

	-- Nor does any other key that opened a box: n would type into the title of the form it asked for.
	for _, key in ipairs({ "n", "/", "s", "p", ".", "?" }) do
		app = fake()
		press(app, key, key)
		eq(#app.calls, 1, key)
		app.state.overlay = {}
		for _ = 1, 3 do
			F.advance(0.1)
			eq(keys.dispatch(app, { key = key, text = key }), true)
		end
		eq(#app.calls, 1, key .. " held into the box it opened")
		press(app, key, key)
		eq(last(app):match("^%S+"), "overlay_key", key .. " pressed again is the box's")
	end
	-- A hotkey that put another box in the place of its own, or closed it, is not the next one's to take.
	app = fake({ overlay = {} })
	press(app, "c", "c")
	app.state.overlay = {}
	F.advance(0.1)
	keys.dispatch(app, { key = "c", text = "c" })
	eq(#app.calls, 1, "held into the box that followed")
	app = fake({ overlay = {} })
	press(app, "t", "t")
	app.state.overlay = nil
	F.advance(0.1)
	eq(keys.dispatch(app, { key = "t", text = "t" }), true)
	eq(#app.calls, 1, "held past the box it closed")

	-- Typing a double letter in a field is not a held key, but a held enter still is.
	app = fake({ overlay = true })
	press(app, "a", "a")
	F.advance(0.1)
	keys.dispatch(app, { key = "a", text = "a" })
	eq(#app.calls, 2)
	press(app, "enter")
	app.state.overlay = nil
	F.advance(0.1)
	keys.dispatch(app, { key = "enter" })
	eq(#app.calls, 3, "the enter that closed the overlay does not open the row")

	-- A rebound command is guarded on its new key.
	app = fake()
	app.keymap = keymap.build({ claim = "c" })
	press(app, "c", "c")
	F.advance(0.1)
	keys.dispatch(app, { key = "c", text = "c" })
	eq(#app.calls, 1)
end

local function test_overlay_takes_every_key()
	local app = fake({ overlay = true })
	for _, key in ipairs({ "j", "q", "?", "esc" }) do
		eq(press(app, key, key ~= "esc" and key or nil), true)
		assert(last(app):find("^overlay_key "), last(app))
		assert(last(app):find("key=" .. key, 1, true), last(app))
	end
	eq(#app.calls, 4)
end

local function test_esc_ladder()
	local app = fake({ overlay = true, back = true, focus = "detail", query = "poll", popup = true })
	local function esc()
		keys.escape(app)
		return last(app)
	end
	eq(esc(), "close_overlay")
	app.state.overlay = nil
	eq(press(app, "esc"), true)
	eq(last(app), "back")
	app.state.back = false
	eq(esc(), "leave_detail")
	app.state.focus = "list"
	eq(esc(), "clear_search")
	app.state.query = ""
	eq(esc(), "close_block")
	app.state.popup = false
	local count = #app.calls
	eq(press(app, "esc"), true)
	eq(#app.calls, count, "a docked pane stays")
	press(app, "q", "q")
	eq(last(app), "close_block", "q closes a pane too")
end

local function hint_names(app, context)
	local out = {}
	for _, hint in ipairs(app.keymap:hints(app, context)) do
		out[#out + 1] = hint.command.name
	end
	return table.concat(out, " ")
end

local function hint(app, context, name)
	for _, one in ipairs(app.keymap:hints(app, context)) do
		if one.command.name == name then
			return one
		end
	end
end

local function test_blocker_hint_only_when_blocked()
	local app = fake({ waits = true })
	for _, context in ipairs({ "list", "detail" }) do
		local one = hint(app, context, "blocker")
		eq(one.key .. " " .. one.label, "b blocker", context)
		eq(one.prio, 4, context)
	end
	app.state.narrow, app.state.focus = true, "detail"
	eq(hint(app, "detail", "blocker").prio, 6)
	app.state.waits = false
	eq(hint(app, "detail", "blocker"), nil)
	eq(hint(app, "list", "blocker"), nil)
end

local function test_hints_on_a_heading()
	local app = fake({ wide = true, none = true, heading = { folded = false } })
	eq(hint_names(app, "list"), "open search new help")
	eq(hint(app, "list", "open").label, "fold")
	app.state.heading.folded, app.state.narrow = true, true
	eq(hint(app, "list", "open").label, "unfold")
	eq(hint_names(app, "list"), "open search new help")
end

local function test_hints()
	local app = fake({ wide = true })
	eq(hint_names(app, "list"), "open search claim set_status set_priority close new help")
	local open = hint(app, "list", "open")
	eq(open.key .. " " .. open.label, "↩ detail")
	local help = hint(app, "list", "help")
	eq(help.key .. " " .. help.label, "? help")
	eq(help.prio, 1)
	for _, one in ipairs(app.keymap:hints(app, "list")) do
		assert(one == one and one.priority == 100 - one.prio, one.command.name)
		assert(one.command == help.command or one.priority < help.priority, one.command.name)
	end
	-- A medium footer: the hints that stay longest.
	assert(hint(app, "list", "close").priority > hint(app, "list", "set_status").priority)
	app.state.wide, app.state.narrow = false, true
	eq(hint(app, "list", "open").label, "open")
	eq(hint(app, "list", "search").label, "find")
	assert(hint(app, "list", "actions"), "a narrow footer offers the actions menu")
	app.state.narrow = false
	eq(hint(app, "list", "search").label, "search")
	eq(hint_names(app, "detail"), "follow next_link claim set_status set_priority close new help")
	app.state.back = true
	assert(hint(app, "detail", "back"))
	-- In the detail the way back stays longer than the keys for links, and back outranks the actions menu.
	local function outlast(context, kept)
		for i = 2, #kept do
			local longer, shorter = hint(app, context, kept[i - 1]), hint(app, context, kept[i])
			assert(longer.priority > shorter.priority, kept[i] .. " outlasts " .. kept[i - 1])
			eq(longer.priority, 100 - longer.prio)
		end
	end
	outlast("detail", { "help", "back", "follow", "next_link", "close", "set_status" })
	assert(app.keymap:command("back").prio < app.keymap:command("actions").prio)
	-- The narrow detail is the phone's: what can be done to the issue first, the menu as "more", and no back, which
	-- its header has.
	app.state.narrow, app.state.focus = true, "detail"
	eq(hint_names(app, "detail"), "follow next_link claim set_status set_priority close new actions help")
	eq(hint(app, "detail", "actions").label, "more")
	outlast("detail", { "claim", "set_status", "close", "actions", "help", "follow", "next_link" })
	-- The narrow list names the menu, and ranks as everywhere.
	app.state.focus = "list"
	eq(hint(app, "list", "actions").label, "actions")
	outlast("list", { "help", "open", "search", "claim", "close", "set_status" })
	assert(hint(app, "list", "search").priority >= hint(app, "list", "actions").priority)
	app.state.narrow, app.state.focus = false, nil
	-- A box names what Enter does in it, and only a form has a next field.
	app.state.overlay = { kind = "prompt", accept = "close" }
	eq(hint_names(app, "overlay"), "accept cancel")
	eq(hint(app, "overlay", "accept").label, "close")
	app.state.overlay = { kind = "picker" }
	eq(hint(app, "overlay", "accept").label, "accept")
	app.state.overlay = { kind = "create", accept = "create" }
	eq(hint_names(app, "overlay"), "accept cancel next_field")
	-- A box that does not say what it is has no next field.
	app.state.overlay = true
	eq(hint_names(app, "overlay"), "accept cancel")
	app.state.overlay = {}
	eq(hint_names(app, "overlay"), "accept cancel")
end

local function test_hidden_commands()
	local app = fake()
	eq(hint(app, "list", "close").label, "close")
	app.state.issue = { id = "demo-1", status = "closed" }
	eq(hint(app, "list", "claim"), nil)
	eq(hint(app, "list", "close").label, "reopen")
	eq(app.keymap:title(app.keymap:command("close"), app), "Reopen")
	eq(press(app, "a", "a"), false)
	eq(app.said, "demo-1 is closed", "a key that cannot act says why")
	app.state.issue = { id = "demo-1", status = "open", assignee = "robin/abc" }
	eq(hint(app, "list", "claim"), nil)
	eq(press(app, "a", "a"), false)
	eq(app.said, "demo-1 has an assignee")
	eq(#app.calls, 0)
	-- Only a key that is about an issue: one that has nowhere to go says nothing.
	app.said = nil
	eq(press(app, "backspace"), false)
	eq(app.said, nil)

	for _, mark in ipairs({ "ancestor_only", "missing" }) do
		app = fake({ row = { kind = "ancestor", [mark] = true } })
		for _, key in ipairs({ "a", "s", "p", "x" }) do
			eq(press(app, key, key), false, mark .. " " .. key)
			eq(app.said, "demo-1 cannot be written to here", mark .. " " .. key)
		end
		eq(#app.calls, 0)
		press(app, "y", "y")
		eq(last(app), "copy_id demo-1")
	end

	app = fake({ none = true, row = { kind = "run" } })
	for _, key in ipairs({ "a", "s", "p", "x", "y" }) do
		app.said = nil
		eq(press(app, key, key), false, "no issue: " .. key)
		eq(app.said, "nothing selected", "no issue: " .. key)
	end
	press(app, "n", "n")
	eq(last(app), "open_overlay create {}")
	-- The menu opens all the same: it has tree or list, which is about no issue.
	press(app, ".", ".")
	eq(last(app), "open_overlay picker {what=actions}")
end

local function test_shift_slash_is_help()
	eq(keys.normalise({ key = "shift+/" }), "?")
	eq(keys.normalise({ key = "shift+/", text = "?" }), "?")
	eq(keys.normalise({ key = "?", text = "?" }), "?")
	eq(keys.normalise({ key = "shift+g", text = "G" }), "G")
	eq(keys.normalise({ key = "shift+c" }), "C")
	eq(keys.normalise({ key = "G" }), "G")
	eq(keys.normalise({ key = "space", text = " " }), "space")
	eq(keys.normalise({ key = "enter", text = "\r" }), "enter")
	eq(keys.normalise({ key = "shift+tab" }), "shift+tab")
	eq(keys.normalise({ key = "ctrl+d", text = "d" }), "ctrl+d")
	local app = fake()
	press(app, "shift+/")
	eq(last(app), "open_overlay help {}")
end

-- From rex-tui-capabilities.md: every block with a screen has these, and declaring one stops the plugin.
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

local function test_reserved_names()
	local methods = keymap.build():methods()
	for _, name in ipairs(RESERVED) do
		eq(methods[name], nil, name)
	end
end

local function test_methods_shape()
	local km = keymap.build()
	local methods = km:methods()
	local count = 0
	for _, command in ipairs(km.commands) do
		local method = methods[command.name]
		assert(method, command.name)
		assert(method.title ~= "" and method.description ~= "", command.name)
		eq(type(method.args), "table", command.name)
		count = count + 1
	end
	for name in pairs(methods) do
		count = count - 1
		local with_keys = name == "help" or name == "refresh" or name == "new"
		eq(methods[name].keys ~= nil, with_keys, name)
	end
	eq(count, 0, "one method a command, no name twice")
	eq(show(methods.help.keys), "{1={key=f1}}")
	eq(show(methods.refresh.keys), "{1={key=ctrl+r}}")
	eq(show(methods.new.keys), "{1={key=ctrl+n}}")
	eq(methods.set_status.args.status, "string?")
	eq(methods.set_status.args.id, "string?")
	eq(methods.select.args.id, "string")
	eq(methods.scope.args.name, "string")
	eq(methods.search.args.query, "string?")
end

-- Rex takes an args table that has the key "type" for a schema that is written out: { type = "string?" } made
-- every call of `new` with arguments fail on the server (docs/verified.md, "Two bugs it found").
local function test_an_argument_named_type()
	local methods = keymap.build():methods()
	for name, method in pairs(methods) do
		if method.args.type ~= nil then
			eq(method.args.type, "object", name .. ": what Rex reads as the schema's own type")
		end
	end
	local args = methods.new.args
	eq(args.additionalProperties, false)
	eq(args.required, nil, "every argument of new can be left out")
	eq(show(args.properties.type), "{type=string}")
	eq(show(args.properties.title), "{type=string}")
	eq(show(args.properties.priority), "{type=number}")
	eq(show(args.properties.parent), "{type=string}")
end

local function test_run_as_method()
	local app = fake()
	local km = app.keymap
	local function run(name, args)
		app.calls = {}
		local result, why = km:run(app, name, args)
		return last(app), result, why
	end
	eq(run("claim", {}), "write claim {id=demo-1}")
	eq(run("set_status", { status = "blocked" }), "write set_status {id=demo-1,status=blocked}")
	eq(run("set_status", {}), "open_overlay picker {id=demo-1,what=status}")
	eq(run("set_priority", { id = "demo-1", priority = 0 }), "write set_priority {id=demo-1,priority=0}")
	eq(run("close", { reason = "done" }), "write close {id=demo-1,reason=done}")
	eq(run("close"), "write close {id=demo-1}")
	eq(run("new", { title = "T", priority = 1 }), "write create {priority=1,title=T}")
	eq(run("new", {}), "open_overlay create {}")
	eq(run("select", { id = "demo-9" }), "select demo-9")
	eq(run("scope", { name = "all" }), "scope all")
	eq(run("search", { query = "poll" }), "search poll")
	eq(run("down"), "move 1")

	local call, result, why = run("claim", { id = "demo-9" })
	eq(call, nil)
	eq(result, nil)
	eq(why, "no such issue: demo-9")
	eq(select(3, run("scope", { name = "mine" })), "unknown scope: mine")
	eq(run("scope", { name = "focus" }), "scope focus")
	eq(run("scope", { name = "ready" }), "scope focus", "the old name")
	eq(run("scope_focus"), "scope focus")
	eq(select(3, run("scope_ready")), "unknown command: scope_ready")
	eq(select(3, run("nonesuch")), "unknown command: nonesuch")
	eq(select(3, run("accept")), "not available here")
	eq(select(3, run("back")), "not available here")
	eq(select(3, run("reopen")), "demo-1 is not closed")
	app.state.issue.status = "closed"
	eq(run("reopen"), "write reopen {id=demo-1}")
	eq(select(3, run("close")), "demo-1 is already closed")
	eq(select(3, run("claim")), "demo-1 is closed")
	app.state.row = { kind = "ancestor", ancestor_only = true }
	eq(select(3, run("set_priority", { priority = 1 })), "demo-1 cannot be written to here")
end

local function test_help_sections()
	local sections = keymap.build({ claim = "c" }):help_sections()
	local titles, found = {}, {}
	for _, section in ipairs(sections) do
		titles[#titles + 1] = section.title
		for _, entry in ipairs(section.entries) do
			found[section.title .. "|" .. entry.keys] = entry.title
		end
	end
	eq(table.concat(titles, ", "), "Anywhere, List, Selected issue, Detail, Overlay")
	eq(found["Selected issue|c"], "Claim")
	eq(found["List|j ↓"], "Move down")
	eq(found["Anywhere|? F1"], "Help")
end

test_table_matches_spec()
test_list_and_detail_keys_call_the_app()
test_reopen_asks_first()
test_bound_reopen_asks_first()
test_fold_keys_on_a_heading()
test_method_only_commands_take_no_keys()
test_rebind_and_errors()
test_letter_same_meaning_everywhere()
test_repeat_guard()
test_overlay_takes_every_key()
test_esc_ladder()
test_blocker_hint_only_when_blocked()
test_hints_on_a_heading()
test_hints()
test_hidden_commands()
test_shift_slash_is_help()
test_reserved_names()
test_methods_shape()
test_an_argument_named_type()
test_run_as_method()
test_help_sections()
print("keys ok")
