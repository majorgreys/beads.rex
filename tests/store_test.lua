package.path = "lua/?.lua;tests/?.lua;" .. package.path
local F = require("fake_rex")
F.install()
local issue = require("beads.issue")
local store = require("beads.store")

local function eq(got, want, what)
	assert(got == want, (what or "") .. ": got " .. tostring(got) .. ", want " .. tostring(want))
end

local function fixture(name)
	local file = assert(io.open("tests/fixtures/" .. name .. ".json"))
	local value = assert(rex.json.decode(file:read("*a")))
	file:close()
	return value
end

local function loaded(list)
	local s = store.new()
	store.set_statuses(s, fixture("statuses"))
	store.set_types(s, fixture("types"))
	store.load_list(s, fixture(list or "list_open"))
	store.set_ready(s, fixture("ready"))
	store.set_blocked(s, fixture("blocked"))
	return s
end

local function changed(list, id, change)
	local rows = fixture(list)
	for i, row in ipairs(rows) do
		if row.id == id then
			if change then
				change(row)
			else
				table.remove(rows, i)
			end
			return rows
		end
	end
	error("no fixture row " .. id)
end

-- "a:type b:type" for dependents, "a b" for plain ids and relation entries.
local function ids(list)
	local out = {}
	for i, item in ipairs(list or {}) do
		if type(item) == "string" then
			out[i] = item
		else
			out[i] = item.type and item.id .. ":" .. item.type or item.id
		end
	end
	return table.concat(out, " ")
end

local function test_load_order()
	local s = loaded()
	eq(#s.order, 14)
	eq(s.order[1], "demo-e1")
	eq(s.order[14], "demo-w0z")
	eq(s.by_id["demo-e1.2"].title, "Pour the slab")
	store.load_list(s, { { id = "b" }, { id = "bad id" }, { id = "a" }, { id = "b" } })
	eq(ids(s.order), "b a", "bd's order, no invalid or repeated ids")
	eq(s.by_id["demo-e1"], nil, "a load replaces the issues")
	eq(s.children["demo-e1"], nil)
end

local function test_relations_show_cache()
	local s = loaded()
	s.by_id["demo-w0z"].deps = { { id = "demo-gone", type = "blocks" } }
	s.blocked_by["demo-w0z"] = nil
	eq(store.relations(s, "demo-w0z").blockers[1].issue, nil)
	assert(store.put_show(s, "demo-gone", { id = "demo-gone", title = "Old", status = "closed" }))
	eq(store.relations(s, "demo-w0z").blockers[1].issue.title, "Old", "a followed relation shows what show said")
end

local function test_relations_blocked_set()
	local s = loaded("list_all")
	s.blocked_by["demo-w0z"] = { "demo-e1.2", "demo-e1" }
	eq(ids(store.relations(s, "demo-w0z").blockers), "demo-e1.2 demo-e1", "edges first, each once")
	eq(ids(store.relations(s, "demo-e1").unblocks), "")
end

local function test_children_and_dependents()
	local s = loaded("list_all")
	eq(ids(s.children["demo-e1"]), "demo-e1.1 demo-e1.2 demo-e1.3 demo-e1.4")
	eq(ids(s.dependents["demo-e1.2"]), "demo-e1.3:blocks demo-e1.4:discovered-from demo-w0z:blocks")
end

local function test_relations()
	local s = loaded("list_all")
	local r = store.relations(s, "demo-e1.2")
	eq(ids(r.part_of), "demo-e1")
	eq(r.part_of[1].issue, s.by_id["demo-e1"])
	eq(ids(r.subtasks), "")
	eq(ids(r.blockers), "")
	eq(ids(r.unblocks), "demo-e1.3 demo-w0z")
	eq(ids(r.related), "")
	eq(ids(r.discovered_from), "")
	eq(ids(store.relations(s, "demo-e1").subtasks), "demo-e1.1 demo-e1.2 demo-e1.3 demo-e1.4")
	eq(ids(store.relations(s, "demo-e1.3").blockers), "demo-e1.2")
	eq(ids(store.relations(s, "demo-e1.4").discovered_from), "demo-e1.2")
	eq(ids(store.relations(s, "demo-r1").related), "demo-r2")
	eq(ids(store.relations(s, "demo-r2").related), "demo-r1", "related reads both ways")
	eq(ids(store.relations(s, "demo-none").part_of), "")
end

local function test_relation_not_loaded()
	local s = loaded()
	local blocker = store.relations(s, "demo-d1").blockers[1]
	eq(blocker.id, "demo-x9")
	eq(blocker.issue, nil)
end

local function test_relations_from_show()
	local s = loaded()
	store.load_list(s, changed("list_open", "demo-w0z"))
	assert(store.put_show(s, "demo-w0z", fixture("show_w0z")[1]))
	eq(ids(store.relations(s, "demo-w0z").blockers), "demo-e1.2")
end

local function test_cycle_guard()
	local s = loaded()
	eq(ids(store.ancestors(s, "demo-c1")), "demo-c2")
	eq(ids(store.ancestors(s, "demo-c2")), "demo-c1")
	eq(ids(store.ancestors(s, "demo-e1.2")), "demo-e1")
	eq(ids(store.ancestors(s, "demo-e1")), "")
	store.load_list(s, {
		{ id = "a", parent = "b" },
		{ id = "b", parent = "c" },
		{ id = "c", parent = "d" },
		{ id = "d", parent = "b" },
		{ id = "o", parent = "gone" },
	})
	eq(ids(store.ancestors(s, "a")), "b c d", "nearest first, each once")
	eq(ids(store.ancestors(s, "o")), "gone", "a parent that is not loaded ends the walk")
end

local function test_show_cache_freshness()
	local s = loaded()
	local detail, fresh = store.get_show(s, "demo-w0z")
	eq(detail, nil)
	eq(fresh, false)
	assert(store.put_show(s, "demo-w0z", fixture("show_w0z")[1]))
	detail, fresh = store.get_show(s, "demo-w0z")
	eq(detail.design, "A stable door.\n\nTwo halves.")
	eq(fresh, true)
	store.load_list(s, fixture("list_open"))
	eq(select(2, store.get_show(s, "demo-w0z")), true, "the same list again")
	store.load_list(
		s,
		changed("list_open", "demo-w0z", function(row)
			row.updated_at = "2026-12-20T10:00:00Z"
		end)
	)
	detail, fresh = store.get_show(s, "demo-w0z")
	assert(detail, "stale detail is still there")
	eq(fresh, false, "updated_at")
	store.load_list(
		s,
		changed("list_open", "demo-w0z", function(row)
			row.comment_count = 3
		end)
	)
	eq(select(2, store.get_show(s, "demo-w0z")), false, "comment_count")
end

local function test_show_of_another_issue_refused()
	local s = loaded()
	local ok, why = store.put_show(s, "demo-w0", fixture("show_w0z")[1])
	eq(ok, nil)
	assert(why)
	eq(store.get_show(s, "demo-w0"), nil)
end

local function test_show_of_unlisted_goes_stale_at_each_load()
	local s = loaded()
	local show = fixture("show_w0z")[1]
	local rest = changed("list_open", "demo-w0z")
	assert(store.put_show(s, "demo-w0z", show))
	store.load_list(s, rest)
	local detail, fresh = store.get_show(s, "demo-w0z")
	assert(detail, "it left the list: the cached copy still draws")
	eq(fresh, false, "it was closed or deleted; the cached copy is old")
	eq(ids(store.relations(s, "demo-w0z").blockers), "demo-e1.2")
	assert(store.put_show(s, "demo-w0z", show))
	eq(select(2, store.get_show(s, "demo-w0z")), true, "fetched while not listed")
	store.load_list(s, rest)
	detail, fresh = store.get_show(s, "demo-w0z")
	assert(detail)
	eq(fresh, false, "a list cannot vouch for an issue it does not hold")
	store.load_list(s, fixture("list_open"))
	eq(select(2, store.get_show(s, "demo-w0z")), true, "listed again with the same updated_at and comment_count")
end

local function test_patch()
	local s = loaded()
	-- A write's reply carries no parent, dependencies or comment_count.
	local reply = issue.normalise({
		id = "demo-e1.2",
		title = "Pour the slab",
		status = "closed",
		priority = 0,
		updated_at = "2026-12-20T10:00:00Z",
		close_reason = "Done",
	})
	store.patch(s, reply)
	local got = s.by_id["demo-e1.2"]
	eq(got.status, "closed")
	eq(got.priority, 0)
	eq(got.close_reason, "Done")
	eq(got.assignee, nil)
	eq(got.parent, "demo-e1")
	eq(#got.deps, 1)
	eq(got.comment_count, 2)
	eq(reply.parent, nil, "the caller's table is left alone")
	eq(ids(s.children["demo-e1"]), "demo-e1.2 demo-e1.3 demo-e1.4")
	eq(ids(s.dependents["demo-e1.2"]), "demo-e1.3:blocks demo-e1.4:discovered-from demo-w0z:blocks")
	eq(#s.order, 14)
	store.patch(s, issue.normalise({ id = "demo-new", parent = "demo-e1" }))
	eq(#s.order, 15)
	eq(s.order[15], "demo-new")
	eq(ids(s.children["demo-e1"]), "demo-e1.2 demo-e1.3 demo-e1.4 demo-new")
end

local function test_counts()
	local s = loaded("list_all")
	local c = store.counts(s)
	eq(c.in_progress, 1, "in_progress")
	eq(c.ready, 6, "ready")
	eq(c.blocked, 2, "blocked")
	eq(c.open, 14, "open is all that is not closed")
	eq(c.closed, 4, "closed")
	store.set_ready(s, { { id = "demo-x9" }, { id = "demo-gone" }, { id = "demo-r1" } })
	store.set_blocked(s, { { id = "demo-x9", blocked_by = { "demo-r1" } } })
	store.patch(s, issue.normalise({ id = "demo-r2", status = "blocked" }))
	c = store.counts(s)
	eq(c.ready, 1, "closed and unloaded ids do not count")
	eq(c.blocked, 1, "a blocked status counts too")
end

local function test_ready_and_blocked()
	local s = loaded()
	eq(s.ready["demo-r1"], true)
	eq(s.ready["demo-e1.3"], nil)
	eq(ids(s.blocked_by["demo-e1.3"]), "demo-e1.2")
	store.set_ready(s, {})
	store.set_blocked(s, {})
	eq(s.ready["demo-r1"], nil)
	eq(s.blocked_by["demo-e1.3"], nil)
end

local function test_category_custom_status()
	local s = loaded()
	for status, category in pairs({
		open = "open",
		in_progress = "in_progress",
		blocked = "blocked",
		deferred = "deferred",
		closed = "closed",
		pinned = "deferred",
		hooked = "in_progress",
		review = "open",
		testing = "in_progress",
		parked = "deferred",
		shipped = "closed",
		bare = "open",
		unheard_of = "open",
	}) do
		eq(store.category(s, status), category, status)
	end
	eq(store.category(store.new(), "closed"), "closed", "before statuses are loaded")
end

local function test_statuses_and_types()
	local s = loaded()
	eq(#s.statuses, 12)
	eq(s.statuses[1].name, "open")
	eq(s.statuses[1].icon, "○")
	eq(s.statuses[10].name, "review")
	eq(s.statuses[10].category, "open")
	eq(#s.types, 10)
	eq(s.types[1].name, "task")
	eq(s.types[10].name, "errand")
	store.set_statuses(s, { custom_statuses = { { name = "a\27b", category = "done" } } })
	eq(s.statuses[1].name, "ab")
	eq(store.category(s, "review"), "open", "replaced")
end

local function test_open_blockers()
	local s = loaded()
	eq(ids(store.open_blockers(s, "demo-e1.3")), "demo-e1.2", "bd's word and the edge, once")
	eq(ids(store.open_blockers(s, "demo-d1")), "", "the snapshot does not hold demo-x9")
	eq(ids(store.open_blockers(s, "demo-gone")), "", "an unknown issue")
	eq(ids(store.open_blockers(loaded("list_all"), "demo-d1")), "", "demo-x9 is closed")
	s = store.new()
	store.load_list(s, {
		{ id = "x" },
		{ id = "y" },
		{
			id = "z",
			dependencies = {
				{ depends_on_id = "y", type = "blocks" },
				{ depends_on_id = "x", type = "blocks" },
				{ depends_on_id = "y", type = "related" },
			},
		},
	})
	store.set_blocked(s, { { id = "z", blocked_by = { "x" } } })
	eq(ids(store.open_blockers(s, "z")), "x y", "bd's blocked set first, then the edges")
	store.set_blocked(s, { { id = "z", blocked_by = { "far" } } })
	eq(ids(store.open_blockers(s, "z")), "far y x", "bd may name an issue the snapshot does not hold")
	s = store.new()
	store.load_list(s, {
		{ id = "pin", status = "pinned" },
		{ id = "z", dependencies = { { depends_on_id = "pin", type = "blocks" } } },
	})
	eq(ids(store.open_blockers(s, "z")), "", "a pinned issue holds nothing up, as in bd")
	s = store.new()
	store.load_list(s, {
		{ id = "y" },
		{ id = "z", status = "closed", dependencies = { { depends_on_id = "y", type = "blocks" } } },
	})
	store.set_blocked(s, { { id = "z", blocked_by = { "y" } } })
	eq(ids(store.open_blockers(s, "z")), "", "a closed issue waits on nothing")
end

-- Rows where each issue waits on the next: chain_rows("a", "b", "c") has a wait on b and b on c.
local function chain_rows(...)
	local names, rows = { ... }, {}
	for i, name in ipairs(names) do
		local next_one = names[i + 1]
		rows[i] = {
			id = name,
			title = name,
			dependencies = next_one and { { issue_id = name, depends_on_id = next_one, type = "blocks" } } or nil,
		}
	end
	return rows
end

-- "id@depth" for each entry of a chain.
local function steps(chain)
	local out = {}
	for i, entry in ipairs(chain) do
		out[i] = entry.id .. "@" .. entry.depth
	end
	return table.concat(out, " ")
end

local function test_blocker_chain_unique()
	local s = loaded()
	local chain, stop = store.blocker_chain(s, "demo-e1.3")
	eq(steps(chain), "demo-e1.2@1")
	eq(chain[1].issue, s.by_id["demo-e1.2"])
	eq(stop, nil)
	s = store.new()
	store.load_list(s, chain_rows("a", "b", "c", "d"))
	chain, stop = store.blocker_chain(s, "a")
	eq(steps(chain), "b@1 c@2 d@3", "the start is not in it")
	eq(stop, nil)
end

local function test_blocker_chain_fork()
	local s = store.new()
	store.load_list(s, {
		{ id = "x", dependencies = { { depends_on_id = "deep", type = "blocks" } } },
		{ id = "y" },
		{ id = "deep" },
		{
			id = "z",
			dependencies = { { depends_on_id = "x", type = "blocks" }, { depends_on_id = "y", type = "blocks" } },
		},
	})
	local chain, stop = store.blocker_chain(s, "z")
	eq(steps(chain), "x@1 y@1", "both, and nothing deeper")
	eq(stop, "fork")
	-- A fork further down ends the chain there.
	store.load_list(s, {
		{ id = "x" },
		{ id = "y" },
		{
			id = "z",
			dependencies = { { depends_on_id = "x", type = "blocks" }, { depends_on_id = "y", type = "blocks" } },
		},
		{ id = "top", dependencies = { { depends_on_id = "z", type = "blocks" } } },
	})
	chain, stop = store.blocker_chain(s, "top")
	eq(steps(chain), "z@1 x@2 y@2")
	eq(stop, "fork")
end

local function test_blocker_chain_cycle()
	local s = store.new()
	local rows = chain_rows("a", "b")
	rows[2].dependencies = { { issue_id = "b", depends_on_id = "a", type = "blocks" } }
	store.load_list(s, rows)
	local chain, stop = store.blocker_chain(s, "a")
	eq(steps(chain), "b@1")
	eq(stop, "repeat")
	-- A loop that the start is not part of.
	rows = chain_rows("a", "b", "c")
	rows[3].dependencies = { { issue_id = "c", depends_on_id = "b", type = "blocks" } }
	store.load_list(s, rows)
	chain, stop = store.blocker_chain(s, "a")
	eq(steps(chain), "b@1 c@2")
	eq(stop, "repeat")
end

local function test_blocker_chain_depth()
	local s = store.new()
	store.load_list(s, chain_rows("n1", "n2", "n3", "n4", "n5", "n6", "n7", "n8", "n9", "n10", "n11", "n12"))
	local chain, stop = store.blocker_chain(s, "n1")
	eq(#chain, 10)
	eq(chain[10].id .. "@" .. chain[10].depth, "n11@10")
	eq(stop, "depth")
	-- Ten that end by themselves are not cut short.
	chain, stop = store.blocker_chain(s, "n2")
	eq(#chain, 10)
	eq(stop, nil)
end

local function test_blocker_chain_closed_and_unknown_skipped()
	for _, list in ipairs({ "list_open", "list_all" }) do
		local chain, stop = store.blocker_chain(loaded(list), "demo-d1")
		eq(#chain, 0, list)
		eq(stop, nil, list)
	end
	-- One that only bd names is in the chain, with no issue.
	local s = loaded()
	s.blocked_by["demo-d1"] = { "demo-far" }
	local chain, stop = store.blocker_chain(s, "demo-d1")
	eq(steps(chain), "demo-far@1")
	eq(chain[1].issue, nil)
	eq(stop, nil)
end

test_load_order()
test_children_and_dependents()
test_relations()
test_relations_show_cache()
test_relations_blocked_set()
test_relation_not_loaded()
test_relations_from_show()
test_cycle_guard()
test_show_cache_freshness()
test_show_of_another_issue_refused()
test_show_of_unlisted_goes_stale_at_each_load()
test_patch()
test_counts()
test_ready_and_blocked()
test_category_custom_status()
test_statuses_and_types()
test_open_blockers()
test_blocker_chain_unique()
test_blocker_chain_fork()
test_blocker_chain_cycle()
test_blocker_chain_depth()
test_blocker_chain_closed_and_unknown_skipped()

print("store ok")
