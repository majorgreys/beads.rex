package.path = "lua/?.lua;tests/?.lua;" .. package.path
local F = require("fake_rex")
F.install()
local text = require("beads.text")

local function eq(got, want, what)
	assert(got == want, (what or "") .. ": got " .. tostring(got) .. ", want " .. tostring(want))
end

local function test_clean_hostile()
	eq(text.clean("a\27[31mb\27]8;;x\7c\226\128\174d"), "a[31mb]8;;xcd", "escape, bell and override")
	eq(text.clean_line("a\nb\tc"), "a b  c", "one line")
	eq(text.clean("a\nb\tc\r\n"), "a\nb  c\n", "newlines stay, tabs widen")
	eq(text.clean_line("a\r\nb"), "a  b", "both ends of a CRLF")
	eq(text.clean("a\0b\127c\194\155d\194\133e"), "abcde", "NUL, DEL and C1")
	for code = 170, 174 do
		eq(text.clean("a\226\128" .. string.char(code) .. "b"), "ab", "bidi embedding " .. code)
	end
	for code = 166, 169 do
		eq(text.clean("a\226\129" .. string.char(code) .. "b"), "ab", "bidi isolate " .. code)
	end
	eq(text.clean("\194\27\155"), "", "a C1 put together by a removal")
	eq(text.clean("é … — 日本 \194\160"), "é … — 日本 \194\160", "other text is left alone")
end

local function test_fit()
	eq(text.fit("héllo wörld", 6), "héllo…")
	eq(text.fit("ab", 5), "ab")
	eq(text.fit("abcde", 5), "abcde", "exactly as wide")
	eq(text.fit("abc", 1), "…")
	eq(text.fit("abc", 0), "")
	eq(text.fit("", 0), "")
	local cjk = "日本語のタイトル"
	eq(text.width(cjk), 16)
	for n = 0, 17 do
		assert(text.width(text.fit(cjk, n)) <= n, "too wide at " .. n)
	end
	eq(text.fit(cjk, 6), "日本…", "a wide character is not split")
end

local function test_age()
	eq(text.age(4), "4 s")
	eq(text.age(120), "2 min")
	eq(text.age(3 * 3600), "3 h")
	eq(text.age(5 * 86400), "5 d")
	eq(text.age(0), "0 s")
	eq(text.age(59.9), "59 s")
	eq(text.age(60), "1 min")
	eq(text.age(3599), "59 min")
	eq(text.age(3600), "1 h")
	eq(text.age(86399), "23 h")
	eq(text.age(86400), "1 d")
	eq(text.age(-3), "0 s", "a clock ahead of ours")
end

local function test_plural()
	eq(text.plural(0, "issue"), "0 issues")
	eq(text.plural(1, "issue"), "1 issue")
	eq(text.plural(2, "comment"), "2 comments")
end

local function test_is_list()
	eq(text.is_list({}), true)
	eq(text.is_list({ "a", "b" }), true)
	eq(text.is_list({ "a", nil, "c" }), false)
	eq(text.is_list({ "a", nil, "c", [5] = "e" }), false)
	eq(text.is_list({ "a", n = 1 }), false)
	eq(text.is_list({ [0] = "a" }), false)
end

test_is_list()
test_clean_hostile()
test_fit()
test_age()
test_plural()

print("text ok")
