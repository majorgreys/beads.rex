# Probe (throwaway), inside the container: the helper's deadline, live. It runs on what tests/smoke.sh --keep leaves. bd is a wrapper that, while
# /tmp/beads-smoke/hang is there, ignores TERM on `list` and stays for 60 s. A manual refresh has 15 s.
# usage: sh t14-kill.sh [trap]     trap: helper.sh itself ignores TERM too (a changed copy)
export HOME=/tmp/beads-smoke/home
PATH=$HOME/bin:$PATH
R="rex --autostart=false"
T=/tmp/beads-smoke
B=$(cat $T/block)
L=$T/src/lua/beads
cat >"$HOME/bin/stubbornbd" <<WRAP
#!/bin/sh
if [ -e $T/hang ] && [ "\$1" = list ]; then
	trap '' TERM
	echo "\$(date +%s) bd \$\$ hangs" >>$T/hang.log
	i=0
	while [ \$i -lt 60 ]; do sleep 1; i=\$((i + 1)); done
	echo "\$(date +%s) bd \$\$ gave up after 60 s" >>$T/hang.log
	exit 1
fi
exec "$HOME/bin/bd" "\$@"
WRAP
chmod +x "$HOME/bin/stubbornbd"
cp "$L/helper.sh" "$T/helper.sh.orig"
if [ "${1:-}" = trap ]; then
	{ sed -n 1p "$T/helper.sh.orig"; echo "trap '' TERM # probe: a helper that will not end"; sed 1d "$T/helper.sh.orig"; } >"$L/helper.sh"
fi
: >"$T/hang.log"
sh $T/src/install.sh --uninstall >/dev/null
sh $T/src/install.sh --from $T/src --bd "$HOME/bin/stubbornbd" >/dev/null || exit 1
$R config reload | head -n 1
$R api call server.plugin_restart '{"name":"yt.lotus.beads"}' >/dev/null
n=0
until $R capture -b "$B" --trim | grep -q "fresh" || [ $n -ge 30 ]; do sleep 1; n=$((n + 1)); done
echo "loaded after ${n}s: $($R capture -b "$B" --trim | tail -n 1)"
PS() { ps -eo pid,ppid,pgid,stat,args | grep -E "[h]elper.sh|[s]tubbornbd" | grep -v " Z" | cut -c1-110; }
touch $T/hang
$R block call -b "$B" refresh >/dev/null
start=$(date +%s)
sleep 2
rm $T/hang
echo "-- 2 s after the refresh"
PS
n=2
while [ $n -lt 26 ]; do
	sleep 1
	n=$((n + 1))
	[ $n -ge 13 ] || continue
	echo "-- ${n} s: $(PS | wc -l) processes; $($R capture -b "$B" --trim | tail -n 1 | cut -c1-110)"
	PS | sed 's/^/     /'
done
echo "-- hang.log (the refresh was at $start)"
cat $T/hang.log
cat "$T/helper.sh.orig" >"$L/helper.sh"
ls $T/tmp
