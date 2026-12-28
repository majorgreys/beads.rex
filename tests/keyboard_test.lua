package.path = "lua/?.lua;lua/?/init.lua;tests/?.lua;" .. package.path
local F = require("fake_rex")
local keyboard = require("beads.keyboard")

local function eq(got, want, what)
	assert(got == want, (what or "") .. ": got " .. tostring(got) .. ", want " .. tostring(want))
end

local PHONE, MAC = "client:phone", "client:mac"

-- Two viewer blocks shown by `owner`, and commands that run until the test ends them. They are the fake's own, so
-- one that is still running when the callback that started it returns is stopped, as Rex stops it.
local function setup(owner)
	F.install()
	local w = { logs = {}, t = 0, lists = 0, asked = 0, login = "/bin" }
	F.exec.script = function()
		return { live = true }
	end
	w.started = F.exec.calls
	w.kb = keyboard.new({
		list_blocks = function()
			w.lists = w.lists + 1
			return {
				blocks = {
					{ block_id = "other", owner = MAC },
					{ block_id = "b1", owner = owner },
					{ block_id = "b2", owner = owner },
				},
			}
		end,
		clients = function()
			w.asked = w.asked + 1
			return {
				clients = {
					{ client_id = PHONE, info = { platform = "ios" } },
					{ client_id = MAC, info = { platform = "macos" } },
				},
			}
		end,
		login_path = function()
			return w.login
		end,
		rex_dirs = function()
			return { "/Rex Server/bin" }
		end,
		start = function(argv, opts)
			return rex.exec.start(argv, opts)
		end,
		now = function()
			return w.t
		end,
		log = function(_, message)
			w.logs[#w.logs + 1] = message
		end,
	})
	w.block, w.other = F.block("b1"), F.block("b2")
	-- An event the block took, and what Rex runs after it.
	function w.after(block, wants, tapped)
		w.kb:after(block, wants, tapped)
		F.fire()
	end
	-- The command `n` ends.
	function w.exit(n, result)
		w.started[n].exit(result)
		F.fire()
	end
	return w
end

local function tick()
	F.advance(0.05)
	F.fire()
end

local function action(run)
	return run.argv[#run.argv]
end

local tests = {}

function tests.test_a_tap_on_the_phone_hides_the_keyboard()
	local w = setup(PHONE)
	w.after(w.block, false, true)
	eq(#w.started, 1)
	eq(action(w.started[1]), "client.keyboard.hide")
	eq(w.started[1].argv[4], PHONE, "-C names the phone")
	eq(w.started[1].opts.detach, nil, "Rex refuses detach in a block plugin")
	eq(w.started[1].opts.env.PATH, "/bin:/Rex Server/bin")
	tick()
	eq(w.started[1].stopped, nil, "the callback that started it waits for it")
	w.exit(1)
	eq(#w.logs, 0)
	w.after(w.block, false, true)
	eq(#w.started, 2, "the next tap is asked")
end

function tests.test_the_event_itself_starts_nothing()
	local w = setup(PHONE)
	w.kb:after(w.block, false, true)
	eq(#w.started, 0, "the event is done before the phone is asked")
end

function tests.test_nothing_is_asked_on_the_mac_or_with_no_owner()
	local w = setup(MAC)
	w.after(w.block, false, true)
	w.after(w.block, true, true)
	eq(#w.started, 0)
	w = setup(nil)
	w.after(w.block, false, true)
	eq(#w.started, 0)
end

function tests.test_a_key_that_changes_nothing_asks_nothing()
	local w = setup(PHONE)
	w.after(w.block, false, false)
	w.after(w.block, false, false)
	eq(#w.started, 0)
	eq(w.lists, 0, "no lookup when there is nothing to change")
end

function tests.test_a_line_to_type_shows_it_and_its_end_hides_it()
	local w = setup(PHONE)
	w.after(w.block, true, true) -- the Search control
	eq(action(w.started[1]), "client.keyboard.show")
	w.exit(1)
	w.after(w.block, true, false) -- typing
	eq(#w.started, 1, "typing asks nothing")
	w.after(w.block, true, true) -- a tap in the open prompt
	eq(#w.started, 1, "a tap while typing leaves the keyboard up")
	w.after(w.block, false, false) -- Enter
	eq(action(w.started[2]), "client.keyboard.hide")
end

function tests.test_one_at_a_time_and_only_the_last()
	local w = setup(PHONE)
	w.after(w.block, true, true)
	eq(#w.started, 1)
	w.after(w.block, false, false)
	w.after(w.block, true, false)
	w.after(w.block, false, true)
	eq(#w.started, 1, "nothing overtakes the show that runs")
	w.exit(1)
	eq(#w.started, 2)
	eq(action(w.started[2]), "client.keyboard.hide", "the last ask is sent")
	w.exit(2)
	tick()
	eq(#w.started, 2, "and nothing after it")
end

function tests.test_a_refusal_quiets_the_phone_for_a_while()
	local w = setup(PHONE)
	w.after(w.block, false, true)
	w.exit(1, { code = 1, stderr = "Error: Remote Control is off\n" })
	eq(#w.logs, 1)
	eq(w.logs[1], "beads.rex: the phone's keyboard was not hidden: Error: Remote Control is off")
	w.after(w.block, false, true)
	eq(#w.started, 1, "not asked again at once")
	w.t = 61
	w.after(w.block, false, true)
	eq(#w.started, 2, "asked again after a minute")
end

function tests.test_a_command_that_cannot_start()
	local w = setup(PHONE)
	F.exec.script = function()
		return nil, "rex: executable file not found in PATH"
	end
	w.after(w.block, true, true)
	eq(w.logs[1], "beads.rex: the phone's keyboard was not shown: rex: executable file not found in PATH")
	w.after(w.block, false, true)
	eq(#w.logs, 1, "quiet for a while")
end

function tests.test_the_platform_is_asked_once()
	local w = setup(PHONE)
	for n = 1, 3 do
		w.after(w.block, false, true)
		w.exit(n)
	end
	eq(w.asked, 1)
end

function tests.test_a_failing_lookup_asks_nothing()
	local w = setup(PHONE)
	w.kb.deps.list_blocks = function()
		error("no session")
	end
	w.after(w.block, false, true)
	eq(#w.started, 0)
end

-- A command ends with the block that started it, and so do that block's timers. The next viewer starts clean.
function tests.test_a_viewer_closed_while_a_command_runs()
	local w = setup(PHONE)
	w.after(w.block, false, true)
	w.block.closed = true
	w.kb:forget("b1")
	w.after(w.other, false, true)
	eq(#w.started, 2, "the next viewer's press is asked")
	w.exit(1, { signal = "SIGKILL" })
	eq(#w.logs, 0, "a command that ended with its block is not a refusal")
	w.after(w.other, false, true)
	w.exit(2)
	eq(#w.started, 3, "and its release")
end

-- Two viewers on one phone: one that closes does not strand what the other asked.
function tests.test_a_viewer_closed_while_another_waits()
	local w = setup(PHONE)
	w.after(w.block, false, true)
	w.after(w.other, true, true)
	tick()
	eq(#w.started, 1, "one at a time for each phone")
	w.block.closed = true
	w.kb:forget("b1")
	tick()
	eq(#w.started, 2)
	eq(action(w.started[2]), "client.keyboard.show")
end

function tests.test_two_viewers_take_turns()
	local w = setup(PHONE)
	w.after(w.block, false, true)
	w.after(w.other, true, true)
	w.exit(1)
	tick()
	eq(#w.started, 2)
	eq(action(w.started[2]), "client.keyboard.show")
	tick()
	eq(w.started[2].stopped, nil)
end

-- The tap that closes the viewer: its close callback may run before the event is followed.
function tests.test_a_closed_viewer_asks_nothing()
	local w = setup(PHONE)
	w.kb:forget("b1")
	w.after(w.block, false, true)
	eq(#w.started, 0)
end

-- Rex puts its own folder on the PATH of its panes only, so the login PATH of a plugin has no `rex` in it.
function tests.test_rex_is_looked_for_in_its_own_folder()
	local w = setup(PHONE)
	w.login = nil -- not read yet
	w.after(w.block, false, true)
	eq(w.started[1].opts.env.PATH, "/usr/bin:/bin:/Rex Server/bin")
	local dirs = keyboard.rex_dirs(function(name)
		return ({ REX_BIN_DIR = "/rex/bin", HOME = "/Users/me" })[name]
	end)
	eq(dirs[1], "/rex/bin")
	eq(
		dirs[2],
		"/Users/me/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS"
	)
	eq(#keyboard.rex_dirs(function() end), 0, "an environment with neither")
end

local names, failed = {}, false
for name in pairs(tests) do
	names[#names + 1] = name
end
table.sort(names)
for _, name in ipairs(names) do
	local ok, err = pcall(tests[name])
	if not ok then
		failed = true
		io.stderr:write(name, ": ", tostring(err), "\n")
	end
end
if failed then
	os.exit(1)
end
print("keyboard ok")
