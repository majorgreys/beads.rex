#!/bin/sh
# The live smoke test: the viewer on a real Rex server with a real bd, on a throwaway project. Run by hand, from
# a machine with docker, against a Linux container that has Rex Server 1.1.0-preview.4 or newer, python3 and a
# stock bd in it:
#
#   SMOKE_CONTAINER=NAME SMOKE_BD=/path/in/the/container/to/bd sh tests/smoke.sh [--keep]
#   SMOKE_CONTAINER=NAME sh tests/smoke.sh cleanup        after --keep, or after a run that was cut short
#
# It makes a beads project with five issues here (the container may have no git, which `bd init` needs), copies it,
# this checkout's lua folder, install.sh and this file to /tmp/beads-smoke in the container, and runs itself there
# (`smoke.sh inside`). Inside, HOME is /tmp/beads-smoke/home, so the Rex server it starts is a second one, on a
# Unix socket of its own, with a config, a state and a log of its own: the container's own server, its init.lua
# and its sessions are not touched. Afterwards that server is stopped and /tmp/beads-smoke removed, unless --keep.
#
#   SMOKE_CONTAINER   the container; it has no default
#   SMOKE_BD          the stock bd in the container, as an absolute path; it has no default
#   SMOKE_HOST_BD     a stock bd 1.4 on this machine, to make the project with (bd)
set -eu

C=${SMOKE_CONTAINER:-}
T=/tmp/beads-smoke
BD=${SMOKE_BD:-}

need() { # VALUE NAME WHAT
	[ -n "$1" ] || {
		echo "smoke: set $2 to $3" >&2
		exit 2
	}
}

# --- on the host ---

host() {
	need "$C" SMOKE_CONTAINER "the container that the test runs in"
	need "$BD" SMOKE_BD "the path of a stock bd in that container"
	keep=
	[ "${1:-}" = --keep ] && keep=yes
	here=$(cd "$(dirname "$0")/.." && pwd)
	host_bd=${SMOKE_HOST_BD:-bd}
	work=$(mktemp -d)
	trap 'rm -rf "$work"' EXIT
	docker exec "$C" test ! -e "$T" || {
		echo "smoke: $T is there in $C already. Remove it with: sh tests/smoke.sh cleanup" >&2
		exit 1
	}

	mkdir -p "$work/home" "$work/beads-smoke/proj" "$work/beads-smoke/src/tests"
	cd "$work/beads-smoke/proj"
	git init --quiet .
	bd() {
		env -i HOME="$work/home" PATH=/usr/bin:/bin USER=smoke LANG=en_US.UTF-8 BD_NON_INTERACTIVE=1 DO_NOT_TRACK=1 \
			"$host_bd" "$@"
	}
	id() { sed -n 's/.*"id": *"\([^"]*\)".*/\1/p' | head -n 1; }
	bd init --non-interactive -p smoke --stealth --skip-agents --skip-hooks >/dev/null 2>&1
	epic=$(bd create "Garden shed rebuild" -t epic -p 1 --json | id)
	slab=$(bd create "Pour the slab" -t task -p 2 --parent "$epic" -l concrete --json | id)
	walls=$(bd create "Frame the walls" -t task -p 2 --parent "$epic" -l timber,framing \
		-d "Stud walls at 600 centres." --design "Two top plates." --acceptance "The walls stand plumb." \
		--notes "The timber is on order." --json | id)
	bd dep add "$walls" "$slab" --json >/dev/null
	bd comments add "$walls" "The yard delivers on Friday." --json >/dev/null
	# Two cells a character, an emoji, and a combining accent: the columns after them must still line up.
	door=$(bd create "Door 木の扉 sticks when wet" -t bug -p 1 --json | id)
	hinges=$(bd create "$(printf 'Cafe\314\201 hinges 🚪')" -t chore -p 3 --json | id)
	printf '%s\n' "epic=$epic" "slab=$slab" "walls=$walls" "door=$door" "hinges=$hinges" >../ids
	rm -rf .git
	cd "$here"
	cp -R "$here/lua" "$here/install.sh" "$work/beads-smoke/src/"
	cp "$here/tests/smoke.sh" "$work/beads-smoke/src/tests/"
	# Through tar, so that the files belong to the container's user.
	COPYFILE_DISABLE=1 tar --no-xattrs -C "$work" -cf - beads-smoke | docker exec -i "$C" tar -C /tmp -xf -

	code=0
	docker exec -e SMOKE_BD="$BD" "$C" sh "$T/src/tests/smoke.sh" inside || code=$?
	if [ -n "$keep" ]; then
		echo "smoke: kept. In the container: export HOME=$T/home; rex --autostart=false ls"
	else
		cleanup
	fi
	exit "$code"
}

cleanup() {
	need "$C" SMOKE_CONTAINER "the container that the test ran in"
	docker exec "$C" sh -c "
		[ -d $T/home ] && HOME=$T/home rex --autostart=false server stop >/dev/null 2>&1
		sleep 1
		rm -rf $T"
	echo "smoke: the second server is stopped and $T is gone"
}

# --- in the container ---

failures=0
R="rex --autostart=false"

ok() { echo "ok    $1"; }
fail() {
	echo "FAIL  $1"
	failures=$((failures + 1))
}
note() { echo "      $1"; }
ms() { date +%s%3N; }
screen() { $R capture -b "$B" --trim 2>&1; }
key() { $R send-key -b "$B" "$@" >/dev/null; }
call() { $R block call -b "$B" "$@"; }

# until TEXT SECONDS: waits for the screen to show TEXT, and leaves the milliseconds it took in $took.
until_shows() {
	from=$(ms)
	while :; do
		shown=$(screen)
		took=$(($(ms) - from))
		case $shown in
		*"$1"*) return 0 ;;
		esac
		[ "$took" -lt $(($2 * 1000)) ] || return 1
		sleep 0.1
	done
}

# shows WHAT TEXT [SECONDS]
shows() {
	if until_shows "$2" "${3:-10}"; then
		ok "$1 (${took} ms)"
	else
		fail "$1: no \"$2\" after ${3:-10} s"
		screen | sed 's/^/      | /'
	fi
}

# Types a line into the box that is open, a key a character.
type_text() {
	rest=$1
	while [ -n "$rest" ]; do
		char=${rest%"${rest#?}"}
		rest=${rest#?}
		# send-key takes a bare capital for the key without shift.
		case $char in
		" ") char=space ;;
		[A-Z]) char=shift+$(printf %s "$char" | tr '[:upper:]' '[:lower:]') ;;
		esac
		key "$char"
	done
}

# field ID NAME: a field of an issue as bd has it, asked without the viewer.
field() {
	(cd "$T/proj" && "$SMOKE_BD" --readonly show "$1" --json 2>/dev/null) |
		python3 -c 'import json, sys; print(json.load(sys.stdin)[0].get(sys.argv[1], ""))' "$2"
}

is() { # WHAT GOT WANT
	if [ "$2" = "$3" ]; then ok "$1"; else fail "$1: got \"$2\", want \"$3\""; fi
}

# cells.py reads the screen as cells: a wide character or an emoji is two, a combining mark none.
#   divider      the cell column of the pane's divider on each row that has one: one number when they line up
#   place TEXT   the cell of the first character of TEXT, as "x y" counted from 0
#   widest       the cells of the longest row
write_cells() {
	cat >"$T/cells.py" <<-'EOF'
		import sys, unicodedata
		def width(ch):
		    if unicodedata.combining(ch) or unicodedata.category(ch) in ("Mn", "Me", "Cf"):
		        return 0
		    return 2 if unicodedata.east_asian_width(ch) in ("W", "F") else 1
		def cells(text):
		    return sum(width(ch) for ch in text)
		lines = [line.rstrip("\n") for line in sys.stdin]
		if sys.argv[1] == "divider":
		    print(" ".join(str(c) for c in sorted({cells(l.split("│")[0]) for l in lines if "│" in l})))
		elif sys.argv[1] == "place":
		    for y, line in enumerate(lines):
		        at = line.find(sys.argv[2])
		        if at >= 0:
		            print(cells(line[:at]), y)
		            break
		elif sys.argv[1] == "widest":
		    print(max([cells(l) for l in lines] or [0]))
	EOF
}
cells() { screen | python3 "$T/cells.py" "$@"; }

# event TYPE PAYLOAD: an input event as a client sends it. Its cells count from 0, and Lua's from 1.
event() {
	$R api call block.event "{\"session_id\":\"$S\",\"block_id\":\"$B\",\"event\":{\"type\":\"$1\",\"payload\":$2}}" >/dev/null
}

# tap TEXT: a left press on the first character of TEXT, once the screen shows it.
tap() {
	until_shows "$1" 3 || {
		fail "nothing to tap: no \"$1\" on the screen"
		return
	}
	at=$(printf '%s\n' "$shown" | python3 "$T/cells.py" place "$1")
	event mouse "{\"action\":\"press\",\"button\":\"left\",\"mods\":\"\",\"x\":${at% *},\"y\":${at#* }}"
}

resize() { call resize "{\"columns\":$1,\"rows\":$2}" >/dev/null; }

# fits COLUMNS ROWS TEXT: at that size the screen shows TEXT and no row is longer than the block.
fits() {
	resize "$1" "$2"
	sleep 0.3
	if until_shows "$3" 3 && [ "$(cells widest)" -le "$1" ]; then
		ok "$1 x $2: \"$3\" is there, and no row is longer than $1 cells"
	else
		fail "$1 x $2: no \"$3\", or a row of $(cells widest) cells"
	fi
}

# Ten calls of a method that asks bd nothing, each timed from outside: the slowest, in milliseconds, in $slowest.
ten_calls() {
	slowest=0
	all=
	n=0
	while [ $n -lt 10 ]; do
		n=$((n + 1))
		from=$(ms)
		call select "{\"id\":\"$epic\"}" >/dev/null 2>&1 || fail "select failed during: $1"
		one=$(($(ms) - from))
		all="$all $one"
		[ "$one" -le "$slowest" ] || slowest=$one
	done
	note "$1: ten calls of select took$all ms"
}

start_server() {
	# TMPDIR, so that the helper keeps its folders in here too.
	mkdir -p "$T/tmp"
	BEADS_ACTOR=smoke TMPDIR=$T/tmp nohup rex server run >>"$T/server.log" 2>&1 &
	n=0
	until $R server status >/dev/null 2>&1; do
		n=$((n + 1))
		[ $n -lt 50 ] || {
			fail "the second server did not start"
			cat "$T/server.log"
			exit 1
		}
		sleep 0.1
	done
}

has_key() { $R keymap 2>/dev/null | grep -q -e "$1"; }

# A plugin that no longer loads: the lines of install.sh catch the error, so the user's own config, before and
# after them, still loads, at a reload and at a fresh start of the server.
load_error() {
	echo "== a load error in the plugin"
	init=$HOME/.config/rex/init.lua
	echo 'rex.bind("alt+cmd+j", "clear") -- a line of the user, after the block' >>"$init"
	cp "$T/src/lua/beads/settings.lua" "$T/settings.lua.good"
	echo 'this is not lua' >>"$T/src/lua/beads/settings.lua"
	code=0
	$R config check "$init" >"$T/check.out" 2>&1 || code=$?
	note "rex config check: exit $code; $(grep -E '^(bindings|plugins):' "$T/check.out" | tr '\n' ' ')"
	grep -i -E '^ *(error|warning)' "$T/check.out" | cut -c1-200 | sed 's/^/      | /'
	if [ "$code" = 0 ]; then
		ok "rex config check passes: the error stays inside the installer's lines"
	else
		fail "rex config check fails on the plugin's error"
	fi
	code=0
	sh "$T/src/install.sh" --uninstall >/dev/null 2>&1
	cat "$T/init.lua.user" >"$init"
	sh "$T/src/install.sh" --from "$T/src" >"$T/install3.out" 2>&1 || code=$?
	if [ "$code" = 1 ] && grep -q 'does not list the plugin' "$T/install3.out" && cmp -s "$init" "$T/init.lua.user"; then
		ok "install.sh refuses a plugin that does not load and leaves init.lua as it was"
	else
		fail "install.sh with a plugin that does not load: exit $code"
		cat "$T/install3.out"
	fi
	# As if the error came with a later update: the lines are there, and the plugin no longer loads.
	cp "$T/settings.lua.good" "$T/src/lua/beads/settings.lua"
	sh "$T/src/install.sh" --from "$T/src" >/dev/null 2>&1 || fail "install.sh --from, again"
	echo 'rex.bind("alt+cmd+j", "clear") -- a line of the user, after the block' >>"$init"
	echo 'this is not lua' >>"$T/src/lua/beads/settings.lua"

	$R config reload >"$T/reload2.out" 2>&1 || note "rex config reload: $(head -n 1 "$T/reload2.out")"
	sleep 1
	if has_key 'alt+cmd+k' && has_key 'alt+cmd+j'; then
		ok "after a reload the user's keys are bound, the one before the lines and the one after"
	else
		fail "after a reload a key of the user is missing"
		$R keymap | grep 'alt+cmd'
	fi

	$R server stop >/dev/null 2>&1 || fail "rex server stop"
	n=0
	while $R server status >/dev/null 2>&1 && [ $n -lt 50 ]; do
		n=$((n + 1))
		sleep 0.1
	done
	seen=$(wc -l <"$T/server.log")
	start_server
	sleep 1
	tail -n "+$((seen + 1))" "$T/server.log" >"$T/server.fresh.log"
	if has_key 'alt+cmd+k' && has_key 'alt+cmd+j'; then
		ok "after a fresh start of the server the user's keys are bound, before and after the lines"
	else
		fail "after a fresh start a key of the user is missing"
		$R keymap | grep 'alt+cmd'
	fi
	if has_key 'alt+cmd+b'; then
		fail "the viewer's key is bound though the plugin did not load"
	else
		ok "the viewer's key is not bound, and no plugin runs: $($R server status | grep -c 'plugin: yt.lotus.beads') in rex server status"
	fi
	if grep -q 'beads.rex did not load' "$T/server.fresh.log"; then
		ok "the log of the fresh server says why:"
		grep 'beads.rex did not load' "$T/server.fresh.log" | head -n 1 | cut -c1-260 | sed 's/^/      | /'
	else
		fail "the server's log does not say that the plugin did not load"
		tail -n 20 "$T/server.fresh.log"
	fi

	cp "$T/settings.lua.good" "$T/src/lua/beads/settings.lua"
	$R config reload >/dev/null 2>&1 || fail "rex config reload, mended"
	sleep 1
	if has_key 'alt+cmd+b' && $R server status | grep -q 'plugin: yt.lotus.beads: running'; then
		ok "mended, a reload brings the plugin and its key back"
	else
		fail "mended, the plugin did not come back"
	fi
}

inside() {
	need "$BD" SMOKE_BD "the path of a stock bd"
	export HOME=$T/home
	# No usage metrics from a test: bd and the server that runs it both read this.
	export DO_NOT_TRACK=1
	# shellcheck disable=SC1091 # written by the half that ran on the host
	. "$T/ids"
	cd "$T"
	write_cells

	echo "== setup"
	mkdir -p "$HOME/bin" "$HOME/.config/rex"
	ln -s "$SMOKE_BD" "$HOME/bin/bd"
	# Rex asks a login shell for the PATH that programs are looked for on.
	# shellcheck disable=SC2016 # for the login shell to expand
	echo 'PATH=$HOME/bin:$PATH' >"$HOME/.profile"
	PATH=$HOME/bin:$PATH
	printf '%s\n' '-- a line of the user' 'rex.bind("alt+cmd+k", "clear")' >"$HOME/.config/rex/init.lua"
	cp "$HOME/.config/rex/init.lua" "$T/init.lua.user"
	start_server
	note "$($R server status | grep -E '^(endpoint|version):' | tr '\n' ' ')"
	note "$(bd version)"

	echo "== install from the checkout, then rex config reload"
	if sh "$T/src/install.sh" --from "$T/src" >"$T/install.out" 2>&1; then
		ok "install.sh --from, with the bd of the login PATH"
	else
		fail "install.sh --from"
	fi
	sed 's/^/      /' "$T/install.out"
	$R config reload >"$T/reload.out" 2>&1 || fail "rex config reload: $(cat "$T/reload.out")"
	sleep 1
	if $R server status | grep -q 'plugin: yt.lotus.beads: running'; then
		ok "the server runs the plugin yt.lotus.beads"
	else
		fail "the server does not run the plugin"
		$R server status
	fi

	echo "== first load"
	S=$(cd "$T/proj" && $R new smoke --json | grep -o 'session:[0-9a-f-]*' | head -n 1)
	$R events -s "$S" --json >"$T/events.log" 2>&1 &
	events=$!
	from=$(ms)
	B=$($R block new -s "$S" --json yt.lotus.beads.app "{\"dir\":\"$T/proj\"}" | grep -o 'block:[0-9a-f-]*' | tail -n 1)
	echo "$S" >"$T/session"
	echo "$B" >"$T/block"
	resize 104 24
	if until_shows "Frame the walls" 20; then
		ok "the five issues are on the screen $(($(ms) - from)) ms after rex block new"
	else
		fail "first load: no issues after 20 s"
	fi
	screen
	for title in "Garden shed re" "Pour the slab" "Frame the walls" "Door 木の扉 sticks when" "$(printf 'Cafe\314\201 hinges 🚪')"; do
		case $shown in *"$title"*) ;; *) fail "the list lacks: $title" ;; esac
	done
	shows "the header counts the project" "5 open" 5
	columns=$(cells divider)
	case $columns in
	*" "* | "") fail "the pane's divider is not in one cell column on every row: $columns" ;;
	*) ok "wide characters, an emoji and a combining accent keep the columns: the divider is in cell $columns on every row" ;;
	esac

	echo "== move"
	# Focus lists Ready (door, slab, hinges), then the heading of Blocked and the walls, then the epic's. A
	# heading takes a row of its own, so from the hinges to the walls is two. Each check is on what only the
	# detail pane has.
	call select "{\"id\":\"$slab\"}" >/dev/null
	shows "select puts the slab in the detail pane" "labels: concrete" 5
	key j
	shows "j: the detail pane shows the next row" "open · chore · P3" 3
	key j j
	shows "j past the heading: it shows the walls, and their acceptance from the list" "The walls stand plumb." 3
	key k k
	shows "k back past the heading" "open · chore · P3" 3
	key j j

	echo "== the detail, and the comment that only bd show has"
	key enter
	shows "enter gives the detail the keys: its footer has follow" "↩ follow" 3
	shows "the description" "Stud walls at 600 centres." 3
	shows "the design" "Two top plates." 3
	# The comment comes with bd show, a moment after the detail opens, and the detail grows by it.
	n=0
	until until_shows "The yard delivers on Friday." 1 || [ $n -ge 10 ]; do
		n=$((n + 1))
		key ctrl+d
	done
	shows "ctrl+d scrolls to the comment, which came with bd show" "The yard delivers on Friday." 1
	screen
	key backspace
	key esc

	echo "== claim"
	call select "{\"id\":\"$slab\"}" >/dev/null
	key a
	shows "a: the footer says claimed" "claimed $slab" 10
	is "bd has it in progress" "$(field "$slab" status)" in_progress
	is "bd has the actor as its assignee" "$(field "$slab" assignee)" smoke
	shows "the row has the mark of work in progress" "◐ $slab" 3

	echo "== close with a reason, typed into the prompt"
	call select "{\"id\":\"$hinges\"}" >/dev/null
	key x
	shows "x opens the prompt" "Close $hinges" 3
	# Typed with a slip, and mended with the arrow keys and backspace: what rex.tui.field makes of the keys.
	type_text "Bought twoo of them"
	key left left left left left left left left backspace
	key end
	shows "the field has the mended text" "Bought two of them" 3
	key enter
	shows "the footer says closed" "closed $hinges" 10
	is "bd has it closed" "$(field "$hinges" status)" closed
	is "bd has the reason as typed" "$(field "$hinges" close_reason)" "Bought two of them"

	echo "== create, through the form"
	key n
	shows "n opens the form" "New issue" 3
	type_text "Hang the door"
	key tab
	key right
	key tab
	key left
	screen
	# The form lies over the divider between the panes: frame:fill cleared the cells under it.
	if $R capture -b "$B" --trim | python3 -c '
import sys
rows = [line for line in sys.stdin.read().split("\n") if line.startswith(" │ ")]
sys.exit(0 if len(rows) == 5 and all(row[1] == row[57] == "│" and "│" not in row[2:57] for row in rows) else 1)'; then
		ok "the form's five rows have nothing of the list or the divider showing through (frame:fill)"
	else
		fail "something shows through the form"
	fi
	key enter
	if until_shows "created smoke-" 10; then
		new=$(printf '%s\n' "$shown" | grep -o 'created smoke-[a-z0-9.]*' | head -n 1)
		new=${new#created }
		ok "the footer says created $new (${took} ms)"
		is "bd has its title" "$(field "$new" title)" "Hang the door"
		is "bd has the type that right chose" "$(field "$new" issue_type)" bug
		is "bd has the priority that left chose" "$(field "$new" priority)" 1
	else
		fail "create: no \"created\" in the footer"
		screen
	fi
	shows "the new issue is in the list" "Hang the door" 10

	echo "== create and close as methods (rex block call)"
	call new '{"title":"Oil the lock","type":"chore","priority":3}' >/dev/null || fail "block call new"
	shows "it is in the list" "Oil the lock" 10
	oil=$(cd "$T/proj" && bd --readonly list --json --limit 0 | python3 -c '
import json, sys
print(next(i["id"] for i in json.load(sys.stdin) if i["title"] == "Oil the lock"))')
	is "bd has the type that the call named" "$(field "$oil" issue_type)" chore
	# A reason that a shell would act on: it reaches bd as one argument, and no file is made.
	reason="Done; touch $T/made-by-a-shell \$(touch $T/made-by-a-shell)"
	call close "{\"id\":\"$oil\",\"reason\":\"$reason\"}" >/dev/null || fail "block call close"
	shows "the footer says closed" "closed $oil" 10
	is "bd has the reason, a shell's characters and all" "$(field "$oil" close_reason)" "$reason"
	if [ -e "$T/made-by-a-shell" ]; then fail "a shell ran the reason"; else ok "no shell ran the reason"; fi
	if call select '{"id":"smoke-nope"}' >"$T/refused.out" 2>&1; then
		fail "select of an issue that is not there was not refused"
	else
		ok "select of an issue that is not there fails: $(grep -o 'smoke-nope[^(]*' "$T/refused.out" | head -n 1)"
	fi

	echo "== the wrote event"
	sleep 1
	kill "$events" 2>/dev/null || true
	grep -o '"wrote".*' "$T/events.log" | cut -c1-200 | sed 's/^/      | /'
	if grep '"wrote"' "$T/events.log" | grep '"command":"claim"' | grep -q '"ok":true'; then
		ok "the session heard wrote for the claim, with ok true"
	else
		fail "no wrote event for the claim"
		tail -n 5 "$T/events.log"
	fi

	echo "== help"
	key "shift+[Slash]"
	shows "? opens help" "any other key closes" 3
	# Its last line, which 24 rows do not reach.
	resize 104 70
	version=$(sed -n 's/^M.VERSION = "\([^"]*\)".*/\1/p' "$T/src/lua/beads/init.lua")
	shows "help names the three versions" "beads.rex $version   Rex 1.1.0-preview.4   bd 1.4.1" 3
	if screen | grep -q 'is older than'; then fail "help warns of an old Rex on the floor itself"; fi
	screen
	key esc
	resize 104 24

	echo "== search"
	key "[Slash]"
	type_text "door"
	shows "/ and four letters: the box has them" "door" 3
	sleep 0.3
	if screen | grep -q "Pour the slab"; then
		fail "the search did not narrow the list"
		screen
	else
		ok "the list has only what matches"
	fi
	key esc
	key esc
	shows "esc brings the list back" "Pour the slab" 3

	echo "== the mouse: a press on a row, on a hint of the footer, and the wheel"
	call select "{\"id\":\"$epic\"}" >/dev/null
	until_shows "Subtasks" 3 || fail "the epic is not in the detail pane"
	tap "Door 木"
	shows "a press on a row selects it: the detail has its whole title" "Door 木の扉 sticks when wet" 3
	tap "? help"
	shows "a press on the footer's help hint opens help" "any other key closes" 3
	key esc
	tap "/ search"
	type_text "slab"
	sleep 0.3
	if screen | grep -q "Hang the door"; then fail "a press on the search hint did not open the search"; else ok "a press on the search hint opens the search"; fi
	key esc
	key esc
	call select "{\"id\":\"$walls\"}" >/dev/null
	until_shows "Stud walls" 3 || fail "the walls are not in the detail pane"
	n=0
	while [ $n -lt 12 ]; do
		n=$((n + 1))
		event wheel '{"x":70,"y":10,"delta_x":0,"delta_y":1}'
	done
	shows "the wheel over the detail scrolls it to the comment" "The yard delivers on Friday." 5

	echo "== sizes"
	call select "{\"id\":\"$door\"}" >/dev/null
	fits 72 20 "help"
	screen
	fits 40 22 "help"
	screen
	fits 40 10 "help"
	for size in "20 5" "12 3" "5 2" "1 1" "2 40" "300 3"; do
		# shellcheck disable=SC2086 # two numbers
		resize $size
		sleep 0.3
		screen >/dev/null
	done
	note "12 x 3: $(resize 12 3 && sleep 0.3 && screen | head -n 3 | tr '\n' '|')"
	fits 104 24 "Door 木の扉 sticks when"
	if call select "{\"id\":\"$epic\"}" >/dev/null 2>&1; then
		ok "after 20x5, 12x3, 5x2, 1x1, 2x40 and 300x3 the block still answers"
	else
		fail "the block does not answer after the small sizes"
	fi
	ten_calls "idle"
	idle=$slowest

	echo "== hidden gates refresh independently of list bytes"
	target=$(cd "$T/proj" && "$SMOKE_BD" create --id smoke-gatecheck "Gate projection fixture" --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
	gate=$(cd "$T/proj" && "$SMOKE_BD" gate create --blocks "$target" --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
	call refresh >/dev/null
	shows "the blocked mark is shown for the gated fixture" "○ $target" 10
	(cd "$T/proj" && "$SMOKE_BD" --readonly list --limit 0 --json) >"$T/gate-before.json"
	(cd "$T/proj" && "$SMOKE_BD" gate resolve "$gate" --json) >/dev/null
	(cd "$T/proj" && "$SMOKE_BD" --readonly list --limit 0 --json) >"$T/gate-after.json"
	if cmp -s "$T/gate-before.json" "$T/gate-after.json"; then
		ok "the gate did not change the list bytes"
	else
		fail "the hidden gate changed the list bytes"
	fi
	call refresh >/dev/null
	shows "manual refresh replaces the gated fixture's status mark without a list change" "● $target" 10
	(cd "$T/proj" && "$SMOKE_BD" close "$target" --reason "Smoke fixture complete" --json) >/dev/null

	echo "== a bd that takes 3 s: the block answers while it waits"
	cat >"$HOME/bin/slowbd" <<-EOF
		#!/bin/sh
		echo "start \$(date +%s.%N) \$*" >>$T/slow.log
		sleep 3
		"$SMOKE_BD" "\$@"
		code=\$?
		echo "end \$(date +%s.%N)" >>$T/slow.log
		exit \$code
	EOF
	chmod +x "$HOME/bin/slowbd"
	sh "$T/src/install.sh" --uninstall >/dev/null 2>&1 || fail "install.sh --uninstall"
	if cmp -s "$HOME/.config/rex/init.lua" "$T/init.lua.user"; then
		ok "install.sh --uninstall left init.lua as the user had it"
	else
		fail "install.sh --uninstall left init.lua changed"
	fi
	sh "$T/src/install.sh" --from "$T/src" --bd "$HOME/bin/slowbd" >"$T/install2.out" 2>&1 ||
		fail "install.sh --bd: $(cat "$T/install2.out")"
	# The setting with ~, which settings.lua expands with rex.fs.home_dir.
	sed "s|bd = \"$HOME/|bd = \"~/|" "$HOME/.config/rex/init.lua" >"$T/init.lua.new"
	cat "$T/init.lua.new" >"$HOME/.config/rex/init.lua"
	note "$(grep 'setup(' "$HOME/.config/rex/init.lua")"
	before=$($R server status | sed -n 's/.*plugin: yt.lotus.beads: running (pid \([0-9]*\).*/\1/p')
	$R config reload >/dev/null 2>&1 || fail "rex config reload"
	sleep 2
	after=$($R server status | sed -n 's/.*plugin: yt.lotus.beads: running (pid \([0-9]*\).*/\1/p')
	if [ -n "$after" ] && [ "$before" != "$after" ]; then
		ok "a reload with another bd setting restarted the plugin (pid $before, then $after)"
	else
		note "the reload left the plugin running (pid $before): restarting it"
		$R api call server.plugin_restart '{"name":"yt.lotus.beads"}' >/dev/null || fail "server.plugin_restart"
	fi
	if until_shows "Hang the door" 90; then
		ok "the block came back after the restart and loaded through the slow bd, found by its ~ path (${took} ms)"
	else
		fail "the block did not load through the slow bd"
		screen
	fi
	# Wait for the helper to be idle, then start a refresh and call the block while bd sleeps.
	n=0
	while [ "$(grep -c '^start' "$T/slow.log")" != "$(grep -c '^end' "$T/slow.log")" ] && [ $n -lt 300 ]; do
		n=$((n + 1))
		sleep 0.1
	done
	starts=$(grep -c '^start' "$T/slow.log")
	call refresh >/dev/null || fail "block call refresh"
	n=0
	while [ "$(grep -c '^start' "$T/slow.log")" = "$starts" ] && [ $n -lt 50 ]; do
		n=$((n + 1))
		sleep 0.1
	done
	ten_calls "during the refresh"
	if [ "$(grep -c '^start' "$T/slow.log")" -gt "$(grep -c '^end' "$T/slow.log")" ]; then
		ok "bd was still asleep when the tenth call came back"
	else
		fail "no bd was in flight during the ten calls: they prove nothing"
	fi
	if [ "$slowest" -lt 200 ]; then
		ok "each call took under 200 ms while bd slept (the slowest $slowest ms; idle, the slowest was $idle ms)"
	else
		fail "a call took $slowest ms while bd slept"
	fi
	from=$(ms)
	key j
	if until_shows "$slab" 2 && [ "$(grep -c '^start' "$T/slow.log")" -gt "$(grep -c '^end' "$T/slow.log")" ]; then
		ok "a key moved the selection while bd slept: on the screen $(($(ms) - from)) ms after send-key"
	else
		fail "the key did not move the selection while bd slept"
	fi

	echo "== a claim, and the viewer closed at once: bd still gets it"
	# Every bd command takes 3 s here, so the claim waits behind the reads of a refresh when q closes the block.
	n=0
	while [ "$(grep -c '^start' "$T/slow.log")" != "$(grep -c '^end' "$T/slow.log")" ] && [ $n -lt 300 ]; do
		n=$((n + 1))
		sleep 0.1
	done
	is "the door is open and nobody's" "$(field "$door" status) $(field "$door" assignee)" "open "
	updates=$(grep -c '^start.* update ' "$T/slow.log" || true)
	call refresh >/dev/null || fail "block call refresh"
	call claim "{\"id\":\"$door\"}" >/dev/null || fail "block call claim"
	# Rex may reply "block not found" if the block closes before send-key's control reply. Verify closure below.
	key q || note "send-key returned after the close; checking the block"
	sleep 0.5
	if $R capture -b "$B" >/dev/null 2>&1; then fail "q did not close the viewer"; else ok "q closed the viewer"; fi
	if [ "$(grep -c '^start.* update ' "$T/slow.log" || true)" = "$updates" ]; then
		ok "the claim had not gone to bd when the viewer closed"
	else
		fail "the claim was with bd before the viewer closed: this proves nothing"
	fi
	n=0
	until [ "$(field "$door" status)" = in_progress ] || [ $n -ge 40 ]; do
		n=$((n + 1))
		sleep 1
	done
	is "bd has the claim all the same, after about $n s" "$(field "$door" status) $(field "$door" assignee)" "in_progress smoke"
	sleep 4
	if grep -q "after its viewer closed, bd update $door: exit 0" "$T/server.log"; then
		ok "the server's log says what bd made of it"
	else
		fail "the server's log does not name the claim that outlived its viewer"
		grep 'beads.rex' "$T/server.log" | tail -n 5
	fi
	# shellcheck disable=SC2009 # a container need not have pgrep, and pid 1 there may leave zombies
	if ps -eo stat,args | grep -v '^Z' | grep -q "[h]elper.sh"; then fail "a helper still runs with no viewer open"; else ok "the helper ended after it"; fi

	echo "== the server's log"
	if grep -i 'ignored unknown fields' "$T/server.log"; then
		fail "Rex ignored fields that the plugin gave it"
	else
		ok "no \"ignored unknown fields\" in the server's log"
	fi
	# The one refusal that was asked for, the select of smoke-nope, is two errors with the id of that request. Any
	# other method that failed counts.
	nope=$(grep 'err="smoke-nope is not in this list"' "$T/server.log" | grep -o 'request_id=[^ ]*' | head -n 1)
	[ "$(grep -c 'err="smoke-nope is not in this list"' "$T/server.log")" = 1 ] ||
		fail "the refused select is not in the server's log once"
	if grep -E ' (ERROR|WARN) |level=(ERROR|WARN)|panic' "$T/server.log" |
		grep -v -F -e "${nope:-request_id=none} "; then
		fail "the server's log has errors or warnings"
	else
		ok "no errors and no warnings in the server's log"
	fi

	load_error

	echo
	if [ "$failures" -gt 0 ]; then
		echo "smoke: $failures failed"
		exit 1
	fi
	echo "smoke: ok"
}

case ${1:-} in
inside) inside ;;
cleanup) cleanup ;;
*) host "$@" ;;
esac
