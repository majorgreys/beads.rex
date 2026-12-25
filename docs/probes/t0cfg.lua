-- Probe (throwaway), config side. Can an init.lua action read the folder of the
-- focused terminal block? Loaded from init.lua with pcall(require, "t0.t0cfg").
local function enc(v)
	if type(v) == "table" then
		local ok, s = pcall(rex.json.encode, v)
		return ok and s or "<table>"
	end
	return tostring(v)
end

local function try(out, name, fn)
	local r = { pcall(fn) }
	out[#out + 1] = { try = name, ok = r[1], a = enc(r[2]), b = enc(r[3]) }
end

local function probe(ctx, args)
		local out = {}
		local keys = {}
		if type(ctx) == "table" then
			for k, v in pairs(ctx) do
				keys[#keys + 1] = k .. "=" .. enc(v)
			end
		end
		table.sort(keys)
		out[#out + 1] = { try = "ctx", a = type(ctx), b = table.concat(keys, " ") }
		-- What the config side of Lua offers.
		local names = {}
		for k, v in pairs(rex) do
			names[#names + 1] = k .. ":" .. type(v)
		end
		table.sort(names)
		out[#out + 1] = { try = "rex members", a = table.concat(names, " ") }
		-- Which session and block is the caller looking at? Nothing in ctx says, so ask about the client.
		local sid = args and args.session or (type(ctx) == "table" and ctx.session_id)
		local bid = args and args.block or (type(ctx) == "table" and ctx.block_id)
		try(out, "client.inspect", function() return rex.call("client.inspect", { client_id = ctx.client_id }) end)
		try(out, "session.list_clients", function() return rex.call("session.list_clients", { session_id = sid }) end)
		-- The focused block of the session's active window, found the documented way.
		try(out, "session.view", function()
			local s, err = rex.call("session.view", { session_id = sid })
			if not s then return nil, err end
			for _, w in ipairs(s.windows or {}) do
				if w.window_id == s.active_window_id then
					bid = bid or w.focused_block_id
					return { active_window_id = s.active_window_id, focused_block_id = w.focused_block_id }
				end
			end
			return "no active window"
		end)
		local T = "com.superlogical.terminal"
		try(out, "rex.block.call pwd", function() return rex.block.call(T, "pwd", { session_id = sid, block_id = bid }) end)
		try(out, "rex.block.call pwd, no session_id", function() return rex.block.call(T, "pwd", { block_id = bid }) end)
		try(out, "rex.block.call process", function() return rex.block.call(T, "process", { session_id = sid, block_id = bid }) end)
		try(out, "rex.call block.method pwd", function()
			return rex.call("block.method", { session_id = sid, block_id = bid, method = "pwd" })
		end)
		try(out, "rex.call session.describe_block", function()
			return rex.call("session.describe_block", { session_id = sid, block_id = bid })
		end)
		rex.log("info", "T0CWD " .. enc(out))
		return out
end

rex.action({
	name = "t0cwd",
	title = "T0 cwd probe",
	args = { session = "string", block = "string" },
	run = probe,
})
rex.log("info", "T0CWD action registered")
-- A key bound to a Lua function, so `client.key` (keyprobe.lua) can start the probe the way a keypress in the
-- app would. The result goes to a file, because the caller only learns that the key was handled.
rex.bind("f9", function(ctx)
	local out = probe(ctx, nil)
	rex.fs.write("/tmp/t0-key.json", rex.json.encode(out))
end)
