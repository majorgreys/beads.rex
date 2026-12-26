-- A probe, not part of beads.rex: what a block plugin may do with the session, files and the clipboard on Rex
-- Server 1.1.0-preview.4. Its findings are in docs/verified.md, "Panes, files and the clipboard".
--
-- Load it beside beads.rex in init.lua:
--   rex.plugin({ name = "yt.probe.panes", module = "probes.panes" })
-- with this file at <init.lua's folder>/probes/panes.lua, and open it with the action `probe_panes`
-- (`type = "pane"` for a pane; a popup otherwise). Keys: s l t p f a h e d c, x clears, q closes.

local FLAVOR = "yt.probe.panes.block"
local TERMINAL = "com.superlogical.terminal"

local function now()
	if rex.time and rex.time.now then
		local ok, t = pcall(rex.time.now)
		if ok and type(t) == "number" then
			return t
		end
	end
	return os.clock()
end

local function show(value, depth)
	depth = depth or 0
	if type(value) ~= "table" then
		return type(value) == "string" and ("%q"):format(value) or tostring(value)
	end
	if depth > 2 then
		return "{…}"
	end
	local keys = {}
	for k in pairs(value) do
		keys[#keys + 1] = k
	end
	table.sort(keys, function(a, b)
		return tostring(a) < tostring(b)
	end)
	local out = {}
	for _, k in ipairs(keys) do
		out[#out + 1] = tostring(k) .. "=" .. show(value[k], depth + 1)
	end
	return "{" .. table.concat(out, " ") .. "}"
end

local function say(self, line)
	local lines = self.cache.lines
	lines[#lines + 1] = line
	while #lines > 400 do
		table.remove(lines, 1)
	end
	rex.log("warn", "probe: " .. line)
	self:redraw()
end

-- Runs fn, says what it returned and how long it took.
local function try(self, name, fn)
	local start = now()
	local r = { pcall(fn) }
	local took = (now() - start) * 1000
	if r[1] then
		say(self, ("%s (%.1f ms): %s | err=%s"):format(name, took, show(r[2]), show(r[3])))
	else
		say(self, ("%s (%.1f ms): ERROR %s"):format(name, took, tostring(r[2])))
	end
	return r[1] and r[2] or nil
end

local function session_id(self)
	return self.options and self.options.session_id
end

local function view(self)
	local v = rex.session.view({ session_id = session_id(self) })
	return v
end

-- The window and the layer this block is in, from a view.
local function where(self, v)
	for _, window in ipairs(v and v.windows or {}) do
		for _, layer in ipairs(window.layers or {}) do
			for _, block in ipairs(layer.blocks or {}) do
				if block.block_id == self.id then
					return window, layer
				end
			end
		end
	end
end

-- A terminal in another tab than this block's, from list_blocks.
local function other_terminal(self)
	local v = view(self)
	local mine = where(self, v)
	local list = rex.session.list_blocks({ session_id = session_id(self) })
	for _, b in ipairs(type(list) == "table" and (list.blocks or list) or {}) do
		local flavor = b.flavor or ""
		local window = b.window_id or b.window
		if flavor:find("terminal", 1, true) and (not mine or window ~= mine.window_id) then
			return b.block_id, b
		end
	end
end

local KEYS = {}

KEYS.s = function(self, event)
	local fields = {}
	for _, k in ipairs({ "id", "options", "state" }) do
		fields[k] = self[k]
	end
	say(self, "self: " .. show(fields))
	say(self, "event: " .. show(event))
	try(self, "view{} with no session_id", function()
		return rex.session.view({})
	end)
	try(self, "list_blocks{} with no session_id", function()
		return rex.session.list_blocks({})
	end)
	try(self, "view{session_id = options.session_id}", function()
		return view(self)
	end)
end

KEYS.l = function(self)
	local list = try(self, "list_blocks", function()
		return rex.session.list_blocks({ session_id = session_id(self) })
	end)
	for i, b in ipairs(type(list) == "table" and (list.blocks or list) or {}) do
		say(self, ("  [%d] block_id type=%s %s"):format(i, type(b.block_id), show(b)))
	end
end

KEYS.t = function(self)
	self:after(0, function()
		try(self, "list_blocks from a timer", function()
			return rex.session.list_blocks({ session_id = session_id(self) })
		end)
	end)
	say(self, "timer set; now move the focus away and back to try on.focus")
	self.cache.watch_focus = true
end

KEYS.p = function(self)
	local list = rex.session.list_blocks({ session_id = session_id(self) })
	local start, n = now(), 0
	for _, b in ipairs(type(list) == "table" and (list.blocks or list) or {}) do
		if (b.flavor or ""):find("terminal", 1, true) then
			n = n + 1
			try(self, "process " .. tostring(b.block_id), function()
				local p = rex.block.call(TERMINAL, "process", { session_id = session_id(self), block_id = b.block_id })
				return p and p.foreground and p.foreground.cwd
			end)
		end
	end
	say(self, ("folders of %d terminals: %.1f ms in all"):format(n, (now() - start) * 1000))
end

KEYS.f = function(self)
	local target, entry = other_terminal(self)
	say(self, "target: " .. show(entry))
	if target then
		try(self, "focus_block", function()
			return rex.session.focus_block({ session_id = session_id(self), block_id = target })
		end)
	end
end

KEYS.a = function(self)
	say(self, "rex.client: " .. show(rex.client))
	local target = other_terminal(self)
	if target and rex.client and rex.client.queue then
		try(self, "client.queue focus", function()
			return rex.client.queue({ action = "focus_block", args = { block_id = target } })
		end)
	end
end

-- From a popup: focus a terminal of another tab and put the popup away, in one callback. Each press tries the
-- next way.
local WAYS = {
	{
		"focus, then close_layer",
		function(self, layer, target)
			rex.session.focus_block({ session_id = session_id(self), block_id = target })
			return rex.session.close_layer({ session_id = session_id(self), layer_id = layer })
		end,
	},
	{
		"close_layer, then focus",
		function(self, layer, target)
			rex.session.close_layer({ session_id = session_id(self), layer_id = layer })
			return rex.session.focus_block({ session_id = session_id(self), block_id = target })
		end,
	},
	{
		"focus, then set_layer_state minimized",
		function(self, layer, target)
			rex.session.focus_block({ session_id = session_id(self), block_id = target })
			return rex.session.set_layer_state({ session_id = session_id(self), layer_id = layer, state = "minimized" })
		end,
	},
	{
		"focus, client.queue session.select{window_id}, then minimized",
		function(self, layer, target)
			local _, b = other_terminal(self)
			rex.session.focus_block({ session_id = session_id(self), block_id = target })
			local ok, err = pcall(rex.client.queue, "session.select", { session_id = session_id(self), window_id = b.window_id })
			say(self, "  queue session.select: " .. tostring(ok) .. " " .. tostring(err))
			return rex.session.set_layer_state({ session_id = session_id(self), layer_id = layer, state = "minimized" })
		end,
	},
	{
		"client.queue client.tab.goto{index=1} first, then focus, then minimized",
		function(self, layer, target)
			local ok, err = pcall(rex.client.queue, "client.tab.goto", { index = 1 })
			rex.session.focus_block({ session_id = session_id(self), block_id = target })
			say(self, "  queue client.tab.goto: " .. tostring(ok) .. " " .. tostring(err))
			return rex.session.set_layer_state({ session_id = session_id(self), layer_id = layer, state = "minimized" })
		end,
	},
	{
		"focus a terminal of THIS tab, then minimized",
		function(self, layer)
			local mine = where(self, view(self))
			local list = rex.session.list_blocks({ session_id = session_id(self) })
			local here
			for _, b in ipairs(list.blocks or {}) do
				if (b.flavor or ""):find("terminal", 1, true) and b.window_id == mine.window_id then
					here = b.block_id
				end
			end
			say(self, "  same-tab terminal: " .. tostring(here))
			rex.session.focus_block({ session_id = session_id(self), block_id = here })
			return rex.session.set_layer_state({ session_id = session_id(self), layer_id = layer, state = "minimized" })
		end,
	},
	{
		"focus, client.perform session.select{window_id} on this block's owner, then minimized",
		function(self, layer, target)
			local _, b = other_terminal(self)
			local owner
			for _, x in ipairs(rex.session.list_blocks({}).blocks or {}) do
				if x.block_id == self.id then
					owner = x.owner
				end
			end
			say(self, "  owner: " .. tostring(owner))
			rex.session.focus_block({ block_id = target })
			local r, err = rex.client.perform({
				client_id = owner,
				action = "session.select",
				session_id = session_id(self),
				args = { session_id = session_id(self), window_id = b.window_id },
			})
			say(self, "  perform session.select: " .. show(r) .. " | err=" .. tostring(err))
			return rex.session.set_layer_state({ layer_id = layer, state = "minimized" })
		end,
	},
	{
		"rex.invoke probe_jump from the block, then minimized",
		function(self, layer)
			local ok, r = pcall(rex.invoke, "probe_jump", {})
			say(self, "  invoke probe_jump: " .. tostring(ok) .. " " .. show(r))
			return rex.session.set_layer_state({ layer_id = layer, state = "minimized" })
		end,
	},
	{
		"focus, then self:close()",
		function(self, _, target)
			rex.session.focus_block({ session_id = session_id(self), block_id = target })
			self:close()
		end,
	},
}

KEYS.h = function(self)
	self.state.way = (self.state.way or 0) % #WAYS + 1
	self.state.marker = self.state.marker or ("viewer made at " .. os.date("%H:%M:%S"))
	local way = WAYS[self.state.way]
	local _, layer = where(self, view(self))
	local target = other_terminal(self)
	say(self, ("h way %d: %s (layer %s, target %s, %s)"):format(
		self.state.way,
		way[1],
		show(layer and layer.layer_id),
		show(target),
		self.state.marker
	))
	if layer and target then
		try(self, way[1], function()
			return way[2](self, layer.layer_id, target)
		end)
	end
end

for n = 1, 9 do
	KEYS[tostring(n)] = function(self)
		self.state.way = n - 1
		KEYS.h(self)
	end
end

KEYS.e = function(self)
	try(self, "os.getenv", function()
		return {
			type = type(os.getenv),
			xdg = os.getenv and os.getenv("XDG_STATE_HOME"),
			home = os.getenv and os.getenv("HOME"),
		}
	end)
	try(self, "rex.fs.home_dir", function()
		return rex.fs.home_dir()
	end)
end

KEYS.d = function(self)
	local home = rex.fs.home_dir()
	local dir = home .. "/.local/state/rex-probe-" .. os.time() .. "/a/b"
	local file = dir .. "/links.json"
	try(self, "mkdir two levels", function()
		return rex.fs.mkdir(dir)
	end)
	try(self, "write", function()
		return rex.fs.write(file, '{"probe":true}')
	end)
	try(self, "read", function()
		return rex.fs.read(file)
	end)
	try(self, "exists", function()
		return rex.fs.exists(file)
	end)
	try(self, "remove", function()
		return rex.fs.remove(file)
	end)
end

KEYS.c = function(self)
	local text = "probe " .. os.time()
	try(self, "copy " .. text, function()
		return self:copy(text)
	end)
end

KEYS.x = function(self)
	self.cache.lines = {}
	self:redraw()
end

rex.block_type({
	name = FLAVOR,
	title = "Probe: panes",
	description = "A probe of the session API, files and the clipboard. Not part of beads.rex.",
	options = { session_id = "string?", mode = "string?" },
	create = function(self)
		self.cache.lines = { "probe ready: s l t p f a h e d c · x clear · q close" }
	end,
	draw = function(self, frame)
		local lines = self.cache.lines or {}
		local first = math.max(1, #lines - frame.height + 1)
		for y = first, #lines do
			frame:print(1, y - first + 1, rex.text.truncate(lines[y], frame.width))
		end
	end,
	key = function(self, event)
		rex.log("warn", "probe key event: " .. show(event))
		local name = (type(event.text) == "string" and event.text ~= "") and event.text or event.key
		if name == "q" then
			self:close()
			return true
		end
		local run = KEYS[name]
		if run then
			local ok, err = pcall(run, self, event)
			if not ok then
				rex.log("error", "probe key " .. tostring(name) .. ": " .. tostring(err))
				pcall(say, self, "key " .. tostring(name) .. " failed: " .. tostring(err))
			end
			return true
		end
		return false
	end,
	on = {
		focus = function(self, event)
			if self.cache.watch_focus and event.focused then
				try(self, "list_blocks from on.focus", function()
					return rex.session.list_blocks({ session_id = session_id(self) })
				end)
			end
		end,
	},
})

local function find_popup(window)
	for _, layer in ipairs(window.layers or {}) do
		for _, block in ipairs(layer.kind == "floating" and layer.blocks or {}) do
			if block.flavor == FLAVOR then
				return block.block_id, layer.layer_id
			end
		end
	end
end

-- Actions are declared in init.lua, not in a plugin's module: init.lua calls require("probes.panes_action").
