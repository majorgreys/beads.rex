-- One bd row, checked and made safe to draw. Every string that comes from bd is cleaned here, once.

local text = require("beads.text")

local M = {}

-- Also what keeps an ID from being read as an option once it is in an argv.
function M.valid_id(id)
	return type(id) == "string" and id:match("^[%w][%w._-]*$") ~= nil
end

-- One line, and long text. nil for what is not a string or has nothing left.
local function line(value)
	if type(value) == "string" then
		local cleaned = text.clean_line(value)
		return cleaned ~= "" and cleaned or nil
	end
end

local function long(value)
	if type(value) == "string" then
		local cleaned = text.clean((value:gsub("\r\n", "\n")))
		return cleaned ~= "" and cleaned or nil
	end
end

M.line = line

local function list(value)
	return type(value) == "table" and value or {}
end

local function integer(value, default)
	return type(value) == "number" and math.floor(value) or default
end

-- `list` rows hold edges ({issue_id, depends_on_id, type}); `show` rows hold the issues depended on, each with a
-- dependency_type.
local function edges(row)
	local deps = {}
	for _, dep in ipairs(list(row.dependencies)) do
		if type(dep) == "table" and (dep.issue_id == nil or dep.issue_id == row.id) then
			local id = dep.depends_on_id or dep.id
			local kind = line(dep.type or dep.dependency_type)
			if M.valid_id(id) and kind then
				deps[#deps + 1] = { id = id, type = kind }
			end
		end
	end
	return deps
end

local function parent_of(row, deps)
	local parent = row.parent
	if not M.valid_id(parent) then
		parent = nil
		for _, dep in ipairs(deps) do
			if dep.type == "parent-child" then
				parent = dep.id
				break
			end
		end
	end
	return parent ~= row.id and parent or nil
end

-- title, description, status and type are always strings; the other strings are nil when bd left them out.
function M.normalise(row)
	if type(row) ~= "table" then
		return nil, "not an issue"
	end
	if not M.valid_id(row.id) then
		return nil, "no valid id"
	end
	local labels = {}
	for _, label in ipairs(list(row.labels)) do
		labels[#labels + 1] = line(label)
	end
	local deps = edges(row)
	return {
		id = row.id,
		title = line(row.title) or "",
		description = long(row.description) or "",
		status = line(row.status) or "open",
		priority = integer(row.priority, 2),
		type = line(row.issue_type) or "task",
		owner = line(row.owner),
		assignee = line(row.assignee),
		labels = labels,
		parent = parent_of(row, deps),
		deps = deps,
		comment_count = integer(row.comment_count, 0),
		created_at = line(row.created_at),
		updated_at = line(row.updated_at),
		close_reason = long(row.close_reason),
		design = long(row.design),
		acceptance = long(row.acceptance_criteria),
		notes = long(row.notes),
	}
end

-- What only `show` carries, from its one row, with the issue as that row has it.
function M.detail(row)
	local issue, why = M.normalise(row)
	if not issue then
		return nil, why
	end
	local comments = {}
	for _, comment in ipairs(list(row.comments)) do
		if type(comment) == "table" then
			comments[#comments + 1] = {
				author = line(comment.author),
				text = long(comment.text) or "",
				created_at = line(comment.created_at),
			}
		end
	end
	return {
		issue = issue,
		design = issue.design,
		acceptance = issue.acceptance,
		notes = issue.notes,
		close_reason = issue.close_reason,
		comments = comments,
		comment_count = issue.comment_count,
		updated_at = issue.updated_at,
		revision = line(row.revision),
	}
end

return M
