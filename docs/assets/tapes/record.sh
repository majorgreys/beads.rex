#!/bin/sh
# Records the README animation with Cap (https://cap.so, open source): the demo block, driven by tour.sh in a
# Rex window of its own, filmed by Cap's CLI, then put on a background with a shadow and exported.
#
#   sh docs/assets/tapes/record.sh            record, then render
#   sh docs/assets/tapes/record.sh render     render the last recording again
#
# Output: build/demo/beads-<appearance>.gif and .mp4. The Cap project stays in build/demo/beads-<appearance>.cap;
# open it in Cap to edit by hand.
#
# It opens a session named beads-demo, with a shell in an invented folder and the demo beside it, in a new window
# of the Rex app, and closes both at the end. Cap films that window only, also when another one covers it. The
# demo's project is invented and lives in the block's memory: nothing here reaches bd or a real project.
#
# Needs Cap (brew install --cask cap), Screen Recording permission for the terminal, and Accessibility permission
# for it to size the window (without it the window keeps the size Rex gives it).
#
#   APPEARANCE   dark or light (dark): Rex switches to it while it films, and back afterwards
#   CAP_CLI      Cap's CLI (/Applications/Cap.app/Contents/MacOS/cap-cli)
#   REX          the rex to run (rex)
#   SIZE         the window, in points (1200x760)
#
# The way it stages the window follows the clips of things.rex (https://github.com/nikbrunner/things.rex), and
# the use of Cap follows centipede.
set -eu

cd "$(dirname "$0")/../../.."
appearance=${APPEARANCE:-dark}
cap=${CAP_CLI:-/Applications/Cap.app/Contents/MacOS/cap-cli}
rex=${REX:-rex}
size=${SIZE:-1200x760}
label=beads-demo
work=$PWD/build/demo
project=$work/beads-$appearance.cap
max_seconds=120

fail() {
	echo "record: $*" >&2
	exit 1
}

json() { /usr/bin/python3 -I -c "import json,sys; d=json.load(sys.stdin); $1"; }

# The window of the app that shows the session, as Cap names it: "<tab> - <session>".
stage_window() {
	"$cap" record windows --json | json "
w=[w for w in d if w.get('bundleIdentifier')=='com.superlogical.rex' and w['name'].endswith(' - $label')]
print(w[0]['id'] if w else '')"
}

# Runs AppleScript lines on the window of the session, found by its title.
in_window() {
	osascript -e "tell application \"System Events\" to tell process \"Rex\"
		set w to first window whose name ends with \" - $label\"
		$1
	end tell" >/dev/null
}

session=
folder=
window_shown=
sidebar_hidden=
old_appearance=
recording=
cleanup() {
	[ -n "$recording" ] && "$cap" record stop --path "$project" >/dev/null 2>&1
	[ -n "$sidebar_hidden" ] && $rex -C "$app" "do" client.sidebar.toggle >/dev/null 2>&1
	[ -n "$old_appearance" ] &&
		$rex -C "$app" "do" client.setting.interface.appearance.scheme "value=$old_appearance" >/dev/null 2>&1
	[ -n "$window_shown" ] && { in_window 'click (first button of w whose subrole is "AXCloseButton")' 2>/dev/null ||
		echo "record: close the window of $label by hand" >&2; }
	[ -n "$session" ] && $rex kill "$session" >/dev/null 2>&1
	[ -n "$folder" ] && rm -rf "$(dirname "$folder")"
	return 0
}

record() {
	[ -x "$cap" ] || fail "Cap is not at $cap (brew install --cask cap)"
	$rex session ls --json | json "sys.exit(any(s.get('label')=='$label' for s in d['sessions']))" ||
		fail "a session $label is there already; kill it first"
	app=$($rex client ls --json | json "
c=[c['client_id'] for c in d['clients'] if c['principal']['transport']=='unix' and (c.get('info') or {}).get('kind')=='app']
print(c[0] if len(c)==1 else '')")
	[ -n "$app" ] || fail "found no Rex app on this Mac, or more than one"

	trap cleanup EXIT
	trap 'exit 130' INT TERM
	case $appearance in dark | light) ;; *) fail "APPEARANCE is dark or light" ;; esac
	now=$(defaults read com.superlogical.rex Workspace.appearance 2>/dev/null || echo system)
	if [ "$now" != "$appearance" ]; then
		$rex -C "$app" "do" client.setting.interface.appearance.scheme "value=$appearance" >/dev/null
		old_appearance=$now
	fi
	rm -rf "$project"
	mkdir -p "$work"
	# A short path, so that the window's title, which ends in the session's name, is not cut off.
	folder=$(mktemp -d /tmp/beads-demo.XXXXXX)/lighthouse
	mkdir "$folder"
	printf '# The lighthouse\n' >"$folder/README.md"

	# The session, with a shell that shows nothing of this machine but an invented folder.
	session=$($rex api call session.create "{\"label\":\"$label\"}" | json "print(d['session_id'])")
	shell="cd '$folder' && exec env -i HOME='$folder' PATH=/usr/bin:/bin TERM=xterm-256color PS1='lighthouse \$ ' /bin/sh -i"
	layout=$(printf '%s' "$shell" | /usr/bin/python3 -I -c 'import json,sys
print(json.dumps({"layout": {"block": {"flavor": "com.superlogical.terminal.shell", "options": {"command": ["/bin/sh", "-c", sys.stdin.read()]}}}}))')
	$rex api call -s "$session" session.new_window "$layout" >/dev/null

	# A new window of the app, in front, then the session in it.
	$rex -C "$app" "do" client.window.new >/dev/null
	sleep 2
	$rex -C "$app" "do" session.select "session_id=$session" >/dev/null
	id=
	tries=0
	while [ -z "$id" ] && [ "$tries" -lt 20 ]; do
		sleep 0.5
		tries=$((tries + 1))
		id=$(stage_window)
	done
	[ -n "$id" ] || fail "the session did not show in the new window; close that window by hand"
	window_shown=yes
	width=${size%x*}
	height=${size#*x}
	in_window "set position of w to {120, 120}
		set size of w to {$width, $height}" ||
		echo "record: could not size the window; give the terminal Accessibility permission" >&2
	# The sidebar lists every session of this Mac and its hosts, so it stays out of the picture.
	$rex -C "$app" "do" client.sidebar.toggle >/dev/null
	sidebar_hidden=yes
	sleep 1

	echo "record: filming window $id"
	"$cap" record start --detach --window "$id" --window-only --path "$project" --fps 60 --no-keyboard \
		--no-automations --duration "$max_seconds" >"$work/record.log" 2>&1 || {
		cat "$work/record.log" >&2
		fail "Cap did not start"
	}
	recording=yes
	REX=$rex TOUR_SESSION=$session TOUR_ZOOM=yes sh docs/assets/tapes/tour.sh >"$work/tour.log" 2>&1 || {
		cat "$work/tour.log" >&2
		fail "tour.sh failed"
	}
	sleep 1.5
	"$cap" record stop --path "$project" >>"$work/record.log" 2>&1
	recording=
	cleanup
	session=
	folder=
	window_shown=
	sidebar_hidden=
	old_appearance=
	trap - EXIT INT TERM
	"$cap" project validate "$project" >/dev/null
}

render() {
	[ -d "$project" ] || fail "no recording at $project; run it without render first"
	/usr/bin/python3 -I docs/assets/tapes/edit.py "$cap" "$project"
	"$cap" export "$project" -o "$work/beads-$appearance.mp4" --format mp4 --fps 60 --quality web >/dev/null
	"$cap" export "$project" -o "$work/beads-$appearance.gif" --format gif --fps 15 --resolution 1000x650 >/dev/null
	for f in "$work/beads-$appearance.gif" "$work/beads-$appearance.mp4"; do
		echo "record: wrote $f ($(du -h "$f" | cut -f1 | tr -d ' '))"
	done
}

case ${1:-all} in
all)
	record
	render
	;;
record) record ;;
render) render ;;
*)
	echo "usage: $0 [record|render]" >&2
	exit 2
	;;
esac
