-- Probe (throwaway): do plugin-level timers run while a plugin-level callback waits on a process?
local helper, working, ticks, afters, chain, last, out = nil, false, 0, 0, 0, nil, 0
local first_tick, started_at
local blocks, cross_hits, own_hits, cross_err, restarts = {}, 0, 0, nil, 0
local function check()
	chain = chain + 1
	if helper then rex.after(1, check) end
end
local function work()
	started_at = rex.time.monotonic()
	local h, err = rex.exec.start({ "sh", "-c", "while read -r l; do echo got; done" }, {
		timeout = math.huge, stdin = true,
		stdout = function() out = out + 1 end,
	})
	helper = h
	if h then
		rex.after(1, check)
		rex.after(2, function() afters = afters + 1 end)
		local ok, r = pcall(h.wait, h)
		last = { ok = ok, r = ok and r or tostring(r), waited = rex.time.monotonic() - started_at }
	else
		last = { start_error = tostring(err) }
	end
	helper = nil
	restarts = restarts + 1
	if restarts < 3 then rex.after(1, work) else working = false end
end
return rex.block_type({
	name = "yt.probe5.t5",
	title = "t5 probe",
	create = function(self) blocks[self.id] = self end,
	close = function(self) blocks[self.id] = nil end,
	draw = function(self, frame) frame:print(1, 1, "t5 probe") end,
	methods = {
		begin = { title = "Begin", run = function(self)
			if working then return { started = false } end
			working = true
			rex.every(1, function() ticks = ticks + 1 end)
			rex.after(0, work)
			return { started = true }
		end },
		ping = { title = "Ping", run = function(self)
			return { helper = helper ~= nil, every_ticks = ticks, after_fired = afters, check_chain = chain, out = out, last = last,
				now = rex.time.monotonic(), started_at = started_at, sleep = type(rex.sleep), random = math.random(0, 65535),
				searchpath = type(package.searchpath), src = debug.getinfo(1, "S").source, id_type = type(self.id) }
		end },
		ask = { title = "Ask", run = function(self) local a, b = helper:write("x\n"); return { a = tostring(a), b = tostring(b) } end },
		cross = { title = "Cross", run = function(self)
			local n = 0
			for id, b in pairs(blocks) do
				if id ~= self.id then
					n = n + 1
					local ok, e = pcall(function() b:after(1, function(blk) cross_hits = cross_hits + 1; blk:redraw() end) end)
					if not ok then cross_err = tostring(e) end
				end
			end
			self:after(1, function() own_hits = own_hits + 1 end)
			return { others = n, cross_err = cross_err }
		end },
		hits = { title = "Hits", run = function(self) return { cross = cross_hits, own = own_hits, cross_err = cross_err, restarts = restarts, helper = helper ~= nil, last = last } end },
		kill = { title = "Kill", run = function(self) helper:kill(); return { killed = true } end },
		closein = { title = "Close stdin", run = function(self) helper:close_stdin(); local a, b = pcall(helper.write, helper, "y\n"); return { a = tostring(a), b = tostring(b) } end },
	},
})
