package.path = "lua/?.lua;tests/?.lua;" .. package.path
local F = require("fake_rex")
F.install()
local paint = require("beads.paint")
local store = require("beads.store")
local views = require("beads.views")

local function eq(got, want, what)
	assert(got == want, (what or "") .. ": got\n[" .. tostring(got) .. "]\nwant\n[" .. tostring(want) .. "]")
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
	store.load_list(s, fixture(list or "list_all"))
	store.set_ready(s, fixture("ready"))
	store.set_blocked(s, fixture("blocked"))
	return s
end

local function text_of(spans)
	local parts = {}
	for i, span in ipairs(spans) do
		parts[i] = span.text
	end
	return table.concat(parts)
end

local function starts(got, prefix)
	assert(got:sub(1, #prefix) == prefix, "got\n[" .. got .. "]\nwant it to start with\n[" .. prefix .. "]")
end

local function pad(value, cells)
	return value .. string.rep(" ", cells - rex.text.width(value))
end

-- The sorted style names of the span that holds `piece`.
local function look_of(spans, piece)
	for _, span in ipairs(spans) do
		if span.text:find(piece, 1, true) then
			local names = {}
			for _, name in pairs(span.look) do
				names[#names + 1] = name
			end
			table.sort(names)
			return table.concat(names, " ")
		end
	end
	error("no span holds " .. piece)
end

local function rows_of(s, opts)
	local out = {}
	for _, row in ipairs(views.build(s, opts)) do
		out[row.key] = row
	end
	return out
end

local WIDE = { id_width = 9, type_width = 7, status_width = 0 }

local function test_roles_are_palette_colours()
	local count = 0
	for name, spec in pairs(paint.ROLES) do
		count = count + 1
		for _, key in ipairs({ "fg", "bg" }) do
			local colour = spec[key]
			if type(colour) == "table" then
				for _, one in ipairs({ colour.light, colour.dark }) do
					assert(
						type(one) == "number" and one >= 0 and one <= 15 or tostring(one):match("^#%x%x%x%x%x%x$"),
						name
					)
				end
			else
				assert(colour == nil or type(colour) == "number" and colour >= 0 and colour <= 15, name)
			end
		end
	end
	assert(count > 5)
	eq(paint.ROLES.error.fg, 1)
	eq(paint.ROLES.warn.fg.dark, 3)
	eq(paint.ROLES.warn.fg.light, "#8a5a00", "no yellow on a light theme")
	eq(paint.ROLES.done.fg, 2)
	eq(paint.ROLES.accent.fg, 4)
	eq(paint.ROLES.selected.reverse, nil)
	eq(paint.ROLES.selected.bg.light, "#e8eef8")
	eq(paint.ROLES.high.fg, nil)
end

local function test_row_columns()
	local s = loaded("list_open")
	local rows = rows_of(s, { scope = "open", view = "tree" })
	local function row(key, width, opts)
		opts = opts or {}
		opts.store, opts.layout = s, opts.layout or WIDE
		return text_of(paint.row(rows[key], width or 52, opts))
	end
	eq(
		row("demo-e1"),
		" ▾ ● "
			.. pad("demo-e1", 9)
			.. "   "
			.. pad("Build the garden shed", 21)
			.. "  "
			.. pad("epic", 7)
			.. "  P1 "
	)
	-- A child has its parent's ID cut off, and its guide moves the ID in.
	eq(row("demo-e1.2"), "   ├ ◐ " .. pad(".2", 7) .. "   " .. pad("Pour the slab", 30) .. "  P1 ")
	eq(row("demo-e1.3"), "   ├ ○ " .. pad(".3", 7) .. " ! " .. pad("Frame the walls", 30) .. "  P2 ")
	eq(row("demo-w0z"), "   ○ " .. pad("demo-w0z", 9) .. " ! " .. pad("Choose the door", 21) .. "  feature  P1 ")
	-- A child whose ID is not its parent's and a suffix keeps it whole. Its own fold mark is in the same column.
	eq(row("demo-c2"), " ▾ └ ○ " .. pad("demo-c2", 7) .. "   " .. pad("Loop two", 30) .. "  P4 ")
	-- Cleaned at load, cut here.
	eq(row("demo-h1"), "   ○ " .. pad("demo-h1", 9) .. "   Bad [31mred[0m title…" .. string.rep(" ", 9) .. "  P2 ")
	for _, key in ipairs({ "demo-e1", "demo-e1.3", "demo-h1", "demo-c2" }) do
		for _, width in ipairs({ 30, 52, 71, 120 }) do
			eq(rex.text.width(row(key, width)), width, key .. " at " .. width)
		end
	end
end

-- The widest ID among the rows keeps a space after it, so that `!` never touches it and titles line up.
local function test_blocked_mark_never_touches_the_id()
	local s = loaded("list_open")
	local rows = rows_of(s, { scope = "focus" })
	for _, keys in ipairs({ { "demo-e1.3", "demo-r2" }, { "demo-w0z", "demo-e1.2" } }) do
		local window = { rows[keys[1]], rows[keys[2]] }
		local opts = { store = s, flat = true, focus = true }
		opts.layout = paint.layout(window, 1, 2, 80, opts)
		local blocked, free = text_of(paint.row(window[1], 80, opts)), text_of(paint.row(window[2], 80, opts))
		local id = pad(keys[1], opts.layout.id_width)
		assert(blocked:find(id .. " ! ", 1, true), blocked)
		local at = blocked:find(window[1].issue.title, 1, true)
		eq(
			rex.text.width(free:sub(1, free:find(window[2].issue.title, 1, true) - 1)),
			rex.text.width(blocked:sub(1, at - 1))
		)
	end
end

local function test_columns_drop_by_width()
	local s = loaded("list_open")
	local rows = rows_of(s, { scope = "open", view = "tree" })
	local window = { rows["demo-e1"], rows["demo-e1.2"], rows["demo-s1"] }
	-- Room to spare: the status word has a column after the mark.
	local layout = paint.layout(window, 1, 3, 100, { store = s })
	eq(layout.status_width, 11, "in progress")
	eq(layout.id_width, 7)
	eq(layout.type_width, 4)
	local function row(key, width, opts)
		opts.store = s
		return text_of(paint.row(rows[key], width, opts))
	end
	eq(
		row("demo-e1.2", 100, { layout = layout }),
		"   ├ ◐ in progress  " .. pad(".2", 5) .. "   " .. pad("Pour the slab", 61) .. "  " .. pad("", 4) .. "  P1 "
	)
	starts(row("demo-s1", 100, { layout = layout }), "   ○ review       demo-s1   Check the drawings ")
	-- The list beside the detail has no room for the word; the type stays.
	layout = paint.layout(window, 1, 3, 52, { store = s })
	eq(layout.status_width, 0)
	eq(layout.type_width, 4)
	-- Narrow: no type, no ID column, the project's prefix cut off.
	layout = paint.layout(window, 1, 3, 40, { store = s, narrow = true, short_ids = "demo-" })
	eq(layout.type_width, 0)
	local narrow = { layout = layout, narrow = true, short_ids = "demo-" }
	eq(row("demo-e1", 40, narrow), " ▾ ● e1  " .. pad("Build the garden shed", 26) .. "  P1 ")
	eq(row("demo-e1.2", 40, narrow), "   ├ ◐ .2  " .. pad("Pour the slab", 24) .. "  P1 ")
	eq(row("demo-e1.3", 40, narrow), "   ├ ○ .3 ! " .. pad("Frame the walls", 23) .. "  P2 ")
	eq(row("demo-h1", 40, narrow), "   ○ h1  Bad [31mred[0m title seco…  P2 ")
	-- An ID of another project keeps its prefix.
	starts(row("demo-e1", 40, { layout = layout, narrow = true, short_ids = "other-" }), " ▾ ● demo-e1  Build")
end

local function test_other_rows()
	local s = loaded("list_all")
	local all = rows_of(s, { scope = "all", view = "tree" })
	local opts = { store = s, layout = WIDE }
	-- A folded parent says how many it hides.
	eq(
		text_of(paint.row(all["demo-p1"], 52, opts)),
		" ▸ ● "
			.. pad("demo-p1", 9)
			.. "   "
			.. pad("Paint the fence  [+2]", 21)
			.. "  "
			.. pad("chore", 7)
			.. "  P2 "
	)
	eq(
		text_of(paint.row(all["demo-e1.1"], 52, opts)),
		"   ├ ✓ " .. pad(".1", 7) .. "   " .. pad("Clear the plot", 30) .. "  P2 "
	)
	eq(look_of(paint.row(all["demo-e1.1"], 52, opts), "Clear the plot"), "dim", "closed rows are dim")
	-- A title that has to make room for the count.
	local long = { kind = "issue", key = "demo-p1", issue = {}, depth = 0, guide = "", folded = true, hidden = 12 }
	for key, value in pairs(all["demo-p1"].issue) do
		long.issue[key] = value
	end
	long.issue.title = "Paint the fence and the gate"
	starts(text_of(paint.row(long, 52, opts)), " ▸ ● " .. pad("demo-p1", 9) .. "   Paint the fen…  [+12]  chore")

	-- Flat rows have no fold mark and no guide.
	local ready = views.build(s, { scope = "focus" })
	local flat = { store = s, flat = true, layout = { id_width = 9, type_width = 5, status_width = 0 } }
	eq(text_of(paint.row(ready[1], 40, flat)), pad(" In progress · 1", 40))
	eq(look_of(paint.row(ready[1], 40, flat), "In progress"), "bold")
	eq(
		text_of(paint.row(ready[2], 40, flat)),
		" ◐ demo-e1.2   " .. pad("Pour the slab", 13) .. "  " .. pad("", 5) .. "  P1 "
	)
	eq(text_of(paint.row(ready[3], 40, flat)), pad(" Ready to assign · 5", 40))
	eq(text_of(paint.row(ready[9], 40, flat)), pad(" Blocked · 2", 40))
	eq(text_of(paint.row(ready[12], 40, flat)), pad(" Other open · 6", 40))
	local asked = { kind = "section", key = "#needs_you", count = 3, depth = 0, selectable = true, folded = false }
	eq(text_of(paint.row(asked, 40, flat)), pad(" Needs you · 3", 40))

	-- A run of closed siblings, an ancestor kept for what is under it, and one that is not loaded.
	local run = { kind = "run", key = "#run:demo-e1:demo-e1.1", depth = 1, guide = "├ ", folded = true, hidden = 13 }
	eq(text_of(paint.row(run, 30, opts)), pad("   ├ ✓ 13 closed", 30))
	eq(look_of(paint.row(run, 30, opts), "13 closed"), "dim")
	local open = loaded("list_open")
	store.load_list(open, { { id = "demo-k1.1", title = "Orphan", parent = "demo-k1" } })
	local orphan = views.build(open, { scope = "open", view = "tree" })
	eq(orphan[1].missing, true)
	starts(text_of(paint.row(orphan[1], 40, { store = open })), " ▾ ✓ demo-k1   not loaded ")
	eq(look_of(paint.row(orphan[1], 40, { store = open }), "not loaded"), "dim")

	-- A write under way takes the place of the mark.
	local pending = { store = s, layout = WIDE, pending = "close" }
	starts(text_of(paint.row(all["demo-d1"], 52, pending)), "   … demo-d1     Order gravel ")
	-- A hit's ancestor that does not match the search is dim.
	local search = rows_of(s, { scope = "all", view = "tree", query = "slab" })
	eq(search["demo-e1"].match, false)
	eq(look_of(paint.row(search["demo-e1"], 52, opts), "Build"), "dim")
	eq(look_of(paint.row(search["demo-e1.2"], 52, opts), "Pour"), "")
end

local function test_colours_and_selection()
	local s = loaded("list_open")
	local rows = rows_of(s, { scope = "open", view = "tree" })
	local opts = { store = s, layout = WIDE }
	local slab = paint.row(rows["demo-e1.2"], 52, opts)
	eq(look_of(slab, "◐"), "fg:4", "in progress")
	eq(look_of(slab, "P1"), "bold")
	eq(look_of(paint.row(rows["demo-e1.3"], 52, opts), "!"), "fg:1")
	eq(look_of(paint.row(rows["demo-e1"], 52, opts), "●"), "fg:2", "ready")
	eq(look_of(paint.row(rows["demo-e1.3"], 52, opts), "○"), "", "open, not ready")
	eq(look_of(paint.row(rows["demo-r2"], 52, opts), "P3"), "dim")
	eq(look_of(paint.row(rows["demo-e1"], 52, opts), "epic"), "dim")
	local urgent = { kind = "issue", key = "demo-u", depth = 0, guide = "", hidden = 0 }
	urgent.issue = { id = "demo-u", title = "Fire", status = "blocked", priority = 0, type = "task", labels = {} }
	eq(look_of(paint.row(urgent, 52, opts), "P0"), "bold fg:1")
	-- A blocked status has the open mark, and the ! says it is blocked.
	eq(look_of(paint.row(urgent, 52, opts), "○"), "fg:1")
	eq(look_of(paint.row(urgent, 52, opts), "!"), "fg:1")

	-- The selection is a band across the row that keeps each part's look; with the focus it has an edge.
	local focused = paint.row(rows["demo-e1.2"], 52, { store = s, layout = WIDE, selected = true, focused = true })
	for _, span in ipairs(focused) do
		assert(span.look.bg == "bg:#e8eef8/#283040" and span.look.reverse == nil, span.text)
	end
	eq(text_of(focused):sub(1, 3), "▌")
	eq(look_of(focused, "◐"), "bg:#e8eef8/#283040 fg:4")
	eq(look_of(focused, "P1"), "bg:#e8eef8/#283040 bold")
	eq(look_of(focused, "Pour"), "bg:#e8eef8/#283040")
	local unfocused = paint.row(rows["demo-e1.2"], 52, { store = s, layout = WIDE, selected = true, focused = false })
	for _, span in ipairs(unfocused) do
		assert(span.look.bg == "bg:#f2f2f2/#262626" and span.look.reverse == nil, span.text)
	end
	eq(text_of(unfocused):sub(1, 1), " ")
	eq(look_of(unfocused, "Pour"), "bg:#f2f2f2/#262626")
end

local function test_badge()
	local s = loaded("list_open")
	eq(text_of(paint.badge(s.by_id["demo-e1.2"], s)), "◐ P1")
	eq(text_of(paint.badge(s.by_id["demo-e1.3"], s)), "○ ! P2")
	eq(look_of(paint.badge(s.by_id["demo-e1.3"], s), "!"), "fg:1")
	eq(look_of(paint.badge(s.by_id["demo-e1.2"], s), "P1"), "bold")
	-- Without a store, by the status alone.
	eq(text_of(paint.badge({ id = "x-1", status = "closed", priority = 4 })), "✓ P4")
	-- In-progress work is never marked as blocked.
	s.blocked_by["demo-e1.2"] = { "demo-e1" }
	eq(text_of(paint.badge(s.by_id["demo-e1.2"], s)), "◐ P1")
end

local function test_line_styles()
	local spans = paint.line({
		{ text = "Head", style = "heading" },
		{ text = " plain " },
		{ text = "quiet", style = "dim" },
		{ text = "site", link = "https://example.com/a" },
	})
	eq(text_of(spans), "Head plain quietsite")
	eq(look_of(spans, "Head"), "bold")
	eq(look_of(spans, "plain"), "")
	eq(look_of(spans, "quiet"), "dim")
	eq(look_of(spans, "site"), "fg:4 link:https://example.com/a underline")
end

-- An emoji, a ZWJ family and a combining mark in a title: whatever rex.text.width makes of them, the row is
-- measured with it, so it fills its width and nothing more.
local function test_odd_characters_fill_the_row()
	local s = loaded("list_open")
	local titles = {
		"Ship it 🚀 today",
		"Family 👨‍👩‍👧 photo for the wall",
		"Cafe\204\129 menu, re\204\129sume\204\129 and nai\204\136ve notes",
		("🚀"):rep(40),
		("e\204\129"):rep(60),
		("👨‍👩‍👧"):rep(20),
	}
	for _, title in ipairs(titles) do
		local row = { kind = "issue", key = "demo-o1", depth = 0, guide = "", hidden = 0, selectable = true }
		row.issue = { id = "demo-o1", title = title, status = "open", priority = 2, type = "bug", labels = {} }
		for _, opts in ipairs({ { layout = WIDE }, { narrow = true, short_ids = "demo-" }, { flat = true } }) do
			opts.store = s
			for width = 1, 90 do
				local drawn = text_of(paint.row(row, width, opts))
				eq(rex.text.width(drawn), width, title .. " at " .. width)
			end
			-- With room it is whole, and the priority is where it always is.
			local whole = text_of(paint.row(row, 400, opts))
			assert(whole:find(title, 1, true), title)
			assert(whole:sub(-4) == " P2 ", whole)
		end
	end
end

local function test_section_headings()
	local s = loaded("list_open")
	local row = { kind = "section", key = "#other_open", count = 25, depth = 0, selectable = true, folded = true }
	local function drawn(opts)
		opts.store, opts.flat = s, true
		return paint.row(row, 30, opts)
	end
	eq(text_of(drawn({})), pad(" Other open · 25 ▸", 30))
	eq(look_of(drawn({}), "▸"), "dim")
	row.folded = false
	eq(text_of(drawn({})), pad(" Other open · 25", 30))
	eq(look_of(drawn({}), "Other open"), "bold")

	local focused = drawn({ selected = true, focused = true })
	eq(text_of(focused), pad("▌Other open · 25", 30))
	eq(look_of(focused, "▌"), "bg:#e8eef8/#283040 bold fg:4")
	local unfocused = drawn({ selected = true, focused = false })
	eq(text_of(unfocused), pad(" Other open · 25", 30))
	for _, span in ipairs(unfocused) do
		eq(span.look.bg, "bg:#f2f2f2/#262626", span.text)
	end
end

local function test_focus_reason_column()
	local s = loaded("list_open")
	local rows = views.build(s, { scope = "focus" })
	local by_key = {}
	for _, row in ipairs(rows) do
		by_key[row.key] = row
	end
	local opts = { store = s, flat = true, focus = true }
	local layout = paint.layout(rows, 1, #rows, 58, opts)
	eq(layout.type_width, 0, "no type column")
	eq(layout.reason_width, 13, "epic · 3 open")
	opts.layout = layout
	local function row(key)
		return paint.row(by_key[key], 58, opts)
	end
	local function line(mark, id, blocked, title, reason, priority)
		return " "
			.. mark
			.. " "
			.. pad(id, 9)
			.. " "
			.. blocked
			.. " "
			.. pad(title, 23)
			.. "  "
			.. pad(reason, 13)
			.. "  "
			.. priority
			.. " "
	end
	eq(text_of(row("demo-e1.2")), line("◐", "demo-e1.2", " ", "Pour the slab", "alex", "P1"))
	eq(text_of(row("demo-e1.3")), line("○", "demo-e1.3", "!", "Frame the walls", "← demo-e1.2", "P2"))
	eq(text_of(row("demo-r2")), line("●", "demo-r2", " ", "Clean the gutters", "", "P3"))
	eq(look_of(row("demo-e1.3"), "← demo-e1.2"), "fg:1")
	eq(look_of(row("demo-e1.2"), "alex"), "dim")
	opts.layout = paint.layout(rows, 1, #rows, 52, opts)
	eq(opts.layout.reason_width, 7, "ordinary titles keep their budget at 52 columns")
	assert(text_of(paint.row(by_key["demo-e1.3"], 52, opts)):find("← e1.2", 1, true))
	-- Alone, a row lays itself out.
	opts.layout = nil
	starts(text_of(row("demo-r1")), " ● demo-r1   Fix the water butt")
	assert(text_of(row("demo-r1")):find("  bug  P2 $"))

	eq(paint.layout(rows, 1, #rows, 40, opts).reason_width, 0)
	eq(paint.layout(rows, 1, #rows, 39, opts).reason_width, 0)
	local narrow = { store = s, flat = true, focus = true, narrow = true }
	eq(paint.layout(rows, 1, #rows, 52, narrow).reason_width, 0)
	assert(not text_of(paint.row(by_key["demo-e1.2"], 39, opts)):find("alex"))
	assert(not text_of(paint.row(by_key["demo-e1.2"], 52, narrow)):find("alex"))
	-- Outside Focus nothing changes.
	local other = paint.layout(rows, 1, #rows, 52, { store = s, flat = true })
	eq(other.reason_width, 0)
	eq(other.type_width, 7)
end

test_roles_are_palette_colours()
test_row_columns()
test_blocked_mark_never_touches_the_id()
test_columns_drop_by_width()
test_other_rows()
test_colours_and_selection()
test_badge()
test_line_styles()
test_odd_characters_fill_the_row()
test_focus_reason_column()
test_section_headings()
print("paint ok")
