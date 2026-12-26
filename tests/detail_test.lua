package.path = "lua/?.lua;tests/?.lua;" .. package.path
local F = require("fake_rex")
F.install()
local detail = require("beads.detail")
local markdown = require("beads.markdown")
local store = require("beads.store")

local function eq(got, want, what)
	assert(got == want, (what or "") .. ": got\n" .. tostring(got) .. "\nwant\n" .. tostring(want))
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
	store.load_list(s, type(list) == "table" and list or fixture(list or "list_all"))
	store.set_blocked(s, fixture("blocked"))
	return s
end

-- 2026-12-02T12:00:00Z, two hours after the fixtures' updates.
local NOW = 1796212800

local function build(s, id, width, opts)
	opts = opts or {}
	opts.now = opts.now or NOW
	return detail.build(s.by_id[id] or { id = id }, s, width or 50, opts)
end

local function text_of(line)
	local parts = {}
	for i, span in ipairs(line) do
		parts[i] = span.text
	end
	return table.concat(parts)
end

local function dump(result)
	local out = {}
	for i, line in ipairs(result.lines) do
		out[i] = text_of(line)
	end
	return table.concat(out, "\n")
end

local function find(result, text)
	for i, line in ipairs(result.lines) do
		if text_of(line) == text then
			return i, line
		end
	end
end

local function full_row()
	return {
		{
			id = "p-1",
			title = "The parent",
			status = "in_progress",
			issue_type = "epic",
			dependency_count = 0,
		},
		{
			id = "p-1.1",
			title = "Everything at once",
			description = "Describe.",
			design = "Designed.",
			acceptance_criteria = "Accepted.",
			notes = "Noted.",
			close_reason = "Done.",
			status = "closed",
			priority = 1,
			assignee = "sam",
			labels = { "a", "b" },
			updated_at = "2026-12-02T10:00:00Z",
			comment_count = 1,
			parent = "p-1",
			dependencies = {
				{ issue_id = "p-1.1", depends_on_id = "x-block", type = "blocks" },
				{ issue_id = "p-1.1", depends_on_id = "x-rel", type = "related" },
				{ issue_id = "p-1.1", depends_on_id = "x-found", type = "discovered-from" },
			},
		},
		{ id = "p-1.1.1", title = "Child", status = "closed", parent = "p-1.1" },
		{ id = "p-1.1.2", title = "Other child", status = "deferred", parent = "p-1.1" },
		{
			id = "x-next",
			title = "Waiting on it",
			dependencies = { { issue_id = "x-next", depends_on_id = "p-1.1", type = "blocks" } },
		},
		{ id = "x-block", title = "Blocker", status = "blocked" },
	}
end

local function test_detail_section_order()
	local result = build(loaded(full_row()), "p-1.1", 44)
	eq(
		dump(result),
		table.concat({
			"✓ closed · task · P1                   p-1.1",
			"Everything at once",
			"sam · updated 2 h ago · 1 comment",
			"labels: a, b",
			"",
			"Waiting on",
			" ○ x-block  Blocker",
			"",
			"Description",
			"Describe.",
			"",
			"Design",
			"Designed.",
			"",
			"Acceptance",
			"Accepted.",
			"",
			"Notes",
			"Noted.",
			"",
			"Close reason",
			"Done.",
			"",
			"Part of",
			" ◐ p-1  The parent",
			"Subtasks 1/2",
			" ✓ p-1.1.1  Child",
			" ◌ p-1.1.2  Other child",
			"Will unblock",
			" ○ x-next  Waiting on it",
			"Related",
			"   x-rel  not loaded",
			"Discovered from",
			"   x-found  not loaded",
			"Comments (1)",
			"loading…",
		}, "\n")
	)
	eq(result.lines[2][1].style, "bold")
	eq(result.lines[6][1].style, "heading")
	eq(result.lines[9][1].style, "heading")
	eq(result.lines[24][1].style, "heading")
end

local function test_detail_empty_and_narrow()
	local s = loaded({ { id = "long-identifier-1", title = "漢字漢字漢字", status = "open" } })
	eq(
		dump(build(s, "long-identifier-1", 12)),
		"○ open ·\ntask · P2\nlong-identifier-1\n漢字漢字漢字",
		"an ID wider than the pane stays whole"
	)
	eq(
		dump(build(s, "long-identifier-1", 20)),
		"○ open · task · P2\n   long-identifier-1\n漢字漢字漢字",
		"the ID takes its own line"
	)
end

-- A pane whose header already names the issue does without the ID in the head.
local function test_detail_head_without_the_id()
	local s = loaded()
	local with = build(s, "demo-e1.2", 38)
	local without = build(s, "demo-e1.2", 38, { id = false })
	eq(text_of(with.lines[1]), "◐ in progress · task · P1    demo-e1.2")
	eq(text_of(without.lines[1]), "◐ in progress · task · P1")
	eq(#without.lines, #with.lines)
	eq(text_of(without.lines[2]), "Pour the slab")
	-- Where the ID had a line of its own, that line goes.
	s = loaded({ { id = "long-identifier-1", title = "漢字漢字漢字", status = "open" } })
	eq(dump(build(s, "long-identifier-1", 20, { id = false })), "○ open · task · P2\n漢字漢字漢字")
	-- An issue that is known by its ID alone keeps it.
	eq(text_of(build(s, "demo-zz", 20, { id = false }).lines[1]), "demo-zz")
end

local function test_detail_people_and_marks()
	local s = loaded({
		{ id = "a", title = "A", status = "parked", owner = "kim", updated_at = "2026-12-02T13:00:00+02:00" },
		{ id = "b", title = "B", status = "on_review", updated_at = "not a time" },
	})
	store.set_statuses(s, {
		custom_statuses = {
			{ name = "parked", category = "frozen", icon = "P" },
			{ name = "on_review", category = "wip", icon = "漢" },
		},
	})
	local a = build(s, "a")
	assert(text_of(a.lines[1]):find("^P parked · "), "a custom status has bd's icon")
	eq(text_of(a.lines[3]), "owner kim · updated 1 h ago")
	local b = build(s, "b")
	assert(text_of(b.lines[1]):find("^◐ on review · "), "a wide icon gives way to the category's mark")
	eq(#b.lines, 2, "nothing to say about people or age")
end

local function test_detail_ready_mark()
	local s = loaded({
		{ id = "r", title = "Ready one", status = "open", priority = 2, parent = "q" },
		{ id = "q", title = "Ready parent", status = "open", priority = 2 },
		{ id = "w", title = "Waiting one", status = "open", priority = 2, parent = "q" },
	})
	store.set_ready(s, { { id = "r" }, { id = "q" } })
	local r = build(s, "r", 60)
	assert(text_of(r.lines[1]):find("^● open · "), "a ready issue has the ready mark, as in the list")
	assert(find(r, " ● q  Ready parent"), dump(r))
	local w = build(s, "w", 60)
	assert(text_of(w.lines[1]):find("^○ open · "), "an open issue that is not ready keeps ○")
end

local function test_detail_loading_then_loaded()
	local s = loaded("list_all")
	local result = build(s, "demo-w0z", 60)
	local at = find(result, "Comments (2)")
	eq(text_of(result.lines[at + 1]), "loading…")
	eq(result.lines[at + 1][1].style, "dim")
	eq(find(result, "Design"), nil, "the row has none, and only comments wait for show")

	result = build(s, "demo-w0z", 60, { show_on_rest = false })
	assert(find(result, "↩ to load") and not find(result, "loading…"))
	result = build(s, "demo-w0z", 60, { show_on_rest = false, open = true })
	assert(find(result, "loading…"), "an open detail has asked for it")

	assert(store.put_show(s, "demo-w0z", fixture("show_w0z")[1]))
	result = build(s, "demo-w0z", 60, { show_on_rest = false })
	local from = find(result, "Design")
	eq(
		dump(result):match("Design\n.*"),
		table.concat({
			"Design",
			"A stable door.",
			"",
			"Two halves.",
			"",
			"Acceptance",
			"It shuts.",
			"",
			"Notes",
			"Ask the ]8;;xyard.",
			"",
			"Comments (2)",
			"sam · 1 d ago",
			"  Pine is cheaper.",
			"",
			"alex · 2 h ago",
			"  Oak lasts.",
			"  Get oak.",
		}, "\n")
	)
	assert(from)
	-- What it waits on stands above its texts and is not said again below them.
	local waiting = find(result, "Waiting on")
	assert(waiting and waiting < from, dump(result))
	eq(text_of(result.lines[waiting + 1]), " ◐ demo-e1.2  Pour the slab  alex")
	eq(find(result, "Must complete first"), nil)
end

local function test_detail_list_row_text_wins()
	local rows = fixture("list_all")
	for _, row in ipairs(rows) do
		if row.id == "demo-w0z" then
			row.design, row.updated_at = "From the row.", "2026-12-02T11:00:00Z"
		end
	end
	local s = loaded(rows)
	assert(store.put_show(s, "demo-w0z", fixture("show_w0z")[1]))
	local result = build(s, "demo-w0z")
	assert(find(result, "From the row."))
	eq(find(result, "Acceptance"), nil, "a stale reply does not bring back what the row no longer has")
	assert(find(result, "  Pine is cheaper."), "a stale reply's comments are drawn at once")
end

local function test_detail_followed_unlisted()
	local s = loaded("list_open")
	local result = build(s, "demo-gone", 60)
	eq(dump(result), "demo-gone\nloading…")
	assert(store.put_show(s, "demo-gone", { id = "demo-gone", title = "Old one", status = "closed", notes = "N." }))
	result = build(s, "demo-gone", 60)
	assert(find(result, "Old one") and find(result, "N."), dump(result))
end

local function test_detail_not_loaded_rel()
	local s = loaded("list_open")
	s.blocked_by["demo-w0z"] = { "demo-gone" }
	local result = build(s, "demo-w0z")
	local at, line = find(result, "   demo-gone  not loaded")
	assert(at, dump(result))
	eq(line[1].style, "dim")
	assert(store.put_show(s, "demo-gone", { id = "demo-gone", title = "Old one", status = "closed" }))
	result = build(s, "demo-w0z")
	assert(find(result, " ✓ demo-gone  Old one"), dump(result))
end

local function test_detail_link_targets()
	local url = "https://example.com/plan"
	local s = loaded({
		{ id = "a", title = "A", description = "See [the whole plan](" .. url .. ")." },
		{
			id = "b",
			title = string.rep("long ", 20),
			dependencies = { { issue_id = "b", depends_on_id = "a", type = "blocks" } },
		},
	})
	local result = build(s, "a", 16)
	local first = find(result, "See the whole")
	eq(#result.links, 3)
	local one, two, rel = result.links[1], result.links[2], result.links[3]
	eq(one.url, url)
	eq(one.line, first)
	eq(one.x1 .. "-" .. one.x2, "5-13")
	eq(two.line, first + 1)
	eq(two.x1 .. "-" .. two.x2, "1-4")
	eq(rel.id, "b")
	eq(rel.x1 .. "-" .. rel.x2, "2-16")
	eq(text_of(result.lines[rel.line]), " ○ b  long long…")
end

local function test_detail_same_text_other_width()
	local body = string.rep("word ", 12)
	local s = loaded({ { id = "a", title = "A", description = body, comment_count = 1 } })
	assert(store.put_show(s, "a", { id = "a", title = "A", comment_count = 1, comments = { { text = body } } }))
	local result = build(s, "a", 30)
	for _, line in ipairs(result.lines) do
		assert(rex.text.width(text_of(line)) <= 30, dump(result))
	end
end

local function test_detail_cache_key()
	local s = loaded("list_all")
	local render, calls = markdown.render, 0
	markdown.render = function(...)
		calls = calls + 1
		return render(...)
	end
	local function renders(width, opts)
		local before = calls
		local result = build(s, "demo-e1.2", width, opts)
		return calls - before, result
	end
	eq(renders(50), 1)
	eq(renders(50), 0)
	eq(renders(40), 1, "width")
	eq(renders(40, { show_on_rest = false }), 1, "show state")
	s.by_id["demo-e1.2"].updated_at = "2026-12-02T11:00:00Z"
	eq(renders(40, { show_on_rest = false }), 1, "updated_at")
	s.by_id["demo-e1.2"].comment_count = 3
	eq(renders(40, { show_on_rest = false }), 1, "comment_count")
	-- What is not in the key is never stale: ages, relations, and new text under an old key.
	s.by_id["demo-e1"].title = "Renamed"
	s.by_id["demo-e1.2"].description = "Changed."
	local n, result = renders(40, { show_on_rest = false, now = NOW + 86400 })
	eq(n, 1)
	assert(find(result, "Changed.") and find(result, " ○ demo-e1  Renamed"), dump(result))
	assert(dump(result):find("updated 1 d ago", 1, true))
	markdown.render = render
end

local function waits(id, on)
	return { issue_id = id, depends_on_id = on, type = "blocks" }
end

local function test_waiting_on_above_the_description()
	local s = loaded("list_open")
	s.by_id["demo-e1.3"].description = "Studs at 400."
	local result = build(s, "demo-e1.3", 60)
	local heading, line = find(result, "Waiting on")
	assert(heading, dump(result))
	eq(line[1].style, "heading")
	local updated
	for i, one in ipairs(result.lines) do
		updated = updated or text_of(one):find("updated 2 h ago", 1, true) and i
	end
	assert(updated and heading > updated, dump(result))
	assert(heading < find(result, "Description"), dump(result))
	assert(heading < find(result, "Part of"), dump(result))
	eq(text_of(result.lines[heading - 1]), "")
	eq(text_of(result.lines[heading + 1]), " ◐ demo-e1.2  Pour the slab  alex")
	eq(text_of(result.lines[heading + 2]), "")
	-- Nothing of it for an issue that waits on nothing.
	eq(find(build(s, "demo-e1.2", 60), "Waiting on"), nil)
end

local function test_waiting_on_indents()
	local s = loaded({
		{ id = "a", title = "A", dependencies = { waits("a", "b") } },
		{ id = "b", title = "B", assignee = "sam", dependencies = { waits("b", "c") } },
		{ id = "c", title = "C" },
	})
	s.blocked_by = {}
	local result = build(s, "a")
	local heading = find(result, "Waiting on")
	eq(text_of(result.lines[heading + 1]), " ○ b  B  sam")
	eq(text_of(result.lines[heading + 2]), "   ○ c  C")
	-- One that bd names and the snapshot does not hold.
	s.blocked_by = { c = { "far" } }
	result = build(s, "a")
	local at, line = find(result, "       far  not loaded")
	eq(at, heading + 3, dump(result))
	eq(line[1].style, "dim")
end

local function test_waiting_on_lines_are_targets()
	local s = loaded({
		{ id = "p", title = "P" },
		{ id = "a", title = "A", parent = "p", dependencies = { waits("a", "b") } },
		{ id = "b", title = "B", dependencies = { waits("b", "c") } },
		{ id = "c", title = "C" },
	})
	s.blocked_by = {}
	local result = build(s, "a")
	local heading = find(result, "Waiting on")
	eq(#result.links, 3)
	local one, two, parent = result.links[1], result.links[2], result.links[3]
	eq(one.id .. " " .. one.line, "b " .. heading + 1)
	eq(one.x1 .. "-" .. one.x2, "2-7")
	eq(two.id .. " " .. two.line, "c " .. heading + 2)
	eq(two.x1 .. "-" .. two.x2, "4-9")
	eq(parent.id, "p")
	assert(parent.line > two.line)
end

local function test_waiting_on_cuts_the_title_first()
	local s = loaded("list_open")
	s.by_id["demo-e1.2"].title = "Pour the slab before the frost comes"
	local result = build(s, "demo-e1.3", 30)
	local value = text_of(result.lines[find(result, "Waiting on") + 1])
	eq(value, " ◐ demo-e1.2  Pour the …  alex")
	eq(rex.text.width(value), 30)
	-- With no room for both, the line is still no wider than the pane.
	local narrow = build(s, "demo-e1.3", 8)
	value = text_of(narrow.lines[narrow.links[1].line])
	eq(value, " ◐ demo…")
end

local function test_waiting_on_shows_a_link()
	local s = loaded("list_open")
	local result = build(s, "demo-e1.3", 60, { links = { ["demo-e1.2"] = { label = "slab crew" } } })
	local at = find(result, "Waiting on") + 1
	eq(text_of(result.lines[at]), " ◐ demo-e1.2  Pour the slab  ↗ slab crew")
	result = build(s, "demo-e1.3", 60, { links = { ["demo-e1.2"] = { label = "slab crew", gone = true } } })
	eq(text_of(result.lines[at]), " ◐ demo-e1.2  Pour the slab  ↗ gone")
	result = build(s, "demo-e1.3", 60, { links = { ["demo-w0z"] = { label = "door" } } })
	eq(text_of(result.lines[at]), " ◐ demo-e1.2  Pour the slab  alex", "another issue's link")
end

local function test_must_complete_first_keeps_the_rest()
	local s = loaded("list_open")
	eq(find(build(s, "demo-e1.3"), "Must complete first"), nil)
	local result = build(s, "demo-d1")
	eq(find(result, "Waiting on"), nil)
	local at = find(result, "Must complete first")
	assert(at, dump(result))
	eq(text_of(result.lines[at + 1]), "   demo-x9  not loaded")
	result = build(loaded("list_all"), "demo-d1")
	eq(find(result, "Waiting on"), nil)
	at = find(result, "Must complete first")
	assert(at, dump(result))
	eq(text_of(result.lines[at + 1]):match("^ ✓ demo%-x9  "), " ✓ demo-x9  ", dump(result))
	-- An open one and a closed one: each under its own heading.
	s = loaded({
		{ id = "a", title = "A", dependencies = { waits("a", "b"), waits("a", "c") } },
		{ id = "b", title = "B" },
		{ id = "c", title = "C", status = "closed" },
	})
	s.blocked_by = {}
	eq(
		dump(build(s, "a")):match("\n\n(.*)"),
		table.concat({ "Waiting on", " ○ b  B", "", "Must complete first", " ✓ c  C" }, "\n")
	)
end

local function test_waiting_on_fork()
	local s = loaded({
		{ id = "a", title = "A", dependencies = { waits("a", "b"), waits("a", "c") } },
		{ id = "b", title = "B", dependencies = { waits("b", "d") } },
		{ id = "c", title = "C" },
		{ id = "d", title = "D" },
	})
	s.blocked_by = {}
	local result = build(s, "a")
	local heading = find(result, "Waiting on")
	eq(text_of(result.lines[heading + 1]), " ○ b  B")
	eq(text_of(result.lines[heading + 2]), " ○ c  C")
	eq(result.lines[heading + 3], nil, "nothing deeper")
	eq(#result.links, 2)
end

test_detail_section_order()
test_detail_empty_and_narrow()
test_detail_head_without_the_id()
test_detail_people_and_marks()
test_detail_ready_mark()
test_detail_loading_then_loaded()
test_detail_list_row_text_wins()
test_detail_followed_unlisted()
test_detail_not_loaded_rel()
test_detail_link_targets()
test_detail_same_text_other_width()
test_detail_cache_key()
test_waiting_on_above_the_description()
test_waiting_on_indents()
test_waiting_on_lines_are_targets()
test_waiting_on_cuts_the_title_first()
test_waiting_on_shows_a_link()
test_must_complete_first_keeps_the_rest()
test_waiting_on_fork()
print("detail_test ok")
