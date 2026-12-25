#!/bin/sh
# Probe helper (throwaway). Usage: sh helper-probe.sh MODE OUTDIR [CHILD]
# MODE is how the loop runs each request's child:
#   fg      in the foreground, no trap (the plain loop)
#   trapfg  in the foreground, with a TERM trap that logs and exits
#   bg      in the background, then wait; a TERM trap sends TERM to that PID and exits
#   esc     in the background, then wait; a TERM trap gives the child 6 s to end, then sends it KILL, and exits
#   sig     no work: logs every catchable signal it receives, to learn what h:kill() sends
# CHILD is what a request runs:
#   sleep     `sleep 30` (the default)
#   bd        stock bd, a read blocked on a Dolt server that accepts the connection and never answers
#   slow      child-stub.sh slow: on TERM it works for 5 s more, writes a line, then exits (bd flushing a commit)
#   stubborn  child-stub.sh stubborn: ignores TERM
mode=$1
out=$2
kind=${3:-sleep}
here=$(dirname "$0")
mkdir -p "$out"
env >"$out/env.txt"
echo $$ >"$out/helper.pid"
: >"$out/trap.log"
log() { echo "$(date +%s) $*" >>"$out/trap.log"; }
child=
run_child() {
	case $kind in
	bd)
		# The server was started with marker BEADS_DIR, BD_ACTOR and DOLT_ROOT_PATH for the env check; drop them.
		# A throwaway project, home and bd, put there by hand: see docs/verified.md.
		cd /tmp/t0proj && exec env -u BEADS_DIR -u BD_ACTOR -u DOLT_ROOT_PATH HOME=/tmp/t0home BEADS_DOLT_SERVER_MODE=1 BEADS_DOLT_SERVER_HOST=127.0.0.1 \
			BEADS_DOLT_SERVER_PORT=33999 BEADS_DOLT_AUTO_START=0 BD_NON_INTERACTIVE=1 \
			/tmp/t0bd/bd --readonly list --json --limit 0
		;;
	slow | stubborn) exec sh "$here/child-stub.sh" "$kind" "$out" ;;
	*) exec sleep 30 ;;
	esac
}
case $mode in
trapfg)
	trap 'log "helper trap ran"; exit 143' TERM
	;;
bg)
	trap 'log "helper trap child=$child"; [ -n "$child" ] && kill "$child" 2>/dev/null; exit 143' TERM HUP INT
	;;
esc)
	trap '
		log "helper trap child=$child"
		if [ -n "$child" ]; then
			n=0
			while kill -0 "$child" 2>/dev/null && [ $n -lt 6 ]; do sleep 1; n=$((n + 1)); done
			if kill -0 "$child" 2>/dev/null; then kill -KILL "$child"; log "helper sent KILL after ${n}s"; else log "child ended by itself after ${n}s"; fi
		fi
		exit 143' TERM HUP INT
	;;
sig)
	for s in HUP INT QUIT TERM USR1 USR2 PIPE; do
		trap "log got $s" "$s"
	done
	echo '{"ready":true}'
	while :; do sleep 1; done
	;;
esac
echo '{"ready":true}'
while read -r line; do
	case $mode in
	bg | esc)
		(run_child) 2>>"$out/child.err" &
		child=$!
		wait "$child"
		child=
		;;
	*)
		(run_child) 2>>"$out/child.err"
		log "child returned $?"
		;;
	esac
	echo "{\"id\":\"$line\"}"
done
log eof
