-- Where the selection and the window are in a list of rows. Indices are 1-based and never stored: the selection is a
-- row's key, or false when nothing is selected.

local M = {}

function M.find(rows, key)
	for i, row in ipairs(rows) do
		if row.key == key then
			return i
		end
	end
end

local function clamp(n, low, high)
	return math.max(low, math.min(n, high))
end

-- The first row that can be selected, from `i` in steps of `step`.
local function seek(rows, i, step)
	while rows[i] do
		if rows[i].selectable then
			return i
		end
		i = i + step
	end
end

-- `i` or the nearest selectable row, looking in the `step` direction first.
local function nearest(rows, i, step)
	i = clamp(i, 1, #rows)
	return seek(rows, i, step) or seek(rows, i, -step)
end

-- `delta` selectable rows from `i`, stopping at the ends.
function M.move(rows, i, delta)
	if delta == 0 then
		return nearest(rows, i, 1) or i
	end
	local step = delta > 0 and 1 or -1
	local at = clamp(i, 0, #rows + 1)
	local left = math.abs(delta)
	while left > 0 do
		local found = seek(rows, at + step, step)
		if not found then
			break
		end
		at, left = found, left - 1
	end
	return rows[at] and rows[at].selectable and at or nearest(rows, at, step) or i
end

-- A screenful from `i`, less the one line that stays in view.
function M.page(rows, i, height, dir)
	return nearest(rows, i + dir * math.max(1, height - 1), dir) or i
end

-- The first row to draw so that `i` has `margin` rows around it, without blank rows after the last one.
function M.window(n, i, top, height, margin)
	margin = math.min(margin or 2, math.floor((height - 1) / 2))
	if i then
		top = clamp(top, i + margin - height + 1, i - margin)
	end
	return clamp(top, 1, math.max(1, n - height + 1))
end

-- The selection after the rows were rebuilt. `screen_line` is the line of the window (1 is its first) that the
-- selected row was on; `ours` says that we closed or moved it. A row that someone else took away leaves nothing
-- selected, so a key already on its way cannot act on a neighbour.
function M.reselect(old, new, cursor, top, screen_line, ours)
	local last = math.max(1, #new)
	if cursor then
		local was = M.find(old, cursor)
		local is = M.find(new, cursor)
		if is then
			screen_line = screen_line or was and was - top + 1
			return cursor, screen_line and clamp(is - screen_line + 1, 1, last) or clamp(top, 1, last)
		end
		local taken = ours and was and nearest(new, was, 1)
		if taken then
			return new[taken].key, clamp(top, 1, last)
		end
	end
	return false, clamp(top, 1, last)
end

return M
