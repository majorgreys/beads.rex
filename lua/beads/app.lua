-- The controller of one block: what it shows, what it has asked bd for, and everything a key can do. `state` is the
-- block's saved state, and survives a restart of the plugin: v, project, scope, view, query, focus, split, cursor (a
-- row's key, false when its row was taken away, nil until a first row is chosen), folds, detail = { id, scroll,
-- back }, list_top (a row's key). `cache` is the block's memory, and is built again after a restart: store, rows,
-- inflight, pending, last_raw, fetched_at, failures, next_poll, toast, error, slow and the rest set below.
--
-- The painter tells the app what it drew, in cache: width (of the block), list_height, list_top_drawn,
-- detail_height, detail_width and detail_lines. Without them the app takes a middling size.
--
-- bd answers later, or, from the fallback runner and for a request that bd.lua refuses, before the call that asked
-- has returned. So a request is marked as in flight before it is sent, and an answer counts only while its mark is
-- still the one in place.

local bd = require("beads.bd")
local detail = require("beads.detail")
local issue = require("beads.issue")
local keymap = require("beads.keymap")
local keys = require("beads.keys")
local mouse = require("beads.mouse")
local overlays = require("beads.overlays")
local rows = require("beads.rows")
local snapshot_of = require("beads.snapshot")
local store = require("beads.store")
local text = require("beads.text")
local views = require("beads.views")

local REST_SECONDS = 0.25 -- the cursor has to stay this long on an issue before bd is asked about it
local TOAST_SECONDS = 4
local POLL = { focused = 5, unfocused = 15, idle = 60 } -- seconds between two lists
local IDLE_AFTER = 300 -- seconds without a key
local OLD_ON_FOCUS = 2 -- data older than this is read again when the block gets the focus
local BACKOFF_FROM, BACKOFF_TO = 5, 120
local TESTED_MAJOR, TESTED_MINOR = 1, 4
local LIST_HEIGHT, DETAIL_HEIGHT, DETAIL_WIDTH = 20, 10, 60 -- until the painter says
local WIDE, NARROW = 100, 60
local STACK_FROM = 24 -- lines, as in draw.lua: below this a wide block has the detail beside the list

local SCOPES = { focus = true, open = true, all = true, closed = true }
local LISTS_ALL = { all = true, closed = true } -- the scopes that need `bd list --all`
local VIEWS = { tree = true, list = true }
local LAYOUTS = { side = true, below = true }
-- A failure that says where the trouble is. One that says less does not replace it.
local SOURCE = { not_found = true, not_project = true }
local LOST = { timeout = true, restarted = true } -- the helper went before it answered
local NEW = "#new" -- where a create stands among the writes in flight, which are otherwise by issue ID
local MAY_HAVE = "the change may have been made"
local UNSAID = "bd did not say what it did"

local App = {}
App.__index = App

-- What the viewers of this plugin process know of each read copy, by its folder: see copy_of.
local COPIES = {}

local function now()
	return rex.time.monotonic()
end

-- deps, for the first call: settings (the plugin's, validated), runner (in place of the helper, as the demo has),
-- helper (in place of beads.helper), snapshot (what the viewers read last, shared by them; none, none is kept).
function App.of(block, deps)
	local app = block.cache.app
	if app then
		return app
	end
	deps = deps or {}
	local settings = deps.settings or {}
	local state, cache = block.state, block.cache
	local is_new = state.v == nil
	state.v = 1
	state.scope = views.scope_name(state.scope) or views.scope_name(settings.scope) or "focus"
	state.view = state.view or settings.view or "tree"
	state.layout = state.layout or settings.layout or "side"
	state.query = state.query or ""
	state.focus = state.focus or "list"
	state.split = state.split or 0.5
	state.folds = state.folds or {}
	state.detail = state.detail or {}
	state.detail.scroll = state.detail.scroll or 0
	state.detail.back = state.detail.back or {}

	cache.store = store.new()
	cache.rows = {}
	cache.inflight = { writes = {} } -- list, ready, blocked, show, version, context, statuses, types: a mark or nil
	cache.pending = {} -- the write under way for an issue, by ID: what marks its row
	cache.asked = {} -- the list row that a `show` was last asked for, by ID
	cache.gone = {} -- what bd said of an issue outside the list that it would not show
	cache.show_errors = {} -- failed detail reads, by ID, by ID
	cache.ours = {} -- issues we wrote to since the last list: a row of theirs that goes was taken by us
	cache.failures = 0
	cache.next_poll = 0
	cache.input_at = now()
	cache.focused = block.focused ~= false

	local km, errors = keymap.build(settings.keys)
	for _, message in ipairs(errors) do
		if rex.log then
			rex.log("warn", "beads.rex: " .. message)
		end
	end
	app = setmetatable({
		block = block,
		state = state,
		cache = cache,
		settings = settings,
		keymap = km,
		is_new = is_new,
		marks = 0,
		snapshot = deps.snapshot,
		copies = deps.copies or COPIES,
	}, App)
	if deps.runner then
		app.runner = deps.runner
	else
		local helper = deps.helper or require("beads.helper")
		local slow
		app.helper = helper
		app.runner = function(req)
			if helper.status() == "failed" then
				-- The fallback: bd runs in this callback, and the keys wait for it.
				slow = slow or bd.sync_runner(settings)
				cache.slow = true
				return slow(req)
			end
			cache.slow = nil
			return helper.send(block, req)
		end
	end
	app.client = bd.new(app.runner)
	block.cache.app = app
	return app
end

function App:redraw()
	self.block:redraw()
end

-- Messages

-- A line in place of the footer's hints. opts: error, hint (bd's), sticky (it stays until the next key after it was drawn).
function App:say(message, opts)
	opts = opts or {}
	local cache = self.cache
	local toast = { text = message, error = opts.error, hint = opts.hint, sticky = opts.sticky }
	cache.toast = toast
	if not toast.sticky then
		self.block:after(TOAST_SECONDS, function()
			if cache.toast == toast then
				cache.toast = nil
				self:redraw()
			end
		end)
	end
	self:redraw()
end

-- A write that is not sent: why, and that what was typed for it can be kept and sent again.
local function refuse(self, why)
	self:say(why)
	return nil, why, "kept"
end

-- The failure of a read, for the footer and for the screens that stand in for the list.
local function set_error(self, result)
	local cache = self.cache
	if cache.error and SOURCE[cache.error.kind] and not SOURCE[result.kind] then
		return
	end
	-- A read given up while it waited for the helper says nothing about bd or the list on screen, and the next
	-- poll asks again. Only a screen with nothing on it yet says so.
	if result.kind == "queued" and cache.loaded then
		return
	end
	cache.error = { kind = result.kind, message = result.message, hint = result.hint, at = now() }
end

-- Something was pressed, tapped or pasted.
function App:input()
	local cache = self.cache
	cache.input_at = now()
	-- A sticky line goes with the next key, once it has been on screen (draw.lua marks it): bd's refusal of a
	-- write may come while a search is typed in its row or help is over it.
	if cache.toast and cache.toast.sticky and cache.toast.seen then
		cache.toast = nil
	end
end

-- A key event of the block. Whether the viewer took it.
function App:key(ev)
	self:input()
	-- A key may act on the cursor: a list that was scrolled away from it comes back.
	self.cache.view_held = nil
	local handled = keys.dispatch(self, ev)
	self:redraw()
	return handled
end

-- A mouse event of the block, which mouse.lua reads. Whether the viewer took it.
function App:mouse(ev)
	return mouse.event(self, ev)
end

-- The project

local function folder(path)
	local ok, real = pcall(rex.fs.realpath, path)
	return ok and type(real) == "string" and real ~= "" and real or nil
end

-- { name, dir, beads_dir } from the block's options and the settings, or nil, why and what to do about it.
local function resolve(opts, settings)
	local name, from
	if opts.project then
		name = opts.project
	elseif opts.dir then
		from = { dir = opts.dir }
	elseif opts.beads_dir then
		from = { beads_dir = opts.beads_dir }
	elseif settings.default_project then
		name = settings.default_project
	else
		return nil, "no folder to look for a beads project in", "open the viewer from a pane inside a project"
	end
	if name then
		from = type(settings.projects) == "table" and settings.projects[name]
		if type(from) ~= "table" then
			return nil, "unknown project: " .. tostring(name), "name it in the projects setting"
		end
	end
	local project = { name = name }
	for _, field in ipairs({ "dir", "beads_dir" }) do
		local path = from[field]
		if path ~= nil then
			project[field] = type(path) == "string" and path ~= "" and folder(path) or nil
			if not project[field] then
				return nil, "no such folder: " .. tostring(path)
			end
		end
	end
	-- bd needs a folder to run in even when BEADS_DIR says where the project is.
	project.dir = project.dir or project.beads_dir
	if not project.dir then
		return nil, "the project " .. tostring(name) .. " names no folder", "give it a dir or a beads_dir"
	end
	-- The read copy: the named project's, or that of the project in the settings whose dir holds this folder.
	local copy = from.read_beads_dir
	if not name and type(settings.projects) == "table" then
		-- The nearest such project, whether it has a copy or not.
		local best = 0
		for _, other in pairs(settings.projects) do
			local dir = type(other) == "table" and type(other.dir) == "string" and folder(other.dir)
			local holds = dir and (project.dir == dir or project.dir:sub(1, #dir + 1) == dir .. "/")
			if holds and #dir > best then
				best, copy = #dir, other.read_beads_dir
			end
		end
	end
	if copy then
		project.read_beads_dir = type(copy) == "string" and copy ~= "" and folder(copy) or nil
		project.copy_missing = not project.read_beads_dir and tostring(copy) or nil
	end
	return project
end

-- What was chosen in another project means nothing in this one.
local function forget(self)
	local state = self.state
	state.cursor, state.list_top, state.query, state.focus = nil, nil, "", "list"
	state.folds, state.detail = {}, { scroll = 0, back = {} }
end

local function open_project(self)
	local state, cache = self.state, self.cache
	local project, why, hint = resolve(self.opts, self.settings)
	-- Whether this run has a project. The saved one is not it: the options or the settings may have changed.
	cache.resolved = project ~= nil
	if not project then
		cache.error = { kind = "not_project", message = why, hint = hint, at = now() }
		self:redraw()
		return false
	end
	local saved = state.project
	if saved and (saved.dir ~= project.dir or saved.beads_dir ~= project.beads_dir) then
		forget(self)
	elseif saved then
		project.project_id = saved.project_id
	end
	state.project = project
	cache.error = nil
	if project.copy_missing then
		self:say("no read copy at " .. project.copy_missing .. "; reading the project", { error = true, sticky = true })
	end
	return true
end

-- opts: the block's options (project, dir, beads_dir, scope, view, select, mode).
function App:start(opts)
	local state, cache = self.state, self.cache
	if cache.started then
		return
	end
	cache.started = true
	self.opts = opts or self.block.options or {}
	-- The options are for the block's first run; after that the saved state wins.
	if self.is_new then
		state.scope = views.scope_name(self.opts.scope) or state.scope
		state.view = VIEWS[self.opts.view] and self.opts.view or state.view
		state.layout = LAYOUTS[self.opts.layout] and self.opts.layout or state.layout
		cache.want = issue.valid_id(self.opts.select) and self.opts.select or nil
	end
	self.block:every(1, function()
		self:tick()
	end)
	if open_project(self) then
		self:load(true)
	end
end

-- Reads

-- How long what was read stays in the snapshot for the next viewer, or nil when none is kept.
local function kept_for(self)
	local seconds = self.settings.cache
	if not self.snapshot or seconds == false then
		return nil
	end
	return seconds or 600
end

-- Into the snapshot: a piece of what bd said of this viewer's project.
local function keep(self, name, value, all)
	if kept_for(self) then
		self.snapshot:put(snapshot_of.key(self.state.project), name, value, all)
	end
end

local function mark(self)
	self.marks = self.marks + 1
	return self.marks
end

-- The read copy

-- The first line of what bd said of a failure, without its "Error:".
local function bd_said(result)
	local line = issue.line(result.message) or tostring(result.kind)
	return (line:gsub("^Error:%s*", ""))
end

-- A pull that has not answered in this long is taken to be lost. One whose viewer closes is let go at once.
local PULL_LOST = 60
-- After a failed pull the next waits this many times longer for each failure in a row, up to PULL_LONGEST seconds.
local PULL_LONGEST = 600

-- What the viewers in this plugin know of a read copy, shared by them: { pulled_at, tried_at, pulling (since when),
-- pull (the one under way), owner (the viewer that asked for it), again, failed, failures }. Nil when this viewer reads the project itself.
local function copy_of(self)
	local project = self.state.project
	local dir = project and project.read_beads_dir
	if not dir then
		return nil
	end
	local copy = self.copies[dir]
	if not copy then
		copy = {}
		self.copies[dir] = copy
	end
	return copy
end

function App:reads_copy()
	return copy_of(self) ~= nil
end

local function pulls(self)
	return self.settings.pull ~= false
end

local function pulling(copy)
	return copy.pulling ~= nil and now() - copy.pulling < PULL_LOST
end

-- Pulls the read copy when it is due, or at once with `force`, and reads the list again from what it brought. One
-- pull at a time for each copy: a force while one runs pulls again after it, since that one may have started
-- before what it is forced for.
local function pull(self, force)
	local copy = copy_of(self)
	if not copy or not pulls(self) then
		return
	elseif pulling(copy) then
		copy.again = copy.again or force
		return
	end
	local every = self.settings.pull or 60
	if (copy.failures or 0) > 0 then
		every = math.min(PULL_LONGEST, every * 2 ^ copy.failures)
	end
	if not force and now() - (copy.tried_at or -math.huge) < every then
		return
	end
	local mine = {}
	copy.pulling, copy.pull, copy.owner, copy.tried_at, copy.again = now(), mine, self, now(), nil
	local project = self.state.project
	self.client:pull(project, function(result)
		if copy.pull ~= mine then
			return -- let go when its viewer closed, or given up as lost
		end
		copy.pulling, copy.pull, copy.owner = nil, nil, nil
		if result.ok then
			copy.pulled_at, copy.failed, copy.failures = now(), nil, 0
		else
			copy.failed, copy.failures = bd_said(result), (copy.failures or 0) + 1
		end
		if self.state.project ~= project then
			return
		end
		if copy.again then
			return pull(self, true)
		end
		self:reload()
	end)
end

-- The block is closing: a pull it asked for will not be answered to it, so the copy is free for the next.
function App:on_close()
	for _, copy in pairs(self.copies) do
		if copy.owner == self then
			-- It may never have run: the next viewer pulls at once.
			copy.pulling, copy.pull, copy.owner, copy.tried_at = nil, nil, nil, nil
		end
	end
end

-- What the viewer says of the copy in the footer: nil when it reads the project itself.
function App:copy_state()
	local copy = copy_of(self)
	if not copy then
		return nil
	end
	return { failed = copy.failed, pulled = self.cache.fetched_at ~= nil, pulling = pulling(copy) }
end

-- Reads the project itself from now on, and says why. The copy is set aside in the project, for `r` to try again.
local function drop_copy(self, why, foreign)
	local cache, project = self.cache, self.state.project
	if not project.read_beads_dir then
		return
	end
	if foreign then
		-- What is on screen is another project's: not a row of it may be written to, nor kept for the next viewer.
		if self.snapshot then
			self.snapshot:clear(snapshot_of.key(project))
		end
		cache.store, cache.rows, cache.loaded, cache.round = store.new(), {}, nil, nil
		cache.last_all, cache.last_raw = nil, nil
		self:rebuild(false)
	end
	-- Until the project's own list is in, the rows are the copy's.
	cache.from_copy = true
	project.set_aside, project.read_beads_dir = project.read_beads_dir, nil
	self:say("read copy " .. why .. "; reading the project", { error = true, sticky = true })
	-- The copy's context names its own folder: the project's is read again, and is no other project for it.
	cache.context, cache.live_context, cache.copy_checked = nil, nil, nil
	self:load(false)
end

-- Once a copy has been read from: that it is the same project as the project itself, by bd's project ID. Writes
-- wait for it.
local function check_copy(self)
	local cache = self.cache
	if not copy_of(self) or cache.copy_checked ~= nil or cache.inflight.central then
		return
	end
	if not cache.live_context then
		-- What the copy says it is has not been heard yet (the read failed, or the snapshot's stands in): ask again.
		return self:load(false)
	end
	local mine = mark(self)
	cache.inflight.central = mine
	self.client:context(self.state.project, function(result)
		if cache.inflight.central ~= mine then
			return
		end
		cache.inflight.central = nil
		if not result.ok then
			-- Asked again after the next list. Until then writes say why they wait.
			cache.check_failed = bd_said(result)
			return self:redraw()
		end
		local id = issue.line(result.data.project_id)
		local copied = cache.live_context and cache.context and issue.line(cache.context.project_id)
		if not (id and copied) then
			cache.check_failed = "no project ID to compare"
			return self:redraw()
		elseif id ~= copied then
			return drop_copy(self, "is another project", true)
		end
		cache.copy_checked, cache.check_failed = true, nil
		self:redraw()
	end, { central = true })
end

-- Sends a read, unless the one before it in `slot` has not answered. send(cb) asks; apply(result) gets the answer,
-- unless the slot was given up or taken again meanwhile. Whether it was sent.
local function read(self, slot, send, apply)
	local inflight = self.cache.inflight
	if inflight[slot] then
		return false
	end
	local mine = mark(self)
	inflight[slot] = mine
	send(function(result)
		if inflight[slot] ~= mine then
			return
		end
		inflight[slot] = nil
		apply(result)
		self:redraw()
	end)
	return true
end

local function interval(self)
	local cache = self.cache
	local poll = type(self.settings.poll) == "table" and self.settings.poll or POLL
	local name = "unfocused"
	if now() - cache.input_at >= IDLE_AFTER then
		name = "idle"
	elseif cache.focused then
		name = "focused"
	end
	local seconds = poll[name] or POLL[name]
	if cache.failures > 0 then
		seconds = math.max(seconds, math.min(BACKOFF_TO, BACKOFF_FROM * 2 ^ cache.failures))
	end
	return seconds
end

local function schedule(self)
	self.cache.next_poll = (self.cache.polled_at or 0) + interval(self)
end

-- A read that got no answer in time: the helper was killed for it, and bd may hang for the next one too. So the
-- polls come later, as after a list that failed. What bd refused is no reason to wait.
local function hung(self, result)
	if result.kind == "timeout" then
		self.cache.failures = self.cache.failures + 1
		set_error(self, result)
		schedule(self)
	end
end

-- A list, with what follows it, is being read.
local function reading(self)
	return self.cache.inflight.list ~= nil or self.cache.staged ~= nil
end

local function tables(list)
	local out = {}
	for _, row in ipairs(list) do
		if type(row) == "table" then
			out[#out + 1] = row
		end
	end
	return out
end

local ask_settings

-- What a read of the copy fails with when the copy is what is wrong, not bd's being slow or busy.
local COPY_BROKEN = { refused = true, not_project = true, unreachable = true, bad_json = true, bad_shape = true }

-- The list could not be read: what is on screen stays, and the next try comes later.
local function round_failed(self, result)
	local cache = self.cache
	if copy_of(self) and COPY_BROKEN[result.kind] then
		cache.staged, cache.inflight.ready, cache.inflight.blocked = nil, nil, nil
		return drop_copy(self, "cannot be read: " .. bd_said(result))
	end
	ask_settings(self)
	cache.staged, cache.inflight.ready, cache.inflight.blocked = nil, nil, nil
	if result.kind == "queued" then
		-- bd was busy with other requests and was never asked: nothing is wrong with it, so no back-off.
		set_error(self, result)
		cache.polled_at = now()
		return schedule(self)
	end
	cache.failures = cache.failures + 1
	set_error(self, result)
	cache.polled_at = now()
	schedule(self)
end

local function round_done(self)
	local state, cache = self.state, self.cache
	ask_settings(self)
	cache.failures, cache.error = 0, nil
	cache.fetched_at, cache.polled_at = now(), now()
	if copy_of(self) and pulls(self) then
		-- What the copy holds is as old as its last pull before the list was asked for; nil before the first one.
		cache.fetched_at = cache.round_pulled_at
	end
	-- The list has what we wrote, or shows that it was not made: what goes from now on is others' doing.
	cache.ours = {}
	schedule(self)
	if not copy_of(self) then
		cache.from_copy = nil
	end
	check_copy(self)
	pull(self, cache.pull_now)
	cache.pull_now = nil
	-- A list says nothing about an issue it does not hold, so when the detail shows one of those it is asked for
	-- after every list. One that is listed is asked for again when its row has changed; the first time is the
	-- cursor's to ask.
	local id = state.detail.id
	local shown = state.focus == "detail" or #state.detail.back > 0 or self.settings.show_on_rest ~= false
	local retry = cache.detail_refresh
	cache.detail_refresh = nil
	if retry and id and shown then
		cache.gone[id] = nil
		self:want_show(id, true)
	elseif id and shown and not cache.store.by_id[id] then
		-- Not one that bd no longer knows: that is asked for again when the user goes to it.
		if not cache.gone[id] then
			self:want_show(id, true)
		end
	elseif id and shown and cache.asked[id] then
		self:want_show(id)
	end
end

-- restored: the round comes from the snapshot, and is not put back in it.
local function apply(self, staged, restored)
	local state, cache = self.state, self.cache
	local s = cache.store
	local before = cache.round
	local same = cache.loaded
		and cache.last_all == staged.all
		and before
		and before.raw == staged.raw
		and before.ready_raw == staged.ready_raw
		and before.blocked_raw == staged.blocked_raw
	cache.round = {
		raw = staged.raw,
		rows = staged.rows,
		ready = staged.ready,
		blocked = staged.blocked,
		ready_raw = staged.ready_raw,
		blocked_raw = staged.blocked_raw,
	}
	if not restored then
		keep(self, "list", cache.round, staged.all)
	end
	cache.last_raw, cache.last_all, cache.staged = staged.raw, staged.all, nil
	cache.loaded = true
	if not same then
		store.load_list(s, staged.rows)
		store.set_ready(s, staged.ready)
		store.set_blocked(s, staged.blocked)
		self:rebuild(state.cursor and cache.ours[state.cursor] or false)
	end
	if not restored and cache.preview then
		cache.preview = nil
		cache.detail_refresh = true
	end
	if cache.want then
		local id = cache.want
		if not restored then
			cache.want = nil
		end
		if rows.find(cache.rows, id) and self:select(id) then
			self:open_detail()
		elseif not restored then
			self:say(id .. " is not in this list")
		end
	end
	if not restored then
		round_done(self)
	end
end

-- The answer to a list. Fetch readiness and blockers even when the list is identical: hidden gates, for example,
-- can change either projection without changing any listed issue. Only a completed round can be called fresh.
function App:on_list(result, sent)
	local cache = self.cache
	sent = sent or {}
	if not result.ok then
		return round_failed(self, result)
	end
	local all = sent.all == true
	if all ~= (LISTS_ALL[self.state.scope] == true) then
		-- Asked for under another scope: with the closed issues where none are wanted, or without them.
		return self:load_list()
	end
	local staged = { raw = result.raw, all = all, rows = result.data }
	cache.staged = staged
	local project, client = self.state.project, self.client
	local function part(name)
		return function(answer)
			if cache.staged ~= staged then
				return
			elseif not answer.ok then
				return round_failed(self, answer)
			end
			staged[name] = tables(answer.data)
			staged[name .. "_raw"] = answer.raw
			if staged.ready and staged.blocked then
				apply(self, staged)
			end
		end
	end
	read(self, "ready", function(cb)
		client:ready(project, cb, sent)
	end, part("ready"))
	if cache.staged == staged then
		read(self, "blocked", function(cb)
			client:blocked(project, cb, sent)
		end, part("blocked"))
	end
end

-- Asks for the list, unless one is being read. opts: first or manual, for bd.lua's longer deadline.
function App:load_list(opts)
	local state = self.state
	if not self.cache.resolved or reading(self) or self.cache.preview and not self.cache.live_context then
		return false
	end
	local sent = { all = LISTS_ALL[state.scope] == true, first = opts and opts.first, manual = opts and opts.manual }
	self.cache.list_all = sent.all
	local copy = copy_of(self)
	self.cache.round_pulled_at = copy and copy.pulled_at
	self:redraw()
	return read(self, "list", function(cb)
		self.client:list(state.project, sent, cb)
	end, function(result)
		self:on_list(result, sent)
	end)
end

-- Gives up the list being read and asks again: what it would say may be older than what we now know.
function App:reload(opts)
	local cache = self.cache
	cache.staged, cache.inflight.list, cache.inflight.ready, cache.inflight.blocked = nil, nil, nil, nil
	return self:load_list(opts)
end

local function older_than_tested(version)
	local major, minor = tostring(version):match("^v?(%d+)%.(%d+)")
	major, minor = tonumber(major), tonumber(minor)
	return major ~= nil and (major < TESTED_MAJOR or major == TESTED_MAJOR and minor < TESTED_MINOR)
end

local function on_version(self, result)
	local cache = self.cache
	if not result.ok then
		if result.kind == "not_found" then
			set_error(self, result)
		end
		return hung(self, result)
	end
	cache.bd_version = issue.line(result.data.version)
	if cache.bd_version and not cache.warned and older_than_tested(cache.bd_version) then
		cache.warned = true
		local tested = TESTED_MAJOR .. "." .. TESTED_MINOR
		self:say(("bd %s is older than tested (%s)"):format(cache.bd_version, tested), { sticky = true })
	end
end

local function on_context(self, result)
	local project, cache = self.state.project, self.cache
	if not result.ok and copy_of(self) and COPY_BROKEN[result.kind] then
		return drop_copy(self, "cannot be read: " .. bd_said(result))
	end
	if not result.ok then
		set_error(self, result)
		return hung(self, result)
	end
	local id = issue.line(result.data.project_id)
	local changed = project.project_id and id and project.project_id ~= id
		or cache.context and cache.context.beads_dir ~= result.data.beads_dir
	if changed then
		forget(self)
		if self.snapshot then
			self.snapshot:clear(snapshot_of.key(project))
		end
		cache.store, cache.rows, cache.loaded, cache.round = store.new(), {}, nil, nil
		cache.last_all, cache.last_raw, cache.overlay, cache.drafts = nil, nil, nil, nil
		cache.settings_due = { "statuses", "types" }
	end
	cache.context, cache.live_context = result.data, true
	project.project_id = id or project.project_id
end

local SETTINGS = { statuses = store.set_statuses, types = store.set_types }

-- The statuses and types that load left for after the list round: bd is asked for them once the list is on screen.
ask_settings = function(self)
	local cache = self.cache
	local due = cache.settings_due
	if not due then
		return
	end
	cache.settings_due = nil
	local client, project = self.client, self.state.project
	for _, name in ipairs(due) do
		read(self, name, function(cb)
			client[name](client, project, cb)
		end, function(result)
			if not result.ok then
				set_error(self, result)
				return hung(self, result)
			end
			keep(self, name, result.data)
			SETTINGS[name](cache.store, result.data)
			-- A status's category decides which rows a scope holds.
			if cache.loaded then
				self:rebuild(false)
			end
		end)
	end
end

-- What the snapshot has of this project that is young enough, put in place as if bd had just said it, the list
-- with the age it has. What it put in place, by name.
local function restore(self)
	local ttl, got = kept_for(self), {}
	if not ttl then
		return got
	end
	local cache, snap, key = self.cache, self.snapshot, snapshot_of.key(self.state.project)
	local version, context = snap:get(key, "version", ttl), snap:get(key, "context", ttl)
	if version then
		on_version(self, { ok = true, data = version })
	end
	if context then
		cache.context = context
		self.state.project.project_id = self.state.project.project_id or issue.line(context.project_id)
	end
	for name, set in pairs(SETTINGS) do
		local value = snap:get(key, name, ttl)
		if value then
			set(cache.store, value)
			got[name] = true
		end
	end
	local all = LISTS_ALL[self.state.scope] == true
	local round, age = snap:get(key, "list", ttl, all)
	if round then
		local staged = {
			raw = round.raw,
			all = all,
			rows = round.rows,
			ready = round.ready,
			blocked = round.blocked,
			ready_raw = round.ready_raw,
			blocked_raw = round.blocked_raw,
		}
		cache.preview = true
		apply(self, staged, true)
		cache.fetched_at = now() - age
		got.list = true
	end
	return got
end

-- Everything: bd and the project when they are not known yet, the list, and then the statuses and types. The first
-- load draws what the snapshot has first, and asks bd only for the statuses and types it does not have.
function App:load(first)
	local cache, client, project = self.cache, self.client, self.state.project
	local got = first and restore(self) or {}
	local due = {}
	for _, name in ipairs({ "statuses", "types" }) do
		if not got[name] then
			due[#due + 1] = name
		end
	end
	cache.settings_due = #due > 0 and due or nil
	if not cache.live_context and not (cache.context and cache.bd_version) then
		read(self, "version", function(cb)
			client:version(project, cb)
		end, function(result)
			on_version(self, result)
			if result.ok then
				keep(self, "version", result.data)
			end
		end)
	end
	local verify_preview = cache.preview and not cache.live_context
	if not cache.live_context then
		read(self, "context", function(cb)
			client:context(project, cb)
		end, function(result)
			on_context(self, result)
			if result.ok then
				keep(self, "context", result.data)
			end
			if verify_preview then
				if result.ok then
					self:reload({ first = first, manual = not first })
				else
					cache.polled_at = now()
					schedule(self)
				end
			end
		end)
	end
	if not verify_preview then
		self:reload({ first = first, manual = not first })
	end
end

-- `r`: everything again, at once. In slow mode the helper gets another try first.
function App:refresh()
	if not self.cache.started then
		return self:start()
	end
	if self.helper and self.helper.status() == "failed" then
		self.helper.retry()
	end
	-- Without a project, look again: the folder or the setting may be there by now.
	if not self.cache.resolved and not open_project(self) then
		return
	end
	local cache = self.cache
	cache.detail_refresh, cache.pull_now = true, true
	-- A copy that was not there may be by now.
	if self.state.project.copy_missing and not open_project(self) then
		return
	end
	local project = self.state.project
	if project.set_aside then
		project.read_beads_dir, project.set_aside = project.set_aside, nil
		cache.context, cache.live_context, cache.copy_checked = nil, nil, nil
	end
	self:load(false)
end

-- How old the list on screen is, as the footer says it.
function App:age()
	local at = now()
	return text.age(at - (self.cache.fetched_at or at))
end

-- Once a second, from the block's timer.
function App:tick()
	local cache = self.cache
	-- The footer names the list's age, and nothing else draws a viewer that is not polling or has no answer: draw
	-- again when the age on screen is no longer the age. Once for each time it is drawn.
	if cache.age_shown and cache.age_shown ~= self:age() then
		cache.age_shown = nil
		self:redraw()
	end
	if
		not cache.resolved
		or self.settings.poll == false
		or reading(self)
		or cache.preview and cache.inflight.context
		or copy_of(self) and pulling(copy_of(self))
	then
		return
	end
	schedule(self)
	if now() >= cache.next_poll then
		if cache.preview and not cache.live_context then
			self:load(false)
		else
			self:load_list()
		end
	end
end

-- The block got or lost the focus.
function App:on_focus(focused)
	local cache = self.cache
	cache.focused = focused and true or false
	if not focused then
		return
	end
	cache.input_at = now()
	local old = now() - (cache.fetched_at or -math.huge) > OLD_ON_FOCUS
	if old and self.settings.poll ~= false and cache.failures == 0 then
		self:load_list()
	end
end

-- Show

-- What the list says of an issue that would make a `show` of it out of date.
local function signature(row)
	return row and (row.updated_at or "") .. "\0" .. row.comment_count or "\0not listed"
end

local function on_show(self, id, result)
	local cache = self.cache
	cache.showing = nil
	if result.ok then
		local row = result.data.id and result.data or result.data[1]
		-- Filed under the ID it was asked for, wherever the cursor is by now. put_show takes no other issue's reply.
		cache.gone[id], cache.show_errors[id] = nil, nil
		if store.put_show(cache.store, id, row) then
			local at = rows.find(cache.rows, id)
			if at and cache.rows[at].missing then
				self:rebuild(false)
			end
		end
	else
		cache.asked[id] = nil
		local message = issue.line(result.message) or "bd could not load detail"
		cache.show_errors[id] = message
		if result.kind == "wrong_id" or result.kind == "refused" and not cache.store.by_id[id] then
			cache.gone[id] = message
		end
		hung(self, result)
	end
	local queued = cache.show_next
	cache.show_next = nil
	if queued then
		self:want_show(queued.id, queued.force)
	end
end

-- Asks bd for the long text and the comments of an issue, when what is kept is older than its list row and that
-- row was not asked for before. One `show` is in flight at most; the newest wish waits behind it. force: ask
-- although it was asked before, as for an issue that no list will ever say has changed.
function App:want_show(id, force)
	local cache, project = self.cache, self.state.project
	if not cache.resolved or cache.preview or not issue.valid_id(id) then
		return
	end
	local row = cache.store.by_id[id]
	if not force then
		local _, fresh = store.get_show(cache.store, id)
		-- A reply newer than the list row reads as not fresh until the next list: no reason to ask again.
		if fresh or cache.asked[id] == signature(row) then
			return
		end
	end
	if cache.inflight.show then
		if cache.showing ~= id then
			cache.show_next = { id = id, force = force }
		end
		return
	end
	cache.asked[id], cache.showing = signature(row), id
	cache.show_errors[id], cache.gone[id] = nil, nil
	self:redraw()
	read(self, "show", function(cb)
		self.client:show(project, id, cb)
	end, function(result)
		on_show(self, id, result)
	end)
end

-- Rows and the selection

local function index_of(self, key)
	return key and rows.find(self.cache.rows, key) or nil
end

-- The selected row.
function App:row()
	return self.cache.rows[index_of(self, self.state.cursor) or 0]
end

-- The heading of a Focus section, when the list has the focus and the cursor is on one.
function App:heading()
	local row = self.state.focus == "list" and self:row()
	return row and row.kind == "section" and row or nil
end

-- The row to select when none is: the first with an issue, so that a new viewer is not on a heading.
local function first_row(list)
	for _, row in ipairs(list) do
		if row.issue then
			return row
		end
	end
	return list[rows.move(list, 0, 1)]
end

local function keep_in_view(self)
	local state, list = self.state, self.cache.rows
	local top = index_of(self, state.list_top) or 1
	top = rows.window(#list, index_of(self, state.cursor), top, self.cache.list_height or LIST_HEIGHT)
	self.cache.view_held = nil
	state.list_top = list[top] and list[top].key or nil
end

-- The cursor has rested: say so, and ask for what only `show` has.
local function rested(self)
	local cache = self.cache
	local row = self:row()
	local id = row and row.issue and row.issue.id
	if not id or id == cache.selected then
		return
	end
	cache.selected = id
	self.block:emit("selected", { id = id })
	if self.settings.show_on_rest ~= false then
		self:want_show(id)
	end
end

-- Rex cannot take a timer back, so one that was overtaken finds that its turn is gone.
local function rest(self)
	local cache = self.cache
	local turn = {}
	cache.rest = turn
	self.block:after(REST_SECONDS, function()
		if cache.rest == turn then
			cache.rest = nil
			rested(self)
		end
	end)
end

-- Puts the cursor on a row. The detail goes with it, unless it is to stay where it is.
local function set_cursor(self, key, keep_detail)
	local state, cache = self.state, self.cache
	local moved = state.cursor ~= key
	state.cursor, cache.lost_line = key, nil
	local row = self:row()
	local id = row and row.issue and row.issue.id
	if not keep_detail and (state.detail.id ~= id or #state.detail.back > 0) then
		state.detail = { id = id, scroll = 0, back = {} }
		cache.link, cache.gone = nil, {}
	end
	if moved then
		rest(self)
	end
end

-- The rows again, from the store and the state. ours: a selected row that is gone was closed or moved by us, so
-- the cursor takes the row in its place; a row that someone else took leaves nothing selected.
function App:rebuild(ours)
	local state, cache = self.state, self.cache
	local old = cache.rows
	local new, jump = views.build(cache.store, {
		scope = state.scope,
		view = state.view,
		folds = state.folds,
		query = state.query,
		short_ids = self:narrow() and store.prefix(cache.store) or nil,
	})
	cache.rows, cache.jump = new, jump
	local top = rows.find(old, state.list_top) or rows.find(new, state.list_top) or 1
	local key, new_top
	if state.cursor == nil then
		local first = first_row(new)
		key, new_top = first and first.key, 1
	else
		local was = state.cursor and rows.find(old, state.cursor)
		key, new_top = rows.reselect(old, new, state.cursor, top, nil, ours)
		if key == false and state.cursor then
			-- The line of the window it was on: where the painter marks it and the next move starts.
			cache.lost_line = was and was - top + 1 or 1
		end
	end
	state.list_top = new[new_top] and new[new_top].key or nil
	if key and key ~= state.cursor then
		set_cursor(self, key, state.focus == "detail")
	else
		state.cursor = key
	end
	-- A box that is open is about an issue as it was.
	overlays.revalidate(self)
end

-- After a change of what the list shows: something is selected when anything can be, and it is in view.
local function settle(self)
	if not self.state.cursor then
		local first = first_row(self.cache.rows)
		if first then
			set_cursor(self, first.key)
		end
	end
	keep_in_view(self)
	self:redraw()
end

-- Where the cursor is among the rows; with nothing selected, where it last was.
local function place(self)
	local at = index_of(self, self.state.cursor)
	if at then
		return at, true
	end
	return (index_of(self, self.state.list_top) or 1) + (self.cache.lost_line or 1) - 1, false
end

local function go(self, to)
	local row = self.cache.rows[to]
	if row and row.selectable then
		set_cursor(self, row.key)
		keep_in_view(self)
	end
	self:redraw()
end

-- Focus popups browse one section at a time. The ordinary row model remains intact for docked panes,
-- search results, and commands that select an issue in another section.
function App:sidebar()
	local cache = self.cache
	return self:in_popup() and self.state.scope == "focus" and (cache.width or 0) >= 80 and (cache.height or 0) >= 12
end

function App:has_detail_drawer()
	return self:sidebar() and self.cache.width >= 100 and self.cache.height >= 22
end

function App:section_slice()
	local cache = self.cache
	local memo = cache.sections
	if not memo or memo.rows ~= cache.rows then
		memo = { rows = cache.rows, sections = {}, by_row = {} }
		for i, row in ipairs(cache.rows) do
			local sections = memo.sections
			if row.kind == "section" then
				local previous = sections[#sections]
				if previous then
					previous.last = i - 1
				end
				sections[#sections + 1] = { row = row, first = i + 1, last = #cache.rows }
			end
			memo.by_row[row.key] = #sections
		end
		cache.sections = memo
	end
	local active = memo.by_row[self.state.cursor] or memo.by_row[cache.section_key] or 1
	local section = memo.sections[active]
	cache.section_key = section and section.row.key or nil
	return section, memo.sections, active
end

function App:select_section(key, enter)
	local at = index_of(self, key)
	local row = at and self.cache.rows[at]
	if not row or row.kind ~= "section" then
		return
	end
	if row.folded then
		self.state.folds[key] = false
		self:rebuild(true)
		at = index_of(self, key)
	end
	go(self, at and (enter and at + 1 or at))
end

function App:move(delta)
	if self:sidebar() then
		local section, sections, active = self:section_slice()
		if not section then
			return
		elseif self:heading() then
			local next_section = sections[math.max(1, math.min(#sections, active + delta))]
			return self:select_section(next_section.row.key)
		elseif section.first <= section.last then
			local at, selected = place(self)
			return go(self, math.max(section.first, math.min(section.last, at + (selected and delta or 0))))
		end
		return
	end
	local at, selected = place(self)
	-- With nothing selected, the first move takes the row nearest to where the cursor was.
	go(self, rows.move(self.cache.rows, at, selected and delta or 0))
end

function App:edge(which)
	if self:sidebar() then
		local section, sections = self:section_slice()
		if section and self:heading() then
			return self:select_section(sections[which == "first" and 1 or #sections].row.key)
		elseif section and section.first <= section.last then
			return go(self, which == "first" and section.first or section.last)
		end
		return
	end
	local list = self.cache.rows
	if which == "first" then
		go(self, rows.move(list, 0, 1))
	else
		go(self, rows.move(list, #list + 1, -1))
	end
end

function App:page(delta)
	if self:sidebar() then
		return self:move(delta * math.max(1, (self.cache.list_height or LIST_HEIGHT) - 1))
	end
	local at = place(self)
	go(self, rows.page(self.cache.rows, at, self.cache.list_height or LIST_HEIGHT, delta))
end

-- A row by its key, for a script or a tap. An ID given before the first list is selected when that has come.
function App:select(key)
	local cache = self.cache
	local at = index_of(self, key)
	if not (at and cache.rows[at].selectable) then
		if (not cache.loaded or cache.preview) and issue.valid_id(key) then
			cache.want = key
			return true
		end
		return nil, tostring(key) .. " is not in this list"
	end
	go(self, at)
	return true
end

-- The key of the heading that the row at `at` is under.
local function heading_of(list, at)
	for i = at, 1, -1 do
		if list[i].kind == "section" then
			return list[i].key
		end
	end
end

-- true folds the selected row, or goes to its parent when there is nothing to fold; false unfolds it, or goes to
-- its first child. In Focus an issue's parent is the heading of its section, and a heading's children are its rows.
function App:fold(folded)
	local state, list = self.state, self.cache.rows
	local at = index_of(self, state.cursor)
	local row = at and list[at]
	if not row then
		return
	end
	if self:sidebar() then
		if folded and row.kind ~= "section" then
			return self:select_section(heading_of(list, at))
		elseif not folded and row.kind == "section" then
			return self:select_section(row.key, true)
		end
		return
	end
	local parent = row.issue and row.issue.parent
	if row.kind == "run" then
		parent = row.key:match("^#run:([^:]+):")
		if not folded then
			state.folds[row.key] = false
			self:rebuild(true)
			return settle(self)
		end
	elseif row.kind == "section" and folded and state.query ~= "" then
		-- A search shows every section, so a fold would not be seen until it is cleared.
		local why = "a search shows every section"
		self:say(why)
		return nil, why
	elseif row.folded ~= nil and row.folded ~= folded then
		state.folds[row.key] = folded
		self:rebuild(true)
		return settle(self)
	end
	if folded then
		if state.scope == "focus" and row.issue then
			parent = heading_of(list, at)
		end
		go(self, index_of(self, parent))
	elseif list[at + 1] and (row.kind == "section" or list[at + 1].depth > row.depth) then
		go(self, at + 1)
	end
end

-- Folds every parent when one is open, else unfolds them all. In Focus it is the sections, those with no row too.
function App:fold_all()
	if self:sidebar() then
		return self:fold(not self:heading())
	end
	local state, cache = self.state, self.cache
	local open = false
	for _, row in ipairs(cache.rows) do
		open = open or row.kind ~= "run" and row.folded == false
	end
	if state.scope == "focus" then
		for _, key in ipairs(views.SECTIONS) do
			state.folds[key] = open
		end
		-- Folding takes the issue's row away: the cursor goes to its own heading, not the row in its place.
		local at = index_of(self, state.cursor)
		if open and at and cache.rows[at].issue then
			state.cursor = heading_of(cache.rows, at)
		end
	else
		for key in pairs(state.folds) do
			if key:sub(1, 5) == "#run:" then
				-- The runs of closed issues go back to what they were.
				state.folds[key] = nil
			end
		end
		for id in pairs(cache.store.children) do
			state.folds[id] = open
		end
	end
	self:rebuild(true)
	settle(self)
end

-- The Open tree with the cursor on an issue, its ancestors unfolded; with no ID, on the first row.
function App:show_in_tree(id)
	local state = self.state
	if id then
		for _, parent in ipairs(store.ancestors(self.cache.store, id)) do
			state.folds[parent] = false
		end
	else
		state.cursor = nil
	end
	state.view = "tree"
	self:scope("open")
	if id then
		self:select(id)
	end
end

function App:toggle_view()
	-- Focus has no tree of its own: it shows the selected issue in Open's.
	if self.state.scope == "focus" then
		local row = self:row()
		return self:show_in_tree(row and row.issue and row.issue.id)
	end
	self.state.view = self.state.view == "tree" and "list" or "tree"
	self:rebuild(true)
	settle(self)
end

-- The detail beside the list or below it, where the block has the room for that.
-- Only a block that is wide and tall enough has the choice: a medium one stacks or shows one pane at a time, a
-- short wide one splits. Elsewhere the setting stays as it is, and the viewer says why nothing moved.
function App:can_choose_layout()
	return not self:sidebar() and self:wide() and (self.cache.height or 0) >= STACK_FROM
end

function App:toggle_layout()
	if not self:can_choose_layout() then
		self:say(
			self:sidebar() and "the Focus popup opens detail over the list"
				or "detail below needs a " .. WIDE .. "×" .. STACK_FROM .. " block"
		)
		return
	end
	self.state.layout = self.state.layout == "below" and "side" or "below"
	self:redraw()
end

function App:scope(name)
	local state, cache = self.state, self.cache
	if not SCOPES[name] then
		return nil, "unknown scope: " .. tostring(name)
	end
	state.scope = name
	local was = state.cursor
	self:rebuild(true)
	-- The row in the place of one that this scope leaves out may be a heading: then as when none is selected.
	local row = state.cursor ~= was and self:row()
	if row and row.kind == "section" then
		state.cursor = nil
	end
	settle(self)
	-- The closed issues are not in the list that the other scopes read. A list that is being read counts as what
	-- it was asked for; without one, the list that is loaded may hold more than the scope shows.
	local needed = LISTS_ALL[name] == true
	local coming = cache.staged and cache.staged.all
	if coming == nil and cache.inflight.list then
		coming = cache.list_all
	end
	if coming ~= nil and coming ~= needed or coming == nil and needed and not cache.last_all then
		self:reload({ manual = true })
	end
	return true
end

-- `C`: the closed issues with the rest, or without them again.
function App:toggle_closed()
	local state, cache = self.state, self.cache
	if LISTS_ALL[state.scope] then
		self:scope(cache.scope_before or "open")
	else
		cache.scope_before = state.scope
		self:scope("all")
	end
end

function App:search(query)
	local state, cache = self.state, self.cache
	state.query = text.clean_line(tostring(query or ""))
	self:rebuild(true)
	-- A query that is an ID goes to that issue.
	if cache.jump then
		set_cursor(self, cache.jump)
	end
	settle(self)
end

function App:clear_search()
	self:search("")
end

-- Questions, which change nothing

function App:focus()
	return self.state.focus
end

function App:query()
	return self.state.query
end

function App:has_back()
	return #self.state.detail.back > 0
end

function App:overlay()
	return self.cache.overlay
end

-- Whether a line to type is open on top: a prompt (Search, a close reason) or the form for a new issue. Help over
-- one takes the keys, so it is not.
function App:wants_typing()
	local box = self.cache.overlay
	return box ~= nil and (box.kind == "prompt" or box.kind == "create")
end

function App:in_popup()
	return self.opts ~= nil and self.opts.mode == "popup"
end

function App:wide()
	return (self.cache.width or 0) >= WIDE
end

function App:narrow()
	return self.cache.width ~= nil and self.cache.width < NARROW
end

-- The bd version that the viewer was tested with, when the project's bd is older than that; else nil.
function App:older_bd()
	local version = self.cache.bd_version
	return version and older_than_tested(version) and TESTED_MAJOR .. "." .. TESTED_MINOR or nil
end

function App:closed(one)
	return one ~= nil and store.category(self.cache.store, one.status) == "closed"
end

-- The issue with that ID and its row, when it has one. Without an ID, the issue that the keys act on: the detail's
-- when the detail has the focus, else the selected row's. A run of closed issues is no issue.
function App:target(id)
	local state, cache = self.state, self.cache
	if id == nil and state.focus ~= "detail" then
		local row = self:row()
		if row and row.issue then
			return row.issue, row
		end
		return nil
	end
	id = id or state.detail.id
	if not id then
		return nil
	end
	local s = cache.store
	local row = cache.rows[index_of(self, id) or 0]
	local one = s.by_id[id] or s.shows[id] and s.shows[id].issue or row and row.issue
	if not one then
		return nil
	end
	return one, row
end

-- The detail

-- The lines and links of the issue that the detail shows, or nil when it shows none.
function App:detail(width)
	local state, cache = self.state, self.cache
	local id = state.detail.id
	if not id then
		return nil
	end
	local one = self:target(id) or { id = id }
	return detail.build(
		one,
		cache.store,
		width or cache.detail_width or DETAIL_WIDTH,
		-- A narrow block names the issue in its header.
		{
			show_on_rest = self.settings.show_on_rest,
			open = state.focus == "detail",
			id = not self:narrow() and (not self:sidebar() or self:has_detail_drawer()),
			title_first = self:sidebar(),
			failure = cache.show_errors[id],
			preview = cache.preview,
			retry = self.keymap:command("refresh").keys[1] or "refresh",
		}
	)
end

-- Enter on a row: its detail gets the focus. A run of closed issues unfolds instead, and a heading folds or unfolds.
function App:open_detail()
	local state = self.state
	local row = self:row()
	if not row then
		return
	elseif row.kind == "run" then
		return self:fold(false)
	elseif row.kind == "section" then
		return self:fold(not self:sidebar() and not row.folded)
	end
	local id = row.issue and row.issue.id
	if not id then
		return
	end
	state.focus = "detail"
	if state.detail.id ~= id then
		state.detail = { id = id, scroll = 0, back = {} }
		self.cache.link = nil
	end
	-- Asked for here whatever show_on_rest says.
	self.cache.gone[id] = nil
	self:want_show(id)
	self.block:emit("opened", { id = id })
	self:redraw()
end

function App:leave_detail()
	local state = self.state
	state.focus = "list"
	local row = self:row()
	local id = row and row.issue and row.issue.id
	if state.detail.id ~= id or #state.detail.back > 0 then
		state.detail = { id = id, scroll = 0, back = {} }
	end
	self.cache.link = nil
	self:redraw()
end

function App:other_pane()
	if self.state.focus == "detail" then
		self:leave_detail()
	elseif self:heading() and not self:sidebar() then
		-- A heading has no detail.
		return
	else
		self:open_detail()
	end
end

function App:scroll(delta)
	local cache, shown = self.cache, self.state.detail
	local most = cache.detail_lines and math.max(0, cache.detail_lines - (cache.detail_height or DETAIL_HEIGHT))
	shown.scroll = math.max(0, shown.scroll + delta)
	if most then
		shown.scroll = math.min(shown.scroll, most)
	end
	self:redraw()
end

function App:scroll_page(delta)
	self:scroll(delta * math.max(1, (self.cache.detail_height or DETAIL_HEIGHT) - 1))
end

-- The next or the previous link of the detail, round and round, scrolled into view.
function App:link(delta)
	local cache, shown = self.cache, self.state.detail
	local built = self:detail()
	local count = built and #built.links or 0
	if count == 0 then
		cache.link = nil
		return
	end
	local from = cache.link or (delta > 0 and 0 or 1)
	cache.link = (from + delta - 1) % count + 1
	local line = built.links[cache.link].line
	local height = cache.detail_height or DETAIL_HEIGHT
	if line <= shown.scroll then
		shown.scroll = line - 1
	elseif line > shown.scroll + height then
		shown.scroll = line - height
	end
	self:redraw()
end

-- From the issue in the detail to another, with the way back.
local function walk_to(self, id)
	local cache, shown = self.cache, self.state.detail
	shown.back[#shown.back + 1] = shown.id
	shown.id, shown.scroll, cache.link = id, 0, nil
	cache.gone[id] = nil
	self:want_show(id, not cache.store.by_id[id])
	self.block:emit("opened", { id = id })
	self:redraw()
end

-- Whether the issue that the keys act on, or the one with that ID, waits on another.
function App:waits(id)
	local one = self:target(id)
	return one ~= nil and #store.open_blockers(self.cache.store, one.id) > 0
end

-- To the first thing that the issue waits on. The store says what that is, so a search does not hide it.
function App:to_blocker(id)
	local state, cache = self.state, self.cache
	local one = self:target(id)
	local blocker = one and store.open_blockers(cache.store, one.id)[1]
	if not blocker then
		self:say("nothing to wait on")
		return nil, "nothing to wait on"
	end
	-- From the list, or about another issue: the detail of the one that waits comes first, to go back to.
	if state.focus ~= "detail" or state.detail.id ~= one.id then
		state.focus = "detail"
		if state.detail.id ~= one.id then
			state.detail = { id = one.id, scroll = 0, back = {} }
		end
		cache.gone[one.id] = nil
		self:want_show(one.id)
	end
	walk_to(self, blocker)
end

-- Enter follows the selected issue relation, or the first issue relation when nothing is selected.
-- Web links are opened by the terminal, not by the viewer.
local function follow_id(links, selected)
	local link = links[selected]
	if link then
		return link.id
	end
	for _, target in ipairs(links) do
		if target.id then
			return target.id
		end
	end
end

function App:can_follow()
	return follow_id(self.cache.detail_targets or {}, self.cache.link) ~= nil
end

function App:follow()
	local built = self:detail()
	local id = built and follow_id(built.links, self.cache.link)
	if id then
		walk_to(self, id)
	end
end

function App:back()
	local shown = self.state.detail
	local id = table.remove(shown.back)
	if id then
		shown.id, shown.scroll, self.cache.link = id, 0, nil
		self:redraw()
	end
end

-- Boxes: a picker, a prompt, a confirm, the form for a new issue, help. overlays.lua has all of it; the one that is
-- open is cache.overlay.

-- True, or nil and why not: a box with something typed into it is not given up for another.
function App:open_overlay(kind, opts)
	local ok, why = overlays.open(self, kind, opts)
	self:redraw()
	return ok, why
end

-- The step back that Esc is: a search that was being typed is cleared with it.
function App:close_overlay()
	overlays.cancel(self)
	self:redraw()
end

function App:overlay_key(ev)
	return overlays.key(self, ev)
end

-- A paste event of the block. Whether a box took it.
function App:paste(pasted)
	self:input()
	local taken = overlays.paste(self, pasted)
	self:redraw()
	return taken
end

-- Writes

-- How each write is sent. `one` is the issue as it is on screen.
local WRITES = {
	claim = function(client, project, one, _, cb)
		return client:claim(project, one.id, cb)
	end,
	set_status = function(client, project, one, args, cb)
		-- bd refuses when the issue no longer has the status that we showed.
		return client:set_status(project, one.id, args.status, one.status, cb)
	end,
	set_priority = function(client, project, one, args, cb)
		return client:set_priority(project, one.id, args.priority, cb)
	end,
	close = function(client, project, one, args, cb)
		return client:close(project, one.id, args.reason, cb)
	end,
	reopen = function(client, project, one, _, cb)
		return client:reopen(project, one.id, cb)
	end,
}

-- What the toast says of a write that bd made. `made` is the issue as bd gave it back.
local SAID = {
	claim = function(made)
		return "claimed " .. made.id
	end,
	set_status = function(made)
		return made.id .. " → " .. made.status:gsub("_", " ")
	end,
	set_priority = function(made)
		return made.id .. " → P" .. made.priority
	end,
	close = function(made)
		return "closed " .. made.id
	end,
	reopen = function(made)
		return "reopened " .. made.id
	end,
	create = function(made)
		return "created " .. made.id
	end,
}

-- bd's answer to a write. Nothing here sends the write again: one that may have been made is said to be so, and
-- the list is read again to see.
-- After a write: the list again, to see what it made. With a read copy, the copy is pulled first, and the list
-- being read from the copy is given up, since the copy had not got the write when it was asked.
local function changed(self)
	local cache = self.cache
	if copy_of(self) and pulls(self) then
		cache.staged, cache.inflight.list, cache.inflight.ready, cache.inflight.blocked = nil, nil, nil, nil
		return pull(self, true)
	end
	self:reload()
end

local function wrote(self, id, op, result)
	local cache = self.cache
	local made
	if result.ok then
		made = issue.normalise(result.data.id and result.data or result.data[1])
		-- bd takes an ID it does not know for the start of another one.
		if made and id and made.id ~= id then
			made = nil
		end
	end
	if made then
		store.patch(cache.store, made)
		cache.ours[made.id] = true
		self:say(SAID[op](made))
		self:rebuild(true)
		if op == "create" then
			self:select(made.id)
		end
		changed(self)
	elseif result.ok then
		-- bd said yes and not to what, as a create can.
		self:say(UNSAID .. "; " .. MAY_HAVE, { error = true, sticky = true })
		changed(self)
	elseif result.kind == "stale" then
		self:say((id or "the issue") .. " changed; reloaded")
		changed(self)
	elseif result.may_have_run then
		-- It reached bd, and how far bd got is not known. Said until the next key, and the list is read to see.
		cache.ours[id or NEW] = true
		local what = LOST[result.kind] and "no answer" or tostring(result.message)
		self:say(what .. "; " .. MAY_HAVE, { error = true, sticky = true })
		changed(self)
	elseif result.kind == "queued" then
		-- The helper had other requests for all its time, so bd never saw it.
		self:say("bd was busy; not sent — try again", { error = true })
	elseif LOST[result.kind] then
		-- It was still waiting when the helper went, so bd never saw it.
		self:say("not sent — try again", { error = true })
	else
		self:say(tostring(result.message), { error = true, hint = result.hint, sticky = true })
	end
	-- For a script: the method that sent the write could not wait for this.
	local event = { id = made and made.id or id, command = op, ok = made ~= nil }
	if not made then
		-- bd said yes and not to what: its answer could not be read.
		event.kind = result.ok and "bad_json" or result.kind
		event.message = result.ok and UNSAID or issue.line(result.message)
		event.may_have_run = result.ok or result.may_have_run == true
	end
	self.block:emit("wrote", event)
end

-- Marks the write as under way, redraws and sends it. key: the issue's ID, or NEW. True when it went out; nil and
-- why when the answer came at once and was no, and then "kept" when nothing was made (it never reached bd, or bd
-- answered and did nothing), so it can be put right and sent again, or "sent" when it may have been made: that
-- one must not be sent again.
local function send_write(self, key, op, send, on_result)
	local cache = self.cache
	local mine = mark(self)
	cache.inflight.writes[key], cache.pending[key] = mine, op
	self:redraw()
	local answer
	send(function(result)
		if cache.inflight.writes[key] ~= mine then
			return
		end
		cache.inflight.writes[key], cache.pending[key] = nil, nil
		answer = result
		wrote(self, key ~= NEW and key or nil, op, result)
		if on_result then
			on_result(result)
		end
		self:redraw()
	end)
	if answer and not answer.ok then
		return nil, answer.message, answer.may_have_run and "sent" or "kept"
	end
	return true
end

local function create(self, args, on_result)
	local cache = self.cache
	if cache.inflight.writes[NEW] then
		return refuse(self, "still creating an issue")
	end
	local kinds = cache.store.types
	local fields = {
		title = args.title,
		type = args.type or kinds[1] and kinds[1].name or "task",
		priority = args.priority or 2,
		parent = args.parent,
	}
	return send_write(self, NEW, "create", function(cb)
		return self.client:create(self.state.project, fields, cb)
	end, on_result)
end

-- The one way to change an issue. op and args: claim {id}, set_status {id, status}, set_priority {id, priority},
-- close {id, reason}, reopen {id}, create {title, type, priority, parent}. Without an id, the issue that the keys
-- act on. True when the write went to bd, whose answer comes as a toast and a `wrote` event; nil, why not, and
-- "kept" when nothing was made (not sent, or bd said no) or "sent" when it may have been made.
function App:write(op, args, on_result)
	args = args or {}
	local cache = self.cache
	if not cache.resolved then
		return refuse(self, "no project is open")
	elseif cache.preview then
		return refuse(self, "waiting for live project data; write not sent")
	elseif copy_of(self) and not cache.copy_checked then
		local why = cache.check_failed and " (" .. cache.check_failed .. ")" or ""
		return refuse(self, "checking the read copy against the project" .. why .. "; write not sent")
	elseif cache.from_copy then
		return refuse(self, "reading the project; write not sent")
	elseif op == "create" then
		return create(self, args, on_result)
	end
	local send = WRITES[op]
	if not send then
		return nil, "unknown write: " .. tostring(op), "kept"
	end
	local one, row = self:target(args.id)
	if not one then
		return refuse(self, args.id and "no such issue: " .. tostring(args.id) or "nothing selected")
	end
	local id = one.id
	if row and (row.ancestor_only or row.missing) then
		-- The row is only there to show what is under it.
		return refuse(self, id .. " cannot be written to here")
	elseif cache.inflight.writes[id] then
		return refuse(self, "still writing " .. id)
	end
	return send_write(self, id, op, function(cb)
		return send(self.client, self.state.project, one, args, cb)
	end, on_result)
end

-- The rest

function App:copy_id(id)
	if issue.valid_id(id) then
		self.block:copy(id)
		self:say("copied " .. id)
	end
end

-- What an agent is told about an issue: its ID and fixed text, never its title or description, which anyone who
-- can write to bd chose. %s is the ID.
local CLAIM_BRIEF = "Work on beads issue %s. Run `bd show %s`, check it is still open and unassigned, "
	.. "then `bd update %s --claim` before you start."
local LOOK_BRIEF = "Look at beads issue %s (`bd show %s`) and say what it needs; don't claim it."

-- The brief for an issue, or nil and why not. It asks to claim only what Focus has as ready to assign, so it is
-- not made from a list that may be out of date. nil alone for what is not an ID.
function App:brief(id)
	local cache = self.cache
	if not issue.valid_id(id) then
		return nil
	elseif cache.inflight.writes[id] then
		return nil, "still writing " .. id
	elseif cache.error or cache.preview then
		return nil, "the list is stale; press r first"
	end
	local form = views.section_of(cache.store, id) == "#ready_to_assign" and CLAIM_BRIEF or LOOK_BRIEF
	return (form:gsub("%%s", id))
end

function App:copy_brief(id)
	local brief, why = self:brief(id)
	if brief then
		self.block:copy(brief)
		self:say("copied a brief for " .. id)
	elseif why then
		self:say(why)
		return nil, why
	end
end

function App:close_block()
	self.block:close()
end

return App
