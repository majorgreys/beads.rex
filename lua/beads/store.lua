-- The snapshot: the issues of the last `list`, what bd calls ready and blocked, the indexes built from them, and the
-- `show` replies kept by ID. Nothing here is changed to suit a view.

local issue = require("beads.issue")

local M = {}

function M.new()
	return {
		by_id = {},
		order = {},
		children = {},
		dependents = {},
		ready = {},
		blocked_by = {},
		statuses = {},
		types = {},
		categories = {},
		shows = {},
	}
end

local function add(index, key, value)
	index[key] = index[key] or {}
	table.insert(index[key], value)
end

-- children[id] and dependents[id], in bd's order.
local function reindex(s)
	s.children, s.dependents = {}, {}
	for _, id in ipairs(s.order) do
		local one = s.by_id[id]
		if one.parent then
			add(s.children, one.parent, id)
		end
		for _, dep in ipairs(one.deps) do
			add(s.dependents, dep.id, { id = id, type = dep.type })
		end
	end
end

function M.load_list(s, rows)
	s.by_id, s.order = {}, {}
	for _, row in ipairs(rows) do
		local one = issue.normalise(row)
		if one and not s.by_id[one.id] then
			s.by_id[one.id] = one
			s.order[#s.order + 1] = one.id
		end
	end
	-- A list says nothing about an issue it does not hold, so what `show` said about one may be old by now.
	for id, detail in pairs(s.shows) do
		if not s.by_id[id] then
			detail.stale = true
		end
	end
	reindex(s)
end

-- One row after a write. A write's reply leaves out the parent, the dependencies and the comment count, so those
-- are kept from the row before it.
function M.patch(s, new)
	local one = {}
	for key, value in pairs(new) do
		one[key] = value
	end
	local old = s.by_id[one.id]
	if old then
		one.parent = one.parent or old.parent
		one.deps = #one.deps > 0 and one.deps or old.deps
		one.comment_count = one.comment_count > 0 and one.comment_count or old.comment_count
	else
		s.order[#s.order + 1] = one.id
	end
	s.by_id[one.id] = one
	reindex(s)
end

function M.set_ready(s, rows)
	s.ready = {}
	for _, row in ipairs(rows) do
		if issue.valid_id(row.id) then
			s.ready[row.id] = true
		end
	end
end

function M.set_blocked(s, rows)
	s.blocked_by = {}
	for _, row in ipairs(rows) do
		if issue.valid_id(row.id) then
			local by = {}
			for _, id in ipairs(row.blocked_by or {}) do
				if issue.valid_id(id) then
					by[#by + 1] = id
				end
			end
			s.blocked_by[row.id] = by
		end
	end
end

-- Statuses

-- A status with one of these names is its own category.
local OWN = { open = true, in_progress = true, blocked = true, deferred = true, closed = true }
-- bd's categories, for the rest. `unspecified` and anything newer count as open.
local CATEGORY = { active = "open", wip = "in_progress", done = "closed", frozen = "deferred" }

-- The reply of `bd statuses`: built-in statuses first, then the project's own.
function M.set_statuses(s, reply)
	s.statuses, s.categories = {}, {}
	for _, key in ipairs({ "built_in_statuses", "custom_statuses" }) do
		for _, row in ipairs(reply[key] or {}) do
			local name = issue.line(row.name)
			if name then
				local category = OWN[name] and name or CATEGORY[row.category] or "open"
				s.categories[name] = category
				s.statuses[#s.statuses + 1] = {
					name = name,
					category = category,
					icon = issue.line(row.icon),
					description = issue.line(row.description),
				}
			end
		end
	end
end

-- The reply of `bd types`. Custom types come as bare names; system types (gate, message) are not for people.
function M.set_types(s, reply)
	s.types = {}
	for _, key in ipairs({ "core_types", "custom_types" }) do
		for _, row in ipairs(reply[key] or {}) do
			if type(row) ~= "table" then
				row = { name = row }
			end
			local name = issue.line(row.name)
			if name then
				s.types[#s.types + 1] = { name = name, description = issue.line(row.description) }
			end
		end
	end
end

function M.category(s, status)
	return s.categories[status] or OWN[status] and status or "open"
end

-- Show replies

function M.put_show(s, id, row)
	local detail, why = issue.detail(row)
	if not detail then
		return nil, why
	end
	-- bd takes an unknown ID as the start of another one.
	if detail.issue.id ~= id then
		return nil, "another issue's detail"
	end
	s.shows[id] = detail
	return true
end

-- The cached detail, stale or not, and whether it is fresh: as new as the list row or, with no list row, fetched
-- since the last list was loaded.
function M.get_show(s, id)
	local detail = s.shows[id]
	if not detail then
		return nil, false
	end
	local row = s.by_id[id]
	if not row then
		return detail, not detail.stale
	end
	return detail, row.updated_at == detail.updated_at and row.comment_count == detail.comment_count
end

-- Reading

-- The list row, else the one `show` gave for an issue that the list does not hold.
local function known(s, id)
	return s.by_id[id] or s.shows[id] and s.shows[id].issue
end

local RELATED = { related = true, ["relates-to"] = true }

function M.relations(s, id)
	local out = { part_of = {}, subtasks = {}, blockers = {}, unblocks = {}, related = {}, discovered_from = {} }
	local seen = {}
	local function relate(name, other)
		local key = name .. " " .. other
		if not seen[key] then
			seen[key] = true
			table.insert(out[name], { id = other, issue = known(s, other) })
		end
	end
	local one = known(s, id)
	if one then
		if one.parent then
			relate("part_of", one.parent)
		end
		for _, dep in ipairs(one.deps) do
			if dep.type == "blocks" then
				relate("blockers", dep.id)
			elseif dep.type == "discovered-from" then
				relate("discovered_from", dep.id)
			elseif RELATED[dep.type] then
				relate("related", dep.id)
			end
		end
	end
	-- bd's blocked set can name a blocker that no `blocks` edge here does, such as one a parent brings.
	for _, other in ipairs(s.blocked_by[id] or {}) do
		relate("blockers", other)
	end
	for _, child in ipairs(s.children[id] or {}) do
		relate("subtasks", child)
	end
	for _, dependent in ipairs(s.dependents[id] or {}) do
		if dependent.type == "blocks" then
			relate("unblocks", dependent.id)
		elseif RELATED[dependent.type] then
			relate("related", dependent.id)
		end
	end
	return out
end

-- What the issue still waits on: bd's blocked set first, then its `blocks` edges to issues here that are neither
-- closed nor pinned (bd lets a pinned issue hold nothing up), each ID once. An ID that the snapshot does not hold
-- counts only when bd names it. A closed issue waits on nothing.
function M.open_blockers(s, id)
	local out, seen = {}, {}
	local one = s.by_id[id]
	if one and M.category(s, one.status) == "closed" then
		return out
	end
	local function add_once(other)
		if not seen[other] then
			seen[other] = true
			out[#out + 1] = other
		end
	end
	for _, other in ipairs(s.blocked_by[id] or {}) do
		add_once(other)
	end
	for _, dep in ipairs(one and one.deps or {}) do
		local other = s.by_id[dep.id]
		if dep.type == "blocks" and other and other.status ~= "pinned" and M.category(s, other.status) ~= "closed" then
			add_once(dep.id)
		end
	end
	return out
end

-- How deep a chain of blockers is followed.
local CHAIN_DEPTH = 10

-- blocker_chain(s, id) -> chain, stop. What the issue waits on, and what that waits on in turn: entries
-- { id, depth, issue } from depth 1, without the start; `issue` is nil for an ID that the snapshot does not hold.
-- While an issue has one open blocker the chain goes one deeper. `stop` says why it ended before an issue that
-- waits on nothing: "fork" (more than one open blocker: all are listed, one level deeper, and none is followed),
-- "repeat" (the next one is the start or already listed) or "depth".
function M.blocker_chain(s, id)
	local chain, seen = {}, { [id] = true }
	local function add_entry(other, depth)
		seen[other] = true
		chain[#chain + 1] = { id = other, depth = depth, issue = known(s, other) }
	end
	local at, depth = id, 0
	while true do
		local blockers = M.open_blockers(s, at)
		if #blockers == 0 then
			return chain, nil
		elseif depth == CHAIN_DEPTH then
			return chain, "depth"
		elseif #blockers > 1 then
			for _, other in ipairs(blockers) do
				if not seen[other] then
					add_entry(other, depth + 1)
				end
			end
			return chain, "fork"
		elseif seen[blockers[1]] then
			return chain, "repeat"
		end
		at, depth = blockers[1], depth + 1
		add_entry(at, depth)
	end
end

-- Parent IDs, nearest first. Stops at an ID already seen, so a cycle ends.
function M.ancestors(s, id)
	local found, seen = {}, { [id] = true }
	local one = known(s, id)
	while one and one.parent and not seen[one.parent] do
		seen[one.parent] = true
		found[#found + 1] = one.parent
		one = known(s, one.parent)
	end
	return found
end

function M.prefix(s)
	return s.order[1] and s.order[1]:match("^(.*%-)")
end

-- `open` is everything that is not closed. A closed issue is neither ready nor blocked.
function M.counts(s)
	local counts = { in_progress = 0, ready = 0, blocked = 0, open = 0, closed = 0 }
	local function count(name)
		counts[name] = counts[name] + 1
	end
	for _, id in ipairs(s.order) do
		local category = M.category(s, s.by_id[id].status)
		if category == "closed" then
			count("closed")
		else
			count("open")
			if category == "in_progress" then
				count("in_progress")
			end
			if s.ready[id] then
				count("ready")
			end
			if s.blocked_by[id] or category == "blocked" then
				count("blocked")
			end
		end
	end
	return counts
end

return M
