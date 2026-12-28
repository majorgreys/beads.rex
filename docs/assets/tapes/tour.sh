#!/bin/sh
# Drive the invented project in a wide Focus popup. TOUR_BLOCK and TOUR_SESSION may name an existing demo.
# TOUR_SHOTS saves real Rex cells as HTML with hold times and optional click positions.
set -eu

rex=${REX:-rex}
session=${TOUR_SESSION:-}
pause=${TOUR_PAUSE:-0.23}
shots=${TOUR_SHOTS:-}
serial=0

run() { "$rex" "$@" ${session:+-s "$session"}; }
block=${TOUR_BLOCK:-$(run block new --json yt.lotus.beads.demo '{"mode":"popup"}' | grep -o 'block:[0-9a-f-]*' | tail -n 1)}
[ -n "$block" ] || { echo "tour: the demo block did not open" >&2; exit 1; }
session=${session:-$block}
if [ -n "$shots" ]; then
	mkdir -p "$shots"
	: >"$shots/timeline.tsv"
fi

key() { run send-key -b "$block" "$1" >/dev/null; sleep "$pause"; }
call() { run block call -b "$block" "$@" >/dev/null; sleep "$pause"; }
select_issue() { call select "{\"id\":\"$1\"}"; }

shown() {
	tries=0
	while [ "$tries" -lt 60 ]; do
		if run capture -b "$block" --trim | grep -qF -- "$1"; then return; fi
		tries=$((tries + 1))
		sleep 0.15
	done
	echo "tour: did not see $1" >&2
	return 1
}

beat() {
	if [ -n "$shots" ]; then
		serial=$((serial + 1))
		name=$(printf '%04d' "$serial")
		run capture -b "$block" --format=html >"$shots/$name.html"
		printf '%s\t%s\t%s\n' "$name" "$1" "${2:-}" >>"$shots/timeline.tsv"
	else
		sleep "$1"
	fi
}

tap() {
	# Find the target in the actual rendered cells instead of hard-coding a row and column.
	click=$(run capture -b "$block" --trim | python3 -c '
import sys, unicodedata as u
def cells(value):
    return sum(0 if u.combining(c) else 2 if u.east_asian_width(c) in ("W", "F") else 1 for c in value)
label = sys.argv[1]
for y, line in enumerate(sys.stdin):
    x = line.find(label)
    if x >= 0:
        divider = line.find("│")
        # Point at the row from the frame margin or the pane divider, not from on top of the text.
        gutter = cells(line[:divider]) if 0 <= divider < x else -1
        print(f"{cells(line[:x])},{y},{gutter}")
        break
else:
    sys.exit(f"tour: missing click target: {label}")
' "$1")
	position=${click%,*}
	run api call block.event "{\"block_id\":\"$block\",\"event\":{\"type\":\"mouse\",\"payload\":{\"action\":\"press\",\"button\":\"left\",\"mods\":\"\",\"x\":${position%,*},\"y\":${position#*,}}}}" >/dev/null
	sleep "$pause"
	beat 0.22 "${click##*,},${position#*,}"
}

word() {
	rest=$1
	while [ -n "$rest" ]; do
		char=${rest%"${rest#?}"}
		rest=${rest#?}
		if [ "$char" = ' ' ]; then
			run send-key -b "$block" space >/dev/null
		else
			payload=$(python3 -c 'import json,sys; print(json.dumps({"block_id": sys.argv[1], "event": {"type": "paste", "payload": {"text": sys.argv[2]}}}))' "$block" "$char")
			run api call block.event "$payload" >/dev/null
		fi
		sleep 0.11
		beat 0.075
	done
}

shown "Ready to assign"
select_issue light-t7.1
beat 1.7
tap "Blocked"
shown "Test the beam at night"
beat 1.35
tap "Test the beam at night"
shown "Waiting on"
beat 2.65
key enter
shown "Will unblock"
beat 2.15
tap "Ready to assign"
shown "Handrail is loose"
beat 1.2
key /
word lens
shown "2 matches"
beat 1.55
key enter
beat 0.85
call escape '{}'

select_issue light-t7.1
beat 0.55
key a
shown "claimed light-t7.1"
beat 1.4
key n
shown "New issue"
beat 0.85
word "Polish the brass"
beat 0.95
key enter
shown "Polish the brass"
shown "created light-"
beat 2.05
key enter
shown "Part of"
beat 2.2
