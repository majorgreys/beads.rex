package.path = "lua/?.lua;tests/?.lua;" .. package.path
local F = require("fake_rex")
F.install()
local markdown = require("beads.markdown")

local function eq(got, want, what)
	assert(got == want, (what or "") .. ": got " .. tostring(got) .. ", want " .. tostring(want))
end

-- One string per line: plain text as it is, a styled span as {style:text}, a linked one as <text|url>.
local function show(lines)
	local out = {}
	for i, line in ipairs(lines) do
		local parts = {}
		for _, span in ipairs(line) do
			local part = span.style and "{" .. span.style .. ":" .. span.text .. "}" or span.text
			parts[#parts + 1] = span.link and "<" .. part .. "|" .. span.link .. ">" or part
		end
		out[i] = table.concat(parts)
	end
	return table.concat(out, "\n")
end

local function renders(text, want, width)
	eq(show(markdown.render(text, width or 60)), want, text)
end

local function test_md_each_construct()
	renders("# The *plan*\n\n\nBody.", "{heading:The plan}\n\nBody.")
	renders("### Deep", "{heading:Deep}")
	renders("#4 is not a heading", "#4 is not a heading")
	renders(
		"- one\n* two\n+ three\n  - nested\n1. first\n12) twelfth",
		table.concat({
			" • one",
			" • two",
			" • three",
			"   • nested",
			" 1. first",
			" 12) twelfth",
		}, "\n")
	)
	renders("> said so\n>again", "{quote:│ said so}\n{quote:│ again}")
	renders("```lua\nlocal  x = **1**\n\n- y\n```\nafter", "{code:local  x = **1**}\n\n{code:- y}\nafter")
	renders("~~~\nopen *to* the end", "{code:open *to* the end}")
	renders("```bd list``` shows them\nmore **text**", "{code:bd list} shows them\nmore {bold:text}")
	renders("~~~ a ` b\nx\n~~~", "{code:x}")
	renders("run `bd list --json` now", "run {code:bd list --json} now")
	renders("`` a ` tick ``", "{code:a ` tick}")
	renders("a **bold** and __also__", "a {bold:bold} and {bold:also}")
	renders("an *italic* and _also_", "an {italic:italic} and {italic:also}")
	renders("**see `x`**", "{bold:see }{code:x}")
	renders("2 * 3 * 4, *.lua and *.md", "2 * 3 * 4, *.lua and *.md")
	renders("snake_case_name and __init__.py", "snake_case_name and {bold:init}.py")
	renders("a lone ` tick and ** stars", "a lone ` tick and ** stars")
	renders("\\*not\\* italic", "*not* italic")
	renders("| a   | **b** |\n|-----|---|", "| a   | **b** |\n|-----|---|")
	renders("one\ntwo", "one\ntwo")
	renders("", "")
	renders("\n\n", "")
end

local function test_md_link_rules()
	local url = "https://example.com/a_(b)"
	renders("[the doc](" .. url .. ")", "<the doc|" .. url .. "> (" .. url .. ")")
	renders("[" .. url .. "](" .. url .. ")", "<" .. url .. "|" .. url .. ">")
	renders("[m](mailto:a@example.com)", "<m|mailto:a@example.com> (mailto:a@example.com)")
	renders("[H](HTTP://x.test)", "<H|HTTP://x.test> (HTTP://x.test)")
	renders('[t](https://x.test "Title")', "<t|https://x.test> (https://x.test)")
	renders("![shot](https://x.test/s.png)", "<shot|https://x.test/s.png> (https://x.test/s.png)")
	renders("**[b](https://x.test)**", "<{bold:b}|https://x.test>{bold: (https://x.test)}")
	for _, text in ipairs({
		"[click](javascript:alert(1))",
		"[f](file:///etc/passwd)",
		"[r](../docs/a.md)",
		"[s](https://x.test/a b)",
		"[no target] (x)",
	}) do
		renders(text, text)
	end
end

local function test_md_wrap_width()
	renders("alpha beta gamma delta", "alpha beta\ngamma\ndelta", 10)
	renders("- alpha beta gamma", " • alpha\n   beta\n   gamma", 9)
	renders("> alpha beta", "{quote:│ alpha}\n{quote:│ beta}", 8)
	renders("abcdefghij", "abcd\nefgh\nij", 4)
	renders("  indented text", "  indented\ntext", 10)
	-- Wide characters take two cells and are never cut.
	renders("漢字漢字漢", "漢字\n漢字\n漢", 5)
	renders("ab 漢字", "ab\n漢字", 5)
	renders("```\nabcdef  g\n```", "{code:abcd}\n{code:ef  }\n{code:g}", 4)
	renders("see **bold words here**", "see {bold:bold}\n{bold:words here}", 10)
	for width = 1, 20 do
		local text = "# 見出し\n- 漢字 [link](https://example.com/long/path) and `code here`\n> q 漢"
		for _, line in ipairs(markdown.render(text, width)) do
			local total = 0
			for _, span in ipairs(line) do
				total = total + rex.text.width(span.text)
			end
			assert(total <= math.max(width, 8), "width " .. width .. ": line of " .. total)
		end
	end
end

test_md_each_construct()
test_md_link_rules()
test_md_wrap_width()
print("markdown_test ok")
