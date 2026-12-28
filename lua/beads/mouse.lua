-- From a mouse event to what it does, by the hit maps of the last draw (cache.hits, which draw.lua describes).
-- Only a left press and the wheel act. A box that is open takes them all: nothing beneath it is reached. A hint of
-- the footer is pressed as its key, with all that a key is refused or guarded by. A phone's tap is a press, and its
-- drag is the wheel.

local overlays = require("beads.overlays")
local rows = require("beads.rows")

local M = {}

local function inside(area, x, y)
	return area ~= nil and x >= area.x1 and x <= area.x2 and y >= area.y1 and y <= area.y2
end

-- Holds the list's window with row `top` first, wherever the cursor is, until a key or a move brings the cursor
-- into view again.
local function hold(app, top)
	local row = app.cache.rows[top]
	if row then
		app.state.list_top, app.cache.list_top_drawn, app.cache.view_held = row.key, top, true
	end
end

-- The first row on screen: as held, else as drawn.
local function top_of(app)
	local cache = app.cache
	return cache.view_held and rows.find(cache.rows, app.state.list_top) or cache.list_top_drawn or 1
end

-- The hint of the footer there, pressed. A hint that was drawn before a box opened or closed is not one.
local function hint(app, x, y)
	local footer = app.cache.hits.footer
	local command = footer and footer:at(x, y)
	if not command or (command.context == "overlay") ~= (app:overlay() ~= nil) then
		return false
	end
	app:key({ key = command.keys[1] })
	return true
end

-- The form: the last of its targets under the pointer. Beside them a press does nothing.
local function press_form(app, box, x, y)
	local hit = app.cache.hits.overlay
	local found
	for _, target in ipairs(hit and hit.box == box and hit.targets or {}) do
		if y == target.y and x >= target.x1 and x <= target.x2 then
			found = target
		end
	end
	if found then
		overlays.tap_field(app, found)
	end
end

local function press_box(app, box, x, y)
	-- Help covers the footer: its hints are not there to be pressed.
	if box.kind == "help" then
		return overlays.tap_away(app)
	end
	for _, control in ipairs(app.cache.hits.controls or {}) do
		if control.box == box and inside(control, x, y) then
			app:overlay_key({ key = control.key })
			return
		end
	end
	-- The footer's row also holds the search field and the question of a confirm.
	if hint(app, x, y) or y == app.cache.hits.foot then
		return
	end
	if box.kind == "create" then
		return press_form(app, box, x, y)
	elseif box.kind == "picker" then
		local hit = app.cache.hits.overlay
		-- One that has not been drawn yet has nowhere to be pressed.
		if not (hit and hit.box == box) then
			return
		elseif inside(hit, x, y) then
			local at = hit.items[y]
			-- The list may have been read since, and another item be in that place.
			if at and box.items[at] and box.items[at].value == hit.values[y] then
				overlays.choose(app, at)
			end
			return
		end
	end
	overlays.tap_away(app)
end

-- A row: the first press selects it, one on the selected row opens it, one on its fold mark folds or unfolds. Any
-- press on a heading folds or unfolds it.
local function press_list(app, x, y)
	local hits, state = app.cache.hits, app.state
	local from_detail = app:focus() == "detail"
	if from_detail then
		app:leave_detail()
	end
	local key = hits.list[y]
	local row = key and app.cache.rows[rows.find(app.cache.rows, key) or 0]
	if not row then
		return
	end
	-- The row stays under the pointer, for the next press to find.
	local first = app.cache.rows[top_of(app)]
	local selected = state.cursor == key
	app:select(key)
	if row.kind == "section" then
		app:fold(not row.folded)
	elseif hits.fold and x >= hits.fold.x1 and x <= hits.fold.x2 and row.kind ~= "run" and row.folded ~= nil then
		app:fold(not row.folded)
	elseif (selected or app:sidebar()) and not from_detail then
		app:open_detail()
	end
	if first then
		local top = rows.find(app.cache.rows, first.key)
		-- The peek line takes the list's last row: a press there holds the list one row further on.
		if top and hits.peeks and y == hits.panes.list.y2 and row.issue and app:waits(row.issue.id) then
			top = top + 1
		end
		hold(app, top)
	end
end

local function focus_detail(app)
	local id = app.state.detail.id
	local row = app:row()
	if row and row.issue and row.issue.id == id then
		app:open_detail()
	else
		app.state.focus = "detail"
		app:want_show(id)
	end
end

-- The detail takes the focus, and a line that names an issue goes to it, as Enter does with that link chosen.
local function press_detail(app, y)
	if not app.state.detail.id then
		return
	end
	local hit = app.cache.hits.detail[y]
	if app:focus() ~= "detail" then
		focus_detail(app)
	end
	-- A web link is the terminal's to open.
	if not (hit and hit.id) then
		return
	end
	local built, chosen = app:detail(), nil
	for i, link in ipairs(built and built.links or {}) do
		if link.id == hit.id and (not chosen or link.line == hit.line) then
			chosen = i
		end
	end
	if chosen then
		app.cache.link = chosen
		app:follow()
	end
end

local function press_header(app, x)
	for _, hit in ipairs(app.cache.hits.header) do
		if x >= hit.x1 and x <= hit.x2 then
			-- The scopes and the view are the list's.
			if hit.command ~= "escape" and app:focus() == "detail" then
				app:leave_detail()
			end
			if hit.command == "scope_picker" then
				app:open_overlay("picker", { what = "scope" })
			elseif hit.command == "toggle_view" then
				-- It has a key, and is pressed as that; a scope has only its method.
				local key = app.keymap:command(hit.command).keys[1]
				if key then
					app:key({ key = key })
				end
			else
				app.keymap:run(app, hit.command, hit.args)
			end
			return
		end
	end
end

local function press(app, x, y)
	app:input()
	local box = app:overlay()
	local hits = app.cache.hits
	local panes, drawer = hits.panes, hits.drawer
	if box then
		press_box(app, box, x, y)
	elseif hint(app, x, y) then
		return
	elseif y == 1 then
		press_header(app, x)
	elseif inside(hits.clear_query, x, y) then
		app:clear_search()
	elseif hits.sections and hits.sections[y] and x <= hits.sections[y].x2 then
		if drawer then
			app:leave_detail()
		end
		app:select_section(hits.sections[y].key)
	elseif drawer then
		if inside(panes.detail, x, y) then
			press_detail(app, y)
		elseif y == drawer.y1 and x >= drawer.x1 and x <= drawer.back then
			app.keymap:run(app, "escape", {})
		elseif not inside(drawer, x, y) then
			app:leave_detail()
		end
	elseif inside(panes.list, x, y) then
		press_list(app, x, y)
	elseif inside(panes.detail, x, y) then
		press_detail(app, y)
	end
end

-- The wheel scrolls what is under the pointer and leaves the selection alone. In a picker or help it is the arrows.
local function wheel(app, x, y, dy)
	app.cache.input_at = rex.time.monotonic()
	local box = app:overlay()
	if box then
		if box.kind == "picker" or box.kind == "help" then
			app:overlay_key({ key = dy > 0 and "down" or "up" })
		end
		return
	end
	local hits = app.cache.hits
	local panes, bounds = hits.panes, hits.list_bounds
	if inside(panes.detail, x, y) then
		app:scroll(dy)
	elseif not hits.drawer and bounds and inside(panes.list, x, y) then
		local height = panes.list.y2 - panes.list.y1 + 1
		hold(app, math.max(bounds[1], math.min(top_of(app) + dy, bounds[2] - height + 1)))
	end
end

-- A mouse event of the block, its coordinates 1-based. Whether the viewer took it.
function M.event(app, ev)
	if not (app.cache.hits and ev.x and ev.y) then
		return false
	end
	if ev.kind == "press" and ev.button == "left" then
		press(app, ev.x, ev.y)
	elseif ev.kind == "wheel" and ev.dy and ev.dy ~= 0 then
		wheel(app, ev.x, ev.y, ev.dy > 0 and 1 or -1)
	else
		return false
	end
	app:redraw()
	return true
end

return M
