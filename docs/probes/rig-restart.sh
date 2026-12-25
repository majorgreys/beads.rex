# Probe (throwaway), restarts: what each kind of restart does to the plugin process, the helper, and a child
# in flight; and whether `create` runs again for the block that is already open (ping: loaded_at, creates).
# Runs inside the container, against the server on the local Unix socket. /tmp/t0-autostart makes the plugin
# start its helper from `create`, as the plugin does.
R="rex --autostart=false"; B=$(cat /tmp/t0-block); D=~/.config/rex/t0
PS() { ps -eo pid,ppid,pgid,stat,args | grep -E "helper-probe|sleep 30|[t]0probe.lua --endpoint|server run --listen unix" | grep -v -E "grep| Z" | cut -c1-96 | sed "s/--root=[^ ]* //"; }
inflight() { $R block call -b $B ask >/dev/null; sleep 1; }
show() { echo "-- $1"; PS; echo "ping: $($R block call -b $B ping 2>&1)"; }
touch /tmp/t0-autostart
$R api call server.plugin_restart '{"name":"yt.probe3.t0"}' >/dev/null; sleep 3; inflight
show "start: helper up from create, request in flight"

echo; echo "## A: rex config reload, nothing changed"
$R config reload | head -1; sleep 3; show "3s after"

echo; echo "## C: rex config reload after a comment-only change to init.lua"
echo "-- T0PROBE reload marker" >>~/.config/rex/init.lua
$R config reload | head -1; sleep 3; show "3s after"

echo; echo "## G: rex config reload after helper-probe.sh changed"
echo "# changed" >>$D/helper-probe.sh
$R config reload | head -1; sleep 3; show "3s after"

echo; echo "## H: rex config reload after a module the plugin requires (t0sub.lua) changed"
echo "return { version = 2 }" >$D/t0sub.lua
$R config reload | head -1; sleep 1; show "1s after"; sleep 3; inflight; show "5s after, request sent again"

echo; echo "## E: rex config reload after the plugin's own module file (t0probe.lua) changed"
echo "-- changed" >>$D/t0probe.lua
$R config reload | head -1; sleep 1; show "1s after"; sleep 3; inflight; show "5s after, request sent again"

echo; echo "## D: server.plugin_restart with a request in flight"
$R api call server.plugin_restart '{"name":"yt.probe3.t0"}'; sleep 1; show "1s after"; sleep 3; inflight; show "5s after, request sent again"

echo; echo "## F: rex server stop with a request in flight"
$R server stop; sleep 1; echo "-- 1s after"; PS; sleep 3; echo "-- 4s after"; PS; echo "(end of ps)"
