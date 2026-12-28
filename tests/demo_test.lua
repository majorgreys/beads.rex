package.path = "lua/?.lua;lua/?/init.lua;tests/?.lua;" .. package.path
local F = require("fake_rex")
F.install()
local demo = require("beads.demo")
local issue = require("beads.issue")

local DEMO = "yt.lotus.beads.demo"

local function eq(got, want, what)
	if got ~= want then
		error((what or "") .. ": got " .. tostring(got) .. ", want " .. tostring(want), 2)
	end
end

-- What the demo's bd prints for a command line, decoded.
local function ask(project, line)
	local args = {}
	for word in line:gmatch("%S+") do
		args[#args + 1] = word
	end
	local code, stdout, stderr = project:answer(args)
	local data = stdout ~= "" and assert(rex.json.decode(stdout), "not JSON: " .. stdout) or nil
	return data, code, stderr
end

local function ids(rows)
	local out = {}
	for i, row in ipairs(rows) do
		out[i] = row.id
	end
	return table.concat(out, " ")
end

local function by_id(rows, id)
	for _, row in ipairs(rows) do
		if row.id == id then
			return row
		end
	end
end

local tests = {}

function tests.test_reads_have_bd_shapes()
	local project = demo.new()
	eq(type(ask(project, "version --readonly --json").version), "string")
	local context = ask(project, "context --readonly --json")
	eq(type(context.beads_dir), "string")
	eq(type(context.project_id), "string")
	local statuses = ask(project, "statuses --readonly --json")
	eq(statuses.built_in_statuses[1].name, "open")
	eq(statuses.built_in_statuses[1].category, "active")
	eq(type(statuses.custom_statuses[1].name), "string")
	local types = ask(project, "types --readonly --json")
	eq(types.core_types[1].name, "task")

	local open = ask(project, "list --limit 0 --readonly --json")
	local all = ask(project, "list --all --limit 0 --readonly --json")
	assert(#open >= 12, "enough rows to scroll")
	assert(#all > #open, "closed issues come with --all")
	local seen = {}
	for _, row in ipairs(all) do
		local one = assert(issue.normalise(row), "a row the viewer takes")
		assert(not seen[one.id], one.id .. " twice")
		seen[one.id] = one
		assert(one.id:find("^" .. demo.PREFIX), one.id)
		assert(one.title ~= "", one.id)
		assert(one.priority >= 0 and one.priority <= 4, one.id)
		assert(row.created_at:find("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$"), row.created_at)
		eq(row.labels == nil or #row.labels > 0, true, "bd leaves empty fields out")
		eq(type(row.dependency_count), "number")
	end
	for _, row in ipairs(open) do
		assert(row.status ~= "closed", row.id)
	end
	-- Parents, as bd gives them: twice.
	local child
	for _, row in ipairs(all) do
		child = child or (row.parent and row)
	end
	assert(child, "the project has a tree")
	assert(seen[child.parent], "a parent that is listed")
	local edge
	for _, dep in ipairs(child.dependencies) do
		edge = edge or (dep.type == "parent-child" and dep)
	end
	eq(edge.depends_on_id, child.parent)
	eq(edge.issue_id, child.id)

	-- Ready and blocked agree with the dependencies.
	local ready = ask(project, "ready --limit 0 --readonly --json")
	local blocked = ask(project, "blocked --readonly --json")
	assert(#ready > 0 and #blocked > 0)
	for _, row in ipairs(blocked) do
		eq(row.blocked_by_count, #row.blocked_by)
		assert(not by_id(ready, row.id), row.id .. " is blocked and ready")
		for _, blocker in ipairs(row.blocked_by) do
			assert(seen[blocker].status ~= "closed", blocker .. " is closed and blocks")
		end
	end
	for _, row in ipairs(ready) do
		eq(row.status, "open", row.id)
	end

	-- show: one row in a list, with the long text and the comments.
	local long
	for _, row in ipairs(all) do
		local shown = ask(project, "show " .. row.id .. " --include-comments --readonly --json")
		eq(#shown, 1)
		eq(shown[1].id, row.id)
		local detail = assert(issue.detail(shown[1]))
		eq(#detail.comments, row.comment_count, row.id .. ": the comments that the list counts")
		long = long or (detail.design and detail.acceptance and detail.notes and #detail.comments > 0)
	end
	assert(long, "one issue has every long section")
	local _, code, stderr = ask(project, "show light-nope --include-comments --readonly --json")
	eq(code, 1)
	assert(stderr:find("^Error: "), stderr)
	_, code = ask(project, "sql --json")
	eq(code, 1, "a command the viewer never sends")
	-- No two projects share a row: a write in one is not seen in the other.
	local other = demo.new()
	ask(project, "update " .. ready[1].id .. " -p 0 --json")
	eq(by_id(ask(other, "list --limit 0 --readonly --json"), ready[1].id).priority, ready[1].priority)
end

function tests.test_writes()
	local project = demo.new()
	local function row(id)
		return by_id(ask(project, "list --all --limit 0 --readonly --json"), id)
	end
	local ready = ask(project, "ready --limit 0 --readonly --json")
	local free
	for _, one in ipairs(ready) do
		free = free or (not one.assignee and one.id ~= demo.REFUSES and one.id)
	end
	-- claim
	local made, code = ask(project, "update " .. free .. " --claim --json")
	eq(code, 0)
	eq(made[1].id, free)
	eq(made[1].status, "in_progress")
	eq(made[1].assignee, demo.ACTOR)
	eq(row(free).assignee, demo.ACTOR)
	local _, again, stderr = ask(project, "update " .. free .. " --claim --json")
	eq(again, 0, "bd lets you claim what is yours")
	-- Someone else's.
	local taken
	for _, one in ipairs(ask(project, "list --limit 0 --readonly --json")) do
		taken = taken or (one.assignee and one.assignee ~= demo.ACTOR and one.id)
	end
	_, code, stderr = ask(project, "update " .. taken .. " --claim --json")
	eq(code, 1)
	assert(stderr:find("already claimed", 1, true), stderr)
	-- status, guarded by the one on screen
	made, code = ask(project, "update " .. free .. " --status open --if-status in_progress --json")
	eq(code, 0)
	eq(made[1].status, "open")
	_, code = ask(project, "update " .. free .. " --status blocked --if-status in_progress --json")
	eq(code, 13, "bd's exit code for a stale guard")
	eq(row(free).status, "open")
	-- priority
	made = ask(project, "update " .. free .. " -p 0 --json")
	eq(made[1].priority, 0)
	-- close with a reason, and reopen
	made, code = ask(project, "close " .. free .. " --reason=done --json")
	eq(code, 0)
	eq(made[1].status, "closed")
	eq(made[1].close_reason, "done")
	assert(made[1].closed_at)
	assert(not by_id(ask(project, "list --limit 0 --readonly --json"), free), "a closed issue leaves the open list")
	made = ask(project, "reopen " .. free .. " --json")
	eq(made[1].status, "open")
	eq(made[1].close_reason, nil)
	local nothing
	nothing, code, stderr = ask(project, "reopen " .. free .. " --json")
	eq(nothing, nil, "bd prints nothing for an issue that is open")
	eq(code, 0)
	assert(stderr:find("%S"))
	-- The one write that never works.
	eq(row(demo.REFUSES).status, "open")
	_, code, stderr = ask(project, "close " .. demo.REFUSES .. " --json")
	eq(code, 1)
	assert(stderr:find("^Error: "), stderr)
	eq(row(demo.REFUSES).status, "open")
	-- create: one argv element is the title, whatever is in it
	local count = #ask(project, "list --all --limit 0 --readonly --json")
	code, made = project:answer({ "create", "Paint the gallery rail; twice", "-t", "task", "-p", "1", "--json" })
	eq(code, 0)
	made = rex.json.decode(made)
	assert(issue.valid_id(made.id), tostring(made.id))
	eq(made.title, "Paint the gallery rail; twice")
	eq(made.issue_type, "task")
	eq(made.priority, 1)
	eq(made.status, "open")
	eq(#ask(project, "list --all --limit 0 --readonly --json"), count + 1)
	local parent = demo.REFUSES
	code, made = project:answer({ "create", "--title=-dash", "-t", "bug", "-p", "2", "--parent", parent, "--json" })
	made = rex.json.decode(made)
	eq(made.title, "-dash")
	eq(row(made.id).parent, parent)
	assert(made.id:find(parent .. ".", 1, true) == 1, "a child's id starts with its parent's: " .. made.id)
	_, code = ask(project, "create --json")
	eq(code, 1)
	_, code = ask(project, "update light-nope -p 1 --json")
	eq(code, 1)
end

-- The demo block: the real app on the demo's runner, with its delays.
local types

-- On Open, unless the test is about the scope: `options` are then the block's.
local function open(options)
	F.install()
	types = {}
	rex.settings = { default_project = "elsewhere", projects = { elsewhere = { dir = "/work" } }, scope = "all" }
	rex.block_type = function(spec)
		types[spec.name] = spec
	end
	for name in pairs(package.loaded) do
		if name:find("^beads") then
			package.loaded[name] = nil
		end
	end
	-- The demo must never reach the helper or start a process.
	package.loaded["beads.helper"] = setmetatable({ set_bd = function() end }, {
		__index = function(_, name)
			error("the demo called helper." .. name)
		end,
	})
	F.exec.script = function(argv)
		error("the demo ran " .. table.concat(argv, " "))
	end
	require("beads.block")
	local block = F.block("d1")
	block.state, block.cache, block.focused = {}, {}, true
	block.options = options or { mode = "popup", scope = "open" }
	block.events = {}
	function block:emit(name, payload)
		self.events[#self.events + 1] = name .. " " .. tostring(payload.id) .. " " .. tostring(payload.ok)
	end
	function block:copy() end
	function block:close() end
	types[DEMO].create(block)
	return block, types[DEMO]
end

local function wait(seconds)
	for _ = 1, seconds * 20 do
		F.advance(0.05)
		F.fire()
	end
end

local function screen(block, demo_type, width, height)
	local grid = F.grid(width or 104, height or 30)
	demo_type.draw(block, grid)
	return F.dump(grid)
end

local function toast(block)
	local said = block.cache.app.cache.toast
	return said and said.text, said
end

function tests.test_demo_answers_late()
	local block, demo_type = open({ mode = "popup" })
	local app = block.cache.app
	F.fire()
	assert(not app.cache.loaded)
	assert(screen(block, demo_type):find("Reading beads", 1, true), "it says so while it waits")
	wait(0.25)
	assert(not app.cache.context and not app.cache.bd_version, "nothing answers before 0.3 s")
	-- list, then ready and blocked: three answers of at most 1.2 s.
	wait(3.4)
	assert(app.cache.loaded, "and everything has within 3.6 s")
	local shown = screen(block, demo_type)
	assert(shown:find(demo.NAME, 1, true), "the demo's own project, whatever the settings say:\n" .. shown)
	eq(block.state.project.name, demo.NAME)
	eq(block.state.scope, "focus", "and its own settings")
	eq(app.cache.slow, nil)
end

function tests.test_demo_runs_full_flow()
	local block, demo_type = open()
	local app = block.cache.app
	wait(4)
	assert(app.cache.loaded)
	local methods = demo_type.methods
	local function key(name)
		return demo_type.key(block, { key = name, text = #name == 1 and name or nil })
	end
	local function type_in(value)
		for char in value:gmatch(".") do
			demo_type.key(block, { key = char == " " and "space" or char, text = char })
		end
	end

	-- Claim: the row is marked while bd has it, then the toast names it.
	local free
	for _, row in ipairs(app.cache.rows) do
		local one = row.issue
		free = free or (row.selectable and one and not one.assignee and app.cache.store.ready[one.id] and one.id)
	end
	eq(methods.select.run(block, { id = free }), true)
	eq(key("a"), true)
	eq(app.cache.pending[free], "claim")
	eq(toast(block), nil, "nothing is said before the demo answers")
	wait(1.25)
	eq(app.cache.pending[free], nil)
	eq(toast(block), "claimed " .. free)
	eq(app:target(free).assignee, demo.ACTOR)
	eq(block.events[#block.events], "wrote " .. free .. " true")

	-- Close the one that always fails: bd's words stay in the footer, in red, and the issue stays open.
	wait(5)
	eq(methods.select.run(block, { id = demo.REFUSES }), true)
	key("x")
	eq(app:overlay().kind, "prompt")
	type_in("all done")
	key("enter")
	eq(app:overlay(), nil)
	wait(1.25)
	local said, how = toast(block)
	assert(said and said:find(demo.REFUSES, 1, true), tostring(said))
	eq(how.error, true)
	eq(how.sticky, true)
	wait(6)
	eq(toast(block), said, "it stays until a key")
	eq(app:target(demo.REFUSES).status, "open")
	eq(block.events[#block.events], "wrote " .. demo.REFUSES .. " false")
	assert(screen(block, demo_type):find(said, 1, true), "and it is on the screen")

	-- Create: the form, Enter, and the new issue is selected.
	local rows = #app.cache.rows
	eq(app:overlay().field.text, "all done", "the rejected reason is back")
	key("esc")
	key("n")
	eq(toast(block), nil, "the key took the message away")
	eq(app:overlay().kind, "create")
	type_in("Paint the gallery rail")
	key("enter")
	wait(1.25)
	local made = block.state.cursor
	eq(toast(block), "created " .. made)
	eq(app:target(made).title, "Paint the gallery rail")
	wait(5)
	eq(#app.cache.rows, rows + 1, "and the next list has it")
	eq(block.state.cursor, made)
	assert(screen(block, demo_type):find("Paint the gallery rail", 1, true))

	-- The demo is closed like any block, and a new one starts from the beginning.
	demo_type.close(block)
	local again = open()
	wait(4)
	eq(again.cache.app:target(made), nil)
	eq(again.cache.app:target(free).assignee, nil)
end

function tests.test_demo_focus_sections()
	local block, demo_type = open({ mode = "popup", scope = "focus" })
	local app = block.cache.app
	wait(4)
	assert(app.cache.loaded)
	local under, seen, issues, key = {}, {}, 0, nil
	for _, row in ipairs(app.cache.rows) do
		if row.kind == "section" then
			key = row.key
			under[#under + 1] = key .. " " .. row.count .. ":"
		else
			assert(not seen[row.key], row.key .. " twice")
			seen[row.key], issues = true, issues + 1
			under[#under] = under[#under] .. " " .. row.key
		end
	end
	eq(issues, 12)
	local function has_all(line, head, ...)
		eq(line:sub(1, #head), head)
		for _, id in ipairs({ ... }) do
			assert((line .. " "):find(" " .. id .. " ", 1, true), id .. " is not in " .. line)
		end
	end
	eq(#under, 5)
	has_all(under[1], "#needs_you 1:", "light-q5")
	has_all(under[2], "#in_progress 1:", "light-k3.2")
	has_all(under[3], "#ready_to_assign 4:", "light-t7.1", "light-t7.2", "light-z1", "light-d4")
	has_all(under[4], "#blocked 2:", "light-k3.3", "light-k3.4")
	has_all(under[5], "#other_open 4:", "light-k3", "light-t7", "light-b2", "light-m9")
	local shown = screen(block, demo_type)
	assert(shown:find("4 assignable", 1, true), shown)
end

local names = {}
for name in pairs(tests) do
	names[#names + 1] = name
end
table.sort(names)
for _, name in ipairs(names) do
	F.install()
	local ok, err = pcall(tests[name])
	if not ok then
		error(name .. ": " .. tostring(err), 0)
	end
end
print("demo ok")
