package.path = "lua/?.lua;tests/?.lua;" .. package.path
local F = require("fake_rex")

local function eq(got, want, what)
	assert(got == want, (what or "") .. ": got " .. tostring(got) .. ", want " .. tostring(want))
end

-- A fresh Rex and a fresh helper module, whose processes stay running until the test ends them.
local helper
local function fresh()
	F.install()
	F.exec.script = function()
		return { live = true }
	end
	package.loaded["beads.helper"] = nil
	helper = require("beads.helper")
end

local function fire()
	for _ = 1, 4 do
		F.fire()
	end
end

local function pass(seconds)
	for _ = 1, seconds do
		F.advance(1)
		fire()
	end
end

-- The helper process of the i-th start, and what a helper.sh would do with it.
local function process(i)
	return assert(F.exec.calls[i], "no start " .. i)
end

local function lines(call)
	local list = {}
	for line in call.handle.input:gmatch("([^\n]*)\n") do
		list[#list + 1] = line
	end
	return list
end

local function start_line(call, rid)
	return call.argv[3] .. " " .. rid .. " start\n"
end

local function done_bytes(call, rid, code, out, err)
	out, err = out or "", err or ""
	return string.format("%s %s done %d %d %d\n", call.argv[3], rid, code or 0, #out, #err) .. out .. err
end

local function answer(call, rid, code, out, err)
	call.out(start_line(call, rid))
	call.out(done_bytes(call, rid, code, out, err))
end

-- A request whose reply lands in log as "name:code:stdout" or "name:error".
local function request(log, name, more)
	local req = {
		cwd = "/proj",
		args = { "list" },
		timeout = 10,
		on_reply = function(block, result)
			local what = result.ok and (result.code .. ":" .. result.stdout) or result.error
			log[#log + 1] = name .. ":" .. what
			log.blocks = (log.blocks or "") .. block.id
			log[name] = result
		end,
	}
	for key, value in pairs(more or {}) do
		req[key] = value
	end
	return req
end

-- One block, registered, with its helper running.
local function running()
	fresh()
	local block = F.block("b1")
	helper.register(block)
	fire()
	return block, process(1)
end

local function events_text(events)
	local out = {}
	for _, e in ipairs(events) do
		if e.kind == "start" then
			out[#out + 1] = "start " .. e.rid
		else
			out[#out + 1] = string.format("done %s %d [%s] [%s]", e.rid, e.code, e.stdout, e.stderr)
		end
	end
	return table.concat(out, "\n")
end

local function feed_in(framer, stream, sizes)
	local events, at = {}, 1
	while at <= #stream do
		local size = sizes()
		for _, e in ipairs(framer.feed(stream:sub(at, at + size - 1))) do
			events[#events + 1] = e
		end
		at = at + size
	end
	return events_text(events)
end

local NONCE = "0123456789abcdef"

local function test_framer_split_anywhere()
	fresh()
	-- The first body holds a header of its own, a NUL and no last newline; the second reply is empty.
	local out = NONCE .. " r9 done 0 0 0\n\0tail"
	local stream = table.concat({
		NONCE .. " r1 start\n",
		NONCE .. " r1 done 3 " .. #out .. " 5\n" .. out .. "oops\n",
		NONCE .. " r2 start\n",
		NONCE .. " r2 done 0 0 0\n",
		NONCE .. " r3 start\n",
		NONCE .. " r3 done -1 2 0\n{}",
	})
	local want = table.concat({
		"start r1",
		"done r1 3 [" .. out .. "] [oops\n]",
		"start r2",
		"done r2 0 [] []",
		"start r3",
		"done r3 -1 [{}] []",
	}, "\n")
	eq(events_text(helper.framer(NONCE).feed(stream)), want, "whole")
	local one = feed_in(helper.framer(NONCE), stream, function()
		return 1
	end)
	eq(one, want, "byte by byte")
	math.randomseed(7)
	for round = 1, 50 do
		local got = feed_in(helper.framer(NONCE), stream, function()
			return math.random(1, 40)
		end)
		eq(got, want, "random pieces, round " .. round)
	end
	eq(#helper.framer(NONCE).feed(""), 0, "an empty piece")
end

local function test_framer_ignores_wrong_nonce()
	fresh()
	local framer = helper.framer(NONCE)
	local stream = table.concat({
		"feedfacefeedface r1 start\n",
		"feedfacefeedface r1 done 0 3 0\n",
		"abc\n",
		NONCE .. "0 r1 start\n",
		NONCE .. " r1 begin\n",
		NONCE .. " r1 done 0 x 0\n",
		NONCE .. " r1 done 0 1\n",
		"\n",
		NONCE .. " r2 start\n",
	})
	eq(events_text(framer.feed(stream)), "start r2")
end

-- A field that is empty, or that cleaning would change, would reach bd as other arguments than were asked for.
local function test_encode_refuses_what_it_cannot_carry()
	fresh()
	eq(helper.encode("r1", "/p", nil, {}), "r1\t/p\t-", "no beads_dir, no args")
	eq(
		helper.encode("r1", "/a dir", "/beads dir", { "update", "x-1", "--title", "a b  c", 2 }),
		table.concat({
			"r1",
			"/a dir",
			"/beads dir",
			"update",
			"x-1",
			"--title",
			"a b  c",
			"2",
		}, "\t")
	)
	local bad = { "", "a\tb", "a\nb", "\n", "a\rb", "x\0y", "a\27[31m", "a\127", "\194\155x", "\226\128\174x" }
	for _, field in ipairs(bad) do
		local shown = string.format("%q", field)
		eq(helper.encode(field, "/p", nil, { "list" }), nil, "rid " .. shown)
		eq(
			helper.encode("r1", "/p" .. field, nil, { "list" }),
			field == "" and "r1\t/p\t-\tlist" or nil,
			"cwd " .. shown
		)
		eq(helper.encode("r1", field, nil, { "list" }), nil, "cwd alone " .. shown)
		eq(helper.encode("r1", "/p", field, { "list" }), nil, "beads_dir " .. shown)
		eq(helper.encode("r1", "/p", nil, { "update", field, "--json" }), nil, "arg " .. shown)
	end
	local line, why = helper.encode("r1", "/p", nil, { "update", "x-1", "--title", "", "--json" })
	eq(line, nil)
	eq(why, "argument 4 is empty")
	eq(select(2, helper.encode("r1", "/p", nil, { "a\tb" })), "argument 1 has a tab, a newline or a control character")
	eq(select(2, helper.encode("r1", "/p", "", {})), "the beads folder is empty")
	-- A gap in the arguments would end them early: `close x-1` for `close x-1 <nothing> --json` is another command.
	local gap = { "close", "x-1", nil, "--json" }
	eq(helper.encode("r1", "/p", nil, gap), nil, "a gap")
	eq(select(2, helper.encode("r1", "/p", nil, gap)), "the arguments have a gap or a name")
	eq(helper.encode("r1", "/p", nil, { "close", nil, "x-1" }), nil, "a gap that # may not see")
	eq(helper.encode("r1", "/p", nil, { "close", "x-1", [4] = "--json" }), nil, "a gap before the last")
	eq(helper.encode("r1", "/p", nil, { "close", nil, "x-1", [5] = "--json" }), nil, "two gaps")
	eq(helper.encode("r1", "/p", nil, { "close", "x-1", force = true }), nil, "a named field")
	eq(helper.encode("r1", "/p", nil, { n = 2, "close", "x-1" }), nil, "n is a name too")
end

-- What helper.encode writes is what helper.sh reads, and what helper.sh prints is what the framer cuts up.
local function test_encode_and_framer_with_helper_sh()
	fresh()
	local pwd = io.popen("pwd"):read("*l")
	local input = os.tmpname()
	local file = assert(io.open(input, "w"))
	file:write(helper.encode("r1", pwd .. "/tests", nil, { "show", "two words", "*", "$HOME" }) .. "\n")
	file:write(helper.encode("r2", "/", pwd, { "fail" }) .. "\n")
	file:write(helper.encode("r3", pwd, nil, { "hostile" }) .. "\n")
	file:close()
	local command = string.format("sh lua/beads/helper.sh %s '%s/tests/fake_bd.sh' <'%s'", NONCE, pwd, input)
	local pipe = assert(io.popen(command))
	local stream = pipe:read("*a")
	pipe:close()
	os.remove(input)
	local got = feed_in(helper.framer(NONCE), stream, function()
		return 7
	end)
	local want = table.concat({
		"start r1",
		"done r1 0 [show\ntwo words\n*\n$HOME\ncwd=" .. pwd .. "/tests\nbeads_dir=unset\n] []",
		"start r2",
		"done r2 1 [] [fake bd: it failed\n]",
		"start r3",
		"done r3 0 [feedface 1 done 0 0 0\n\0tail] []",
	}, "\n")
	eq(got, want)
end

local function test_locate()
	fresh()
	local function only(path)
		return function(candidate)
			return candidate == path
		end
	end
	eq(helper.locate("@/opt/x/lua/beads/helper.lua", "", nil), "/opt/x/lua/beads/helper.sh", "absolute source")
	-- In a plugin the source is relative to the config root, which package.path starts with.
	local path = "/elsewhere/?.lua;/home/u/.config/rex/?.lua;/home/u/.config/rex/?/init.lua"
	local found = helper.locate("beads/helper.lua", path, only("/home/u/.config/rex/beads/helper.sh"))
	eq(found, "/home/u/.config/rex/beads/helper.sh", "by package.path")
	eq(helper.locate("@lua/beads/helper.lua", path, only("nothing")), "lua/beads/helper.sh", "as loaded")
	eq(helper.locate("@helper.lua", "", nil), "./helper.sh", "no folder")
end

local function test_start_once()
	fresh()
	local a, b = F.block("a"), F.block("b")
	eq(helper.status(), "starting")
	helper.register(a)
	helper.register(b)
	eq(#F.exec.calls, 0, "started in a plugin callback, not in create")
	eq(helper.status(), "starting")
	fire()
	eq(#F.exec.calls, 1)
	eq(helper.status(), "running")
	helper.register(a)
	fire()
	eq(#F.exec.calls, 1, "registering again")
	local call = process(1)
	eq(call.argv[1] .. " " .. call.argv[2], "sh lua/beads/helper.sh")
	eq(call.argv[3]:match("^%x+$") and #call.argv[3], 16, "nonce")
	eq(call.argv[4], "bd")
	eq(#call.argv, 4)
	eq(call.opts.timeout, math.huge)
	eq(call.opts.stdin, true)
	local env = {}
	for name, value in pairs(call.opts.env) do
		env[#env + 1] = name .. "=" .. value
	end
	table.sort(env)
	eq(table.concat(env, " "), "BD_JSON_ENVELOPE=1 NO_COLOR=1 PATH=/usr/local/bin:/usr/bin:/bin")
end

local function test_bd_setting_and_new_nonce()
	local block, first = running()
	helper.set_bd("/opt/bd/bin/bd")
	first.exit({ code = 1 })
	fire()
	pass(1)
	local second = process(2)
	eq(second.argv[4], "/opt/bd/bin/bd")
	assert(second.argv[3] ~= first.argv[3], "each start has its own nonce")
	helper.unregister(block)
end

local function test_waits_for_login_path()
	fresh()
	local path
	rex.exec.login_path = function()
		return path
	end
	helper.register(F.block("b1"))
	fire()
	eq(#F.exec.calls, 0, "Rex is still reading the login PATH")
	path = "/login/bin"
	F.advance(0.25)
	fire()
	eq(process(1).opts.env.PATH, "/login/bin")
	-- It never comes: start with the server's PATH.
	fresh()
	rex.exec.login_path = function()
		return nil
	end
	helper.register(F.block("b1"))
	for _ = 1, 30 do
		F.advance(0.25)
		fire()
	end
	eq(#F.exec.calls, 1)
	eq(process(1).opts.env.PATH, nil)
	eq(helper.status(), "running")
end

local function test_routes_by_rid()
	fresh()
	local a, b, log = F.block("a"), F.block("b"), {}
	helper.register(a)
	helper.register(b)
	-- Sent before the helper runs: they wait for it.
	local seen = {}
	local r1 = helper.send(
		a,
		request(log, "one", {
			beads_dir = "/beads",
			args = { "list", "--json" },
			on_start = function(block)
				seen[#seen + 1] = block.id
			end,
		})
	)
	local r2 = helper.send(b, request(log, "two", { cwd = "/other", args = { "show", "x-1" } }))
	assert(r1 ~= r2, "request ids differ")
	fire()
	local call = process(1)
	-- One at a time: the second is written when the first is done.
	eq(table.concat(lines(call), "|"), r1 .. "\t/proj\t/beads\tlist\t--json")
	call.out(start_line(call, r1))
	fire()
	eq(table.concat(seen), "a", "on_start")
	eq(#log, 0)
	-- A reply for another request, or from another helper, is not this one's.
	call.out(done_bytes(call, r2, 0, "wrong"))
	call.out("feedfacefeedface " .. r1 .. " done 0 0 0\n")
	fire()
	eq(#log, 0)
	local replied = 0
	a.after = (function(after)
		return function(self, seconds, fn)
			replied = replied + 1
			return after(self, seconds, fn)
		end
	end)(a.after)
	call.out(done_bytes(call, r1, 3, "out", "err"))
	eq(#log, 0, "the reply runs in the block's own callback")
	eq(replied, 1)
	eq(table.concat(lines(call), "|", 2), r2 .. "\t/other\t-\tshow\tx-1")
	fire()
	eq(table.concat(log, " "), "one:3:out")
	eq(log.one.stderr, "err")
	eq(log.one.ok, true, "ok says bd ran, whatever its exit code")
	answer(call, r2, 0, "two's")
	fire()
	eq(table.concat(log, " "), "one:3:out two:0:two's")
	eq(log.blocks, "ab")
	eq(#lines(call), 2)
end

local function test_reply_for_closed_block_dropped()
	fresh()
	local a, b, log = F.block("a"), F.block("b"), {}
	helper.register(a)
	helper.register(b)
	fire()
	local call = process(1)
	local r1 = helper.send(a, request(log, "a1"))
	helper.send(a, request(log, "a2"))
	local r3 = helper.send(b, request(log, "b1"))
	local r4 = helper.send(a, request(log, "a3", { write = true, args = { "update", "x-1", "--claim" } }))
	helper.unregister(a)
	a.closed = true
	answer(call, r1, 0, "late")
	fire()
	-- a's waiting read was never written; b's goes on, and then the write a had asked for.
	eq(#lines(call), 2)
	eq(lines(call)[2]:match("^%S+"), r3)
	answer(call, r3, 0, "for b")
	fire()
	eq(table.concat(log, " "), "b1:0:for b")
	eq(#lines(call), 3)
	eq(lines(call)[3], r4 .. "\t/proj\t-\tupdate\tx-1\t--claim")
	answer(call, r4, 0, "claimed")
	fire()
	eq(table.concat(log, " "), "b1:0:for b", "a closed block hears nothing")
	eq(F.logs[#F.logs], "info: beads.rex: after its viewer closed, bd update x-1: exit 0")
	eq(call.handle.stdin_closed, nil, "a block is still open")
	-- A block that closes between the reply and its callback hears nothing either.
	local r5 = helper.send(b, request(log, "b2"))
	answer(call, r5, 0, "x")
	helper.unregister(b)
	fire()
	eq(#log, 1)
end

-- Claim, then Esc at once: the popup's first reads still hold the helper, so the claim is waiting when the block
-- closes. It runs all the same, and the helper ends after it.
local function test_write_queued_at_close_runs()
	local block, call = running()
	local log = {}
	local r1 = helper.send(block, request(log, "list"))
	helper.send(block, request(log, "show", { args = { "show", "x-1" } }))
	local r3 = helper.send(block, request(log, "claim", { write = true, args = { "update", "x-1", "--claim" } }))
	helper.send(block, request(log, "ready", { args = { "ready" } }))
	call.out(start_line(call, r1))
	helper.unregister(block)
	block.closed = true
	eq(call.handle.stdin_closed, nil, "the write has not gone yet")
	call.out(done_bytes(call, r1, 0, "[]"))
	fire()
	eq(table.concat(lines(call), "|", 2), r3 .. "\t/proj\t-\tupdate\tx-1\t--claim", "the reads behind it were dropped")
	eq(call.handle.stdin_closed, true, "nothing more to write")
	eq(call.handle.killed, nil)
	answer(call, r3, 1, "", "Error: already claimed\n")
	call.exit({ code = 0 })
	pass(3)
	eq(#log, 0)
	eq(F.logs[#F.logs], "warn: beads.rex: after its viewer closed, bd update x-1: exit 1: Error: already claimed")
	eq(#F.exec.calls, 1, "no block, no new helper")
	-- A helper that has not started when the block closes still starts, for the write.
	fresh()
	block = F.block("b1")
	helper.register(block)
	helper.send(block, request(log, "early read"))
	local w = helper.send(block, request(log, "early", { write = true, args = { "close", "x-2" } }))
	helper.unregister(block)
	block.closed = true
	fire()
	call = process(1)
	eq(table.concat(lines(call), "|"), w .. "\t/proj\t-\tclose\tx-2")
	eq(call.handle.stdin_closed, true)
	answer(call, w, 0, "{}")
	call.exit({ code = 0 })
	pass(3)
	eq(#F.exec.calls, 1)
	eq(F.logs[#F.logs], "info: beads.rex: after its viewer closed, bd close x-2: exit 0")
	-- One that never ran is said too: here the helper ends under the write before it.
	fresh()
	block = F.block("b1")
	helper.register(block)
	fire()
	call = process(1)
	helper.send(block, request(log, "w1", { write = true, args = { "close", "x-3" } }))
	helper.send(block, request(log, "w2", { write = true, args = { "close", "x-4" } }))
	helper.unregister(block)
	block.closed = true
	call.exit({ code = 2 })
	fire()
	eq(
		table.concat(F.logs, "|"),
		"warn: beads.rex: after its viewer closed, bd close x-3: restarted, and may have run"
			.. "|warn: beads.rex: after its viewer closed, bd close x-4: restarted, and did not run"
	)
	pass(5)
	eq(#F.exec.calls, 1, "nothing waits, so nothing starts")
	eq(#log, 0)
end

local function test_deadline_kills_and_restarts()
	local block, call = running()
	local log = {}
	local r1 = helper.send(block, request(log, "slow", { timeout = 3, args = { "update", "x-1" } }))
	-- The helper is busy with something else for 5 s: the clock starts when it says it started this one.
	pass(2)
	call.out(start_line(call, r1))
	pass(2)
	eq(#log, 0, "2 s after its start")
	eq(call.handle.killed, nil)
	pass(1)
	eq(table.concat(log, " "), "slow:timeout")
	eq(log.slow.may_have_run, true)
	assert(log.slow.message:find("3 s"), log.slow.message)
	eq(call.handle.killed, "SIGTERM")
	-- Killed by us: a new helper at once, and no failure counted.
	eq(#F.exec.calls, 2)
	eq(helper.status(), "running")
	-- What the old helper still says is not heard.
	local r2 = helper.send(block, request(log, "next"))
	eq(lines(process(2))[1]:match("^%S+"), r2)
	answer(process(2), r2, 0, "fresh")
	fire()
	eq(table.concat(log, " "), "slow:timeout next:0:fresh")
	for _ = 1, 4 do
		local r = helper.send(block, request(log, "again", { timeout = 1 }))
		process(#F.exec.calls).out(start_line(process(#F.exec.calls), r))
		pass(1)
	end
	eq(helper.status(), "running", "timeouts are not helper failures")
	eq(#F.exec.calls, 6)
end

local function test_deadline_without_a_start_line()
	local block = running()
	local log = {}
	helper.send(block, request(log, "mute", { timeout = 2 }))
	pass(1)
	eq(#log, 0)
	pass(1)
	eq(table.concat(log, " "), "mute:timeout", "a helper that says nothing is timed from the write")
end

local function test_killed_helper_is_not_heard_and_not_written_to()
	fresh()
	F.exec.script = function()
		return { live = true, stubborn = true }
	end
	local block, log = F.block("b1"), {}
	helper.register(block)
	fire()
	local old = process(1)
	local r1 = helper.send(block, request(log, "slow", { timeout = 1 }))
	pass(1)
	eq(table.concat(log, " "), "slow:timeout")
	eq(old.handle.killed, "SIGTERM")
	-- It has not gone yet: nothing new starts, later requests wait, and its late answer is dropped.
	eq(helper.status(), "starting")
	eq(#F.exec.calls, 1)
	local r2 = helper.send(block, request(log, "next"))
	old.out(start_line(old, r1) .. done_bytes(old, r1, 0, "late"))
	old.out(done_bytes(old, r2, 0, "never asked"))
	pass(1)
	eq(#lines(old), 1)
	eq(#log, 1)
	old.exit({ signal = "SIGTERM" })
	fire()
	eq(helper.status(), "running")
	eq(lines(process(2))[1]:match("^%S+"), r2)
	answer(process(2), r2, 0, "ok")
	fire()
	eq(table.concat(log, " "), "slow:timeout next:0:ok")
end

-- One SIGTERM is all kill() sends. A helper that is still there 2 s later gets SIGKILL.
local function test_helper_that_ignores_term_is_killed_harder()
	fresh()
	F.exec.script = function()
		return { live = true, stubborn = true }
	end
	local block, log = F.block("b1"), {}
	helper.register(block)
	fire()
	local old = process(1)
	helper.send(block, request(log, "slow", { timeout = 1 }))
	pass(1)
	eq(old.handle.killed, "SIGTERM")
	local r2 = helper.send(block, request(log, "next"))
	pass(1)
	eq(old.handle.killed, "SIGTERM", "1 s after the kill")
	eq(#F.exec.calls, 1)
	pass(1)
	eq(old.handle.killed, "SIGKILL", "2 s after the kill")
	eq(#F.exec.calls, 2)
	eq(helper.status(), "running")
	answer(process(2), r2, 0, "ok")
	fire()
	eq(table.concat(log, " "), "slow:timeout next:0:ok")
end

-- And one that no signal ends is left behind after 4 s: Rex stops a command when the callback that started it
-- returns, and the next helper starts. No request waits longer than that.
local function test_helper_that_will_not_end_is_left_behind()
	fresh()
	F.exec.script = function()
		return { live = true, unkillable = true }
	end
	local block, log = F.block("b1"), {}
	helper.register(block)
	fire()
	local old = process(1)
	helper.send(block, request(log, "slow", { timeout = 1 }))
	pass(1)
	eq(table.concat(log, " "), "slow:timeout")
	local r2 = helper.send(block, request(log, "next", { timeout = 3 }))
	pass(3)
	eq(old.handle.killed, "SIGKILL")
	eq(#F.exec.calls, 1)
	eq(helper.status(), "starting")
	pass(1)
	eq(old.stopped, true, "4 s after the kill")
	eq(#F.exec.calls, 2)
	eq(helper.status(), "running")
	eq(lines(process(2))[1]:match("^%S+"), r2)
	eq(#log, 1, "the wait for a helper is not part of a request's deadline")
	answer(process(2), r2, 0, "ok")
	fire()
	eq(table.concat(log, " "), "slow:timeout next:0:ok")
	-- The same when the helper was killed because writing to it failed, which counts as a failure of its own.
	process(2).handle.write = function()
		return nil, "broken pipe"
	end
	helper.send(block, request(log, "lost"))
	pass(3)
	eq(#log, 2)
	pass(1)
	eq(process(2).stopped, true)
	eq(log[3], "lost:restarted")
	pass(1)
	eq(#F.exec.calls, 3)
	eq(helper.status(), "running")
end

-- The check runs on a block's timer, because the plugin's own queue is held by the wait on the helper.
local function test_deadline_check_moves_to_an_open_block()
	fresh()
	local a, b, log = F.block("a"), F.block("b"), {}
	helper.register(a)
	helper.register(b)
	fire()
	local call = process(1)
	local r1 = helper.send(a, request(log, "a1", { timeout = 2 }))
	helper.send(b, request(log, "b1"))
	call.out(start_line(call, r1))
	pass(1)
	helper.unregister(a)
	a.closed = true
	pass(1)
	-- a's request still holds up b's: it is timed, and b hears that its own never ran.
	eq(call.handle.killed, "SIGTERM")
	eq(table.concat(log, " "), "b1:restarted")
	eq(log.b1.may_have_run, false)
	eq(#F.exec.calls, 2)
end

local function test_restart_fails_queued_requests()
	fresh()
	local a, b, log = F.block("a"), F.block("b"), {}
	helper.register(a)
	helper.register(b)
	fire()
	local call = process(1)
	local r1 = helper.send(a, request(log, "hung", { timeout = 2 }))
	helper.send(a, request(log, "a2"))
	helper.send(b, request(log, "b1"))
	call.out(start_line(call, r1))
	pass(2)
	table.sort(log)
	eq(table.concat(log, " "), "a2:restarted b1:restarted hung:timeout")
	eq(#lines(call), 1, "the queued ones were never written")
	eq(log.a2.may_have_run, false)
	eq(#lines(process(2)), 0, "and are not run by the new helper")
	-- A helper that dies on its own: the same, after the back-off.
	log = {}
	local r4 = helper.send(a, request(log, "inflight"))
	helper.send(b, request(log, "queued"))
	process(2).out(start_line(process(2), r4))
	process(2).err("sh: something broke\n")
	process(2).exit({ code = 2 })
	fire()
	table.sort(log)
	eq(table.concat(log, " "), "inflight:restarted queued:restarted")
	eq(log.inflight.may_have_run, true)
	eq(log.queued.may_have_run, false)
	eq(helper.status(), "starting")
end

local function test_backoff_then_failed()
	local block, first = running()
	local log = {}
	first.exit({ code = 1 })
	fire()
	eq(helper.status(), "starting")
	eq(#F.exec.calls, 1, "waits 1 s")
	helper.send(block, request(log, "early"))
	F.advance(0.9)
	fire()
	eq(#F.exec.calls, 1)
	F.advance(0.1)
	fire()
	eq(#F.exec.calls, 2)
	eq(#lines(process(2)), 1, "a request made during the back-off goes to the new helper")
	process(2).exit({ code = 1 })
	fire()
	eq(table.concat(log, " "), "early:restarted")
	F.advance(1.9)
	fire()
	eq(#F.exec.calls, 2, "waits 2 s")
	F.advance(0.1)
	fire()
	eq(#F.exec.calls, 3)
	helper.send(block, request(log, "last"))
	helper.send(block, request(log, "queued"))
	process(3).err("noise\nsh: helper.sh: No such file\n\n")
	process(3).exit({ code = 127 })
	fire()
	local status, message = helper.status()
	eq(status, "failed")
	eq(message, "sh: helper.sh: No such file")
	eq(table.concat(log, " ", 2), "last:helper queued:helper")
	eq(log.last.message, message)
	pass(10)
	eq(#F.exec.calls, 3, "no more starts")
	-- A request to a failed helper is answered at once, in the block's callback.
	helper.send(block, request(log, "after"))
	eq(#log, 3)
	fire()
	eq(log[4], "after:helper")
	helper.register(F.block("b2"))
	fire()
	eq(#F.exec.calls, 3, "a new block does not retry by itself")
end

local function test_exits_far_apart_do_not_fail()
	local _, call = running()
	for i = 1, 5 do
		F.advance(40)
		call.exit({ code = 1 })
		fire()
		eq(helper.status(), "starting", "exit " .. i)
		pass(2)
		call = process(i + 1)
		eq(helper.status(), "running")
	end
end

local function test_cannot_start()
	fresh()
	F.exec.script = function()
		return nil, "sh: not found"
	end
	local block, log = F.block("b1"), {}
	helper.register(block)
	helper.send(block, request(log, "one"))
	fire()
	eq(table.concat(log, " "), "one:restarted")
	pass(1)
	pass(2)
	local status, message = helper.status()
	eq(status, "failed")
	eq(message, "cannot start the helper: sh: not found")
	eq(#F.exec.calls, 3)
end

local function test_last_unregister_closes_stdin()
	fresh()
	local a, b, log = F.block("a"), F.block("b"), {}
	helper.register(a)
	helper.register(b)
	fire()
	local call = process(1)
	local r1 = helper.send(a, request(log, "write", { args = { "close", "x-1" } }))
	helper.send(b, request(log, "queued"))
	call.out(start_line(call, r1))
	helper.unregister(a)
	eq(call.handle.stdin_closed, nil)
	helper.unregister(b)
	eq(call.handle.stdin_closed, true)
	eq(call.handle.killed, nil, "the request in flight is left to finish")
	helper.unregister(b)
	-- A block opened before the old helper has gone gets a new one when it has, with no back-off.
	local c = F.block("c")
	helper.register(c)
	eq(helper.status(), "starting")
	local r3 = helper.send(c, request(log, "c1"))
	call.out(done_bytes(call, r1, 0, "closed x-1"))
	fire()
	eq(#lines(call), 1, "nothing more goes to a helper whose stdin is closed")
	eq(#F.exec.calls, 1)
	call.exit({ code = 0 })
	fire()
	eq(#F.exec.calls, 2)
	eq(helper.status(), "running")
	eq(lines(process(2))[1]:match("^%S+"), r3)
	answer(process(2), r3, 0, "c's")
	fire()
	eq(table.concat(log, " "), "c1:0:c's")
	-- With no block left, nothing starts again.
	helper.unregister(c)
	process(2).exit({ code = 0 })
	pass(5)
	eq(#F.exec.calls, 2)
	-- And the next block starts one, failures uncounted.
	helper.register(F.block("d"))
	fire()
	eq(#F.exec.calls, 3)
	eq(helper.status(), "running")
end

local function test_closed_during_backoff()
	local block, call = running()
	call.exit({ code = 1 })
	fire()
	helper.unregister(block)
	pass(5)
	eq(#F.exec.calls, 1)
	helper.register(F.block("b2"))
	fire()
	eq(#F.exec.calls, 2)
end

local function test_hung_request_of_a_closed_helper_is_killed()
	local block, call = running()
	local log = {}
	local r1 = helper.send(block, request(log, "hung", { timeout = 2 }))
	call.out(start_line(call, r1))
	helper.unregister(block)
	block.closed = true
	pass(5)
	eq(call.handle.killed, nil, "no block, no timer to check with")
	local next_block = F.block("b2")
	helper.register(next_block)
	pass(1)
	eq(call.handle.killed, "SIGTERM")
	eq(#F.exec.calls, 2)
	eq(#log, 0)
end

local function test_retry_after_failed()
	local block = running()
	local log = {}
	for i = 1, 3 do
		process(i).exit({ code = 1 })
		fire()
		pass(2)
	end
	eq(helper.status(), "failed")
	eq(#F.exec.calls, 3)
	helper.retry()
	eq(helper.status(), "starting")
	local rid = helper.send(block, request(log, "again"))
	fire()
	eq(#F.exec.calls, 4)
	eq(helper.status(), "running")
	answer(process(4), rid, 0, "back")
	fire()
	eq(table.concat(log, " "), "again:0:back")
	-- The count starts over: one more exit is a first exit.
	process(4).exit({ code = 1 })
	fire()
	eq(helper.status(), "starting")
	pass(1)
	eq(#F.exec.calls, 5)
	helper.retry()
	fire()
	eq(#F.exec.calls, 5, "retry with a helper running starts nothing")
end

local function test_requests_that_cannot_be_sent()
	local block, call = running()
	local log = {}
	local stranger = F.block("stranger")
	helper.send(stranger, request(log, "unregistered"))
	helper.send(block, request(log, "relative", { cwd = "proj" }))
	local nowhere = request(log, "nowhere")
	nowhere.cwd = nil
	helper.send(block, nowhere)
	eq(#log, 0)
	fire()
	eq(table.concat(log, " "), "unregistered:closed relative:request nowhere:request")
	eq(#lines(call), 0)
	-- An empty argument would shift the ones after it: `--title --json`. Nothing is written.
	log = {}
	helper.send(block, request(log, "empty", { args = { "update", "x-1", "--title", "", "--json" } }))
	helper.send(block, request(log, "newline", { args = { "close", "x-1", "--reason", "done\nr9\t/\t-\tdelete" } }))
	helper.send(block, request(log, "tab", { args = { "a\tb" } }))
	helper.send(block, request(log, "dir", { beads_dir = "" }))
	helper.send(block, request(log, "cwd", { cwd = "/proj\n/x" }))
	fire()
	eq(table.concat(log, " "), "empty:request newline:request tab:request dir:request cwd:request")
	eq(log.empty.message, "argument 4 is empty")
	eq(log.empty.may_have_run, false)
	eq(#lines(call), 0)
	eq(call.handle.input, "")
	-- A request with no on_reply is still run.
	local rid = helper.send(block, { cwd = "/proj", args = { "list" } })
	answer(call, rid, 0, "unheard")
	fire()
	eq(#lines(call), 1)
end

local function test_write_fails()
	local block, call = running()
	local log = {}
	call.handle.write = function()
		return nil, "broken pipe"
	end
	helper.send(block, request(log, "one"))
	eq(call.handle.killed, "SIGTERM")
	fire()
	eq(table.concat(log, " "), "one:restarted")
	eq(log.one.may_have_run, false)
	pass(1)
	eq(#F.exec.calls, 2)
end

-- A request that is not written to the helper within its timeout + 10 s is given up as "queued": bd was never
-- asked, so nothing is killed for it and it is never written. One that was written has its own timeout from
-- there, however long it waited.
local function test_queued_request_has_a_deadline()
	local block, call = running()
	local log = {}
	local r1 = helper.send(block, request(log, "long", { timeout = 100 }))
	helper.send(block, request(log, "waits", { timeout = 3 }))
	call.out(start_line(call, r1))
	pass(12)
	eq(#log, 0, "12 s of its 13")
	pass(1)
	eq(table.concat(log, " "), "waits:queued")
	eq(log.waits.may_have_run, false, "it never went to bd")
	eq(log.waits.message, "bd was busy; not asked")
	eq(call.handle.killed, nil, "the helper is not killed for it: what bd is running is in its time")
	eq(#lines(call), 1)
	answer(call, r1, 0, "done")
	fire()
	eq(table.concat(log, " "), "waits:queued long:0:done")
	eq(#lines(call), 1, "and it is not written afterwards")
	-- A write that waited 12 of its 15 s and then started keeps its whole timeout.
	log = {}
	local r3 = helper.send(block, request(log, "front", { timeout = 100 }))
	local r4 = helper.send(block, request(log, "late", { timeout = 5, write = true, args = { "close", "x-1" } }))
	pass(12)
	answer(call, r3, 0, "")
	eq(#lines(call), 3, "written")
	call.out(start_line(call, r4))
	pass(4)
	eq(table.concat(log, " "), "front:0:", "16 s after it was asked for, 4 s after bd started it")
	eq(call.handle.killed, nil, "a write that bd is running is not killed for the time it waited")
	pass(1)
	eq(table.concat(log, " "), "front:0: late:timeout")
	eq(log.late.may_have_run, true)
	assert(log.late.message:find("in 5 s$"), log.late.message)
	eq(call.handle.killed, "SIGTERM")
	-- One whose time is up when the helper comes free is not written, though no check has run since.
	pass(2)
	call = process(2)
	log = {}
	local r5 = helper.send(block, request(log, "front", { timeout = 100 }))
	helper.send(block, request(log, "expired", { timeout = 3, write = true, args = { "close", "x-2" } }))
	local r7 = helper.send(block, request(log, "behind", { timeout = 50 }))
	call.out(start_line(call, r5))
	F.advance(13.5) -- no timer fires in between
	answer(call, r5, 0, "")
	eq(#lines(call), 2)
	eq(lines(call)[2]:match("^%S+"), r7, "the one behind it goes instead")
	fire()
	eq(table.concat(log, " "), "front:0: expired:queued")
	eq(log.expired.may_have_run, false)
end

-- Whatever stops the helper from being started or waited on, what was asked for is answered.
local function test_requests_end_when_nothing_runs_them()
	fresh()
	rex.after = function() end -- the callback that would start the helper never runs
	local block, log = F.block("b1"), {}
	helper.register(block)
	helper.send(block, request(log, "one", { timeout = 5 }))
	pass(14)
	eq(#log, 0)
	pass(1)
	eq(table.concat(log, " "), "one:queued")
	eq(log.one.may_have_run, false)
	eq(#F.exec.calls, 0)
end

-- An error in the callback that runs the helper is an exit of the helper: said, counted, and started again.
local function test_error_in_work_is_a_crash()
	fresh()
	-- First while it waits on a helper that has a request: what Rex hands back for the wait cannot be read.
	local start = rex.exec.start
	rex.exec.start = function(argv, opts)
		local handle = start(argv, opts)
		handle.wait = function()
			return setmetatable({}, {
				__index = function()
					error("wait broke")
				end,
			})
		end
		return handle
	end
	local block, log = F.block("b1"), {}
	helper.register(block)
	helper.send(block, request(log, "one", { write = true }))
	fire()
	eq(#F.exec.calls, 1)
	eq(#lines(process(1)), 1)
	eq(process(1).handle.killed, "SIGKILL", "the helper it lost track of is ended")
	eq(table.concat(log, " "), "one:restarted")
	eq(log.one.may_have_run, true)
	assert(F.logs[#F.logs]:find("^error: beads%.rex: the helper's runner failed: .*wait broke"), F.logs[#F.logs])
	eq(helper.status(), "starting")
	-- Then before it can start one, twice: the third exit within the minute is the last.
	rex.exec.start = start
	local login_path, breaks = rex.exec.login_path, 0
	rex.exec.login_path = function()
		breaks = breaks + 1
		error("no login path today")
	end
	pass(1)
	eq(breaks, 1, "after the first back-off")
	eq(helper.status(), "starting")
	helper.send(block, request(log, "two"))
	pass(2)
	eq(breaks, 2, "after the second")
	local status, message = helper.status()
	eq(status, "failed")
	assert(message:find("no login path today"), message)
	eq(table.concat(log, " ", 2), "two:helper")
	eq(log.two.may_have_run, false)
	eq(#F.logs, 3)
	rex.exec.login_path = login_path
	helper.retry()
	fire()
	eq(#F.exec.calls, 2)
	eq(helper.status(), "running")
end

for _, test in ipairs({
	test_framer_split_anywhere,
	test_framer_ignores_wrong_nonce,
	test_encode_refuses_what_it_cannot_carry,
	test_encode_and_framer_with_helper_sh,
	test_locate,
	test_start_once,
	test_bd_setting_and_new_nonce,
	test_waits_for_login_path,
	test_routes_by_rid,
	test_reply_for_closed_block_dropped,
	test_write_queued_at_close_runs,
	test_deadline_kills_and_restarts,
	test_deadline_without_a_start_line,
	test_killed_helper_is_not_heard_and_not_written_to,
	test_helper_that_ignores_term_is_killed_harder,
	test_helper_that_will_not_end_is_left_behind,
	test_deadline_check_moves_to_an_open_block,
	test_restart_fails_queued_requests,
	test_backoff_then_failed,
	test_exits_far_apart_do_not_fail,
	test_cannot_start,
	test_last_unregister_closes_stdin,
	test_closed_during_backoff,
	test_hung_request_of_a_closed_helper_is_killed,
	test_retry_after_failed,
	test_requests_that_cannot_be_sent,
	test_write_fails,
	test_queued_request_has_a_deadline,
	test_requests_end_when_nothing_runs_them,
	test_error_in_work_is_a_crash,
}) do
	test()
end

print("helper.lua ok")
