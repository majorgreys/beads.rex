-- The detail pane for one issue: its lines, as spans to draw as they are, and where on them the links are. Columns
-- are 1-based cells of the pane and x2 is the last cell of a link.

local markdown = require("beads.markdown")
local store = require("beads.store")
local text = require("beads.text")

local M = {}

-- By the category of a status.
M.MARKS = { open = "○", in_progress = "◐", blocked = "○", deferred = "◌", closed = "✓" }
M.READY = "●" -- an open issue that bd calls ready

-- A custom status has bd's icon for it, when that is one cell wide. Given the issue's id, an open issue that bd
-- calls ready has the ready mark, as in the list.
local function mark_of(s, status, id)
	local category = store.category(s, status)
	if category == "open" and id and s.ready and s.ready[id] then
		return M.READY
	end
	for _, one in ipairs(s.statuses) do
		if one.name == status and status ~= category and one.icon and text.width(one.icon) == 1 then
			return one.icon
		end
	end
	return M.MARKS[category]
end

-- mark(s, status, id?): the one-cell mark of a status, or of an issue when its id is given.
M.mark = mark_of

-- Times

-- Seconds since 1970 for an RFC 3339 time, without os.time's reading of a table as local time.
local function epoch(stamp)
	local year, month, day, hour, minute, second, zone = (stamp or ""):match(
		"^(%d%d%d%d)-(%d%d)-(%d%d)[T ](%d%d):(%d%d):(%d%d)%.?%d*(.*)$"
	)
	if not year then
		return
	end
	year, month = tonumber(year), tonumber(month)
	if month <= 2 then
		year, month = year - 1, month + 12
	end
	local days = 365 * year
		+ math.floor(year / 4)
		- math.floor(year / 100)
		+ math.floor(year / 400)
		+ math.floor((153 * (month - 3) + 2) / 5)
		+ tonumber(day)
		- 719469
	local sign, zone_hour, zone_minute = zone:match("^([+-])(%d%d):?(%d%d)$")
	local offset = sign and (sign == "+" and 1 or -1) * (zone_hour * 3600 + zone_minute * 60) or 0
	return days * 86400 + hour * 3600 + minute * 60 + second - offset
end

local function ago(stamp, now)
	local at = epoch(stamp)
	return at and text.age(now - at) .. " ago"
end

-- Rendered markdown, kept per store and issue while the key holds. It is looked up by the width and text rendered,
-- so it cannot show old text; everything else is cheap and built afresh.
local cache = setmetatable({}, { __mode = "k" })

local function renderer(s, id, key)
	cache[s] = cache[s] or {}
	local entry = cache[s][id]
	if not entry or entry.key ~= key then
		entry = { key = key, rendered = {} }
		cache[s][id] = entry
	end
	return function(value, width)
		local wanted = width .. "\0" .. value
		local lines = entry.rendered[wanted]
		if not lines then
			lines = markdown.render(value, width)
			entry.rendered[wanted] = lines
		end
		return lines
	end
end

local RELATIONS = {
	{ "part_of", "Part of" },
	{ "subtasks", "Subtasks" },
	{ "blockers", "Must complete first" },
	{ "unblocks", "Will unblock" },
	{ "related", "Related" },
	{ "discovered_from", "Discovered from" },
}

local TEXTS = {
	{ "description", "Description" },
	{ "design", "Design" },
	{ "acceptance", "Acceptance" },
	{ "notes", "Notes" },
	{ "close_reason", "Close reason" },
}

-- `opts`: show_on_rest (default true) and open (the detail has the focus of the app, so `show` has been asked for),
-- which decide what stands where a `show` is awaited; now (epoch seconds, default the clock); id = false for a pane
-- whose header already names the issue, so the head goes without the ID.
function M.build(issue, s, width, opts)
	opts = opts or {}
	local now = opts.now or os.time()
	local id = issue.id
	local shown, fresh = store.get_show(s, id)
	-- A followed issue that the list does not hold is known only through `show`.
	if not issue.title and shown then
		issue = shown.issue
	end

	local state = fresh and "fresh" or shown and "stale"
	state = state or (opts.show_on_rest == false and not opts.open) and "closed" or "loading"
	local key = table.concat({ id, issue.updated_at or "", issue.comment_count or 0, width, state }, "\0")
	local render = renderer(s, id, key)

	local lines, links, targets = {}, {}, {}
	local function push(more, indent)
		for _, line in ipairs(more) do
			if indent and #line > 0 then
				local indented = { { text = indent } }
				for _, span in ipairs(line) do
					indented[#indented + 1] = span
				end
				line = indented
			end
			lines[#lines + 1] = line
		end
	end
	local function put(value, style)
		push(markdown.wrap({ { text = value, style = style } }, width))
	end
	local function gap()
		if #lines > 0 then
			lines[#lines + 1] = {}
		end
	end
	local function waiting()
		if opts.preview then
			put("Waiting for live project data…", "dim")
		elseif not opts.failure then
			put(state == "closed" and "↩ to load" or "loading…", "dim")
		end
	end

	-- Issue relations navigate within the inspector. Only actual URL spans get an underline.
	local function relation(entry, with_assignee)
		local other, line, used = entry.issue, {}, 0
		local function add(value, style)
			value = text.fit(value, width - used)
			if value ~= "" then
				line[#line + 1] = { text = value, style = style }
				used = used + text.width(value)
			end
		end
		local depth = math.min((entry.depth or 1) - 1, math.max(0, math.floor((width - 10) / 2)))
		add(depth > 0 and " " .. string.rep("  ", depth - 1) .. "└ " or " ", "dim")
		add("› ", "accent")
		if other then
			add(mark_of(s, other.status, entry.id) .. " ")
		end
		add(entry.id, "dim")
		local tail = ""
		if other and with_assignee and other.assignee then
			local label = "  " .. other.assignee
			if width - used - text.width(label) >= 14 then
				tail = label
			end
		end
		local title = other and other.title or "not loaded"
		if title ~= "" and width - used - text.width(tail) >= 3 then
			add("  " .. text.fit(title, width - used - text.width(tail) - 2), not other and "dim" or nil)
		end
		add(tail, "dim")
		lines[#lines + 1] = line
		targets[#lines] = { line = #lines, x1 = 2, x2 = used, id = entry.id }
	end

	-- Head
	if issue.title then
		local parts = {
			mark_of(s, issue.status, issue.id) .. " " .. issue.status:gsub("_", " "),
			issue.type,
			"P" .. issue.priority,
		}
		local left = table.concat(parts, " · ")
		local room = width - text.width(left) - text.width(id)
		if opts.title_first then
			if issue.title ~= "" then
				put(issue.title, "bold")
			end
			put(opts.id == false and left or id .. " · " .. left, "dim")
		elseif opts.id == false then
			put(left)
		elseif room >= 2 then
			push({ { { text = left .. string.rep(" ", room) .. id } } })
		else
			put(left)
			push({ { { text = string.rep(" ", math.max(0, width - text.width(id))) .. id } } })
		end
		if not opts.title_first and issue.title ~= "" then
			put(issue.title, "bold")
		end

		local meta = {}
		meta[#meta + 1] = issue.assignee or issue.owner and "owner " .. issue.owner
		local age = ago(issue.updated_at, now)
		meta[#meta + 1] = age and "updated " .. age
		if issue.comment_count > 0 then
			meta[#meta + 1] = text.plural(issue.comment_count, "comment")
		end
		if #meta > 0 then
			put(table.concat(meta, " · "), "dim")
		end
		if #issue.labels > 0 then
			put("labels: " .. table.concat(issue.labels, ", "), "dim")
		end
	else
		put(id)
		waiting()
	end

	if opts.failure then
		gap()
		put("Detail unavailable: " .. opts.failure, "error")
		put((shown and "Showing saved detail. " or "") .. opts.retry .. " to retry", "dim")
	end

	-- What it waits on, one line for each issue down the chain: mark, ID, title, then who has it. The title
	-- is what gives way in a narrow pane.
	local chain = store.blocker_chain(s, id)
	local waits_on = {}
	for _, other in ipairs(store.open_blockers(s, id)) do
		waits_on[other] = true
	end
	if #chain > 0 then
		gap()
		put("Waiting on", "heading")
	end
	for _, entry in ipairs(chain) do
		relation(entry, true)
	end

	-- Text. A row of the list carries these when they are set; a `show` fills in only while it is current, or for an
	-- issue that has no row.
	for _, section in ipairs(TEXTS) do
		local field, title = section[1], section[2]
		local value = issue[field] or shown and (fresh or not s.by_id[id]) and shown[field]
		if value and value ~= "" then
			gap()
			put(title, "heading")
			push(render(value, width))
		end
	end

	-- Relations
	local relations = store.relations(s, id)
	local related = false
	local function open_block()
		if not related then
			related = true
			gap()
		end
	end
	for _, section in ipairs(RELATIONS) do
		local name, title = section[1], section[2]
		local entries = relations[name]
		if name == "blockers" then
			-- The open ones stand under "Waiting on"; here are those that are done with, or not loaded.
			entries = {}
			for _, entry in ipairs(relations[name]) do
				if not waits_on[entry.id] then
					entries[#entries + 1] = entry
				end
			end
		end
		if #entries > 0 then
			open_block()
			if name == "subtasks" then
				local done = 0
				for _, entry in ipairs(entries) do
					if entry.issue and store.category(s, entry.issue.status) == "closed" then
						done = done + 1
					end
				end
				title = title .. " " .. done .. "/" .. #entries
			end
			put(title, "heading")
			for _, entry in ipairs(entries) do
				relation(entry)
			end
		end
	end

	-- Comments
	local comments = shown and shown.comments
	local count = comments and (fresh and #comments or math.max(#comments, issue.comment_count))
		or issue.comment_count
		or 0
	if count > 0 then
		open_block()
		put("Comments (" .. count .. ")", "heading")
		if not comments then
			waiting()
		end
		for i, comment in ipairs(comments or {}) do
			if i > 1 then
				lines[#lines + 1] = {}
			end
			local by = { comment.author or "unknown" }
			by[#by + 1] = ago(comment.created_at, now)
			put(table.concat(by, " · "), "dim")
			push(render(comment.text, math.max(1, width - 2)), "  ")
		end
	end

	-- Link targets, in reading order.
	for number, line in ipairs(lines) do
		links[#links + 1] = targets[number]
		local x, last = 1, nil
		for _, span in ipairs(line) do
			local cells = text.width(span.text)
			if span.link then
				if last and last.url == span.link and last.x2 == x - 1 then
					last.x2 = x + cells - 1
				else
					last = { line = number, x1 = x, x2 = x + cells - 1, url = span.link }
					links[#links + 1] = last
				end
			end
			x = x + cells
		end
	end

	return { lines = lines, links = links }
end

return M
