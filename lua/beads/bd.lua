-- Every bd command the viewer runs: its argv, its deadline, and what bd's answer means. bd itself is run by a
-- runner(req), helper.send bound to a block, or bd.sync_runner when the helper cannot run.
--
-- A client's methods return the runner's request id and call cb(result) once. result is
--   { ok = true, data, raw }  data: the decoded JSON, out of its envelope; raw: stdout as bd printed it
--   { ok = false, kind, message, hint, code, may_have_run }  code: bd's exit code, when it ran
-- may_have_run: a write may have been made although it failed. Never repeat one that has it set.
-- A request that cannot be made is refused at once: cb runs before the method returns, which returns nil.

local issue = require("beads.issue")
local text = require("beads.text")

local M = {}

M.valid_id = issue.valid_id

local SLOW, QUICK = 15, 10 -- seconds: a first load, a manual refresh and a write; a poll and a show
-- Seconds for a pull of the read copy, which reaches the remote. It takes 2 s or so; every read waits behind it.
local PULL = 10

-- Results

local function failed(kind, message, more)
	local result = more or {}
	result.ok, result.kind, result.message = false, kind, message
	return result
end

local function decode(s)
	local ok, value = pcall(rex.json.decode, s)
	if ok and type(value) == "table" then
		return value
	end
end

-- What bd wraps in BD_JSON_ENVELOPE, or the value itself when it is bare.
local function unwrap(value)
	if value and value.data ~= nil then
		return value.data
	end
	return value
end

-- rex.json.decode represents both [] and {} as an empty Lua table. Inspect the envelope's top-level `data`
-- token only when the decoded array is empty. Skip quoted strings and nested containers without interpreting
-- values; the JSON decoder has already checked the syntax.
local function array_token(raw, enveloped)
	if not enveloped then
		return raw:match("^%s*%[") ~= nil
	end
	local depth, at = 0, 1
	while at <= #raw do
		local pos = raw:find('["%[%]{}]', at)
		if not pos then
			break
		end
		local token = raw:sub(pos, pos)
		if token == '"' then
			local stop = pos
			repeat
				stop = raw:find('["\\]', stop + 1)
				if not stop then
					return false
				end
				if raw:sub(stop, stop) == '"' then
					break
				end
				stop = stop + 1 -- a backslash escapes the next character
			until false
			if depth == 1 and raw:match("^%s*:", stop + 1) then
				local key = raw:sub(pos, stop)
				if key == '"data"' or key:find("\\", 1, true) and rex.json.decode(key) == "data" then
					return raw:match("^%s*:%s*%[", stop + 1) ~= nil
				end
			end
			at = stop + 1
		else
			depth = depth + ((token == "[" or token == "{") and 1 or -1)
			at = pos + 1
		end
	end
	return false
end

local ROW_LIST = { list = true, ready = true, blocked = true }
local META_LIST = { statuses = { "built_in_statuses", "custom_statuses" }, types = { "core_types", "custom_types" } }

local function proper_shape(command, data, raw, enveloped)
	if ROW_LIST[command] then
		if not text.is_list(data) or not next(data) and not array_token(raw, enveloped) then
			return false
		end
		for _, row in ipairs(data) do
			if type(row) ~= "table" or not issue.valid_id(row.id) then
				return false
			end
			if command == "blocked" and row.blocked_by ~= nil then
				if type(row.blocked_by) ~= "table" or not text.is_list(row.blocked_by) then
					return false
				end
				for _, blocker in ipairs(row.blocked_by) do
					if not issue.valid_id(blocker) then
						return false
					end
				end
			end
		end
	elseif META_LIST[command] then
		local found = false
		for _, key in ipairs(META_LIST[command]) do
			local rows = data[key]
			if rows ~= nil then
				if type(rows) ~= "table" or not text.is_list(rows) then
					return false
				end
				found = true
				for _, row in ipairs(rows) do
					local name = type(row) == "table" and row.name or key == "custom_types" and row
					if type(name) ~= "string" or name == "" then
						return false
					end
				end
			end
		end
		return found
	elseif command == "version" then
		return type(data.version) == "string"
	end
	return true
end

-- One clean line, or nil for what is not a string or is blank. The runner refuses a request with an empty field or
-- one that text.clean_line would change, so whatever a user typed goes through here into an argv.
local function clean(value)
	if type(value) == "string" then
		local line = text.clean_line(value)
		return line:find("%S") and line or nil
	end
end

-- bd's error and hint from the JSON it prints on either stream. A write to an issue names its own reason in
-- `failed`, where `error` only counts the failures.
local function json_error(stdout, stderr)
	for _, s in ipairs({ stdout, ("\n" .. stderr):match(".*\n({.*)") or "" }) do
		local body = unwrap(decode(s))
		if type(body) == "table" then
			local first = type(body.failed) == "table" and body.failed[1]
			local message = clean(type(first) == "table" and first.error) or clean(body.error)
			if message then
				return message, clean(body.hint)
			end
		end
	end
end

-- The first two lines of stderr, from bd's "Error" line where warnings come before it.
local function stderr_lines(stderr)
	local lines, from = {}, nil
	for line in stderr:gmatch("[^\n]+") do
		line = clean(line)
		if line then
			lines[#lines + 1] = line
			from = from or (line:find("^Error") and #lines)
		end
	end
	from = from or 1
	return lines[from], lines[from + 1]
end

local function exit_error(command, reply)
	local code, stderr = reply.code, reply.stderr
	local message, hint = json_error(reply.stdout, stderr)
	local said = (message or "") .. "\n" .. stderr
	if not message then
		message, hint = stderr_lines(stderr)
	end
	local kind = "refused"
	if code == 127 then
		kind = "not_found"
	elseif command == "context" then
		kind = "not_project"
	elseif said:find("failed to open database", 1, true) or said:find("unreachable", 1, true) then
		kind = "unreachable"
	elseif code == 13 then
		kind = "stale"
	elseif code == 14 then
		kind = "retry"
	end
	return failed(kind, message or ("bd exit " .. code), { hint = hint, code = code })
end

local KINDS = {
	timeout = "timeout",
	restarted = "restarted",
	queued = "queued",
	helper = "helper",
	closed = "helper",
	request = "refused",
	wrong_id = "wrong_id",
	refused = "refused",
	unreachable = "unreachable",
	bad_json = "bad_json",
	not_found = "not_found",
}

-- The result of a runner's reply. `id` is the issue a write was sent for.
local function judge(command, write, id, reply)
	if not reply.ok then
		local message = reply.message
		if reply.error == "request" then
			message = "cannot send this to bd: " .. tostring(message)
		end
		return failed(KINDS[reply.error] or "helper", message, { may_have_run = reply.may_have_run })
	end
	if reply.code ~= 0 then
		local result = exit_error(command, reply)
		-- Ended by a signal: how far it got is not known.
		result.may_have_run = write and (reply.code < 0 or reply.code >= 128)
		return result
	end
	if write and not reply.stdout:find("%S") and reply.stderr:find("%S") then
		-- bd had nothing to do, as for reopening an open issue: it says so and exits 0.
		local message, hint = stderr_lines(reply.stderr)
		return failed("refused", message, { hint = hint, code = 0, may_have_run = false })
	end
	local decoded = decode(reply.stdout)
	local data = unwrap(decoded)
	if type(data) ~= "table" then
		local first = clean(reply.stdout:match("[^\n]+"))
		return failed("bad_json", first or "bd printed nothing", { code = 0, may_have_run = write })
	end
	if command == "context" and (type(data.beads_dir) ~= "string" or data.beads_dir:sub(1, 1) ~= "/") then
		return failed("not_project", "bd context names no beads_dir", { code = 0 })
	end
	if not write and not proper_shape(command, data, reply.stdout, data ~= decoded) then
		return failed("bad_shape", "bd " .. command .. " returned unexpected JSON", { code = 0 })
	end
	if id then
		-- bd takes an ID it does not know for one that starts with it.
		local rows = data.id and { data } or data
		local wrong = not rows[1]
		for _, row in ipairs(rows) do
			wrong = wrong or type(row) ~= "table" or row.id ~= id
		end
		if wrong then
			local message = "bd did not answer for " .. id
			return failed("wrong_id", message, { code = 0, may_have_run = write })
		end
	end
	return { ok = true, data = data, raw = reply.stdout }
end

-- The client

local Client = {}
Client.__index = Client

local function refuse(cb, message)
	cb(failed("refused", message, { may_have_run = false }))
end

-- Where bd is to look for the project: its read copy for a read, unless `central` says the project's own; the
-- project's own for a write, and for the check that comes before it. Nil: the project of the folder.
local function workspace(project, write, central)
	if not write and not central and project.read_beads_dir then
		return project.read_beads_dir
	end
	return project.beads_dir ~= "" and project.beads_dir or nil
end

local function send(self, project, args, seconds, cb, write, id, prepare, central)
	local command = args[1]
	args[#args + 1] = not write and "--readonly" or nil
	args[#args + 1] = "--json"
	return self.runner({
		cwd = project.dir,
		beads_dir = workspace(project, write, central),
		args = args,
		timeout = seconds,
		write = write or nil,
		prepare = prepare,
		on_reply = function(_, reply)
			cb(judge(command, write, id, reply))
		end,
	})
end

local function read(self, project, args, seconds, cb, central)
	return send(self, project, args, seconds, cb, false, nil, nil, central)
end

local function poll_time(opts)
	return opts and (opts.first or opts.manual) and SLOW or QUICK
end

function Client:version(project, cb)
	return read(self, project, { "version" }, SLOW, cb)
end

-- opts.central: of the project itself, not of its read copy.
function Client:context(project, cb, opts)
	return read(self, project, { "context" }, SLOW, cb, opts and opts.central)
end

-- `bd dolt pull` in the project's read copy. bd prints no JSON for it: its exit code is the answer.
function Client:pull(project, cb)
	if not project.read_beads_dir then
		return refuse(cb, "the project has no read copy")
	end
	return self.runner({
		cwd = project.dir,
		beads_dir = project.read_beads_dir,
		args = { "dolt", "pull" },
		timeout = PULL,
		on_reply = function(_, reply)
			if not reply.ok then
				return cb(failed(KINDS[reply.error] or "helper", reply.message))
			elseif reply.code ~= 0 then
				return cb(exit_error("pull", reply))
			end
			cb({ ok = true })
		end,
	})
end

function Client:statuses(project, cb)
	return read(self, project, { "statuses" }, SLOW, cb)
end

function Client:types(project, cb)
	return read(self, project, { "types" }, SLOW, cb)
end

-- opts: all, and first or manual for the longer deadline.
function Client:list(project, opts, cb)
	local args = { "list", "--limit", "0" }
	if opts.all then
		table.insert(args, 2, "--all")
	end
	return read(self, project, args, poll_time(opts), cb)
end

function Client:ready(project, cb, opts)
	return read(self, project, { "ready", "--limit", "0" }, poll_time(opts), cb)
end

function Client:blocked(project, cb, opts)
	return read(self, project, { "blocked" }, poll_time(opts), cb)
end

function Client:show(project, id, cb)
	if not M.valid_id(id) then
		return refuse(cb, "not an issue ID")
	end
	return read(self, project, { "show", id, "--include-comments" }, QUICK, cb)
end

-- A write to the issue `id`: args go after `<command> <id>`.
local function change(self, project, command, id, args, cb)
	if not M.valid_id(id) then
		return refuse(cb, "not an issue ID")
	end
	-- bd resolves abbreviations even for writes. Check the full ID immediately before dispatching the write.
	-- When supported, a revision guard also protects against a change between these two invocations. bd's
	-- atomic --claim explicitly forbids combining it with --if-revision; it still gets the exact read check.
	local claim = command == "update" and args[1] == "--claim"
	table.insert(args, 1, command)
	table.insert(args, 2, id)
	local prepare = {
		args = { "show", id, "--readonly", "--json" },
		finish = function(reply)
			local answer = judge("show", false, id, reply)
			if not answer.ok then
				return nil, { ok = false, error = answer.kind, message = answer.message, may_have_run = false }
			end
			if claim then
				return args
			end
			local row = answer.data.id and answer.data or answer.data[1]
			local revision = row.revision
			if type(revision) ~= "string" or not revision:match("^%-?%d+$") then
				return nil,
					{
						ok = false,
						error = "refused",
						message = "bd gave no issue revision; write not sent",
						may_have_run = false,
					}
			end
			local guarded = { unpack(args) }
			guarded[#guarded + 1] = "--if-revision=" .. revision
			return guarded
		end,
	}
	return send(self, project, args, SLOW, cb, true, id, prepare)
end

local function priority(n)
	if type(n) == "number" and n >= 0 and n <= 4 and n % 1 == 0 then
		return string.format("%d", n)
	end
end

function Client:claim(project, id, cb)
	return change(self, project, "update", id, { "--claim" }, cb)
end

-- `current` is the status on screen: bd refuses (stale) when the issue no longer has it.
function Client:set_status(project, id, status, current, cb)
	status, current = clean(status), clean(current)
	if not (status and current) then
		return refuse(cb, "no status")
	end
	return change(self, project, "update", id, { "--status", status, "--if-status", current }, cb)
end

function Client:set_priority(project, id, n, cb)
	local p = priority(n)
	if not p then
		return refuse(cb, "a priority is 0 to 4")
	end
	return change(self, project, "update", id, { "-p", p }, cb)
end

function Client:close(project, id, reason, cb)
	local args = {}
	reason = clean(reason)
	if reason then
		args[1] = "--reason=" .. reason
	end
	return change(self, project, "close", id, args, cb)
end

function Client:reopen(project, id, cb)
	return change(self, project, "reopen", id, {}, cb)
end

-- fields: title, type, priority, parent (an issue ID, or nil).
function Client:create(project, fields, cb)
	local title, kind, p = clean(fields.title), clean(fields.type), priority(fields.priority)
	if not (title and kind and p) then
		return refuse(cb, "a new issue needs a title, a type and a priority from 0 to 4")
	end
	if fields.parent ~= nil and not M.valid_id(fields.parent) then
		return refuse(cb, "not an issue ID")
	end
	if title:sub(1, 1) == "-" then
		title = "--title=" .. title
	end
	local args = { "create", title, "-t", kind, "-p", p }
	if fields.parent then
		args[#args + 1] = "--parent"
		args[#args + 1] = fields.parent
	end
	return send(self, project, args, SLOW, cb, true)
end

function M.new(runner)
	return setmetatable({ runner = runner }, Client)
end

-- The fallback when the helper cannot run: a runner that waits for bd in the caller's callback and calls
-- on_reply(nil, result) before it returns. The results are helper.send's.
function M.sync_runner(settings)
	local bd = settings.bd or "bd"
	local requests = 0
	local function run(req)
		local function lost(kind, message, may_have_run)
			return { ok = false, error = kind, message = message, may_have_run = may_have_run }
		end
		-- Refused as helper.send refuses it, so that both runners run the same commands.
		if type(req.cwd) ~= "string" or req.cwd:sub(1, 1) ~= "/" then
			return lost("request", "the folder is not an absolute path", false)
		end
		if type(req.args) ~= "table" or not text.is_list(req.args) then
			return lost("request", "the arguments have a gap or a name", false)
		end
		for _, field in ipairs({ req.cwd, req.beads_dir or "-", unpack(req.args) }) do
			if field == "" or text.clean_line(field) ~= field then
				return lost("request", "a field is empty or holds control characters", false)
			end
		end
		-- env is merged into the server's, which may name a BEADS_DIR: only env(1) can take it out without a shell.
		local argv = req.beads_dir and { bd } or { "/usr/bin/env", "-u", "BEADS_DIR", bd }
		for _, arg in ipairs(req.args) do
			argv[#argv + 1] = arg
		end
		local seconds = req.timeout or SLOW
		local handle, err = rex.exec.start(argv, {
			cwd = req.cwd,
			timeout = seconds,
			env = {
				PATH = rex.exec.login_path(),
				NO_COLOR = "1",
				BD_JSON_ENVELOPE = "1",
				BEADS_DIR = req.beads_dir,
			},
		})
		if not handle then
			return lost("helper", "cannot start bd: " .. tostring(err), false)
		end
		local waited, done = pcall(handle.wait, handle)
		if not waited then
			pcall(handle.kill, handle)
			return lost("restarted", "lost bd: " .. tostring(done), true)
		elseif done.timed_out then
			return lost("timeout", string.format("no answer from bd in %g s", seconds), true)
		elseif done.signal then
			return lost("restarted", "bd was ended by " .. tostring(done.signal), true)
		end
		return { ok = true, code = done.code, stdout = done.stdout or "", stderr = done.stderr or "" }
	end
	return function(req)
		requests = requests + 1
		local result
		if req.prepare then
			local checked =
				run({ cwd = req.cwd, beads_dir = req.beads_dir, args = req.prepare.args, timeout = req.timeout })
			local args
			args, result = req.prepare.finish(checked)
			if args then
				result = run({ cwd = req.cwd, beads_dir = req.beads_dir, args = args, timeout = req.timeout })
			end
		else
			result = run(req)
		end
		req.on_reply(nil, result)
		return "s" .. requests
	end
end

return M
