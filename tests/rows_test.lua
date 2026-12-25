package.path = "lua/?.lua;tests/?.lua;" .. package.path
local rows = require("beads.rows")

local function eq(got, want, what)
	assert(got == want, (what or "") .. ": got " .. tostring(got) .. ", want " .. tostring(want))
end

-- "a b #s c": a word starting with # is a section line.
local function list(words)
	local out = {}
	for key in words:gmatch("%S+") do
		out[#out + 1] = { key = key, selectable = key:sub(1, 1) ~= "#" or key:sub(1, 5) == "#run:" }
	end
	return out
end

local function test_find()
	local r = list("a b c")
	eq(rows.find(r, "b"), 2)
	eq(rows.find(r, "z"), nil)
	eq(rows.find(r, false), nil)
end

local function test_move_skips_sections()
	local r = list("#p a #r b c")
	eq(rows.move(r, 2, 1), 4)
	eq(rows.move(r, 4, -1), 2)
	eq(rows.move(r, 2, -1), 2, "stops at the top")
	eq(rows.move(r, 5, 1), 5, "stops at the bottom")
	eq(rows.move(r, 2, 2), 5, "counts rows that can be selected")
	eq(rows.move(r, 5, -math.huge), 2, "home")
	eq(rows.move(r, 2, math.huge), 5, "end")
	eq(rows.move(r, 1, 0), 2, "off a section line")
	eq(rows.move(r, 9, -1), 5, "past the end")
	eq(rows.move(list(""), 1, 1), 1)
end

local function test_page()
	local r = list("#p a b c d #r e f g h")
	eq(rows.page(r, 2, 4, 1), 5)
	eq(rows.page(r, 3, 4, 1), 7, "over a section line")
	eq(rows.page(r, 9, 4, 1), 10)
	eq(rows.page(r, 5, 4, -1), 2)
	eq(rows.page(r, 3, 4, -1), 2, "stops at the first selectable row")
	eq(rows.page(r, 2, 1, 1), 3, "always moves")
end

local function test_window_margin()
	eq(rows.window(100, 1, 1, 10), 1)
	eq(rows.window(100, 8, 1, 10), 1, "two rows left below")
	eq(rows.window(100, 9, 1, 10), 2)
	eq(rows.window(100, 22, 20, 10), 20)
	eq(rows.window(100, 21, 20, 10), 19)
	eq(rows.window(100, 100, 1, 10), 91, "no blank rows at the end")
	eq(rows.window(5, 5, 4, 10), 1, "a short list starts at the top")
	eq(rows.window(100, 50, 1, 10, 0), 41)
	eq(rows.window(100, 50, 1, 3), 49, "the margin shrinks to fit")
	eq(rows.window(100, 50, 1, 1), 50)
	eq(rows.window(100, nil, 95, 10), 91, "nothing selected")
	eq(rows.window(0, nil, 3, 10), 1)
end

local function test_reselect_same_line()
	local old = list("a b c d e f")
	local cursor, top = rows.reselect(old, list("new1 new2 a b c d e f"), "d", 2, 3)
	eq(cursor, "d")
	eq(top, 4)
	cursor, top = rows.reselect(old, list("d e f"), "d", 2, 3)
	eq(cursor, "d")
	eq(top, 1, "as near as the list allows")
	cursor, top = rows.reselect(old, list("x a b c d"), "d", 2)
	eq(top, 3, "the screen line is taken from the old rows")
end

local function test_reselect_ours_takes_neighbour()
	local old = list("#p a b #r c")
	local cursor, top = rows.reselect(old, list("#p a #r c"), "b", 1, 3, true)
	eq(cursor, "c", "the section line now there is passed over")
	eq(top, 1)
	eq(rows.reselect(list("a b c"), list("a c"), "b", 1, 2, true), "c")
	eq(rows.reselect(list("a b c"), list("a b"), "c", 1, 3, true), "b", "the last row")
	eq(rows.reselect(list("a"), list("#p"), "a", 1, 1, true), false)
	eq(rows.reselect(list("a"), list(""), "a", 1, 1, true), false)
end

local function test_reselect_theirs_false()
	local cursor, top = rows.reselect(list("a b c"), list("a c"), "b", 2, 1, false)
	eq(cursor, false)
	eq(top, 2)
	cursor, top = rows.reselect(list("a b c"), list("a"), false, 3, nil, true)
	eq(cursor, false, "nothing was selected")
	eq(top, 1)
end

test_find()
test_move_skips_sections()
test_page()
test_window_margin()
test_reselect_same_line()
test_reselect_ours_takes_neighbour()
test_reselect_theirs_false()

print("rows ok")
