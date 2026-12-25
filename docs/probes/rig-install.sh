#!/bin/sh
# Probe (throwaway). Run on the host: puts the probe plugin into the container that holds the test server, starts a
# second Rex server there on the local Unix socket (the container's own server listens on TCP, and refuses config
# reload and plugin restart there), and makes a session with a terminal and one probe block. Undo with
# rig-cleanup.sh.
# usage: sh rig-install.sh [LINUX_BD_BINARY]   (bd is only needed for `rig-kill.sh MODE bd`)
#   PROBE_CONTAINER   the container
#   PROBE_USER        the user that the server runs as in it
#   PROBE_HOME        that user's home folder in it
set -eu
here=$(dirname "$0")
C=${PROBE_CONTAINER:?name the container in PROBE_CONTAINER}
U=${PROBE_USER:?name the user of the container in PROBE_USER}
H=${PROBE_HOME:?name the home folder of that user in PROBE_HOME}
docker exec "$C" mkdir -p "$H/.config/rex/t0" /tmp/t0bd
for f in helper-probe.sh child-stub.sh mute-server.pl t0probe.lua t0sub.lua t0cfg.lua; do
	docker cp -q "$here/$f" "$C:$H/.config/rex/t0/$f"
done
for f in rig-kill.sh rig-restart.sh keyprobe.lua; do docker cp -q "$here/$f" "$C:/tmp/t0-$f"; done
[ -n "${1:-}" ] && docker cp -q "$1" "$C:/tmp/t0bd/bd"
docker exec -u root "$C" chown -R "$U:$U" "$H/.config/rex/t0" /tmp/t0bd /tmp/t0-rig-kill.sh /tmp/t0-rig-restart.sh /tmp/t0-keyprobe.lua
docker exec "$C" sh -c 'grep -q T0PROBE ~/.config/rex/init.lua || cat >>~/.config/rex/init.lua <<LUA
rex.plugin{ name = "yt.probe3.t0", module = "t0.t0probe" } -- T0PROBE (remove after)
local ok, err = pcall(require, "t0.t0cfg"); if not ok then rex.log("error", "T0PROBE cfg: " .. tostring(err)) end -- T0PROBE
LUA'
docker exec -d -e USER="$U" -e LANG=C.UTF-8 -e BEADS_DIR=/tmp/t0-beads -e BD_ACTOR=t0 -e DOLT_ROOT_PATH=/tmp/t0-dolt \
	-e T0_SERVER_MARK=1 -w /tmp "$C" rex server run --listen "unix://$H/.local/state/rex/run/server.sock"
sleep 2
docker exec "$C" sh -c '
R="rex --autostart=false"
cd /tmp && $R new t0 --json | grep -o "session:[0-9a-f-]*" | head -1 >/tmp/t0-session
B=$($R block new -s $(cat /tmp/t0-session) --focus=false yt.probe3.t0 --json | grep -o "block:[0-9a-f-]*" | tail -1)
echo $B >/tmp/t0-block
$R block call -b $B resize "{\"columns\":80,\"rows\":10}" >/dev/null
echo "session $(cat /tmp/t0-session)"; echo "probe block $B"; $R block call -b $B ping'
