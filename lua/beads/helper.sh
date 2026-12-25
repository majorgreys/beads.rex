#!/bin/sh
# Runs the plugin's bd commands, one at a time, so that no block waits for bd. Started as: sh helper.sh <nonce> <bd>
#
# Request: one line of tab-separated fields: rid, cwd, beads_dir ("-" for none), then bd's arguments. No field is empty.
# Reply: "<nonce> <rid> start", then "<nonce> <rid> done <exit> <stdout bytes> <stderr bytes>", then those bytes.
#
# There is no TERM trap on purpose: with one, the shell outlives a kill until bd returns (docs/verified.md, "The kill").

CDPATH= # cd takes a folder as written
nonce=$1 bd=$2
tmp=${TMPDIR:-/tmp}

# A killed helper cannot always clean up, and what it leaves holds bd output: clear every dir whose helper is gone.
# Only a dir a helper could have made is looked at: "beads.rex." and a nonce of 16 lowercase hex characters.
x='[0123456789abcdef]' # spelled out: a-f takes capitals in some locales
x=$x$x$x$x
for old in "$tmp"/beads.rex.$x$x$x$x; do
	[ -d "$old" ] && [ ! -L "$old" ] || continue
	pid=''
	[ ! -f "$old/pid" ] || read -r pid <"$old/pid"
	kill -0 "$pid" 2>/dev/null || rm -rf "$old" 2>/dev/null # another user's dir stays
done

# Made under a name the loop above passes over, so that no dir it looks at is still without its pid.
own=$tmp/beads.rex.$nonce new=$tmp/.beads.rex-new.$nonce
mkdir -m 700 "$new" || exit 1
trap 'rm -rf "$new"' EXIT
echo $$ >"$new/pid" || exit 1
[ ! -e "$own" ] && [ ! -L "$own" ] || { # mv would move into it
	echo "helper.sh: $own is already there" >&2
	exit 1
}
mv "$new" "$own" || exit 1
# Where TMPDIR is shared, another user can make $own between that look and the rename, and mv then moves into their
# dir or through their link. bd's output goes only into the dir made above: this user's, and holding this pid.
pid='' owner=''
[ -d "$own" ] && [ ! -L "$own" ] && [ ! -e "$own/${new##*/}" ] && [ -f "$own/pid" ] && {
	read -r pid <"$own/pid"
	# shellcheck disable=SC2012 # the owner is the third word whatever the name holds; test -O is not in POSIX
	owner=$(ls -ldn "$own" | awk '{ print $3 }')
}
[ "$pid" = $$ ] && [ "$owner" = "$(id -u)" ] || {
	trap - EXIT # not this helper's to remove
	echo "helper.sh: $own is not the dir it made" >&2
	exit 1
}
trap 'rm -rf "$own"' EXIT
out=$own/out err=$own/err

set -f # a field like * reaches bd as written
IFS=$(printf '\t')

while IFS= read -r line; do
	# shellcheck disable=SC2086 # split on tabs alone
	set -- $line
	[ $# -ge 3 ] || continue
	rid=$1 cwd=$2 dir=$3
	shift 3
	printf '%s %s start\n' "$nonce" "$rid"
	(
		cd -- "$cwd" || exit 2
		if [ "$dir" = - ]; then
			unset BEADS_DIR
		else
			export BEADS_DIR="$dir"
		fi
		"$bd" "$@" # not exec: bash 3.2, the sh of macOS, exits 126 from it for a missing file
	) </dev/null >"$out" 2>"$err" # bd must not read the waiting requests
	code=$?
	out_bytes=$(($(wc -c <"$out"))) err_bytes=$(($(wc -c <"$err")))
	printf '%s %s done %d %d %d\n' "$nonce" "$rid" "$code" "$out_bytes" "$err_bytes"
	# No more than was counted, whatever still writes there. BSD head refuses a count of 0.
	[ "$out_bytes" -eq 0 ] || head -c "$out_bytes" "$out"
	[ "$err_bytes" -eq 0 ] || head -c "$err_bytes" "$err"
done
