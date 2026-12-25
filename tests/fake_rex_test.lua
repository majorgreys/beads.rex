-- The fake that every other test stands on.
package.path = "lua/?.lua;tests/?.lua;" .. package.path
local F = require("fake_rex")
F.install()

local function eq(got, want, what)
	assert(got == want, (what or "") .. ": got " .. tostring(got) .. ", want " .. tostring(want))
end

local bold, red = rex.tui.style({ bold = true }), rex.tui.style({ fg = 1 })

-- grid
local grid = F.grid(10, 3)
eq(grid.width .. "x" .. grid.height, "10x3")
eq(grid:print(1, 1, "ab ", bold("cd"), 7), 7, "the next column")
eq(grid:print(9, 2, "long"), 13, "unclipped column, clipped text")
eq(grid:print(1, 4, "off"), 1)
grid:print(1, 3, { "日", { red("本") } })
eq(F.dump(grid), "ab cd7\n        lo\n日本")
eq(table.concat(F.styles(grid, 4, 1), ","), "bold")
eq(#F.styles(grid, 1, 1), 0)
eq(table.concat(F.styles(grid, 4, 3), ","), "fg:1", "both cells of a wide character")
grid:print(2, 3, "x")
eq(F.dump(grid):match("[^\n]*$"), " x本", "half a wide character is blanked")
grid:row(1):apply(rex.tui.style({ reverse = true }))
eq(table.concat(F.styles(grid, 4, 1), ","), "bold,reverse")
eq(table.concat(F.styles(grid, 10, 1), ","), "reverse")
local both = red(bold("x"))
assert(both.look.bold == "bold" and both.look.fg == "fg:1", "a span keeps both styles")

-- a cell has one of each colour, link and underline: the upper style wins
local first = rex.tui.style({ fg = 4, bg = 2, link = "a", underline = true })
local second = rex.tui.style({ fg = 1, bg = 3, link = "b", underline = "curly" })
local wins = "bg:3,fg:1,link:b,underline:curly"
for what, span in pairs({ over = second:over(first)("x"), nested = second(first("x")) }) do
	local cell = F.grid(1, 1)
	cell:print(1, 1, span)
	eq(table.concat(F.styles(cell, 1, 1), ","), wins, what)
end
local cell = F.grid(1, 1)
cell:print(1, 1, first("x"))
cell:apply(second)
eq(table.concat(F.styles(cell, 1, 1), ","), wins, "apply")

-- cuts
grid = F.grid(10, 4)
local header, rest = grid:cut_top(1)
local body, footer = rest:cut_bottom(1)
local left, right = body:cut_left(4)
header:print_right(1, "end")
left:print(1, 1, "leftover")
right:print(1, 2, "r")
footer:print(1, 1, "f")
eq(F.dump(grid), "       end\nleft\n    r\nf")
local kept, edge = grid:cut_right(3)
eq(kept.width .. " " .. edge.width .. " " .. grid:cut_top(99).height, "7 3 4")

-- hints
grid = F.grid(20, 2)
local _, bottom = grid:cut_bottom(1)
local hints = bottom:hints({
	{ key = "q", label = "quit", priority = 1 },
	{ key = "j", label = "down", priority = 3 },
	{ key = "r", label = "reload", priority = 2 },
})
eq(F.dump(grid), "\nj down · r reload", "the lowest priority is dropped")
eq(hints:at(1, 2), "j")
eq(hints:at(10, 2), "r")
eq(hints:at(8, 2), nil)
eq(hints:at(1, 1), nil)

-- clock and timers
local ran = {}
rex.after(2, function()
	ran[#ran + 1] = "after"
	rex.after(0, function()
		ran[#ran + 1] = "next"
	end)
end)
local every = rex.every(1, function()
	ran[#ran + 1] = "every"
end)
F.fire()
eq(#ran, 0)
F.advance(5)
F.fire()
eq(table.concat(ran, " "), "every after")
F.fire()
eq(table.concat(ran, " "), "every after next")
every:cancel()
F.advance(5)
F.fire()
eq(#ran, 3)
eq(every.active(), false)
eq(rex.time.monotonic(), 10)
F.clock(3)
eq(rex.time.monotonic(), 3)

-- json
local value = rex.json.decode('{"a":[1,null,-2.5e1,true,false],"b":"x\\n\\"\\u00e9\\ud83d\\ude00","c":null,"d":{}}')
eq(table.concat({ value.a[1], value.a[2], tostring(value.a[3]), tostring(value.a[4]) }, " "), "1 -25 true false")
eq(value.b, 'x\n"é\240\159\152\128')
eq(value.c, nil)
eq(next(value.d), nil)
eq(rex.json.encode({ b = { 1, 2 }, a = 'q"\n', c = {} }), '{"a":"q\\"\\u000a","b":[1,2],"c":{}}')
for _, bad in ipairs({ "", "{", "[1,]", '{"a" 1}', '"open', "1 2", "nope" }) do
	local result, err = rex.json.decode(bad)
	assert(result == nil and type(err) == "string", "accepted " .. bad)
end

-- exec
F.exec.script = function(argv)
	if argv[1] == "missing" then
		return nil, "not found"
	end
	return { code = 3, stdout = "out", stderr = "err" }
end
local h = rex.exec.start({ "bd" }, { cwd = "/x" })
eq(h:running(), true)
local result = h:wait()
eq(result.stdout .. result.stderr .. result.code .. tostring(result.ok), "outerr3false")
eq(F.exec.calls[1].opts.cwd, "/x")
local seen = ""
h = rex.exec.start({ "bd" }, {
	stdin = true,
	stdout = function(piece)
		seen = seen .. piece
	end,
})
h:write("a\n")
eq(h:wait().stdout, "")
eq(seen .. h.input, "outa\n")
h:close_stdin()
eq(tostring(h:write("b\n")), "nil", "write after close_stdin")
eq(tostring(rex.exec.start({ "bd" }):write("a\n")), "nil", "write without stdin = true")
h = rex.exec.start({ "bd" })
h:kill()
eq(h:running(), false, "running after kill")
result = h:wait()
eq(result.code .. " " .. result.signal, "-1 SIGTERM")
local none, err = rex.exec.start({ "missing" })
eq(tostring(none) .. " " .. err, "nil not found")

-- a signal or a timeout is not success
local function ending(result)
	F.exec.script = function()
		return result
	end
	local done = rex.exec.start({ "bd" }):wait()
	return done.code .. " " .. tostring(done.ok)
end
eq(ending({}), "0 true")
eq(ending({ signal = "SIGTERM" }), "-1 false", "signalled")
eq(ending({ timed_out = true }), "-1 false", "timed out")
eq(ending({ code = 143 }), "143 false", "a trap's own exit code")
eq(ending({ code = 0, timed_out = true }), "0 false")

-- a live process holds up the queue of the callback that waits on it, and no other
F.install()
F.exec.script = function()
	return { live = true }
end
local log, block = {}, F.block("b1")
local function note(what)
	log[#log + 1] = what
end
rex.after(0, function()
	local handle = rex.exec.start({ "helper" }, { stdin = true, stdout = note })
	note("waited " .. handle:wait().code)
end)
rex.after(0, function()
	note("plugin timer")
end)
block:after(0, function(self)
	note("block timer " .. self.id)
end)
F.fire()
local call = F.exec.calls[1]
call.out("piece")
eq(table.concat(log, ", "), "block timer b1, piece")
eq(call.handle:running(), true)
F.fire()
eq(#log, 2, "the plugin's queue waits")
call.exit({ code = 7 })
eq(call.handle:running(), false)
eq(#log, 2, "the callback goes on at the next fire")
F.fire()
eq(table.concat(log, ", ", 3), "waited 7, plugin timer")
-- kill ends it, unless it is stubborn
rex.after(0, function()
	note("killed " .. rex.exec.start({ "helper" }):wait().signal)
end)
F.fire()
F.exec.calls[2].handle:kill()
F.fire()
eq(log[#log], "killed SIGTERM")
F.exec.script = function()
	return { live = true, stubborn = true }
end
h = rex.exec.start({ "helper" })
h:kill()
eq(h:running(), true, "stubborn")
h:kill("SIGKILL")
eq(h:running(), false, "stubborn, SIGKILL")
-- wait(seconds) gives up; a process left running by its callback is stopped
F.exec.script = function()
	return { live = true, unkillable = true }
end
rex.after(0, function()
	local handle = rex.exec.start({ "helper" })
	handle:kill("SIGKILL")
	local done, why = handle:wait(2)
	note("gave up " .. tostring(done) .. " " .. why .. " " .. tostring(handle:running()))
end)
F.fire()
F.advance(1)
F.fire()
eq(log[#log], "killed SIGTERM", "still waiting")
F.advance(1)
F.fire()
eq(log[#log], "gave up nil timeout true")
call = F.exec.calls[#F.exec.calls]
eq(tostring(call.stopped) .. " " .. tostring(call.handle:running()), "true false", "stopped with its callback")
-- a closed block's timers do not run
block.closed = true
block:after(0, function()
	note("closed block")
end)
F.fire()
eq(log[#log], "gave up nil timeout true")

-- folders and the log
F.fs.real["/link"] = "/real"
F.fs.real["/gone"] = false
eq(rex.fs.realpath("/link"), "/real")
eq(rex.fs.realpath("/as/it/is"), "/as/it/is")
eq(rex.fs.realpath("/gone"), nil)
rex.log("warn", "careful")
eq(F.logs[1], "warn: careful")

-- a text field: typing, the cursor, a paste, and how it is drawn
local field = rex.tui.field({ text = "ab" })
eq(field:key({ key = "c", text = "c" }), true)
eq(field:key({ key = "left" }), true)
field:insert("日")
eq(field.text, "ab日c")
eq(field:key({ key = "backspace" }), true)
eq(field:key({ key = "ctrl+a" }), true)
eq(field:key({ key = "delete" }), true)
eq(field.text, "bc")
eq(field:key({ key = "f5" }), false, "a key that is not the field's")
eq(field:key({ key = "ctrl+x", text = "x" }), false)
local row = F.grid(6, 1)
row:field(field)
eq(F.dump(row), "bc")
eq(table.concat(F.styles(row, 1, 1), ","), "reverse", "the cursor is on the first character")
field.text = "a long line"
row = F.grid(6, 1)
row:field(field)
eq(F.dump(row), " line", "the end, where the cursor is")
eq(table.concat(F.styles(row, 6, 1), ","), "reverse")
eq(field:key({ key = "space", text = " " }), true)
eq(field.text, "a long line ")

-- Widths as Rex Server 1.1.0-preview.4 gave them (docs/verified.md, "What the events look like"): a cluster is one thing.
eq(rex.text.width("abc"), 3)
eq(rex.text.width("木の扉"), 6)
eq(rex.text.width("\240\159\154\170"), 2, "an emoji")
eq(rex.text.width("e\204\129"), 1, "a letter and a combining accent")
eq(rex.text.width("\226\152\130\239\184\143"), 2, "U+2602 with U+FE0F")
eq(
	rex.text.width("\240\159\145\168\226\128\141\240\159\145\169\226\128\141\240\159\145\167"),
	2,
	"a family joined with ZWJ"
)
eq(rex.text.truncate("cafe\204\129 \240\159\154\170x", 6), "cafe\204\129 ", "no half of an emoji, and the accent stays")
row = F.grid(8, 1)
eq(row:print(1, 1, "e\204\129\240\159\154\170|"), 5, "the column after an accent and an emoji")
eq(F.dump(row), "e\204\129\240\159\154\170|")

-- install starts over
F.install()
eq(rex.time.monotonic(), 0)
eq(#F.exec.calls, 0)
eq(rex.fs.realpath("/link"), "/link")
eq(#F.logs, 0)

print("fake rex ok")
