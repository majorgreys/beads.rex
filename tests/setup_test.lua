package.path = "lua/?.lua;lua/?/init.lua;tests/?.lua;" .. package.path

-- The config side of Rex, as init.lua sees it: no rex.tui, no block types.
local APP, DEMO = "yt.lotus.beads.app", "yt.lotus.beads.demo"
local TERMINAL = "com.superlogical.terminal"
local actions, plugins, calls, logs
-- What the fake Rex of a test shows: w.tab, the tab in front, and w.process, what a terminal says of itself (a
-- table, or a function of the call's args). Each test has its own.
local world

local function session(method)
	return function(args)
		calls[#calls + 1] = { method, args }
		if method == "view" then
			return {
				session_id = "s",
				active_window_id = "w2",
				windows = { { window_id = "w1", layers = {} }, world.tab },
			}
		elseif method == world.tab.refuses then
			return nil, "refused"
		end
		return { layer_id = "new" }
	end
end

local function install(w, without_plugins)
	world = w or {}
	actions, plugins, calls, logs = {}, {}, {}, {}
	local methods = {}
	for _, method in ipairs({ "view", "close_layer", "set_layer_state", "new_layer", "focus_block", "new_split" }) do
		methods[method] = session(method)
	end
	rex = {
		session = methods,
		action = function(action)
			actions[action.name] = action
		end,
		log = function(level, message)
			logs[#logs + 1] = level .. ": " .. message
		end,
		layout = {
			block = function(block)
				return block
			end,
		},
		block = {
			call = function(creator, method, args)
				calls[#calls + 1] = { creator .. "." .. method, args }
				if method == "size" then
					return { columns = 154, rows = 40 }
				end
				if type(world.process) == "function" then
					return world.process(args)
				end
				return world.process
			end,
		},
		fs = {
			home_dir = function()
				return "/home/sam"
			end,
		},
	}
	if not without_plugins then
		rex.plugin = function(entry)
			plugins[#plugins + 1] = entry
		end
	end
end

install()
local tasks = require("beads")
local settings = require("beads.settings")
local keymap = require("beads.keymap")

local function eq(got, want, what)
	if got ~= want then
		error((what or "") .. ": got " .. tostring(got) .. ", want " .. tostring(want), 2)
	end
end

-- w: the test's world, for a test that runs the action.
local function setup(opts, w, without_plugins)
	install(w, without_plugins)
	tasks.setup(opts)
end

-- Runs the action and returns the last call it made.
local function run(args, ctx)
	calls = {}
	actions.beads.run(ctx or { session_id = "s", block_id = "a" }, args or {})
	return unpack(calls[#calls])
end

local function tiled(...)
	local layer = { layer_id = "tiles", kind = "tiled", blocks = {} }
	for i, id in ipairs({ ... }) do
		layer.blocks[i] = { block_id = id, flavor = id == "tasks" and APP or "shell" }
	end
	return layer
end

local function floating(flavor)
	return { layer_id = "popup", kind = "floating", blocks = { { block_id = "tasks", flavor = flavor or APP } } }
end

local function near(got, want, what)
	assert(math.abs(got - want) < 1e-9, (what or "") .. ": got " .. tostring(got) .. ", want " .. tostring(want))
end

local tests = {}

function tests.test_defaults()
	local s, errors = settings.validate()
	eq(#errors, 0)
	eq(s.bd, "bd")
	eq(next(s.projects), nil)
	eq(s.default_project, nil)
	eq(s.scope, "focus")
	eq(s.view, "tree")
	eq(s.poll.focused, 5)
	eq(s.poll.unfocused, 15)
	eq(s.poll.idle, 60)
	eq(next(s.keys), nil)
	eq(s.popup.placement, "center")
	eq(s.popup.size.width, 0.85)
	eq(s.popup.size.height, 0.85)
	eq(s.pane.placement, "right")
	eq(s.pane.size.width, 64)
	eq(s.show_on_rest, true, "bd --readonly show leaves last-touched alone (docs/verified.md)")
	eq(s.phone_keyboard, true)
	eq(s.extension, nil)
end

function tests.test_good_options_are_kept()
	local s, errors = settings.validate({
		bd = "/opt/beads/bd",
		projects = { shed = { dir = "/work/shed" }, boat = { beads_dir = "~/boat/.beads", dir = "/work/boat" } },
		default_project = "shed",
		scope = "ready",
		view = "list",
		poll = { focused = 2 },
		keys = { close = "X", claim = { "a", "c" } },
		popup = { placement = "top_right", size = { width = 0.5 } },
		pane = { placement = "left", size = { width = 0.3 } },
		show_on_rest = false,
		extension = "my.hooks",
	})
	eq(table.concat(errors, " | "), "")
	eq(s.bd, "/opt/beads/bd")
	eq(s.projects.shed.dir, "/work/shed")
	eq(s.projects.boat.beads_dir, "/home/sam/boat/.beads", "~ is the home folder")
	eq(s.default_project, "shed")
	eq(s.scope, "focus", "the old name of Focus")
	eq(s.view, "list")
	eq(s.poll.focused, 2)
	eq(s.poll.unfocused, 15, "the rest of poll keeps its defaults")
	eq(s.keys.close, "X")
	eq(s.popup.placement, "top_right")
	eq(s.popup.size.width, 0.5)
	eq(s.popup.size.height, 0.85)
	eq(s.pane.placement, "left")
	eq(s.pane.size.width, 0.3)
	eq(s.show_on_rest, false)
	eq(s.extension, "my.hooks")
	eq(settings.validate({ poll = false }).poll, false, "false turns polling off")
	eq(settings.validate({ bd = "bd-stock" }).bd, "bd-stock", "a bare name")
	eq(settings.validate({ bd = "~/bin/bd" }).bd, "/home/sam/bin/bd")
end

-- Each bad option is named, and its default stands.
function tests.test_setup_validates()
	local cases = {
		{ { nope = 1 }, 'setup has no option "nope"' },
		{ { bd = "bin/bd" }, 'bd: want a binary name or an absolute path, not the relative path "bin/bd"', "bd", "bd" },
		{ { bd = "./bd" }, 'bd: want a binary name or an absolute path, not the relative path "./bd"', "bd", "bd" },
		{ { bd = "" }, "bd: want a binary name or an absolute path, not an empty string", "bd", "bd" },
		{ { bd = 7 }, "bd: want a binary name or an absolute path, not 7", "bd", "bd" },
		{
			{ projects = "shed" },
			"projects: want a table of name = { dir = , beads_dir = , read_beads_dir = }, not shed",
		},
		{ { projects = { shed = "/work/shed" } }, "projects.shed: want a table with a dir or a beads_dir" },
		{ { projects = { shed = {} } }, "projects.shed: want a table with a dir or a beads_dir" },
		{ { projects = { shed = { dir = 3 } } }, "projects.shed.dir: want an absolute path, not 3" },
		{ { projects = { shed = { dir = "work/shed" } } }, "projects.shed.dir: want an absolute path, not work/shed" },
		{ { projects = { shed = { dir = "/w", nope = 1 } } }, 'projects.shed has no option "nope"' },
		{ { default_project = "boat" }, 'default_project: no project named "boat" in projects' },
		{ { scope = "nope" }, 'scope: want "focus", "open", "all" or "closed", not nope', "scope", "focus" },
		{ { view = "board" }, 'view: want "tree" or "list", not board', "view", "tree" },
		{ { layout = "top" }, 'layout: want "side" or "below", not top', "layout", "side" },
		{ { poll = 5 }, "poll: want false or a table of focused, unfocused and idle seconds, not 5" },
		{ { poll = { focused = 0 } }, "poll.focused: want a number of seconds above 0, not 0" },
		{ { poll = { idle = "slow" } }, "poll.idle: want a number of seconds above 0, not slow" },
		{ { poll = { hidden = 3 } }, 'poll has no option "hidden"' },
		{ { keys = "x" }, "keys: want a table of command = key" },
		{ { keys = { nope = "x" } }, "keys.nope: unknown command" },
		{ { keys = { claim = "j" } }, "keys: down and claim both use j" },
		{ { popup = "big" }, "popup: want a table, not big" },
		{
			{ popup = { placement = "middle" } },
			'popup.placement: want "center", a side such as "right" or a corner such as "bottom_right", not middle',
		},
		{ { popup = { size = { width = 120 } } }, "popup.size.width: want a fraction of the window up to 1, not 120" },
		{ { popup = { size = { height = 0 } } }, "popup.size.height: want a fraction of the window up to 1, not 0" },
		{ { popup = { margin = 2 } }, 'popup has no option "margin"' },
		{ { pane = { placement = "top" } }, 'pane.placement: want "left" or "right", not top' },
		{
			{ pane = { size = { width = 1 } } },
			"pane.size.width: want a number of columns, or a fraction below 1, not 1",
		},
		{ { pane = { size = { height = 10 } } }, 'pane.size has no option "height"' },
		{ { show_on_rest = "yes" }, "show_on_rest: want true or false, not yes", "show_on_rest", true },
		{ { phone_keyboard = 1 }, "phone_keyboard: want true or false, not 1", "phone_keyboard", true },
		{ { extension = {} }, "extension: want the name of a Lua module" },
	}
	for _, case in ipairs(cases) do
		local s, errors = settings.validate(case[1])
		eq(errors[1], case[2])
		eq(#errors, 1, case[2])
		if case[3] then
			eq(s[case[3]], case[4], case[3] .. " keeps its default")
		end
	end
	-- The rest of a table with one bad value is kept.
	local s = settings.validate({ poll = { focused = 0, idle = 90 }, projects = { a = { dir = "/a" }, b = 2 } })
	eq(s.poll.focused, 5)
	eq(s.poll.idle, 90)
	eq(s.projects.a.dir, "/a")
	eq(s.projects.b, nil)
	eq(settings.validate({ default_project = "boat" }).default_project, nil)
	eq(settings.validate({ popup = { size = { width = 120 } } }).popup.size.width, 0.85)
	eq(settings.validate({ keys = "x" }).keys.claim, nil, "keys that are no table are left out")
	-- The first scope under its old name, in the keys too.
	local old, none = settings.validate({ scope = "ready", keys = { scope_ready = "9" } })
	eq(table.concat(none, " | "), "")
	eq(old.scope, "focus")
	eq(keymap.build(old.keys):lookup("list", "9").name, "scope_focus")
	eq(settings.validate({ scope = "focus" }).scope, "focus")

	-- setup says each one in the log and goes on: the config is not stopped by a bad option.
	setup({ bd = "bin/bd", scope = "mine", keys = { nope = "x" } })
	eq(#logs, 3)
	eq(logs[1], 'warn: beads.rex: bd: want a binary name or an absolute path, not the relative path "bin/bd"')
	eq(logs[2], 'warn: beads.rex: scope: want "focus", "open", "all" or "closed", not mine')
	eq(logs[3], "warn: beads.rex: keys.nope: unknown command")
	eq(#plugins, 1, "the plugin is declared all the same")
	eq(plugins[1].settings.bd, "bd")
	assert(actions.beads, "and so is the action")
	setup("popup")
	eq(logs[1], "warn: beads.rex: setup: want a table of options, not popup")
	eq(#plugins, 1)
end

function tests.test_setup_declares_the_plugin()
	setup({ bd = "/opt/bd", poll = false })
	eq(#logs, 0)
	eq(#plugins, 1)
	eq(plugins[1].name, "yt.lotus.beads")
	eq(plugins[1].module, "beads.block")
	eq(plugins[1].settings.bd, "/opt/bd")
	eq(plugins[1].settings.poll, false)
	eq(plugins[1].settings.show_on_rest, true)
	eq(plugins[1].settings.scope, "focus")
	local action = actions.beads
	-- Rex refuses any other name: `action name "beads.rex" must match [a-z0-9_]+` (preview.4).
	assert(action.name:find("^[a-z0-9_]+$"), action.name)
	eq(action.title, "Beads")
	eq(type(action.description), "string")
	eq(action.args.properties.type.type, "string")
	eq(type(tasks.VERSION), "string", "the one version of the plugin")
	setup()
	eq(#plugins, 1, "no options at all")
end

-- Whatever Rex refuses of ours is said in the log: the rest of the user's init.lua still runs.
function tests.test_setup_never_stops_the_config()
	install()
	rex.plugin = function()
		error("rex.plugin: no", 0)
	end
	rex.action = function()
		error("rex.action: no", 0)
	end
	tasks.setup()
	eq(logs[1], "error: beads.rex: rex.plugin: no")
	eq(logs[2], "error: beads.rex: rex.action: no")
end

function tests.test_extension_is_said_once()
	setup({ extension = "my.hooks" })
	eq(logs[1], "warn: beads.rex: extension hooks are not in this release")
	eq(plugins[1].settings.extension, "my.hooks", "it is stored")
	setup({ extension = "my.hooks" })
	eq(#logs, 0, "once")
end

function tests.test_setup_without_plugin_api()
	setup({}, nil, true)
	local needs = "beads.rex: this Rex cannot run block plugins, it needs Rex Server 1.1.0-preview.4 or newer"
	eq(logs[1], "warn: " .. needs)
	eq(#plugins, 0)
	-- The action is there to say so in the palette, and opens nothing.
	local ok, err = pcall(run)
	eq(ok, false)
	eq(err, needs)
	eq(#calls, 0)
end

function tests.test_action_focus_or_close()
	local w = {}
	setup(nil, w)
	w.process = { foreground = { cwd = "/work/shed" } }
	-- Nothing open: a popup over the window, for the folder of the pane in front.
	w.tab = { window_id = "w2", focused_block_id = "a", layers = { tiled("a", "b") } }
	local method, args = run()
	eq(method, "new_layer")
	eq(args.focus, true)
	near(args.bounds[1], 0.075)
	near(args.bounds[2], 0.075)
	near(args.bounds[3], 0.85)
	near(args.bounds[4], 0.85)
	eq(args.layout.flavor, APP)
	eq(args.layout.label, "Beads")
	eq(args.layout.options.mode, "popup")
	eq(args.layout.options.dir, "/work/shed")
	eq(calls[2][1], TERMINAL .. ".process", "the folder is asked of the terminal in front")
	eq(calls[2][2].session_id, "s")
	eq(calls[2][2].block_id, "a")

	-- Open without the focus: it gets the focus.
	w.tab.layers[2] = floating()
	method, args = run()
	eq(method, "set_layer_state")
	eq(args.layer_id, "popup")
	eq(args.focus, true)
	eq(args.state, "normal")

	-- Open with the focus: it is minimized.
	w.tab.focused_block_id = "tasks"
	method, args = run()
	eq(method, "set_layer_state")
	eq(args.layer_id, "popup")
	eq(args.state, "minimized")

	-- A demo popup is not the viewer's.
	w.tab = { window_id = "w2", focused_block_id = "tasks", layers = { tiled("a"), floating(DEMO) } }
	eq((run()), "new_layer")
	method, args = run({ demo = true })
	eq(method, "set_layer_state")
	eq(args.layer_id, "popup")
	eq(args.state, "minimized")
	w.tab.layers[2] = nil
	method, args = run({ demo = true })
	eq(args.layout.flavor, DEMO)
	eq(args.layout.options.dir, nil, "the demo has a project of its own")

	-- What Rex refuses is said.
	w.tab = { window_id = "w2", focused_block_id = "a", layers = { tiled("a") }, refuses = "new_layer" }
	local ok, err = pcall(run)
	eq(ok, false)
	eq(err, "beads.rex: refused")
	ok, err = pcall(run, { type = "tab" })
	eq(err, 'beads.rex: type must be "popup" or "pane", not "tab"')
end

function tests.test_action_pane()
	local w = {}
	setup(nil, w)
	w.process = { foreground = { cwd = "/work/shed" } }
	w.tab = { window_id = "w2", focused_block_id = "b", layers = { tiled("a", "b") } }
	local method, args = run({ type = "pane" }, { session_id = "s", block_id = "b" })
	eq(method, "new_split")
	eq(args.anchor_id, "b")
	eq(args.direction, "horizontal")
	eq(args.side, "after")
	eq(args.focus, true)
	-- 64 columns of a pane that has 154, with what Rex puts around each.
	near(args.ratio, 1 - 70 / 160)
	eq(args.layout.flavor, APP)
	eq(args.layout.options.mode, "pane")
	eq(args.layout.options.dir, "/work/shed")

	-- One pane a tab: it gets the focus, and it stays when it has it.
	w.tab = { window_id = "w2", focused_block_id = "a", layers = { tiled("a", "tasks") } }
	method, args = run({ type = "pane" })
	eq(method, "focus_block")
	eq(args.block_id, "tasks")
	w.tab.focused_block_id = "tasks"
	method = run({ type = "pane" })
	eq(method, "focus_block")

	-- A pane and a popup can both be open: the popup's key does not take the pane for its own.
	w.tab = { window_id = "w2", focused_block_id = "a", layers = { tiled("a", "tasks") } }
	eq((run()), "new_layer")

	-- On the left, a fraction of the pane.
	setup({ pane = { placement = "left", size = { width = 0.3 } } }, w)
	w.tab = { window_id = "w2", focused_block_id = "a", layers = { tiled("a") } }
	method, args = run({ type = "pane" })
	eq(args.side, "before")
	near(args.ratio, 0.3)
end

function tests.test_popup_placement()
	local w = {}
	setup({ popup = { placement = "bottom_right", size = { width = 0.5, height = 0.4 } } }, w)
	w.process = nil
	w.tab = { window_id = "w2", focused_block_id = "a", layers = { tiled("a") } }
	local _, args = run()
	near(args.bounds[1], 0.5)
	near(args.bounds[2], 0.6)
	near(args.bounds[3], 0.5)
	near(args.bounds[4], 0.4)
	setup({ popup = { placement = "left" } }, w)
	_, args = run()
	near(args.bounds[1], 0)
	near(args.bounds[2], 0.075)
end

-- The folder is the one of the program in front of the focused terminal; without one, the block is left to its
-- settings.
function tests.test_action_folder()
	local w = {}
	setup(nil, w)
	w.tab = { window_id = "w2", focused_block_id = "a", layers = { tiled("a") } }
	local function dir_for(ctx)
		local _, args = run({}, ctx)
		return args.layout.options.dir
	end
	w.process = { foreground = { cwd = "/work/shed" }, child = { cwd = "/home/sam" } }
	eq(dir_for(), "/work/shed")
	-- `rex do beads` has no session, and so no tab to open in.
	local ok, err = pcall(run, {}, { client_id = "c", origin = "api" })
	eq(ok, false)
	eq(err, "beads.rex: there is no tab to open in. Run it with a key or from the palette of a Rex window")
	eq(#calls, 0, "and Rex is asked for nothing")
	-- The block in front is no terminal: Rex answers nil and why, or raises.
	w.process = function()
		return nil, "no such method"
	end
	eq(dir_for(), nil)
	w.process = function()
		error("not a terminal")
	end
	eq(dir_for(), nil)
	w.process = { foreground = {} }
	eq(dir_for(), nil, "a terminal that says no folder")
	w.process = { foreground = { cwd = "relative" } }
	eq(dir_for(), nil)
	-- The block in front is no terminal, as when the popup has the focus and the pane is asked for: the first
	-- terminal of the tab that says where it is.
	w.tab = { window_id = "w2", focused_block_id = "tasks", layers = { tiled("a", "b"), floating() } }
	w.process = function(args)
		return args.block_id == "b" and { foreground = { cwd = "/work/b" } } or nil
	end
	local _, args = run({ type = "pane" }, { session_id = "s", block_id = "tasks" })
	eq(args.layout.options.dir, "/work/b")
	w.process = function(args)
		return { foreground = { cwd = "/work/" .. args.block_id } }
	end
	w.tab = { window_id = "w2", focused_block_id = "b", layers = { tiled("a", "b") } }
	_, args = run({}, { session_id = "s", block_id = "b" })
	eq(args.layout.options.dir, "/work/b", "the one in front comes first")
end

-- A tab that has no pane to split, such as one with only a floating layer: said in our words, and Rex is not
-- sent a split with no anchor.
function tests.test_action_pane_without_a_pane()
	local w = {}
	setup(nil, w)
	w.tab = { window_id = "w2", focused_block_id = "tasks", layers = { floating(DEMO) } }
	local ok, err = pcall(run, { type = "pane" })
	eq(ok, false)
	eq(err, "beads.rex: this tab has no pane to split")
	for _, call in ipairs(calls) do
		assert(call[1] ~= "new_split", "no split is asked for")
	end
end

-- The settings cross to the plugin as data: a key that is no string, or no list of strings, is said and left out.
function tests.test_keys_are_data_only()
	local s, errors = settings.validate({
		keys = { claim = 7, close = { "X", 3 }, refresh = "R", quit = print, new = { "N", "ctrl+n" }, [1] = "x" },
	})
	eq(s.keys.claim, nil)
	eq(s.keys.close, nil)
	eq(s.keys.quit, nil)
	eq(s.keys[1], nil)
	eq(s.keys.refresh, "R")
	eq(s.keys.new[2], "ctrl+n")
	local said = table.concat(errors, " | ")
	for _, name in ipairs({ "keys.claim: ", "keys.close: ", "keys.quit: ", "keys.1: " }) do
		assert(said:find(name, 1, true), name .. "is not named in: " .. said)
	end
	eq(#errors, 4)
end

-- No number that is not one: NaN passes a plain `<= 0`, and neither it nor infinity can be sent as JSON.
function tests.test_numbers_are_numbers()
	local nan, huge = 0 / 0, math.huge
	local function first(opts)
		local _, errors = settings.validate(opts)
		return errors[1] and errors[1]:match("^[^:]*")
	end
	eq(first({ poll = { focused = nan } }), "poll.focused")
	eq(first({ poll = { idle = huge } }), "poll.idle")
	eq(first({ popup = { size = { width = nan } } }), "popup.size.width")
	eq(first({ popup = { size = { height = huge } } }), "popup.size.height")
	eq(first({ pane = { size = { width = nan } } }), "pane.size.width")
	eq(first({ pane = { size = { width = huge } } }), "pane.size.width")
	eq(settings.validate({ poll = { focused = nan } }).poll.focused, 5)
	eq(settings.validate({ pane = { size = { width = huge } } }).pane.size.width, 64)
end

-- A plugin manager such as clutch.rex finds require("beads") with a loader of its own, and Rex looks the block's
-- module up in package.path alone: the plugin's lua folder is on it while rex.plugin runs, and only then.
function tests.test_rex_finds_the_block_module_beside_init()
	eq(tasks.lua_root("@/data/clutch/beads.rex/lua/beads/init.lua"), "/data/clutch/beads.rex/lua/")
	eq(tasks.lua_root("@lua/beads/init.lua"), nil, "relative, as in these tests")
	eq(tasks.lua_root("@beads/init.lua"), nil, "relative to the config root, as install.sh links it")

	local file = assert(os.getenv("PWD")) .. "/lua/beads/init.lua"
	local loaded = assert(loadfile(file))()
	install()
	local seen
	rex.plugin = function(entry)
		seen = package.path
		plugins[#plugins + 1] = entry
	end
	local before = package.path
	loaded.setup({})
	eq(#plugins, 1, "declared")
	local root = file:gsub("beads/init%.lua$", "")
	assert(seen:find(root .. "?.lua", 1, true), "package.path while declaring: " .. seen)
	assert(seen:find(root .. "?/init.lua", 1, true), "package.path while declaring: " .. seen)
	eq(seen:sub(1, #before), before, "the user's own paths stay first")
	eq(package.path, before, "package.path afterwards")
end

function tests.test_cache_setting()
	eq(settings.validate({}).cache, 600, "the default")
	eq(settings.validate({ cache = false }).cache, false)
	eq(settings.validate({ cache = 30 }).cache, 30)
	for _, bad in ipairs({ 0, -1, 0 / 0, math.huge, "10", true }) do
		local chosen, errors = settings.validate({ cache = bad })
		eq(chosen.cache, 600, tostring(bad))
		eq(
			errors[1]:match("^cache: want false or a number of seconds above 0"),
			"cache: want false or a number of seconds above 0"
		)
	end
end

function tests.test_pull_setting()
	eq(settings.validate({}).pull, 60, "the default")
	eq(settings.validate({ pull = false }).pull, false)
	eq(settings.validate({ pull = 120 }).pull, 120)
	for _, bad in ipairs({ 0, -1, 0 / 0, math.huge, "60", true }) do
		local chosen, errors = settings.validate({ pull = bad })
		eq(chosen.pull, 60, tostring(bad))
		eq(
			errors[1]:match("^pull: want false or a number of seconds above 0"),
			"pull: want false or a number of seconds above 0"
		)
	end
end

function tests.test_a_project_may_name_a_read_copy()
	local s, errors =
		settings.validate({ projects = { shed = { dir = "/work/shed", read_beads_dir = "/copies/shed/.beads" } } })
	eq(table.concat(errors, " | "), "")
	eq(s.projects.shed.read_beads_dir, "/copies/shed/.beads")
	s, errors = settings.validate({ projects = { shed = { read_beads_dir = "/copies/shed/.beads" } } })
	eq(errors[1], "projects.shed: want a table with a dir or a beads_dir", "a copy alone is no project")
	eq(s.projects.shed, nil)
	s, errors = settings.validate({ projects = { shed = { dir = "/work/shed", read_beads_dir = "copies" } } })
	eq(errors[1], "projects.shed.read_beads_dir: want an absolute path, not copies")
end

local names = {}
for name in pairs(tests) do
	names[#names + 1] = name
end
table.sort(names)
for _, name in ipairs(names) do
	local ok, err = pcall(tests[name])
	if not ok then
		error(name .. ": " .. tostring(err), 0)
	end
end
print("setup ok")
