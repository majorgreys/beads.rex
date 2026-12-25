# Probe (throwaway), the kill: start the helper in MODE with CHILD (see helper-probe.sh), put a request in
# flight, call h:kill(), and list what survives each second.
# Runs inside the container, against the server on the local Unix socket; /tmp/t0-block holds the probe block's ID.
# usage: sh rig-kill.sh MODE [CHILD] [SECONDS]
R="rex --autostart=false"; B=$(cat /tmp/t0-block); mode=$1; kind=${2:-sleep}; secs=${3:-10}
PS() { ps -eo pid,ppid,pgid,stat,args | grep -E "helper-probe|child-stub|sleep 30|t0bd/bd" | grep -v -E "grep| Z" | cut -c1-100; }
echo "## mode=$mode child=$kind"; rm -rf /tmp/t0
$R block call -b $B begin "{\"mode\":\"$mode\",\"child\":\"$kind\"}"; sleep 1
[ "$mode" = sig ] || { $R block call -b $B ask; sleep 3; }
echo "-- ps before kill"; PS
echo "-- h:kill() at $(date +%s)"; $R block call -b $B stop
n=0; while [ $n -lt $secs ]; do sleep 1; n=$((n + 1)); left=$(PS | wc -l); echo "-- ${n}s after kill: $left left"; [ "$left" = 0 ] && break; done
PS
echo "-- trap.log"; cat /tmp/t0/trap.log
[ -s /tmp/t0/child.err ] && { echo "-- child stderr"; cat /tmp/t0/child.err; }
echo "-- ping"; $R block call -b $B ping
