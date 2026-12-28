#!/bin/sh
# Re-record the scripted tour from real Rex block captures, without recording any desktop windows.
# Requires rex, python3, playwright-cli with Chromium, ffmpeg, cwebp and webpmux.
set -eu
cd "$(dirname "$0")/../../.."
root=$PWD
scratch=$(mktemp -d /tmp/beads-tape.XXXXXX)
scratch=$(cd "$scratch" && pwd -P)
rex=$(command -v "${REX:-rex}")
entry=$scratch/rex
export BEADS_CAPTURE_REX="$rex" BEADS_CAPTURE_SOCKET="unix://$scratch/rex.sock"
cat >"$entry" <<'REX'
#!/bin/sh
exec "$BEADS_CAPTURE_REX" --autostart=false -S "$BEADS_CAPTURE_SOCKET" "$@"
REX
chmod +x "$entry"

pid=
cleanup() {
	if [ -n "$pid" ]; then
		kill "$pid" 2>/dev/null || true
		wait "$pid" 2>/dev/null || true
	fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM
ln -s "$root/lua/beads" "$scratch/beads"
printf 'require("beads").setup({})\n' >"$scratch/init.lua"
"$rex" server run --listen "$BEADS_CAPTURE_SOCKET" --state-dir "$scratch/state" \
	--config "$scratch/init.lua" --restore=false >"$scratch/rex.log" 2>&1 &
pid=$!
printf 'Rex frames and log: %s\n' "$scratch"
i=0
while [ ! -S "$scratch/rex.sock" ] && [ "$i" -lt 50 ]; do
	sleep .1
	i=$((i + 1))
done
[ -S "$scratch/rex.sock" ] || { cat "$scratch/rex.log" >&2; exit 1; }

json() { python3 -c "import json,sys; d=json.load(sys.stdin); $1"; }
new=$("$entry" new Beads-demo --json)
session=$(printf '%s\n' "$new" | json 'print(d["session_id"])')
anchor=$(printf '%s\n' "$new" | json 'print(d["initial_windows"][0]["block_ids"][0])')
block=$("$entry" block new -s "$session" -b "$anchor" --json yt.lotus.beads.demo '{"mode":"popup"}' |
	json 'print(d.get("block_id") or d["block_ids"][0])')
"$entry" block call -s "$session" -b "$block" resize '{"columns":112,"rows":23}' >/dev/null
REX=$entry TOUR_SESSION=$session TOUR_BLOCK=$block TOUR_SHOTS=$scratch/shots sh docs/assets/tapes/tour.sh
cleanup
pid=
python3 docs/assets/tapes/native.py "$scratch/shots" "$root/build/demo"
