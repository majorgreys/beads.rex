#!/bin/sh
# Exercise a local read copy with stock bd and an isolated Rex server. Needs git, python3,
# Rex Server 1.1.0-preview.4+ and stock bd 1.4.1+ (SMOKE_BD=/absolute/path/to/bd if not on PATH).
set -eu
root=$(cd "$(dirname "$0")/.." && pwd -P)
rex=$(command -v rex)
bd=$(command -v "${SMOKE_BD:-bd}")
work=$(mktemp -d /tmp/beads-copy.XXXXXX)
work=$(cd "$work" && pwd -P)
user=$(id -un)
pid=
cleanup() {
	if [ -n "$pid" ]; then
		kill "$pid" 2>/dev/null || true
		wait "$pid" 2>/dev/null || true
	fi
	if [ "$1" -ne 0 ]; then
		echo "read copy smoke: fixture and logs kept at $work" >&2
	else
		rm -rf "$work"
	fi
}
trap 'cleanup "$?"' EXIT
trap 'exit 1' HUP INT TERM
clean() {
	env -i HOME="$work/home" PATH="$PATH" USER="$user" SHELL=/bin/sh \
		DO_NOT_TRACK=1 BD_NON_INTERACTIVE=1 "$@"
}
from() (
	dir=$1
	shift
	cd "$work/$dir"
	clean "$bd" "$@"
)
r() { clean "$rex" --autostart=false -S "unix://$work/rex.sock" "$@"; }
json() { python3 -c "import json, sys; d=json.load(sys.stdin); $1"; }
check() {
	if [ "$1" != "$2" ]; then
		printf 'FAIL: %s (got %s; wanted %s)\n' "$3" "$1" "$2" >&2
		exit 1
	fi
	printf 'ok: %s\n' "$3"
}
wait_until() {
	n=0
	until "$@"; do
		n=$((n + 1))
		if [ "$n" -ge 100 ]; then
			echo "FAIL: timed out waiting for $*" >&2
			exit 1
		fi
		sleep .2
	done
}

mkdir -p "$work/home" "$work/source" "$work/copy" "$work/remote"
clean git init -q "$work/source"
clean git init -q "$work/copy"
remote=file://$work/remote
clean "$bd" version
from source init --non-interactive --stealth --skip-agents --skip-hooks --prefix replica
id=$(from source create 'Published title' --json | json 'print(d["id"])')
from source dolt remote add origin "$remote"
from source dolt push
from copy init --non-interactive --stealth --skip-agents --skip-hooks --prefix replica --remote "$remote"
project_id() { from "$1" context --readonly --json | json 'assert d["project_id"]; print(d["project_id"])'; }
source_id=$(project_id source)
copy_id=$(project_id copy)
check "$copy_id" "$source_id" 'clone adopts the source project ID'
from source update "$id" --title 'Unpublished title' >/dev/null

ln -s "$bd" "$work/bd"
ln -s "$root/lua/beads" "$work/beads"
cat >"$work/init.lua" <<EOF
require("beads").setup({ bd = "$work/bd", cache = false, projects = {
  probe = { dir = "$work/source", read_beads_dir = "$work/copy/.beads" },
} })
EOF
# Start the actual Rex binary in this shell so the PID always belongs to the server.
env -i HOME="$work/home" PATH="$PATH" USER="$user" SHELL=/bin/sh DO_NOT_TRACK=1 \
	"$rex" server run --listen "unix://$work/rex.sock" --state-dir "$work/state" \
	--config "$work/init.lua" --restore=false >"$work/rex.log" 2>&1 &
pid=$!
wait_until test -S "$work/rex.sock"
r server status | grep '^version:'
S=$(r new read-copy-smoke --json | json 'print(d["session_id"])')
B=$(r block new -s "$S" --json yt.lotus.beads.app '{"project":"probe"}' |
	json 'print(d.get("block_id") or d["block_ids"][0])')
call() { r block call -s "$S" -b "$B" "$@"; }
call resize '{"columns":110,"rows":24}' >/dev/null
screen() { r capture -b "$B" --trim >"$work/screen" && grep -Eq "$1" "$work/screen"; }
field() {
	from "$1" show "$id" --readonly --json | python3 -c \
		'import json, sys; print(json.load(sys.stdin)[0][sys.argv[1]])' "$2"
}
wait_until screen 'Published title'
wait_until screen 'copy · [0-9]'
check "$(grep -Fc 'Unpublished title' "$work/screen" || true)" 0 'viewer reads the copy, not the source'
call claim "{\"id\":\"$id\"}" >/dev/null
wait_until screen "claimed $id"
check "$(field source status)" in_progress 'viewer claim writes to the source'
check "$(field copy status)" open 'copy does not receive an unpushed claim'

# A marker the viewer cannot have seen in the claim reply tells us the fresh list arrived.
from source create 'Pushed after claim' --json >/dev/null
from source dolt push
call refresh >/dev/null
wait_until screen 'Pushed after claim'
check "$(field copy status)" in_progress 'refresh pulls the pushed claim into the copy'
printf 'read copy smoke: ok\n'
