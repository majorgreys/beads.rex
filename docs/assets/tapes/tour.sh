#!/bin/sh
# Drive the invented project in a Rex block. TOUR_BLOCK and TOUR_SESSION may name an existing demo.
# TOUR_SHOTS records the actual Rex cells as HTML, with a hold time for each beat, instead of sleeping on the beat.
set -eu

rex=${REX:-rex}
session=${TOUR_SESSION:-}
pause=${TOUR_PAUSE:-0.23}
shots=${TOUR_SHOTS:-}
serial=0

run() { "$rex" "$@" ${session:+-s "$session"}; }
block=${TOUR_BLOCK:-$(run block new --json yt.lotus.beads.demo | grep -o 'block:[0-9a-f-]*' | tail -n 1)}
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
		printf '%s\t%s\n' "$name" "$1" >>"$shots/timeline.tsv"
	else
		sleep "$1"
	fi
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
beat 1.65
select_issue light-k3.4
beat 0.8
key enter
shown "Waiting on"
beat 1.65
key b
shown "Will unblock"
beat 1.65
call escape '{}'
beat 0.45
call escape '{}'
key /
word lens
shown "of 12"
beat 1.05
key enter
beat 0.5
call escape '{}'

select_issue light-t7.1
beat 0.55
key a
shown "claimed light-t7.1"
beat 1.25
key s
shown "Status"
beat 0.8
key r
shown "→ review"
beat 1.15

key n
shown "New issue"
beat 0.65
word "Polish the brass"
beat 0.65
key enter
shown "Polish the brass"
shown "created light-"
beat 1.4
key 3
shown "Sell the old lens"
beat 1.2
key 2
beat 0.9
key 1
beat 0.85
key 'shift+/'
shown "Help"
beat 1.55
key esc
beat 0.65
