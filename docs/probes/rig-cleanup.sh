#!/bin/sh
# Probe (throwaway). Run on the host: removes what rig-install.sh added and stops the second server.
# The session is saved on disk, so it is killed through a server (started here if rig-restart.sh stopped it).
#   PROBE_CONTAINER   the container that holds the test server
C=${PROBE_CONTAINER:?name the container in PROBE_CONTAINER}
docker exec "$C" sh -c '
sed -i "/T0PROBE/d" ~/.config/rex/init.lua
[ -f /tmp/t0-session ] && rex kill $(cat /tmp/t0-session)
sleep 1
rex --autostart=false server stop
rm -rf ~/.config/rex/t0
pkill -f "[m]ute-server.pl"'
docker exec -u root "$C" sh -c 'rm -rf /tmp/t0 /tmp/t0-* /tmp/t0bd /tmp/t0proj /tmp/t0home'
docker exec "$C" sh -c 'cat ~/.config/rex/init.lua; ls /tmp ~/.config/rex; ps -eo pid,ppid,stat,args | grep -v " Z" | cut -c1-90'
