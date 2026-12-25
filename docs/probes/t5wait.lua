-- Probe (throwaway): h:wait(seconds) in a plugin-level callback, kill("SIGKILL"), and leaving
-- the callback while the command still runs.
local working, slices, out, last, helper, abandon, runs, after_abandon, mode = false, 0, 0, nil, nil, false, 0, 0, "stubborn"
local SCRIPTS = {
	stubborn = 'trap "" TERM; while :; do echo tick; sleep 1; done',
	-- The shell dies on TERM; its child ignores it and keeps the stdout pipe open.
	child = '(trap "" TERM; while :; do sleep 1; done) & while :; do echo tick; sleep 1; done',
}
local function work()
	runs = runs + 1
	local h, err = rex.exec.start({ "sh", "-c", SCRIPTS[mode] }, {
		timeout = math.huge, stdin = true,
		stdout = function() out = out + 1 end,
	})
	helper = h
	if not h then last = { start_error = tostring(err) }; working = false; return end
	local t0 = rex.time.monotonic()
	while true do
		local ok, r, e = pcall(h.wait, h, 1)
		if not ok then last = { error = tostring(r) }; break end
		if r then last = { r = r, waited = rex.time.monotonic() - t0 }; break end
		slices = slices + 1
		last = { nil_with = tostring(e) }
		if abandon then
			abandon = false
			last = { abandoned_at = rex.time.monotonic() - t0, running = h:running() }
			rex.after(0, function() after_abandon = after_abandon + 1; working = false end)
			return
		end
	end
	helper, working = nil, false
end
return rex.block_type({
	name = "yt.probe5.wait",
	title = "t5 wait",
	create = function(self) end,
	draw = function(self, frame) frame:print(1, 1, "t5 wait") end,
	methods = {
		begin = { title = "Begin", args = { mode = "string" }, run = function(self, a)
			if working then return { started = false } end
			working, mode, slices, out = true, a.mode, 0, 0
			rex.after(0, work)
			return { started = true }
		end },
		ping = { title = "Ping", run = function(self)
			return { slices = slices, out = out, last = last, runs = runs, after_abandon = after_abandon, working = working,
				running = helper and helper:running() or false }
		end },
		term = { title = "Term", run = function(self) helper:kill(); return { ok = true } end },
		kill9 = { title = "Kill 9", run = function(self) local ok, a, b = pcall(helper.kill, helper, "SIGKILL"); return { ok = ok, a = tostring(a), b = tostring(b) } end },
		abandon = { title = "Abandon", run = function(self) abandon = true; return { ok = true } end },
	},
})
