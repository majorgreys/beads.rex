-- A viewer for a beads project in a Rex popup or pane. In init.lua:
--
--   require("beads").setup({
--   	popup = { placement = "center", size = { width = 0.85, height = 0.85 } },
--   	pane = { placement = "right", size = { width = 64 } },
--   })
--   rex.bind("alt+cmd+b", "beads")
--   rex.bind("alt+shift+cmd+b", "beads", { type = "pane" })
--
-- The action opens the project of the folder that the focused terminal is in. Pressed again, it gives an open
-- viewer the focus, and minimizes a popup that has it. A tab holds one popup and one pane at most. settings.lua has
-- every option. An option that cannot be used is named in Rex's log, and its default stands.
--
-- This file runs in the config. The viewer itself, block.lua, runs in a plugin process of its own.

local settings = require("beads.settings")

local M = {}

-- The plugin's version: the one place that says it. release-please writes it, by the mark at the end of the line.
M.VERSION = "0.1.2" -- x-release-please-version

-- The oldest Rex Server the viewer was built and tried on.
M.FLOOR = "1.1.0-preview.4"

local PLUGIN, MODULE = "yt.lotus.beads", "beads.block"
local APP, DEMO = "yt.lotus.beads.app", "yt.lotus.beads.demo"
local TERMINAL = "com.superlogical.terminal"
local NEEDS_PLUGINS = "beads.rex: this Rex cannot run block plugins, it needs Rex Server 1.1.0-preview.4 or newer"

local NO_TAB = "beads.rex: there is no tab to open in. Run it with a key or from the palette of a Rex window"

-- What the border, header and padding of a pane take from its cells, as things.rex measured it.
local FRAME_COLUMNS = 6

local said_extension = false

-- This file's chunk name: its path, when a plugin manager loads it from a checkout of its own.
local SOURCE = debug.getinfo(1, "S").source

-- The folder that holds beads/, from a chunk name, or nil for a relative one: the config root is on package.path.
function M.lua_root(source)
	return (source:gsub("^@", "")):match("^(/.*/)beads/init%.lua$")
end

local function warn(message)
	rex.log("warn", "beads.rex: " .. message)
end

-- Declares a plugin or an action. What Rex refuses is said in the log and does not stop the user's init.lua.
local function declare(what, spec)
	local ok, err = pcall(what, spec)
	if not ok then
		rex.log("error", "beads.rex: " .. tostring(err))
	end
end

local function call(method, args)
	local result, err = rex.session[method](args)
	if err ~= nil then
		error("beads.rex: " .. tostring(err), 0)
	end
	return result
end

-- The tab in front.
local function open_window()
	local view = call("view", {})
	for _, window in ipairs(view.windows or {}) do
		if window.window_id == view.active_window_id then
			return window
		end
	end
	error("beads.rex: this session has no tab to open in", 0)
end

-- The viewer of that flavor in a floating or a tiled layer of the tab: its block and its layer.
local function find(window, flavor, kind)
	for _, layer in ipairs(window.layers or {}) do
		for _, block in ipairs(layer.kind == kind and layer.blocks or {}) do
			if block.flavor == flavor then
				return block.block_id, layer.layer_id
			end
		end
	end
end

-- The folder of the program in front of a terminal, or nil for a block that is no terminal or says none
-- (docs/verified.md, "The action's folder").
local function folder_in(session_id, block_id)
	local ok, process = pcall(rex.block.call, TERMINAL, "process", { session_id = session_id, block_id = block_id })
	local front = ok and type(process) == "table" and process.foreground
	local cwd = type(front) == "table" and front.cwd
	return type(cwd) == "string" and cwd:sub(1, 1) == "/" and cwd or nil
end

-- The folder to look for a project in: the one of the block that the action was started from, or, when that is
-- no terminal (the popup has the focus and the pane is asked for), of the first pane of the tab that has one.
local function folder_of(ctx, window)
	local folder = ctx.block_id and folder_in(ctx.session_id, ctx.block_id)
	for _, layer in ipairs(window.layers or {}) do
		for _, block in ipairs(layer.kind == "tiled" and layer.blocks or {}) do
			folder = folder or block.block_id ~= ctx.block_id and folder_in(ctx.session_id, block.block_id) or nil
		end
	end
	return folder
end

local function layout(ctx, window, flavor, mode)
	return rex.layout.block({
		flavor = flavor,
		label = flavor == DEMO and "Beads Demo" or "Beads",
		-- The demo has a project of its own.
		options = { mode = mode, dir = flavor == APP and folder_of(ctx, window) or nil },
	})
end

-- Where a popup starts on one axis, for a placement that names `first`, `last` or neither edge.
local function start_of(placement, first, last, length)
	if placement:find(first, 1, true) then
		return 0
	elseif placement:find(last, 1, true) then
		return 1 - length
	end
	return (1 - length) / 2
end

local OPEN = {}

function OPEN.popup(ctx, flavor, options)
	local window = open_window()
	local block, layer = find(window, flavor, "floating")
	if block and block == window.focused_block_id then
		call("set_layer_state", { layer_id = layer, state = "minimized" })
	elseif block then
		call("set_layer_state", { layer_id = layer, state = "normal", focus = true })
	else
		local placement, size = options.placement, options.size
		call("new_layer", {
			bounds = {
				start_of(placement, "left", "right", size.width),
				start_of(placement, "top", "bottom", size.height),
				size.width,
				size.height,
			},
			focus = true,
			layout = layout(ctx, window, flavor, "popup"),
		})
	end
end

-- The pane to split: the one the action was started from, or the first when a popup has the focus.
local function anchor_for(window, block_id)
	for _, layer in ipairs(window.layers or {}) do
		if layer.kind == "tiled" and layer.blocks and layer.blocks[1] then
			for _, block in ipairs(layer.blocks) do
				if block.block_id == block_id then
					return block_id
				end
			end
			return layer.blocks[1].block_id
		end
	end
end

function OPEN.pane(ctx, flavor, options)
	local window = open_window()
	local block = find(window, flavor, "tiled")
	if block then
		call("focus_block", { block_id = block })
		return
	end
	local anchor, share = anchor_for(window, ctx.block_id), options.size.width
	if not anchor then
		error("beads.rex: this tab has no pane to split", 0)
	end
	if share > 1 then
		-- Columns, as a share of the pane that is split. Only a terminal says how wide it is.
		local ok, size = pcall(rex.block.call, TERMINAL, "size", { block_id = anchor })
		local columns = ok and type(size) == "table" and tonumber(size.columns)
		share = columns and math.min((share + FRAME_COLUMNS) / (columns + FRAME_COLUMNS), 0.5) or 0.5
	end
	local left = options.placement == "left"
	call("new_split", {
		anchor_id = anchor,
		direction = "horizontal",
		side = left and "before" or "after",
		ratio = left and share or 1 - share,
		focus = true,
		layout = layout(ctx, window, flavor, "pane"),
	})
end

function M.setup(opts)
	local chosen, errors = settings.validate(opts)
	for _, message in ipairs(errors) do
		warn(message)
	end
	if chosen.extension and not said_extension then
		said_extension = true
		warn("extension hooks are not in this release")
	end

	if rex.plugin then
		-- Rex looks MODULE up in package.path. A plugin manager may load this file with a loader of its own and leave
		-- the folder off it, as clutch.rex does, so it is on it while Rex looks, after the user's own paths.
		local root, path = M.lua_root(SOURCE), package.path
		if root then
			package.path = path .. ";" .. root .. "?.lua;" .. root .. "?/init.lua"
		end
		declare(rex.plugin, { name = PLUGIN, module = MODULE, settings = chosen })
		package.path = path
	else
		rex.log("warn", NEEDS_PLUGINS)
	end

	declare(rex.action, {
		-- Rex takes only [a-z0-9_] in an action's name.
		name = "beads",
		title = "Beads",
		description = "Open the beads project of this folder in a popup, or hide the popup when it has the focus."
			.. " Or open it in a pane.",
		keywords = "beads bd issue task tracker",
		-- Written out, since Rex takes a table with the key "type" for a schema.
		args = {
			type = "object",
			additionalProperties = false,
			properties = {
				type = { type = "string" },
				-- An invented project in place of yours: rex do beads demo=true
				demo = { type = "boolean" },
			},
		},
		run = function(ctx, args)
			if not rex.plugin then
				error(NEEDS_PLUGINS, 0)
			end
			ctx, args = ctx or {}, args or {}
			if not ctx.session_id then
				-- Started with `rex do`: Rex names no session, and its own refusal says nothing of use.
				error(NO_TAB, 0)
			end
			local kind = args.type or "popup"
			if not OPEN[kind] then
				error(('beads.rex: type must be "popup" or "pane", not %q'):format(tostring(kind)), 0)
			end
			OPEN[kind](ctx, args.demo and DEMO or APP, chosen[kind])
		end,
	})
end

return M
