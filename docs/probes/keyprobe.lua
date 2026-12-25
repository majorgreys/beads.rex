-- Probe (throwaway): press F9 in a session through the API, so the bound action `t0cwd` runs as it would from a
-- key in the app, then run the action the way the app's palette would (client.action with a session).
-- Run inside the container: rex do keyprobe.lua session=SESSION
local sid = rex.args.session
local a, aerr = rex.call("session.attach", { session_id = sid })
local r, err = rex.call("client.key", {
	session_id = sid,
	key = { key = "f9", mods = "", consumed_mods = "", text = "", unshifted_codepoint = 0, composing = false, action = "press" },
})
local p, perr = rex.call("client.action", { action = "t0cwd", origin = "palette", session_id = sid })
local ctx_seen = p and p.result and p.result[1]
return { attached = a ~= nil, attach_error = aerr, key_result = r, key_error = err, palette_ctx = ctx_seen, palette_error = perr }
