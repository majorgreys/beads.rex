-- The phone's on-screen keyboard. Rex for iOS brings it up on every tap in a block, and the viewer is mostly
-- tapped: rows, the footer's hints, the scopes. So on the phone the viewer asks Rex to hide it after a tap that
-- opens nothing to type in, to show it when a line to type opens (Search, a close reason, the new-issue form), and
-- to hide it when that line closes. On the Mac it asks nothing.
--
-- Rex has no way yet for a program or a block to say when it wants the keyboard. OSC 523 is the proposal for one
-- (https://github.com/kungfusheep/OSC-523, and its thread in Rex's iOS feedback); a block, which writes no escape
-- sequences, would need its own form of it. Until then this asks the app the way a person would, with the iOS
-- app's own actions `client.keyboard.hide` and `client.keyboard.show`.
--
-- How, as probed on Rex Server 1.1.0-preview.4 (docs/verified.md, "The phone's keyboard"):
--   which app    the block's `owner` in `rex.session.list_blocks{}`, and that client's `info.platform` in
--                `client.list`: "ios" is the phone.
--   the ask      `rex -C CLIENT do client.keyboard.hide`, run as a command. A block cannot call `client.perform`
--                and has no client for `rex.client.queue`. The app takes it only with Remote Control on, in Rex for
--                iOS's Settings under General; without it the ask is refused, and the viewer works as before.
--   the command  Rex stops a command when the callback that started it returns, and refuses `detach = true` in a
--                block plugin. So it runs in a timer callback of the block, which waits for it. That holds up the
--                block's other events, for about 50 ms when the phone answers and TIMEOUT when it does not.
--                A block that closes takes its command with it: what it asked is dropped, and is not a refusal.
--   the program  Rex puts the folder of `rex` on the PATH of its panes, and not on that of a plugin. So it is looked
--                for on the login PATH, then where the Mac app keeps its server (M.rex_dirs).
--   in order     one command at a time for each phone, so a hide never overtakes the show after it. What is asked
--                while one runs waits, and only the last of those is sent.

local M = {}

local PLATFORM = "ios"
local TIMEOUT = "1s" -- what `rex do` waits for the phone, and so the longest that a tap is held up
local LIMIT = 2 -- seconds until Rex ends a command that has not ended by itself
local TURN = 0.05 -- seconds between looks at whether another viewer's command has ended
local DONE = { hide = "hidden", show = "shown" }
local QUIET = 60 -- seconds that a phone which refused is not asked again

local SYSTEM_PATH = "/usr/bin:/bin" -- while Rex has not read the login PATH yet
-- Where the Mac app installs Rex Server, under the home folder. "Current" is the version that runs.
local MAC_SERVER =
	"/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS"

-- The folders that may hold `rex` when the login PATH does not. One that is not there does no harm on a PATH.
function M.rex_dirs(getenv)
	local dirs = {}
	local own, home = getenv("REX_BIN_DIR"), getenv("HOME")
	if own and own ~= "" then
		dirs[#dirs + 1] = own
	end
	if home and home ~= "" then
		dirs[#dirs + 1] = home .. MAC_SERVER
	end
	return dirs
end

local Keyboard = {}
Keyboard.__index = Keyboard

local function defaults()
	return {
		list_blocks = function()
			return rex.session.list_blocks({})
		end,
		clients = function()
			return rex.call("client.list", {})
		end,
		login_path = function()
			return rex.exec.login_path()
		end,
		rex_dirs = function()
			return M.rex_dirs(os.getenv)
		end,
		start = function(argv, opts)
			return rex.exec.start(argv, opts)
		end,
		now = function()
			return os.time()
		end,
		log = function(level, message)
			rex.log(level, message)
		end,
	}
end

-- deps: what the module asks of Rex, for the tests. Any left out is Rex's own.
function M.new(deps)
	local d = defaults()
	for name, f in pairs(deps or {}) do
		d[name] = f
	end
	return setmetatable({ deps = d, platforms = {}, phones = {}, blocks = {}, closed = {} }, Keyboard)
end

-- The client that shows the block, or nil.
function Keyboard:owner(block_id)
	local ok, reply = pcall(self.deps.list_blocks)
	local list = ok and type(reply) == "table" and (reply.blocks or reply) or nil
	for _, entry in ipairs(type(list) == "table" and list or {}) do
		if type(entry) == "table" and entry.block_id == block_id then
			return type(entry.owner) == "string" and entry.owner or nil
		end
	end
	return nil
end

-- A client's platform, asked once: a client keeps its platform for as long as it is connected.
function Keyboard:platform(client)
	local known = self.platforms[client]
	if known ~= nil then
		return known or nil
	end
	local ok, reply = pcall(self.deps.clients)
	for _, entry in ipairs(ok and type(reply) == "table" and reply.clients or {}) do
		local info = type(entry) == "table" and entry.info
		if type(entry.client_id) == "string" then
			self.platforms[entry.client_id] = type(info) == "table" and info.platform or false
		end
	end
	if self.platforms[client] == nil then
		self.platforms[client] = false
	end
	return self.platforms[client] or nil
end

-- The phone that shows the block, or nil when it is shown on anything else or by nothing.
function Keyboard:phone_of(block_id)
	local client = self:owner(block_id)
	return client and self:platform(client) == PLATFORM and client or nil
end

-- Runs one command and waits for it. Returns nil when the phone did it, or why not.
function Keyboard:send(client, action)
	local path = { self.deps.login_path() or SYSTEM_PATH }
	for _, dir in ipairs(self.deps.rex_dirs()) do
		path[#path + 1] = dir
	end
	local handle, err = self.deps.start(
		{ "rex", "--autostart=false", "-C", client, "--timeout", TIMEOUT, "do", "client.keyboard." .. action },
		{ timeout = LIMIT, env = { PATH = table.concat(path, ":") } }
	)
	if not handle then
		return tostring(err)
	end
	local result, why = handle:wait()
	if not result then
		return tostring(why)
	elseif result.ok then
		return nil
	end
	for _, said in ipairs({ result.stderr or "", result.stdout or "" }) do
		local line = said:match("[^\n]+")
		if line then
			return line
		end
	end
	return result.signal or ("exit " .. tostring(result.code))
end

-- Has the block's timer call work(), unless it is about to.
function Keyboard:schedule(client, block, seconds)
	local phone = self.phones[client]
	if phone.due[block.id] then
		return
	end
	phone.due[block.id] = true
	block:after(seconds, function()
		phone.due[block.id] = nil
		self:work(client, block)
	end)
end

-- In a timer callback of the block: sends what the block asked, and what it asks meanwhile, one after the other.
function Keyboard:work(client, block)
	local phone = self.phones[client]
	if self.closed[block.id] or phone.waiting_for ~= block.id then
		return
	end
	if phone.runner then
		if phone.runner ~= block.id then
			self:schedule(client, block, TURN)
		end
		return
	end
	phone.runner = block.id
	while phone.waiting_for == block.id do
		local action = phone.waiting
		phone.waiting, phone.waiting_for = nil, nil
		local ran, why = pcall(self.send, self, client, action)
		if self.closed[block.id] then
			return -- forget() has cleared up, and another block may be the runner by now
		end
		if not ran or why then
			phone.quiet_until = self.deps.now() + QUIET
			phone.waiting, phone.waiting_for = nil, nil
			local message = ("beads.rex: the phone's keyboard was not %s: %s"):format(DONE[action], tostring(why))
			pcall(self.deps.log, "info", message)
		end
	end
	phone.runner = nil
end

-- Asks the phone for `action`, "show" or "hide", after what it was asked before.
function Keyboard:ask(client, action, block)
	local phone = self.phones[client] or { due = {} }
	self.phones[client] = phone
	if phone.quiet_until and self.deps.now() < phone.quiet_until then
		return
	end
	phone.quiet_until = nil
	phone.waiting, phone.waiting_for = action, block.id
	if phone.runner ~= block.id then
		self:schedule(client, block, 0)
	end
end

-- After every event the block took. `wants`: a line to type is open. `tapped`: the event was a press or a release
-- of the pointer, after which the phone has brought the keyboard up.
function Keyboard:after(block, wants, tapped)
	if self.closed[block.id] then
		return -- this event closed it
	end
	local had = self.blocks[block.id]
	self.blocks[block.id] = wants
	if wants == had and not (tapped and not wants) then
		return
	end
	if had == nil and not wants and not tapped then
		return -- the first event, and nothing to change
	end
	local phone = self:phone_of(block.id)
	if not phone then
		return
	end
	self:ask(phone, wants and "show" or "hide", block)
end

-- The block closed.
function Keyboard:forget(block_id)
	self.closed[block_id] = true
	self.blocks[block_id] = nil
	for _, phone in pairs(self.phones) do
		phone.due[block_id] = nil
		if phone.runner == block_id then
			phone.runner = nil
		end
		if phone.waiting_for == block_id then
			phone.waiting, phone.waiting_for = nil, nil
		end
	end
end

return M
