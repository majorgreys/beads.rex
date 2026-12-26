-- Stands in for bd in the demo block: an invented project in memory, the restoration of a lighthouse. It answers
-- the commands that bd.lua sends with what bd 1.4 prints for them, late, as bd does, and it refuses one write every
-- time. It never reaches a real project, and every block that opens gets a new one.

local M = {}

M.NAME = "lighthouse" -- the project, as the header names it
M.DIR = "/" -- a folder that is there on every machine: nothing is read from it or run in it
M.PREFIX = "light-"
M.ACTOR = "you" -- who claims
M.REFUSES = "light-z1" -- closing this issue always fails

-- Seconds until an answer, one after the other.
local DELAYS = { 0.3, 0.7, 0.45, 1.2, 0.55, 0.9, 0.35, 1.0 }

local STATUSES = {
	built_in_statuses = {
		{ name = "open", category = "active", description = "Available to work (default)" },
		{ name = "in_progress", category = "wip", description = "Actively being worked on" },
		{ name = "blocked", category = "wip", description = "Blocked by a dependency" },
		{ name = "deferred", category = "frozen", description = "Deliberately put on ice for later" },
		{ name = "closed", category = "done", description = "Completed" },
	},
	custom_statuses = { { name = "review", category = "active" } },
	schema_version = 1,
}

local TYPES = {
	core_types = {
		{ name = "task", description = "General work item (default)" },
		{ name = "bug", description = "Bug report or defect" },
		{ name = "feature", description = "New feature or enhancement" },
		{ name = "chore", description = "Maintenance or housekeeping" },
		{ name = "epic", description = "Large body of work spanning multiple issues" },
	},
	custom_types = { "inspection" },
	schema_version = 1,
}

local LENS = {
	description = table.concat({
		"The old lens has a crack through two prisms and scatters the beam.",
		"",
		"## What to order",
		"",
		"- a **fourth-order** lens, 500 mm across",
		"- brass frame, to fit the 1911 pedestal",
		"- crated for the boat: there is no road",
		"",
		"Quotes are in `quotes/lens.md`. Ask for delivery before the autumn gales.",
	}, "\n"),
	design = "Keep the pedestal. The new frame bolts to the four holes of the old one, so nothing is drilled.",
	acceptance_criteria = "- the lens is on the island, uncrated and whole\n- the invoice matches the quote",
	notes = "The supplier wants the pedestal's bolt circle measured again: 412 mm by the survey.",
	comments = {
		{ author = "mara", text = "Two quotes are in. The second maker can deliver in six weeks.", days = 3 },
		{ author = "jo", text = "Six weeks is before the gales. Take that one.", days = 2 },
	},
}

-- The issues of a new project: id, title, type, status, priority, days since it was made, and the rest by name.
local function seed()
	return {
		{ "light-k3", "Relight the lamp", "epic", "open", 1, 30, labels = { "lamp" } },
		{
			"light-k3.1",
			"Survey the lamp room",
			"task",
			"closed",
			2,
			29,
			parent = "light-k3",
			assignee = "mara",
			close_reason = "Survey filed with the harbour office",
			description = "Measure the pedestal, the gallery door and the stair, so the lens can be got up there.",
		},
		{
			"light-k3.2",
			"Order the replacement lens",
			"task",
			"in_progress",
			1,
			28,
			parent = "light-k3",
			assignee = "mara",
			labels = { "lamp", "supplier" },
			blocked_by = { "light-k3.1" },
			description = LENS.description,
			design = LENS.design,
			acceptance_criteria = LENS.acceptance_criteria,
			notes = LENS.notes,
			comments = LENS.comments,
		},
		{
			"light-k3.3",
			"Fit the lens",
			"task",
			"open",
			1,
			28,
			parent = "light-k3",
			labels = { "lamp" },
			blocked_by = { "light-k3.2" },
			description = "Two people and the block and tackle. Not in a wind above force 4.",
		},
		{
			"light-k3.4",
			"Test the beam at night",
			"task",
			"open",
			2,
			28,
			parent = "light-k3",
			blocked_by = { "light-k3.3" },
			description = "From the harbour wall and from the boat, 5 miles out.",
		},
		{ "light-t7", "Make the tower safe for visitors", "epic", "open", 2, 21 },
		{
			"light-t7.1",
			"Handrail is loose on the third landing",
			"bug",
			"open",
			0,
			6,
			parent = "light-t7",
			labels = { "safety" },
			description = "Two of the wall fixings have pulled out. Nobody goes up until this is done.",
		},
		{ "light-t7.2", "Repaint the gallery rail", "task", "open", 3, 20, parent = "light-t7", labels = { "paint" } },
		{
			"light-t7.3",
			"Replace the cracked pane in the lantern",
			"task",
			"closed",
			2,
			20,
			parent = "light-t7",
			assignee = "jo",
			close_reason = "Glazed and sealed",
		},
		{
			"light-b2",
			"Fog signal sounds twice",
			"bug",
			"open",
			2,
			9,
			assignee = "jo",
			description = "Since the timer was changed it gives two blasts a minute, not one.",
			comments = { { author = "jo", text = "The cam has two lobes. The spare has one.", days = 1 } },
		},
		{
			"light-q5",
			"Visitor log at the door",
			"feature",
			"review",
			2,
			12,
			assignee = "jo",
			labels = { "human" },
			description = "A book and a pencil on a string, and a sign that asks for names.",
		},
		{
			"light-z1",
			"Sign off the harbour inspection",
			"inspection",
			"open",
			2,
			5,
			description = "The demo refuses to close this one, every time: this is how a refusal by bd looks.",
		},
		{ "light-d4", "Write the keeper's handbook", "task", "open", 3, 15, labels = { "docs" } },
		{ "light-m9", "Clear the gutters of the keeper's house", "chore", "deferred", 4, 40 },
		{ "light-c8", "Sell the old lens", "task", "closed", 3, 26, close_reason = "The museum took it" },
	}
end

local function stamp(seconds)
	return os.date("!%Y-%m-%dT%H:%M:%SZ", seconds)
end

local Project = {}
Project.__index = Project

function M.new()
	local now = os.time()
	local project = setmetatable({ issues = {}, by_id = {}, made = 0, requests = 0, printed = {} }, Project)
	for _, row in ipairs(seed()) do
		local days = row[6]
		local one = {
			id = row[1],
			title = row[2],
			issue_type = row[3],
			status = row[4],
			priority = row[5],
			created_at = stamp(now - days * 86400),
			updated_at = stamp(now - math.floor(days / 3) * 86400 - 3600),
			created_by = "mara",
			blocked_by = {},
			comments = {},
		}
		for name, value in pairs(row) do
			if type(name) == "string" then
				one[name] = value
			end
		end
		if one.status == "closed" then
			one.closed_at = one.updated_at
		end
		local comments = {}
		for i, comment in ipairs(one.comments) do
			comments[i] = {
				id = ("00000000-0000-0000-0000-%012d"):format(#project.issues * 10 + i),
				issue_id = one.id,
				author = comment.author,
				text = comment.text,
				created_at = stamp(now - comment.days * 86400),
			}
		end
		one.comments = comments
		project.issues[#project.issues + 1] = one
		project.by_id[one.id] = one
	end
	return project
end

-- What bd prints

local function list(rows)
	-- An empty Lua table is no list to a JSON encoder.
	return #rows == 0 and "[]" or rex.json.encode(rows)
end

local function fail(message, code)
	return code or 1, "", "Error: " .. message .. "\n"
end

-- What every command gives of an issue. bd leaves an empty field out.
local function base(one)
	return {
		id = one.id,
		title = one.title,
		description = one.description,
		status = one.status,
		priority = one.priority,
		issue_type = one.issue_type,
		assignee = one.assignee,
		created_at = one.created_at,
		created_by = one.created_by,
		updated_at = one.updated_at,
		closed_at = one.closed_at,
		close_reason = one.close_reason,
		labels = one.labels and #one.labels > 0 and one.labels or nil,
	}
end

-- A row of `list`: the parent is there twice, and the counts leave it out.
function Project:row(one)
	local row = base(one)
	local edges, dependents = {}, 0
	local function edge(on, kind)
		edges[#edges + 1] = {
			issue_id = one.id,
			depends_on_id = on,
			type = kind,
			created_at = one.created_at,
			created_by = one.created_by,
			metadata = "{}",
		}
	end
	for _, on in ipairs(one.blocked_by) do
		edge(on, "blocks")
	end
	if one.parent then
		edge(one.parent, "parent-child")
	end
	for _, other in ipairs(self.issues) do
		for _, on in ipairs(other.blocked_by) do
			dependents = dependents + (on == one.id and 1 or 0)
		end
	end
	row.dependencies = #edges > 0 and edges or nil
	row.parent = one.parent
	row.dependency_count, row.dependent_count, row.comment_count = #one.blocked_by, dependents, #one.comments
	return row
end

-- The one row of `show`: the issues depended on, the long text and the comments.
function Project:shown(one)
	local row = self:row(one)
	local on = {}
	local function summary(id, kind)
		local other = self.by_id[id]
		if other then
			local short = base(other)
			short.dependency_type = kind
			on[#on + 1] = short
		end
	end
	for _, id in ipairs(one.blocked_by) do
		summary(id, "blocks")
	end
	if one.parent then
		summary(one.parent, "parent-child")
	end
	row.dependencies = #on > 0 and on or nil
	row.dependency_count = #on
	row.design, row.acceptance_criteria, row.notes = one.design, one.acceptance_criteria, one.notes
	row.comments = #one.comments > 0 and one.comments or nil
	row.revision = one.updated_at
	return row
end

-- The open issues that block it.
function Project:blockers(one)
	local out = {}
	for _, id in ipairs(one.blocked_by) do
		local other = self.by_id[id]
		if other and other.status ~= "closed" then
			out[#out + 1] = id
		end
	end
	return out
end

local READS = {}

function READS.version()
	return rex.json.encode({ version = "1.4.1", branch = "demo" })
end

function READS.context()
	return rex.json.encode({
		beads_dir = "/demo/lighthouse/.beads",
		repo_root = "/demo/lighthouse",
		project_id = "demo-lighthouse",
		backend = "none: this is the demo",
	})
end

function READS.statuses()
	return rex.json.encode(STATUSES)
end

function READS.types()
	return rex.json.encode(TYPES)
end

function READS.list(self, args)
	local all, rows = false, {}
	for _, arg in ipairs(args) do
		all = all or arg == "--all"
	end
	for _, one in ipairs(self.issues) do
		if all or one.status ~= "closed" then
			rows[#rows + 1] = self:row(one)
		end
	end
	return list(rows)
end

function READS.ready(self)
	local rows = {}
	for _, one in ipairs(self.issues) do
		if one.status == "open" and #self:blockers(one) == 0 then
			rows[#rows + 1] = self:row(one)
		end
	end
	return list(rows)
end

function READS.blocked(self)
	local rows = {}
	for _, one in ipairs(self.issues) do
		local blockers = self:blockers(one)
		if one.status ~= "closed" and #blockers > 0 then
			local row = base(one)
			row.blocked_by, row.blocked_by_count = blockers, #blockers
			rows[#rows + 1] = row
		end
	end
	return list(rows)
end

function READS.show(self, args)
	local one = self.by_id[args[2]]
	if not one then
		return nil, ('no issue found matching "%s"'):format(tostring(args[2]))
	end
	return list({ self:shown(one) })
end

-- The value after a flag, or true for a flag that is there and takes none.
local function flag(args, name, takes_value)
	for i = 2, #args do
		if args[i] == name then
			if takes_value then
				return args[i + 1]
			end
			return true
		end
	end
end

local function touch(one)
	one.updated_at = stamp(os.time())
end

local WRITES = {}

function WRITES.update(self, one, args)
	local status, guard, priority =
		flag(args, "--status", true), flag(args, "--if-status", true), flag(args, "-p", true)
	if flag(args, "--claim") then
		if one.assignee and one.assignee ~= M.ACTOR then
			return fail(("%s is already claimed by %s"):format(one.id, one.assignee))
		end
		one.assignee, one.status = M.ACTOR, "in_progress"
	elseif status then
		if guard and guard ~= one.status then
			-- bd's exit code for a guard that no longer holds.
			return fail(("%s is %s, not %s"):format(one.id, one.status, guard), 13)
		end
		one.status = status
		one.closed_at = status == "closed" and stamp(os.time()) or nil
	elseif priority and tonumber(priority) then
		one.priority = tonumber(priority)
	else
		return fail("no fields to update")
	end
	touch(one)
	return 0, list({ base(one) }), ""
end

function WRITES.close(self, one, args)
	if one.id == M.REFUSES then
		return fail(("cannot close %s: the demo refuses this one every time"):format(one.id))
	elseif one.status == "closed" then
		return 0, "", ("%s is already closed\n"):format(one.id)
	end
	local reason
	for i = 3, #args do
		reason = reason or args[i]:match("^%-%-reason=(.*)$")
	end
	one.status, one.close_reason = "closed", reason or "Closed"
	one.closed_at = stamp(os.time())
	touch(one)
	return 0, list({ base(one) }), ""
end

function WRITES.reopen(self, one)
	if one.status ~= "closed" then
		-- bd says so, prints no JSON and exits 0.
		return 0, "", ("%s is already open\n"):format(one.id)
	end
	one.status, one.close_reason, one.closed_at = "open", nil, nil
	touch(one)
	return 0, list({ base(one) }), ""
end

local function create(self, args)
	local title = args[2]
	title = title and (title:match("^%-%-title=(.*)$") or title)
	if not title or title == "" or title:sub(1, 1) == "-" and args[2] == title then
		return fail("a title is required")
	end
	local parent = flag(args, "--parent", true)
	if parent and not self.by_id[parent] then
		return fail(('no issue found matching "%s"'):format(parent))
	end
	local id
	repeat
		self.made = self.made + 1
		id = parent and (parent .. "." .. self.made) or (M.PREFIX .. "n" .. self.made)
	until not self.by_id[id]
	local now = stamp(os.time())
	local one = {
		id = id,
		title = title,
		issue_type = flag(args, "-t", true) or "task",
		status = "open",
		priority = tonumber(flag(args, "-p", true)) or 2,
		parent = parent,
		created_at = now,
		updated_at = now,
		created_by = M.ACTOR,
		blocked_by = {},
		comments = {},
	}
	self.issues[#self.issues + 1] = one
	self.by_id[id] = one
	return 0, rex.json.encode(base(one)), ""
end

-- bd's exit code, stdout and stderr for an argv, without the binary's name.
function Project:answer(given)
	local args = {}
	for _, arg in ipairs(given) do
		if arg ~= "--readonly" and arg ~= "--json" then
			args[#args + 1] = tostring(arg)
		end
	end
	local command = args[1]
	if READS[command] then
		-- The same bytes for the same question until something is written: the app takes a list that has not
		-- changed by its bytes.
		local line = table.concat(args, "\n")
		if not self.printed[line] then
			local stdout, why = READS[command](self, args)
			if not stdout then
				return fail(why)
			end
			self.printed[line] = stdout
		end
		return 0, self.printed[line], ""
	end
	self.printed = {}
	if command == "create" then
		return create(self, args)
	elseif WRITES[command] then
		local one = self.by_id[args[2]]
		if not one then
			return fail(('no issue found matching "%s"'):format(tostring(args[2])))
		end
		return WRITES[command](self, one, args)
	end
	return fail(('unknown command "%s" for the demo'):format(tostring(command)))
end

-- A runner for bd.new, as helper.send is one: it answers in a later callback of the block, after 0.3 to 1.2 s.
function Project:runner(block)
	return function(req)
		self.requests = self.requests + 1
		local delay = DELAYS[(self.requests - 1) % #DELAYS + 1]
		block:after(delay, function(later)
			local code, stdout, stderr = self:answer(req.args)
			req.on_reply(later or block, { ok = true, code = code, stdout = stdout, stderr = stderr })
		end)
		return "d" .. self.requests
	end
end

return M
