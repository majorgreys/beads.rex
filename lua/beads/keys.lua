-- From a key event to a command: the key's name, the box that is open or else the context with the focus, then what
-- is common to all. Also the guard against held keys and what Esc steps out of. The commands are app.keymap's.

local M = {}

-- Longer than a key takes to start repeating. Rex sends a repeat like any other press (as in things.rex).
local REPEAT_SECONDS = 0.4

-- A typed character as itself, anything else by the key's name. Rex 1.1.0-preview.4 sends `?` where older servers
-- send `shift+/`.
function M.normalise(ev)
	local key, text = ev.key or "", ev.text
	local chord = key:find("ctrl+", 1, true) or key:find("alt+", 1, true) or key:find("cmd+", 1, true)
	if not chord and text and text ~= "" and text ~= " " and not text:find("%c") then
		return text
	end
	if key == "shift+/" then
		return "?"
	end
	local letter = key:match("^shift%+(%a)$")
	return letter and letter:upper() or key
end

-- One step out: the box, a followed relation, the detail, the search, and then the popup. A docked pane stays.
function M.escape(app)
	if app:overlay() then
		app:close_overlay()
	elseif app:has_back() then
		app:back()
	elseif app:focus() == "detail" then
		app:leave_detail()
	elseif app:query() ~= "" then
		app:clear_search()
	elseif app:in_popup() then
		app:close_block()
	end
end

-- Whether this press is a held key that must not act again. `box` is the box that is open, or false. A key that
-- opened a box, closed one or put another in its place is not the next one's to take: a held n would type into the
-- title of the form it asked for. In a box, a key that was pressed there repeats, so that a double letter can be
-- typed; a held Enter never does.
local function held(app, key, box)
	local now, last = rex.time.monotonic(), app.last_press
	local again = last ~= nil and last.key == key and now - last.at < REPEAT_SECONDS
	if not again then
		app.last_press = { key = key, at = now, box = box }
		return false
	end
	last.at = now
	if box ~= last.box then
		return true
	elseif box and key ~= "enter" then
		return false
	end
	return key == "enter" or app.keymap:once(key)
end

local function run(app, key, ev)
	if app:overlay() then
		app:overlay_key(ev)
		return true
	end
	local km = app.keymap
	local command = km:lookup(app:focus(), key) or km:lookup("issue", key) or km:lookup("any", key)
	if not command then
		return false
	elseif command.valid and not command.valid(app) then
		-- A key that is about an issue says why it does nothing, as when nothing is selected.
		local why = km:why_not(command, app)
		if why then
			app:say(why)
		end
		return false
	end
	command.run(app)
	return true
end

-- Whether the viewer took the key.
function M.dispatch(app, ev)
	local key = M.normalise(ev)
	if held(app, key, app:overlay() or false) then
		return true
	end
	local handled = run(app, key, ev)
	-- A slow command: the repeats that waited for it come right after.
	app.last_press.at = rex.time.monotonic()
	return handled
end

return M
