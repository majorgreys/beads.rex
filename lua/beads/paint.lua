-- From rows and lines to spans: the columns of a list row, the colours by role, and the selection. A span is what
-- rex.tui.style gives for a text, ready for frame:print. Every colour and attribute on screen comes from ROLES.

local detail = require("beads.detail")
local store = require("beads.store")
local text = require("beads.text")

local M = {}

-- Palette colours 0 to 15, which follow the user's theme: 1 urgent, blocked and errors, 3 warnings, 2 done and ready,
-- 4 the accent. A colour can be { light =, dark = }, one for each kind of theme, and "#rrggbb" where the palette
-- has nothing that will do. The names that markdown.lua and
-- detail.lua give their spans are roles too.
M.ROLES = {
	error = { fg = 1 },
	urgent = { fg = 1, bold = true },
	warn = { fg = { light = "#8a5a00", dark = 3 } }, -- yellow is unreadable on a light theme
	done = { fg = 2 },
	accent = { fg = 4 },
	current = { fg = 4, bold = true },
	link = { fg = 4, underline = true },
	dim = { dim = true },
	bold = { bold = true },
	italic = { italic = true },
	heading = { bold = true },
	code = { bold = true },
	quote = { dim = true },
	high = { bold = true }, -- P1: yellow is too pale to read on a light theme
	blocked = { fg = 1 },
	-- The selection is a pale band behind the row, and the text in it looks as it does in any other row. The band is
	-- a colour of its own and not one of the palette: in many themes no palette colour is near the background.
	selected = { bg = { light = "#e8eef8", dark = "#283040" } },
	unfocused = { bg = { light = "#f2f2f2", dark = "#262626" } },
	edge = { fg = 4, bold = true }, -- the first cell of the selected row, when the list has the focus
	chosen = { reverse = true }, -- the link that the detail has chosen
}

local STATUS_FROM = 80 -- a row this wide has a column for the status word
local TYPE_FROM = 40 -- and one this wide a column for the type
local SECTIONS = {
	["#needs_you"] = "Needs you",
	["#in_progress"] = "In progress",
	["#ready_to_assign"] = "Ready to assign",
	["#blocked"] = "Blocked",
	["#other_open"] = "Other open",
}
local LINKS_KEPT = 200

function M.section_name(key)
	return SECTIONS[key] or key
end

local styles, links, links_kept = {}, {}, 0

-- The style of a role, dimmed or not, under a selection ("selected" or "unfocused") or none.
function M.style(role, dim, selection)
	local key = (role or "") .. (dim and "/dim/" or "//") .. (selection or "")
	local style = styles[key]
	if not style then
		local spec = {}
		for _, name in ipairs({ role or false, dim and "dim" or false, selection or false }) do
			for field, value in pairs(M.ROLES[name] or {}) do
				spec[field] = value
			end
		end
		style = rex.tui.style(spec)
		styles[key] = style
	end
	return style
end

function M.span(value, role, dim, selection)
	return M.style(role, dim, selection)(value)
end

local function link_style(url)
	local style = links[url]
	if not style then
		if links_kept >= LINKS_KEPT then
			links, links_kept = {}, 0
		end
		style = rex.tui.style({ fg = M.ROLES.link.fg, underline = M.ROLES.link.underline, link = url })
		links[url], links_kept = style, links_kept + 1
	end
	return style
end

-- A line of markdown.lua or detail.lua, { { text, style?, link? } }, as spans.
function M.line(line)
	local out = {}
	for i, part in ipairs(line) do
		out[i] = part.link and link_style(part.link)(part.text) or M.span(part.text, part.style)
	end
	return out
end

-- Marks

local MARK_ROLES = { in_progress = "accent", blocked = "error", closed = "done", deferred = "dim" }

local function category_of(issue, s)
	if s then
		return store.category(s, issue.status)
	end
	return detail.MARKS[issue.status] and issue.status or "open"
end

-- The status mark and its role. An open issue that bd calls ready has a mark of its own, in the colour of what
-- can be done: the marks differ by shape, not by colour alone.
local function mark_of(issue, s)
	local category = category_of(issue, s)
	local role = MARK_ROLES[category]
	if category == "open" and s and s.ready[issue.id] then
		return detail.READY, "done"
	end
	return s and detail.mark(s, issue.status) or detail.MARKS[category], role
end

-- Waiting on an open dependency, as bd's blocked set has it, or set to a blocked status. Work in progress is never
-- marked.
local function is_blocked(issue, s)
	local category = category_of(issue, s)
	if category == "blocked" then
		return true
	end
	return s ~= nil and s.blocked_by[issue.id] ~= nil and category ~= "in_progress" and category ~= "closed"
end

local function priority_of(issue)
	local priority = issue.priority or 2
	local role = priority == 0 and "urgent" or priority == 1 and "high" or priority >= 3 and "dim" or nil
	return "P" .. priority, role
end

-- mark(issue, s) and priority(issue): the text and its role, for what is drawn outside a row.
M.mark, M.priority, M.READY = mark_of, priority_of, detail.READY

-- Status mark, `!` when blocked, and priority: `◐ P1`, `○ ! P2`. `s` is the store; without it, by the status alone.
function M.badge(issue, s)
	local mark, mark_role = mark_of(issue, s)
	local priority, priority_role = priority_of(issue)
	local out = { M.span(mark, mark_role), M.span(" ") }
	if is_blocked(issue, s) then
		out[#out + 1] = M.span("!", "blocked")
		out[#out + 1] = M.span(" ")
	end
	out[#out + 1] = M.span(priority, priority_role)
	return out
end

-- Rows

local function pad(value, cells)
	return value .. string.rep(" ", cells - text.width(value))
end

-- Under its parent an ID is cut to what it adds (`.4`); in a narrow list the project's prefix goes too.
local function shown_id(row, opts)
	local id, parent = row.issue.id, row.issue.parent
	if not opts.flat and row.depth > 0 and parent and id:sub(1, #parent + 1) == parent .. "." then
		return id:sub(#parent + 1)
	end
	local prefix = opts.short_ids
	if prefix and #id > #prefix and id:sub(1, #prefix) == prefix then
		return id:sub(#prefix + 1)
	end
	return id
end

-- The type, unless it is the one that issues have by default.
local function shown_type(row, opts)
	local kinds = opts.store and opts.store.types
	local default = kinds and kinds[1] and kinds[1].name or "task"
	return row.issue.type ~= default and row.issue.type or ""
end

local function status_word(row)
	return (row.issue.status:gsub("_", " "))
end

-- How many cells the guides take before the mark.
local function indent(row, opts)
	return opts.flat and 0 or 2 * row.depth
end

-- The widths of the columns that rows[first..last] share at `width`: id_width (with the guides before it),
-- type_width, reason_width and status_width, each 0 for a column that is left out. In Focus (opts.focus) the rows'
-- reasons stand where the type does. As a list gets narrower the status word goes first, then the type or the reason;
-- a narrow list has no ID column either, so every title starts as early as it can.
function M.layout(rows, first, last, width, opts)
	opts = opts or {}
	local layout = { id_width = 0, type_width = 0, reason_width = 0, status_width = 0 }
	local kinds = not opts.narrow and width >= TYPE_FROM
	local words = not opts.narrow and not opts.compact and width >= STATUS_FROM
	for i = first, last do
		local row = rows[i]
		if row and row.issue then
			layout.id_width = math.max(layout.id_width, indent(row, opts) + text.width(shown_id(row, opts)))
			if kinds and opts.focus then
				layout.reason_width = math.max(layout.reason_width, text.width(row.reason and row.reason.text or ""))
			elseif kinds then
				layout.type_width = math.max(layout.type_width, text.width(shown_type(row, opts)))
			end
			if words then
				layout.status_width = math.max(layout.status_width, text.width(status_word(row)))
			end
		end
	end
	-- Keep a working title column before spending cells on a shared type or reason. The row's badge and
	-- detail still communicate the status/relationship when there isn't enough room for its full label.
	local spare = math.max(0, width - layout.id_width - layout.status_width - 12 - 24)
	layout.reason_width = spare >= 6 and math.min(layout.reason_width, spare) or 0
	layout.type_width = spare >= 5 and math.min(layout.type_width, spare) or 0
	return layout
end

-- One row of the list as spans that fill `width` cells. opts: selected, focused (the list has the focus), narrow,
-- short_ids (the project's prefix, to cut off), flat (no fold marks and guides), focus (M.layout's), store, pending
-- (a write for the row is under way), layout (M.layout's, for the rows drawn with this one; without it, the row's
-- own).
function M.row(row, width, opts)
	opts = opts or {}
	local s = opts.store
	local selection = opts.selected and (opts.focused and "selected" or "unfocused") or nil
	local out, used, faded = {}, 0, false
	-- Nothing goes past the width, whatever the row holds.
	local function put(value, role)
		local cells = text.width(value)
		if used >= width then
			return
		elseif used + cells > width then
			value = rex.text.truncate(value, width - used)
			cells = text.width(value)
		end
		if value ~= "" then
			out[#out + 1] = M.span(value, role, faded, selection)
			used = used + cells
		end
	end
	local function done()
		put(string.rep(" ", width - used))
		return out
	end

	-- With the focus, the selected row has an edge: the band alone can be faint in some themes.
	put(selection == "selected" and "▌" or " ", selection == "selected" and "edge" or nil)
	if row.kind == "section" then
		put(M.section_name(row.key) .. " · " .. row.count, "heading")
		if row.folded then
			put(" ▸", "dim")
		end
		return done()
	end
	if not opts.flat then
		local fold = row.kind ~= "run" and row.folded ~= nil
		put(fold and (row.folded and "▸ " or "▾ ") or "  ", "dim")
		put(row.guide or "", "dim")
	end
	if row.kind == "run" then
		put(detail.MARKS.closed .. " " .. row.hidden .. " closed", "dim")
		return done()
	end

	local issue = row.issue
	faded = category_of(issue, s) == "closed" or row.kind == "ancestor" or row.match == false
	local layout = opts.layout or M.layout({ row }, 1, 1, width, opts)
	if opts.pending then
		put("…")
	else
		put(mark_of(issue, s))
	end
	put(" ")
	if layout.status_width > 0 then
		put(pad(status_word(row), layout.status_width) .. "  ")
	end
	local id, blocked = shown_id(row, opts), is_blocked(issue, s)
	if opts.narrow then
		put(id .. " ")
		if blocked then
			put("! ", "blocked")
		else
			put(" ")
		end
	else
		put(pad(id, layout.id_width - indent(row, opts)) .. " ")
		put(blocked and "!" or " ", "blocked")
		put(" ")
	end

	local priority, priority_role = priority_of(issue)
	-- The column left of the priority: the type, or in Focus the reason.
	local kind, kind_role = "", "dim"
	if (layout.reason_width or 0) > 0 then
		local reason = row.reason
		local label = reason and reason.text or ""
		if reason and reason.compact and text.width(label) > layout.reason_width then
			label = reason.compact
		end
		if reason and reason.role == "blocked" and text.width(label) > layout.reason_width then
			label = "" -- better to leave the ! badge than to print an ambiguous blocker ID
		end
		kind, kind_role = pad(text.fit(label, layout.reason_width), layout.reason_width) .. "  ", reason and reason.role
	elseif layout.type_width > 0 then
		kind = pad(text.fit(shown_type(row, opts), layout.type_width), layout.type_width) .. "  "
	end
	local room = width - used - 2 - text.width(kind) - text.width(priority) - 1
	local tag = ""
	if row.folded and (row.hidden or 0) > 0 then
		tag = (opts.narrow and " " or "  ") .. "[+" .. row.hidden .. "]"
		if text.width(tag) >= room then
			tag = ""
		end
	end
	local title, title_role = issue.title, nil
	if row.missing and title == "" then
		title, title_role = "not loaded", "dim"
	end
	title = text.fit(title, math.max(0, room - text.width(tag)))
	put(title, title_role)
	put(tag, "dim")
	put(string.rep(" ", math.max(0, room - text.width(title) - text.width(tag)) + 2))
	put(kind, kind_role)
	put(priority, priority_role)
	return done()
end

return M
