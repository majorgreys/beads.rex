#!/bin/sh
# Stands in for bd in helper_test.sh. The first argument picks a behaviour; otherwise it prints what it was given.

case ${1-} in
hostile)
	# Looks like a reply header (with the wrong nonce), has a NUL byte and no final newline.
	printf 'feedface 1 done 0 0 0\n\000tail'
	;;
slow)
	sleep 2
	echo slept
	;;
stubborn)
	trap '' TERM
	sleep 3
	;;
fail)
	echo 'fake bd: it failed' >&2
	exit 1
	;;
pidfile)
	cat "$TMPDIR"/beads.rex.*/pid
	# shellcheck disable=SC2012 # only the mode is read
	ls -ld "$TMPDIR"/beads.rex.* | cut -c1-10
	;;
stdin)
	echo 'stdin:'
	cat
	;;
*)
	for arg in "$@"; do
		printf '%s\n' "$arg"
	done
	printf 'cwd=%s\n' "$(pwd)"
	printf 'beads_dir=%s\n' "${BEADS_DIR-unset}"
	;;
esac
