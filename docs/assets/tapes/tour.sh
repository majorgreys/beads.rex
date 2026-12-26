#!/bin/sh
# A tour of the demo, for a recording: it opens the demo block beside the pane it runs in and presses the keys
# of a short session, with a pause after each. Start a screen recorder on the Rex window, then, in a terminal
# inside Rex:
#
#   sh docs/assets/tapes/tour.sh
#
# The demo's project is invented and lives in the block's memory: nothing here reaches bd or a real project.
#
#   REX            the rex to run (rex)
#   TOUR_PAUSE     seconds after each key (1.2)
#   TOUR_SESSION   a session to open the block in, when this does not run inside one
#   TOUR_ZOOM      yes to zoom the block to fill its window
set -eu

rex=${REX:-rex}
pause=${TOUR_PAUSE:-1.2}
session=${TOUR_SESSION:+-s $TOUR_SESSION}

# shellcheck disable=SC2086 # $rex and $session are words
block=$($rex block new $session --json yt.lotus.beads.demo | grep -o 'block:[0-9a-f-]*' | tail -n 1)
[ -n "$block" ] || {
	echo "tour: the demo block did not open. Is beads.rex installed, and is this a terminal inside Rex?" >&2
	exit 1
}
echo "$block"
# shellcheck disable=SC2086
[ "${TOUR_ZOOM:-}" = yes ] && $rex zoom $session -b "$block" --on >/dev/null

key() {
	for one in "$@"; do
		# shellcheck disable=SC2086
		$rex send-key $session -b "$block" "$one"
		sleep "$pause"
	done
}

# A word, a key a letter and no pause between them. send-key takes a bare capital for the key without shift.
word() {
	rest=$1
	while [ -n "$rest" ]; do
		char=${rest%"${rest#?}"}
		rest=${rest#?}
		case $char in
		" ") char=space ;;
		[[:upper:]]) char=shift+$(printf %s "$char" | tr '[:upper:]' '[:lower:]') ;;
		esac
		# shellcheck disable=SC2086
		$rex send-key $session -b "$block" "$char"
	done
	sleep "$pause"
}

sleep 3
key 1             # Focus: what needs you, what runs, what can be assigned
key h shift+z     # to the heading, and fold every section
key j j j         # down the headings to Blocked
key l j           # open it, and the first issue that waits
key b             # to what it waits on
key esc esc       # back to the issue, and to the list
key "[Slash]" # search
word "lens"
key esc esc
key a # claim
key s down enter # another status
key n # a new issue
word "Polish the brass"
key enter
key 3 2 # All, Open
key t t   # a flat list and the tree again
key 1 # Focus
key shift+z shift+z # fold all, and every section open again
key "shift+[Slash]" # help
key esc
