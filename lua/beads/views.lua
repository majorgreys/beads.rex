-- The rows of the list: the snapshot narrowed by scope and search, then sorted flat or laid out as a tree. Rows say
-- what to show and leave the words and colours to the painter. The store is only read.

local store = require("beads.store")
local text = require("beads.text")

local M = {}

M.SCOPES = { { "focus", "Focus" }, { "open", "Open" }, { "all", "All" }, { "closed", "Closed" } }
local SCOPES = { focus = true, open = true, all = true, closed = true }

-- The scope that a setting, an option, a saved state or a method call names, or nil. Focus was "ready" once: this
-- is the one place that knows.
function M.scope_name(value)
	if value == "ready" then
		return "focus"
	end
	return SCOPES[value] and value or nil
end

local function closed(s, id)
	local one = s.by_id[id]
	return one ~= nil and store.category(s, one.status) == "closed"
end

-- Every ID below `id`, each once, from an index of children.
local function below(children, id)
	local out, seen = {}, { [id] = true }
	local function walk(parent)
		for _, child in ipairs(children[parent] or {}) do
			if not seen[child] then
				seen[child] = true
				out[#out + 1] = child
				walk(child)
			end
		end
	end
	walk(id)
	return out
end

local function any(ids, test, s)
	for _, id in ipairs(ids) do
		if test(s, id) then
			return true
		end
	end
	return false
end

local function not_closed(s, id)
	return not closed(s, id)
end

-- A parent starts folded when everything below it is closed.
function M.default_folded(s, id)
	return s.children[id] ~= nil and not any(below(s.children, id), not_closed, s)
end

local function in_scope(s, scope, id)
	if scope == "all" then
		return true
	elseif scope == "closed" then
		return closed(s, id)
	end
	return not closed(s, id)
end

-- Search

-- nil when there is nothing to search for.
local function words_of(query)
	local words = {}
	for word in (query or ""):lower():gmatch("%S+") do
		words[#words + 1] = word
	end
	return words[1] and words
end

local function matches(one, words)
	local fields = { one.id, one.title, one.description, one.assignee or "", one.owner or "" }
	for _, label in ipairs(one.labels) do
		fields[#fields + 1] = label
	end
	local hay = table.concat(fields, "\n"):lower()
	for _, word in ipairs(words) do
		if not hay:find(word, 1, true) then
			return false
		end
	end
	return true
end

-- The IDs in scope that match, in bd's order.
local function hits(s, scope, words)
	local out = {}
	for _, id in ipairs(s.order) do
		if in_scope(s, scope, id) and (not words or matches(s.by_id[id], words)) then
			out[#out + 1] = id
		end
	end
	return out
end

-- Flat

local function issue_row(one)
	return {
		kind = "issue",
		key = one.id,
		issue = one,
		depth = 0,
		guide = "",
		selectable = true,
		match = true,
		hidden = 0,
	}
end

-- In progress, ready, blocked (or otherwise not ready), deferred, closed.
local function rank(s, one)
	local id = one.id
	local category = store.category(s, one.status)
	if category == "in_progress" then
		return 1
	elseif category == "closed" then
		return 5
	elseif category == "deferred" then
		return 4
	elseif s.ready[id] and not s.blocked_by[id] and category ~= "blocked" then
		return 2
	end
	return 3
end

-- What the flat order goes by: actionability, priority, newest.
local function sort_key(s, one)
	return { rank(s, one), one.priority, one.updated_at or "" }
end

-- Whether key `x` sorts before `y`; nil when they tie.
local function ahead(x, y)
	if x[1] ~= y[1] then
		return x[1] < y[1]
	elseif x[2] ~= y[2] then
		return x[2] < y[2]
	elseif x[3] ~= y[3] then
		return x[3] > y[3]
	end
end

-- In the flat order; ties as they came. `issues` has, for each ID, the issue that places it.
local function sorted(s, ids, issues)
	local keys, came = {}, {}
	for i, id in ipairs(ids) do
		keys[id], came[id] = sort_key(s, issues[id]), i
	end
	table.sort(ids, function(a, b)
		local first = ahead(keys[a], keys[b])
		if first == nil then
			return came[a] < came[b]
		end
		return first
	end)
	return ids
end

local function flat(s, ids)
	local rows = {}
	for _, id in ipairs(sorted(s, ids, s.by_id)) do
		rows[#rows + 1] = issue_row(s.by_id[id])
	end
	return rows
end

-- Each run of digits behind its length, so that 9 sorts before 10.
local function natural(id)
	return (
		id:gsub("%d+", function(digits)
			digits = digits:gsub("^0+(%d)", "%1")
			return ("%03d"):format(#digits) .. digits
		end)
	)
end

local function by_id_order(a, b)
	local x, y = natural(a), natural(b)
	if x ~= y then
		return x < y
	end
	return a < b
end

-- Focus

local SECTIONS = { "#needs_you", "#in_progress", "#ready_to_assign", "#blocked", "#other_open" }
M.SECTIONS = SECTIONS

-- Other open starts folded when it holds more than this.
local OTHER_OPEN_SHOWN = 20

local function has_label(one, name)
	for _, label in ipairs(one.labels) do
		if label == name then
			return true
		end
	end
	return false
end

-- The Focus section of an open issue: the first whose rule it meets. nil for a closed issue and for one that the
-- snapshot does not hold.
function M.section_of(s, id)
	local one = s.by_id[id]
	if not one or closed(s, id) then
		return nil
	end
	if has_label(one, "human") then
		return "#needs_you"
	end
	local category = store.category(s, one.status)
	local waits = #store.open_blockers(s, id) > 0
	if category == "in_progress" and not waits then
		return "#in_progress"
	elseif
		s.ready[id]
		and not waits
		and not one.assignee
		and one.type ~= "epic"
		and not any(s.children[id] or {}, not_closed, s)
	then
		return "#ready_to_assign"
	elseif category == "blocked" or s.blocked_by[id] ~= nil or waits then
		return "#blocked"
	end
	return "#other_open"
end

-- How many issues that are not closed wait on `id`.
local function waiting(s, id)
	local count = 0
	for _, dependent in ipairs(s.dependents[id] or {}) do
		if dependent.type == "blocks" and not closed(s, dependent.id) then
			count = count + 1
		end
	end
	return count
end

-- Priority, then what more issues wait on, then newest, then ID.
local function in_focus_order(s, ids)
	local keys = {}
	for _, id in ipairs(ids) do
		local one = s.by_id[id]
		keys[id] = { one.priority, waiting(s, id), one.updated_at or "", natural(id) }
	end
	table.sort(ids, function(a, b)
		local x, y = keys[a], keys[b]
		if x[1] ~= y[1] then
			return x[1] < y[1]
		elseif x[2] ~= y[2] then
			return x[2] > y[2]
		elseif x[3] ~= y[3] then
			return x[3] > y[3]
		elseif x[4] ~= y[4] then
			return x[4] < y[4]
		end
		return a < b
	end)
	return ids
end

local REASON_CELLS = 16

-- What a Focus row says on its right: what the issue waits on, else who has it, else what it is. nil for a plain one.
local function reason_of(s, one)
	local value, compact, role = nil, nil, "dim"
	local blocker = store.open_blockers(s, one.id)[1]
	if blocker then
		value, role = "← " .. blocker, "blocked"
		local prefix = store.prefix(s)
		if prefix and blocker:sub(1, #prefix) == prefix then
			compact = "← " .. blocker:sub(#prefix + 1)
		end
	elseif one.assignee then
		value = one.assignee
	else
		local open = 0
		for _, child in ipairs(s.children[one.id] or {}) do
			open = open + (not_closed(s, child) and 1 or 0)
		end
		if open > 0 then
			compact = open .. " open"
			value = one.type .. " · " .. compact
		elseif one.type ~= (s.types[1] and s.types[1].name or "task") then
			value = one.type
		end
	end
	return value and { text = text.fit(value, REASON_CELLS), compact = compact, role = role }
end

-- The Focus scope: each open issue once, under the heading of its section. A search unfolds every section.
local function focus(s, ids, folds, searching)
	local parts = {}
	for _, key in ipairs(SECTIONS) do
		parts[key] = {}
	end
	for _, id in ipairs(ids) do
		table.insert(parts[M.section_of(s, id)], id)
	end
	local rows = {}
	for _, key in ipairs(SECTIONS) do
		local part = parts[key]
		if #part > 0 then
			local folded = folds[key]
			if searching then
				folded = false
			elseif folded == nil then
				folded = key == "#other_open" and #part > OTHER_OPEN_SHOWN
			end
			rows[#rows + 1] =
				{ kind = "section", key = key, count = #part, depth = 0, selectable = true, folded = folded }
			if not folded then
				for _, id in ipairs(in_focus_order(s, part)) do
					local row = issue_row(s.by_id[id])
					row.reason = reason_of(s, row.issue)
					rows[#rows + 1] = row
				end
			end
		end
	end
	return rows
end

-- Tree

-- The issue for a row: from the list, from a `show`, or only the ID of a parent that the list left out.
local function issue_of(s, id)
	local one = s.by_id[id] or s.shows[id] and s.shows[id].issue
	if one then
		return one, false
	end
	local stub = { id = id, title = "", description = "", status = "closed", priority = 2, type = "task" }
	stub.labels, stub.deps, stub.comment_count = {}, {}, 0
	return stub, true
end

-- The hits and their ancestors: who is there (in ID order), who is under whom (the same, so that a change of status
-- moves no sibling), and the roots, each placed where the flat order has the first of its tree.
local function forest(s, ids)
	local nodes, issues, order = {}, {}, {}
	for _, id in ipairs(ids) do
		local up = id
		while up and not nodes[up] do
			local one, missing = issue_of(s, up)
			nodes[up], issues[up] = { issue = one, missing = missing }, one
			order[#order + 1] = up
			up = one.parent
		end
		nodes[id].hit = true
	end
	table.sort(order, by_id_order)
	local children = {}
	for _, id in ipairs(order) do
		local parent = issues[id].parent
		if parent then
			children[parent] = children[parent] or {}
			table.insert(children[parent], id)
		end
	end
	-- Ties between roots go by bd's order; a parent that the list does not hold comes after those it does.
	local roots = {}
	local function root(id)
		if nodes[id] and not issues[id].parent then
			roots[#roots + 1] = id
		end
	end
	for _, id in ipairs(s.order) do
		root(id)
	end
	for _, id in ipairs(order) do
		if not s.by_id[id] then
			root(id)
		end
	end
	local best = {}
	for _, id in ipairs(roots) do
		best[id] = issues[id]
		for _, member in ipairs(below(children, id)) do
			if ahead(sort_key(s, issues[member]), sort_key(s, best[id])) then
				best[id] = issues[member]
			end
		end
	end
	return nodes, order, children, sorted(s, roots, best)
end

local function tree(s, ids, scope, folds, searching)
	local nodes, order, children, roots = forest(s, ids)
	local rows, seen = {}, {}

	-- Marks everything under `id` as placed; how many of them the scope holds.
	local function hide(id)
		local count = 0
		for _, child in ipairs(below(children, id)) do
			if not seen[child] then
				seen[child] = true
				count = count + (nodes[child].hit and 1 or 0)
			end
		end
		return count
	end

	-- A closed hit with nothing open below it can go into a run.
	local function runnable(id)
		return nodes[id].hit and closed(s, id) and not any(below(children, id), not_closed, s)
	end

	-- The children of a node, with runs of two or more closed ones as one entry.
	local function entries(id)
		local kids = {}
		for _, child in ipairs(children[id] or {}) do
			if not seen[child] then
				kids[#kids + 1] = child
			end
		end
		local elide = scope == "all" and not searching and not closed(s, id)
		local out, i = {}, 1
		while i <= #kids do
			local last = i
			if elide and runnable(kids[i]) then
				while kids[last + 1] and runnable(kids[last + 1]) do
					last = last + 1
				end
			end
			local key = "#run:" .. id .. ":" .. kids[i]
			if last > i and folds[key] ~= false then
				out[#out + 1] = { run = key, unpack(kids, i, last) }
			else
				for j = i, last do
					out[#out + 1] = { kids[j] }
				end
			end
			i = last + 1
		end
		return out
	end

	local function place(id, depth, guide, under)
		if seen[id] then
			return
		end
		seen[id] = true
		local node = nodes[id]
		local row = issue_row(node.issue)
		row.depth, row.guide = depth, guide
		row.match = not searching or node.hit == true
		-- There only for what is under it: the scope leaves it out, so it cannot be written to.
		if not node.hit and not (s.by_id[id] and in_scope(s, scope, id)) then
			row.kind, row.ancestor_only = "ancestor", true
			row.missing = node.missing or nil
		end
		rows[#rows + 1] = row
		if not children[id] then
			return
		end
		local folded = folds[id]
		if searching then
			folded = false
		elseif folded == nil then
			-- An ancestor is there only to show what is under it.
			folded = row.kind ~= "ancestor" and M.default_folded(s, id)
		end
		row.folded = folded
		if folded then
			row.hidden = hide(id)
			return
		end
		local list = entries(id)
		for i, entry in ipairs(list) do
			local branch = under .. (i == #list and "└ " or "├ ")
			if entry.run then
				local count = 0
				for _, child in ipairs(entry) do
					seen[child] = true
					count = count + 1 + hide(child)
				end
				rows[#rows + 1] = {
					kind = "run",
					key = entry.run,
					depth = depth + 1,
					guide = branch,
					selectable = true,
					match = true,
					folded = true,
					hidden = count,
				}
			else
				place(entry[1], depth + 1, branch, under .. (i == #list and "  " or "│ "))
			end
		end
	end

	for _, id in ipairs(roots) do
		place(id, 0, "", "")
	end
	-- What is left hangs on a cycle: from each, start at the first ID seen twice on the way up.
	for _, id in ipairs(order) do
		if not seen[id] then
			local top, walked = id, {}
			while not walked[top] do
				walked[top] = true
				top = nodes[top].issue.parent
			end
			place(top, 0, "", "")
		end
	end
	return rows
end

-- opts = {scope, view, folds, query}. The second value is the ID that the query names, when it has a row.
function M.build(s, opts)
	local scope, folds = opts.scope or "open", opts.folds or {}
	local words = words_of(opts.query)
	local ids = hits(s, scope, words)
	local jump
	if words and #words == 1 then
		local short = opts.short_ids and opts.short_ids:lower() .. words[1]
		for _, id in ipairs(ids) do
			local full = id:lower()
			if full == words[1] then
				jump = id
				break
			elseif full == short then
				jump = id
			end
		end
	end
	if scope == "focus" then
		return focus(s, ids, folds, words ~= nil), jump
	elseif opts.view == "list" then
		return flat(s, ids), jump
	end
	return tree(s, ids, scope, folds, words ~= nil), jump
end

return M
