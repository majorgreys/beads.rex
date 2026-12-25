#!/bin/sh
# Tests lua/beads/helper.sh, run under sh and, where there is one, dash.

set -u

tests=$(cd "$(dirname "$0")" && pwd)
helper=$tests/../lua/beads/helper.sh
fake=$tests/fake_bd.sh
nonce=0123456789abcdef
tab=$(printf '\t')
failures=0

tmp=$(cd "$(mktemp -d)" && pwd -P) || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin" "$tmp/a dir"

# The helper keeps its files under TMPDIR, so each test starts with an empty one of its own.
TMPDIR=$tmp/t
export TMPDIR
umask 022

fail() {
	echo "FAIL ($shell) $current: $1" >&2
	failures=$((failures + 1))
}

equal() { # what got want
	[ "$2" = "$3" ] || fail "$1: got '$2', want '$3'"
}

same_bytes() { # got want
	cmp -s "$1" "$2" || {
		fail "bytes differ"
		od -c "$1" >&2
		echo "want:" >&2
		od -c "$2" >&2
	}
}

# One request line: each argument is a field.
request() {
	line=$1
	shift
	for field in "$@"; do
		line=$line$tab$field
	done
	printf '%s\n' "$line"
}

# Feeds $tmp/in to a helper; its replies land in $tmp/got.
run() { # [bd path]
	PATH="$tmp/bin:$PATH" "$shell" "$helper" "$nonce" "${1-$fake}" <"$tmp/in" >"$tmp/got" 2>"$tmp/helper_err" &
	helper_pid=$!
	wait "$helper_pid"
	equal "helper exit" "$?" 0
	equal "helper stderr" "$(cat "$tmp/helper_err")" ""
}

size() {
	echo $(($(wc -c <"$1")))
}

# The bytes a whole reply should be.
reply() { # rid code stdout_file stderr_file
	printf '%s %s start\n' "$nonce" "$1"
	printf '%s %s done %s %s %s\n' "$nonce" "$1" "$2" "$(size "$3")" "$(size "$4")"
	cat "$3" "$4"
}

# For replies whose stderr comes from the shell: sets code, out_bytes, err_bytes and body from $tmp/got.
read_reply() { # rid
	equal "start line" "$(sed -n 1p "$tmp/got")" "$nonce $1 start"
	header=$(sed -n 2p "$tmp/got")
	# shellcheck disable=SC2086 # split the header into its words
	set -- $header
	code=${4-} out_bytes=${5-} err_bytes=${6-}
	tail -n +3 "$tmp/got" >"$tmp/body"
	body=$(cat "$tmp/body")
	equal "body length" "$(size "$tmp/body")" $((out_bytes + err_bytes))
}

: >"$tmp/empty"

test_round_trip() {
	# shellcheck disable=SC2016 # $HOME must reach bd as written
	request 1 "$tmp/a dir" - show 'two  words' '$HOME' ';' '*' 'a\tb' '$(id)' >"$tmp/in"
	run
	# shellcheck disable=SC2016
	printf '%s\n' show 'two  words' '$HOME' ';' '*' 'a\tb' '$(id)' "cwd=$tmp/a dir" 'beads_dir=unset' >"$tmp/out"
	reply 1 0 "$tmp/out" "$tmp/empty" >"$tmp/want"
	same_bytes "$tmp/got" "$tmp/want"
}

test_beads_dir_set_and_unset() {
	{
		request 1 "$tmp" "$tmp/a dir"
		request 2 "$tmp" -
	} >"$tmp/in"
	BEADS_DIR=/inherited
	export BEADS_DIR
	run
	unset BEADS_DIR
	printf 'cwd=%s\nbeads_dir=%s\n' "$tmp" "$tmp/a dir" >"$tmp/out1"
	printf 'cwd=%s\nbeads_dir=unset\n' "$tmp" >"$tmp/out2"
	{
		reply 1 0 "$tmp/out1" "$tmp/empty"
		reply 2 0 "$tmp/out2" "$tmp/empty"
	} >"$tmp/want"
	same_bytes "$tmp/got" "$tmp/want"
}

test_hostile_output_lengths() {
	{
		request 1 "$tmp" - hostile
		request 2 "$tmp" - fail
	} >"$tmp/in"
	run
	"$fake" hostile >"$tmp/out"
	echo 'fake bd: it failed' >"$tmp/err"
	{
		reply 1 0 "$tmp/out" "$tmp/empty"
		reply 2 1 "$tmp/empty" "$tmp/err"
	} >"$tmp/want"
	same_bytes "$tmp/got" "$tmp/want"
}

test_exit_and_stderr() {
	request 7 "$tmp" - fail >"$tmp/in"
	run
	echo 'fake bd: it failed' >"$tmp/err"
	reply 7 1 "$tmp/empty" "$tmp/err" >"$tmp/want"
	same_bytes "$tmp/got" "$tmp/want"
}

test_bad_cwd_exit_2() {
	request 1 "$tmp/no such dir" - list >"$tmp/in"
	run
	read_reply 1
	equal code "$code" 2
	equal "stdout bytes" "$out_bytes" 0
	case $body in
	*"no such dir"*) ;;
	*) fail "stderr does not name the folder: $body" ;;
	esac
}

test_missing_bd_127() {
	request 1 "$tmp" - list >"$tmp/in"
	run "$tmp/no-such-bd"
	read_reply 1
	equal code "$code" 127
	equal "stdout bytes" "$out_bytes" 0
	[ "${err_bytes:-0}" -gt 0 ] || fail "no message on stderr"
}

test_order_preserved() {
	{
		request 1 "$tmp" - slow
		request 2 "$tmp" - fail
		request 3 "$tmp" - hostile
	} >"$tmp/in"
	run
	echo slept >"$tmp/out1"
	echo 'fake bd: it failed' >"$tmp/err2"
	"$fake" hostile >"$tmp/out3"
	{
		reply 1 0 "$tmp/out1" "$tmp/empty"
		reply 2 1 "$tmp/empty" "$tmp/err2"
		reply 3 0 "$tmp/out3" "$tmp/empty"
	} >"$tmp/want"
	same_bytes "$tmp/got" "$tmp/want"
}

# bd must not read the request lines that are waiting behind it.
test_bd_gets_no_stdin() {
	{
		request 1 "$tmp" - stdin
		request 2 "$tmp" - fail
	} >"$tmp/in"
	run
	echo 'stdin:' >"$tmp/out"
	echo 'fake bd: it failed' >"$tmp/err"
	{
		reply 1 0 "$tmp/out" "$tmp/empty"
		reply 2 1 "$tmp/empty" "$tmp/err"
	} >"$tmp/want"
	same_bytes "$tmp/got" "$tmp/want"
}

test_short_line_is_skipped() {
	{
		echo
		request 1 "$tmp"
		request 2 "$tmp" - fail
	} >"$tmp/in"
	run
	echo 'fake bd: it failed' >"$tmp/err"
	reply 2 1 "$tmp/empty" "$tmp/err" >"$tmp/want"
	same_bytes "$tmp/got" "$tmp/want"
}

# What the helper has left under TMPDIR.
left() {
	ls -A "$TMPDIR"
}

# A directory such as a helper leaves: name, and the PID to note in it, if any.
leftover() {
	mkdir "$TMPDIR/$1"
	echo 'issue text' >"$TMPDIR/$1/out"
	[ $# -lt 2 ] || echo "$2" >"$TMPDIR/$1/pid"
}

# The PID of a process that has ended.
dead_pid() {
	sh -c 'echo $$'
}

test_eof_exits_and_cleans() {
	request 1 "$tmp" - list >"$tmp/in"
	run
	equal "left behind" "$(left)" ""
}

test_own_dir_is_private_and_names_the_helper() {
	request 1 "$tmp" - pidfile >"$tmp/in"
	run
	printf '%s\ndrwx------\n' "$helper_pid" >"$tmp/out"
	reply 1 0 "$tmp/out" "$tmp/empty" >"$tmp/want"
	same_bytes "$tmp/got" "$tmp/want"
}

test_start_removes_dead_leftovers() {
	leftover beads.rex.00000000000dead0 "$(dead_pid)"
	leftover beads.rex.1111111111111111
	leftover beads.rex.2222222222222222 ''
	leftover beads.rex.3333333333333333 $$
	leftover unrelated
	: >"$tmp/in"
	run
	equal "left" "$(left)" "beads.rex.3333333333333333
unrelated"
	equal "live dir" "$(cat "$TMPDIR/beads.rex.3333333333333333/out")" 'issue text'
}

# Only a name a helper could have made is touched: "beads.rex." and the 16 lowercase hex characters of a nonce.
test_start_keeps_what_no_helper_made() {
	for name in beads.rex beads.rex.0123456789abcdeg beads.rex.ABCDEFABCDEFABCD \
		beads.rex.0123456789abcde beads.rex.0123456789abcdef0 beads.rex.0123456789abcdef.bak; do
		leftover "$name"
	done
	mkdir "$TMPDIR/target"
	echo 'mine' >"$TMPDIR/target/file"
	ln -s target "$TMPDIR/beads.rex.4444444444444444"
	want=$(left)
	: >"$tmp/in"
	run
	equal "left" "$(left)" "$want"
	equal "linked file" "$(cat "$TMPDIR/target/file")" mine
}

# Another helper that starts just as this one makes its directory must leave it alone.
test_start_during_another_start() {
	rm -f "$tmp/raced"
	cat >"$tmp/bin/mkdir" <<EOF
#!/bin/sh
$(command -v mkdir) "\$@" || exit 1
[ -e "$tmp/raced" ] || {
	: >"$tmp/raced"
	"$shell" "$helper" fedcba9876543210 "$fake" </dev/null
}
EOF
	chmod +x "$tmp/bin/mkdir"
	request 1 "$tmp" - fail >"$tmp/in"
	run
	rm "$tmp/bin/mkdir"
	[ -e "$tmp/raced" ] || fail "the second helper never ran"
	echo 'fake bd: it failed' >"$tmp/err"
	reply 1 1 "$tmp/empty" "$tmp/err" >"$tmp/want"
	same_bytes "$tmp/got" "$tmp/want"
	equal "left behind" "$(left)" ""
}

test_refuses_a_taken_dir() {
	leftover "beads.rex.$nonce" $$
	request 1 "$tmp" - list >"$tmp/in"
	if "$shell" "$helper" "$nonce" "$fake" <"$tmp/in" >"$tmp/got" 2>"$tmp/helper_err"; then
		fail "ran with its directory already there"
	fi
	equal "output" "$(cat "$tmp/got")" ""
	equal "their file" "$(cat "$TMPDIR/beads.rex.$nonce/out")" 'issue text'
	equal "left" "$(left)" "beads.rex.$nonce"
}

# Where TMPDIR is shared, anyone may make the helper's dir, whose name is no secret, between the look for it and the
# rename: mv then moves into that dir, and bd's output would be written where its maker reads it. $1 is what the
# other one plants there: dir, dir-with-pid (naming this helper) or link.
raced_rename() {
	mkdir "$TMPDIR/theirs"
	cat >"$tmp/bin/mv" <<EOF
#!/bin/sh
for last in "\$@"; do :; done
case $1 in
dir) mkdir "\$last" ;;
dir-with-pid) mkdir "\$last" && echo "\$PPID" >"\$last/pid" ;;
link) ln -s theirs "\$last" ;;
esac
exec $(command -v mv) "\$@"
EOF
	chmod +x "$tmp/bin/mv"
	request 1 "$tmp" - list >"$tmp/in"
	if PATH="$tmp/bin:$PATH" "$shell" "$helper" "$nonce" "$fake" <"$tmp/in" >"$tmp/got" 2>"$tmp/helper_err"; then
		fail "$1: ran in a dir that it did not make"
	fi
	rm "$tmp/bin/mv"
	equal "$1: output" "$(cat "$tmp/got")" ""
	equal "$1: stderr" "$(cat "$tmp/helper_err")" "helper.sh: $TMPDIR/beads.rex.$nonce is not the dir it made"
	equal "$1: bd's output there" "$(find "$TMPDIR" -name out -o -name err)" ""
}

test_refuses_a_dir_made_under_the_rename() {
	raced_rename dir
}

test_refuses_a_dir_that_names_it() {
	raced_rename dir-with-pid
}

test_refuses_a_link_made_under_the_rename() {
	raced_rename link
}

# A process bd left behind may still write after the sizes are counted; the reply must hold what was counted.
test_body_is_what_was_counted() {
	# A wc that, once both sizes of a reply are counted, appends to both files.
	: >"$tmp/counts"
	cat >"$tmp/bin/wc" <<EOF
#!/bin/sh
$(command -v wc) "\$@" || exit 1
echo >>"$tmp/counts"
[ \$((\$($(command -v wc) -l <"$tmp/counts") % 2)) -ne 0 ] || {
	echo late >>"\$TMPDIR/beads.rex.$nonce/out"
	echo late >>"\$TMPDIR/beads.rex.$nonce/err"
}
EOF
	chmod +x "$tmp/bin/wc"
	{
		request 1 "$tmp" - fail
		request 2 "$tmp" - stdin
	} >"$tmp/in"
	run
	rm "$tmp/bin/wc"
	echo 'fake bd: it failed' >"$tmp/err"
	echo 'stdin:' >"$tmp/out"
	{
		reply 1 1 "$tmp/empty" "$tmp/err"
		reply 2 0 "$tmp/out" "$tmp/empty"
	} >"$tmp/want"
	same_bytes "$tmp/got" "$tmp/want"
}

# A relative folder is taken as written: CDPATH is not searched, and a leading "-" is not an option.
test_cwd_is_taken_as_written() {
	mkdir -p "$tmp/-x"
	{
		request 1 'a dir' - list
		request 2 -x -
	} >"$tmp/in"
	before=$PWD
	cd "$tmp/bin" || exit 1
	CDPATH=$tmp run
	equal "CDPATH ignored" "$(sed -n 2p "$tmp/got" | cut -d' ' -f1-4)" "$nonce 1 done 2"
	cd "$tmp" || exit 1
	request 2 -x - >"$tmp/in"
	run
	cd "$before" || exit 1
	printf 'cwd=%s\nbeads_dir=unset\n' "$tmp/-x" >"$tmp/out"
	reply 2 0 "$tmp/out" "$tmp/empty" >"$tmp/want"
	same_bytes "$tmp/got" "$tmp/want"
}

# Rex kills with one SIGTERM to the helper's process group. The helper must go at once, even while a bd that
# ignores TERM is still running, and the start line must already be out. The next helper clears what it left.
test_kill_ends_at_once() {
	request 1 "$tmp" - stubborn >"$tmp/in"
	# shellcheck disable=SC2016 # perl, not sh
	result=$(perl -MPOSIX=WNOHANG -e '
		my ($in, $out, @command) = @ARGV;
		my $pid = fork();
		if (!$pid) {
			setpgrp(0, 0);
			open(STDIN, "<", $in) or die;
			open(STDOUT, ">", $out) or die;
			open(STDERR, ">", "$out.err") or die; # bash reports the killed child there
			exec @command or die;
		}
		sleep 1;
		kill "TERM", -$pid;
		sleep 1;
		print waitpid($pid, WNOHANG) == $pid ? "gone" : "alive";
		kill "KILL", -$pid;
	' "$tmp/in" "$tmp/got" "$shell" "$helper" "$nonce" "$fake")
	equal "helper after TERM" "$result" gone
	equal "output" "$(cat "$tmp/got")" "$nonce 1 start"
	: >"$tmp/in"
	run
	equal "left after the next start" "$(left)" ""
}

ran=0 skipped=''
for shell in sh dash; do
	command -v "$shell" >/dev/null || {
		echo "helper_test: SKIP $shell: it is not installed, so helper.sh was not tested under it"
		skipped="$skipped $shell"
		continue
	}
	for current in test_round_trip test_beads_dir_set_and_unset test_hostile_output_lengths test_exit_and_stderr \
		test_bad_cwd_exit_2 test_missing_bd_127 test_order_preserved test_bd_gets_no_stdin \
		test_short_line_is_skipped test_eof_exits_and_cleans test_own_dir_is_private_and_names_the_helper \
		test_start_removes_dead_leftovers test_start_keeps_what_no_helper_made test_start_during_another_start \
		test_refuses_a_taken_dir test_refuses_a_dir_made_under_the_rename test_refuses_a_dir_that_names_it \
		test_refuses_a_link_made_under_the_rename test_body_is_what_was_counted test_cwd_is_taken_as_written test_kill_ends_at_once; do
		rm -rf "$TMPDIR"
		mkdir "$TMPDIR"
		"$current"
		ran=$((ran + 1))
	done
done

echo "helper_test: $ran run, $failures failures${skipped:+, SKIPPED under:$skipped}"
[ "$failures" -eq 0 ]
