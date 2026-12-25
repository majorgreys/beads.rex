-- Strings on their way to the screen: cleaning what bd hands over, measuring, fitting and formatting.

local M = {}

-- Byte patterns, because Rex's Lua has no utf8 library.
local CONTROLS = "[^\32-\126\128-\255]" -- C0 and DEL
local HOSTILE = {
	"\194[\128-\159]", -- C1
	"\226\128[\170-\174]", -- U+202A to U+202E, bidi embeddings and overrides
	"\226\129[\166-\169]", -- U+2066 to U+2069, bidi isolates
}

local function control(c)
	if c == "\n" then
		return c
	end
	return c == "\t" and "  " or ""
end

-- Text that cannot drive the terminal or reorder the line. Newlines stay.
function M.clean(s)
	s = s:gsub(CONTROLS, control)
	-- Again after a removal, which can bring the two halves of another sequence together.
	local removed
	repeat
		removed = 0
		for _, pattern in ipairs(HOSTILE) do
			local n
			s, n = s:gsub(pattern, "")
			removed = removed + n
		end
	until removed == 0
	return s
end

function M.clean_line(s)
	return M.clean((s:gsub("[\r\n]", " ")))
end

function M.width(s)
	return rex.text.width(s)
end

-- At most `cells` wide, ending in … when something was cut.
function M.fit(s, cells)
	if M.width(s) <= cells then
		return s
	end
	if cells < 1 then
		return ""
	end
	return rex.text.truncate(s, cells - 1) .. "…"
end

local AGES = { { 86400, "d" }, { 3600, "h" }, { 60, "min" } }

function M.age(seconds)
	seconds = math.max(0, seconds)
	for _, unit in ipairs(AGES) do
		if seconds >= unit[1] then
			return math.floor(seconds / unit[1]) .. " " .. unit[2]
		end
	end
	return math.floor(seconds) .. " s"
end

function M.plural(n, word)
	return n .. " " .. word .. (n == 1 and "" or "s")
end

-- Whether the table is a plain list: 1 to n with no gap and nothing under a name. ipairs stops at a gap, so
-- an argv with one would be cut short without a word.
function M.is_list(t)
	local all, listed = 0, 0
	for _ in pairs(t) do
		all = all + 1
	end
	for _ in ipairs(t) do
		listed = listed + 1
	end
	return all == listed
end

return M
