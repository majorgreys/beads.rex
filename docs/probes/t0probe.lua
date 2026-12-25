-- Probe (throwaway): a plugin that keeps a helper process running, with methods that answer the questions in
-- docs/verified.md. Plugin `yt.probe3.t0`, installed in ~/.config/rex/t0/ on the test server by rig-install.sh.
local DIR = rex.fs.home_dir() .. "/.config/rex/t0"
local OUT = "/tmp/t0"
-- rex.fs.script_dir(), read while the module loads and again inside a callback (the `where` method).
local SD_OK, SD_AT_LOAD = pcall(rex.fs.script_dir)
-- Other ways a module might learn where it was loaded from.
local MODNAME = ...
local SRC_OK, SRC = pcall(function() return debug.getinfo(1, "S").source end)
local blocks, helper, working, mode, child, last, ready, started = {}, nil, false, "fg", "sleep", nil, false, 0
-- For the restart check: when this plugin process loaded the module, and how often `create` has run in it.
local loaded_at, creates = os.time(), 0
local sub = require("t0.t0sub")

local function work()
	local rest = ""
	ready = false
	local h, err = rex.exec.start({ "sh", DIR .. "/helper-probe.sh", mode, OUT, child }, {
		timeout = math.huge,
		stdin = true,
		env = { PATH = rex.exec.login_path() },
		stdout = function(piece)
			rest = rest .. piece
			while true do
				local line, after = rest:match("^([^\n]*)\n(.*)$")
				if not line then break end
				rest = after
				if line:find("ready", 1, true) then ready = true end
			end
		end,
	})
	helper = h
	started = started + 1
	if h then
		last = h:wait()
	else
		last = { start_error = tostring(err) }
	end
	helper, working = nil, false
end

local function run(argv, opts)
	opts = opts or {}
	opts.timeout = 5
	local h, err = rex.exec.start(argv, opts)
	if not h then return { start_error = tostring(err) } end
	local r = h:wait()
	return { code = r.code, stdout = r.stdout, stderr = r.stderr }
end

return rex.block_type({
	name = "yt.probe3.t0",
	title = "t0 probe",
	create = function(self)
		blocks[self.id] = self
		creates = creates + 1
		-- As the plugin does: the first block to come back starts the helper. Only when the marker file exists,
		-- so the kill probes can start it by hand.
		if rex.fs.exists("/tmp/t0-autostart") and not working then
			mode, child, working = "fg", "sleep", true
			rex.after(0, work)
		end
	end,
	close = function(self) blocks[self.id] = nil end,
	draw = function(self, frame) frame:print(1, 1, "t0 probe; helper " .. tostring(helper ~= nil)) end,
	methods = {
		-- Start the helper in a mode (fg, bg or sig) from a plugin-level rex.after, as the plugin does.
		begin = {
			title = "Begin",
			args = { mode = "string", child = "string" },
			run = function(self, args)
				if working then return { started = false, why = "already working" } end
				mode, child, working, last = args.mode or "fg", args.child or "sleep", true, nil
				rex.after(0, work)
				return { started = true, mode = mode }
			end,
		},
		ping = {
			title = "Ping",
			run = function(self)
				return {
					helper = helper ~= nil,
					running = helper and helper:running() or false,
					ready = ready,
					mode = mode,
					started = started,
					loaded_at = loaded_at,
					creates = creates,
					sub = sub.version,
					last = last,
				}
			end,
		},
		ask = {
			title = "Ask",
			run = function(self)
				if not helper then return { sent = false } end
				helper:write(self.id .. "\n")
				return { sent = true }
			end,
		},
		stop = {
			title = "Stop",
			run = function(self)
				if not helper then return { killed = false } end
				local ok, a, b = pcall(helper.kill, helper)
				return { killed = ok, a = tostring(a), b = tostring(b) }
			end,
		},
		-- The env check: does `env = { PATH = … }` replace the environment or merge into it?
		envcheck = {
			title = "Env check",
			run = function(self)
				local members = {}
				for k, v in pairs(rex.exec) do
					members[#members + 1] = k .. ":" .. type(v)
				end
				table.sort(members)
				local login_env
				if type(rex.exec.login_env) == "function" then
					local ok, e = pcall(rex.exec.login_env)
					login_env = ok and e or ("error: " .. tostring(e))
				end
				return {
					exec_members = members,
					login_path = rex.exec.login_path(),
					login_env = login_env,
					os_getenv = { HOME = os.getenv("HOME"), USER = os.getenv("USER"), LANG = os.getenv("LANG"), PATH = os.getenv("PATH"), T0_MARK = os.getenv("T0_MARK") },
					no_env_option = run({ "/usr/bin/env" }),
					path_only = run({ "/usr/bin/env" }, { env = { PATH = rex.exec.login_path() } }),
					path_and_mark = run({ "/usr/bin/env" }, { env = { PATH = rex.exec.login_path(), T0_MARK = "yes" } }),
					empty_env = run({ "/usr/bin/env" }, { env = {} }),
				}
			end,
		},
		-- Where a plugin can find files that ship beside it (the plugin's helper.sh).
		where = {
			title = "Where",
			run = function(self)
				local ok, dir = pcall(rex.fs.script_dir)
				return {
					at_load = SD_OK and tostring(SD_AT_LOAD) or ("error: " .. tostring(SD_AT_LOAD)),
					in_callback = ok and tostring(dir) or ("error: " .. tostring(dir)),
					home = rex.fs.home_dir(),
					module_name = tostring(MODNAME),
					debug_source = tostring(SRC),
					package_path = tostring(package and package.path),
				}
			end,
		},
	},
})
