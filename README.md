# beads.rex

A viewer for [beads](https://github.com/gastownhall/beads) projects inside [Rex](https://www.superlogical.com/rex),
as a popup or a pane. It shows the issues of the project you are working in as a tree or a list, with the selected
issue beside it, and lets you claim, close, reopen and create issues and set their status and priority.

<p align="center">
  <img alt="In the lighthouse demo, clicking Blocked changes the Focus list. Clicking an issue opens its detail, and Enter follows its blocker. Search keeps the five sections in place and counts the matches. A task is claimed and a new issue named Polish the brass is created and opened." src="docs/assets/popup-light.webp" width="880">
</p>

Below 60 columns, as in a narrow pane or on a phone, it shows one thing at a time: the list, then the issue.
The animation is the demo block on Rex Server 1.1.0-preview.4, and the project in it is invented.
`docs/assets/tapes/record.sh` makes it.

beads.rex runs the stock `bd` and nothing else: it never opens the database or the `.beads` folder itself.
Rex calls its Lua API for blocks experimental and has not documented it, so an update of Rex can break this plugin.
It is unofficial, and made neither by the makers of beads nor by Superlogical, who make Rex.

## Requirements

- Rex Server 1.1.0-preview.4 or newer. `rex server status` prints the version of your server. Until Rex 1.1.0
  ships, the Mac app brings this server only on its snapshot update channel; the Mac app's update settings say
  which channel you are on.
- [beads](https://github.com/gastownhall/beads) 1.4 or newer, as `bd` on the PATH of your login shell, or anywhere
  if you name it in the `bd` setting. An older bd gets a warning in the footer and is used all the same.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/majorgreys/beads.rex/main/install.sh | sh
```

Then choose Reload Config in Rex's command palette, or run `rex config reload`, and press `⌥⌘B` in a pane whose
shell is inside a beads project.

The script checks out the latest release into `~/.local/share/rex/beads.rex` (under `$XDG_DATA_HOME` when that is
set), links its `lua/beads` into the folder of your `init.lua`, and adds these lines to the end of `init.lua`:

```lua
-- beads.rex begin
local beads_ok, beads_err = pcall(function() require("beads").setup({}) end)
if beads_ok then rex.bind("alt+cmd+b", "beads") else rex.log("error", "beads.rex did not load: " .. tostring(beads_err)) end
-- beads.rex end
```

The `pcall` is there for your own config: if the plugin ever fails to load, Rex's log says why, the key stays
unbound, and the rest of your `init.lua` runs as before.

Then the script runs `rex config check`. If that finds an error, or does not list the plugin, everything is put
back as it was; so it is when the script is stopped on the way. It refuses a Rex server older than
1.1.0-preview.4 and a machine without `bd`. Run it again to update to the newest release: what you change between
the two marks stays. A checkout with changes of yours is left as it is.

If your `init.lua` already names the key in a binding, the script leaves it to you and says so: the second line
then only logs a plugin that did not load, and the viewer opens from the command palette until you bind a key.

Options go after `sh -s --`, as in `curl -fsSL …/install.sh | sh -s -- --key alt+cmd+t`:

| Option | What it does |
|---|---|
| `--from PATH` | uses a checkout that you keep yourself, where it is, in place of the release |
| `--bd PATH` | checks that bd, and writes it into `setup({ bd = "PATH" })`, also into lines that are there already |
| `--key CHORD` | binds that key in place of `alt+cmd+b`, in lines that it adds; lines that are there keep theirs |
| `--uninstall` | removes the marked lines and the link and clean release checkout this installer recorded creating. Manual links, unrecorded older installs, and any checkout with local changes stay. `init.lua` stays, and its old contents are restored if removing the lines makes `rex config check` fail |

To remove it:

```sh
curl -fsSL https://raw.githubusercontent.com/majorgreys/beads.rex/main/install.sh | sh -s -- --uninstall
```

### With your agent

Paste this into your coding agent:

```text
Set up beads.rex for me. It shows the issues of a beads (bd) project inside the Rex terminal.

Read https://raw.githubusercontent.com/majorgreys/beads.rex/main/README.md first. Change nothing before my yes in step 4.

1. Check that the Rex server is 1.1.0-preview.4 or newer ("rex server status") and that bd 1.4 or newer is on my PATH. If one is missing or too old, tell me and stop.
2. Read install.sh and my init.lua. "rex config --help" says where it is.
3. Ask me which views I want: the popup, a pane, or both. Suggest a key for each that is free in my init.lua and in the defaults: https://www.superlogical.com/rex/docs/reference/mac-actions.md
4. Tell me what install.sh will do and which lines it adds. After my yes, run it, with --key for the key I chose.
5. If I wanted a pane too, add its rex.bind line below the installer's lines, then run "rex config check". If it finds no error, run "rex config reload".
6. Tell me to press the key in a pane whose shell is inside a beads project, and ask me whether my issues show up.
```

### With Amber

With [Amber](https://github.com/rawnly/amber) set up in your `init.lua`, add beads.rex to its plugins and bind a
key below:

```lua
amber.setup({
  plugins = {
    { "majorgreys/beads.rex", opts = {} },
  },
})
rex.bind("alt+cmd+b", "beads")
```

Then run `amber install`, which clones it and reloads Rex. Options go in `opts`, as they would in `setup()`.

### With clutch.rex

With [clutch.rex](https://github.com/kevinswiber/clutch.rex) set up, save this as `plugins/beads.lua` beside your
`init.lua`, and put the `rex.bind("alt+cmd+b", "beads")` line in `init.lua`:

```lua
return { "majorgreys/beads.rex", opts = {} }
```

Then run Plugins: Install from the command palette. Keep `opts`, even empty: without it clutch.rex loads the plugin
without calling its `setup`, and nothing opens.

### From a checkout

To work on beads.rex, or to follow `main`:

```sh
git clone https://github.com/majorgreys/beads.rex ~/src/beads.rex
sh ~/src/beads.rex/install.sh --from ~/src/beads.rex
```

### By hand

```sh
ln -s /path/to/beads.rex/lua/beads ~/.config/rex/beads
```

Add the lines above to `~/.config/rex/init.lua`, without the marks, and reload the config. Other bindings go
beside the first one:

```lua
rex.bind("alt+cmd+b", "beads")                           -- a popup over the window
rex.bind("alt+shift+cmd+b", "beads", { type = "pane" })  -- a pane beside the one in front
```

## Focus

The viewer starts on Focus. It shows every issue that is not closed once, in the first section that fits:

| Section | What is in it |
|---|---|
| Needs you | has the label `human` |
| In progress | in progress, with no open blocker |
| Ready to assign | ready for bd, with no assignee and no open child, and not an epic |
| Blocked | has an open blocker, or bd or its status says blocked |
| Other open | the rest; folded at first when it holds more than 20 |

A section with no issue is left out. A row says on its right what the issue waits on, such as `← proj-12`, or else
who has it, how many children are open, or its type. A search unfolds every section.

A wide Focus popup puts sections in a sidebar and shows one section at a time. Click a section to browse it,
then click an issue or press `↩` to open it. Detail opens over the list at 100×22 or larger; in a smaller
sidebar popup it takes the block until you go back. In the overlay, clicking another section switches to it in
one step. `h` goes to the sidebar and `l` enters the section. Search keeps the sections in place and separates
the matches in the current section from the total.

In the ordinary list, the cursor can stand on a heading. `h` on an issue goes to its heading, `h` on a heading
folds it, `l` unfolds it or goes to its first issue, and `↩` or a tap folds or unfolds it. `Z` folds or unfolds all.

The detail of an issue with open blockers lists them under "Waiting on", above the description, and `b` goes to the
first one. Where the list is all there is, a line at its foot says `<id>  waits on <id>`. `t` shows the selected
issue in the tree of Open.

`Y` copies a brief for an agent: fixed text with the issue's ID, and nothing from its title or description. For an
issue under Ready to assign it says to claim the issue before starting. For any other it says to look and not claim.

## Opening it

The action `beads` opens the project of the folder that the focused terminal is in. Pressed again, it gives an
open viewer the focus, and minimizes a popup that has it; pressed once more, it brings the same viewer back. A tab
holds one popup and one pane at most. The action is in the command palette as Beads. If the key does nothing, "Beads"
in the command palette works. This was seen with the Mac app attached to a remote server.

A block can also be opened without the action, on any folder inside a project:

```sh
rex block new yt.lotus.beads.app '{"dir":"/path/to/project"}'
```

Every command of the viewer is a method of the block, so scripts and other plugins can call it:

```sh
rex block call -b BLOCK select '{"id":"proj-12"}'
rex block call -b BLOCK close '{"id":"proj-12","reason":"Done"}'
rex block call -b BLOCK new '{"title":"Order the hinges","type":"chore","priority":3}'
```

`scope_focus` shows Focus, `blocker` goes to what an issue waits on and `copy_brief` copies the brief; the last two
take an `id`, or else act on the selected issue. There is no `scope_ready` any more. A `keys = { scope_ready = … }`
override still works, as `scope_focus`.

A write returns as soon as it is sent. What bd made of it comes as the block's `wrote` event.

A method does what it is asked without a question. `x` in the viewer asks for a reason before it closes an issue
and asks before it reopens one; `close` and `reopen` called as methods do neither. That holds for a key too: a
chord that you bind to one of these methods with `rex.bind` closes or reopens the selected issue at once, with no
reason and no question.

## Keys

`?` shows this list in the viewer, with your own keys in it.

| Anywhere | |
|---|---|
| `esc` | step back: close a box, clear the search, leave the detail, close a popup |
| `r` `ctrl+r` | refresh |
| `?` `F1` | help |
| `q` | close the viewer |
| `v` | the detail beside the list or below it, in a block 100 columns wide and 24 lines tall |

| List | |
|---|---|
| `j` `k` `↓` `↑` | move |
| `g` `G` `Home` `End` | first and last row |
| `ctrl+d` `ctrl+u` `PgDn` `PgUp` | a page down and up |
| `↩` | open the detail |
| `tab` | the other pane |
| `h` `l` `←` `→` | fold or go to the parent, unfold or go to the first child |
| `h` `l` `↩` on a heading | fold it, unfold it or go to its first issue, fold or unfold |
| `Z` | fold or unfold all |
| `t` | tree or list; in Focus, the selected issue in the tree of Open |
| `1` `2` `3` `4` | Focus, Open, All, Closed |
| `C` | show or hide closed issues |
| `/` | search |

| The selected issue | |
|---|---|
| `b` | go to the first open blocker |
| `a` | claim |
| `s` | set the status |
| `p` | set the priority |
| `x` | close with a reason, or reopen |
| `n` `ctrl+n` | new issue |
| `y` | copy the ID |
| `Y` | copy a brief for an agent |
| `.` | actions |

| Detail | |
|---|---|
| `j` `k` `ctrl+d` `ctrl+u` | scroll |
| `tab` `shift+tab` | next and previous link |
| `↩` | follow the link |
| `⌫` | back |

The mouse selects a row, presses a hint of the footer, a scope or the view's name in the header, and scrolls what
is under it. On a narrow screen the scope chevron opens a picker; Search has Done and Clear controls, and More
holds the issue actions. The touch controls are laid out for at least 22 columns. A tap on a phone is a press.

### The phone's keyboard

Rex for iOS brings up the on-screen keyboard on every tap, and it covers half of the list. So on the phone the
viewer asks Rex to put it away after a tap that opens nothing to type in, to bring it up when Search, a close
reason or the form for a new issue opens, and to put it away again when that closes. On the Mac it asks nothing.

This needs **Remote Control** on in Rex for iOS (Settings › General): it is how a program asks the app for one of
its actions. Without it the app refuses, Rex's log says so once a minute at most, and the viewer works as before.
When the phone does not answer, a tap can wait for up to a second, and the viewer does not ask again for a minute.
The keyboard still comes up for a moment on each tap, since the app shows it on the touch and the viewer can only
put it away after. **Open Keyboard Manually** in Rex for iOS (Settings › Keyboard, or hold the keyboard button)
avoids that, for every terminal. `phone_keyboard = false` in `setup()` turns the viewer's part off.

Rex has no way yet for a program to say when it wants the keyboard; the
[OSC 523 proposal](https://github.com/kungfusheep/OSC-523) in Rex's iOS feedback would be one. When Rex has that,
or a setting for a block, the viewer will use it instead.

## Settings

`setup()` takes these. A value that cannot be used is named in Rex's log, and its default stands.

| Setting | Default | Meaning |
|---|---|---|
| `bd` | `"bd"` | a name that is looked for on the PATH of your login shell, or an absolute path; `~/` is your home folder |
| `projects` | `{}` | `name = { dir = "/path" }` or `name = { beads_dir = "/path/.beads" }`, with `read_beads_dir = "/path/.beads"` for a [read copy](#a-read-copy) |
| `default_project` | none | the project of a block that is opened with no folder |
| `scope` | `"focus"` | `"focus"`, `"open"`, `"all"` or `"closed"`, until you choose another; `"ready"` is read as `"focus"` |
| `view` | `"tree"` | `"tree"` or `"list"`, until you choose another |
| `layout` | `"side"` | where a block 100 columns wide and 24 lines tall puts the detail: `"side"` by side with the list, or `"below"` it. A smaller block lays out as it always does. A block keeps what `v` chose |
| `poll` | `{ focused = 5, unfocused = 15, idle = 60 }` | seconds between reads; `false` turns them off |
| `cache` | `600` | seconds that what a viewer read is drawn at once by the next one to open on the project, while that one reads bd again; `false` keeps nothing |
| `pull` | `60` | seconds between two pulls of a project's read copy while a viewer of it is open; `false` never pulls, for a copy that something else keeps up to date |
| `keys` | `{}` | a command's name to a key or a list of keys, such as `{ close = "X" }` |
| `popup` | `{ placement = "center", size = { width = 0.85, height = 0.85 } }` | where the popup opens, as fractions of the window |
| `pane` | `{ placement = "right", size = { width = 64 } }` | `"left"` or `"right"`, and columns or a fraction |
| `show_on_rest` | `true` | ask bd for the comments of the issue that the cursor rests on |
| `phone_keyboard` | `true` | on the phone, put the on-screen keyboard away after a tap and bring it up for a line to type: [the phone's keyboard](#the-phones-keyboard) |

The names of the commands for `keys` are the method names that `rex block inspect BLOCK` lists.

### A read copy

If reads from the project's database are slow, beads.rex can read a local Dolt clone and still send issue writes
to the original project. This is optional: it needs a **Dolt remote** that already holds the project's data.
A Git remote or the address of a Dolt SQL server is not a substitute.

**Set up the copy.** Use stock `bd` 1.4.1 or newer on the machine running Rex Server. In the original project,
`bd dolt remote list` shows the Dolt remote URLs. Use the URL your project pushes to. If it needs credentials,
make sure they're available to `bd` when Rex Server runs it. If your shell normally uses a wrapper around `bd`,
use the stock binary for these commands and set `bd = "/absolute/path/to/bd"` in `setup()`.

```sh
project="$HOME/src/shed"                       # original Beads project
copy="$HOME/.local/share/shed-copy"             # new, empty directory
remote='https://doltremote.example/shed'         # replace with your project's Dolt remote URL
prefix=shed                                    # use your project's issue prefix

mkdir -p "$copy"
git init -q "$copy"
(cd "$copy" && bd init --non-interactive --stealth --skip-agents --skip-hooks --prefix "$prefix" --remote "$remote")

bd -C "$project" context --readonly --json
bd -C "$copy" context --readonly --json         # both must show the same non-empty project_id
bd -C "$copy" dolt pull                         # check that the copy can pull
```

Use `init --remote`, not `bootstrap`: stock bd 1.4.1 can bootstrap a readable copy without reporting its
`project_id`. The viewer won't send issue writes unless the two IDs match. If you already made such a copy,
clone into a new directory with the command above and point Rex to it rather than editing the IDs.

Add this inside your existing `require("beads").setup({ … })` options, substitute your paths, and reload Rex:

```lua
projects = {
  shed = { dir = "~/src/shed", read_beads_dir = "~/.local/share/shed-copy/.beads" },
},
```

**Use it.** Open Beads from a pane in the original project (or open the named project `shed`). The footer shows
`copy` and the time since the last successful pull, or why a pull failed. If the copy is unreadable or belongs to
another project, the viewer falls back to the original project; press `r` to retry the copy.

- The viewer uses `--readonly` for reads and sends issue writes only to the original project. Use the copy only
  for reads and pulls; don't edit issues there or enable `dolt.local-only`, which disables pulls.
- The viewer runs `bd dolt pull` in the copy every `pull` seconds (60 by default) while it is polling, after a
  successful viewer write, and on `r`. With `poll = false`, there are no scheduled pulls. Set `pull = false`
  if another process will update the copy.
- **A pull only sees changes that have been pushed.** Stock `bd` does not auto-push by default, and beads.rex
  doesn't run `bd dolt push`. If your project doesn't already publish its changes, run it in the original project
  (naming its remote if needed), then press `r`. Otherwise a successful write can still look out of date in the copy.

## Tested with

| | |
|---|---|
| Rex Server | 1.1.0-preview.4, on Linux |
| bd | 1.4.1 |

`tests/smoke.sh` is the run on a real server and a real bd, and `docs/verified.md` has what it found.

## Limits

- It polls. A change that someone else makes shows up after the next read, about 5 seconds while the viewer has
  the focus. Rex has no way to watch a file.
- One helper runs bd for all open viewers, one command at a time. A slow project holds up the reads of the others.
  The keys never wait for bd.
- A command that has waited for the helper for its time and ten seconds more is given up without being sent. A
  read is asked again by the next poll; for a write the footer says `bd was busy; not sent — try again`. A command
  that bd is already running is never cut short for the time it waited.
- If the helper cannot run, the viewer says `slow mode` in the footer and runs bd itself. Then a read or a write
  holds the keys until bd answers. `r` tries the helper again.
- Before an issue write, the viewer checks that bd returns the exact ID. Close, reopen, status and priority
  also use bd's revision guard. A CLI/backend without that guard will refuse those changes. Stock bd does not
  offer a general atomic exact-ID-only option; Claim gets the exact-ID check but cannot use the revision flag.
- A write that got no answer in time may still have happened. The viewer says so and reads the issue again. It
  never sends a write twice. A definite refusal leaves a typed close reason or new-issue draft available to edit.
- A write that you made just before you closed the viewer is still sent, also when it was waiting behind a read.
  What bd answered is then in Rex's log, since there is no footer left to say it. Reloading the config or
  stopping Rex ends the helper, and a write that was still waiting then is lost.
- Fields are one line. A long description is written with `bd` or an editor.
- There is no project switcher in the viewer: it opens on the project of the folder it was opened from.
- A viewer that is hidden in another tab keeps reading, at the unfocused rate.
- The clipboard has not been tried on a phone.

## Something broken?

The line at the bottom says why there are no issues, and what bd answered.

To see whether the problem is in the viewer or between it and bd, open the demo. It has an invented project and
never runs bd. In a terminal inside Rex:

```sh
rex block new yt.lotus.beads.demo
```

A bug report is most useful with: what you did and what happened, whether the demo does it too, the line that `?`
shows at the end of help (the versions of beads.rex, Rex and bd), and the `setup()` call from your `init.lua`.

## Development

`make check` runs StyLua, ShellCheck and the tests, the same as CI. The tests run on LuaJIT with a fake Rex and a
fake bd, and `tests/install_test.sh` runs the installer in throwaway homes with a stand-in `rex` and `bd`. None of
them touches a Rex server or a beads project.

`tests/smoke.sh` is run by hand. It drives the viewer on a Rex server in a container, with a real bd on a
throwaway project. `sh tests/read_copy_smoke.sh` checks the read-copy workflow with stock bd, a local `file://`
Dolt remote and an isolated Rex server. The first lines of each script say what it needs.

`sh docs/assets/tapes/native.sh` re-records the demo from an isolated Rex server at 2× pixel density. It writes
an MP4 and a lossless animated WebP in `build/demo/`; the README uses `docs/assets/popup-light.webp`.

To work on the plugin in Rex, install it with `sh install.sh --from .` and run `rex config reload` after a change.

`tests/golden/` has the screens as character grids, which the tests compare against; after a change to what is
drawn, `GOLDEN=write luajit tests/draw_test.lua` (or `overlays_test.lua`) writes them again, and the diff shows
what changed.
`docs/verified.md` has what was checked on a real server.

## Thanks

beads.rex draws on these public projects:

- [things.rex](https://github.com/nikbrunner/things.rex) by nikbrunner (MIT), which showed how a Rex block in Lua
  is made while its API had no documentation: the one-line install and the setup prompt for coding agents follow its
  README, and the size of a pane's frame, the guard against held keys and part of the setup tests come from it.
- [Amber](https://github.com/rawnly/amber) by rawnly and [clutch.rex](https://github.com/kevinswiber/clutch.rex) by
  kevinswiber (both Apache-2.0), the plugin managers it installs with. Amber's guide to writing plugins says how Rex
  finds the module of a block plugin, and beads.rex puts its folder on the module path as clutch.rex does.
- [OSC 523](https://github.com/kungfusheep/OSC-523) by kungfusheep, the proposal for how a program could ask for the
  on-screen keyboard. [The phone's keyboard](#the-phones-keyboard) stands in for it until Rex has something like it.
- [stet](https://github.com/majorgreys/stet), where hiding and showing the phone's keyboard was first worked out.
- [beads](https://github.com/gastownhall/beads), whose `bd` it runs, and [Rex](https://www.superlogical.com/rex),
  the terminal it runs in.

## License

MIT
