-- The boxes that are drawn over the block: a picker of values or actions, the prompts in the bottom rows (search,
-- the reason for a close), the confirm, the form for a new issue, and help. One is open at a time, in
-- app.cache.overlay, and takes every key; help alone can go over another and gives it back. A box is a table:
--   kind    "picker" | "prompt" | "confirm" | "create" | "help"
--   what    picker: "status" | "priority" | "actions"; prompt: "search" | "close"; confirm: "reopen"
--   id      the issue it is about, when it is about one
--   accept  what Enter does, for the footer's hint
-- and what its kind keeps: a picker's items and `at`, a prompt's field, a form's title, types, type, priority,
-- parent and focus, help's scroll and the box under it.
--
-- Nothing here runs bd: a box that is accepted calls app:write, and a search calls app:search.

local issue = require("beads.issue")
local keys = require("beads.keys")
local paint = require("beads.paint")
local plugin = require("beads")
local text = require("beads.text")
local SCOPES = require("beads.views").SCOPES

local M = {}

local NARROW = 60
local PICKER_LEAST = 30 -- cells inside a picker
local FORM_MOST = 57 -- cells of the form for a new issue, with its edges
local FORM_ROWS = 5
local HELP_KEYS_MOST = 12 -- cells of the keys column
local CONFIRM_KEYS = 21 -- cells of `↩ reopen · esc cancel`
local TITLE_LEAST = 12 -- of a title, beside the keys of a confirm
local GONE = "%s was closed or removed"
local NOTHING = "nothing to choose"
local TITLES = { status = "Status", priority = "Priority", actions = "Actions", scope = "Scope" }
local BUILT_IN =
	{ { name = "open" }, { name = "in_progress" }, { name = "blocked" }, { name = "deferred" }, { name = "closed" } }
local FIELDS = { "title", "type", "priority", "parent" }
local LABELS = { title = "Title", type = "Type", priority = "Prio", parent = "Parent" }
local NO_PARENT = "(⌫ none)"
local FORM_KEYS = "tab next field · ←→ choose · ↩ create · esc cancel"
local HELP_KEYS = { "j k scroll · any other key closes", "j k scroll · esc closes" } -- the first that fits
-- What a box that is being filled in says when another is asked for.
local KEPT = {
	create = "the new issue is not done: ↩ creates it, esc cancels",
	prompt = "the close is not done: ↩ closes, esc cancels",
}

local span = paint.span

local function top(app)
	return app.cache.overlay
end

-- The issue with that ID, as the list or a `show` has it.
local function known(app, id)
	local s = app.cache.store
	return s.by_id[id] or s.shows[id] and s.shows[id].issue
end

local function trim(value)
	return (value:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Pickers. An item: key, label, value, now (the value the issue has), and for the painter mark = { text, role }
-- and role, the label's.

-- The first letter of a name that no item before it has.
local function free_letter(name, taken)
	for letter in name:lower():gmatch("%a") do
		if not taken[letter] then
			taken[letter] = true
			return letter
		end
	end
end

local function status_items(app, one)
	local s = app.cache.store
	local items, taken = {}, {}
	for _, status in ipairs(#s.statuses > 0 and s.statuses or BUILT_IN) do
		-- Closing asks for a reason, so `closed` goes on to the close prompt.
		local closes = status.name == "closed"
		local mark, role = paint.mark({ status = status.name }, s)
		items[#items + 1] = {
			key = free_letter(status.name, taken),
			-- As the rest of the viewer writes a status: `in progress`. The value stays bd's name.
			label = status.name:gsub("_", " ") .. (closes and "…" or ""),
			mark = { text = mark, role = role },
			value = status.name,
			now = status.name == one.status,
			closes = closes,
		}
	end
	return items
end

local function priority_items(_, one)
	local items = {}
	for n = 0, 4 do
		local label, role = paint.priority({ priority = n })
		items[#items + 1] = { key = tostring(n), label = label, role = role, value = n, now = n == one.priority }
	end
	return items
end

-- Every command of the key table that is about an issue and applies to this one, under its own key; then tree or
-- list, which a narrow block has no other tap for. one: nil when no issue is selected.
local function action_items(app, one)
	local items = {}
	for _, command in ipairs(app.keymap.commands) do
		local applies = one and command.context == "issue" and command.keys[1] and command.name ~= "actions"
		-- Its key still says there is nothing to wait on; the menu does not offer it.
		applies = applies and (command.name ~= "blocker" or app:waits(one.id))
		if applies and (not command.valid or command.valid(app, one.id)) then
			items[#items + 1] = { key = command.keys[1], label = app.keymap:title(command, app), value = command.name }
		end
	end
	local find = app.keymap:command("search")
	if app:narrow() and app:focus() == "list" and find.keys[1] then
		items[#items + 1] = { key = find.keys[1], label = "Search", value = "search" }
	end
	local toggle = app.keymap:command("toggle_view")
	if toggle.keys[1] then
		-- Named by what it switches to.
		local label = app.state.view == "tree" and "show as list" or "show as tree"
		if app.state.scope == "focus" then
			label = "show in tree"
		end
		items[#items + 1] = { key = toggle.keys[1], label = label, value = toggle.name }
	end
	local layout = app.keymap:command("toggle_layout")
	if layout.keys[1] and app:can_choose_layout() then
		local label = app.state.layout == "below" and "detail beside" or "detail below"
		items[#items + 1] = { key = layout.keys[1], label = label, value = layout.name }
	end
	return items
end

local function scope_items(app)
	local items = {}
	for i, scope in ipairs(SCOPES) do
		items[i] = { key = tostring(i), label = scope[2], value = scope[1], now = app.state.scope == scope[1] }
	end
	return items
end

local ITEMS = { status = status_items, priority = priority_items, actions = action_items, scope = scope_items }

-- The first item from `at` on that can be chosen, going round by `step`.
local function choosable(items, at, step)
	for _ = 1, #items do
		if items[at] and not items[at].now then
			return at
		end
		at = (at + step - 1) % #items + 1
	end
	return at
end

local function picker(app, opts)
	local build = ITEMS[opts.what]
	local one = opts.id and app:target(opts.id)
	if not (build and (one or opts.what == "actions" or opts.what == "scope")) then
		return nil, "nothing selected"
	end
	local items = build(app, one)
	if #items == 0 then
		return nil, NOTHING
	end
	return { kind = "picker", what = opts.what, id = one and one.id, items = items, at = choosable(items, 1, 1) }
end

-- Prompts, the confirm, the form, help

local function field(value)
	return rex.tui.field({ text = value or "" })
end

local function prompt(app, opts)
	if opts.what == "search" then
		-- A filter that was kept is there to be changed.
		return { kind = "prompt", what = "search", field = field(app:query()) }
	end
	local one = opts.what == "close" and opts.id and app:target(opts.id)
	if not one then
		return nil, "nothing selected"
	end
	return { kind = "prompt", what = "close", id = one.id, field = field(), accept = "close" }
end

local function confirm(app, opts)
	local one = opts.what == "reopen" and opts.id and app:target(opts.id)
	if not one then
		return nil, "nothing selected"
	end
	return { kind = "confirm", what = "reopen", id = one.id, accept = "reopen" }
end

-- The types of the project, and which of them a new issue has unless told otherwise: the one bd calls its
-- default, else the first.
local function types_of(app)
	local names, default = {}, 1
	for i, one in ipairs(app.cache.store.types) do
		names[i] = one.name
	end
	for i, one in ipairs(app.cache.store.types) do
		if (one.description or ""):find("(default)", 1, true) then
			default = i
			break
		end
	end
	if #names == 0 then
		names[1] = "task"
	end
	return names, default
end

local function create(app)
	local names, default = types_of(app)
	-- Inside an epic, the new issue starts as a child of the same parent.
	local one = app:target()
	local parent = one and issue.valid_id(one.parent) and one.parent or nil
	return {
		kind = "create",
		title = field(),
		types = names,
		type = default,
		priority = 2,
		parent = parent,
		focus = "title",
		accept = "create",
	}
end

local function help()
	return { kind = "help", scroll = 0 }
end

local OPEN = { picker = picker, prompt = prompt, confirm = confirm, create = create, help = help }

-- Whether giving the box up would lose what was typed into it.
local function unfinished(box)
	return box.kind == "create" or box.kind == "prompt" and box.what == "close" and box.field.text ~= ""
end

-- The issue that a box depends on: a form's is the parent it offers.
local function issue_of(box)
	if box.kind == "create" then
		return box.parent
	end
	return box.id
end

-- What to say of a box whose issue is no longer what the box is about; nil while it is. An issue that the list
-- held is gone when the list drops it; one that the list never held, when nothing knows it any more.
local function lost(app, box)
	local id = issue_of(box)
	if not id then
		return nil
	end
	local listed = app.cache.store.by_id[id]
	local one = listed or known(app, id)
	if box.listed and not listed or not one then
		return GONE:format(id)
	elseif box.kind == "prompt" and app:closed(one) then
		return GONE:format(id)
	elseif box.kind == "confirm" and not app:closed(one) then
		return id .. " is no longer closed"
	end
end

local function draft_key(kind, what, id)
	if kind == "create" then
		return "new"
	elseif kind == "prompt" and what == "close" and id then
		return "close:" .. id
	end
end

-- opts: what and id, as the key table gives them. True when the box is open; nil and why not.
function M.open(app, kind, opts)
	opts = opts or {}
	local cache = app.cache
	local box = cache.overlay
	if kind == "help" then
		-- F1 is a method on Rex 1.1.0-preview.4 and never reaches key(): asked for again, help goes.
		if box and box.kind == "help" then
			M.close(app)
		else
			local over = help()
			over.under = box
			cache.overlay = over
		end
		return true
	end
	if box and box.kind == "help" then
		box = box.under
	end
	-- So do ctrl+n and whatever else is called as a method: a box that is being filled in is not given up.
	if box and unfinished(box) then
		cache.overlay = box
		if box.kind ~= kind or box.id ~= opts.id then
			app:say(KEPT[box.kind])
		end
		return nil, KEPT[box.kind]
	end
	local build = OPEN[kind]
	if not build then
		return nil, "unknown box: " .. tostring(kind)
	end
	local key = draft_key(kind, opts.what, opts.id)
	local saved = key and cache.drafts and cache.drafts[key]
	local made, why
	if saved then
		cache.drafts[key] = nil
		if not lost(app, saved) then
			made = saved
		elseif kind == "create" then
			saved.parent = nil
			made = saved
		end
	end
	if not made then
		made, why = build(app, opts)
	end
	if not made then
		app:say(why)
		return nil, why
	end
	local id = issue_of(made)
	made.listed = id ~= nil and cache.store.by_id[id] ~= nil
	cache.overlay = made
	return true
end

-- Closes the box; help gives back the one it was over. why: a message for the footer.
function M.close(app, why)
	local box = top(app)
	app.cache.overlay = box and box.under or nil
	if why then
		app:say(why)
	end
	app:redraw()
end

-- What Esc does: the box goes and nothing is written. A search that was being typed is cleared.
function M.cancel(app)
	local box = top(app)
	if not box then
		return
	end
	M.close(app)
	if box.kind == "prompt" and box.what == "search" then
		app:clear_search()
	end
end

-- A press beside a box puts it away, and a search keeps its filter. A box that is being filled in stays, for its
-- footer to accept or cancel.
function M.tap_away(app)
	local box = top(app)
	if box and box.kind ~= "create" and not (box.kind == "prompt" and box.what == "close") then
		M.close(app)
	end
end

-- Brings a box up to date with the list. What to say when it has to go; nil when it stays: a form goes on
-- without a parent that is gone, and a picker shows the issue as it is now.
local function refresh(app, box)
	local why = lost(app, box)
	if box.kind == "create" then
		if why then
			box.parent = nil
			app:say(why)
		end
		return nil
	elseif why then
		return why
	elseif box.kind == "picker" then
		local chosen = box.items[box.at] and box.items[box.at].value
		box.items, box.at = ITEMS[box.what](app, known(app, box.id)), 1
		if #box.items == 0 then
			return NOTHING
		end
		for i, item in ipairs(box.items) do
			if item.value == chosen then
				box.at = i
			end
		end
		box.at = choosable(box.items, box.at, 1)
	end
end

-- After the list was built again: a box whose issue is gone closes and says so.
function M.revalidate(app)
	local box = top(app)
	if not box then
		return
	end
	-- Help may be over one.
	local why = box.under and refresh(app, box.under)
	if why then
		box.under = nil
		app:say(why)
	end
	why = refresh(app, box)
	if why then
		M.close(app, why)
	end
end

-- Choosing and accepting

-- Runs an action of the menu as its key would. The keys act on the issue that is selected, so when that is no
-- longer the menu's, nothing is done.
local function act(app, id, name)
	local command = app.keymap:command(name)
	local one = app:target()
	if name == "search" then
		app:open_overlay("prompt", { what = "search" })
	elseif name == "toggle_view" or name == "toggle_layout" then
		-- About no issue. Tree or list is the list's key, so the list gets the focus, to show what changed. It is run
		-- and not pressed: the key that chose it may be its own, which would pass for a held one.
		if name == "toggle_view" and app:focus() == "detail" then
			app:leave_detail()
		end
		command.run(app)
	elseif not (one and one.id == id) then
		app:say(id .. " is no longer selected")
	elseif command.valid and not command.valid(app) then
		app:say(app.keymap:why_not(command, app) or "not available here")
	else
		command.run(app)
	end
end

-- Takes item `at` of the picker that is open: the value is written, or the action run. The value that the issue
-- has cannot be taken. Whether it was taken.
function M.choose(app, at)
	local box = top(app)
	local item = box and box.kind == "picker" and box.items[at]
	if not item or item.now then
		return false
	end
	local id = box.id
	M.close(app)
	if box.what == "scope" then
		app:scope(item.value)
	elseif box.what == "actions" then
		act(app, id, item.value)
	elseif item.closes then
		M.open(app, "prompt", { what = "close", id = id })
	elseif box.what == "status" then
		app:write("set_status", { id = id, status = item.value })
	else
		app:write("set_priority", { id = id, priority = item.value })
	end
	return true
end

-- A tap on a part of the form (draw.lua's hits.overlay.targets): it goes to that field, takes the chip there, or
-- takes the parent away.
function M.tap_field(app, target)
	local box = top(app)
	box.focus = target.focus
	box.type = target.type or box.type
	box.priority = target.priority or box.priority
	if target.clear then
		box.parent = nil
	end
	app:redraw()
end

local function picker_key(app, box, key)
	local count = #box.items
	if count == 0 then
		return
	elseif key == "up" or key == "down" then
		local step = key == "up" and -1 or 1
		box.at = choosable(box.items, (box.at + step - 1) % count + 1, step)
	elseif key == "enter" then
		M.choose(app, box.at)
	else
		for i, item in ipairs(box.items) do
			if item.key == key then
				M.choose(app, i)
				break
			end
		end
	end
end

-- A definitely failed write keeps what the user typed. If another overlay owns the screen, reopening the
-- same form restores its saved input. Never reopen a submitted form when bd may have applied the write.
local function write_from(app, box, op, args)
	local cache, remembered = app.cache, false
	local function remember()
		remembered = true
		if cache.toast then
			cache.toast.form = box
		end
		if cache.overlay == nil and not lost(app, box) then
			cache.overlay = box
		else
			local key = draft_key(box.kind, box.what, box.id)
			if key then
				cache.drafts = cache.drafts or {}
				cache.drafts[key] = box
			end
		end
	end
	cache.overlay = nil
	local ok, _, how = app:write(op, args, function(result)
		if not result.ok and not result.may_have_run then
			remember()
		end
	end)
	if not ok and how == "kept" and not remembered then
		remember()
	end
end

-- The search follows the field: every change is the query at once.
local function searched(app, box)
	if box.field.text ~= app:query() then
		app:search(box.field.text)
	end
end

local function prompt_key(app, box, key, ev)
	if box.what == "search" then
		if key == "enter" then
			-- The filter stays.
			return M.close(app)
		end
		box.field:key(ev)
		return searched(app, box)
	elseif key ~= "enter" then
		box.field:key(ev)
		return
	end
	local reason = trim(text.clean_line(box.field.text))
	write_from(app, box, "close", { id = box.id, reason = reason ~= "" and reason or nil })
end

local function confirm_key(app, box, key)
	if key == "enter" then
		M.close(app)
		app:write(box.what, { id = box.id })
	end
end

local function step_focus(box, step)
	for i, name in ipairs(FIELDS) do
		if name == box.focus then
			box.focus = FIELDS[(i + step - 1) % #FIELDS + 1]
			return
		end
	end
end

local function submit(app, box)
	local title = trim(text.clean_line(box.title.text))
	if title == "" then
		box.focus = "title"
		app:say("a new issue needs a title", { error = true })
		return
	end
	local fields = { title = title, type = box.types[box.type], priority = box.priority, parent = box.parent }
	write_from(app, box, "create", fields)
end

local function create_key(app, box, key, ev)
	if key == "enter" then
		submit(app, box)
	elseif key == "tab" or key == "down" then
		step_focus(box, 1)
	elseif key == "shift+tab" or key == "up" then
		step_focus(box, -1)
	elseif box.focus == "title" then
		box.title:key(ev)
	elseif key == "left" or key == "right" then
		local step = key == "left" and -1 or 1
		if box.focus == "type" then
			box.type = math.max(1, math.min(#box.types, box.type + step))
		elseif box.focus == "priority" then
			box.priority = math.max(0, math.min(4, box.priority + step))
		end
	elseif key == "backspace" and box.focus == "parent" then
		box.parent = nil
	end
end

local SCROLLS = {
	j = 1,
	down = 1,
	k = -1,
	up = -1,
	pagedown = "page",
	["ctrl+d"] = "page",
	pageup = "back",
	["ctrl+u"] = "back",
	g = "first",
	home = "first",
	G = "last",
	["end"] = "last",
}

local function help_key(app, box, key)
	local by = SCROLLS[key]
	if not by then
		-- Any other key closes it, Esc among them.
		return M.close(app)
	end
	local page = math.max(1, (box.page or 10) - 1)
	if by == "first" then
		box.scroll = 0
	elseif by == "last" then
		box.scroll = math.huge
	else
		box.scroll = box.scroll + (by == "page" and page or by == "back" and -page or by)
	end
	-- The painter knows how far it goes, and holds it there too.
	box.scroll = math.max(0, math.min(box.scroll, box.most or math.huge))
end

local KEY = { picker = picker_key, prompt = prompt_key, confirm = confirm_key, create = create_key }

-- A key event while a box is open. The box takes every key, so this is true whenever there is one.
function M.key(app, ev)
	local box = top(app)
	if not box then
		return false
	end
	local key = keys.normalise(ev)
	if box.kind == "help" then
		help_key(app, box, key)
	elseif key == "esc" then
		M.cancel(app)
	else
		KEY[box.kind](app, box, key, ev)
	end
	app:redraw()
	return true
end

-- A paste goes into the field of the box as one line. A box without a field takes it and drops it; with no box
-- open it is not ours.
function M.paste(app, pasted)
	local box = top(app)
	if not box then
		return false
	end
	local line = trim(text.clean_line((tostring(pasted or ""):gsub("\r\n", "\n"))))
	if line == "" then
		return true
	end
	if box.kind == "prompt" then
		box.field:insert(line)
		if box.what == "search" then
			searched(app, box)
		end
	elseif box.kind == "create" then
		box.focus = "title"
		box.title:insert(line)
	end
	app:redraw()
	return true
end

-- Drawing

-- The part of a frame that starts at column x and line y.
local function region(frame, x, y, width, height)
	local _, below = frame:cut_top(y - 1)
	local lines = below:cut_top(height)
	local _, right = lines:cut_left(x - 1)
	return (right:cut_left(width))
end

local function erase(frame)
	frame:fill(paint.style())
end

local function rule(frame, y)
	frame:row(y):print(1, 1, span(string.rep("─", frame.width), "dim"))
end

-- An erased box with its title in the top edge, and `foot` in the bottom edge when there is one. The frame
-- inside it.
local function boxed(frame, x, y, width, height, title, foot)
	local area = region(frame, x, y, width, height)
	local inner = width - 2
	erase(area)
	local head = " " .. text.fit(title, math.max(1, inner - 3)) .. " "
	local edge = string.rep("─", math.max(0, inner - text.width(head)))
	area:print(1, 1, span("┌", "accent"), span(head, "bold"), span(edge .. "┐", "accent"))
	for line = 2, height - 1 do
		area:print(1, line, span("│", "accent"))
		area:print(width, line, span("│", "accent"))
	end
	foot = foot and " " .. foot .. " " or ""
	edge = string.rep("─", math.max(0, inner - text.width(foot) - 1))
	area:print(1, height, span("└" .. edge, "accent"), span(foot, "dim"), span("─┘", "accent"))
	return region(area, 2, 2, inner, height - 2)
end

-- The line of the screen that the selected row is on, when the list has the keys and the row is in view.
local function cursor_line(app)
	local hits = app.cache.hits or {}
	if app:focus() == "detail" then
		return nil
	end
	local cursor = app.state.cursor
	for line, key in pairs(hits.list or {}) do
		if key == cursor then
			return line
		end
	end
end

-- Where a box of that size goes: under the selected row, above it when there is no room under it, and at the top
-- of the detail when the detail has the keys. The body of the block is its lines 3 to the third from the last.
-- loose: the box may go over the rule next to the body, where the body alone has no room for it.
local function anchor(app, frame, width, height, loose)
	local panes = (app.cache.hits or {}).panes or {}
	local first, last = 3, frame.height - 2
	if loose then
		first, last = first - 1, last + 1
	end
	local x, y = 2, first
	if app:focus() == "detail" and panes.detail then
		x, y = panes.detail.x1 + 1, panes.detail.y1
	elseif panes.list then
		x = panes.list.x1 + 1
		local line = cursor_line(app)
		if line then
			y = line + height <= last and line + 1 or line - height
		end
	end
	y = math.max(first, math.min(y, last - height + 1))
	return math.max(1, math.min(x, frame.width - width)), y
end

local function draw_picker(app, frame, box)
	local items = box.items
	local title = TITLES[box.what] .. (box.id and " · " .. box.id or "")
	local key_width, label_width = 1, 0
	for _, item in ipairs(items) do
		key_width = math.max(key_width, text.width(item.key or ""))
		label_width = math.max(label_width, text.width(item.label) + (item.mark and 2 or 0))
	end
	-- The cursor, the key, the label, and room for `←now` at the right.
	local lead = 3 + key_width + 2
	local inner = math.max(PICKER_LEAST, lead + label_width + 8, text.width(title) + 4)
	inner = math.max(1, math.min(inner, frame.width - 4))
	local shown = math.max(1, math.min(#items, frame.height - 6))
	-- The selected row stays in sight: no more items than fit on the roomier side of it.
	-- A side of two lines takes one item, with the edge of the box on the rule. A block of under 8 lines can have
	-- less than that on both sides, and there the box is over the row.
	local line = cursor_line(app)
	local loose = false
	if line then
		local side = math.max(frame.height - 2 - line, line - 3)
		if side >= 3 then
			shown = math.min(shown, side - 2)
		elseif side == 2 then
			shown, loose = 1, true
		end
	end
	local x, y = anchor(app, frame, inner + 2, shown + 2, loose)
	-- Not all of them fit: the part around the cursor, and where in the list that is.
	local from = math.max(1, math.min(box.at - math.floor(shown / 2), #items - shown + 1))
	local foot = shown < #items and ("↑↓ %d of %d"):format(box.at, #items) or nil
	local inside = boxed(frame, x, y, inner + 2, shown + 2, title, foot)
	local hit = { x1 = x, x2 = x + inner + 1, y1 = y, y2 = y + shown + 1, box = box, items = {}, values = {} }
	for line = 1, shown do
		local at = from + line - 1
		local item = items[at]
		-- The value it has is there to be seen, not to be taken.
		local dim = item.now
		if at == box.at then
			inside:print(2, line, span("▸", "accent"))
		end
		inside:print(4, line, span(item.key or "", "bold", dim))
		local col = lead + 1
		if item.mark then
			col = inside:print(col, line, span(item.mark.text, item.mark.role, dim), span(" "))
		end
		-- Only a row that shows `←now` keeps room for it.
		local room = inner - col + 1 - (item.now and 8 or 1)
		inside:print(col, line, span(text.fit(item.label, math.max(1, room)), item.role, dim))
		if item.now then
			inside:print(inner - 5, line, span("←now", "dim"))
		end
		hit.items[y + line], hit.values[y + line] = at, item.value
	end
	-- For taps: which box, where it is, and the item on each of its lines.
	if app.cache.hits then
		app.cache.hits.overlay = hit
	end
end

-- `Close <id> "<title>"`, cut in the title when it has to be.
local function question(verb, one, id, room, tail)
	local lead = verb .. " " .. id .. ' "'
	local title = one and one.title or ""
	return lead .. text.fit(title, math.max(1, room - text.width(lead) - 1 - text.width(tail))) .. '"' .. tail
end

-- The lines above the footer's row, from `count` above it down to the one above it, erased under a rule.
local function above_footer(frame, count)
	local last = frame.height - 1
	local first = math.max(1, last - count)
	erase(region(frame, 1, first, frame.width, last - first + 1))
	rule(frame, last - count)
	return last
end

local function form_feedback(app)
	local toast = app.cache.toast
	return toast and (toast.form == top(app) or toast.error and not toast.form) and toast or nil
end

local function feedback(app, frame, y)
	local toast = form_feedback(app)
	if not toast or y < 3 or frame.width < 5 or y >= frame.height then
		return
	end
	local line = frame:row(y)
	erase(line)
	local message = toast.hint and toast.text .. " · " .. toast.hint or toast.text
	line:print(2, 1, span(text.fit(message, frame.width - 2), toast.error and "error" or nil))
	toast.seen = frame.width >= 10
end

-- On narrow screens the field has its own row rather than being squeezed by its label.
local function draw_close(app, frame, box)
	local narrow = frame.width < 32 and frame.height >= 7
	local report = form_feedback(app) and frame.height >= 8
	local last = above_footer(frame, 2 + (narrow and 1 or 0) + (report and 1 or 0))
	if report then
		feedback(app, frame, last)
		last = last - 1
	end
	local room = frame.width - 2
	local at = last - (narrow and 2 or 1)
	if at >= 1 then
		frame:print(2, at, span(text.fit(question("Close", known(app, box.id), box.id, room, ""), room)))
	end
	if last >= 1 then
		local y = narrow and last - 1 or last
		local x = frame:print(2, y, span(text.fit("reason (optional): ", room), "dim"))
		x = narrow and 2 or x
		region(frame, x, last, frame.width - x, 1):field(box.field)
	end
end

-- The confirm asks in the footer's row (M.footer); where the question did not fit beside its keys, here, in the
-- row above them.
local function draw_confirm(app, frame, box)
	if not box.stacked then
		return
	end
	local last = above_footer(frame, 1)
	if last >= 1 then
		local room = frame.width - 2
		frame:print(2, last, span(text.fit(question("Reopen", known(app, box.id), box.id, room, "?"), room)))
	end
end

-- The chips of a row, the chosen one between bars. More than fit: the part that holds the chosen one. mark(x1, x2,
-- i) hears where chip i is; the dots at an end stand for the next one that way.
local function chips(frame, x, y, width, labels, chosen, focused, mark)
	local count = #labels
	local function cells(first, last)
		local total = (first > 1 and 1 or 0) + (last < count and 1 or 0)
		for i = first, last do
			total = total + text.width(labels[i].text) + 2
		end
		return total
	end
	local first, last = 1, chosen
	while first < chosen and cells(first, chosen) > width do
		first = first + 1
	end
	while last < count and cells(first, last + 1) <= width do
		last = last + 1
	end
	local row = region(frame, x, y, width, 1)
	local col = 1
	local function placed(from, i)
		mark(x + from - 1, x + col - 2, i)
	end
	if first > 1 then
		col = row:print(col, 1, span("…", "dim"))
		placed(1, first - 1)
	end
	for i = first, last do
		local label, from = labels[i], col
		if i == chosen then
			col = row:print(col, 1, span("▏" .. label.text .. "▕", focused and "selected" or "current"))
		else
			col = row:print(col, 1, span(" " .. label.text .. " ", label.role))
		end
		placed(from, i)
	end
	if last < count then
		local from = col
		col = row:print(col, 1, span("…", "dim"))
		placed(from, last + 1)
	end
end

local function type_labels(box)
	local out = {}
	for i, name in ipairs(box.types) do
		out[i] = { text = name }
	end
	return out
end

local function priority_labels()
	local out = {}
	for n = 0, 4 do
		local label, role = paint.priority({ priority = n })
		out[n + 1] = { text = label, role = role }
	end
	return out
end

-- The value of one field of the form, on a row of its own.
local function draw_value(app, frame, box, name, x, y, width, mark)
	local focused = box.focus == name
	if name == "title" then
		local row = region(frame, x, y, width, 1)
		if focused then
			row:field(box.title)
		else
			row:print(1, 1, span(text.fit(box.title.text, width)))
		end
	elseif name == "type" then
		chips(frame, x, y, width, type_labels(box), box.type, focused, function(x1, x2, i)
			mark(x1, x2, { type = i })
		end)
	elseif name == "priority" then
		chips(frame, x, y, width, priority_labels(), box.priority + 1, focused, function(x1, x2, i)
			mark(x1, x2, { priority = i - 1 })
		end)
	elseif box.parent then
		local one = known(app, box.parent)
		local id = text.fit(box.parent, width)
		frame:print(x, y, span(id, focused and "selected" or nil))
		local room = width - text.width(id) - 2
		if one and room > 1 then
			frame:print(x + text.width(id) + 2, y, span(text.fit(one.title, room), "dim"))
		end
	else
		frame:print(x, y, span("none", focused and "selected" or "dim"))
	end
end

local function label_of(box, name)
	return span(LABELS[name], box.focus == name and "current" or "dim")
end

-- One field of the form on its row: its name, and its value from column 10 to `last`. at: the targets for taps,
-- and where the frame's cell 0, 0 is in the block.
local function draw_field(app, frame, box, name, y, last, at)
	local function mark(x1, x2, target)
		if y <= frame.height then
			target.x1, target.x2, target.y, target.focus = at.x + x1, at.x + x2, at.y + y, name
			at.targets[#at.targets + 1] = target
		end
	end
	-- The whole row goes to the field. What is marked after it, on top of it, does more.
	mark(2, last, {})
	frame:print(2, y, label_of(box, name))
	local room = last - 9
	if name == "parent" and box.parent then
		-- What takes the parent away, at the right.
		local from = last - text.width(NO_PARENT) + 1
		frame:print(from, y, span(NO_PARENT, "dim"))
		mark(from, last, { clear = true })
		room = room - text.width(NO_PARENT) - 2
	end
	draw_value(app, frame, box, name, 10, y, room, mark)
end

-- The form as a box: a row for each field and one that names the keys.
local function draw_form_box(app, frame, box, targets)
	local width = math.min(FORM_MOST, frame.width - 2)
	local x, y = anchor(app, frame, width, FORM_ROWS + 2)
	local inside = boxed(frame, x, y, width, FORM_ROWS + 2, "New issue")
	local inner = width - 2
	for line, name in ipairs(FIELDS) do
		draw_field(app, inside, box, name, line, inner - 1, { x = x, y = y, targets = targets })
	end
	inside:print(2, FORM_ROWS, span(text.fit(FORM_KEYS, inner - 2), "dim"))
end

-- The form with the block to itself, where a box has no room: a field on a row, as in the box, with a row
-- between them where there is room. The footer names the keys.
local function draw_form_full(app, frame, box, targets)
	local head = frame:row(1)
	erase(head)
	head:print(2, 1, span("New issue", "bold"))
	local body = region(frame, 1, 3, frame.width, frame.height - 4)
	erase(body)
	local gap = frame.height - 4 >= #FIELDS * 2 - 1 and 2 or 1
	for i, name in ipairs(FIELDS) do
		local at = { x = 0, y = 2, targets = targets }
		draw_field(app, body, box, name, (i - 1) * gap + 1, frame.width - 1, at)
	end
end

-- Help. A piece is { text, role }; a line is a list of { x, pieces }.

-- Items in rows no wider than `width`, three spaces apart. An item is a list of pieces.
local function flow(items, width)
	local lines, line, used = {}, nil, 0
	for _, item in ipairs(items) do
		local cells = 0
		for _, piece in ipairs(item) do
			cells = cells + text.width(piece[1])
		end
		if line and used + 3 + cells > width then
			lines[#lines + 1] = { { x = 2, pieces = line } }
			line = nil
		end
		if line then
			line[#line + 1] = { "   " }
			used = used + 3
		else
			line, used = {}, 0
		end
		for _, piece in ipairs(item) do
			line[#line + 1] = piece
		end
		used = used + cells
	end
	if line then
		lines[#lines + 1] = { { x = 2, pieces = line } }
	end
	return lines
end

local LEGEND = {
	{ "open", "waiting" },
	{ "in_progress", "in progress" },
	{ "deferred", "deferred" },
	{ "closed", "closed" },
}

local function legend(width)
	local items = { { { paint.READY, "done" }, { " ready" } } }
	for _, status in ipairs(LEGEND) do
		local mark, role = paint.mark({ status = status[1] })
		items[#items + 1] = { { mark, role }, { " " .. status[2] } }
	end
	items[#items + 1] = { { "!", "blocked" }, { " blocked, or waits on an open issue" } }
	items[#items + 1] = { { "… being written" } }
	items[#items + 1] = { { "▾ ▸ unfolded, folded" } }
	local lines = flow(items, width)
	local priorities = {}
	for _, label in ipairs(priority_labels()) do
		priorities[#priorities + 1] = { { label.text, label.role } }
	end
	priorities[#priorities + 1] = { { "priority, the most urgent first", "dim" } }
	for _, line in ipairs(flow(priorities, width)) do
		lines[#lines + 1] = line
	end
	return lines
end

-- A Rex version as numbers to compare, { major, minor, patch, preview }, where a release counts as the last of its
-- previews. nil for what is no such version: a snapshot, say, cannot be placed.
local function version_of(value)
	local major, minor, patch, rest = tostring(value):match("^v?(%d+)%.(%d+)%.(%d+)(.*)$")
	local preview = rest == "" and math.huge or tonumber((rest or ""):match("^%-preview%.(%d+)$"))
	if not (major and preview) then
		return nil
	end
	return { tonumber(major), tonumber(minor), tonumber(patch), preview }
end

-- Whether the server is older than the one the viewer needs. False when its version is not known.
local function below_floor(version)
	local have, need = version_of(version), version_of(plugin.FLOOR)
	for i = 1, have and need and 4 or 0 do
		if have[i] ~= need[i] then
			return have[i] < need[i]
		end
	end
	return false
end

-- The plugin's version is init.lua's. Rex's is what the block asked the server for (block.lua); bd's is what bd said.
local function versions(app, width)
	local items = {}
	for i, one in ipairs({
		{ "beads.rex", plugin.VERSION },
		{ "Rex", app.cache.rex_version },
		{ "bd", app.cache.bd_version },
	}) do
		items[i] = { { one[1] .. " " .. (one[2] or "(version not known)"), "dim" } }
	end
	local lines = flow(items, width)
	local rex_version = app.cache.rex_version
	if below_floor(rex_version) then
		-- One line where there is room for it, word by word where there is not.
		local said = ("Rex %s is older than %s; some things may not work"):format(rex_version, plugin.FLOOR)
		local line
		for word in said:gmatch("%S+") do
			if line and text.width(line) + 1 + text.width(word) <= width then
				line = line .. " " .. word
			else
				if line then
					lines[#lines + 1] = { { x = 2, pieces = { { line, "warn" } } } }
				end
				line = word
			end
		end
		lines[#lines + 1] = { { x = 2, pieces = { { line, "warn" } } } }
	end
	return lines
end

-- The lines of help for a block of that width: the sections of the key table in as many columns as show every
-- line whole, three at most, then the legend and the versions.
local function help_lines(app, width)
	local sections = app.keymap:help_sections()
	local key_width, title_width = 1, 1
	for _, section in ipairs(sections) do
		for _, entry in ipairs(section.entries) do
			key_width = math.max(key_width, math.min(HELP_KEYS_MOST, text.width(entry.keys)))
			title_width = math.max(title_width, text.width(entry.title))
		end
	end
	local room = math.max(1, width - 2)
	local count = math.max(1, math.min(3, math.floor(room / (key_width + 2 + title_width + 2))))
	local column_width = math.floor(room / count)
	-- Each section goes under the shortest column so far.
	local columns = {}
	for i = 1, count do
		columns[i] = {}
	end
	for _, section in ipairs(sections) do
		local column = columns[1]
		for _, other in ipairs(columns) do
			if #other < #column then
				column = other
			end
		end
		column[#column + 1] = { { section.title, "heading" } }
		for _, entry in ipairs(section.entries) do
			local shown = text.fit(entry.keys, key_width)
			column[#column + 1] = {
				{ shown .. string.rep(" ", key_width - text.width(shown) + 2), "bold" },
				{ text.fit(entry.title, math.max(1, column_width - key_width - 3)) },
			}
		end
		column[#column + 1] = {}
	end
	local lines, tallest = {}, 0
	for _, column in ipairs(columns) do
		tallest = math.max(tallest, #column)
	end
	for y = 1, tallest do
		local line = {}
		for i, column in ipairs(columns) do
			if column[y] and #column[y] > 0 then
				line[#line + 1] = { x = 2 + (i - 1) * column_width, pieces = column[y] }
			end
		end
		lines[y] = line
	end
	lines[#lines + 1] = { { x = 2, pieces = { { "Legend", "heading" } } } }
	for _, line in ipairs(legend(room)) do
		lines[#lines + 1] = line
	end
	lines[#lines + 1] = {}
	for _, line in ipairs(versions(app, room)) do
		lines[#lines + 1] = line
	end
	return lines
end

-- Help has the whole block. Its lines are made once for a width, and only those in view are printed.
local function draw_help(app, frame, box)
	erase(frame)
	local x = frame:print(2, 1, span("Help", "bold"))
	for _, said in ipairs(HELP_KEYS) do
		if x + 2 + text.width(said) <= frame.width then
			frame:print(frame.width - text.width(said), 1, span(said, "dim"))
			break
		end
	end
	rule(frame, 2)
	local built = box.built
	local cache = app.cache
	if
		not (built and built.width == frame.width and built.bd == cache.bd_version and built.rex == cache.rex_version)
	then
		built = {
			width = frame.width,
			bd = cache.bd_version,
			rex = cache.rex_version,
			lines = help_lines(app, frame.width),
		}
		box.built = built
	end
	local body = region(frame, 1, 3, frame.width, frame.height - 2)
	box.page, box.most = body.height, math.max(0, #built.lines - body.height)
	box.scroll = math.max(0, math.min(box.scroll, box.most))
	for y = 1, body.height do
		for _, part in ipairs(built.lines[box.scroll + y] or {}) do
			local col = part.x
			for _, piece in ipairs(part.pieces) do
				col = body:print(col, y, span(piece[1], piece[2]))
			end
		end
	end
end

-- The footer's row, between its margins and left of the data state, while a box is open. A search is typed here
-- and has all of it: nil. A confirm asks here, when the question fits beside its keys. What is returned is the
-- room that is left for the hints.
function M.footer(app, frame)
	local box = top(app)
	if not box then
		return frame
	elseif box.kind == "prompt" and box.what == "search" then
		local x = frame:print(1, 1, span("/ ", "accent"))
		local right = frame.width + 1
		if app:narrow() and frame.width >= 12 then
			local done, clear = "Done", "Clear"
			if frame.width < 20 then
				done, clear = "↩", "×"
			end
			right = right - text.width(done .. " · " .. clear)
			local split = frame:print(right, 1, span(done, "accent"))
			local start = frame:print(split, 1, span(" · ", "dim"))
			frame:print(start, 1, span(clear, "accent"))
			local hits = app.cache.hits
			hits.controls = {
				{ box = box, key = "enter", x1 = right + 1, x2 = split, y1 = hits.foot, y2 = hits.foot },
				{ box = box, key = "esc", x1 = start + 1, x2 = frame.width + 1, y1 = hits.foot, y2 = hits.foot },
			}
		end
		region(frame, x, 1, right - x - (right <= frame.width and 1 or 0), 1):field(box.field)
		return nil
	elseif box.kind == "confirm" then
		local one = known(app, box.id)
		local least = text.width(question("Reopen", nil, box.id, math.huge, "?"))
		local wanted = math.min(text.width(one and one.title or ""), TITLE_LEAST)
		local room = frame.width - 2 - CONFIRM_KEYS
		box.stacked = least + wanted > room
		if not box.stacked then
			local x = frame:print(1, 1, span(question("Reopen", one, box.id, room, "?")))
			local _, rest = frame:cut_left(x + 1)
			return rest
		end
	end
	return frame
end

local DRAW = { picker = draw_picker, confirm = draw_confirm, help = draw_help }

-- Whether the open box is drawn over the whole block, the footer's row too.
function M.covers(app)
	local box = top(app)
	return box ~= nil and box.kind == "help"
end

-- The box that is open, over what draw.lua has drawn. It prints no more than the frame has lines.
function M.draw(app, frame)
	local box = top(app)
	if not box or frame.width < 1 or frame.height < 1 then
		return
	end
	if box.kind == "prompt" then
		if box.what == "close" then
			draw_close(app, frame, box)
		end
	elseif box.kind == "create" then
		local targets = {}
		if frame.width < NARROW or frame.height - 4 < FORM_ROWS + 2 then
			draw_form_full(app, frame, box, targets)
		else
			draw_form_box(app, frame, box, targets)
		end
		-- For taps: the parts of the form, the later of two in one place counting.
		if app.cache.hits then
			app.cache.hits.overlay = { box = box, targets = targets }
		end
		feedback(app, frame, frame.height - 1)
	else
		DRAW[box.kind](app, frame, box)
		if box.kind == "confirm" then
			feedback(app, frame, frame.height - (box.stacked and 2 or 1))
		end
	end
end

return M
