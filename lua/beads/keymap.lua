-- The one table of commands. Key dispatch, the footer's hints, help, the actions menu and the block's methods all
-- come from it. A command's run(app, args) has no args when a key or a tap asks for it, and a table when it is
-- called as a method. valid(app, id) says whether it is offered for that issue, or else for the one that the keys
-- act on.

local keys = require("beads.keys")
local views = require("beads.views")

local M = {}

local function has_issue(app, id)
	return app:target(id) ~= nil
end

-- A row that is only there to show what is under it, or whose issue is not loaded, is not written to.
local function writable(app, id)
	local issue, row = app:target(id)
	return issue ~= nil and not (row and (row.ancestor_only or row.missing))
end

local function claimable(app, id)
	if not writable(app, id) then
		return false
	end
	local issue = app:target(id)
	return not app:closed(issue) and (issue.assignee or "") == ""
end

local function closed(app, id)
	local issue = app:target(id)
	return issue ~= nil and app:closed(issue)
end

local function id_of(app, args)
	return app:target(args and args.id).id
end

-- A call of the app with fixed arguments.
local function call(method, ...)
	local fixed = { ... }
	return function(app)
		app[method](app, unpack(fixed))
	end
end

local function open_box(kind, what)
	return function(app, args)
		app:open_overlay(kind, { what = what, id = what and id_of(app, args) })
	end
end

-- The menu is about the issue that the keys act on; with none, it still has what is not about an issue.
local function actions(app, args)
	local one = app:target(args and args.id)
	app:open_overlay("picker", { what = "actions", id = one and one.id })
end

-- set_status and set_priority: with a value they write it, without one they ask.
local function choose(command, field, what)
	local ask = open_box("picker", what)
	return function(app, args)
		if args and args[field] ~= nil then
			return app:write(command, { id = id_of(app, args), [field] = args[field] })
		end
		ask(app, args)
	end
end

local function close(app, args)
	local issue = app:target(args and args.id)
	if not args then
		if app:closed(issue) then
			app:open_overlay("confirm", { what = "reopen", id = issue.id })
		else
			app:open_overlay("prompt", { what = "close", id = issue.id })
		end
	elseif app:closed(issue) then
		-- A script that says close must not reopen.
		return nil, issue.id .. " is already closed"
	else
		return app:write("close", { id = issue.id, reason = args.reason })
	end
end

local function reopenable(app, id)
	return writable(app, id) and closed(app, id)
end

local function reopen(app, args)
	if not args then
		return open_box("confirm", "reopen")(app)
	end
	return app:write("reopen", { id = id_of(app, args) })
end

local function new(app, args)
	if args and args.title then
		return app:write(
			"create",
			{ title = args.title, type = args.type, priority = args.priority, parent = args.parent }
		)
	end
	app:open_overlay("create", {})
end

local function scope(app, args)
	local name = views.scope_name(args and args.name)
	if not name then
		return nil, "unknown scope: " .. tostring(args and args.name)
	end
	app:scope(name)
end

local function select_issue(app, args)
	if not (args and args.id) then
		return nil, "an id is required"
	end
	return app:select(args.id)
end

local function search(app, args)
	if args and args.query then
		app:search(args.query)
	else
		app:open_overlay("prompt", { what = "search" })
	end
end

-- An overlay reads its own keys (keys.dispatch hands it the event), so these cannot be rebound.
local function in_box(app)
	return app:overlay() and true or false
end

local function boxed(key)
	return function(app)
		app:overlay_key({ key = key })
	end
end

-- What Enter does in the box that is open, where the box says: `close`, `reopen`, `create`.
local function accept_label(app)
	local box = app:overlay()
	return type(box) == "table" and box.accept or "accept"
end

local function in_form(app)
	local box = app:overlay()
	return type(box) == "table" and box.kind == "create"
end

local ID = { id = "string?" }

-- The detail of a narrow block, which is the phone's: its footer is for what can be done to the issue.
local function narrow_detail(app, context)
	return context == "detail" and app:narrow()
end

-- In the order of the footer. `prio`: the lower, the longer a hint stays in a narrow footer; `narrow_prio` is in
-- its place in the detail of a narrow block.
local COMMANDS = {
	-- The list.
	{ "down", "Move down", { "j", "down" }, "list", call("move", 1) },
	{ "up", "Move up", { "k", "up" }, "list", call("move", -1) },
	{ "first", "First row", { "g", "home" }, "list", call("edge", "first") },
	{ "last", "Last row", { "G", "end" }, "list", call("edge", "last") },
	{ "page_down", "Page down", { "ctrl+d", "pagedown" }, "list", call("page", 1) },
	{ "page_up", "Page up", { "ctrl+u", "pageup" }, "list", call("page", -1) },
	{
		"open",
		"Open the detail",
		{ "enter" },
		"list",
		call("open_detail"),
		hint = function(app)
			local heading = app:heading()
			if heading then
				return app.sidebar and app:sidebar() and "items" or heading.folded and "unfold" or "fold"
			end
			return app:wide() and not (app.sidebar and app:sidebar()) and "detail" or "open"
		end,
		prio = 2,
		once = true,
	},
	{ "other_pane", "Other pane", { "tab" }, "list", call("other_pane") },
	{ "fold", "Fold, or go to the parent or heading", { "h", "left" }, "list", call("fold", true) },
	{ "unfold", "Unfold, or go to the first child", { "l", "right" }, "list", call("fold", false) },
	{ "fold_all", "Fold or unfold all", { "Z" }, "list", call("fold_all") },
	{ "toggle_view", "Tree or list", { "t" }, "list", call("toggle_view") },
	{ "scope_focus", "Focus", { "1" }, "list", call("scope", "focus") },
	{ "scope_open", "Open", { "2" }, "list", call("scope", "open") },
	{ "scope_all", "All", { "3" }, "list", call("scope", "all") },
	{ "scope_closed", "Closed", { "4" }, "list", call("scope", "closed") },
	{ "toggle_closed", "Show or hide closed", { "C" }, "list", call("toggle_closed") },
	{
		"search",
		"Search",
		{ "/" },
		"list",
		search,
		hint = function(app)
			return app:narrow() and "find" or "search"
		end,
		prio = 3,
		args = { query = "string?" },
	},

	-- The detail.
	{ "scroll_down", "Scroll down", { "j", "down" }, "detail", call("scroll", 1) },
	{ "scroll_up", "Scroll up", { "k", "up" }, "detail", call("scroll", -1) },
	{ "scroll_page_down", "Scroll a page down", { "ctrl+d", "pagedown" }, "detail", call("scroll_page", 1) },
	{ "scroll_page_up", "Scroll a page up", { "ctrl+u", "pageup" }, "detail", call("scroll_page", -1) },
	{
		"follow",
		"Follow the link",
		{ "enter" },
		"detail",
		call("follow"),
		hint = "follow",
		hint_when = function(app)
			return not app.can_follow or app:can_follow()
		end,
		prio = 4,
		narrow_prio = 6,
		once = true,
	},
	{ "next_link", "Next link", { "tab" }, "detail", call("link", 1), hint = "next link", prio = 5, narrow_prio = 7 },
	{ "prev_link", "Previous link", { "shift+tab" }, "detail", call("link", -1) },
	{
		"back",
		"Back",
		{ "backspace" },
		"detail",
		call("back"),
		hint = "back",
		prio = 2,
		-- The header of a narrow detail has `‹ back`.
		hint_when = function(app, context)
			return not narrow_detail(app, context)
		end,
		valid = function(app)
			return app:has_back()
		end,
	},

	-- The selected issue.
	{
		"blocker",
		"Go to the blocker",
		{ "b" },
		"issue",
		function(app, args)
			return app:to_blocker(id_of(app, args))
		end,
		hint = "blocker",
		hint_when = function(app)
			return app:waits()
		end,
		prio = 4,
		narrow_prio = 2,
		args = ID,
		valid = has_issue,
	},
	{
		"claim",
		"Claim",
		{ "a" },
		"issue",
		function(app, args)
			return app:write("claim", { id = id_of(app, args) })
		end,
		hint = "claim",
		prio = 5,
		narrow_prio = 6,
		args = ID,
		valid = claimable,
		once = true,
	},
	{
		"set_status",
		"Set the status",
		{ "s" },
		"issue",
		choose("set_status", "status", "status"),
		hint = "status",
		prio = 7,
		narrow_prio = 7,
		args = { id = "string?", status = "string?" },
		valid = writable,
	},
	{
		"set_priority",
		"Set the priority",
		{ "p" },
		"issue",
		choose("set_priority", "priority", "priority"),
		hint = "priority",
		prio = 8,
		args = { id = "string?", priority = "number?" },
		valid = writable,
	},
	{
		"close",
		"Close",
		{ "x" },
		"issue",
		close,
		hint = "close",
		prio = 6,
		narrow_prio = 8,
		args = { id = "string?", reason = "string?" },
		valid = writable,
		once = true,
		closed_title = "Reopen",
		closed_hint = "reopen",
		help_title = "Close, or reopen",
	},
	{ "reopen", "Reopen", {}, "issue", reopen, args = ID, valid = reopenable, once = true },
	{
		"new",
		"New issue",
		{ "n", "ctrl+n" },
		"issue",
		new,
		hint = "new",
		prio = 9,
		on_heading = true, -- a new issue needs no issue to be made
		method_keys = { "ctrl+n" },
		args = { title = "string?", type = "string?", priority = "number?", parent = "string?" },
	},
	{
		"copy_id",
		"Copy the ID",
		{ "y" },
		"issue",
		function(app, args)
			app:copy_id(id_of(app, args))
		end,
		args = ID,
		valid = has_issue,
	},
	{
		"copy_brief",
		"Copy a brief for an agent",
		{ "Y" },
		"issue",
		function(app, args)
			return app:copy_brief(id_of(app, args))
		end,
		args = ID,
		valid = has_issue,
	},
	{
		"actions",
		"Actions",
		{ "." },
		"issue",
		actions,
		hint = function(app, context)
			return narrow_detail(app, context) and "more" or "actions"
		end,
		prio = 1,
		narrow_prio = 1,
		args = ID,
		valid = function(app, id)
			return id == nil or has_issue(app, id)
		end,
		-- Wide footers have the keys themselves.
		hint_when = function(app)
			return app:narrow()
		end,
	},

	-- Anywhere.
	{ "escape", "Step back", { "esc" }, "any", keys.escape },
	{ "refresh", "Refresh", { "r", "ctrl+r" }, "any", call("refresh"), method_keys = { "ctrl+r" } },
	{ "quit", "Close the viewer", { "q" }, "any", call("close_block") },
	{
		"help",
		"Help",
		{ "?", "f1" },
		"any",
		open_box("help"),
		hint = "help",
		prio = 1,
		narrow_prio = 3,
		method_keys = { "f1" },
	},
	{ "toggle_layout", "Detail beside or below", { "v" }, "any", call("toggle_layout") },
	{ "select", "Select an issue", {}, "any", select_issue, args = { id = "string" }, method_only = true },
	{ "scope", "Show a scope", {}, "any", scope, args = { name = "string" }, method_only = true },

	-- A box that is open.
	{ "choose_up", "Choose the one above", { "up" }, "overlay", boxed("up"), valid = in_box },
	{ "choose_down", "Choose the one below", { "down" }, "overlay", boxed("down"), valid = in_box },
	{ "accept", "Accept", { "enter" }, "overlay", boxed("enter"), hint = accept_label, prio = 1, valid = in_box },
	{ "cancel", "Cancel", { "esc" }, "overlay", boxed("esc"), hint = "cancel", prio = 2, valid = in_box },
	{
		"next_field",
		"Next field",
		{ "tab" },
		"overlay",
		boxed("tab"),
		hint = "next field",
		prio = 3,
		valid = in_box,
		hint_when = in_form,
	},
}

local SECTIONS = {
	{ "any", "Anywhere" },
	{ "list", "List" },
	{ "issue", "Selected issue" },
	{ "detail", "Detail" },
	{ "overlay", "Overlay" },
}

-- The contexts whose keys are looked up together with those of a context.
local LIVE = {
	any = { any = true, list = true, detail = true, issue = true },
	list = { any = true, list = true, issue = true },
	detail = { any = true, detail = true, issue = true },
	issue = { any = true, list = true, detail = true, issue = true },
	overlay = { overlay = true },
}

local SHOWN = {
	enter = "↩",
	backspace = "⌫",
	up = "↑",
	down = "↓",
	left = "←",
	right = "→",
	pageup = "PgUp",
	pagedown = "PgDn",
	home = "Home",
	["end"] = "End",
	f1 = "F1",
}

local Keymap = {}
Keymap.__index = Keymap

function Keymap:command(name)
	return self.named[name]
end

function Keymap:lookup(context, key)
	return self.bound[context] and self.bound[context][key]
end

-- Whether a key is bound to a command that a held key runs once.
function Keymap:once(key)
	for _, command in ipairs(self.commands) do
		if command.once then
			for _, bound in ipairs(command.keys) do
				if bound == key then
					return true
				end
			end
		end
	end
	return false
end

function Keymap:title(command, app)
	return command.closed_title and closed(app) and command.closed_title or command.title
end

local function hint_of(command, app, context)
	local here = command.context == context
		or context ~= "overlay" and (command.context == "issue" or command.context == "any")
	if not (here and command.hint and command.keys[1]) then
		return
	end
	-- A heading is no issue, so what is about one is not offered there.
	if command.context == "issue" and not command.on_heading and context == "list" and app:heading() then
		return
	end
	if command.valid and not command.valid(app) or command.hint_when and not command.hint_when(app, context) then
		return
	end
	local label = command.hint
	if command.closed_hint and closed(app) then
		label = command.closed_hint
	elseif type(label) == "function" then
		label = label(app, context)
	end
	local prio = narrow_detail(app, context) and command.narrow_prio or command.prio
	local key = command.keys[1]
	-- Rex drops the lowest `priority` first.
	return {
		label = label,
		key = SHOWN[key] or key,
		prio = prio,
		priority = 100 - prio,
		command = command,
	}
end

-- The footer's hints for "list", "detail" or "overlay", in the order to show them.
function Keymap:hints(app, context)
	local out = {}
	for _, command in ipairs(self.commands) do
		out[#out + 1] = hint_of(command, app, context)
	end
	return out
end

-- Rex reads an args table that has the key "type" as a schema that is written out, so the arguments of a command
-- that has one of that name are written out: as what Rex makes of { name = "string?" } itself.
local function written_out(args)
	local properties, required = {}, {}
	for name, kind in pairs(args) do
		local base = kind:gsub("%?$", "")
		properties[name] = { type = base }
		if base == kind then
			required[#required + 1] = name
		end
	end
	table.sort(required)
	return {
		type = "object",
		additionalProperties = false,
		properties = properties,
		required = required[1] and required or nil,
	}
end

function Keymap:methods()
	local out = {}
	for _, command in ipairs(self.commands) do
		local declared
		for _, key in ipairs(command.method_keys or {}) do
			declared = declared or {}
			declared[#declared + 1] = { key = key }
		end
		local args = {}
		for name, type_of in pairs(command.args or {}) do
			args[name] = type_of
		end
		out[command.name] = {
			title = command.title,
			description = command.description,
			args = args.type and written_out(args) or args,
			keys = declared,
		}
	end
	return out
end

-- Why a command that is not valid was refused.
local function refusal(command, app, id)
	if not (command.args and command.args.id) then
		return "not available here"
	end
	local issue = app:target(id)
	if not issue then
		return id and "no such issue: " .. id or "nothing selected"
	elseif command.name == "claim" and writable(app, id) then
		return issue.id .. (app:closed(issue) and " is closed" or " has an assignee")
	elseif command.name == "reopen" and writable(app, id) then
		return issue.id .. " is not closed"
	end
	return issue.id .. " cannot be written to here"
end

-- What to tell someone whose key ran a command that is not valid for the issue the keys act on. nil for a
-- command that is not about an issue: a key with nowhere to go says nothing.
function Keymap:why_not(command, app)
	if command.args and command.args.id then
		return refusal(command, app)
	end
end

-- Runs a command as a method call: what it returns, true when it returns nothing, or nil and why not.
function Keymap:run(app, name, args)
	local command = self.named[name]
	if not command then
		return nil, "unknown command: " .. name
	end
	args = args or {}
	if command.valid and not command.valid(app, args.id) then
		return nil, refusal(command, app, args.id)
	end
	local result, why = command.run(app, args)
	if result == nil and why == nil then
		return true
	end
	return result, why
end

function Keymap:help_sections()
	local out = {}
	for _, section in ipairs(SECTIONS) do
		local entries = {}
		for _, command in ipairs(self.commands) do
			if command.context == section[1] and command.keys[1] then
				local shown = {}
				for i, key in ipairs(command.keys) do
					shown[i] = SHOWN[key] or key
				end
				entries[#entries + 1] = { keys = table.concat(shown, " "), title = command.help_title or command.title }
			end
		end
		out[#out + 1] = { title = section[2], entries = entries }
	end
	return out
end

-- An override's keys, normalised, or nil and what is wrong with it.
local function wanted(command, value)
	local list = type(value) == "string" and { value } or value
	if type(list) ~= "table" then
		return nil, "want a key or a list of keys"
	end
	local out = {}
	for i, key in ipairs(list) do
		if type(key) ~= "string" or key == "" then
			return nil, "want a key or a list of keys"
		end
		key = keys.normalise({ key = key })
		if key:match("^%d$") and not command.name:match("^scope_") then
			return nil, "number keys are for scopes only"
		end
		out[i] = key
	end
	return out
end

local function defaults()
	local commands = {}
	for i, row in ipairs(COMMANDS) do
		local command = { name = row[1], title = row[2], keys = row[3], context = row[4], run = row[5] }
		command.description = row[2] .. "."
		for field, value in pairs(row) do
			if type(field) == "string" then
				command[field] = value
			end
		end
		commands[i] = command
	end
	return commands
end

-- The first two commands that share a key while both are live, one of them rebound.
local function clash(commands, changed)
	for i, one in ipairs(commands) do
		for j = i + 1, #commands do
			local two = commands[j]
			if (changed[one.name] or changed[two.name]) and LIVE[one.context][two.context] then
				for _, key in ipairs(one.keys) do
					for _, other in ipairs(two.keys) do
						if key == other then
							return one, two, key
						end
					end
				end
			end
		end
	end
end

local function rebind(command, list)
	-- Only keys that are never text can be declared on a method.
	if command.method_keys then
		command.method_keys = {}
		for _, key in ipairs(list) do
			if key:match("^f%d+$") or key:match("^ctrl%+") then
				table.insert(command.method_keys, key)
			end
		end
	end
	command.keys = list
end

-- overrides = { name = key or { keys } }. An override that cannot be applied leaves the command as it was and is
-- named in the errors.
function M.build(overrides)
	local commands, named, errors = defaults(), {}, {}
	if overrides ~= nil and type(overrides) ~= "table" then
		errors[1] = "keys: want a table of command = key"
		overrides = nil
	end
	for _, command in ipairs(commands) do
		named[command.name] = command
	end
	-- scope_focus was scope_ready once.
	if overrides and overrides.scope_ready ~= nil then
		local given = overrides
		overrides = {}
		for name, value in pairs(given) do
			overrides[name] = value
		end
		if overrides.scope_focus == nil then
			overrides.scope_focus = overrides.scope_ready
		end
		overrides.scope_ready = nil
	end
	local names = {}
	for name in pairs(overrides or {}) do
		names[#names + 1] = name
	end
	table.sort(names, function(a, b)
		return tostring(a) < tostring(b)
	end)
	local changed = {}
	for _, name in ipairs(names) do
		local command, list, why = named[name], nil, "unknown command"
		if command and command.context == "overlay" then
			why = "the keys of an overlay cannot be changed"
		elseif command and command.method_only then
			why = "takes arguments, so it cannot have a key"
		elseif command then
			list, why = wanted(command, overrides[name])
		end
		if list then
			changed[name] = { keys = command.keys, method_keys = command.method_keys }
			rebind(command, list)
		else
			errors[#errors + 1] = ("keys.%s: %s"):format(tostring(name), why)
		end
	end
	-- Each round puts at least one command back, and the defaults do not clash.
	while true do
		local one, two, key = clash(commands, changed)
		if not one then
			break
		end
		errors[#errors + 1] = ("keys: %s and %s both use %s"):format(one.name, two.name, key)
		for _, command in ipairs({ one, two }) do
			local was = changed[command.name]
			if was then
				command.keys, command.method_keys = was.keys, was.method_keys
				changed[command.name] = nil
			end
		end
	end
	local bound = {}
	for _, command in ipairs(commands) do
		bound[command.context] = bound[command.context] or {}
		for _, key in ipairs(command.keys) do
			bound[command.context][key] = command
		end
	end
	return setmetatable({ commands = commands, named = named, bound = bound }, Keymap), errors
end

return M
