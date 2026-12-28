-- What the viewers last read of each project, kept in the plugin process, which outlives them: a viewer that opens
-- draws it at once, and reads bd again behind it. Each piece has the time it was read, and one older than the TTL
-- is not handed out, and is dropped. Memory only: a restart of the plugin starts it empty.
--
-- The pieces: a list round by whether it holds the closed issues ({ raw, rows, ready, blocked }), and bd's answers
-- to version, context, statuses and types, as decoded. Viewers read them and never change them.

local M = {}

local Snapshot = {}
Snapshot.__index = Snapshot

-- clock: seconds, rex.time.monotonic unless a test gives one.
function M.new(clock)
	return setmetatable({
		projects = {},
		clock = clock or function()
			return rex.time.monotonic()
		end,
	}, Snapshot)
end

-- The project's key: the folder bd runs in and the .beads it is told of, both as resolved, and the read copy that
-- its reads come from, so that what a copy said and what the project said are not taken for each other.
function M.key(project)
	return tostring(project.dir)
		.. "\0"
		.. tostring(project.beads_dir or "")
		.. "\0"
		.. tostring(project.read_beads_dir or "")
end

local function piece_name(name, all)
	if name == "list" then
		return all and "list_all" or "list"
	end
	return name
end

-- The piece and how old it is, or nil when there is none as young as `ttl` seconds.
function Snapshot:get(key, name, ttl, all)
	local project = self.projects[key]
	local piece = project and project[piece_name(name, all)]
	if not piece then
		return nil
	end
	local age = self.clock() - piece.at
	if not ttl or age > ttl then
		project[piece_name(name, all)] = nil
		return nil
	end
	return piece.value, age
end

function Snapshot:put(key, name, value, all)
	local project = self.projects[key] or {}
	self.projects[key] = project
	project[piece_name(name, all)] = { value = value, at = self.clock() }
end

function Snapshot:clear(key)
	self.projects[key] = nil
end

-- The one the plugin's viewers share.
M.shared = M.new()

return M
