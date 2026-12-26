-- The action for docs/probes/panes-probe.lua, declared from init.lua: open the probe in a popup, or bring back a
-- hidden one (set_layer_state normal), as beads.rex's action does.
local FLAVOR = "yt.probe.panes.block"
rex.action({
	name = "probe_panes",
	title = "Probe: panes",
	description = "Open the panes probe in a popup, or bring it back.",
	run = function(ctx)
		local sid = ctx and ctx.session_id
		local v = rex.session.view({ session_id = sid })
		local window
		for _, w in ipairs(v.windows or {}) do
			if w.window_id == v.active_window_id then
				window = w
			end
		end
		for _, w in ipairs(v.windows or {}) do
			for _, layer in ipairs(w.layers or {}) do
				for _, block in ipairs(layer.kind == "floating" and layer.blocks or {}) do
					if block.flavor == FLAVOR then
						return rex.session.set_layer_state({ session_id = sid, layer_id = layer.layer_id, state = "normal", focus = true })
					end
				end
			end
		end
		return rex.session.new_layer({
			session_id = sid,
			window_id = window.window_id,
			bounds = { 0.1, 0.1, 0.8, 0.8 },
			focus = true,
			layout = rex.layout.block({ flavor = FLAVOR, label = "Probe", options = { session_id = sid } }),
		})
	end,
})

-- Bound to alt+cmd+j: focus a terminal of another tab and ask the client that pressed the key to show that tab.
rex.action({
	name = "probe_jump",
	title = "Probe: jump to another tab's terminal",
	run = function(ctx)
		local sid = ctx and ctx.session_id
		local v = rex.session.view({ session_id = sid })
		local list = rex.session.list_blocks({ session_id = sid })
		local target
		for _, b in ipairs(list.blocks or {}) do
			if (b.flavor or ""):find("terminal", 1, true) and b.window_id ~= v.active_window_id and not target then
				target = b
			end
		end
		rex.log("warn", "probe_jump: ctx client " .. tostring(ctx.client_id) .. ", block " .. tostring(ctx.block_id)
			.. ", origin " .. tostring(ctx.origin) .. ", target " .. tostring(target and target.block_id))
		if not target then
			return "no terminal in another tab"
		end
		local r, e = rex.session.focus_block({ session_id = sid, block_id = target.block_id })
		rex.log("warn", "probe_jump: focus_block " .. tostring(r and "ok") .. " " .. tostring(e))
		local ok, err = pcall(rex.client.queue, "session.select", { session_id = sid, window_id = target.window_id })
		rex.log("warn", "probe_jump: queue session.select " .. tostring(ok) .. " " .. tostring(err))
		return "ok"
	end,
})
