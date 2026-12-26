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

local M = {}

local WIDE, NARROW = 100, 60
local STACK_FROM = 24 -- a medium block with this many lines has the detail under the list
local LIST_MOST = 52 -- columns of the list beside the detail
local DETAIL_SHARE = 0.4 -- of the lines, for the detail under the list
local STATE_SHARE = 0.6 -- of the footer, at most, for the data state
local SCOPES = { { "focus", "Focus" }, { "open", "Open" }, { "all", "All" }, { "closed", "Closed" } }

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
	local matched = 0
	for _, row in ipairs(cache.rows) do
		if row.kind == "issue" and row.match ~= false then
			matched = matched + 1
		end
	end
	local total = counts.open
	if state.scope == "all" then
		total = counts.open + counts.closed
	elseif state.scope == "closed" then
		total = counts.closed
	end
	-- What every ID of the project starts with, up to its last hyphen.
	local prefix = s.order[1] and s.order[1]:match("^(.*%-)")
	memo =
		{ rows = cache.rows, scope = state.scope, counts = counts, matched = matched, total = total, prefix = prefix }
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

local function message_of(view)
	local cache = view.cache
	if not cache.loaded then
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
	if not cache.loaded then
		return {}
	end
	local found = summary(view)
	local counts = found.counts
	local said, least = {}, nil
	if state.query ~= "" then
		least = ("%d of %d"):format(found.matched, found.total)
		said[1] = ('"%s" · %s'):format(state.query, least)
	else
		-- The one number that the scope is about.
		if state.scope == "closed" then
			least = counts.closed .. " closed"
		elseif state.scope == "all" then
			least = counts.open .. " open"
		else
			least = counts.ready .. " ready"
		end
		if not view.narrow then
			local short = ("%d doing · %d ready · %d blocked"):format(
				counts.in_progress,
				counts.ready,
				counts.blocked
			)
			if view.wide then
				-- Only a list that was read with the closed issues knows how many there are.
				local rest = (" · %d ready · %d blocked · %d open"):format(counts.ready, counts.blocked, counts.open)
					.. (cache.last_all and " · " .. counts.closed .. " closed" or "")
				said[1] = counts.in_progress .. " in progress" .. rest
				said[2] = counts.in_progress .. " doing" .. rest
			end
			said[#said + 1] = short
		end
	end
	if view.wide then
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
				-- One name to tap, which goes on to the next scope.
				hits.header[1] =
					{ x1 = from, x2 = x - 1, command = "scope", args = { name = SCOPES[at % #SCOPES + 1][1] } }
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
		word = view.wide and (state.scope == "focus" and "list" or state.view)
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

-- The list

local function draw_list(view, frame, x0, y0)
	local state, cache, hits = view.state, view.cache, view.hits
	local list, height = cache.rows, frame.height
	cache.list_height = height
	if height < 1 or frame.width < 1 then
		return
	end
	local flat = state.scope == "focus" or state.view == "list"
	hits.panes.list = { x1 = x0 + 1, x2 = x0 + frame.width, y1 = y0 + 1, y2 = y0 + height }
	hits.fold = not flat and { x1 = x0 + 2, x2 = x0 + 3 } or nil
	local at = state.cursor and rows.find(list, state.cursor) or nil
	-- A list that the pointer holds does not follow the cursor.
	local follow = not cache.view_held and at or nil
	local top = rows.window(#list, follow, rows.find(list, state.list_top) or 1, height)
	cache.list_top_drawn = top
	local opts = {
		store = cache.store,
		narrow = view.narrow,
		flat = flat,
		focus = state.scope == "focus",
		short_ids = view.narrow and summary(view).prefix or nil,
		focused = state.focus == "list" and cache.focused ~= false,
	}
	opts.layout = paint.layout(list, top, top + height - 1, frame.width, opts)
	for i = 1, height do
		local row = list[top + i - 1]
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

local function draw_detail(view, frame, x0, y0)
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
	local built = cache.gone[id] and gone_lines(id, cache.gone[id], width) or app:detail(width)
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
			local _, rest = frame:row(i):cut_left(chosen.x1)
			rest:cut_left(chosen.x2 - chosen.x1 + 1):apply(paint.style("chosen"))
		end
	end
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
	elseif cache.inflight.list or cache.staged then
		said, role = "reading…", "dim"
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
	local said, role, age = data_state(view)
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
	if toast then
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
	if message then
		view.mode = "message"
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

	draw_header(view, head)
	if view.mode == "split" then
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
		rule(top_rule, width)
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
