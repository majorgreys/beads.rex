-- Probe (throwaway): runs the beads action the way the palette does, in a session, and says what the
-- tab holds after each run. Inside the container: rex --autostart=false do t14act.lua session=SESSION
local sid = rex.args.session
rex.call("session.attach", { session_id = sid })
local out = {}
local function layers()
	local view = rex.call("session.view", { session_id = sid })
	local found = {}
	for _, w in ipairs(view.windows or {}) do
		for _, layer in ipairs(w.layers or {}) do
			for _, b in ipairs(layer.blocks or {}) do
				found[#found + 1] = layer.kind
					.. ":"
					.. tostring(b.flavor)
					.. (b.block_id == w.focused_block_id and "*" or "")
					.. " "
					.. tostring(b.block_id)
			end
		end
	end
	return found
end
local function act(args)
	local r, err =
		rex.call("client.action", { action = "beads", origin = "palette", session_id = sid, args = args })
	out[#out + 1] = { args = args or {}, err = err, result = r and r.result, layers = layers() }
end
-- A popup, which takes the focus; then a pane, asked for while the popup has it.
act()
act({ type = "pane" })
return out
