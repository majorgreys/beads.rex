#!/bin/sh
# Probe (throwaway): send SIGTERM to a stock `bd create` at different moments and see whether the write
# landed. Run in a throwaway embedded project with a throwaway HOME. usage: sh bd-term-write.sh /path/to/bd
BD=$1
W=${TMPDIR:-/tmp}/probe-term-write.$$
export BD_NON_INTERACTIVE=1
t0=$(date +%s%N); "$BD" create "untimed write" --json >/dev/null 2>&1; t1=$(date +%s%N)
echo "a plain bd create takes $(((t1 - t0) / 1000000)) ms"
for d in 0.05 0.15 0.3 0.5 0.8; do
	"$BD" create "write TERMed after ${d}s" --json >"$W.out" 2>"$W.err" &
	P=$!
	sleep $d
	kill -TERM $P 2>/dev/null
	wait $P
	code=$?
	landed=$("$BD" --readonly list --json --limit 0 | grep -c "write TERMed after ${d}s")
	echo "TERM after ${d}s: exit=$code stdout_bytes=$(wc -c <"$W.out") landed_in_list=$landed stderr=$(head -c 120 "$W.err" | tr "\n" " ")"
done
