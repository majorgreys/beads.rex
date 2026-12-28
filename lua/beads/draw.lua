-- The whole block on a frame: the header, the rules, the list and the detail by the size of the block, and the
-- footer. It reads the app and prints; it runs nothing, and paints no more rows than the frame has lines. What it
-- leaves in the app's cache: width, list_height, list_top_drawn, detail_width, detail_height and detail_lines, which
-- the app's paging and scrolling go by, and hits, where the taps land:
--   hits.list[y] = the key of the row on screen line y (rows that can be selected only)
--   hits.detail[y] = the link on line y, as detail.lua has it (a relation's, when the line has one)
--   hits.header = { { x1, x2, command, args } } on line 1
--   hits.footer:at(x, y) = the command of the hint there; nil while a message is in its place
--   hits.panes = { list = { x1, x2, y1, y2 }, detail = … } for the panes that are drawn
--   hits.fold = { x1, x2 }, the columns of the fold marks, in a list that has them
--   hits.foot = the line of the footer
--   hits.peeks = the list is all there is and no peek line is drawn yet, so one may take its last row
--   hits.overlay = overlays.lua's, while a picker or the form for a new issue is drawn

local markdown = require("beads.markdown")
local overlays = require("beads.overlays")
local paint = require("beads.paint")
local rows = require("beads.rows")
local store = require("beads.store")
local text = require("beads.text")
local views = require("beads.views")

local M = {}

local WIDE, NARROW = 100, 60
local STACK_FROM = 24 -- a medium block with this many lines has the detail under the list
local LIST_MOST = 72 -- columns of the list beside the detail
local DETAIL_SHARE = 0.4 -- of the lines, for the detail under the list
local STATE_SHARE = 0.6 -- of the footer, at most, for the data state
local SCOPES = views.SCOPES
local SECTION_MARKS = { "◇", "◐", "●", "⊘", "○" }

local span = paint.span

local function put(frame, x, y, spans)
	if #spans > 0 then
		return frame:print(x, y, unpack(spans))
	end
	return x
end

local function key_of(app, name)
	local command = app.keymap:command(name)
	return command and command.keys[1] or "?"
end

-- What the header says of the list. It costs a pass over the issues, so it is kept for as long as the rows are
-- the ones it was made for: the app makes new rows whenever the store or what the list shows has changed.
local function summary(view)
	local state, cache = view.state, view.cache
	local memo = cache.summary
	if memo and memo.rows == cache.rows and memo.scope == state.scope then
		return memo
	end
	local s = cache.store
	local counts = store.counts(s)
	local matched, assignable = 0, 0
	for _, row in ipairs(cache.rows) do
		if row.kind == "issue" and row.match ~= false then
			matched = matched + 1
		elseif row.key == "#ready_to_assign" then
			assignable = row.count
		end
	end
	local total = counts.open
	if state.scope == "all" then
		total = counts.open + counts.closed
	elseif state.scope == "closed" then
		total = counts.closed
	end
	-- What every ID of the project starts with, up to its last hyphen.
	local prefix = store.prefix(s)
	memo = {
		rows = cache.rows,
		scope = state.scope,
		counts = counts,
		matched = matched,
		total = total,
		prefix = prefix,
		assignable = assignable,
	}
	cache.summary = memo
	return memo
end

-- Messages that take the place of the list

local function sentence(value)
	return value:sub(1, 1):upper() .. value:sub(2)
end

-- The errors of the source, bd or the project: what is wrong, bd's own words where it has any, and what to do.
local function error_lines(view, failure)
	local app, cache = view.app, view.cache
	local retry = "Press " .. key_of(app, "refresh") .. " to try again."
	local kind, message = failure.kind, failure.message or ""
	local lines = {}
	local function add(value, style)
		if value and value ~= "" then
			lines[#lines + 1] = { value, style }
		end
	end
	if kind == "not_found" then
		add("bd was not found.", "error")
		add(('Looked for "%s" on the login PATH.'):format(app.settings.bd or "bd"))
		add(
			"Install bd (https://github.com/gastownhall/beads), or give its full path in the bd setting. Then press "
				.. key_of(app, "refresh")
				.. "."
		)
	elseif kind == "not_project" and cache.resolved then
		add("Not a beads project: " .. view.state.project.dir, "error")
		add(message)
		add("Run bd init in that folder, then press " .. key_of(app, "refresh") .. ".")
	elseif kind == "not_project" then
		add("No beads project is open.", "error")
		add(message)
		add(failure.hint and sentence(failure.hint) .. ", then press " .. key_of(app, "refresh") .. "." or retry)
	elseif kind == "timeout" then
		add(("bd did not answer in %s s."):format(message:match("in (%S+) s$") or "15"), "error")
		add((cache.slow and "" or "The helper was restarted. ") .. retry)
	elseif kind == "bad_json" then
		add("bd did not print JSON. Its first line:", "error")
		add(message)
		add(retry)
	else
		-- bd's message and its hint, as they came.
		add(message, "error")
		add(failure.hint)
		local tested = app:older_bd()
		if tested then
			add(("bd %s is older than this viewer was tested with (%s): update bd."):format(cache.bd_version, tested))
		end
		add(retry)
	end
	return lines
end

-- A list with no rows says what to do about it.
local function empty_lines(view)
	local app, state = view.app, view.state
	local new = "Press " .. key_of(app, "new") .. " to create one."
	if state.query ~= "" then
		return { { ('No issues match "%s". Esc clears the search.'):format(state.query) } }
	elseif state.scope == "closed" then
		return { { "No closed issues." } }
	elseif #view.cache.store.order == 0 then
		return { { "No issues yet. " .. new } }
	end
	return { { "No open issues. " .. new } }
end

local function needs_closed(view)
	local scope = view.state.scope
	return (scope == "closed" or scope == "all") and view.cache.last_all == false
end

local function message_of(view)
	local cache = view.cache
	if needs_closed(view) then
		if cache.error and not (cache.inflight.list or cache.staged) then
			return error_lines(view, cache.error)
		end
		local what = view.state.scope == "closed" and "closed" or "all"
		return { { "Reading " .. what .. " issues…", "dim" } }
	elseif not cache.loaded then
		return cache.error and error_lines(view, cache.error) or { { "Reading beads…", "dim" } }
	elseif #cache.rows == 0 then
		return empty_lines(view)
	end
end

local function draw_message(view, frame, lines)
	local y = 2
	for _, one in ipairs(lines) do
		for _, line in ipairs(markdown.wrap({ { text = one[1], style = one[2] } }, math.max(1, frame.width - 2))) do
			put(frame, 2, y, paint.line(line))
			y = y + 1
		end
	end
end

-- The header

local function project_name(view)
	local project = view.state.project
	if not (project and view.cache.resolved) then
		return nil
	end
	return project.name or project.dir:match("([^/]+)/*$") or project.dir
end

-- The right of the header: the counts, or the search and how much it found. Longest first, down to one number;
-- the first that fits is shown, and none is ever cut.
local function counts_texts(view)
	local state, cache = view.state, view.cache
	if not cache.loaded or needs_closed(view) then
		return {}
	end
	local found = summary(view)
	local counts = found.counts
	local said, least = {}, nil
	if state.query ~= "" then
		if view.mode == "sidebar" then
			least = found.matched .. (found.matched == 1 and " match" or " matches")
			local section = view.section
			local local_count = section and section.row.count or 0
			local both = local_count .. " here · " .. least
			said[1], said[2] = ('"%s" · %s'):format(state.query, both), both
		else
			least = ("%d of %d"):format(found.matched, found.total)
			if not view.narrow then
				said[1] = ('"%s" · %s'):format(state.query, least)
			end
		end
	else
		-- The one number that the scope is about.
		if state.scope == "closed" then
			least = counts.closed .. " closed"
		elseif state.scope == "all" then
			least = counts.open .. " open"
		else
			least = state.scope == "focus" and found.assignable .. " assignable" or counts.ready .. " ready"
		end
		if not view.narrow then
			local ready = state.scope == "focus" and found.assignable .. " assignable" or counts.ready .. " ready"
			local short = ("%d doing · %s · %d blocked"):format(counts.in_progress, ready, counts.blocked)
			if view.wide then
				-- Only a list that was read with the closed issues knows how many there are.
				local rest = (" · %s · %d blocked · %d open"):format(ready, counts.blocked, counts.open)
					.. (cache.last_all and " · " .. counts.closed .. " closed" or "")
				said[1] = counts.in_progress .. " in progress" .. rest
				said[2] = counts.in_progress .. " doing" .. rest
			end
			said[#said + 1] = short
		end
	end
	if view.wide and view.mode ~= "sidebar" then
		local name = "   " .. (state.scope == "focus" and "list" or state.view)
		for i, one in ipairs(said) do
			said[i] = one .. name
		end
	end
	said[#said + 1] = least
	return said
end

local function scope_index(name)
	for i, scope in ipairs(SCOPES) do
		if scope[1] == name then
			return i
		end
	end
	return 2
end

local function draw_header(view, frame)
	local state, hits, width = view.state, view.hits, view.width
	local x, right, rights, word
	if view.mode == "detail" then
		-- The detail has the block: the way back, and which issue this is.
		x = frame:print(2, 1, span("‹ back", "accent"))
		hits.header[1] = { x1 = 2, x2 = x - 1, command = "escape" }
		-- Cut when it must be: a narrow detail names its issue nowhere else.
		local room = width - 1 - x - 1
		rights = { room > 0 and state.detail.id and text.fit(state.detail.id, room) or nil }
	else
		local name = project_name(view)
		if view.narrow then
			-- The IDs of a narrow list go without their prefix, so it stands here.
			local prefix = view.cache.loaded and summary(view).prefix
			name = prefix and prefix:sub(1, -2) or name
			local at = scope_index(state.scope)
			-- A long name is cut before the scope is pushed off the row.
			name = name and text.fit(name, math.max(1, width - 1 - 3 - text.width(SCOPES[at][2]) - 2 - 1))
			x = name and frame:print(2, 1, span(name, "bold"), span(" · ", "dim")) or 2
			if name then
				local from = x
				x = frame:print(x, 1, span(SCOPES[at][2] .. " ▾", "current"))
				hits.header[1] = { x1 = from, x2 = x - 1, command = "scope_picker" }
			end
		else
			x = frame:print(2, 1, span("beads", "dim"))
			if name then
				local gap, lead = 2, view.wide and 5 or 3
				-- One cell after the last scope, for its bar when it is the current one.
				local scopes = 1 + (#SCOPES - 1) * gap
				for _, scope in ipairs(SCOPES) do
					scopes = scopes + text.width(scope[2])
				end
				-- A long name is cut before a scope is pushed off the row.
				name = text.fit(name, math.max(1, width - x - 2 - lead - scopes))
				x = frame:print(x + 2, 1, span(name, "bold"))
				x = x + lead - gap
				-- The current scope's bars stand in the gaps beside it, so no scope moves when another is chosen.
				for _, scope in ipairs(SCOPES) do
					local from = x + gap
					if scope[1] == state.scope then
						frame:print(from - 1, 1, span("▏", "current"))
						x = frame:print(from, 1, span(scope[2], "current"))
						frame:print(x, 1, span("▕", "current"))
					else
						x = frame:print(from, 1, span(scope[2], "dim"))
					end
					hits.header[#hits.header + 1] =
						{ x1 = from, x2 = x - 1, command = "scope", args = { name = scope[1] } }
				end
				-- The last scope's closing bar takes a cell of its own, which the counts keep clear of.
				if SCOPES[#SCOPES][1] == state.scope then
					x = x + 1
				end
			end
		end
		rights = counts_texts(view)
		-- The view's name ends a wide header, when there is room for more than one number.
		word = view.wide and view.mode ~= "sidebar" and (state.scope == "focus" and "list" or state.view)
	end
	local room = width - 1 - x - 1
	for _, one in ipairs(rights) do
		if text.width(one) <= room then
			right = one
			break
		end
	end
	if right then
		frame:print(width - text.width(right), 1, span(right, "dim"))
		if word and right:sub(-#word - 3) == "   " .. word then
			hits.header[#hits.header + 1] = { x1 = width - #word, x2 = width - 1, command = "toggle_view" }
		end
	end
end

-- On a narrow list, the applied filter may not fit in the header beside the scope and count. It gets the
-- rule's row instead, with a clear control that does not depend on a keyboard.
local function filter_strip(view, frame)
	local box = view.app:overlay()
	if
		not view.narrow
		or view.mode == "detail"
		or view.state.query == ""
		or frame.width < 14
		or box and box.what == "search"
	then
		return false
	end
	local right = frame.width - 5
	frame:print(2, 1, span(text.fit("Find: " .. view.state.query, right - 3), "current"))
	frame:print(right, 1, span("Clear", "accent"))
	view.hits.clear_query = { x1 = right - 1, x2 = frame.width, y1 = 2, y2 = 2 }
	return true
end

-- The list

local function draw_list(view, frame, x0, y0, section)
	local state, cache, hits = view.state, view.cache, view.hits
	local list, height = cache.rows, frame.height
	local first, last = section and section.first or 1, section and section.last or #list
	cache.list_height = height
	if height < 1 or frame.width < 1 then
		return
	end
	local flat = state.scope == "focus" or state.view == "list"
	hits.panes.list = { x1 = x0 + 1, x2 = x0 + frame.width, y1 = y0 + 1, y2 = y0 + height }
	hits.list_bounds = { first, last }
	hits.fold = not flat and { x1 = x0 + 2, x2 = x0 + 3 } or nil
	local at = state.cursor and rows.find(list, state.cursor) or nil
	-- A list that the pointer holds does not follow the cursor. The popup draws just one section's slice.
	local follow = not cache.view_held and at and at >= first and at <= last and at - first + 1 or nil
	local remembered = rows.find(list, state.list_top) or first
	local top = first - 1 + rows.window(last - first + 1, follow, remembered - first + 1, height)
	cache.list_top_drawn = top
	local opts = {
		store = cache.store,
		narrow = view.narrow,
		flat = flat,
		focus = state.scope == "focus",
		compact = section ~= nil,
		short_ids = view.narrow and summary(view).prefix or nil,
		focused = state.focus == "list" and cache.focused ~= false,
	}
	opts.layout = paint.layout(list, top, math.min(last, top + height - 1), frame.width, opts)
	for i = 1, height do
		local at_row = top + i - 1
		local row = at_row <= last and list[at_row]
		if not row then
			break
		end
		opts.selected = row.key == state.cursor
		opts.pending = row.issue and cache.pending[row.issue.id] or nil
		put(frame, 1, i, paint.row(row, frame.width, opts))
		if row.selectable then
			hits.list[y0 + i] = row.key
		end
	end
	-- The row that the cursor was on went away: where it was.
	if state.cursor == false and cache.lost_line then
		frame:print(1, math.max(1, math.min(cache.lost_line, height)), span("·", "dim"))
	end
end

-- What the selected issue waits on, for a block that has no detail to say it in.
local function peek_line(view)
	local row = view.app:row()
	local id = row and row.issue and row.issue.id
	local blockers = id and store.open_blockers(view.cache.store, id) or {}
	if #blockers == 0 then
		return nil
	end
	local more = #blockers > 1 and " +" .. #blockers - 1 or ""
	return " " .. id .. "  waits on " .. blockers[1] .. more
end

-- The detail

-- An issue outside the list that bd would not show: its ID and what bd said.
local function gone_lines(id, message, width)
	local lines = { { { text = id } } }
	for _, line in ipairs(markdown.wrap({ { text = message, style = "error" } }, width)) do
		lines[#lines + 1] = line
	end
	return { lines = lines, links = {} }
end

local function draw_detail(view, frame, x0, y0, prepared)
	local app, state, cache, hits = view.app, view.state, view.cache, view.hits
	local width, height = math.max(1, frame.width - 2), frame.height
	cache.detail_width, cache.detail_height, cache.detail_lines = width, height, 0
	if height < 1 or frame.width < 1 then
		return
	end
	hits.panes.detail = { x1 = x0 + 1, x2 = x0 + frame.width, y1 = y0 + 1, y2 = y0 + height }
	local id = state.detail.id
	if not id then
		return
	end
	local built = cache.gone[id] and gone_lines(id, cache.gone[id], width) or prepared or app:detail(width)
	cache.detail_targets = built.links
	local lines = built.lines
	cache.detail_lines = #lines
	local scroll = math.max(0, math.min(state.detail.scroll, #lines - height))
	-- A tap on a line goes to its relation, or else to its first link.
	local by_line = {}
	for _, link in ipairs(built.links) do
		local first = by_line[link.line]
		if not first or link.id and not first.id then
			by_line[link.line] = link
		end
	end
	local chosen = state.focus == "detail" and cache.link and built.links[cache.link] or nil
	for i = 1, height do
		local number = scroll + i
		local line = lines[number]
		if not line then
			break
		end
		put(frame, 2, i, paint.line(line))
		hits.detail[y0 + i] = by_line[number]
		if chosen and chosen.line == number then
			if chosen.id then
				frame:row(i):apply(paint.style("selected"))
				frame:print(1, i, span("▌", "edge", false, "selected"))
			else
				local _, rest = frame:row(i):cut_left(chosen.x1)
				rest:cut_left(chosen.x2 - chosen.x1 + 1):apply(paint.style("chosen"))
			end
		end
	end
end

-- The popup's sidebar is a section navigator, not another copy of the issue list.
local function draw_sections(view, frame, sections, active)
	local shown = {}
	for _, section in ipairs(sections) do
		shown[section.row.key] = section.row.count
	end
	local selected_key = sections[active] and sections[active].row.key
	local pitch = view.cache.height >= 22 and 2 or 1
	view.hits.sections = {}
	for i, key in ipairs(views.SECTIONS) do
		local y = 1 + (i - 1) * pitch
		if y > frame.height then
			break
		end
		local selected = key == selected_key
		local role = selected and "current" or not shown[key] and "dim" or nil
		local band = selected and (view.cache.focused ~= false and "selected" or "unfocused") or nil
		local count = tostring(shown[key] or 0)
		local icon = SECTION_MARKS[i]
		icon = text.width(icon) == 1 and icon or "·"
		local lead = (key == view.state.cursor and "▌ " or "  ") .. icon .. "  "
		local label = lead .. text.fit(paint.section_name(key), frame.width - text.width(lead) - #count - 2)
		frame:print(
			1,
			y,
			paint.span(label .. string.rep(" ", frame.width - text.width(label) - #count - 1), role, false, band),
			paint.span(count .. " ", selected and "current" or "dim", false, band)
		)
		-- Zero-count sections stay in place while filtering, but are not interactive.
		if shown[key] then
			local hit = { key = key, x2 = frame.width }
			for row = y, math.min(y + pitch - 1, frame.height) do
				view.hits.sections[row + 2] = hit
			end
		end
	end
end

local function draw_drawer(view, panel, x0)
	local width = math.min(88, panel.width - 2)
	local offset = 1
	local detail = view.app:detail(width - 4)
	local wanted = detail and #detail.lines + 2 or 10
	panel:apply(paint.style("dim"))
	local _, space = panel:cut_left(offset)
	local outer = space:cut_left(width):cut_top(math.min(panel.height - 1, math.max(10, wanted)))
	local top, lower = outer:cut_top(1)
	local middle, bottom = lower:cut_bottom(1)
	local height = middle.height
	local drawer_x = x0 + offset
	view.hits.drawer = { x1 = drawer_x + 1, x2 = drawer_x + width, y1 = 3, y2 = 4 + height, back = drawer_x + 9 }
	local title = " ‹ back "
	top:print(
		1,
		1,
		span("┌", "dim"),
		span(title, "accent"),
		span(string.rep("─", width - text.width(title) - 2) .. "┐", "dim")
	)
	for y = 1, height do
		middle:print(1, y, span("│", "dim"), span(string.rep(" ", width - 2)), span("│", "dim"))
	end
	bottom:print(1, 1, span("└" .. string.rep("─", width - 2) .. "┘", "dim"))
	view.hits.detail = {}
	local _, inside = middle:cut_left(1)
	draw_detail(view, inside:cut_right(1), drawer_x + 1, 3, detail)
end

-- The footer

local TOAST_LEAST = 8 -- cells of a message that count as having shown it

-- `fresh · 4 s`, `reading…`, or what went wrong and how old the list on screen is. Its role too, and the age
-- that it names, if it names one.
local function data_state(view)
	local cache = view.cache
	local said, role, age
	if cache.loaded and cache.error then
		local first = (cache.error.message or ""):match("[^\n]*"):gsub("^Error:%s*", "")
		age = view.app:age()
		said = ("stale · %s · bd: %s"):format(age, first)
		role = "error"
	elseif cache.preview then
		age = view.app:age()
		said, role = "cached · " .. age, "warn"
	elseif cache.inflight.list or cache.staged then
		said, role = "reading…", "dim"
	elseif view.app.copy_state and view.app:copy_state() then
		-- Read from a copy: its age is that of its last pull.
		local copy = view.app:copy_state()
		if copy.failed then
			age = cache.fetched_at and view.app:age() or nil
			said, role = ("copy%s · pull: %s"):format(age and " · " .. age or "", copy.failed), "warn"
		elseif cache.fetched_at then
			age = view.app:age()
			said, role = "copy · " .. age, "dim"
		elseif cache.loaded then
			said, role = copy.pulling and "copy · pulling…" or "copy", "dim"
		end
	elseif cache.fetched_at then
		age = view.app:age()
		said, role = "fresh · " .. age, "dim"
	end
	local quiet = role == "dim"
	if cache.slow then
		-- bd runs in the block's own callbacks, and the keys wait for it.
		local _, why = view.app.helper.status()
		local most = math.floor(view.width * STATE_SHARE)
		local rest = said and " · " .. said or ""
		said = "slow mode" .. rest
		if why and text.width("slow mode: " .. why .. rest) <= most then
			said = "slow mode: " .. why .. rest
		end
		role, quiet = role == "error" and role or "warn", false
	end
	-- A narrow footer keeps its room for the hints while all is well.
	if said and view.narrow and quiet then
		return nil
	end
	return said, role, age
end

-- The hints of the context, as frame:hints takes them. Rex drops the lowest priority first, where the key table's
-- prio is lower for what stays longer; of two with the same prio, the one that comes first in the table stays.
local function hints_of(app, context)
	local found = app.keymap:hints(app, context)
	local order = {}
	for i, hint in ipairs(found) do
		order[i] = { at = i, prio = hint.prio or math.huge }
	end
	table.sort(order, function(a, b)
		if a.prio ~= b.prio then
			return a.prio < b.prio
		end
		return a.at < b.at
	end)
	local shown, commands = {}, {}
	for rank, one in ipairs(order) do
		local hint = found[one.at]
		-- Its own fields only: Rex warns about the others.
		shown[one.at] = { key = hint.key, label = hint.label, priority = #order - rank + 1 }
		commands[hint.key] = hint.command
	end
	return shown, commands
end

local function draw_footer(view, frame)
	local app, cache = view.app, view.cache
	if frame.height < 1 or frame.width < 3 then
		return
	end
	local _, rest = frame:cut_left(1)
	rest = rest:cut_right(1)
	local box = app:overlay()
	local said, role, age = data_state(view)
	if box and view.narrow then
		said, role, age = nil, nil, nil
	end
	-- What App:tick compares with the clock, to draw again when it no longer holds.
	cache.age_shown = age
	if said then
		said = text.fit(said, math.min(rest.width, math.floor(view.width * STATE_SHARE)))
		local right
		rest, right = rest:cut_right(text.width(said))
		right:print(1, 1, span(said, role))
		rest = rest:cut_right(2)
	end
	-- A box may have the row, or the start of it: a search is typed here, and a confirm asks here.
	if app:overlay() then
		rest = overlays.footer(app, rest)
		if not rest then
			return
		end
	end
	local toast = cache.toast
	if toast and not box then
		local message = toast.hint and toast.text .. " · " .. toast.hint or toast.text
		rest:print(1, 1, span(text.fit(message, rest.width), toast.error and "error" or nil))
		-- On screen, unless a box is drawn over this row or has left it no room: App:input keeps a sticky one
		-- until then.
		local room = rest.width >= math.min(text.width(message), TOAST_LEAST)
		toast.seen = toast.seen or (room and not overlays.covers(app))
		return
	end
	local context = app:overlay() and "overlay" or view.state.focus
	local shown, commands = hints_of(app, context)
	local drawn = rest:hints(shown)
	view.hits.footer = {
		at = function(_, x, y)
			-- Rex answers with the key of the hint there, as a string; a hint with the key in it is read too.
			local hint = drawn:at(x, y)
			local key = type(hint) == "table" and hint.key or hint
			return key and commands[key] or nil
		end,
	}
end

-- The frame

local function rule(frame, width, joint, at, joint_role)
	if joint and at >= 1 and at <= width then
		frame:print(
			1,
			1,
			span(string.rep("─", at - 1), "dim"),
			span(joint, joint_role),
			span(string.rep("─", width - at), "dim")
		)
	else
		frame:print(1, 1, span(string.rep("─", width), joint_role or "dim"))
	end
end

function M.draw(app, frame)
	local state, cache = app.state, app.cache
	local width, height = frame.width, frame.height
	local hits = { list = {}, detail = {}, header = {}, panes = {}, foot = height }
	cache.width, cache.height, cache.hits, cache.age_shown = width, height, hits, nil
	cache.detail_targets = nil
	if width < 1 or height < 1 then
		return
	end
	local view = {
		app = app,
		state = state,
		cache = cache,
		hits = hits,
		width = width,
		wide = width >= WIDE,
		narrow = width < NARROW,
	}
	local head, under = frame:cut_top(1)
	local top_rule, middle = under:cut_top(1)
	local above, foot = middle:cut_bottom(1)
	local body, bottom_rule = above:cut_bottom(1)

	local message = message_of(view)
	local in_detail = state.focus == "detail"
	local tall = not view.narrow and height >= STACK_FROM
	local sidebar = app:sidebar()
	local sidebar_empty = sidebar and cache.loaded and #cache.rows == 0
	if message and not sidebar_empty then
		view.mode = "message"
	elseif sidebar then
		view.mode = in_detail and not app:has_detail_drawer() and "detail" or "sidebar"
	elseif state.layout == "below" and tall then
		view.mode = "stack"
	elseif view.wide then
		view.mode = "split"
	elseif tall then
		view.mode = "stack"
	else
		view.mode = in_detail and "detail" or "list"
	end
	-- The divider belongs to the detail: it takes the accent when the detail has the focus.
	local divider = in_detail and "accent" or "dim"

	local section, sections, active
	if view.mode == "sidebar" then
		section, sections, active = app:section_slice()
		view.section = section
	end
	draw_header(view, head)
	if view.mode == "sidebar" then
		local sidebar_width = width >= 100 and 28 or 24
		local sidebar, panel = body:cut_left(sidebar_width)
		local bar, list = panel:cut_left(1)
		rule(top_rule, width, "┬", sidebar_width + 1, "dim")
		rule(bottom_rule, width, "┴", sidebar_width + 1, "dim")
		for y = 1, body.height do
			bar:print(1, y, span("│", "dim"))
		end
		draw_sections(view, sidebar, sections, active)
		if sidebar_empty then
			draw_message(view, list, message)
		elseif section then
			draw_list(view, list, sidebar_width + 1, 2, section)
		end
		if in_detail then
			draw_drawer(view, list, sidebar_width + 1)
		end
	elseif view.mode == "split" then
		local list_width = math.min(LIST_MOST, math.floor(width / 2))
		local left, right = body:cut_left(list_width)
		local bar, pane = right:cut_left(1)
		rule(top_rule, width, "┬", list_width + 1, divider)
		rule(bottom_rule, width, "┴", list_width + 1, divider)
		for y = 1, body.height do
			bar:print(1, y, span("│", divider))
		end
		draw_list(view, left, 0, 2)
		draw_detail(view, pane, list_width + 1, 2)
	else
		if not filter_strip(view, top_rule) then
			rule(top_rule, width)
		end
		rule(bottom_rule, width)
		if view.mode == "message" then
			draw_message(view, body, message)
		elseif view.mode == "stack" then
			local upper, lower = body:cut_bottom(math.floor(body.height * DETAIL_SHARE))
			local list, between = upper:cut_bottom(1)
			rule(between, width, nil, nil, divider)
			draw_list(view, list, 0, 2)
			draw_detail(view, lower, 0, 2 + upper.height)
		elseif view.mode == "detail" then
			draw_detail(view, body, 0, 2)
		else
			local peek = body.height > 1 and peek_line(view)
			-- A press on the list's last row may bring this line over it: mouse.lua has to know.
			hits.peeks = body.height > 1 and not peek
			local list = body
			if peek then
				local last
				list, last = body:cut_bottom(1)
				last:print(1, 1, span(text.fit(peek, last.width), "dim"))
			end
			draw_list(view, list, 0, 2)
		end
	end
	draw_footer(view, foot)
	if app:overlay() then
		overlays.draw(app, frame)
	end
end

return M
