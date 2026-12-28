-- The options of setup(), which Rex hands to the plugin as rex.settings: their defaults, and what is wrong with a
-- value that cannot be used. A bad value never stops anything: it is named in the errors and its default stands.
-- Data only, so that it can cross from the config to the plugin.

local keymap = require("beads.keymap")
local views = require("beads.views")

local M = {}

-- In the order that the errors are given in.
local ORDER = {
	"bd",
	"projects",
	"default_project",
	"scope",
	"view",
	"layout",
	"poll",
	"cache",
	"pull",
	"keys",
	"popup",
	"pane",
	"show_on_rest",
	"phone_keyboard",
	"extension",
}

local function defaults()
	return {
		bd = "bd",
		projects = {},
		scope = "focus",
		view = "tree",
		layout = "side",
		poll = { focused = 5, unfocused = 15, idle = 60 },
		-- Seconds that what a viewer read is drawn by the next one to open, while that one reads bd again.
		cache = 600,
		-- Seconds between two pulls of a project's read copy while a viewer of it is open.
		pull = 60,
		keys = {},
		popup = { placement = "center", size = { width = 0.85, height = 0.85 } },
		pane = { placement = "right", size = { width = 64 } },
		-- `bd --readonly show` leaves .beads/last-touched alone (docs/verified.md), so resting on a row may ask.
		show_on_rest = true,
		-- On the phone, hide the on-screen keyboard after a tap and show it for a line to type (keyboard.lua).
		phone_keyboard = true,
	}
end

local function one_of(...)
	local names = {}
	for _, name in ipairs({ ... }) do
		names[name] = true
	end
	return function(value)
		return names[value] or false
	end
end

-- A number above 0 that can be counted with: NaN passes a plain `<= 0`, and neither it nor infinity is JSON.
local function positive(value)
	return type(value) == "number" and value > 0 and value < math.huge
end

local function fraction(value)
	return positive(value) and value <= 1
end

-- A rule is a check and what it wants, or a table of rules.
local SHAPES = {
	popup = {
		placement = {
			one_of("center", "top", "bottom", "left", "right", "top_left", "top_right", "bottom_left", "bottom_right"),
			'"center", a side such as "right" or a corner such as "bottom_right"',
		},
		size = {
			width = { fraction, "a fraction of the window up to 1" },
			height = { fraction, "a fraction of the window up to 1" },
		},
	},
	pane = {
		placement = { one_of("left", "right"), '"left" or "right"' },
		size = {
			width = {
				function(value)
					return positive(value) and value ~= 1
				end,
				"a number of columns, or a fraction below 1",
			},
		},
	},
}

local function sorted(values)
	local names = {}
	for name in pairs(values) do
		names[#names + 1] = name
	end
	table.sort(names, function(a, b)
		return tostring(a) < tostring(b)
	end)
	return names
end

-- `over` laid on `base` by the rules. What breaks one is said and left as it was.
local function merge(path, rules, base, over, say)
	if type(over) ~= "table" then
		say(("%s: want a table, not %s"):format(path, tostring(over)))
		return base
	end
	local result = {}
	for name, value in pairs(base) do
		result[name] = value
	end
	for _, name in ipairs(sorted(over)) do
		local rule, value = rules[name], over[name]
		if not rule then
			say(("%s has no option %q"):format(path, tostring(name)))
		elseif not rule[1] then
			result[name] = merge(path .. "." .. name, rule, base[name], value, say)
		elseif rule[1](value) then
			result[name] = value
		else
			say(("%s.%s: want %s, not %s"):format(path, name, rule[2], tostring(value)))
		end
	end
	return result
end

-- A path with `~` as the home folder, which bd's folder and Rex's realpath do not take.
local function expand(path)
	if type(path) == "string" and (path == "~" or path:sub(1, 2) == "~/") then
		local home = rex.fs and rex.fs.home_dir and rex.fs.home_dir()
		if type(home) == "string" and home ~= "" then
			return home .. path:sub(2)
		end
	end
	return path
end

local CHECKS = {}

-- A name that is looked for on the login PATH, or an absolute path. A relative path would be looked for in each
-- project's folder, where anyone can put a file.
function CHECKS.bd(value, _, say)
	local want = "bd: want a binary name or an absolute path, not "
	if type(value) ~= "string" then
		return say(want .. tostring(value))
	elseif value == "" then
		return say(want .. "an empty string")
	end
	value = expand(value)
	if value:sub(1, 1) ~= "/" and value:find("/", 1, true) then
		return say(want .. ("the relative path %q"):format(value))
	end
	return value
end

function CHECKS.projects(value, _, say)
	if type(value) ~= "table" then
		return say(
			"projects: want a table of name = { dir = , beads_dir = , read_beads_dir = }, not " .. tostring(value)
		)
	end
	local projects = {}
	for _, name in ipairs(sorted(value)) do
		local given, path = value[name], "projects." .. tostring(name)
		local project, good = {}, type(name) == "string" and type(given) == "table"
		for _, field in ipairs(good and sorted(given) or {}) do
			local folder = expand(given[field])
			if field ~= "dir" and field ~= "beads_dir" and field ~= "read_beads_dir" then
				say(("%s has no option %q"):format(path, tostring(field)))
				good = false
			elseif type(folder) ~= "string" or folder:sub(1, 1) ~= "/" then
				say(("%s.%s: want an absolute path, not %s"):format(path, field, tostring(folder)))
				good = false
			else
				project[field] = folder
			end
		end
		if good and not (project.dir or project.beads_dir) or type(name) ~= "string" or type(given) ~= "table" then
			say(path .. ": want a table with a dir or a beads_dir")
		elseif good then
			projects[name] = project
		end
	end
	return projects
end

function CHECKS.default_project(value, settings, say)
	if type(value) ~= "string" or not settings.projects[value] then
		return say(("default_project: no project named %q in projects"):format(tostring(value)))
	end
	return value
end

local is_view = one_of("tree", "list")

-- The scope by the name it has now: "ready" is Focus.
function CHECKS.scope(value, _, say)
	local name = views.scope_name(value)
	if not name then
		return say('scope: want "focus", "open", "all" or "closed", not ' .. tostring(value))
	end
	return name
end

function CHECKS.view(value, _, say)
	if not is_view(value) then
		return say('view: want "tree" or "list", not ' .. tostring(value))
	end
	return value
end

local is_layout = one_of("side", "below")

function CHECKS.layout(value, _, say)
	if not is_layout(value) then
		return say('layout: want "side" or "below", not ' .. tostring(value))
	end
	return value
end

function CHECKS.poll(value, settings, say)
	if value == false then
		return false
	elseif type(value) ~= "table" then
		return say("poll: want false or a table of focused, unfocused and idle seconds, not " .. tostring(value))
	end
	local poll = {}
	for name, seconds in pairs(settings.poll) do
		poll[name] = seconds
	end
	for _, name in ipairs(sorted(value)) do
		local seconds = value[name]
		if poll[name] == nil then
			say(("poll has no option %q"):format(tostring(name)))
		elseif not positive(seconds) then
			say(("poll.%s: want a number of seconds above 0, not %s"):format(name, tostring(seconds)))
		else
			poll[name] = seconds
		end
	end
	return poll
end

function CHECKS.cache(value, _, say)
	if value == false or positive(value) then
		return value
	end
	return say("cache: want false or a number of seconds above 0, not " .. tostring(value))
end

function CHECKS.pull(value, _, say)
	if value == false or positive(value) then
		return value
	end
	return say("pull: want false or a number of seconds above 0, not " .. tostring(value))
end

-- The key table says what is wrong with a key, and leaves the command with the keys it had: the app builds the
-- same table from the same value.
function CHECKS.keys(value, _, say)
	local _, errors = keymap.build(value)
	for _, message in ipairs(errors) do
		say(message)
	end
	if type(value) ~= "table" then
		return nil
	end
	-- Only data crosses to the plugin: what is no key or list of keys was said above and stays here.
	local keys = {}
	for name, bound in pairs(value) do
		local list = type(bound) == "table" and bound or { bound }
		local good = type(name) == "string" and (type(bound) == "string" or type(bound) == "table")
		for field, key in pairs(list) do
			good = good and type(field) == "number" and type(key) == "string"
		end
		if good then
			keys[name] = bound
		end
	end
	return keys
end

function CHECKS.popup(value, settings, say)
	return merge("popup", SHAPES.popup, settings.popup, value, say)
end

function CHECKS.pane(value, settings, say)
	return merge("pane", SHAPES.pane, settings.pane, value, say)
end

function CHECKS.show_on_rest(value, _, say)
	if type(value) ~= "boolean" then
		return say("show_on_rest: want true or false, not " .. tostring(value))
	end
	return value
end

function CHECKS.phone_keyboard(value, _, say)
	if type(value) ~= "boolean" then
		return say("phone_keyboard: want true or false, not " .. tostring(value))
	end
	return value
end

-- Kept for the release that loads it.
function CHECKS.extension(value, _, say)
	if type(value) ~= "string" or value == "" then
		return say("extension: want the name of a Lua module")
	end
	return value
end

-- The settings in force for `opts`, and what was wrong with it: one line an option, each starting with its name.
function M.validate(opts)
	local settings, errors = defaults(), {}
	local function say(message)
		errors[#errors + 1] = message
	end
	if opts == nil then
		return settings, errors
	elseif type(opts) ~= "table" then
		say("setup: want a table of options, not " .. tostring(opts))
		return settings, errors
	end
	for _, name in ipairs(ORDER) do
		if opts[name] ~= nil then
			local value = CHECKS[name](opts[name], settings, say)
			if value ~= nil then
				settings[name] = value
			end
		end
	end
	for _, name in ipairs(sorted(opts)) do
		if not CHECKS[name] then
			say(("setup has no option %q"):format(tostring(name)))
		end
	end
	return settings, errors
end

return M
