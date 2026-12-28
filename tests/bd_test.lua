package.path = "lua/?.lua;tests/?.lua;" .. package.path
local F = require("fake_rex")
F.install()
local bd = require("beads.bd")

local function eq(got, want, what)
	assert(got == want, (what or "") .. ": got " .. tostring(got) .. ", want " .. tostring(want))
end

-- Arrays compared element by element, so an argument with a space cannot pass for two.
local function argv(got, want, what)
	eq(#got, #want, (what or "argv") .. " length (" .. table.concat(got, "|") .. ")")
	for i = 1, #want do
		eq(got[i], want[i], (what or "argv") .. " [" .. i .. "]")
	end
end

local project = { dir = "/work/shed", beads_dir = "/work/shed/.beads" }

-- A client whose runner records every request; reply() answers the last one as helper.lua would.
local function client()
	local sent = {}
	local c = bd.new(function(req)
		sent[#sent + 1] = req
		return "r" .. #sent
	end, {})
	local function reply(result)
		sent[#sent].on_reply({ id = "block" }, result)
	end
	return c, sent, reply
end

local function ran(code, stdout, stderr)
	return { ok = true, code = code, stdout = stdout or "", stderr = stderr or "" }
end

-- Runs one call, answers it, and returns what the callback got.
local function answered(call, result)
	local c, sent, reply = client()
	local got
	call(c, function(r)
		assert(not got, "two replies")
		got = r
	end)
	eq(#sent, 1, "requests")
	reply(result)
	return assert(got, "no reply")
end

local function list(c, cb)
	c:list(project, {}, cb)
end

local function claim(c, cb)
	c:claim(project, "t-1", cb)
end

local function none() end

local tests = {}

function tests.test_reads_are_readonly_json()
	local c, sent = client()
	c:version(project, none)
	c:context(project, none)
	c:statuses(project, none)
	c:types(project, none)
	c:list(project, {}, none)
	c:list(project, { all = true }, none)
	c:ready(project, none)
	c:blocked(project, none)
	c:show(project, "t-1.2", none)
	local want = {
		{ "version" },
		{ "context" },
		{ "statuses" },
		{ "types" },
		{ "list", "--limit", "0" },
		{ "list", "--all", "--limit", "0" },
		{ "ready", "--limit", "0" },
		{ "blocked" },
		{ "show", "t-1.2", "--include-comments" },
	}
	eq(#sent, #want, "requests")
	for i, args in ipairs(want) do
		args[#args + 1] = "--readonly"
		args[#args + 1] = "--json"
		argv(sent[i].args, args, "read " .. i)
		eq(sent[i].cwd, "/work/shed")
		eq(sent[i].beads_dir, "/work/shed/.beads")
		eq(sent[i].write, nil, "a read is not marked as a write")
	end
end

function tests.test_write_argv_exact()
	local c, sent = client()
	c:claim(project, "t-1", none)
	c:set_status(project, "t-1", "in_progress", "open", none)
	c:set_priority(project, "t-1", 0, none)
	c:close(project, "t-1", nil, none)
	c:close(project, "t-1", "done", none)
	c:close(project, "t-1", "", none)
	c:reopen(project, "t-1", none)
	c:create(project, { title = "Fix the roof", type = "task", priority = 2 }, none)
	c:create(project, { title = "Felt", type = "bug", priority = 1, parent = "t-1" }, none)
	-- bd takes a title that starts with "-" only through --title.
	c:create(project, { title = "--force", type = "task", priority = 2 }, none)
	local want = {
		{ "update", "t-1", "--claim", "--json" },
		{ "update", "t-1", "--status", "in_progress", "--if-status", "open", "--json" },
		{ "update", "t-1", "-p", "0", "--json" },
		{ "close", "t-1", "--json" },
		{ "close", "t-1", "--reason=done", "--json" },
		{ "close", "t-1", "--json" },
		{ "reopen", "t-1", "--json" },
		{ "create", "Fix the roof", "-t", "task", "-p", "2", "--json" },
		{ "create", "Felt", "-t", "bug", "-p", "1", "--parent", "t-1", "--json" },
		{ "create", "--title=--force", "-t", "task", "-p", "2", "--json" },
	}
	eq(#sent, #want, "requests")
	for i, args in ipairs(want) do
		argv(sent[i].args, args, "write " .. i)
		eq(sent[i].timeout, 15, "write timeout")
		eq(sent[i].write, true, "the runner is told it is a write, to keep it when its block closes")
	end
end

function tests.test_write_preparation()
	local c, sent = client()
	c:set_priority(project, "t-1", 3, none)
	local check = sent[1].prepare
	argv(check.args, { "show", "t-1", "--readonly", "--json" })
	local args, refusal = check.finish(ran(0, '[{"id":"t-12","revision":"2"}]'))
	eq(args, nil, "an abbreviated ID never gets a write")
	eq(refusal.error, "wrong_id")
	eq(refusal.may_have_run, false)
	args = assert(check.finish(ran(0, '[{"id":"t-1","revision":"9223372036854775807"}]')))
	argv(args, { "update", "t-1", "-p", "3", "--json", "--if-revision=9223372036854775807" })
	args = assert(check.finish(ran(0, '[{"id":"t-1","revision":"-3920103489488982683"}]')))
	eq(args[#args], "--if-revision=-3920103489488982683")
	args, refusal = check.finish(ran(0, '[{"id":"t-1"}]'))
	eq(args, nil)
	eq(refusal.error, "refused")
end

function tests.test_timeouts()
	local c, sent = client()
	c:version(project, none)
	c:context(project, none)
	c:statuses(project, none)
	c:types(project, none)
	for i = 1, 4 do
		eq(sent[i].timeout, 15, "once per project " .. i)
	end
	c:list(project, {}, none)
	c:list(project, { first = true }, none)
	c:list(project, { manual = true }, none)
	c:ready(project, none)
	c:ready(project, none, { first = true })
	c:blocked(project, none)
	c:blocked(project, none, { manual = true })
	c:show(project, "t-1", none)
	local want = { 10, 15, 15, 10, 15, 10, 15, 10 }
	for i, seconds in ipairs(want) do
		eq(sent[4 + i].timeout, seconds, "request " .. (4 + i))
	end
end

function tests.test_reason_one_arg()
	local c, sent = client()
	c:close(project, "t-1", "done; rm -rf /", none)
	argv(sent[1].args, { "close", "t-1", "--reason=done; rm -rf /", "--json" })
	-- The helper cannot carry a newline or a tab, so they are gone before the request.
	c:close(project, "t-1", "two\nlines\there", none)
	eq(sent[2].args[3], "--reason=two lines  here")
end

function tests.test_invalid_id_never_runs()
	for _, id in ipairs({ "-rf", "a b", "", ".x", "a;b", false }) do
		local c, sent = client()
		local calls = {
			function(cb)
				return c:show(project, id, cb)
			end,
			function(cb)
				return c:claim(project, id, cb)
			end,
			function(cb)
				return c:set_status(project, id, "open", "closed", cb)
			end,
			function(cb)
				return c:set_priority(project, id, 1, cb)
			end,
			function(cb)
				return c:close(project, id, nil, cb)
			end,
			function(cb)
				return c:reopen(project, id, cb)
			end,
			function(cb)
				return c:create(project, { title = "x", type = "task", priority = 1, parent = id or "-p" }, cb)
			end,
		}
		for i, call in ipairs(calls) do
			local got
			eq(
				call(function(r)
					got = r
				end),
				nil,
				"rid"
			)
			eq(got.ok, false, "call " .. i)
			eq(got.kind, "refused", "call " .. i)
		end
		eq(#sent, 0, "ran with " .. tostring(id))
	end
	eq(bd.valid_id("t-1.2_x"), true)
	eq(bd.valid_id("-t"), false)
end

-- What the runner would be given must be what it accepts: no empty field, and none that clean_line would change.
function tests.test_user_text_is_cleaned()
	local c, sent = client()
	c:close(project, "t-1", "   ", none)
	c:close(project, "t-1", "\1\27", none)
	argv(sent[1].args, { "close", "t-1", "--json" })
	argv(sent[2].args, { "close", "t-1", "--json" })
	c:create(project, { title = "Fix\tthe\r\nroof\27", type = "task", priority = 2 }, none)
	eq(sent[3].args[2], "Fix  the  roof")
	c:list({ dir = "/w", beads_dir = "" }, {}, none)
	eq(sent[4].beads_dir, nil)
	local got
	c:create(project, { title = "\n\27", type = "task", priority = 2 }, function(r)
		got = r
	end)
	eq(got.kind, "refused")
	eq(#sent, 4)
end

-- The helper drops an empty argument, which would leave a flag to take the next one as its value.
function tests.test_blank_values_never_run()
	local c, sent = client()
	local refused = 0
	local function cb(r)
		eq(r.kind, "refused")
		refused = refused + 1
	end
	c:set_status(project, "t-1", "", "open", cb)
	c:set_status(project, "t-1", "open", nil, cb)
	c:set_status(project, "t-1", "open", "\1", cb)
	c:set_priority(project, "t-1", nil, cb)
	c:set_priority(project, "t-1", 5, cb)
	c:set_priority(project, "t-1", 1.5, cb)
	c:create(project, { title = "  ", type = "task", priority = 1 }, cb)
	c:create(project, { title = "x", type = "", priority = 1 }, cb)
	c:create(project, { title = "x", type = "task" }, cb)
	eq(refused, 9)
	eq(#sent, 0)
end

function tests.test_classify_errors()
	local cases = {
		{ "not_found", list, ran(127, "", "sh: bd: command not found\n"), "sh: bd: command not found" },
		{
			"not_project",
			function(c, cb)
				c:context(project, cb)
			end,
			ran(1, '{"data":{"error":"no .beads directory found"},"schema_version":1}'),
			"no .beads directory found",
		},
		{
			"not_project",
			function(c, cb)
				c:context(project, cb)
			end,
			ran(0, '{"data":{"repo_root":"/x"},"schema_version":1}'),
		},
		{
			"unreachable",
			list,
			ran(1, "", "Warning: a\nWarning: b\nError: failed to open database: refused\nStart that server.\n"),
			"Error: failed to open database: refused",
			"Start that server.",
		},
		{
			"unreachable",
			list,
			ran(1, '{"data":{"error":"Dolt server unreachable","hint":"start it"},"schema_version":1}'),
			"Dolt server unreachable",
			"start it",
		},
		{
			"stale",
			claim,
			ran(
				13,
				"",
				'Error updating t-1: status mismatch\n{"data":{"error":"1 of 1 issues failed to update",'
					.. '"failed":[{"id":"t-1","error":"status mismatch"}]},"schema_version":1}\n'
			),
			"status mismatch",
		},
		{ "retry", claim, ran(14, "", "migration freeze\n"), "migration freeze" },
		{ "refused", claim, ran(1, "", "one\ntwo\nthree\n"), "one", "two" },
		{ "refused", claim, ran(2, "", ""), "bd exit 2" },
		-- A write bd has nothing to do for: exit 0, no JSON.
		{ "refused", claim, ran(0, "", "t-1 is already open\n"), "t-1 is already open" },
		{ "bad_json", list, ran(0, "not json\nmore"), "not json" },
		{ "bad_json", list, ran(0, "") },
		{ "bad_json", list, ran(0, "3") },
		{
			"timeout",
			claim,
			{ ok = false, error = "timeout", message = "no answer", may_have_run = true },
			"no answer",
		},
		{ "restarted", claim, { ok = false, error = "restarted", message = "m", may_have_run = false }, "m" },
		{ "queued", claim, { ok = false, error = "queued", message = "m", may_have_run = false }, "m" },
		{ "helper", claim, { ok = false, error = "helper", message = "m", may_have_run = false }, "m" },
		{ "helper", claim, { ok = false, error = "closed", message = "m", may_have_run = false }, "m" },
		{
			"refused",
			claim,
			{ ok = false, error = "request", message = "m", may_have_run = false },
			"cannot send this to bd: m",
		},
	}
	for i, case in ipairs(cases) do
		local kind, call, result, message, hint = unpack(case, 1, 5)
		local got = answered(call, result)
		eq(got.ok, false, "case " .. i)
		eq(got.kind, kind, "case " .. i)
		if message then
			eq(got.message, message, "case " .. i .. " message")
		end
		if hint then
			eq(got.hint, hint, "case " .. i .. " hint")
		end
		if result.ok then
			eq(got.code, result.code, "case " .. i .. " code")
		end
	end
end

function tests.test_may_have_run()
	local function of(result, call)
		return answered(call or claim, result).may_have_run
	end
	eq(of({ ok = false, error = "timeout", may_have_run = true }), true)
	eq(of({ ok = false, error = "restarted", may_have_run = false }), false)
	eq(of(ran(1, "", "no")), false, "bd said no")
	eq(of(ran(0, '[{"id":"t-1","ti')), true, "cut off")
	eq(of(ran(143, "")), true, "ended by a signal")
	eq(of(ran(0, '[{"id":"t-10"}]')), true, "another issue was written")
	eq(of(ran(0, "cut", ""), list), false, "a read changes nothing")
end

function tests.test_messages_are_clean()
	local got = answered(claim, ran(1, "", "bad \27[31mred\n"))
	eq(got.message, "bad [31mred")
end

function tests.test_envelope_and_bare()
	for _, stdout in ipairs({ '[{"id":"t-1"}]', '{"schema_version":1,"data":[{"id":"t-1"}]}' }) do
		local got = answered(list, ran(0, stdout, "note: something\n"))
		eq(got.ok, true)
		eq(got.data[1].id, "t-1")
		eq(got.raw, stdout, "raw")
	end
	local empty = answered(list, ran(0, '{"data":[],"schema_version":1}'))
	eq(empty.ok, true)
	eq(#empty.data, 0)
	eq(empty.data.schema_version, nil)
	local context = answered(function(c, cb)
		c:context(project, cb)
	end, ran(0, '{"beads_dir":"/x/.beads","bd_version":"1.4.1"}'))
	eq(context.data.bd_version, "1.4.1")
end

function tests.test_wrong_id_detected()
	for _, stdout in ipairs({ '[{"id":"t-10"}]', '{"data":[{"id":"t-1"},{"id":"t-10"}]}', "[]", '{"title":"x"}' }) do
		eq(answered(claim, ran(0, stdout)).kind, "wrong_id", stdout)
	end
	eq(answered(claim, ran(0, '{"data":[{"id":"t-1"}],"schema_version":1}')).ok, true)
	local function create(c, cb)
		c:create(project, { title = "x", type = "task", priority = 2 }, cb)
	end
	local made = answered(create, ran(0, '{"data":{"id":"t-9","title":"x"},"schema_version":1}'))
	eq(made.data.id, "t-9")
end

function tests.test_sync_runner_same_shape()
	F.install()
	F.exec.script = function()
		return { stdout = '{"data":[{"id":"t-1"}],"schema_version":1}' }
	end
	local runner = bd.sync_runner({ bd = "/opt/bd" })
	local c = bd.new(runner, {})
	local got
	local rid = c:list(project, {}, function(r)
		got = r
	end)
	assert(rid, "rid")
	assert(got and got.ok, "replied before returning")
	eq(got.data[1].id, "t-1")
	local call = F.exec.calls[1]
	argv(call.argv, { "/opt/bd", "list", "--limit", "0", "--readonly", "--json" })
	eq(call.opts.cwd, "/work/shed")
	eq(call.opts.timeout, 10)
	eq(call.opts.env.PATH, "/usr/local/bin:/usr/bin:/bin")
	eq(call.opts.env.NO_COLOR, "1")
	eq(call.opts.env.BD_JSON_ENVELOPE, "1")
	eq(call.opts.env.BEADS_DIR, "/work/shed/.beads")

	-- The runner itself, with what helper.send takes: the same refusals, and the same results.
	local function run(result, message, args)
		F.exec.script = function()
			return result, message
		end
		local reply
		runner({
			cwd = "/work/shed",
			args = args or { "a b" },
			on_reply = function(_, r)
				reply = r
			end,
		})
		return assert(reply, "no reply")
	end
	local ok = run({ code = 13, stdout = "o", stderr = "e" })
	eq(ok.ok, true)
	eq(ok.code, 13)
	eq(ok.stdout, "o")
	eq(ok.stderr, "e")
	local last = F.exec.calls[#F.exec.calls]
	-- No beads_dir: one the Rex server has must not reach bd, as helper.sh unsets it.
	argv(last.argv, { "/usr/bin/env", "-u", "BEADS_DIR", "/opt/bd", "a b" })
	eq(last.opts.timeout, 15)
	eq(last.opts.env.BEADS_DIR, nil)

	local starts = #F.exec.calls
	for _, args in ipairs({ { "a", "" }, { "a\tb" }, { "a\nb" } }) do
		local refused = run({}, nil, args)
		eq(refused.error, "request")
		eq(refused.may_have_run, false)
	end
	eq(#F.exec.calls, starts, "nothing was started")

	local late = run({ timed_out = true })
	eq(late.ok, false)
	eq(late.error, "timeout")
	eq(late.may_have_run, true)
	local killed = run({ signal = "SIGKILL" })
	eq(killed.error, "restarted")
	eq(killed.may_have_run, true)
	local unstarted = run(nil, "no such folder")
	eq(unstarted.error, "helper")
	eq(unstarted.may_have_run, false)
	assert(unstarted.message:find("no such folder", 1, true))

	F.exec.script = function()
		return {}
	end
	bd.sync_runner({})({ cwd = "/w", args = { "version" }, on_reply = none })
	argv(F.exec.calls[#F.exec.calls].argv, { "/usr/bin/env", "-u", "BEADS_DIR", "bd", "version" })
end

-- As helper.send does: without an absolute folder bd would run in the Rex server's, on whatever project is there.
function tests.test_sync_runner_needs_absolute_cwd()
	local c = bd.new(bd.sync_runner({}))
	for _, dir in ipairs({ false, "", "work/shed", "./x", 5 }) do
		local got
		c:claim({ dir = dir or nil, beads_dir = "/b" }, "t-1", function(r)
			got = r
		end)
		eq(got.kind, "refused", tostring(dir))
		eq(got.may_have_run, false)
		assert(got.message:find("absolute path", 1, true), got.message)
	end
	eq(#F.exec.calls, 0, "nothing was started")
end

-- As helper.send does: arguments with a gap would be another command.
function tests.test_sync_runner_refuses_a_gap()
	F.exec.script = function()
		return {}
	end
	local runner = bd.sync_runner({})
	for what, args in pairs({
		gap = { "close", "x-1", nil, "--json" },
		early = { "close", nil, "x-1" },
		name = { "close", "x-1", force = true },
	}) do
		local got
		runner({
			cwd = "/w",
			args = args,
			on_reply = function(_, result)
				got = result
			end,
		})
		eq(got.ok, false, what)
		eq(got.error, "request", what)
		eq(got.may_have_run, false, what)
	end
	eq(#F.exec.calls, 0, "nothing was started")
end

function tests.test_a_read_copy_takes_the_reads()
	local copied = { dir = "/work/shed", beads_dir = "/work/shed/.beads", read_beads_dir = "/copies/shed/.beads" }
	local c, sent = client()
	c:list(copied, {}, none)
	c:show(copied, "t-1", none)
	c:context(copied, none)
	c:context(copied, none, { central = true })
	c:claim(copied, "t-1", none)
	c:create(copied, { title = "x", type = "task", priority = 2 }, none)
	local where = {}
	for i, req in ipairs(sent) do
		where[i] = req.args[1] .. "=" .. tostring(req.beads_dir)
	end
	eq(
		table.concat(where, " "),
		"list=/copies/shed/.beads show=/copies/shed/.beads context=/copies/shed/.beads"
			.. " context=/work/shed/.beads update=/work/shed/.beads create=/work/shed/.beads"
	)
	eq(sent[5].prepare.args[1], "show", "the check before a write")
	-- Without a beads_dir, a write goes to the project of the folder.
	c, sent = client()
	c:claim({ dir = "/work/shed", read_beads_dir = "/copies/shed/.beads" }, "t-1", none)
	eq(sent[1].beads_dir, nil)
end

function tests.test_pull()
	local copied = { dir = "/work/shed", read_beads_dir = "/copies/shed/.beads" }
	local c, sent = client()
	c:pull(copied, none)
	argv(sent[1].args, { "dolt", "pull" })
	eq(sent[1].beads_dir, "/copies/shed/.beads")
	eq(sent[1].timeout, 10)
	eq(sent[1].write, nil, "nothing the user asked for: it goes with its block")
	local got = answered(function(cc, cb)
		cc:pull(copied, cb)
	end, ran(0, "Pulling from Dolt remote...\nPull complete.\n"))
	eq(got.ok, true, "no JSON: the exit code is the answer")
	got = answered(function(cc, cb)
		cc:pull(copied, cb)
	end, ran(1, "", "Error: failed to pull: remote unreachable"))
	eq(got.ok, false)
	eq(got.message, "Error: failed to pull: remote unreachable")
	got = answered(function(cc, cb)
		cc:pull(copied, cb)
	end, { ok = false, error = "timeout", message = "no answer from bd in 30 s" })
	eq(got.kind, "timeout")
	local refused
	c:pull({ dir = "/work/shed" }, function(r)
		refused = r
	end)
	eq(refused.ok, false, "no copy, no pull")
end

local names = {}
for name in pairs(tests) do
	names[#names + 1] = name
end
table.sort(names)
for _, name in ipairs(names) do
	F.install()
	local ok, err = pcall(tests[name])
	assert(ok, name .. ": " .. tostring(err))
end
print("bd ok")
