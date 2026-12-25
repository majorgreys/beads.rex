-- Markdown-lite: issue text to wrapped lines of styled spans. A span is {text, style?, link?}, a line an array of
-- spans. Each line of the source stays a line; what is not understood stays as written.

local text = require("beads.text")

local M = {}

-- Longer lines are not searched for inline marks, which costs the square of the length on hostile text.
local INLINE_LIMIT = 4000

local function add(out, value, style, link)
	if value == "" then
		return
	end
	local last = out[#out]
	if last and last.style == style and last.link == link then
		last.text = last.text .. value
	else
		out[#out + 1] = { text = value, style = style, link = link }
	end
end

-- Inline marks

local function allowed(url)
	local lower = url:lower()
	return not url:find("%s") and (lower:find("^https?://") or lower:find("^mailto:")) ~= nil
end

-- `[label](url)` with its "[" at `at`: label, url and the position of the ")".
local function link_at(s, at)
	local label = s:match("^%b[]", at)
	if not label then
		return
	end
	local target = s:match("^%b()", at + #label)
	if not target then
		return
	end
	local url = target:sub(2, -2):gsub('%s+"[^"]*"$', "")
	return label:sub(2, -2), url:match("^%s*(.-)%s*$"), at + #label + #target - 1
end

-- The next run of exactly `run` from `from`.
local function code_end(s, run, from)
	while true do
		local first, last = s:find("`+", from)
		if not first then
			return
		end
		if last - first + 1 == #run then
			return first, last
		end
		from = last + 1
	end
end

local function wordy(char)
	return char:find("^[%w\128-\255]") ~= nil
end

-- Where the emphasis opened by `mark` at `at` closes.
local function emphasis_end(s, mark, at)
	local from = at + #mark
	if s:find("^%s", from) or from > #s then
		return
	end
	if mark:sub(1, 1) == "_" and wordy(s:sub(at - 1, at - 1)) then
		return
	end
	local search = from + 1
	while true do
		local found = s:find(mark, search, true)
		if not found then
			return
		end
		local before, after = s:sub(found - 1, found - 1), s:sub(found + #mark, found + #mark)
		local doubled = mark == "*" and (before == "*" or after == "*")
		if not before:find("%s") and not doubled and not (mark:sub(1, 1) == "_" and wordy(after)) then
			return found
		end
		search = found + 1
	end
end

-- `style` is what the surroundings give; code overrides it, bold and italic only fill its absence.
local function inline(s, style, link, out)
	if #s > INLINE_LIMIT then
		add(out, s, style, link)
		return out
	end
	local i = 1
	while i <= #s do
		local at = s:find("[\\`%*_%[!]", i)
		add(out, s:sub(i, (at or #s + 1) - 1), style, link)
		if not at then
			break
		end
		local char = s:sub(at, at)
		if char == "\\" and s:find("^%p", at + 1) then
			add(out, s:sub(at + 1, at + 1), style, link)
			i = at + 2
		elseif char == "`" then
			local run = s:match("^`+", at)
			local first, last = code_end(s, run, at + #run)
			if first then
				local code = s:sub(at + #run, first - 1)
				add(out, code:match("^ (.*) $") or code, "code", link)
				i = last + 1
			else
				add(out, run, style, link)
				i = at + #run
			end
		elseif char == "[" or s:find("^!%[", at) then
			local label, url, last = link_at(s, char == "[" and at or at + 1)
			if label and allowed(url) then
				local parts = inline(label, style, url, {})
				local plain = {}
				for _, part in ipairs(parts) do
					add(out, part.text, part.style, part.link)
					plain[#plain + 1] = part.text
				end
				if #parts == 0 then
					add(out, url, style, url)
				elseif table.concat(plain) ~= url then
					add(out, " (" .. url .. ")", style, link)
				end
				i = last + 1
			else
				-- A target that may not be followed is left in sight, as written.
				last = last or at
				add(out, s:sub(at, last), style, link)
				i = last + 1
			end
		elseif char == "*" or char == "_" then
			local mark = s:sub(at + 1, at + 1) == char and char .. char or char
			local found = emphasis_end(s, mark, at)
			if found then
				inline(s:sub(at + #mark, found - 1), style or (#mark == 2 and "bold" or "italic"), link, out)
				i = found + #mark
			else
				add(out, mark, style, link)
				i = at + #mark
			end
		else
			add(out, char, style, link)
			i = at + 1
		end
	end
	return out
end

-- Wrapping

local function chars(s)
	return s:gmatch("[^\128-\191][\128-\191]*")
end

-- Runs of spaces and words; a word can cross spans.
local function chunks(spans)
	local out = {}
	for _, span in ipairs(spans) do
		for blank, word in span.text:gmatch("( *)([^ ]*)") do
			for _, part in ipairs({ { blank, true }, { word, false } }) do
				local value, space = part[1], part[2]
				if value ~= "" then
					local last = out[#out]
					if not last or last.space ~= space then
						last = { space = space, width = 0 }
						out[#out + 1] = last
					end
					last[#last + 1] = { text = value, style = span.style, link = span.link }
					last.width = last.width + text.width(value)
				end
			end
		end
	end
	return out
end

-- `spans` wrapped to `width` cells. `first` and `rest` are the spans that start the first and the following lines.
-- A word longer than a line is cut between characters; a wide character is never cut.
function M.wrap(spans, width, first, rest)
	first, rest = first or {}, rest or first or {}
	local lines, line, used, filled, pending = {}, nil, 0, false, nil

	local function start(prefix)
		line, used, filled = {}, 0, false
		for _, span in ipairs(prefix) do
			add(line, span.text, span.style, span.link)
			used = used + text.width(span.text)
		end
	end
	local function flush()
		lines[#lines + 1] = line
		start(rest)
	end
	local function put(chunk)
		for _, piece in ipairs(chunk) do
			add(line, piece.text, piece.style, piece.link)
		end
		used = used + chunk.width
	end

	start(first)
	for _, chunk in ipairs(chunks(spans)) do
		if chunk.space then
			-- Kept until a word follows: inside a line, or as the indentation of the first.
			pending = (filled or #lines == 0) and chunk or nil
		else
			if used + (pending and pending.width or 0) + chunk.width > width then
				if filled then
					flush()
				end
				pending = nil
			end
			if pending then
				put(pending)
				pending = nil
			end
			if used + chunk.width <= width then
				put(chunk)
				filled = true
			else
				for _, piece in ipairs(chunk) do
					for char in chars(piece.text) do
						local cells = text.width(char)
						if filled and used + cells > width then
							flush()
						end
						add(line, char, piece.style, piece.link)
						used, filled = used + cells, true
					end
				end
			end
		end
	end
	if filled or #lines == 0 then
		lines[#lines + 1] = line
	end
	return lines
end

-- A line of code keeps its spaces and is cut wherever it is full.
local function cut(value, width)
	local lines, line, used = {}, "", 0
	for char in chars(value) do
		local cells = text.width(char)
		if line ~= "" and used + cells > width then
			lines[#lines + 1] = { { text = line, style = "code" } }
			line, used = "", 0
		end
		line, used = line .. char, used + cells
	end
	lines[#lines + 1] = line ~= "" and { { text = line, style = "code" } } or {}
	return lines
end

-- Blocks

local function block(source, width)
	local heading = source:match("^ ? ? ?##?#?#?#?%s+(.*)$")
	if heading then
		return M.wrap(inline(heading, "heading", nil, {}), width)
	end
	local quoted = source:match("^%s*>%s?(.*)$")
	if quoted then
		return M.wrap(inline(quoted, "quote", nil, {}), width, { { text = "│ ", style = "quote" } })
	end
	local indent, marker, item = source:match("^(%s*)([-*+])%s+(.*)$")
	if marker then
		marker = "•"
	else
		indent, marker, item = source:match("^(%s*)(%d+[.)])%s+(.*)$")
	end
	if marker then
		-- Deep nesting gives way to the text.
		local lead = string.rep(" ", math.min(#indent + 1, math.floor(width / 3))) .. marker .. " "
		local hang = string.rep(" ", text.width(lead))
		return M.wrap(inline(item, nil, nil, {}), width, { { text = lead } }, { { text = hang } })
	end
	if source:find("^%s*|") then
		return M.wrap({ { text = source } }, width)
	end
	return M.wrap(inline(source, nil, nil, {}), width)
end

function M.render(value, width)
	local lines, fence, blank = {}, nil, false
	local function emit(more)
		if blank and #lines > 0 then
			lines[#lines + 1] = {}
		end
		blank = false
		for _, line in ipairs(more) do
			lines[#lines + 1] = line
		end
	end
	for source in (value .. "\n"):gmatch("([^\n]*)\n") do
		local mark = source:match("^%s*(```+)") or source:match("^%s*(~~~+)")
		-- A backtick later in the line makes it an inline span, not the opening of a fence.
		if not fence and mark and mark:find("^`") and source:find("`", source:find(mark, 1, true) + #mark, true) then
			mark = nil
		end
		if fence then
			if mark and mark:sub(1, #fence) == fence and source:find("^%s*[`~]+%s*$") then
				fence = nil
			else
				emit(cut(source, width))
			end
		elseif mark then
			fence = mark
		elseif source:find("^%s*$") then
			blank = true
		else
			emit(block(source, width))
		end
	end
	return lines
end

return M
