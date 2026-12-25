#!/bin/sh
# Probe: does `bd --readonly show` change .beads/last-touched?
# Usage: sh last-touched.sh /path/to/stock/bd EMPTY_DIR
# Makes a throwaway embedded-Dolt project in EMPTY_DIR with a clean HOME, so no real project or server is touched.
set -eu
BD=$1
T=$2
mkdir -p "$T/home" "$T/proj"
cd "$T/proj"
git init -q .
bd() { env -i HOME="$T/home" PATH=/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin USER=probe LANG=en_US.UTF-8 BD_NON_INTERACTIVE=1 "$BD" "$@"; }
snap() { echo "$1: mtime=$(stat -f '%Fm' .beads/last-touched 2>/dev/null || stat -c '%.9Y' .beads/last-touched) content=$(cat .beads/last-touched)"; }
bd init --non-interactive -p t0 --stealth >/dev/null 2>&1
E=$(bd create "Garden shed rebuild" -t epic -p 1 --json | jq -r .id)
A=$(bd create "Pour the slab" -t task -p 2 --parent "$E" -l concrete --json | jq -r .id)
B=$(bd create "Frame the walls" -t task -p 2 --parent "$E" -l timber,framing -d "Stud walls at 600 centres." --json | jq -r .id)
bd dep add "$B" "$A" --json >/dev/null
bd version
snap "after the writes"
sleep 2
bd --readonly show "$E" --json >/dev/null
snap "after --readonly show $E"
sleep 2
bd --readonly list --json --limit 0 >/dev/null
snap "after --readonly list"
sleep 2
bd show "$E" --json >/dev/null
snap "after plain show $E (control)"
sleep 2
bd --readonly show "$A" --json >/dev/null
snap "after --readonly show $A"
echo "--- bd --readonly list --json --limit 0"
bd --readonly list --json --limit 0
echo "--- bd --readonly show $B --json"
bd --readonly show "$B" --json
