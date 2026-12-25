package.path = "lua/?.lua;tests/?.lua;" .. package.path
local F = require("fake_rex")
F.install()
local store = require("beads.store")
local views = require("beads.views")

local function eq(got, want, what)
	assert(got == want, (what or "") .. ": got " .. tostring(got) .. ", want " .. tostring(want))
end

local function fixture(name)
	local file = assert(io.open("tests/fixtures/" .. name .. ".json"))
	local value = assert(rex.json.decode(file:read("*a")))
	file:close()
	return value
end

local function snapshot(rows)
	local s = store.new()
	store.set_statuses(s, fixture("statuses"))
	store.load_list(s, rows)
	store.set_ready(s, fixture("ready"))
	store.set_blocked(s, fixture("blocked"))
	return s
end

local function loaded(list)
	return snapshot(fixture(list or "list_open"))
end

local function build(s, opts)
	opts.scope = opts.scope or "open"
	opts.view = opts.view or "tree"
	opts.folds = opts.folds or {}
	return views.build(s, opts)
end

-- One word a row: the key, a `.` for each level, `~` for an ancestor row, `?` for a row the search did not match,
-- `+N` for what a folded row hides.
local function dump(rows)
	local out = {}
	for i, row in ipairs(rows) do
		out[i] = string.rep(".", row.depth)
			.. (row.kind == "ancestor" and "~" or "")
			.. row.key
			.. (row.match == false and "?" or "")
			.. (row.folded and "+" .. row.hidden or "")
	end
	return table.concat(out, " ")
end

local function by_key(rows, key)
	for _, row in ipairs(rows) do
		if row.key == key then
			return row
		end
	end
end

local OPEN_TREE = "demo-e1 .demo-e1.2 .demo-e1.3 .demo-e1.4 demo-p1 demo-d1 demo-r1 demo-r2 demo-w0z demo-h1 "
	.. "demo-s1 demo-f1 demo-c1 .demo-c2"

local function test_open_tree_shape()
	local s = loaded()
	local rows = build(s, {})
	eq(dump(rows), OPEN_TREE)
	local first = rows[1]
	eq(first.kind, "issue")
	eq(first.issue, s.by_id["demo-e1"])
	eq(first.selectable, true)
	eq(first.folded, false)
	eq(first.hidden, 0)
	eq(first.match, true)
	eq(first.guide, "")
	eq(by_key(rows, "demo-e1.2").guide, "├ ")
	eq(by_key(rows, "demo-e1.4").guide, "└ ")
	eq(by_key(rows, "demo-e1.2").folded, nil, "a leaf has no fold state")
end

local function test_guides_below_the_first_level()
	local rows = build(
		snapshot({
			{ id = "a" },
			{ id = "b", parent = "a" },
			{ id = "c", parent = "b" },
			{ id = "d", parent = "a" },
			{ id = "e", parent = "d" },
		}),
		{}
	)
	eq(dump(rows), "a .b ..c .d ..e")
	eq(rows[3].guide, "│ └ ")
	eq(rows[5].guide, "  └ ")
end

local function test_siblings_in_natural_id_order()
	local issues = {
		{ id = "p" },
		{ id = "p.10", parent = "p", priority = 0 },
		{ id = "p.9", parent = "p" },
		{ id = "p.2", parent = "p" },
		{ id = "p.2.1", parent = "p.2" },
		{ id = "p.1", parent = "p", status = "deferred" },
	}
	local want = "p .p.1 .p.2 ..p.2.1 .p.9 .p.10"
	eq(dump(build(snapshot(issues), {})), want)
	issues[3].status = "in_progress"
	eq(dump(build(snapshot(issues), {})), want, "a status change moves no sibling")
end

local function test_roots_in_flat_order()
	local s = snapshot({
		{ id = "a", status = "deferred" },
		{ id = "b", priority = 3, status = "in_progress" },
		{ id = "c", priority = 1 },
		{ id = "d", priority = 0 },
		{ id = "e", priority = 1, updated_at = "2026-12-20T10:00:00Z" },
		{ id = "f.1", parent = "f" },
	})
	eq(dump(build(s, {})), "b d e c ~f .f.1 a", "a parent that is not loaded ranks by what is under it")
end

local function test_root_ranks_by_its_best_member()
	local s = snapshot({
		{ id = "demo-r1", priority = 0 },
		{ id = "a.1", parent = "a", priority = 3, status = "in_progress" },
		{ id = "b", priority = 2, status = "in_progress" },
		{ id = "c", priority = 4 },
		{ id = "c.1", parent = "c", status = "closed" },
		{ id = "c.1.1", parent = "c.1", priority = 1, status = "in_progress" },
		{ id = "d", priority = 1, status = "in_progress" },
		{ id = "e", priority = 1, status = "in_progress" },
		{ id = "e.1", parent = "e", priority = 1, status = "in_progress", updated_at = "2026-12-20T10:00:00Z" },
	})
	-- e and c by their members (P1, e's the newer), then d, b, the unloaded a (P3), and only then what is ready.
	eq(dump(build(s, {})), "e .e.1 c .~c.1 ..c.1.1 d b ~a .a.1 demo-r1")
end

local function test_flat_sort_order()
	local s = loaded("list_all")
	local rows = build(s, { scope = "all", view = "list" })
	eq(
		dump(rows),
		"demo-e1.2 demo-e1 demo-e1.4 demo-p1 demo-d1 demo-r1 demo-r2 demo-w0z demo-e1.3 demo-h1 demo-s1 demo-c1 "
			.. "demo-c2 demo-f1 demo-e1.1 demo-p1.1 demo-p1.2 demo-x9"
	)
	eq(rows[1].guide, "")
	eq(rows[1].folded, nil)
	local newer = fixture("list_all")
	for _, row in ipairs(newer) do
		if row.id == "demo-r1" then
			row.updated_at = "2026-12-20T10:00:00Z"
		end
	end
	local keys = dump(build(snapshot(newer), { scope = "all", view = "list" }))
	assert(keys:find("demo-e1 demo-r1 demo-e1.4", 1, true), "newest first within a priority: " .. keys)
end

local function test_scopes()
	local s = loaded("list_all")
	eq(dump(build(s, { scope = "closed", view = "list" })), "demo-e1.1 demo-p1.1 demo-p1.2 demo-x9")
	eq(#build(s, { scope = "open", view = "list" }), 14)
end

local function test_ready_sections()
	local s = loaded("list_all")
	local rows = build(s, { scope = "ready" })
	eq(dump(rows), "#in_progress demo-e1.2 #ready demo-e1 demo-e1.4 demo-p1 demo-d1 demo-r1 demo-r2")
	eq(rows[1].kind, "section")
	eq(rows[1].selectable, false)
	eq(rows[1].count, 1)
	eq(rows[3].count, 6)
	eq(rows[2].depth, 0, "flat although the view is tree")
	store.load_list(s, { { id = "demo-r1" } })
	eq(dump(build(s, { scope = "ready" })), "#ready demo-r1", "an empty section has no line")
end

local function test_closed_parent_ancestor()
	local s = snapshot({
		{ id = "top", status = "closed" },
		{ id = "mid", parent = "top", status = "closed" },
		{ id = "leaf", parent = "mid" },
	})
	local rows = build(s, {})
	eq(dump(rows), "~top .~mid ..leaf")
	eq(rows[1].kind, "ancestor")
	eq(rows[1].selectable, true)
	eq(rows[1].ancestor_only, true)
	eq(rows[1].issue, s.by_id.top)
	eq(s.by_id.top.ancestor_only, nil, "the store is not marked")
	eq(rows[3].ancestor_only, nil)
end

-- `bd list` without --all does not send a closed parent at all.
local function test_parent_not_loaded()
	local s = snapshot({ { id = "a" }, { id = "a.1", parent = "gone" }, { id = "a.2", parent = "gone" } })
	local rows = build(s, {})
	eq(dump(rows), "a ~gone .a.1 .a.2")
	eq(rows[2].missing, true)
	eq(rows[2].ancestor_only, true)
	eq(rows[2].issue.id, "gone")
	eq(rows[2].issue.title, "")
	eq(s.by_id.gone, nil)
	eq(dump(build(s, { view = "list" })), "a a.1 a.2", "the flat list needs no parent")
end

local function test_default_folds()
	local s = loaded("list_all")
	eq(views.default_folded(s, "demo-p1"), true, "only closed children")
	eq(views.default_folded(s, "demo-e1"), false, "open children")
	eq(views.default_folded(s, "demo-r1"), false, "no children")
	local rows = build(s, { scope = "all" })
	eq(by_key(rows, "demo-p1").folded, true)
	eq(by_key(rows, "demo-p1").hidden, 2)
	eq(by_key(rows, "demo-p1.1"), nil)
	eq(by_key(rows, "demo-e1").folded, false)
	-- A ready issue under a closed child is never folded away.
	local deep = snapshot({
		{ id = "a" },
		{ id = "b", parent = "a", status = "closed" },
		{ id = "demo-r1", parent = "b" },
	})
	eq(views.default_folded(deep, "a"), false)
	eq(views.default_folded(deep, "b"), false)
	eq(dump(build(deep, { scope = "all" })), "a .b ..demo-r1")
	-- Nor is one that is open but neither ready nor in progress.
	for _, status in ipairs({ "open", "blocked", "deferred" }) do
		local waiting = snapshot({
			{ id = "a" },
			{ id = "b", parent = "a", status = "closed" },
			{ id = "c", parent = "b", status = status },
		})
		eq(views.default_folded(waiting, "a"), false, status)
		eq(dump(build(waiting, {})), "a .~b ..c", status)
	end
end

local function test_ancestors_are_not_folded()
	local rows = build(loaded("list_all"), { scope = "closed" })
	eq(dump(rows), "~demo-e1 .demo-e1.1 ~demo-p1 .demo-p1.1 .demo-p1.2 demo-x9")
end

local function test_closed_run_elided()
	local s = snapshot({
		{ id = "p" },
		{ id = "p.1", parent = "p", status = "closed" },
		{ id = "p.2", parent = "p", status = "closed" },
		{ id = "p.3", parent = "p" },
		{ id = "p.4", parent = "p", status = "closed" },
		{ id = "q", status = "closed" },
		{ id = "q.1", parent = "q", status = "closed" },
		{ id = "q.2", parent = "q", status = "closed" },
	})
	local rows = build(s, { scope = "all", folds = { q = false } })
	eq(dump(rows), "p .#run:p:p.1+2 .p.3 .p.4 q .q.1 .q.2", "one closed sibling and a closed parent stay as they are")
	local run = rows[2]
	eq(run.kind, "run")
	eq(run.selectable, true)
	eq(run.hidden, 2)
	eq(run.issue, nil)
	eq(run.guide, "├ ")
	local opened = build(s, { scope = "all", folds = { q = false, ["#run:p:p.1"] = false } })
	eq(dump(opened), "p .p.1 .p.2 .p.3 .p.4 q .q.1 .q.2")
	-- A closed issue with something open below it is not hidden in a run.
	local live = snapshot({
		{ id = "p" },
		{ id = "p.1", parent = "p", status = "closed" },
		{ id = "p.2", parent = "p", status = "closed" },
		{ id = "p.2.1", parent = "p.2" },
	})
	eq(dump(build(live, { scope = "all" })), "p .p.1 .p.2 ..p.2.1")
end

local function test_user_fold_overrides()
	local s = loaded("list_all")
	local rows = build(s, { scope = "all", folds = { ["demo-p1"] = false, ["demo-e1"] = true } })
	eq(by_key(rows, "demo-e1").folded, true)
	eq(by_key(rows, "demo-e1").hidden, 4)
	eq(by_key(rows, "demo-e1.2"), nil)
	eq(by_key(rows, "demo-p1").folded, false)
	eq(by_key(rows, "#run:demo-p1:demo-p1.1").hidden, 2)
	local cycle = build(loaded(), { folds = { ["demo-c1"] = true } })
	eq(cycle[#cycle].key, "demo-c1")
	eq(cycle[#cycle].hidden, 1, "a folded cycle stays folded")
end

local function test_search_words_and()
	local s = loaded()
	local function found(query)
		return dump(build(s, { view = "list", query = query }))
	end
	eq(found("POUR slab"), "demo-e1.2", "title, any case, all words")
	eq(found("pour fence"), "")
	eq(found("concrete alex"), "demo-e1.2", "label and assignee")
	eq(found("sam door"), "demo-w0z")
	eq(found("e1.4"), "demo-e1.4", "id")
	eq(found("   "), found(nil), "a blank query is none")
	eq(found("["), "demo-h1", "no patterns")
	local owned = snapshot({ { id = "a", owner = "kim", description = "Under the Stairs" } })
	eq(dump(build(owned, { query = "kim stairs" })), "a")
end

local function test_search_in_ready()
	local rows = build(loaded(), { scope = "ready", query = "fence" })
	eq(dump(rows), "#ready demo-p1")
	eq(rows[1].count, 1)
end

local function test_search_keeps_ancestors_dim()
	local s = loaded()
	eq(dump(build(s, { query = "slab", folds = { ["demo-e1"] = true } })), "demo-e1? .demo-e1.2", "folds give way")
	local all = loaded("list_all")
	eq(dump(build(all, { scope = "all", query = "paint" })), "demo-p1 .demo-p1.2")
	eq(dump(build(all, { scope = "all", query = "sand" })), "demo-p1? .demo-p1.1")
	eq(dump(build(all, { scope = "closed", query = "sand" })), "~demo-p1? .demo-p1.1")
end

local function test_search_exact_id_jumps()
	local s = loaded()
	local rows, jump = build(s, { query = " demo-e1.2 " })
	eq(jump, "demo-e1.2")
	eq(dump(rows), "demo-e1? .demo-e1.2")
	eq(select(2, build(s, { query = "DEMO-W0Z" })), "demo-w0z")
	eq(select(2, build(s, { query = "demo-e" })), nil)
	eq(select(2, build(s, { query = "demo-x9" })), nil, "not in this scope")
end

local function test_cycle_safe_tree()
	local s = snapshot({
		{ id = "x", parent = "a" },
		{ id = "a", parent = "b" },
		{ id = "b", parent = "c" },
		{ id = "c", parent = "a" },
	})
	local rows = build(s, {})
	eq(#rows, 4, "each once")
	eq(dump(rows), "a .c ..b .x")
	eq(views.default_folded(s, "a"), false)
	s = snapshot({ { id = "a", parent = "b", status = "closed" }, { id = "b", parent = "a", status = "closed" } })
	eq(views.default_folded(s, "a"), true)
	eq(#build(s, { scope = "all", folds = { a = false, b = false } }), 2)
end

test_open_tree_shape()
test_guides_below_the_first_level()
test_siblings_in_natural_id_order()
test_roots_in_flat_order()
test_root_ranks_by_its_best_member()
test_flat_sort_order()
test_scopes()
test_ready_sections()
test_closed_parent_ancestor()
test_parent_not_loaded()
test_default_folds()
test_ancestors_are_not_folded()
test_closed_run_elided()
test_user_fold_overrides()
test_search_words_and()
test_search_in_ready()
test_search_keeps_ancestors_dim()
test_search_exact_id_jumps()
test_cycle_safe_tree()

print("views ok")
