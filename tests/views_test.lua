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

-- bd's ready and blocked sets are the fixtures' unless given.
local function snapshot(rows, ready, blocked)
	local s = store.new()
	store.set_statuses(s, fixture("statuses"))
	store.load_list(s, rows)
	store.set_ready(s, ready or fixture("ready"))
	store.set_blocked(s, blocked or fixture("blocked"))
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

local function test_scope_name()
	eq(views.scope_name("ready"), "focus", "the old name of the first scope")
	eq(views.scope_name("focus"), "focus")
	eq(views.scope_name("open"), "open")
	eq(views.scope_name("all"), "all")
	eq(views.scope_name("closed"), "closed")
	eq(views.scope_name("nope"), nil)
	eq(views.scope_name(nil), nil)
	eq(views.scope_name(7), nil)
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

-- Focus

local function focus(s, opts)
	opts = opts or {}
	opts.scope = "focus"
	return views.build(s, opts)
end

-- The issue IDs under each section heading, and the headings by key.
local function parts(rows)
	local under, heads, key = {}, {}, nil
	for _, row in ipairs(rows) do
		if row.kind == "section" then
			key = row.key
			under[key], heads[key] = {}, row
		else
			table.insert(under[key], row.key)
		end
	end
	for name, list in pairs(under) do
		under[name] = table.concat(list, " ")
	end
	return under, heads
end

local function headings(rows)
	local out = {}
	for _, row in ipairs(rows) do
		if row.kind == "section" then
			out[#out + 1] = row.key
		end
	end
	return table.concat(out, " ")
end

local function ready(...)
	local rows = {}
	for i, id in ipairs({ ... }) do
		rows[i] = { id = id }
	end
	return rows
end

local function blocks(id)
	return { depends_on_id = id, type = "blocks" }
end

local function with_human()
	local rows = fixture("list_open")
	for _, row in ipairs(rows) do
		if row.id == "demo-h1" then
			table.insert(row.labels, "human")
		end
	end
	return snapshot(rows)
end

local function test_focus_sections_and_rules()
	local rows = focus(with_human())
	local under, heads = parts(rows)
	eq(headings(rows), "#needs_you #in_progress #ready_to_assign #blocked #other_open")
	eq(under["#needs_you"], "demo-h1")
	eq(under["#in_progress"], "demo-e1.2")
	eq(under["#ready_to_assign"], "demo-d1 demo-e1.4 demo-p1 demo-r1 demo-r2")
	eq(under["#blocked"], "demo-w0z demo-e1.3")
	eq(under["#other_open"], "demo-e1 demo-s1 demo-f1 demo-c1 demo-c2")
	for key, count in pairs({
		["#needs_you"] = 1,
		["#in_progress"] = 1,
		["#ready_to_assign"] = 5,
		["#blocked"] = 2,
		["#other_open"] = 5,
	}) do
		eq(heads[key].count, count, key)
		eq(heads[key].depth, 0, key)
		eq(heads[key].selectable, true, key)
		eq(heads[key].folded, false, key)
	end
	eq(#rows, 5 + 14, "every open issue once")
	local issue_row = by_key(rows, "demo-e1.3")
	eq(issue_row.kind, "issue")
	eq(issue_row.depth, 0, "flat although demo-e1.3 has a parent")
	eq(issue_row.issue.id, "demo-e1.3")

	rows = focus(loaded())
	under, heads = parts(rows)
	eq(headings(rows), "#in_progress #ready_to_assign #blocked #other_open", "nobody is asked")
	eq(under["#other_open"], "demo-e1 demo-h1 demo-s1 demo-f1 demo-c1 demo-c2")
	eq(heads["#other_open"].count, 6)
	eq(#rows, 4 + 14)
	eq(#focus(loaded("list_all")), 4 + 14, "no closed issue")
end

local function test_focus_rules_edge_cases()
	local s = snapshot({
		{ id = "plain" },
		{ id = "wip", status = "in_progress", dependencies = { blocks("plain") } },
		{ id = "taken", assignee = "sam" },
		{ id = "epic", issue_type = "epic" },
		{ id = "linked" },
		{ id = "gone" },
		{ id = "asked", status = "blocked", labels = { "human" } },
		{ id = "humane", labels = { "humans" } },
	}, ready("plain", "taken", "epic", "linked", "gone", "humane"), {})
	local links =
		{ linked = { block_id = "b1", label = "one" }, gone = { block_id = "b2", label = "two", gone = true } }
	local function section(id, with)
		return views.section_of(s, id, with)
	end
	eq(section("plain", links), "#ready_to_assign")
	eq(section("wip", links), "#blocked", "in progress, and waiting")
	eq(section("taken", links), "#other_open", "ready, and somebody has it")
	eq(section("epic", links), "#other_open", "a ready epic")
	eq(section("linked", links), "#other_open", "a pane has it")
	eq(section("gone", links), "#other_open", "a gone link is still a link")
	eq(section("linked"), "#ready_to_assign", "no links yet")
	eq(section("asked", links), "#needs_you", "the label comes first")
	eq(section("humane", links), "#ready_to_assign", "the label `human`, exactly")
	local under = parts(focus(s, { links = links }))
	eq(under["#other_open"], "epic gone linked taken", "the builder takes the links")
	eq(under["#blocked"], "wip")

	s = snapshot(
		{ { id = "a" }, { id = "b", status = "blocked" }, { id = "c" } },
		{},
		{ { id = "c", blocked_by = {} } }
	)
	eq(views.section_of(s, "a"), "#other_open", "open, and bd does not call it ready")
	eq(views.section_of(s, "b"), "#blocked", "the status")
	eq(views.section_of(s, "c"), "#blocked", "bd's blocked set, whatever it names")

	s = snapshot({
		{ id = "open" },
		{ id = "pin", status = "pinned" },
		{ id = "waits", dependencies = { blocks("open") } },
		{ id = "free", dependencies = { blocks("pin") } },
	}, ready("waits", "free"), {})
	eq(views.section_of(s, "waits"), "#blocked", "ready in bd's word, and waiting on an open issue")
	eq(views.section_of(s, "free"), "#ready_to_assign", "a pinned issue holds nothing up")
end

local function test_focus_parent_with_closed_children_stays_put()
	eq(views.section_of(loaded(), "demo-p1"), "#ready_to_assign", "its children are not loaded")
	local s = loaded("list_all")
	eq(views.section_of(s, "demo-p1"), "#ready_to_assign", "its children are closed")
	eq(views.section_of(s, "demo-x9"), nil, "closed")
	eq(views.section_of(s, "demo-nobody"), nil, "unknown")
	s = snapshot({
		{ id = "p" },
		{ id = "p.1", parent = "p", status = "closed" },
		{ id = "p.2", parent = "p" },
	}, ready("p", "p.2"), {})
	eq(views.section_of(s, "p"), "#other_open", "one child is open")
	eq(views.section_of(s, "p.2"), "#ready_to_assign")
end

local function reason_of(rows, key)
	local reason = assert(by_key(rows, key), "no row " .. key).reason
	if reason then
		return reason.text, reason.role
	end
end

local function test_focus_reason_column()
	local rows = focus(loaded())
	for _, case in ipairs({
		{ "demo-e1.3", "← demo-e1.2", "blocked" },
		{ "demo-w0z", "← demo-e1.2", "blocked" }, -- and sam has it
		{ "demo-e1.2", "alex", "dim" },
		{ "demo-e1", "epic · 3 open", "dim" },
		{ "demo-r1", "bug", "dim" },
		{ "demo-r2" },
	}) do
		local value, role = reason_of(rows, case[1])
		eq(value, case[2], case[1])
		eq(role, case[3], case[1])
	end
	rows = focus(loaded("list_all"))
	eq(reason_of(rows, "demo-p1"), "chore", "its children are closed")
	eq(reason_of(rows, "demo-e1"), "epic · 3 open", "the closed child is not counted")
end

local function test_focus_reason_parent_not_epic()
	local s = snapshot({
		{ id = "p" },
		{ id = "p.1", parent = "p" },
		{ id = "p.2", parent = "p" },
	}, {}, {})
	eq(reason_of(focus(s), "p"), "task · 2 open")
end

local function test_focus_reason_is_cut()
	local s = snapshot({ { id = "a", assignee = string.rep("n", 40) } }, {}, {})
	local value = reason_of(focus(s), "a")
	eq(value, string.rep("n", 15) .. "…")
	eq(rex.text.width(value), 16)
end

local function test_focus_reason_link_order()
	local s = snapshot({
		{ id = "a" },
		{ id = "waits", assignee = "sam", dependencies = { blocks("a") } },
		{ id = "linked", assignee = "sam" },
		{ id = "gone", assignee = "sam" },
	}, {}, {})
	local link = { block_id = "b1", label = "one" }
	local rows = focus(s, {
		links = { waits = link, linked = link, gone = { block_id = "b2", label = "two", gone = true } },
	})
	eq(reason_of(rows, "waits"), "← a", "the blocker comes first")
	local value, role = reason_of(rows, "linked")
	eq(value, "↗ one", "a link beats the assignee")
	eq(role, "dim")
	value, role = reason_of(rows, "gone")
	eq(value, "↗ gone")
	eq(role, "dim")
end

local function test_focus_order()
	local s = snapshot({
		{ id = "x-10", updated_at = "2026-12-01T10:00:00Z" },
		{ id = "x-9", updated_at = "2026-12-01T10:00:00Z" },
		{ id = "m-a", updated_at = "2026-12-04T10:00:00Z" },
		{ id = "m-b", updated_at = "2026-12-05T10:00:00Z" },
		{ id = "d1", priority = 1, status = "deferred", updated_at = "2026-12-01T10:00:00Z" },
		-- One open issue waits on a1. Its children and the closed w4 do not count, or it would come before a2,
		-- being the newer of the two.
		{ id = "a1", priority = 1, updated_at = "2026-12-09T10:00:00Z" },
		{ id = "a2", priority = 1, updated_at = "2026-12-01T10:00:00Z" },
		{ id = "k1", priority = 4, dependencies = { { depends_on_id = "a1", type = "parent-child" } } },
		{ id = "k2", priority = 4, dependencies = { { depends_on_id = "a1", type = "parent-child" } } },
		{ id = "w1", dependencies = { blocks("a2") } },
		{ id = "w2", dependencies = { blocks("a2") } },
		{ id = "w3", dependencies = { blocks("a1") } },
		{ id = "w4", status = "closed", dependencies = { blocks("a1") } },
		{ id = "z0", priority = 0, updated_at = "2026-11-01T10:00:00Z" },
	}, {}, {})
	local rows = focus(s)
	local under = parts(rows)
	eq(headings(rows), "#blocked #other_open")
	eq(under["#blocked"], "w1 w2 w3")
	eq(under["#other_open"], "z0 a2 a1 d1 m-b m-a x-9 x-10 k1 k2")
end

local function test_focus_search_counts()
	local s = loaded()
	local rows = focus(s, { query = "door" })
	local under, heads = parts(rows)
	eq(headings(rows), "#in_progress #blocked", "a section with no match is absent")
	eq(under["#in_progress"], "demo-e1.2")
	eq(under["#blocked"], "demo-w0z")
	eq(heads["#blocked"].count, 1, "what the query left")
	eq(select(2, focus(s, { query = "demo-w0z" })), "demo-w0z", "the ID that the query names")

	rows = focus(s, { query = "door", folds = { ["#blocked"] = true } })
	under, heads = parts(rows)
	eq(under["#blocked"], "demo-w0z", "a search unfolds")
	eq(heads["#blocked"].folded, false)

	local many = {}
	for i = 1, 25 do
		many[i] = { id = "t-" .. i, title = "Paint" }
	end
	many[26] = { id = "u-1", title = "Sand" }
	rows = focus(snapshot(many, {}, {}), { query = "paint" })
	under, heads = parts(rows)
	eq(heads["#other_open"].count, 25)
	eq(heads["#other_open"].folded, false, "not by the 20 rule while a query is set")
	eq(#rows, 26)
end

local function test_focus_other_open_folds_past_20()
	local many = { { id = "r-1" }, { id = "r-2" } }
	for i = 1, 25 do
		many[#many + 1] = { id = "t-" .. i }
	end
	local s = snapshot(many, ready("r-1", "r-2"), {})
	local rows = focus(s)
	local under, heads = parts(rows)
	eq(heads["#other_open"].folded, true)
	eq(heads["#other_open"].count, 25)
	eq(under["#other_open"], "", "the heading only")
	eq(under["#ready_to_assign"], "r-1 r-2")
	eq(#rows, 4)

	rows = focus(s, { folds = { ["#other_open"] = false, ["#ready_to_assign"] = true } })
	under, heads = parts(rows)
	eq(heads["#other_open"].folded, false, "unfolded by hand")
	eq(heads["#other_open"].count, 25)
	eq(heads["#ready_to_assign"].folded, true, "folded by hand")
	eq(heads["#ready_to_assign"].count, 2)
	eq(under["#ready_to_assign"], "")
	eq(#rows, 2 + 25)

	table.remove(many)
	table.remove(many)
	table.remove(many)
	table.remove(many)
	table.remove(many)
	_, heads = parts(focus(snapshot(many, {}, {})))
	eq(heads["#other_open"].count, 22)
	eq(heads["#other_open"].folded, true, "more than 20")
	table.remove(many)
	table.remove(many)
	_, heads = parts(focus(snapshot(many, {}, {})))
	eq(heads["#other_open"].count, 20)
	eq(heads["#other_open"].folded, false, "20 are shown")
end

local function test_focus_build_time()
	local many, statuses = {}, { "open", "in_progress", "blocked", "deferred", "open" }
	local set = {}
	for i = 1, 500 do
		many[i] = {
			id = "big-" .. i,
			title = "Issue " .. i,
			status = statuses[i % 5 + 1],
			priority = i % 5,
			updated_at = ("2026-12-%02dT10:00:00Z"):format(i % 28 + 1),
			labels = i % 50 == 0 and { "human" } or nil,
			dependencies = i > 10 and { blocks("big-" .. (i % 10 + 1)) } or nil,
		}
		if i % 3 == 0 then
			set[#set + 1] = { id = "big-" .. i }
		end
	end
	local s = snapshot(many, set, {})
	local best = math.huge
	for _ = 1, 5 do
		local start = os.clock()
		local rows = focus(s, { folds = { ["#other_open"] = false } })
		best = math.min(best, os.clock() - start)
		assert(#rows > 500, "every issue has a row")
	end
	assert(best < 0.05, ("Focus of 500 issues took %.1f ms"):format(best * 1000))
end

test_open_tree_shape()
test_guides_below_the_first_level()
test_siblings_in_natural_id_order()
test_roots_in_flat_order()
test_root_ranks_by_its_best_member()
test_flat_sort_order()
test_scopes()
test_scope_name()
test_closed_parent_ancestor()
test_parent_not_loaded()
test_default_folds()
test_ancestors_are_not_folded()
test_closed_run_elided()
test_user_fold_overrides()
test_search_words_and()
test_search_keeps_ancestors_dim()
test_search_exact_id_jumps()
test_cycle_safe_tree()
test_focus_sections_and_rules()
test_focus_rules_edge_cases()
test_focus_parent_with_closed_children_stays_put()
test_focus_reason_column()
test_focus_reason_parent_not_epic()
test_focus_reason_is_cut()
test_focus_reason_link_order()
test_focus_order()
test_focus_search_counts()
test_focus_other_open_folds_past_20()
test_focus_build_time()

print("views ok")
