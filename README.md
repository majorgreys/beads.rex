# beads.rex

A viewer for [beads](https://github.com/gastownhall/beads) projects inside [Rex](https://www.superlogical.com/rex),
as a popup or a pane. It shows the issues of the project you are working in as a tree or a list, with the selected
issue beside it, and lets you claim, close, reopen and create issues and set their status and priority.

<p align="center">
  <img alt="beads.rex opens in a popup over a shell in the demo project lighthouse. Focus shows what needs you, what is in progress, what is ready and what is blocked. The sections fold, a blocked issue opens, and b goes to the issue it waits on. A search for “lens” narrows the list. An issue is claimed and gets another status, and a new issue “Polish the brass” is created. Then the All and Open lists, a flat list and the tree, and the help." src="https://raw.githubusercontent.com/majorgreys/beads.rex/media/popup-light.gif" width="880">
</p>

```
 beads  lighthouse    ▏Focus▕ Open  All  Closed    1 in progress · 7 ready · 2 blocked · 12 open   list
────────────────────────────────────────────────────┬───────────────────────────────────────────────────
 Needs you · 1                                      │ ○ open · task · P2                     light-k3.4
 ○ light-q5     Visitor log at …  jo             P2 │ Test the beam at night
 In progress · 1                                    │ updated 9 d ago
 ◐ light-k3.2   Order the repla…  mara           P1 │
 Ready to assign · 4                                │ Waiting on
 ● light-t7.1   Handrail is loo…  bug            P0 │  ○ light-k3.3  Fit the lens
 ● light-z1     Sign off the ha…  inspection     P2 │    ◐ light-k3.2  Order the replacement lens  mara
 ● light-d4     Write the keepe…                 P3 │
 ● light-t7.2   Repaint the gal…                 P3 │ Description
 Blocked · 2                                        │ From the harbour wall and from the boat, 5 miles
 ○ light-k3.3 ! Fit the lens      ← light-k3.2   P1 │ out.
▌○ light-k3.4 ! Test the beam a…  ← light-k3.3   P2 │
 Other open · 4                                     │ Part of
 ● light-k3     Relight the lamp  epic · 3 open  P1 │  ● light-k3  Relight the lamp
 ● light-b2     Fog signal soun…  jo             P2 │
 ● light-t7     Make the tower …  epic · 2 open  P2 │
 ◌ light-m9     Clear the gutte…  chore          P4 │
────────────────────────────────────────────────────┴───────────────────────────────────────────────────
 ↩ detail · / search · b blocker · a claim · s status · p priority · x close · ? help       fresh · 1 s
```

Below 60 columns, as in a narrow pane or on a phone, it shows one thing at a time:

```
 light · Focus ▾                7 ready
────────────────────────────────────────
 Needs you · 1
 ○ q5  Visitor log at the door       P2
 In progress · 1
 ◐ k3.2  Order the replacement lens  P1
 Ready to assign · 4
 ● t7.1  Handrail is loose on the …  P0
 ● z1  Sign off the harbour inspec…  P2
 ● d4  Write the keeper's handbook   P3
 ● t7.2  Repaint the gallery rail    P3
 Blocked · 2
 ○ k3.3 ! Fit the lens               P1
▌○ k3.4 ! Test the beam at night     P2
 Other open · 4
 ● k3  Relight the lamp              P1
 ● b2  Fog signal sounds twice       P2
 ● t7  Make the tower safe for vis…  P2
 ◌ m9  Clear the gutters of the ke…  P4
 light-k3.4  waits on light-k3.3
────────────────────────────────────────
 ↩ open · / find · . actions · ? help
```

Both screens are the demo block on Rex Server 1.1.0-preview.4, as `rex capture` prints them, with the empty rows
left out. The project in them is invented. `docs/assets/tapes/tour.sh` plays a short session in the demo, for a
recording.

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
| `--uninstall` | removes the lines between the marks, the link, and the release checkout unless it has changes of yours (never a checkout of `--from`). `init.lua` itself stays, also when it is empty then. If it passed `rex config check` with the lines and fails without them, it is put back as it was |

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

The cursor can stand on a heading. `h` on an issue goes to its heading, `h` on a heading folds it, `l` unfolds it
or goes to its first issue, and `↩` or a tap folds or unfolds it. `Z` folds or unfolds all of them.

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
is under it. A tap on a phone is a press.

## Settings

`setup()` takes these. A value that cannot be used is named in Rex's log, and its default stands.

| Setting | Default | Meaning |
|---|---|---|
| `bd` | `"bd"` | a name that is looked for on the PATH of your login shell, or an absolute path; `~/` is your home folder |
| `projects` | `{}` | `name = { dir = "/path" }` or `name = { beads_dir = "/path/.beads" }` |
| `default_project` | none | the project of a block that is opened with no folder |
| `scope` | `"focus"` | `"focus"`, `"open"`, `"all"` or `"closed"`, until you choose another; `"ready"` is read as `"focus"` |
| `view` | `"tree"` | `"tree"` or `"list"`, until you choose another |
| `layout` | `"side"` | where a block 100 columns wide and 24 lines tall puts the detail: `"side"` by side with the list, or `"below"` it. A smaller block lays out as it always does. A block keeps what `v` chose |
| `poll` | `{ focused = 5, unfocused = 15, idle = 60 }` | seconds between reads; `false` turns them off |
| `cache` | `600` | seconds that what a viewer read is drawn at once by the next one to open on the project, while that one reads bd again; `false` keeps nothing |
| `keys` | `{}` | a command's name to a key or a list of keys, such as `{ close = "X" }` |
| `popup` | `{ placement = "center", size = { width = 0.85, height = 0.85 } }` | where the popup opens, as fractions of the window |
| `pane` | `{ placement = "right", size = { width = 64 } }` | `"left"` or `"right"`, and columns or a fraction |
| `show_on_rest` | `true` | ask bd for the comments of the issue that the cursor rests on |

The names of the commands for `keys` are the method names that `rex block inspect BLOCK` lists.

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
- A write that got no answer in time may still have happened. The viewer says so and reads the issue again. It
  never sends a write twice.
- A write that you made just before you closed the viewer is still sent, also when it was waiting behind a read.
  What bd answered is then in Rex's log, since there is no footer left to say it. Reloading the config or
  stopping Rex ends the helper, and a write that was still waiting then is lost.
- Fields are one line. A long description is written with `bd` or an editor.
- There is no project switcher in the viewer: it opens on the project of the folder it was opened from.
- A viewer that is hidden in another tab keeps reading, at the unfocused rate.
- A phone and the clipboard have not been tried yet.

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
throwaway project; its first lines say what it needs.

To work on the plugin in Rex, install it with `sh install.sh --from .` and run `rex config reload` after a change.

`tests/golden/` has the screens as character grids, which the tests compare against; after a change to what is
drawn, `GOLDEN=write luajit tests/draw_test.lua` (or `overlays_test.lua`) writes them again, and the diff shows
what changed.
`docs/verified.md` has what was checked on a real server.

## Thanks

beads.rex draws on these public projects:

- [things.rex](https://github.com/nikbrunner/things.rex) by nikbrunner (MIT): the one-line install and the setup
  prompt for coding agents follow its README.
- [Amber](https://github.com/rawnly/amber) by rawnly and [clutch.rex](https://github.com/kevinswiber/clutch.rex) by
  kevinswiber (both Apache-2.0), the plugin managers it installs with. Amber's guide to writing plugins says how Rex
  finds the module of a block plugin.
- [beads](https://github.com/gastownhall/beads), whose `bd` it runs, and [Rex](https://www.superlogical.com/rex),
  the terminal it runs in.

## License

MIT
