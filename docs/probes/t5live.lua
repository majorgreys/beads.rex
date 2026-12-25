-- Probe (throwaway): helper.lua itself on a real server, with tests/fake_bd.sh as bd.
local helper = require("beads.helper")
helper.set_bd("/tmp/t5-fakebd.sh") -- a copy of tests/fake_bd.sh
local log = {}
return rex.block_type({
	name = "yt.probe5.live",
	title = "t5 live",
	create = function(self) helper.register(self) end,
	close = function(self) helper.unregister(self) end,
	draw = function(self, frame) frame:print(1, 1, "t5 live " .. #log) end,
	methods = {
		ask = { title = "Ask", args = { args = "string", timeout = "number" }, run = function(self, a)
			local argv = {}
			for word in (a.args or ""):gmatch("%S+") do argv[#argv + 1] = word end
			local t0 = rex.time.monotonic()
			local rid = helper.send(self, { cwd = "/tmp", args = argv, timeout = a.timeout or 10,
				on_start = function() log[#log + 1] = { rid = a.args, start = rex.time.monotonic() - t0 } end,
				on_reply = function(block, r) r.rid, r.after = a.args, rex.time.monotonic() - t0; log[#log + 1] = r; block:redraw() end })
			return { rid = rid }
		end },
		log = { title = "Log", run = function(self)
			local s, m = helper.status()
			local out = { status = s, message = m, log = log }
			log = {}
			return out
		end },
		retry = { title = "Retry", run = function(self) helper.retry(); return { ok = true } end },
	},
})
