#!/bin/sh
# Tests install.sh in throwaway homes with a stand-in rex and bd. It talks to no Rex server and no network: the
# release it fetches is a local git repository. The lines that it writes into init.lua are also run, by luajit.
#
#   SHELL_UNDER_TEST   the shell that runs install.sh (sh)

set -u

root=$(cd "$(dirname "$0")/.." && pwd)
script=$root/install.sh
failures=0

tmp=$(cd "$(mktemp -d)" && pwd -P) || exit 1
trap 'rm -rf "$tmp"' EXIT

# The stand-ins. rex answers `server status`, `version` and `config check` from STUB_* variables and writes each
# call to $STUB_LOG.
mkdir "$tmp/bin" "$tmp/nobd"
cat >"$tmp/bin/rex" <<'STUB'
#!/bin/sh
echo "$*" >>"$STUB_LOG"
[ "${1:-}" = --autostart=false ] && shift
case "${1:-} ${2:-}" in
"server status")
	[ -n "${STUB_SERVER:-}" ] || {
		echo "Error: no server is running" >&2
		exit 1
	}
	printf 'endpoint: unix:///nowhere\npid: 1\nversion: %s\napi: revision 69\n' "$STUB_SERVER"
	;;
"version ")
	printf 'rex %s\ncommit: 0\n' "${STUB_CLI:-1.1.0-preview.4}"
	;;
"config check")
	[ "${STUB_CHECK:-}" = cannot ] && {
		echo 'Error: unknown command "check" for "rex config"' >&2
		exit 2
	}
	# A check that ran names the file first, as Rex does.
	echo "path: $3"
	# Something of the user's that only works with the installer's lines there.
	if [ "${STUB_CHECK:-}" = needs ] && ! grep -q 'require("beads")' "$3"; then
		echo "error: init.lua:3: attempt to index global 'beads_ok'"
		exit 1
	fi
	# The uninstaller is ended from outside while it waits for the check of what it wrote.
	if [ "${STUB_CHECK:-}" = end-without ] && ! grep -q 'require("beads")' "$3"; then
		kill -TERM "$PPID"
		sleep 1
	fi
	[ "${STUB_CHECK:-}" = broken ] && {
		echo "error: init.lua:1: something of the user's"
		exit 1
	}
	if grep -q 'require("beads")' "$3"; then
		# The installer is ended from outside while it waits for the check.
		[ "${STUB_CHECK:-}" = "end" ] && {
			kill -TERM "$PPID"
			sleep 1
		}
		[ "${STUB_CHECK:-}" = refuse ] && {
			echo "error: init.lua: module beads not found"
			exit 1
		}
		case ${STUB_CHECK:-} in
		silent) ;;
		# What Rex 1.1.0-preview.4 says of a block.lua that does not parse, with exit 0 (docs/verified.md, "A load error").
		ignored) echo 'warning beads/init.lua:44: rex.plugin: member "module": beads/block.lua does not parse, so this entry is ignored and plugin "yt.lotus.beads" is kept as it was' ;;
		*) printf 'plugins: 1\n  yt.lotus.beads: Lua module beads.block, /somewhere/beads/block.lua (beads/init.lua:44)\n' ;;
		esac
	fi
	;;
*)
	echo "the stand-in rex has no $*" >&2
	exit 2
	;;
esac
STUB
printf '#!/bin/sh\necho "bd version 1.4.1 (stub)"\n' >"$tmp/bin/bd"
chmod +x "$tmp/bin/rex" "$tmp/bin/bd"
cp "$tmp/bin/rex" "$tmp/nobd/rex"

# A release to fetch: the working tree's lua folder as a git repository, which stands in for the public one.
origin=$tmp/origin
git init --quiet --initial-branch=main "$origin"
cp -R "$root/lua" "$origin/"
commit() {
	git -C "$origin" add lua
	git -C "$origin" -c user.name=test -c user.email=test@example.com commit --quiet -m "$1"
}
commit one
git -C "$origin" tag v0.1.0

fail() {
	echo "FAIL $current: $1" >&2
	sed 's/^/    /' "$tmp/out" >&2
	failures=$((failures + 1))
}

new_home() {
	current=$1
	home="$tmp/home.$2"
	config=$home/.config/rex/init.lua
	link=$home/.config/rex/beads
	checkout=$home/.local/share/rex/beads.rex
	mkdir -p "$home/.config/rex"
	STUB_LOG=$home/rex.log
	: >"$STUB_LOG"
}

# run WANTED_EXIT [VARIABLE=VALUE...] [ARGUMENT...]
run() {
	wanted=$1
	shift
	vars=
	while [ $# -gt 0 ]; do
		case $1 in
		*=*) vars="$vars $1" ;;
		*) break ;;
		esac
		shift
	done
	code=0
	# shellcheck disable=SC2086 # the variables are words
	env -i HOME="$home" PATH="$tmp/bin:/usr/bin:/bin" STUB_LOG="$STUB_LOG" STUB_SERVER=1.1.0-preview.4 \
		BEADS_REX_REPO="$repo" $vars "${SHELL_UNDER_TEST:-sh}" "$script" "$@" >"$tmp/out" 2>&1 || code=$?
	[ "$code" = "$wanted" ] || fail "exit $code, want $wanted"
}

# Where releases come from. Empty, so that no test reaches GitHub, unless a test names one.
repo=

says() { grep -qF -e "$1" "$tmp/out" || fail "does not say: $1"; }
same() { cmp -s "$1" "$2" || fail "$1 is not as $2"; }
linked_to() { [ "$(readlink "$link" 2>/dev/null)" = "$1" ] || fail "the link is $(readlink "$link" 2>&1), want $1"; }
no_link() { [ ! -e "$link" ] && [ ! -L "$link" ] || fail "there is a link"; }
absent() { [ ! -e "$1" ] || fail "$1 is there"; }
empty() { [ -f "$1" ] && [ ! -s "$1" ] || fail "$1 is not an empty file"; }
released() { git -C "$checkout" describe --tags --exact-match 2>/dev/null; }

BLOCK='-- beads.rex begin
local beads_ok, beads_err = pcall(function() require("beads").setup({}) end)
if beads_ok then rex.bind("alt+cmd+b", "beads") else rex.log("error", "beads.rex did not load: " .. tostring(beads_err)) end
-- beads.rex end'

USERS='-- my own config
rex.bind("alt+cmd+k", "clear")
local tasks = "nothing to do with this plugin"'

# --- from a local checkout ---

new_home "a first install from a checkout" from
run 0 --from "$root"
linked_to "$root/lua/beads"
[ "$(cat "$config")" = "$BLOCK" ] || fail "init.lua is not the four lines"
says "Reload Config"
absent "$checkout"
grep -q -- '--autostart=false config check' "$STUB_LOG" || fail "rex config check did not run"
grep -v -- '^--autostart=false ' "$STUB_LOG" | grep -q . && fail "a rex call could have started a server"

current="a second run changes nothing"
cp "$config" "$tmp/before"
run 0 --from "$root"
same "$config" "$tmp/before"
linked_to "$root/lua/beads"
says "has the lines already"

current="uninstall after a first install leaves the file, empty"
run 0 --uninstall
no_link
empty "$config"
[ -f "$root/lua/beads/init.lua" ] || fail "the checkout it was installed from is gone"

new_home "install and uninstall leave a pre-existing manual link" manual-link
ln -s "$root/lua/beads" "$link"
run 0 --from "$root"
linked_to "$root/lua/beads"
run 0 --uninstall
linked_to "$root/lua/beads"
says "not recorded as an installer-created link"

new_home "the user's lines stay" users
printf '%s\n' "$USERS" >"$config"
cp "$config" "$tmp/users"
run 0 --from "$root"
[ "$(cat "$config")" = "$USERS
$BLOCK" ] || fail "init.lua is not the user's lines and then ours"
current="uninstall leaves the user's lines"
run 0 --uninstall
same "$config" "$tmp/users"
no_link
current="uninstall twice"
run 0 --uninstall
same "$config" "$tmp/users"

new_home "a last line without a newline" newline
printf 'local a = 1' >"$config"
run 0 --from "$root"
[ "$(cat "$config")" = "local a = 1
$BLOCK" ] || fail "the block is not on lines of its own"

new_home "a bd that is not on the PATH is named" bd
run 0 --from "$root" --bd "$tmp/bin/bd"
grep -qF "require(\"beads\").setup({ bd = \"$tmp/bin/bd\" })" "$config" || fail "no bd setting in init.lua"
current="a second run with another bd writes that one"
cp "$tmp/bin/bd" "$tmp/bin/bd2"
run 0 --from "$root" --bd "$tmp/bin/bd2"
grep -qF "setup({ bd = \"$tmp/bin/bd2\" })" "$config" || fail "the bd setting was not rewritten"
[ "$(grep -c 'beads_ok, beads_err' "$config")" = 1 ] || fail "not one setup line"
[ "$(wc -l <"$config" | tr -d ' ')" = 4 ] || fail "not four lines"
says "bd = \"$tmp/bin/bd2\""
current="a second run without --bd keeps the bd that is there"
cp "$config" "$tmp/before"
run 0 --from "$root"
same "$config" "$tmp/before"
current="--bd on a first install that had none"
run 0 --uninstall
run 0 --from "$root"
run 0 --from "$root" --bd "$tmp/bin/bd"
grep -qF "setup({ bd = \"$tmp/bin/bd\" })" "$config" || fail "the bd setting was not written"
current="--bd and a setup line that was changed by hand: it says so and changes nothing"
sed 's/setup({ bd = [^}]*})/setup({ scope = "ready" })/' "$config" >"$tmp/edited" && cat "$tmp/edited" >"$config"
grep -q 'scope = "ready"' "$config" || fail "the test did not edit the line"
run 1 --from "$root" --bd "$tmp/bin/bd2"
same "$config" "$tmp/edited"
says "by hand"
says "bd = \"$tmp/bin/bd2\""
current="a bd path that is not a program"
run 1 --from "$root" --bd "$tmp/bin/nothing"
says "is not a program"
current="a bd path that is relative"
run 1 --from "$root" --bd bin/bd
says "absolute"

# --- what it refuses ---

new_home "rex config check fails with the new lines: all is as before" rollback
printf '%s\n' "$USERS" >"$config"
cp "$config" "$tmp/users"
run 1 STUB_CHECK=refuse --from "$root"
same "$config" "$tmp/users"
no_link
says "module beads not found"
says "are as they were"

new_home "rex config check cannot run: it says that, and blames no file" cannot
printf '%s\n' "$USERS" >"$config"
run 1 STUB_CHECK=cannot --from "$root"
same "$config" "$tmp/users"
no_link
says "could not run rex config check: Error: unknown command"
grep -q "finds errors" "$tmp/out" && fail "it blames init.lua"

new_home "ended while the check runs: all is put back" ended
printf '%s\n' "$USERS" >"$config"
run 143 STUB_CHECK=end --from "$root"
same "$config" "$tmp/users"
no_link

new_home "rex config check fails and there was no init.lua" rollback2
run 1 STUB_CHECK=refuse --from "$root"
absent "$config"
no_link

new_home "the check passes but Rex does not list the plugin" silent
printf '%s\n' "$USERS" >"$config"
run 1 STUB_CHECK=silent --from "$root"
same "$config" "$tmp/users"
no_link
says "yt.lotus.beads"

new_home "Rex warns that it ignores the plugin, and exits 0" ignored
printf '%s\n' "$USERS" >"$config"
run 1 STUB_CHECK=ignored --from "$root"
same "$config" "$tmp/users"
no_link
says "does not parse"
says "does not list the plugin"

new_home "an init.lua that fails before anything is added stays" broken
printf '%s\n' "$USERS" >"$config"
run 1 STUB_CHECK=broken --from "$root"
same "$config" "$tmp/users"
no_link
says "something of the user's"
says "Mend it"

new_home "an old server" old
for version in 1.1.0-preview.3 1.0.2 1.1.0-preview.3.9 0.9.0; do
	current="server $version is refused"
	run 1 STUB_SERVER="$version" --from "$root"
	says "Rex Server 1.1.0-preview.4 or newer"
	says "$version"
	absent "$config"
	no_link
done
for version in 1.1.0-preview.4 1.1.0-preview.10 1.1.0 1.1.1-preview.1 1.2.0 2.0.0-preview.1 1.1.0-rc.1; do
	current="server $version is taken"
	run 0 STUB_SERVER="$version" --from "$root"
	run 0 --uninstall
done

new_home "no server runs: the version of rex itself counts" cli
run 1 STUB_SERVER= STUB_CLI=1.1.0-preview.2 --from "$root"
says "1.1.0-preview.2"
no_link
run 0 STUB_SERVER= STUB_CLI=1.1.0-preview.4 --from "$root"
linked_to "$root/lua/beads"

new_home "a version that cannot be read" unread
run 1 STUB_SERVER=banana --from "$root"
says "banana"
no_link

new_home "no bd" nobd
code=0
env -i HOME="$home" PATH="$tmp/nobd:/usr/bin:/bin" STUB_LOG="$STUB_LOG" STUB_SERVER=1.1.0-preview.4 \
	sh "$script" --from "$root" >"$tmp/out" 2>&1 || code=$?
[ "$code" = 1 ] || fail "exit $code, want 1"
says "bd is not on the PATH"
says "https://github.com/gastownhall/beads"
absent "$config"
no_link

new_home "no rex" norex
code=0
env -i HOME="$home" PATH="/usr/bin:/bin" sh "$script" --from "$root" >"$tmp/out" 2>&1 || code=$?
[ "$code" = 1 ] || fail "exit $code, want 1"
says "Rex is not here"

new_home "something else has the link's name" taken
mkdir "$link"
run 1 --from "$root"
says "is something else"
[ -d "$link" ] && [ ! -L "$link" ] || fail "the folder was replaced"
absent "$config"

new_home "a home and a checkout with a space in their names" "with space"
mkdir -p "$tmp/check out"
cp -R "$root/lua" "$tmp/check out/"
printf '%s\n' "$USERS" >"$config"
run 0 --from "$tmp/check out" --bd "$tmp/bin/bd"
linked_to "$tmp/check out/lua/beads"
[ -f "$link/init.lua" ] || fail "the link leads nowhere"
grep -q 'beads.rex begin' "$config" || fail "no lines in init.lua"
run 0 --uninstall
same "$config" "$tmp/users"
no_link

new_home "an init.lua that is a link stays a link, at install and at uninstall" symlink
mkdir "$home/dotfiles"
printf '%s\n' "$USERS" >"$home/dotfiles/init.lua"
ln -s "$home/dotfiles/init.lua" "$config"
run 0 --from "$root"
[ -L "$config" ] || fail "install replaced the link"
grep -q 'beads.rex begin' "$home/dotfiles/init.lua" || fail "the lines are not in the file behind the link"
run 0 --uninstall
[ -L "$config" ] || fail "uninstall replaced the link"
same "$home/dotfiles/init.lua" "$tmp/users"
printf '%s\n' "$BLOCK" >"$home/dotfiles/init.lua"
run 0 --uninstall
[ -L "$config" ] || fail "uninstall removed the link of a file with nothing else in it"
empty "$home/dotfiles/init.lua"

# The lines in a real Lua, with a stand-in rex table: a plugin that raises must not stop what comes after.
new_home "a plugin that raises does not stop the rest of init.lua" raises
printf '%s\n' 'rex.bind("alt+cmd+k", "before")' >"$config"
run 0 --from "$root"
printf '%s\n' 'rex.bind("alt+cmd+j", "after")' >>"$config"
mkdir "$home/raises" "$home/loads"
echo 'error("boom in the plugin")' >"$home/raises/beads.lua"
echo 'return { setup = function() print("setup ran") end }' >"$home/loads/beads.lua"
cat >"$home/run.lua" <<'LUA'
package.path = arg[1] .. "/?.lua"
rex = {
	bind = function(key, action) print("bind " .. key .. " " .. action) end,
	log = function(level, message) print("log " .. level .. " " .. message) end,
}
dofile(arg[2])
LUA
luajit "$home/run.lua" "$home/raises" "$config" >"$tmp/out" 2>&1 || fail "init.lua stopped with an error"
says "bind alt+cmd+k before"
says "bind alt+cmd+j after"
says "log error beads.rex did not load: "
says "boom in the plugin"
grep -q 'alt+cmd+b' "$tmp/out" && fail "the key was bound to an action that is not there"
current="and with a plugin that loads, the same lines set it up and bind the key"
luajit "$home/run.lua" "$home/loads" "$config" >"$tmp/out" 2>&1 || fail "init.lua stopped with an error"
[ "$(cat "$tmp/out")" = "bind alt+cmd+k before
setup ran
bind alt+cmd+b beads
bind alt+cmd+j after" ] || fail "not the four lines in order"

new_home "a folder that is no checkout" nocheckout
mkdir "$tmp/empty"
run 1 --from "$tmp/empty"
says "no lua/beads"
current="--from without a path"
run 1 --from
says "--from needs"
current="an option it does not have"
run 1 --force
says "unknown option --force"

new_home "--bd and an init.lua that loads beads by hand" byhandbd
printf 'require("beads").setup({ scope = "ready" })\n' >"$config"
cp "$config" "$tmp/before"
run 1 --from "$root" --bd "$tmp/bin/bd"
same "$config" "$tmp/before"
no_link
says "by hand"

new_home "an init.lua that loads beads by hand stays" byhand
printf 'require("beads").setup({ scope = "ready" })\n' >"$config"
cp "$config" "$tmp/before"
run 0 --from "$root"
same "$config" "$tmp/before"
linked_to "$root/lua/beads"
says "loads beads already"
current="and uninstall leaves that line and says so"
run 0 --uninstall
same "$config" "$tmp/before"
no_link
says "still"

new_home "a begin mark without its end: uninstall takes nothing out" marks
printf '%s\n' "local a = 1" "-- beads.rex begin" 'require("beads").setup({})' "local b = 2" >"$config"
cp "$config" "$tmp/before"
run 1 --uninstall
same "$config" "$tmp/before"
says "by hand"

new_home "lines changed between the marks survive a second run, and go with uninstall" edited
printf '%s\n' "$USERS" >"$config"
run 0 --from "$root"
sed 's/setup({})/setup({ scope = "ready" })/' "$config" >"$tmp/edited" && cat "$tmp/edited" >"$config"
grep -q 'scope = "ready"' "$config" || fail "the test did not edit the line"
run 0 --from "$root"
same "$config" "$tmp/edited"
run 0 --uninstall
[ "$(cat "$config")" = "$USERS" ] || fail "uninstall left something of the block"

# --- uninstall puts back what it cannot take out safely ---

new_home "uninstall: the check fails without the lines, so init.lua is as it was" unneeds
printf '%s\n' "$USERS" >"$config"
run 0 --from "$root"
cp "$config" "$tmp/installed"
run 1 STUB_CHECK=needs --uninstall
same "$config" "$tmp/installed"
linked_to "$root/lua/beads"
says "attempt to index global"
says "is as it was"

new_home "uninstall: ended while its check runs, init.lua is as it was" unended
printf '%s\n' "$USERS" >"$config"
run 0 --from "$root"
cp "$config" "$tmp/installed"
run 143 STUB_CHECK=end-without --uninstall
same "$config" "$tmp/installed"
linked_to "$root/lua/beads"

new_home "uninstall: an init.lua that failed already is no reason to keep the lines" unbroken
printf '%s\n' "$USERS" >"$config"
cp "$config" "$tmp/users"
run 0 --from "$root"
run 0 STUB_CHECK=broken --uninstall
same "$config" "$tmp/users"
no_link

new_home "uninstall: a rex that cannot check is no reason either" uncannot
printf '%s\n' "$USERS" >"$config"
run 0 --from "$root"
run 0 STUB_CHECK=cannot --uninstall
same "$config" "$tmp/users"
no_link

new_home "uninstall: without a rex" unnorex
printf '%s\n' "$USERS" >"$config"
run 0 --from "$root"
code=0
env -i HOME="$home" PATH="/usr/bin:/bin" "${SHELL_UNDER_TEST:-sh}" "$script" --uninstall >"$tmp/out" 2>&1 || code=$?
[ "$code" = 0 ] || fail "exit $code, want 0"
same "$config" "$tmp/users"
no_link

# --- a second signal while everything is put back ---

new_home "interrupted again while it puts things back: it still puts all of it back" twice
cat >"$tmp/bin/rm" <<SHIM
#!/bin/sh
# The first thing put back is init.lua, which was not there: removed. Whoever stops the installer does it again here.
[ "\$*" = "-f $config" ] && kill -INT "\$PPID"
exec /bin/rm "\$@"
SHIM
chmod +x "$tmp/bin/rm"
run 1 STUB_CHECK=refuse --from "$root"
/bin/rm "$tmp/bin/rm"
absent "$config"
no_link
says "are as they were"

# --- the key ---

LOG_ONLY='if not beads_ok then rex.log("error", "beads.rex did not load: " .. tostring(beads_err)) end'

for theirs in 'rex.bind("alt+cmd+b", "mine")' 'rex.bind( "Cmd+Alt+B", function() end)' "rex.bind('cmd+alt+b', 'x') -- mine"; do
	new_home "an init.lua that binds the key already keeps its binding: $theirs" "key$(echo "$theirs" | cksum | cut -d' ' -f1)"
	printf '%s\n' "$theirs" >"$config"
	run 0 --from "$root"
	grep -qF 'require("beads").setup({})' "$config" || fail "no setup line"
	grep -qF ', "beads")' "$config" && fail "it bound the key over the user's"
	grep -qxF -e "$LOG_ONLY" "$config" || fail "a plugin that does not load is not logged"
	says "binds alt+cmd+b already"
	says "--key"
	says "Reload Config"
	run 0 --uninstall
	[ "$(cat "$config")" = "$theirs" ] || fail "uninstall did not leave the user's line"
done

new_home "a binding in a comment is no binding" keycomment
printf '%s\n' '  -- rex.bind("alt+cmd+b", "old")' 'local s = "alt+cmd+bb"' >"$config"
run 0 --from "$root"
grep -qF 'rex.bind("alt+cmd+b", "beads")' "$config" || fail "the key was not bound"

new_home "--key binds another key" keyother
printf '%s\n' 'rex.bind("alt+cmd+b", "mine")' >"$config"
run 0 --from "$root" --key alt+cmd+t
grep -qF 'if beads_ok then rex.bind("alt+cmd+t", "beads") else' "$config" || fail "alt+cmd+t was not bound"
says "the key alt+cmd+t"
grep -q 'already' "$tmp/out" && fail "it says the key is taken"
current="--key on lines that are there: they stay, and it says so"
cp "$config" "$tmp/before"
run 0 --from "$root" --key ctrl+t
same "$config" "$tmp/before"
says "by hand"
current="--key names a key that is bound too"
run 0 --uninstall
run 0 --from "$root" --key cmd+alt+b
grep -qF ', "beads")' "$config" && fail "it bound the key over the user's"
says "binds cmd+alt+b already"
current="the lines without a key, in a real Lua"
raises=$tmp/home.raises
luajit "$raises/run.lua" "$raises/raises" "$config" >"$tmp/out" 2>&1 || fail "init.lua stopped with an error"
says "log error beads.rex did not load: "
luajit "$raises/run.lua" "$raises/loads" "$config" >"$tmp/out" 2>&1 || fail "init.lua stopped with an error"
[ "$(cat "$tmp/out")" = "bind alt+cmd+b mine
setup ran" ] || fail "not the user's key and the setup"
current="--key needs a chord"
for bad in 'a"b' 'alt+cmd+b") os.exit(' '' 'alt cmd b'; do
	run 1 --from "$root" --key "$bad"
	says "--key needs"
done

# --- the latest release ---

new_home "no release source: a release install is refused" nosource
run 1
says "no release source (BEADS_REX_REPO is empty); use --from <checkout>"
absent "$config"
no_link
absent "$checkout"
grep -q . "$STUB_LOG" && fail "it went on to ask rex"

repo=file://$origin

new_home "the latest release is fetched" release
run 0
linked_to "$checkout/lua/beads"
says "beads.rex v0.1.0"
[ "$(cat "$config")" = "$BLOCK" ] || fail "init.lua is not the four lines"

current="a second run moves to a newer release, not to what is unreleased"
echo "-- released" >>"$origin/lua/beads/init.lua"
commit two
git -C "$origin" tag v0.10.0
echo "-- unreleased" >>"$origin/lua/beads/init.lua"
commit three
cp "$config" "$tmp/before"
run 0
says "beads.rex v0.10.0"
grep -q -- '-- released' "$checkout/lua/beads/init.lua" || fail "not the newer release"
grep -q -- '-- unreleased' "$checkout/lua/beads/init.lua" && fail "took what is not released"
same "$config" "$tmp/before"

current="a failing check after an update: the lines, the link and the release are as they were"
git -C "$origin" tag v0.11.0
run 1 STUB_CHECK=refuse
same "$config" "$tmp/before"
linked_to "$checkout/lua/beads"
[ "$(released)" = v0.10.0 ] || fail "the checkout is at $(released), want v0.10.0"
grep -q -- '-- unreleased' "$checkout/lua/beads/init.lua" && fail "the checkout has the release that failed"
[ -z "$(git -C "$checkout" status --porcelain)" ] || fail "the checkout is not clean"
says "are as they were"
current="and the next run that passes takes the release"
run 0
[ "$(released)" = v0.11.0 ] || fail "the checkout is at $(released), want v0.11.0"

current="refusing a dirty release checkout does not detach its branch"
git -C "$checkout" switch -q -c local-release
printf 'local notes\n' >"$checkout/local-notes.txt"
run 1
says "changes of yours"
[ "$(git -C "$checkout" branch --show-current)" = local-release ] || fail "detached the dirty checkout"
rm "$checkout/local-notes.txt"

current="rollback of a release checkout restores the branch and commit"
head=$(git -C "$checkout" rev-parse HEAD)
git -C "$origin" tag v0.12.0
run 1 STUB_CHECK=refuse
[ "$(git -C "$checkout" branch --show-current)" = local-release ] || fail "did not restore the original branch"
[ "$(git -C "$checkout" rev-parse HEAD)" = "$head" ] || fail "did not restore the original commit"

current="a checkout with a change of the user's stays at uninstall"
echo "-- mine" >>"$checkout/lua/beads/init.lua"
run 0 --uninstall
[ -d "$checkout" ] || fail "the changed checkout is gone"
says "changes of yours"
no_link
empty "$config"

new_home "a failing check at a first install leaves no checkout" release3
run 1 STUB_CHECK=refuse
absent "$checkout"
absent "$config"
no_link

new_home "uninstall removes a clean checkout" release2
run 0
run 0 --uninstall
absent "$checkout"
no_link
empty "$config"

new_home "a folder in the checkout's place that is not ours" foreign
mkdir -p "$checkout"
echo mine >"$checkout/file"
run 1
says "is not a checkout of beads.rex"
[ "$(cat "$checkout/file")" = mine ] || fail "the folder was touched"
run 0 --uninstall
[ "$(cat "$checkout/file")" = mine ] || fail "uninstall removed a folder that is not ours"

new_home "another git repository in the checkout's place is not ours either" foreigngit
git init --quiet "$checkout"
echo mine >"$checkout/file"
run 1
says "is not a checkout of beads.rex"
run 0 --uninstall
[ "$(cat "$checkout/file")" = mine ] || fail "uninstall removed a repository that is not ours"

new_home "from a checkout, then the release: the link moves" switch
run 0 --from "$root"
run 0
linked_to "$checkout/lua/beads"

new_home "a source that cannot be reached" unreachable
repo=file://$tmp/no-such-repository
run 1
says "could not be reached"
absent "$checkout"
no_link

new_home "a source with no release" notags
git init --quiet --initial-branch=main "$tmp/notags"
cp -R "$root/lua" "$tmp/notags/"
git -C "$tmp/notags" add lua
git -C "$tmp/notags" -c user.name=test -c user.email=test@example.com commit --quiet -m one
repo=file://$tmp/notags
run 1
says "has no release yet"
absent "$checkout"
no_link

if [ "$failures" -gt 0 ]; then
	echo "install_test: $failures failed" >&2
	exit 1
fi
echo "install_test: ok"
