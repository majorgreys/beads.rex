#!/bin/sh
# Probe (throwaway): a stand-in for a bd that does not exit on its first SIGTERM.
# Usage: sh child-stub.sh slow|stubborn OUTDIR
kind=$1
out=$2
log() { echo "$(date +%s) $*" >>"$out/trap.log"; }
if [ "$kind" = slow ]; then
	# Like bd's graceful shutdown: on TERM, up to 5 s of work (flushing a commit), then exit.
	trap 'log "child got TERM, still working"; sleep 5; log "child WROTE after TERM"; exit 1' TERM
else
	trap 'log "child got TERM, ignored"' TERM
fi
while :; do sleep 1; done
