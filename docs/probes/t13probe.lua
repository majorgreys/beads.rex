-- Probe (throwaway): what the Lua of `rex do` has for a version and what rex.fs.realpath gives for a path
-- that is not there. Run on the host: rex -S NAME do docs/probes/t13probe.lua, with NAME the saved name of the test
-- server (the script runs in the CLI, on the host).
local out = {}
local names = {}
for k, v in pairs(rex) do
	names[#names + 1] = k .. ":" .. type(v)
end
table.sort(names)
out.members = table.concat(names, " ")
out.version_field = tostring(rex.version)
local function try(name, fn)
	local r = { pcall(fn) }
	out[name] = { ok = r[1], a = tostring(r[2]), b = tostring(r[3]), ta = type(r[2]) }
end
try("realpath_missing", function()
	return rex.fs.realpath("/nonexistent/probe")
end)
try("realpath_tmp", function()
	return rex.fs.realpath("/tmp")
end)
try("realpath_rel", function()
	return rex.fs.realpath("tmp/../x")
end)
try("realpath_tilde", function()
	return rex.fs.realpath("~")
end)
try("realpath_empty", function()
	return rex.fs.realpath("")
end)
try("server_status", function()
	local r, e = rex.call("server.status", {})
	return rex.json.encode(r), e
end)
try("server_version", function()
	local r, e = rex.call("server.version", {})
	return rex.json.encode(r), e
end)
return out
