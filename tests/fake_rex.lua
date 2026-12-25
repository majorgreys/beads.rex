-- A stand-in for the global `rex` table, for tests run under luajit. F.install() puts a fresh one in place:
-- styles, text widths, a clock and timers that the test moves, JSON, and a scripted rex.exec.start. F.grid() is a
-- frame that records what is drawn on it. Drawing behaves as probed on Rex Server 1.1.0-preview.4.

local F = {}

-- Text

local function codepoint(char)
	local code = char:byte(1)
	if code >= 240 then
		code = code % 8
	elseif code >= 224 then
		code = code % 16
	elseif code >= 192 then
		code = code % 32
	end
	for i = 2, #char do
		code = code * 64 + char:byte(i) % 64
	end
	return code
end

local WIDE = {
	{ 0x1100, 0x115F },
	{ 0x2E80, 0xA4CF },
	{ 0xAC00, 0xD7A3 },
	{ 0xF900, 0xFAFF },
	{ 0xFE30, 0xFE4F },
	{ 0xFF00, 0xFF60 },
	{ 0xFFE0, 0xFFE6 },
	{ 0x1F300, 0x1FAFF }, -- emoji
}

local ZWJ, EMOJI_FORM = 0x200D, 0xFE0F

-- Whether a code point takes no cell of its own: a combining mark, a variation selector, the joiner.
local function joins(code)
	return (code >= 0x0300 and code <= 0x036F) or (code >= 0xFE00 and code <= 0xFE0F) or code == ZWJ
end

-- The cells of a cluster, as Rex Server 1.1.0-preview.4 counts them (docs/verified.md, "What the events look like"): those of its
-- first code point, and two when U+FE0F asks for the emoji form.
local function cells_of(cluster)
	local first = cluster:match("^[^\128-\191][\128-\191]*")
	if cluster:find("\239\184\143", 1, true) then
		return 2
	end
	local code = codepoint(first)
	for _, range in ipairs(WIDE) do
		if code >= range[1] and code <= range[2] then
			return 2
		end
	end
	return 1
end

-- The clusters of a text: a code point with the marks that follow it, and with what a joiner ties to it.
local function chars(s)
	local points = {}
	for point in s:gmatch("[^\128-\191][\128-\191]*") do
		points[#points + 1] = point
	end
	local at = 0
	return function()
		at = at + 1
		if not points[at] then
			return nil
		end
		local cluster = { points[at] }
		while points[at + 1] do
			local code = codepoint(points[at + 1])
			if joins(code) then
				cluster[#cluster + 1] = points[at + 1]
				at = at + 1
				if code == ZWJ and points[at + 1] then
					cluster[#cluster + 1] = points[at + 1]
					at = at + 1
				end
			else
				break
			end
		end
		return table.concat(cluster)
	end
end

local function width(s)
	local total = 0
	for char in chars(s) do
		total = total + cells_of(char)
	end
	return total
end

local function truncate(s, cells)
	local kept, used = {}, 0
	for char in chars(s) do
		used = used + cells_of(char)
		if used > cells then
			break
		end
		kept[#kept + 1] = char
	end
	return table.concat(kept)
end

-- Styles. style(text) is a span { text, look }, where a look holds one name per attribute, such as
-- look.bold = "bold" or look.fg = "fg:4", so a later colour replaces an earlier one.

local FLAGS = { "bold", "dim", "italic", "underline", "strikethrough", "reverse" }

local function merge(under, over)
	local look = {}
	for attribute, name in pairs(under) do
		look[attribute] = name
	end
	for attribute, name in pairs(over) do
		look[attribute] = name
	end
	return look
end

local Style = {}
Style.__index = Style

function Style:over(under)
	return setmetatable({ look = merge(under.look, self.look) }, Style)
end

function Style:__call(value)
	if type(value) == "table" then
		return { text = value.text, look = merge(value.look, self.look) }
	end
	return { text = tostring(value), look = self.look }
end

local function style(spec)
	local look = {}
	for _, flag in ipairs(FLAGS) do
		if spec[flag] then
			local variant = flag == "underline" and type(spec[flag]) == "string"
			look[flag] = variant and "underline:" .. spec[flag] or flag
		end
	end
	for _, key in ipairs({ "fg", "bg", "link" }) do
		local value = spec[key]
		if type(value) == "table" then
			value = tostring(value.light) .. "/" .. tostring(value.dark)
		end
		if value then
			look[key] = key .. ":" .. tostring(value)
		end
	end
	return setmetatable({ look = look }, Style)
end

-- The grid. Every frame is a window onto one buffer of cells; a wide character fills a cell and leaves "" in the next.

local Frame = {}
Frame.__index = Frame

local function window(buffer, left, top, w, h)
	return setmetatable({ buffer = buffer, left = left, top = top, width = w, height = h }, Frame)
end

local BLANK = { char = " ", look = {} }

function F.grid(w, h)
	local buffer = {}
	for y = 1, h do
		buffer[y] = {}
		for x = 1, w do
			buffer[y][x] = BLANK
		end
	end
	return window(buffer, 0, 0, w, h)
end

-- Writes one character at buffer column x, blanking what is left of a wide character it cuts in half.
local function put(row, x, char, look, size)
	if row[x].char == "" then
		row[x - 1] = { char = " ", look = row[x - 1].look }
	end
	local after = x + size
	if row[after] and row[after].char == "" then
		row[after] = { char = " ", look = row[after].look }
	end
	row[x] = { char = char, look = look }
	if size == 2 then
		row[x + 1] = { char = "", look = look }
	end
end

-- The spans of print's arguments: strings, numbers, spans, or lists of those.
local function spans(values, count, into)
	for i = 1, count do
		local value = values[i]
		if type(value) ~= "table" then
			assert(type(value) == "string" or type(value) == "number", "cannot print a " .. type(value))
			into[#into + 1] = { text = tostring(value), look = {} }
		elseif value.text then
			into[#into + 1] = value
		else
			spans(value, #value, into)
		end
	end
	return into
end

-- Returns the column after the text, past the edge if the text was clipped, and 1 for a row outside the frame.
function Frame:print(x, y, ...)
	if y < 1 or y > self.height then
		return 1
	end
	local row = self.buffer[self.top + y]
	for _, span in ipairs(spans({ ... }, select("#", ...), {})) do
		-- Text is one line: a newline shows as the replacement character.
		for char in chars((span.text:gsub("\n", "\239\191\189"))) do
			local size = cells_of(char)
			if x >= 1 and x + size - 1 <= self.width then
				put(row, self.left + x, char, span.look, size)
			end
			x = x + size
		end
	end
	return x
end

function Frame:print_right(y, ...)
	local parts = spans({ ... }, select("#", ...), {})
	local total = 0
	for _, span in ipairs(parts) do
		total = total + width(span.text)
	end
	return self:print(self.width - total + 1, y, parts)
end

local function each_cell(frame, change)
	for y = frame.top + 1, frame.top + frame.height do
		for x = frame.left + 1, frame.left + frame.width do
			frame.buffer[y][x] = change(frame.buffer[y][x])
		end
	end
end

-- Restyles the region and keeps its text.
function Frame:apply(over)
	each_cell(self, function(cell)
		return { char = cell.char, look = merge(cell.look, over.look) }
	end)
end

-- Erases the region and styles it.
function Frame:fill(with)
	each_cell(self, function()
		return { char = " ", look = with.look }
	end)
end

local function clamp(n, most)
	return math.max(0, math.min(n, most))
end

function Frame:row(y)
	local inside = y >= 1 and y <= self.height
	return window(self.buffer, self.left, self.top + (inside and y - 1 or 0), self.width, inside and 1 or 0)
end

-- top, rest
function Frame:cut_top(n)
	n = clamp(n, self.height)
	return window(self.buffer, self.left, self.top, self.width, n),
		window(self.buffer, self.left, self.top + n, self.width, self.height - n)
end

-- rest, bottom
function Frame:cut_bottom(n)
	n = self.height - clamp(n, self.height)
	local rest, bottom = self:cut_top(n)
	return rest, bottom
end

-- left, rest
function Frame:cut_left(n)
	n = clamp(n, self.width)
	return window(self.buffer, self.left, self.top, n, self.height),
		window(self.buffer, self.left + n, self.top, self.width - n, self.height)
end

-- rest, right
function Frame:cut_right(n)
	n = self.width - clamp(n, self.width)
	local rest, right = self:cut_left(n)
	return rest, right
end

-- A one-line text field, as rex.tui.field{ text = } gives: field.text, field:key(ev), field:insert(s). The cursor is
-- kept in characters; text that the plugin sets puts it at the end.

local Field = {}
Field.__index = Field

local function split(s)
	local out = {}
	for char in chars(s) do
		out[#out + 1] = char
	end
	return out
end

local function field(spec)
	assert(spec == nil or type(spec) == "table", "rex.tui.field takes a table")
	for name in pairs(spec or {}) do
		assert(name == "text", "rex.tui.field: ignored unknown fields: " .. tostring(name))
	end
	return setmetatable({ text = spec and spec.text or "" }, Field)
end

-- The characters and where the cursor is among them: 0 is before the first.
local function cursor(self)
	local list = split(self.text)
	if self.seen ~= self.text then
		self.seen, self.cursor = self.text, #list
	end
	return list, self.cursor
end

local function set(self, list, at)
	self.text = table.concat(list)
	self.seen, self.cursor = self.text, at
end

function Field:insert(s)
	local list, at = cursor(self)
	for _, char in ipairs(split(s)) do
		at = at + 1
		table.insert(list, at, char)
	end
	set(self, list, at)
end

-- Whether the field took the key.
function Field:key(ev)
	local key, typed = ev.key or "", ev.text
	local list, at = cursor(self)
	local chord = key:find("ctrl+", 1, true) or key:find("alt+", 1, true) or key:find("cmd+", 1, true)
	if key == "backspace" then
		if at > 0 then
			table.remove(list, at)
			set(self, list, at - 1)
		end
	elseif key == "delete" then
		if at < #list then
			table.remove(list, at + 1)
			set(self, list, at)
		end
	elseif key == "left" then
		self.cursor = math.max(0, at - 1)
	elseif key == "right" then
		self.cursor = math.min(#list, at + 1)
	elseif key == "home" or key == "ctrl+a" then
		self.cursor = 0
	elseif key == "end" or key == "ctrl+e" then
		self.cursor = #list
	elseif not chord and typed and typed ~= "" and not typed:find("%c") then
		self:insert(typed)
	elseif key == "space" then
		self:insert(" ")
	else
		return false
	end
	return true
end

local CURSOR = style({ reverse = true })

-- The text on the first row and a reverse-video cell for the cursor; the end that holds the cursor when the text
-- is longer than the frame.
function Frame:field(f)
	local list, at = cursor(f)
	local first = math.max(1, at + 2 - self.width)
	local x = 1
	for i = first, #list do
		x = self:print(x, 1, i == at + 1 and CURSOR(list[i]) or list[i])
	end
	if at == #list then
		self:print(x, 1, CURSOR(" "))
	end
end

local KEY, FAINT = style({ bold = true }), style({ dim = true })
local SEPARATOR = " · "

-- `key label · key label` on the first row. The lowest priority goes first when they do not all fit.
-- hints:at(x, y), in the block's coordinates like a mouse event, returns the key of the hint drawn there: the
-- string, not the hint (docs/verified.md, "What the events look like").
function Frame:hints(list)
	local shown = {}
	for i, hint in ipairs(list) do
		shown[i] = hint
	end
	local function total()
		local cells = 0
		for i, hint in ipairs(shown) do
			cells = cells + width(hint.key) + 1 + width(hint.label) + (i > 1 and width(SEPARATOR) or 0)
		end
		return cells
	end
	while #shown > 0 and total() > self.width do
		local lowest = 1
		for i, hint in ipairs(shown) do
			if (hint.priority or 0) <= (shown[lowest].priority or 0) then
				lowest = i
			end
		end
		table.remove(shown, lowest)
	end
	local x, placed = 1, {}
	for i, hint in ipairs(shown) do
		if i > 1 then
			x = self:print(x, 1, FAINT(SEPARATOR))
		end
		local from = x
		x = self:print(x, 1, KEY(hint.key), " ", FAINT(hint.label))
		placed[#placed + 1] = { from = self.left + from, to = self.left + x - 1, hint = hint }
	end
	local row = self.top + 1
	return {
		at = function(_, column, y)
			for _, place in ipairs(placed) do
				if y == row and column >= place.from and column <= place.to then
					-- F.hint_tables: the hint itself, for a Rex that answers so.
					return F.hint_tables and place.hint or place.hint.key
				end
			end
		end,
	}
end

-- The text on the grid: rows joined by "\n", trailing spaces trimmed.
function F.dump(grid)
	local rows = {}
	for y = grid.top + 1, grid.top + grid.height do
		local row = {}
		for x = grid.left + 1, grid.left + grid.width do
			row[#row + 1] = grid.buffer[y][x].char
		end
		rows[#rows + 1] = table.concat(row):gsub(" +$", "")
	end
	return table.concat(rows, "\n")
end

-- The style names at a cell, sorted; empty for plain text.
function F.styles(grid, x, y)
	local names = {}
	for _, name in pairs(grid.buffer[grid.top + y][grid.left + x].look) do
		names[#names + 1] = name
	end
	table.sort(names)
	return names
end

-- Clock, timers and callbacks. Callbacks run in queues, as in Rex: one for the plugin (rex.after, rex.every) and one
-- for each block (block:after, block:every). A callback that waits on a process holds up its own queue, and no
-- other, until the process ends or the wait's own time is up. When a callback returns, Rex stops the commands it
-- started that still run.

local now, timers, waits, started = 0, {}, {}, {}
local plugin = {}

function F.clock(t)
	now = t
end

function F.advance(dt)
	now = now + dt
end

local function timer(queue, seconds, fn, interval)
	local t = { queue = queue, due = now + seconds, fn = fn, interval = interval, live = true }
	function t.cancel()
		t.live = false
	end
	t.stop = t.cancel
	function t.active()
		return t.live
	end
	timers[#timers + 1] = t
	return t
end

-- Runs a callback of the queue until it returns or waits on a process.
local function run(queue, thread, ...)
	local ok, waited_on = coroutine.resume(thread, ...)
	if not ok then
		error(debug.traceback(thread, tostring(waited_on)), 0)
	end
	if coroutine.status(thread) == "suspended" then
		queue.waiting = true
		waited_on.waiter = { queue = queue, thread = thread }
		waits[#waits + 1] = waited_on
		return
	end
	local still = {}
	for _, process in ipairs(started) do
		if process.thread == thread then
			process.stop()
		else
			still[#still + 1] = process
		end
	end
	started = still
end

-- Runs the callbacks whose process has ended, then the timers that are due, earliest first, each once. A timer
-- whose queue is waiting stays due. A timer made while they run waits for the next call.
function F.fire()
	local waited = waits
	waits = {}
	for _, handle in ipairs(waited) do
		local waiter = handle.waiter
		local timed_out = not handle.done and handle.wait_until and handle.wait_until <= now
		if handle.done or timed_out then
			handle.waiter, handle.wait_until, waiter.queue.waiting = nil, nil, nil
			if timed_out then
				run(waiter.queue, waiter.thread, nil, "timeout")
			else
				run(waiter.queue, waiter.thread, handle.done)
			end
		else
			waits[#waits + 1] = handle
		end
	end
	local due, waiting = {}, {}
	for i, t in ipairs(timers) do
		if t.live and t.due <= now then
			t.order = i
			due[#due + 1] = t
		end
	end
	table.sort(due, function(a, b)
		if a.due ~= b.due then
			return a.due < b.due
		end
		return a.order < b.order
	end)
	for _, t in ipairs(due) do
		if t.live and not t.queue.waiting and not t.queue.closed then
			if t.interval then
				-- Missed ticks are dropped, as Rex drops them.
				t.due = now + t.interval
			else
				t.live = false
			end
			local argument = t.queue == plugin and { origin = "timer" } or t.queue
			run(t.queue, coroutine.create(t.fn), argument)
		end
	end
	for _, t in ipairs(timers) do
		if t.live and not t.queue.closed then
			waiting[#waiting + 1] = t
		end
	end
	timers = waiting
end

-- A block, as far as timers go: its callbacks get the block. Set block.closed and they no longer run.
function F.block(id)
	local block = { id = id, redraws = 0 }
	function block:after(seconds, fn)
		return timer(self, seconds, fn)
	end
	function block:every(seconds, fn)
		assert(seconds > 0, "block:every needs more than zero seconds")
		return timer(self, seconds, fn, seconds)
	end
	function block:redraw()
		self.redraws = self.redraws + 1
	end
	return block
end

-- JSON. null decodes to nil; an empty table encodes as an object, as Rex does.

local ESCAPES = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }

local function utf8_of(code)
	if code < 0x80 then
		return string.char(code)
	end
	local function tail(shift)
		return 0x80 + math.floor(code / shift) % 64
	end
	if code < 0x800 then
		return string.char(0xC0 + math.floor(code / 64), tail(1))
	elseif code < 0x10000 then
		return string.char(0xE0 + math.floor(code / 4096), tail(64), tail(1))
	end
	return string.char(0xF0 + math.floor(code / 262144), tail(4096), tail(64), tail(1))
end

local function parse(text)
	local at = 1
	local function fail(what)
		error({ json = what .. " at byte " .. at }, 0)
	end
	local function skip()
		at = text:match("^[ \t\r\n]*()", at)
	end
	local function take(pattern)
		local found, after = text:match("^(" .. pattern .. ")()", at)
		if found then
			at = after
		end
		return found
	end
	local function hex()
		return tonumber(take("%x%x%x%x") or fail("bad \\u escape"), 16)
	end
	local function string_value()
		local parts = {}
		while true do
			local plain = take('[^"\\%z\1-\31]+')
			if plain then
				parts[#parts + 1] = plain
			elseif take('"') then
				return table.concat(parts)
			elseif take("\\u") then
				local code = hex()
				if code >= 0xD800 and code < 0xDC00 and take("\\u") then
					code = 0x10000 + (code - 0xD800) * 1024 + (hex() - 0xDC00)
				end
				parts[#parts + 1] = utf8_of(code)
			elseif take("\\") then
				local char = ESCAPES[take(".") or ""] or fail("bad escape")
				parts[#parts + 1] = char
			else
				fail("unfinished string")
			end
		end
	end
	local function value()
		skip()
		local result
		if take('"') then
			result = string_value()
		elseif take("{") then
			result = {}
			skip()
			if not take("}") then
				repeat
					skip()
					local key = take('"') and string_value() or fail("expected a key")
					skip()
					if not take(":") then
						fail("expected :")
					end
					result[key] = value()
				until not take(",")
				if not take("}") then
					fail("expected }")
				end
			end
		elseif take("%[") then
			result = {}
			skip()
			if not take("%]") then
				repeat
					local item = value()
					if item ~= nil then
						result[#result + 1] = item
					end
				until not take(",")
				if not take("%]") then
					fail("expected ]")
				end
			end
		elseif take("true") then
			result = true
		elseif take("false") then
			result = false
		elseif not take("null") then
			result = tonumber(take("-?%d+%.?%d*[eE]?[+-]?%d*") or "") or fail("expected a value")
		end
		skip()
		return result
	end
	local result = value()
	if at <= #text then
		fail("text after the value")
	end
	return result
end

local function decode(text)
	local ok, result = pcall(parse, text)
	if ok then
		return result
	end
	return nil, type(result) == "table" and result.json or tostring(result)
end

local function quote(s)
	return '"'
		.. s:gsub('[%z\1-\31"\\]', function(c)
			return (c == '"' or c == "\\") and "\\" .. c or string.format("\\u%04x", c:byte())
		end)
		.. '"'
end

local function write(value, open)
	local kind = type(value)
	if kind == "string" then
		return quote(value)
	elseif kind == "number" or kind == "boolean" then
		return tostring(value)
	end
	assert(kind == "table", "cannot encode a " .. kind)
	assert(not open[value], "cannot encode a table that contains itself")
	open[value] = true
	local count = 0
	for _ in pairs(value) do
		count = count + 1
	end
	local parts, result = {}, nil
	if count > 0 and count == #value then
		for i, item in ipairs(value) do
			parts[i] = write(item, open)
		end
		result = "[" .. table.concat(parts, ",") .. "]"
	else
		for key, item in pairs(value) do
			parts[#parts + 1] = quote(tostring(key)) .. ":" .. write(item, open)
		end
		table.sort(parts)
		result = "{" .. table.concat(parts, ",") .. "}"
	end
	open[value] = nil
	return result
end

local function encode(value)
	local ok, result = pcall(write, value, {})
	if ok then
		return result
	end
	return nil, result
end

-- Processes. A test sets F.exec.script = function(argv, opts) to return the result of each command (code, stdout,
-- stderr, signal, timed_out), or nil and a message for one that cannot start. F.exec.calls records every start.
--
-- A result with live = true is a process that keeps running: wait() holds its callback until the test ends it, and
-- wait(seconds) until then at most, returning nil and "timeout". The test drives it through its entry in
-- F.exec.calls: call.out(piece) and call.err(piece) are its output, call.exit(result) ends it, and
-- call.handle.input is what was written to it. kill() ends it too; with stubborn = true in the result only
-- kill("SIGKILL") does, and with unkillable = true no signal does. The waiting callback goes on at the next
-- F.fire(). A live process still running when the callback that started it returns is stopped: call.stopped.

local function finished(result)
	-- Rex reports -1 for a command that a signal or its timeout ended.
	local ended = result.signal or result.timed_out
	local done = {
		code = result.code or (ended and -1 or 0),
		signal = result.signal,
		stdout = result.stdout or "",
		stderr = result.stderr or "",
		timed_out = result.timed_out or false,
	}
	done.ok = done.code == 0 and not done.timed_out
	return done
end

local function exec()
	local fake = { calls = {} }
	function fake.script()
		return {}
	end
	function fake.start(argv, opts)
		opts = opts or {}
		local call = { argv = argv, opts = opts }
		fake.calls[#fake.calls + 1] = call
		local result, err = fake.script(argv, opts)
		if not result then
			return nil, err
		end
		local live = result.live
		local handle = { input = "", running_now = true }
		call.handle = handle
		local function finish(with)
			if handle.done then
				return
			end
			handle.done, handle.running_now = finished(with), false
		end
		if live and coroutine.running() then
			started[#started + 1] = {
				thread = coroutine.running(),
				stop = function()
					if not handle.done then
						call.stopped = true
						finish({ signal = "SIGKILL" })
					end
				end,
			}
		end
		local function emit(stream, piece)
			assert(not handle.done, "the process has ended")
			assert(type(opts[stream]) == "function", "no " .. stream .. " callback")
			opts[stream](piece)
		end
		function call.out(piece)
			emit("stdout", piece)
		end
		function call.err(piece)
			emit("stderr", piece)
		end
		function call.exit(with)
			assert(live, "only a live process is ended by the test")
			finish(with or {})
		end
		function handle:write(data)
			if not opts.stdin or self.stdin_closed or self.done then
				return nil, "stdin is not open"
			end
			self.input = self.input .. data
			return true
		end
		function handle:close_stdin()
			self.stdin_closed = true
		end
		function handle:kill(signal)
			self.killed = signal or "SIGTERM"
			if not result.unkillable and (self.killed == "SIGKILL" or not result.stubborn) then
				finish({ signal = self.killed })
			end
		end
		function handle:running()
			return self.running_now
		end
		function handle:wait(seconds)
			if not self.done and live then
				assert(coroutine.running(), "waiting on a live process outside a callback")
				self.wait_until = seconds and now + seconds
				return coroutine.yield(self)
			end
			finish(result)
			local done = self.done
			for _, stream in ipairs({ "stdout", "stderr" }) do
				if type(opts[stream]) == "function" then
					if done[stream] ~= "" then
						opts[stream](done[stream])
					end
					done[stream] = ""
				end
			end
			return done
		end
		return handle
	end
	return fake
end

function F.install()
	now, timers, waits, started = 0, {}, {}, {}
	plugin.waiting = nil
	F.exec = exec()
	-- F.fs.real[path] is what rex.fs.realpath gives for a path: another path, or false for one that is not there.
	-- A path that is not named is its own. F.logs holds what rex.log was given, as "level: message".
	F.fs, F.logs = { real = {} }, {}
	F.hint_tables = nil
	rex = {
		fs = {
			realpath = function(path)
				local real = F.fs.real[path]
				if real == false then
					return nil, "no such file or directory"
				end
				return real or path
			end,
		},
		log = function(level, message)
			F.logs[#F.logs + 1] = level .. ": " .. message
		end,
		tui = { style = style, field = field },
		text = { width = width, truncate = truncate },
		time = {
			monotonic = function()
				return now
			end,
		},
		after = function(seconds, fn)
			return timer(plugin, seconds, fn)
		end,
		every = function(seconds, fn)
			assert(seconds > 0, "rex.every needs more than zero seconds")
			return timer(plugin, seconds, fn, seconds)
		end,
		json = { decode = decode, encode = encode },
		exec = {
			start = F.exec.start,
			login_path = function()
				return "/usr/local/bin:/usr/bin:/bin"
			end,
		},
	}
end

return F
