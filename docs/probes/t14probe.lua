-- Probe (throwaway): a block that records the events Rex hands it, and answers what the smoke test could
-- not see through the viewer. Plugin yt.probe14.t14, module t14probe, beside init.lua.
local function show(value, depth)
	depth = depth or 0
	if type(value) ~= "table" or depth > 3 then
		return type(value) == "string" and value or tostring(value)
	end
	local out = {}
	for k, v in pairs(value) do
		out[tostring(k)] = show(v, depth + 1)
	end
	return out
end

local function facts(names, fn)
	local out = {}
	for _, name in ipairs(names) do
		local ok, a, b = pcall(fn, name)
		out[#out + 1] = { name = name, ok = ok, a = show(a), b = show(b) }
	end
	return out
end

rex.block_type({
	name = "yt.probe14.t14",
	title = "t14",
	description = "Events probe",
	methods = {
		seen = {
			title = "Seen",
			description = "The events since the last call.",
			run = function(self)
				local seen = self.cache.seen or {}
				self.cache.seen = {}
				return {
					events = seen,
					size = self.cache.size,
					hints = self.cache.hints,
					hint_fields = self.cache.hint_fields,
				}
			end,
		},
		widths = {
			title = "Widths",
			description = "rex.text.width of some strings.",
			args = { texts = "any" },
			run = function(_, args)
				return facts(args.texts, function(text)
					return rex.text.width(text), rex.text.truncate(text, 6)
				end)
			end,
		},
		-- What the synchronous runner of bd.lua meets: a bare name on the login PATH, a program that is not
		-- there, a program that outlasts its timeout, and BEADS_DIR with and without env -u.
		exec = {
			title = "Exec",
			description = "rex.exec.start and wait, as bd.lua's sync runner does.",
			args = { argv = "any", timeout = "number?", beads_dir = "string?" },
			run = function(_, args)
				local started = rex.time.monotonic()
				local handle, err = rex.exec.start(args.argv, {
					timeout = args.timeout or 15,
					env = { PATH = rex.exec.login_path(), NO_COLOR = "1", BEADS_DIR = args.beads_dir },
				})
				if not handle then
					return { started = false, err = tostring(err) }
				end
				local waited, done = pcall(handle.wait, handle)
				return {
					started = true,
					waited = waited,
					done = show(done),
					seconds = rex.time.monotonic() - started,
					login_path = rex.exec.login_path(),
				}
			end,
		},
		misc = {
			title = "Misc",
			description = "Small facts.",
			run = function()
				return {
					home_dir = rex.fs and rex.fs.home_dir and rex.fs.home_dir() or "no rex.fs.home_dir",
					empty_style = show({ pcall(rex.tui.style, {}) }),
				}
			end,
		},
	},
	create = function(self)
		self.cache.seen = {}
	end,
	-- Hints on row 3, in a frame that starts in column 5: where does hints:at find them?
	draw = function(self, frame)
		self.cache.size = { width = frame.width, height = frame.height }
		frame:print(1, 1, "t14 probe")
		local _, below = frame:cut_top(2)
		local row = below:cut_top(1)
		local _, rest = row:cut_left(4)
		local drawn = rest:hints({
			{ key = "a", label = "alpha", priority = 3 },
			{ key = "b", label = "beta", priority = 2 },
			{ key = "?", label = "help", priority = 1 },
		})
		local found = {}
		for y = 0, 4 do
			local line = {}
			for x = 0, 30 do
				local ok, hint = pcall(drawn.at, drawn, x, y)
				line[#line + 1] = ok and hint and tostring(hint.key) or (ok and "." or "!")
			end
			found[#found + 1] = "y=" .. y .. " " .. table.concat(line)
		end
		self.cache.hints = found
		self.cache.hint_fields = show(drawn:at(5, 3) or drawn:at(1, 1) or {})
	end,
	key = function(self, event)
		self.cache.seen[#self.cache.seen + 1] = { on = "key", event = show(event) }
		return true
	end,
	on = {
		mouse = function(self, event)
			self.cache.seen[#self.cache.seen + 1] = { on = "mouse", event = show(event) }
		end,
		paste = function(self, event)
			self.cache.seen[#self.cache.seen + 1] = { on = "paste", event = show(event) }
		end,
		focus = function(self, event)
			self.cache.seen[#self.cache.seen + 1] = { on = "focus", event = show(event) }
		end,
	},
})
