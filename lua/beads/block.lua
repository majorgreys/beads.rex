-- The plugin: Rex loads this file in a process of its own and calls what it registers. Two block types, the viewer
-- and its demo twin, which hand every callback to the block's App. Nothing here knows bd or draws.
--
-- `create` runs when a block opens and again for every open block after the plugin restarts, with the block's saved
-- state and an empty cache. `close` runs when the plugin stops too, so it throws nothing away.

local App = require("beads.app")
local demo = require("beads.demo")
local snapshot = require("beads.snapshot")
local draw = require("beads.draw")
local helper = require("beads.helper")
local keymap = require("beads.keymap")
local settings_of = require("beads.settings")
local keyboard_of = require("beads.keyboard")

local TOO_OLD = "beads.rex: this Rex is too old. It needs Rex Server 1.1.0-preview.4 or newer."

-- What setup() declared, checked again: a block can be opened on a config that never called it.
local settings = settings_of.validate(rex.settings)
-- The demo keeps the user's keys and nothing else: its project is its own.
local demo_settings = settings_of.validate({
	keys = settings.keys,
	projects = { [demo.NAME] = { dir = demo.DIR } },
	default_project = demo.NAME,
})
helper.set_bd(settings.bd)

-- The phone's on-screen keyboard, for every block: one command at a time to each phone.
local keyboard = settings.phone_keyboard and keyboard_of.new() or nil

-- After an event the block took: on the phone, the keyboard follows the line being typed. Never in the way of
-- the event itself.
local function follow_keyboard(self, app, tapped)
	if keyboard then
		pcall(keyboard.after, keyboard, self, app:wants_typing(), tapped)
	end
end

-- Without these the viewer cannot draw. frame:hints can only be looked for on a frame: the first draw that finds
-- none sets `old` too, and from then on no callback reaches an app, the helper or bd.
local old = not (rex.tui and rex.tui.field and rex.tui.style and rex.text and rex.text.truncate)

-- The blocks that the helper knows of, by ID.
local registered = {}

local function unregister(self)
	if registered[self.id] then
		registered[self.id] = nil
		helper.unregister(self)
	end
end

-- Rex's version for help, asked of the server once: nil when it will not say. Rex has no rex.version in a plugin.
local rex_version
local function server_version()
	if rex_version == nil then
		local ok, reply = pcall(rex.call, "server.version", {})
		local version = ok and type(reply) == "table" and reply.rex_version
		rex_version = type(version) == "string" and version or false
	end
	return rex_version or nil
end

local function register(name, title, is_demo)
	local function app_of(self)
		if self.cache.app then
			return self.cache.app
		elseif is_demo then
			return App.of(self, { settings = demo_settings, runner = demo.new():runner(self) })
		end
		return App.of(self, { settings = settings, snapshot = snapshot.shared })
	end

	-- The first load, in a callback after `create`: a block has no size, and so no frame, until Rex has drawn it.
	local function start(self)
		if old then
			return
		end
		local app, options = app_of(self), self.options or {}
		app.cache.rex_version = server_version()
		if is_demo then
			options = {
				project = demo.NAME,
				mode = options.mode,
				scope = options.scope,
				view = options.view,
				layout = options.layout,
				select = options.select,
			}
		end
		app:start(options)
	end

	-- Every command of the key table is a method of the block, for `rex block call`, rex.bind and other plugins.
	local methods = keymap.build(settings.keys):methods()
	for command, method in pairs(methods) do
		method.run = function(self, args)
			if old then
				return nil, TOO_OLD
			end
			local app = app_of(self)
			local result, why = app.keymap:run(app, command, args or {})
			self:redraw()
			return result, why
		end
	end

	rex.block_type({
		name = name,
		title = title,
		description = is_demo and "The beads viewer on an invented project, to try it and to report a bug with."
			or "A beads project: its issues as a tree or a list, and the one that is selected.",
		options = {
			mode = "string?", -- "popup" or "pane": the last Esc closes a popup
			project = "string?", -- a name in the projects setting
			dir = "string?", -- a folder inside the project
			beads_dir = "string?",
			scope = "string?",
			view = "string?",
			layout = "string?", -- "side" or "below"
			select = "string?", -- an issue to open
		},
		events = {
			selected = { id = "string" },
			opened = { id = "string" },
			-- What bd made of a write, which the method that sent it cannot wait for. When ok is false: kind is
			-- bd.lua's, message bd's first line, and may_have_run says that it must not be sent again.
			wrote = {
				id = "string?",
				command = "string",
				ok = "boolean",
				kind = "string?",
				message = "string?",
				may_have_run = "boolean?",
			},
		},
		methods = methods,
		create = function(self)
			if old then
				return
			end
			if not is_demo then
				registered[self.id] = true
				helper.register(self)
			end
			app_of(self)
			self:after(0, start)
		end,
		draw = function(self, frame)
			if not old and not frame.hints then
				old = true
			end
			if old then
				-- A block that opened before this was known still has the helper.
				unregister(self)
				frame:print(1, 1, TOO_OLD)
				return
			end
			draw.draw(app_of(self), frame)
		end,
		-- Whether the viewer took the key. One that it refused with a line in the footer is taken too.
		key = function(self, event)
			if old then
				if event.key == "q" or event.key == "esc" then
					self:close()
					return true
				end
				return false
			end
			local app = app_of(self)
			local before = app.cache.toast
			local taken = app:key(event)
			local said = app.cache.toast
			follow_keyboard(self, app, false)
			return taken or said ~= nil and said ~= before
		end,
		on = {
			mouse = function(self, event)
				if old then
					return
				end
				local app = app_of(self)
				if event.kind == "press" or event.kind == "wheel" then
					app:input()
				end
				app:mouse(event)
				follow_keyboard(self, app, event.kind == "press" or event.kind == "release")
			end,
			paste = function(self, event)
				if not old and type(event.text) == "string" then
					local app = app_of(self)
					app:paste(event.text)
					follow_keyboard(self, app, false)
				end
			end,
			focus = function(self, event)
				if not old then
					app_of(self):on_focus(event.focused)
				end
			end,
			resize = function(self)
				self:redraw()
			end,
		},
		close = function(self)
			if keyboard then
				keyboard:forget(self.id)
			end
			local app = self.cache and self.cache.app
			if app and app.on_close then
				app:on_close()
			end
			unregister(self)
		end,
	})
end

register("yt.lotus.beads.app", "Beads", false)
-- A type of its own, so that a demo popup and a real one never take each other for theirs.
register("yt.lotus.beads.demo", "Beads Demo", true)
