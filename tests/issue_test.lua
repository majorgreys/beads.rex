package.path = "lua/?.lua;tests/?.lua;" .. package.path
local F = require("fake_rex")
F.install()
local issue = require("beads.issue")

local function eq(got, want, what)
	assert(got == want, (what or "") .. ": got " .. tostring(got) .. ", want " .. tostring(want))
end

local function fixture(name)
	local file = assert(io.open("tests/fixtures/" .. name .. ".json"))
	local value = assert(rex.json.decode(file:read("*a")))
	file:close()
	return value
end

local function row(id)
	for _, r in ipairs(fixture("list_all")) do
		if r.id == id then
			return r
		end
	end
	error("no fixture row " .. id)
end

local function test_normalise_fields()
	local got = assert(issue.normalise(row("demo-e1.2")))
	eq(got.id, "demo-e1.2")
	eq(got.title, "Pour the slab")
	eq(got.description, "Mix on site.\nLevel it before noon.")
	eq(got.status, "in_progress")
	eq(got.priority, 1)
	eq(got.type, "task")
	eq(got.assignee, "alex")
	eq(got.owner, nil)
	eq(table.concat(got.labels, ","), "concrete,outdoor")
	eq(got.parent, "demo-e1")
	eq(#got.deps, 1)
	eq(got.deps[1].id, "demo-e1")
	eq(got.deps[1].type, "parent-child")
	eq(got.comment_count, 2)
	eq(got.created_at, "2026-12-01T10:00:00Z")
	eq(got.updated_at, "2026-12-02T10:00:00Z")
	eq(got.close_reason, nil)
	eq(issue.normalise(row("demo-e1.1")).close_reason, "Plot is clear")
end

local function test_normalise_sparse_and_odd()
	local got = assert(issue.normalise({ id = "a" }))
	eq(got.title, "")
	eq(got.description, "")
	eq(got.status, "open")
	eq(got.priority, 2)
	eq(got.type, "task")
	eq(#got.labels, 0)
	eq(#got.deps, 0)
	eq(got.comment_count, 0)
	eq(got.parent, nil)
	got = issue.normalise({ id = "a", owner = "", priority = "high", labels = "x", title = 7, parent = "a" })
	eq(got.owner, nil)
	eq(got.priority, 2)
	eq(#got.labels, 0)
	eq(got.title, "")
	eq(got.parent, nil, "its own parent")
	got = issue.normalise({
		id = "a",
		dependencies = {
			{ issue_id = "a", depends_on_id = "p", type = "parent-child" },
			{ issue_id = "a", depends_on_id = "--force", type = "blocks" },
			{ issue_id = "other", depends_on_id = "b", type = "blocks" },
			"junk",
		},
	})
	eq(got.parent, "p", "parent from the edge")
	eq(#got.deps, 1)
end

local function test_normalise_show_edges()
	local got = assert(issue.normalise(fixture("show_w0z")[1]))
	eq(#got.deps, 1)
	eq(got.deps[1].id, "demo-e1.2")
	eq(got.deps[1].type, "blocks")
end

local function test_invalid_id()
	for _, id in ipairs({ "", "-x", ".x", "a b", "a;b", "a\n", "a/b", 7 }) do
		local got, why = issue.normalise({ id = id })
		eq(got, nil, tostring(id))
		assert(type(why) == "string" and why ~= "")
	end
	eq(issue.normalise({}), nil)
	eq(issue.normalise("row"), nil)
	assert(issue.valid_id("demo-e1.2") and issue.valid_id("a_b-1"))
end

local function test_clean_hostile()
	local got = assert(issue.normalise(row("demo-h1")))
	eq(got.title, "Bad [31mred[0m title second line")
	eq(got.labels[1], "label")
	eq(got.description, "Line one\nbell here")
end

local function test_detail()
	local got = assert(issue.detail(fixture("show_w0z")[1]))
	eq(got.issue.id, "demo-w0z")
	eq(got.design, "A stable door.\n\nTwo halves.")
	eq(got.acceptance, "It shuts.")
	eq(got.notes, "Ask the ]8;;xyard.")
	eq(got.close_reason, nil)
	eq(#got.comments, 2)
	eq(got.comments[2].author, "alex")
	eq(got.comments[2].text, "Oak lasts.\nGet oak.")
	eq(got.comments[2].created_at, "2026-12-02T10:00:00Z")
	eq(got.comment_count, 2)
	eq(got.updated_at, "2026-12-02T10:00:00Z")
	eq(got.revision, "-7041357500493006214")
	eq(issue.detail({ id = "no good" }), nil)
end

test_normalise_fields()
test_normalise_sparse_and_odd()
test_normalise_show_edges()
test_invalid_id()
test_clean_hostile()
test_detail()

print("issue ok")
