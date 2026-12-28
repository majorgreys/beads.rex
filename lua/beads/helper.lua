-- Runs bd for the blocks without any block waiting for it. One helper.sh runs while a viewer block is open; this
-- module starts it, writes it one request at a time, cuts its output into replies, hands each reply to its block,
-- and kills and restarts it when a request is past its deadline.
--
-- Where things run, as probed on Rex Server 1.1.0-preview.4 (docs/verified.md, "What runs while the plugin waits on the helper"):
--   work()        in the plugin's own callback queue, where it waits on the helper for as long as the helper runs.
--                 No other plugin-level timer fires during that wait.
--   the stdout    callback of the helper runs during the wait.
--   the deadline  check therefore runs on a timer of an open block, as every reply does.

local text = require("beads.text")

local M = {}

local BACKOFF = { 1, 2, 4 } -- seconds before the restart that follows the first, second, third exit in the window
local WINDOW, LIMIT = 60, 3 -- this many exits of its own within the window: the helper cannot run
local DEFAULT_TIMEOUT = 15
local CHECK_EVERY = 1
local PATH_WAIT, PATH_TRIES = 0.25, 20 -- Rex may still be reading the login PATH just after it starts
local COMPLAINT_BYTES = 2000
-- work() waits on the helper a slice at a time, to see whether a helper we killed has gone. kill() sends one
-- SIGTERM; one that is still there after KILL_GRACE gets SIGKILL, and after LEAVE_AFTER work() stops waiting.
local WAIT_SLICE, KILL_GRACE, LEAVE_AFTER = 1, 2, 4
-- A request waits for the helper no longer than its timeout and this many seconds. After that it is given up
-- unsent. Once written it has its timeout from there, however long it waited: bd is running it.
local QUEUE_GRACE = 10

local blocks = {} -- the registered blocks, by id
local queue = {} -- requests not yet written to the helper, oldest first
-- The helper that work() waits on, or nil: { handle, framer, complaint, accepting, inflight, stopping, killed,
-- kill_at, deaf }. `accepting`: requests may be written to it. `inflight`: the request it was given and has not
-- answered. `stopping`: we closed its stdin. `killed`: we killed it for a deadline. `kill_at`: when we killed it,
-- for that or because it took no write. `deaf`: nothing it says counts any more.
local run
local working = false -- work() is scheduled, waiting on a helper, or due after a back-off
local failed -- why the helper cannot run, or nil
local exits = {} -- when the helper last ended on its own
local bd = "bd"
local requests, starts, path_tries = 0, 0, 0
local watcher, watch = nil, 0 -- the block whose timer runs the next deadline check, and that timer's number

local function now()
	return rex.time.monotonic()
end

-- Framing

-- One field of a request line, as it is: helper.sh splits the line on tabs and cannot carry an empty field, so a
-- field that is empty or that holds a tab, a newline or a control character would reach bd as other arguments
-- than were asked for. The caller cleans user text and leaves out empty optional arguments.
local function field(value, what)
	value = value == nil and "" or tostring(value)
	if value == "" then
		return nil, what .. " is empty"
	elseif text.clean_line(value) ~= value then
		return nil, what .. " has a tab, a newline or a control character"
	end
	return value
end

-- The request line for helper.sh, without its newline; or nil and why there is none.
function M.encode(rid, cwd, beads_dir, args)
	local fields, why = {}, nil
	local function add(value, what)
		if not why then
			fields[#fields + 1], why = field(value, what)
		end
	end
	add(rid, "the request id")
	add(cwd, "the folder")
	if beads_dir == nil then
		add("-", "the beads folder")
	else
		add(beads_dir, "the beads folder")
	end
	args = args or {}
	if not why and not text.is_list(args) then
		why = "the arguments have a gap or a name"
	end
	for i, arg in ipairs(args) do
		add(arg, "argument " .. i)
	end
	if why then
		return nil, why
	end
	return table.concat(fields, "\t")
end

-- Cuts the helper's output, which arrives in pieces of any size, into events: { kind = "start", rid } and
-- { kind = "done", rid, code, stdout, stderr }. Lines that do not begin with the nonce are not headers.
function M.framer(nonce)
	local prefix = nonce .. " "
	local parts, held = {}, 0 -- the pieces of the header or body being read, joined only when it is complete
	local pending -- the done event whose body is being read
	local function header(line)
		if line:sub(1, #prefix) ~= prefix then
			return nil
		end
		local rest = line:sub(#prefix + 1)
		local rid = rest:match("^(%S+) start$")
		if rid then
			return { kind = "start", rid = rid }
		end
		local done_rid, code, out, err = rest:match("^(%S+) done (%-?%d+) (%d+) (%d+)$")
		if done_rid then
			return { kind = "done", rid = done_rid, code = tonumber(code), out = tonumber(out), err = tonumber(err) }
		end
		return nil
	end
	local function take()
		local whole = table.concat(parts)
		parts, held = {}, 0
		return whole
	end
	local function finish(events)
		local body, event = take(), pending
		pending = nil
		event.stdout, event.stderr = body:sub(1, event.out), body:sub(event.out + 1)
		event.out, event.err = nil, nil
		events[#events + 1] = event
	end
	local function feed(piece)
		local events, at = {}, 1
		while at <= #piece do
			if pending then
				local size = math.min(pending.out + pending.err - held, #piece - at + 1)
				parts[#parts + 1] = piece:sub(at, at + size - 1)
				held, at = held + size, at + size
				if held == pending.out + pending.err then
					finish(events)
				end
			else
				local newline = piece:find("\n", at, true)
				if not newline then
					parts[#parts + 1] = piece:sub(at)
					break
				end
				parts[#parts + 1] = piece:sub(at, newline - 1)
				at = newline + 1
				local event = header(take())
				if event and event.kind == "done" then
					pending = event
					if event.out + event.err == 0 then
						finish(events)
					end
				elseif event then
					events[#events + 1] = event
				end
			end
		end
		return events
	end
	return { feed = feed }
end

-- Replies

local function registered(block)
	return blocks[block.id] == block
end

-- Runs fn(block) in a callback of the block. False when the block takes no timer, as one that Rex has closed.
local function later(block, seconds, fn)
	return (pcall(block.after, block, seconds, function(self)
		fn(self or block)
	end))
end

-- What became of a write whose block closed while it waited: nobody is left to tell, so the server's log is told.
local function log_orphan(req, result)
	local what = "after its viewer closed, bd " .. text.clean_line(table.concat(req.said, " ")) .. ": "
	local level = "warn"
	if not result.ok then
		what = what .. result.error .. (result.may_have_run and ", and may have run" or ", and did not run")
	elseif result.code == 0 then
		what, level = what .. "exit 0", "info"
	else
		local line = result.stderr:match("[^\n]+")
		what = what .. "exit " .. result.code .. (line and (": " .. text.clean_line(line)) or "")
	end
	pcall(rex.log, level, "beads.rex: " .. what)
end

-- Gives the result to the request's block, in a callback of that block. A block that has closed hears nothing.
local function reply(req, result)
	if req.orphan then
		log_orphan(req, result)
		return
	end
	if not req.on_reply or not registered(req.block) then
		return
	end
	later(req.block, 0, function(block)
		if registered(req.block) then
			req.on_reply(block, result)
		end
	end)
end

-- `may_have_run`: the request was written to a helper, so bd may have done what it asked. Never repeat a write
-- that failed with it set.
local function failure(req, kind, message)
	return { ok = false, error = kind, message = message, may_have_run = req.clock ~= nil and not req.prepare }
end

-- Fails the request the helper had and every request still waiting.
local function fail_waiting(inflight, kind, message)
	local waiting = queue
	queue = {}
	if inflight then
		reply(inflight, failure(inflight, kind, message))
	end
	for _, req in ipairs(waiting) do
		reply(req, failure(req, kind, message))
	end
end

-- Ends the helper once it has finished the request it has: nothing is killed.
local function stop(this)
	this.accepting, this.stopping = false, true
	pcall(this.handle.close_stdin, this.handle)
end

-- With no block open the helper goes on only for the writes that closed blocks left waiting.
local function settle()
	if not next(blocks) and not queue[1] and run and run.accepting and not (run.inflight and run.inflight.prepare) then
		stop(run)
	end
end

-- Deadlines

local check

-- Keeps a deadline check due while a request is in flight or waits. Called whenever a request goes out or a block comes
-- or goes: the timer lives on a block, and closes with it.
local function keep_watch()
	local req = run and run.inflight or queue[1]
	if watcher or not req then
		return
	end
	local block = registered(req.block) and req.block or select(2, next(blocks))
	if not block then
		return
	end
	watch = watch + 1
	local mine = watch
	local armed = later(block, CHECK_EVERY, function()
		if mine == watch then
			watcher = nil
			check()
		end
	end)
	watcher = armed and block or nil
end

-- Gives up the requests that have waited for the helper past their time. They never went to bd, so nothing is
-- killed for them: "queued" is not a hung bd.
local function expire()
	local at, kept = now(), {}
	for _, req in ipairs(queue) do
		if at - req.asked >= req.timeout + QUEUE_GRACE then
			reply(req, failure(req, "queued", "bd was busy; not asked"))
		else
			kept[#kept + 1] = req
		end
	end
	queue = kept
end

-- The clock of a request starts when the helper says it started it; until then, when it was written.
check = function()
	local this, at = run, now()
	local req = this and this.inflight
	if req and at - req.clock >= req.timeout then
		-- A hung bd holds up every request behind it. Its request may have happened; the others never ran.
		this.inflight, this.accepting, this.killed, this.deaf = nil, false, true, true
		this.kill_at = at
		local waiting = queue
		queue = {}
		reply(req, failure(req, "timeout", string.format("no answer from bd in %g s", req.timeout)))
		for _, other in ipairs(waiting) do
			reply(other, failure(other, "restarted", "the helper was restarted"))
		end
		pcall(this.handle.kill, this.handle)
	else
		expire()
		settle()
	end
	keep_watch()
end

-- The helper process

local function send_line(this, req)
	local ok, wrote = pcall(this.handle.write, this.handle, req.line .. "\n")
	if not (ok and wrote) then
		-- Its stdin is gone. work() will see it end and fail what waits.
		this.accepting, this.kill_at = false, now()
		pcall(this.handle.kill, this.handle)
		return false
	end
	req.clock = now()
	this.inflight = req
	keep_watch()
	return true
end

-- Writes the next request, when the helper is free. One whose time is up is not written.
local function pump()
	if not (run and run.accepting) or run.inflight then
		return
	end
	expire()
	if queue[1] and send_line(run, queue[1]) then
		table.remove(queue, 1)
	end
end

local function on_event(this, event)
	local req = this.inflight
	if not req or req.rid ~= event.rid then
		return
	end
	if event.kind == "start" then
		req.clock = now()
		if req.on_start and registered(req.block) then
			later(req.block, 0, req.on_start)
		end
		return
	end
	this.inflight = nil
	local result = { ok = true, code = event.code, stdout = event.stdout, stderr = event.stderr }
	if req.prepare then
		-- Keep the helper between the ID check and the write; another queued command cannot get between them.
		local ok, args, why = pcall(req.prepare.finish, result)
		if ok and args then
			local line, invalid = M.encode(req.rid, req.cwd, req.beads_dir, args)
			if line then
				req.line, req.clock, req.prepare = line, nil, nil
				if not send_line(this, req) then
					reply(req, failure(req, "restarted", "the helper was restarted"))
				end
				return
			end
			why = failure(req, "request", invalid)
		end
		result = ok and why or failure(req, "bad_json", "could not verify the issue before writing")
	end
	reply(req, result)
	pump()
	settle()
end

-- Where helper.sh is: beside this file. `source` is this chunk's name. In a plugin it is relative to the config
-- root, which package.path starts with; rex.fs.script_dir() is nil there.
function M.locate(source, package_path, exists)
	source = source:gsub("^@", "")
	local script = (source:match("^(.*)/[^/]*$") or ".") .. "/helper.sh"
	if script:sub(1, 1) == "/" or not exists then
		return script
	end
	for template in package_path:gmatch("[^;]+") do
		local root = template:match("^(/.*/)%?%.lua$")
		if root and exists(root .. script) then
			return root .. script
		end
	end
	return script
end

local SOURCE = debug.getinfo(1, "S").source

-- 16 hex characters that no output of bd will begin a line with by chance.
local function new_nonce()
	starts = starts + 1
	local clock = math.floor(now() * 1e6)
	local parts = {}
	for i = 1, 4 do
		parts[i] = string.format("%04x", (math.random(0, 65535) + clock * i + starts) % 65536)
	end
	return table.concat(parts)
end

local work

local function start_again(delay)
	if (next(blocks) or queue[1]) and not failed then
		rex.after(delay, work)
	else
		working = false
	end
end

-- The helper ended on its own, or could not start.
local function crashed(inflight, message)
	local at = now()
	local recent = {}
	for _, when in ipairs(exits) do
		if at - when < WINDOW then
			recent[#recent + 1] = when
		end
	end
	recent[#recent + 1] = at
	exits = recent
	if #exits >= LIMIT then
		failed = message
		fail_waiting(inflight, "helper", message)
	else
		fail_waiting(inflight, "restarted", "the helper was restarted")
	end
	start_again(BACKOFF[#exits])
end

local function last_line(complaint)
	local last
	for line in complaint:gmatch("[^\n]+") do
		if line:find("%S") then
			last = line
		end
	end
	return last and text.clean_line(last)
end

-- Starts a helper and waits until it ends. Rex ends a command with the callback that started it, so this
-- callback lasts as long as the helper does, and no longer than LEAVE_AFTER once we have killed it.
local function attempt(this)
	if not (next(blocks) or queue[1]) or failed then
		working = false
		return
	end
	local path = rex.exec.login_path()
	if not path and path_tries < PATH_TRIES then
		path_tries = path_tries + 1
		rex.after(PATH_WAIT, work)
		return
	end
	path_tries = 0
	local nonce = new_nonce()
	this.framer, this.complaint = M.framer(nonce), ""
	local script = M.locate(SOURCE, package.path, rex.fs and rex.fs.exists)
	local handle, err = rex.exec.start({ "sh", script, nonce, bd }, {
		timeout = math.huge, -- in a plugin, Rex stops a command after 30 seconds otherwise
		stdin = true,
		-- Merged into the server's environment, so HOME, BEADS_* and the rest reach bd as they are.
		env = { PATH = path, NO_COLOR = "1", BD_JSON_ENVELOPE = "1" },
		stdout = function(piece)
			if this.deaf then
				return
			end
			for _, event in ipairs(this.framer.feed(piece)) do
				on_event(this, event)
			end
		end,
		stderr = function(piece)
			this.complaint = (this.complaint .. piece):sub(-COMPLAINT_BYTES)
		end,
	})
	if not handle then
		crashed(nil, "cannot start the helper: " .. tostring(err))
		return
	end
	this.handle, this.accepting = handle, true
	run = this
	pump()
	settle() -- the last block may have closed while it started
	local waited, result
	repeat
		waited, result = pcall(handle.wait, handle, WAIT_SLICE)
		local since = this.kill_at and now() - this.kill_at
		if since and since >= KILL_GRACE and not this.forced then
			this.forced = true
			pcall(handle.kill, handle, "SIGKILL")
		end
		-- Leaving it: Rex stops a command when the callback that started it returns.
		local left = since and since >= LEAVE_AFTER
	until not waited or result or left
	run, this.deaf = nil, true
	if not waited then
		pcall(handle.kill, handle, "SIGKILL")
	end
	this.accepting = false
	if this.stopping or this.killed then
		-- Ended by us: not a failure. What waits was asked for since, and goes to a new helper at once.
		local inflight = this.inflight
		this.inflight = nil
		if inflight then
			reply(inflight, failure(inflight, "restarted", "the helper was restarted"))
		end
		start_again(0)
		return
	end
	local how = waited and "it took no request" or "the wait failed"
	if waited and type(result) == "table" then
		how = result.signal or ("exit " .. tostring(result.code))
	end
	local inflight = this.inflight
	this.inflight = nil
	crashed(inflight, last_line(this.complaint) or ("the helper ended (" .. how .. ")"))
end

-- An error in there would leave `working` set with nothing running, and every viewer reading for good: it is
-- taken for an exit of the helper, which is ended if there is one.
work = function()
	local this = {}
	local ok, err = pcall(attempt, this)
	if ok then
		return
	end
	local message = "the helper's runner failed: " .. text.clean_line(tostring(err))
	pcall(rex.log, "error", "beads.rex: " .. message)
	if run == this then
		run = nil
	end
	this.deaf, this.accepting = true, false
	if this.handle then
		pcall(this.handle.kill, this.handle, "SIGKILL")
	end
	local inflight = this.inflight
	this.inflight = nil
	if not pcall(crashed, inflight, message) then
		working = false
	end
end

local function ensure()
	if working or failed then
		return
	end
	working = true
	rex.after(0, work)
end

-- The interface

-- The bd to run: a name found on the login PATH, or a path. Takes effect at the helper's next start.
function M.set_bd(path)
	bd = path
end

-- A block calls this from `create`.
function M.register(block)
	blocks[block.id] = block
	ensure()
	keep_watch()
end

-- A block calls this from `close`. Its reads not yet written are dropped. Its writes are not: the user asked for
-- them, so they stay in the queue and run, and what bd made of them goes to the log. The one bd is running is left
-- to finish. The helper ends when no block is open and no such write waits.
function M.unregister(block)
	if not registered(block) then
		return
	end
	blocks[block.id] = nil
	local kept = {}
	for _, req in ipairs(queue) do
		if req.block ~= block then
			kept[#kept + 1] = req
		elseif req.write then
			req.orphan = true
			kept[#kept + 1] = req
		end
	end
	queue = kept
	local inflight = run and run.inflight
	if inflight and inflight.block == block and inflight.write then
		inflight.orphan = true
	end
	if watcher == block then
		watcher, watch = nil, watch + 1
		keep_watch()
	end
	settle()
	if queue[1] then
		ensure() -- a helper that had not started, or one in its back-off
	end
end

-- Asks for one bd command and returns at once with the request's id. req = { cwd, beads_dir, args, timeout, write,
-- on_start, on_reply }: cwd an absolute path, timeout in seconds from the moment the helper starts the request,
-- write true for a command that changes something (it outlives its block: see unregister).
-- on_start(block) and on_reply(block, result) run later, in callbacks of the block. result is
--   { ok = true, code, stdout, stderr }  bd ran; code is its exit code
--   { ok = false, error, message, may_have_run }  with error one of
--     "timeout"    no answer in time; the helper was killed
--     "restarted"  the helper was killed for another request, or ended
--     "queued"     the helper was busy with other requests for the timeout and 10 s more; this one was not sent
--     "helper"     the helper cannot run (see status and retry)
--     "closed"     the block is not registered
--     "request"    nothing was sent: the folder is not an absolute path, a field is empty or holds a tab, a
--                  newline or a control character, or the arguments are not a plain list
function M.send(block, req)
	requests = requests + 1
	local item = {
		rid = "r" .. requests,
		block = block,
		timeout = req.timeout or DEFAULT_TIMEOUT,
		write = req.write and true or nil,
		-- For the log, should the block close first: the command and its issue, not what the user typed.
		said = { tostring(req.args and req.args[1]), req.write and req.args[1] ~= "create" and req.args[2] or nil },
		on_start = req.on_start,
		on_reply = req.on_reply,
		prepare = req.prepare,
		cwd = req.cwd,
		beads_dir = req.beads_dir,
	}
	local line, why = M.encode(item.rid, req.cwd, req.beads_dir, req.prepare and req.prepare.args or req.args)
	if line and tostring(req.cwd):sub(1, 1) ~= "/" then
		line, why = nil, "the folder is not an absolute path"
	end
	if not registered(block) then
		if item.on_reply then
			later(block, 0, function(self)
				item.on_reply(self, failure(item, "closed", "the block is not open"))
			end)
		end
	elseif failed then
		reply(item, failure(item, "helper", failed))
	elseif not line then
		reply(item, failure(item, "request", why))
	else
		item.line, item.asked = line, now()
		queue[#queue + 1] = item
		pump()
		keep_watch()
	end
	return item.rid
end

-- "running": requests go to the helper as they come. "starting": they wait for it. "failed", message: it ended
-- three times within a minute, and requests fail with error = "helper" until retry().
function M.status()
	if failed then
		return "failed", failed
	end
	return run and run.accepting and "running" or "starting"
end

-- Forgets the failures and starts the helper, if a block is open.
function M.retry()
	failed, exits = nil, {}
	if next(blocks) then
		ensure()
	end
end

return M
