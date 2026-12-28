#!/bin/sh
# Installs the latest release of beads.rex into ${XDG_DATA_HOME:-~/.local/share}/rex/beads.rex, or updates to it:
#
#   curl -fsSL https://raw.githubusercontent.com/majorgreys/beads.rex/main/install.sh | sh
#
# Or from a checkout that you keep yourself, which is then used where it is:
#
#   sh install.sh --from /path/to/beads.rex
#
# With a bd that is not the `bd` on the PATH of your login shell:
#
#   sh install.sh --from /path/to/beads.rex --bd /path/to/bd
#
# With another key than alt+cmd+b for the popup:
#
#   sh install.sh --from /path/to/beads.rex --key alt+cmd+t
#
# Removes it, and only what this script added:
#
#   sh install.sh --uninstall
#
# A link named beads goes into the folder of Rex's init.lua, and two lines between two marks into init.lua
# itself. Then `rex config check` reads the file, and if it finds an error or does not list the plugin, everything
# is put back as it was. The same happens when the script is stopped on the way. A key that init.lua binds already
# is left to it. --uninstall puts init.lua back too, when it no longer passes the check without the lines.
#
# Releases are the v* tags of the repository in BEADS_REX_REPO, this one on GitHub unless it is set.
set -eu

# Where releases are fetched from. Set and empty, there is none, and only --from installs.
REPO=${BEADS_REX_REPO-https://github.com/majorgreys/beads.rex.git}
FLOOR=1.1.0-preview.4
PLUGIN=yt.lotus.beads
# The lines in init.lua. An error of the plugin is caught and logged, so what follows in init.lua still runs, and
# the key is bound only when there is an action for it.
BEGIN='-- beads.rex begin'
END='-- beads.rex end'
SETUP_HEAD='local beads_ok, beads_err = pcall(function() require("beads").setup({'
SETUP_TAIL='}) end)'
KEY=alt+cmd+b
BIND_HEAD='if beads_ok then rex.bind("'
BIND_TAIL='", "beads") else rex.log("error", "beads.rex did not load: " .. tostring(beads_err)) end'
LOG_ONLY='if not beads_ok then rex.log("error", "beads.rex did not load: " .. tostring(beads_err)) end'

config=${REX_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/rex/init.lua}
folder=$(dirname "$config")
link=$folder/beads
link_record=$folder/.beads.rex-link
checkout=${XDG_DATA_HOME:-$HOME/.local/share}/rex/beads.rex
checkout_record=$checkout/.git/beads.rex-install

fail() {
	printf 'beads.rex: %s\n' "$*" >&2
	exit 1
}

# Never starts a server: one that is not running is not asked.
run_rex() {
	"$rex_bin" --autostart=false "$@"
}

# Sets rex_bin, to nothing when there is no rex.
locate_rex() {
	for rex_bin in "$(command -v rex || true)" "${REX_BIN_DIR:-}/rex" \
		"$HOME/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"; do
		if [ -x "$rex_bin" ]; then
			return 0
		fi
	done
	rex_bin=
	return 1
}

find_rex() {
	locate_rex || fail "Rex is not here. Get it from https://www.superlogical.com/rex and start it once."
}

# Whether version $1 is older than $2: 0 when it is, 1 when not, 2 when $1 is no version. A version is
# MAJOR.MINOR.PATCH, or that with -preview.N or the like, which is older than the one without.
older() {
	awk -v version="$1" -v floor="$2" '
		function parts(text, core, pre,    cut) {
			sub(/\+.*$/, "", text)
			if (text !~ /^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$/) return 0
			cut = index(text, "-")
			split(cut ? substr(text, 1, cut - 1) : text, core, ".")
			pre[0] = cut ? split(substr(text, cut + 1), pre, ".") : 0
			return 1
		}
		function compare(a, b) {
			if (a ~ /^[0-9]+$/ && b ~ /^[0-9]+$/) return a + 0 < b + 0 ? -1 : a + 0 > b + 0
			if (a ~ /^[0-9]+$/) return -1
			if (b ~ /^[0-9]+$/) return 1
			return a < b ? -1 : a > b
		}
		BEGIN {
			if (!parts(version, vc, vp) || !parts(floor, fc, fp)) exit 2
			for (i = 1; i <= 3; i++) {
				order = compare(vc[i], fc[i])
				if (order != 0) exit(order < 0 ? 0 : 1)
			}
			if (vp[0] == 0) exit 1
			if (fp[0] == 0) exit 0
			for (i = 1; i <= vp[0] && i <= fp[0]; i++) {
				order = compare(vp[i], fp[i])
				if (order != 0) exit(order < 0 ? 0 : 1)
			}
			exit(vp[0] < fp[0] ? 0 : 1)
		}'
}

check_rex() {
	find_rex
	what="The Rex server here is"
	version=$(run_rex server status 2>/dev/null | sed -n 's/^version: *//p' | head -n 1)
	if [ -z "$version" ]; then
		# No server runs. The one that starts next is this program.
		what="The rex here is"
		version=$(run_rex version 2>/dev/null | sed -n '1s/^rex *//p')
	fi
	code=0
	older "$version" "$FLOOR" || code=$?
	case $code in
	0) fail "beads.rex needs Rex Server $FLOOR or newer. $what $version. Update Rex and run this again." ;;
	2) fail "beads.rex needs Rex Server $FLOOR or newer, and the version of this one cannot be read: \"$version\"." ;;
	esac
}

check_bd() {
	if [ -z "$bd" ]; then
		command -v bd >/dev/null 2>&1 ||
			fail "bd is not on the PATH. Install beads 1.4 or newer from https://github.com/gastownhall/beads, or name yours with --bd /path/to/bd."
		return
	fi
	case $bd in
	/*) ;;
	*) fail "--bd needs an absolute path, not $bd." ;;
	esac
	# It is written into init.lua between double quotes.
	case $bd in
	*[\"\\]* | *'
'*) fail "--bd cannot take a path with a quote, a backslash or a line break in it." ;;
	esac
	if [ ! -f "$bd" ] || [ ! -x "$bd" ]; then
		fail "$bd is not a program."
	fi
}

# A path ending in lua/beads is not evidence that the installer made a link. Record its target alongside it.
is_our_link() {
	[ -L "$link" ] && [ -f "$link_record" ] && [ ! -L "$link_record" ] &&
		[ "$(readlink "$link")" = "$(cat "$link_record")" ]
}

is_checkout() {
	[ ! -L "$checkout" ] && [ -d "$checkout/.git" ] && [ ! -L "$checkout/.git" ] &&
		grep -qF "$PLUGIN" "$checkout/lua/beads/init.lua" 2>/dev/null
}

has_local_changes() {
	# Do not treat a failed Git command as a clean checkout.
	changes=$(git -C "$checkout" status --porcelain "$@") || return 0
	commits=$(git -C "$checkout" log HEAD --branches --not --remotes --tags --oneline) || return 0
	[ -n "$changes" ] || [ -n "$commits" ]
}

has_marks() {
	[ -f "$config" ] && grep -qxF -e "$BEGIN" "$config"
}

check_places() {
	if [ -L "$config" ] && [ ! -e "$config" ]; then
		fail "$config is a link to a file that is not there. Mend it and run this again."
	fi
	if [ -e "$folder/beads.lua" ]; then
		fail "$folder/beads.lua is something else. Move it away and run this again."
	fi
	if { [ -e "$link" ] || [ -L "$link" ]; } && ! is_our_link; then
		if [ ! -L "$link" ] || [ "$(readlink "$link")" != "$target" ]; then
			fail "$link is something else, not an installer-created link. Move it away or use --from with its checkout."
		fi
	fi
	if [ -z "$from" ] && { [ -e "$checkout" ] || [ -L "$checkout" ]; } && ! is_checkout; then
		fail "$checkout is not a checkout of beads.rex. Move it away and run this again."
	fi
}

# Runs `rex config check` on init.lua, with what it printed in $tmp/check: 0 when it passes, 1 when it finds
# errors, 2 when it is no verdict on init.lua. A check that ran names the file it read.
verdict() {
	checked=0
	run_rex config check "$config" >"$tmp/check" 2>&1 || checked=$?
	if [ "$checked" -eq 0 ]; then
		return 0
	elif grep -q '^path: ' "$tmp/check"; then
		return 1
	fi
	return 2
}

config_checks() {
	checked=0
	verdict || checked=$?
	[ "$checked" -ne 2 ] || fail "could not run rex config check: $(head -n 1 "$tmp/check")"
	return "$checked"
}

show_check() {
	grep -i 'error' "$tmp/check" >&2 || cat "$tmp/check" >&2
}

# Puts the latest release into $checkout and says which one it is.
fetch() {
	git --version >/dev/null 2>&1 || fail "git is missing, and the release is fetched with it."
	tags=$(git ls-remote --tags --refs --sort=-version:refname "$REPO" 'v*' 2>"$tmp/git") ||
		fail "$REPO could not be reached: $(head -n 1 "$tmp/git")"
	release=$(printf '%s\n' "$tags" | sed -n '1s|.*refs/tags/||p')
	[ -n "$release" ] || fail "$REPO has no release yet."
	if [ -d "$checkout" ]; then
		if has_local_changes; then
			fail "$checkout has changes of yours, so it stays as it is."
		fi
		old_head=$(git -C "$checkout" rev-parse HEAD) || fail "$checkout could not be read."
		old_branch=$(git -C "$checkout" symbolic-ref --quiet --short HEAD || true)
		git -C "$checkout" fetch --quiet origin "refs/tags/$release:refs/tags/$release" ||
			fail "$checkout could not be updated."
		moving_checkout=yes
		git -C "$checkout" checkout --quiet --no-overwrite-ignore --detach "$release" || fail "$checkout could not be updated."
	else
		made_checkout=yes
		mkdir -p "$(dirname "$checkout")"
		git -c advice.detachedHead=false clone --quiet --single-branch --branch "$release" "$REPO" "$checkout" ||
			fail "$REPO could not be cloned."
	fi
	echo "beads.rex $release, $(git -C "$checkout" log -1 --format='%h from %cs'), is in $checkout."
}

setup_line() {
	if [ -n "$bd" ]; then
		printf '%s bd = "%s" %s\n' "$SETUP_HEAD" "$bd" "$SETUP_TAIL"
	else
		printf '%s%s\n' "$SETUP_HEAD" "$SETUP_TAIL"
	fi
}

# Writes the bd of --bd into the setup line between the marks, when that line is still as this script writes it.
rewrite_bd() {
	awk -v begin="$BEGIN" -v end="$END" -v head="$SETUP_HEAD" -v tail="$SETUP_TAIL" -v line="$(setup_line)" '
		$0 == begin { inside = 1 }
		$0 == end { inside = 0 }
		inside && index($0, head) == 1 && length($0) >= length(head) + length(tail) &&
			substr($0, length($0) - length(tail) + 1) == tail {
			middle = substr($0, length(head) + 1, length($0) - length(head) - length(tail))
			if (middle ~ /^ *$/ || middle ~ /^ bd = "[^"]*" $/) {
				print line
				done++
				next
			}
		}
		{ print }
		END { exit(done == 1 ? 0 : 1) }' "$config" >"$tmp/new" ||
		fail "the setup line between the marks in $config was changed by hand. Put bd = \"$bd\" into it yourself."
	if cmp -s "$tmp/new" "$config"; then
		echo "$config names that bd already and stays as it is."
	else
		cat "$tmp/new" >"$config"
		echo "Wrote bd = \"$bd\" into the setup line of $config."
	fi
}

# Whether init.lua names the chord $1 in a string, in any order and case of its parts, outside a comment line.
# Bound last, the installer's key would take it over without a word.
binds_key() {
	[ -f "$config" ] || return 1
	awk -v key="$1" '
		function normal(chord,    parts, n, i, j, swap, out) {
			n = split(tolower(chord), parts, "+")
			for (i = 2; i <= n; i++)
				for (j = i; j > 1 && parts[j - 1] > parts[j]; j--) {
					swap = parts[j]
					parts[j] = parts[j - 1]
					parts[j - 1] = swap
				}
			out = parts[1]
			for (i = 2; i <= n; i++) out = out "+" parts[i]
			return out
		}
		BEGIN { wanted = normal(key) }
		/^[ \t]*--/ { next }
		{
			line = $0
			while (match(line, /["\047][A-Za-z0-9_+-]+["\047]/)) {
				if (normal(substr(line, RSTART + 1, RLENGTH - 2)) == wanted) found = 1
				line = substr(line, RSTART + RLENGTH - 1)
			}
		}
		END { exit(found ? 0 : 1) }' "$config"
}

add_lines() {
	if has_marks; then
		if [ -n "$bd" ]; then
			rewrite_bd
		else
			echo "$config has the lines already and stays as it is."
		fi
		[ -z "$key" ] ||
			echo "The key in those lines stays as it is too: change it there by hand to bind ${key}."
	elif grep -q 'beads' "$config" 2>/dev/null; then
		[ -z "$bd" ] ||
			fail "$config loads beads by hand, so nothing is written there. Put bd = \"$bd\" into its setup yourself."
		echo "$config loads beads already and stays as it is."
	else
		if [ -s "$config" ] && [ -n "$(tail -c 1 "$config")" ]; then
			echo >>"$config"
		fi
		chord=${key:-$KEY}
		if binds_key "$chord"; then
			printf '%s\n' "$BEGIN" "$(setup_line)" "$LOG_ONLY" "$END" >>"$config"
			echo "Added setup() to $config."
			echo "$config binds $chord already, so that key is left as it is: the viewer has no key."
			echo "Open it from the palette as beads, or uninstall and run this again with --key and another chord."
		else
			printf '%s\n' "$BEGIN" "$(setup_line)" "$BIND_HEAD$chord$BIND_TAIL" "$END" >>"$config"
			echo "Added setup() and the key $chord to $config."
		fi
	fi
}

# init.lua as it was before the lines were taken out.
put_lines_back() {
	if cat "$tmp/before" >"$config"; then
		return
	fi
	# Not removed with $tmp below: it is the only whole copy.
	kept=$(dirname "$tmp")/beads.rex-init.lua.$$
	if cp "$tmp/before" "$kept"; then
		echo "beads.rex: $config could not be written back. It is in $kept as it was." >&2
	fi
}

# init.lua, the link and the release as they were before this run.
put_back() {
	if [ -n "$had_config" ]; then
		cat "$tmp/init.lua" >"$config"
	else
		rm -f "$config"
	fi
	if [ -n "$link_changed" ]; then
		if [ -n "$old_target" ]; then
			ln -sfn "$old_target" "$link"
			printf '%s\n' "$old_target" >"$link_record"
		else
			rm -f "$link" "$link_record"
		fi
	fi
	if [ -n "$made_checkout" ]; then
		rm -rf "$checkout"
	elif [ -n "$moving_checkout" ]; then
		if [ -n "$old_branch" ]; then
			git -C "$checkout" checkout --quiet "$old_branch"
		else
			git -C "$checkout" checkout --quiet --detach "$old_head"
		fi || echo "beads.rex: $checkout could not be put back to ${old_branch:-$old_head}." >&2
	fi
}

# Runs when the script ends, however it ends: an install that did not get to its end is undone.
finish() {
	ended=$?
	trap - EXIT
	# Whoever stopped it may do so again: what is put back is put back whole.
	trap '' HUP INT TERM
	case $in_flight in
	install)
		in_flight=
		put_back
		;;
	uninstall)
		in_flight=
		put_lines_back
		;;
	esac
	rm -rf "$tmp"
	exit "$ended"
}

install() {
	if [ -z "$from" ] && [ -z "$REPO" ]; then
		fail "no release source (BEADS_REX_REPO is empty); use --from <checkout>"
	fi
	check_rex
	check_bd
	if [ -n "$from" ]; then
		[ -f "$from/lua/beads/init.lua" ] || fail "$from has no lua/beads: it is not a checkout of beads.rex."
		target=$(cd "$from" && pwd -P)/lua/beads
	else
		target=$checkout/lua/beads
	fi
	check_places

	if [ -e "$config" ]; then
		had_config=yes
		cp "$config" "$tmp/init.lua"
	fi
	if is_our_link; then
		old_target=$(readlink "$link")
	fi
	# An init.lua that fails already would be blamed on these lines.
	if [ -n "$had_config" ] && ! has_marks && ! config_checks; then
		show_check
		fail "rex config check finds errors in $config as it is. Mend it and run this again."
	fi

	# From here on, finish puts everything back unless the end is reached.
	in_flight=install
	if [ -n "$from" ]; then
		echo "beads.rex is used from $from."
	else
		fetch
	fi
	mkdir -p "$folder"
	if [ ! -L "$link" ] || [ "$(readlink "$link")" != "$target" ]; then
		if [ -e "$link_record" ] || [ -L "$link_record" ]; then
			[ -n "$old_target" ] || fail "$link_record is not the record of the current link. Move it away first."
		fi
		link_changed=yes
		ln -sfn "$target" "$link"
	fi
	add_lines

	if ! config_checks; then
		show_check
		fail "rex config check fails, so $config and $link are as they were."
	fi
	# Rex only warns of a plugin that it ignores, such as one whose module does not parse, and the lines in init.lua
	# catch an error of the plugin: either way it is not in the list.
	if ! grep -qF "$PLUGIN: Lua module" "$tmp/check"; then
		grep -i 'warning' "$tmp/check" >&2 || true
		fail "rex config check does not list the plugin $PLUGIN, so $config and $link are as they were."
	fi
	if [ -n "$link_changed" ]; then
		printf '%s\n' "$target" >"$link_record"
	fi
	if [ -n "$made_checkout" ]; then
		printf '%s\n' "$PLUGIN" >"$checkout_record"
	fi
	in_flight=
	echo "Now choose Reload Config in Rex's command palette, or run: rex config reload"
}

# The file without the marks and what is between them. Fails when a mark has no partner.
remove_lines() {
	awk -v begin="$BEGIN" -v end="$END" '
		$0 == begin { if (inside) exit 1; inside = 1; next }
		$0 == end { if (!inside) exit 1; inside = 0; next }
		!inside { print }
		END { if (inside) exit 1 }' "$config" >"$tmp/init.lua" ||
		fail "the marks \"$BEGIN\" and \"$END\" in $config are not a pair. Take the lines out by hand."
	# The file stays, also when nothing is left in it: it may be a link into the user's dotfiles.
	cat "$tmp/init.lua" >"$config"
}

uninstall() {
	if [ -f "$config" ] && grep -qxF -e "$BEGIN" -e "$END" "$config"; then
		# The file is written in place, so a copy is kept until that is done and checked: finish puts it back
		# when the script is stopped on the way. A file that passed the check with the lines must pass it without.
		cp "$config" "$tmp/before"
		passed=
		if locate_rex && verdict; then
			passed=yes
		fi
		in_flight=uninstall
		remove_lines
		if [ -n "$passed" ]; then
			checked=0
			verdict || checked=$?
			if [ "$checked" -eq 1 ]; then
				show_check
				fail "rex config check fails without the installer's lines, so $config is as it was. Take out what uses them, and run this again."
			fi
		fi
		in_flight=
		echo "Removed the installer's lines from $config."
	fi
	if is_our_link; then
		rm "$link" "$link_record"
		echo "Removed $link."
	elif [ -L "$link" ]; then
		echo "$link is not recorded as an installer-created link, so it stays."
	fi
	if is_checkout && [ ! -L "$checkout_record" ] && grep -qxF "$PLUGIN" "$checkout_record" 2>/dev/null; then
		if has_local_changes --ignored || git -C "$checkout" symbolic-ref --quiet HEAD >/dev/null; then
			echo "$checkout has changes of yours, so it stays."
		else
			rm -rf "$checkout"
			echo "Removed $checkout."
		fi
	fi
	if grep -n 'beads' "$config" 2>/dev/null; then
		echo "$config still has these lines about beads. Take them out before you reload Rex."
	fi
}

main() {
	action=install
	from=
	bd=
	key=
	while [ $# -gt 0 ]; do
		case $1 in
		--uninstall) action=uninstall ;;
		--from | --bd)
			[ $# -ge 2 ] && [ -n "$2" ] || fail "$1 needs a path."
			if [ "$1" = --from ]; then from=$2; else bd=$2; fi
			shift
			;;
		--key)
			# It is written into init.lua between double quotes.
			case ${2:-} in
			'' | *[!A-Za-z0-9_+-]*) fail "--key needs a chord such as alt+cmd+t." ;;
			esac
			key=$2
			shift
			;;
		*) fail "unknown option $1. There are --from PATH, --bd PATH, --key CHORD and --uninstall." ;;
		esac
		shift
	done
	tmp=$(mktemp -d)
	in_flight=
	had_config=
	old_target=
	link_changed=
	old_head=
	old_branch=
	moving_checkout=
	made_checkout=
	trap finish EXIT
	trap 'exit 129' HUP
	trap 'exit 130' INT
	trap 'exit 143' TERM
	"$action"
}

main "$@"
