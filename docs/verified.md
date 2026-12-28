# Verified facts

What was checked on a real Rex server and a real bd before and while the plugin was written, on 25 Dec 2026 (UTC):
questions about Rex and bd whose answers the code depends on. Each section gives the command, the output that
matters, and what the code does because of it. The probe sources are in `docs/probes/`; they are throwaway
scripts, kept as a record of how each fact was found.

In what is quoted, `<home>` stands for the home folder of the user that ran the server, and `<user>` for its name.

Versions: Rex Server 1.1.0-preview.4 (Linux, commit 7d21151), stock bd 1.4.1 (10e87ad8d) on macOS, `sh` = dash in
the container.

| Check | Result | Decision |
|---|---|---|
| last-touched | `bd --readonly show` leaves `.beads/last-touched` alone | `settings.show_on_rest` defaults to `true` |
| a kill reaches bd | `h:kill()` sends one SIGTERM to the helper's process group. A real bd blocked on its server exited within 1 s. bd catches TERM, so a write that was in flight may still have landed | `helper.sh` keeps the plain foreground loop and has no TERM trap; `helper.sh` and `helper.lua` treat a killed request as "may have happened" |
| env | `env = {…}` merges into the plugin's environment | `helper.lua` passes only `PATH`; no explicit `HOME`/`USER`/`BEADS_*` list |
| restarts | A plugin restart ends the old helper, and `create` runs again for open blocks. A config reload restarts the plugin only if its module, or one it requires, changed; not for `helper.sh` | No cleanup code for stale helpers; the helper starts again from `create` |
| timers during the wait | While a plugin-level callback waits on the helper, no other plugin-level `rex.after`/`rex.every` timer fires; the helper's `stdout` callback and block timers do | `helper.lua` runs its deadline check on a timer of an open block, never on a plugin-level one |
| the action's folder | Yes: `rex.block.call("com.superlogical.terminal", "process", …).foreground.cwd` | The palette action can default to the focused terminal's folder when `ctx.session_id` is set |

## Where the Rex checks ran

The checks ran on a Linux test server in a container. That server (pid 1 of the container; `NAME` below is the
name it is saved under on the host) listens on TCP only, and `server.config_reload` and `server.plugin_restart` are
refused over TCP:

```
$ rex -S NAME config reload
Error: … method "server.config_reload" requires the local Unix socket (status=403 code=internal)
```

So the Rex checks ran on a second throwaway server inside the same container, on the default Unix socket, with the
same binary and the same `~/.config/rex`. It was started with a few extra variables so the env check had something
to find:

```sh
docker exec -d -e USER="$PROBE_USER" -e LANG=C.UTF-8 -e BEADS_DIR=/tmp/t0-beads -e BD_ACTOR=t0 -e DOLT_ROOT_PATH=/tmp/t0-dolt \
  -e T0_SERVER_MARK=1 -w /tmp "$PROBE_CONTAINER" rex server run --listen "unix://$PROBE_HOME/.local/state/rex/run/server.sock"
docker exec "$PROBE_CONTAINER" sh -c 'cd /tmp && rex --autostart=false new t0 --json'
```

The pid 1 server never loaded the probe plugin and was not restarted.

To re-run, from the host, with `PROBE_CONTAINER`, `PROBE_USER` and `PROBE_HOME` set to the container, its user and
that user's home folder: `sh docs/probes/rig-install.sh [LINUX_BD]` copies the probe files to `~/.config/rex/t0/`
in the container, adds two marked lines to init.lua, starts the second server, and makes a session with a terminal
and one probe block (IDs in `/tmp/t0-session` and `/tmp/t0-block`). Then run the `rig-kill.sh` and `rig-restart.sh` scripts inside the
container (`docker exec "$PROBE_CONTAINER" sh /tmp/t0-rig-kill.sh fg`). `sh docs/probes/rig-cleanup.sh` removes all of it.
The bd child of the kill check also needs a throwaway project in `/tmp/t0proj` (the container has no git, so `bd init`
fails there; copy the `.beads` folder that `last-touched.sh` makes) and
`docker exec -d "$PROBE_CONTAINER" perl "$PROBE_HOME/.config/rex/t0/mute-server.pl" 33999`.

Inside the container, every `rex` command without `--autostart=false` or `--server` starts a new server on the Unix
socket if none is there (`rex config check` also runs init.lua's top-level code).

## last-touched: `bd --readonly show` does not write last-touched

Throwaway project made by `bd init --non-interactive -p t0 --stealth` (embedded Dolt, no server) in a temp folder
with a clean `HOME`. Script: `sh docs/probes/last-touched.sh /path/to/bd EMPTY_DIR`.

```
bd version 1.4.1 (10e87ad8d: main@10e87ad8dcc5)
after the writes: mtime=1798170276.500596000 content=t0-rwj.2
after --readonly show t0-rwj: mtime=1798170276.500596000 content=t0-rwj.2
after --readonly list: mtime=1798170276.500596000 content=t0-rwj.2
after plain show t0-rwj (control): mtime=1798170284.640119000 content=t0-rwj
after --readonly show t0-rwj.1: mtime=1798170284.640119000 content=t0-rwj
```

`--readonly show` of an issue other than the last-touched one left both the mtime and the content unchanged. The
control, `show` without `--readonly`, rewrote the file. A second run on a fresh project gave the same result.

**Decision:** `settings.show_on_rest` defaults to `true`.

With a fresh `HOME`, `bd init` printed a notice about usage metrics (seen in the container; it names
`bd metrics off` as the way to opt out).

Limit: this was embedded mode. A project on a Dolt server was not tried; the file is written by the bd client, so
the same result is expected there but not proven.

### The shape of a `bd --readonly list --json --limit 0` row (for the test fixtures)

The output is a JSON array of rows. This row has a parent and a dependency (synthetic data; the whole output is
`docs/probes/bd-list-sample.json`, and `bd --readonly show ID --json` for the same issue is
`docs/probes/bd-show-sample.json`):

```json
{
  "id": "t0-rwj.2",
  "title": "Frame the walls",
  "description": "Stud walls at 600 centres.",
  "status": "open",
  "priority": 2,
  "issue_type": "task",
  "created_at": "2026-12-25T03:44:36Z",
  "created_by": "probe",
  "updated_at": "2026-12-25T03:44:36Z",
  "labels": [
    "framing",
    "timber"
  ],
  "dependencies": [
    {
      "issue_id": "t0-rwj.2",
      "depends_on_id": "t0-rwj.1",
      "type": "blocks",
      "created_at": "2026-12-25T03:44:37Z",
      "created_by": "probe",
      "metadata": "{}"
    },
    {
      "issue_id": "t0-rwj.2",
      "depends_on_id": "t0-rwj",
      "type": "parent-child",
      "created_at": "2026-12-25T03:44:36Z",
      "created_by": "probe",
      "metadata": "{}"
    }
  ],
  "dependency_count": 1,
  "dependent_count": 0,
  "comment_count": 0,
  "parent": "t0-rwj"
}
```

What the fixtures must copy:

- **Empty fields are left out, not null or empty.** The epic's row has no `description`, `labels`, `dependencies`
  or `parent` key at all:
  `{"id":"t0-rwj","title":"Garden shed rebuild","status":"open","priority":1,"issue_type":"epic","created_at":"2026-12-25T03:44:35Z","created_by":"probe","updated_at":"2026-12-25T03:44:35Z","dependency_count":0,"dependent_count":0,"comment_count":0}`
- **The parent appears twice:** as `parent`, and as a `dependencies` entry of type `parent-child`.
- **`dependency_count` leaves the parent out.** It is 1 here with two `dependencies` entries; a child with only a
  parent has 0.
- **`dependencies[].metadata` is a string** holding JSON (`"{}"`), not an object.
- **`dependent_count` leaves children out too.** The epic has two children and `dependent_count` 0; the task that
  blocks another has 1.
- **`labels` came back sorted** (`framing`, `timber`; they were given as `timber,framing`).
- **`show` has a different shape for the same issue:** an array with one object, whose `dependencies` are issue
  summaries with a `dependency_type` field, whose `dependency_count` is 2 (the parent counted), and which adds
  `revision` (a string).
- IDs of children are `PARENT.N` (`t0-rwj.2`), which the ID pattern `^[%w][%w._-]*$` accepts.

## The kill: `h:kill()` reaches the helper's child

Probe: `docs/probes/t0probe.lua` starts `sh helper-probe.sh MODE /tmp/t0 CHILD` from a plugin-level
`rex.after(0, work)` with `timeout = math.huge, stdin = true, env = { PATH = rex.exec.login_path() }`. Script:
`sh rig-kill.sh MODE [CHILD]`, which puts one request in flight, calls `h:kill()`, and counts what is left each
second. The modes and children are described at the top of `helper-probe.sh`.

### What `h:kill()` does

It sends **one SIGTERM to the helper's process group** and nothing more to the helper. Rex starts the helper as the
leader of its own group (PGID = its PID) and the child is in that group.

Mode `fg`, child `sleep 30` (first round):

```
-- ps before kill        PID    PPID    PGID
   7982    7734    7982 Ss   sh <home>/.config/rex/t0/helper-probe.sh fg /tmp/t0
   8006    7982    7982 S    sleep 30
{"a":"true","b":"nil","killed":true}          <- h:kill()
-- ps 1s after kill: nothing left
{"helper":false,"last":{"code":-1,"ok":false,"signal":"SIGTERM","stderr":""},…}   <- what h:wait() returned
```

Mode `sig` (the helper itself traps every catchable signal, logs it, and carries on; first round, pinged again 10 s
after the kill by hand):

```
-- trap.log
got TERM
{"helper":true,"mode":"sig","ready":true,"running":true,"started":2}    <- still running 10 s after h:kill()
```

So a helper that traps TERM and stays alive outlives `h:kill()`: no SIGKILL follows while the helper lives.

### Stock bd under `h:kill()`

bd does not die on SIGTERM by default. `setupGracefulShutdown` (bd 1.4.1, `cmd/bd/main.go`) catches INT, TERM and
HUP, flushes a pending batch commit for up to 5 s, cancels its context, and force-exits only on a second signal.
So the question is what a real bd does with the one TERM it gets.

The child here is the stock Linux bd 1.4.1 (`beads_1.4.1_linux_arm64.tar.gz` from the release, checksum matched),
running `bd --readonly list --json --limit 0` in server mode against `mute-server.pl`, a TCP server that accepts
and never answers. Left alone, that bd was still blocked after 8 s (`timeout -s KILL 8` → exit 137).

```
## mode=fg child=bd
-- ps before kill
  10527   10127   10527 Ss   sh <home>/.config/rex/t0/helper-probe.sh fg /tmp/t0 bd
  10542   10527   10527 Sl   /tmp/t0bd/bd --readonly list --json --limit 0
-- h:kill() at 1798170740
{"a":"true","b":"nil","killed":true}
-- 1s after kill: 0 left
-- child stderr
Error: failed to open database: failed to check if database "t0" exists on server 127.0.0.1:33999: context canceled
-- ping
{…"helper":false,"last":{"code":-1,"ok":false,"signal":"SIGTERM","stderr":""},"mode":"fg",…}
```

A bd blocked on its server exited within 1 s of the one TERM (its context was cancelled). Modes `trapfg` and `esc`
with the same child gave the same: nothing left after 1 s.

This is one blocked point (opening the database). bd's source does not promise an exit on the first TERM
everywhere, so the next two probes use stand-ins for a bd that does not exit.

### A child that does not exit on TERM (stand-ins, not bd)

`child-stub.sh slow` works for 5 s after TERM, logs `child WROTE after TERM`, then exits (bd flushing a commit).
`child-stub.sh stubborn` ignores TERM.

| Helper mode | Child | Helper gone | Child gone | Did the child's late write happen? |
|---|---|---|---|---|
| `fg` (no trap) | slow | at once | 2 s after the kill | no (cut off) |
| `fg` (no trap) | stubborn | at once | 2 s after the kill | n/a |
| `trapfg` (trap, child in foreground) | slow | 5 s, when the child returned | 5 s | **yes**, 5 s after the kill |
| `esc` (background, `wait`, trap waits 6 s then KILL) | slow | 5 s | 5 s | **yes**, 5 s after the kill |
| `esc` | stubborn | 6 s | 6 s, by the helper's KILL | n/a |

```
## mode=fg child=stubborn
-- h:kill() at 1798170760
-- 1s after kill: 1 left
-- 2s after kill: 0 left
-- trap.log
1798170760 child got TERM, ignored
{…"helper":false,"last":{"code":-1,"ok":false,"signal":"SIGTERM","stderr":""},…}

## mode=trapfg child=slow
-- h:kill() at 1798170767
-- 1s after kill: 2 left   (the same at 2, 3 and 4 s)
-- 5s after kill: 0 left
-- trap.log
1798170767 child got TERM, still working
1798170772 child WROTE after TERM
1798170772 helper trap ran
{…"helper":false,"last":{"code":143,"ok":false,"stderr":""},…}

## mode=esc child=stubborn
-- h:kill() at 1798170785
-- 5s after kill: 2 left
-- 6s after kill: 0 left
-- trap.log
1798170785 helper trap child=11127
1798170785 child got TERM, ignored
1798170791 helper sent KILL after 6s
```

Read from these:

- **Once the helper itself has exited, Rex clears the rest of its process group about 2 s later.** In `fg` the
  TERM-ignoring child logged one TERM and was gone at 2 s, so what ended it was not a second TERM. That it is
  SIGKILL, and that Rex (not the kernel) sends it, is inferred, not seen.
- **With any TERM trap, sh runs the trap only when the foreground child returns** (`trapfg`: the trap ran at
  +5 s, the moment the child finished). The helper then lives as long as bd does, and Rex's 2 s clearing never
  starts.
- **A child that keeps working after TERM can still write** (`trapfg`, `esc`: the write landed 5 s after the kill).

### A real bd write, TERMed part-way (no Rex; `sh docs/probes/bd-term-write.sh BD` in the container's project)

```
a plain bd create takes 210 ms
TERM after 0.05s: exit=1 stdout_bytes=0 landed_in_list=0 stderr=Error: failed to open database: embeddeddolt: init schema: embeddeddolt: open db: context canceled
TERM after 0.15s: exit=1 stdout_bytes=158 landed_in_list=1 stderr=
TERM after 0.3s: exit=0 stdout_bytes=270 landed_in_list=1 stderr=
TERM after 0.5s: exit=0 stdout_bytes=270 landed_in_list=1 stderr=
TERM after 0.8s: exit=0 stdout_bytes=270 landed_in_list=1 stderr=
```

At 0.15 s bd exited 1 with its JSON cut short (158 of 270 bytes) and nothing on stderr, **and the issue was
created.** A failed exit code and broken output do not mean the write did not happen.

### Decision

**`helper.sh` keeps the plain foreground loop, with no TERM trap** (no background-and-`wait`). **Method that
ended the child:** the SIGTERM that `h:kill()` sends to the whole process group reaches bd directly; a real blocked
bd exited on it within 1 s; anything still in the group is cleared about 2 s after the helper exits.

What `helper.sh` and `helper.lua` must and must not assume after `h:kill()` (or a timeout that leads to one):

- **Must treat the killed request as "may have happened".** For a write: never repeat it automatically, never
  report it as failed; read the issue again (`show`/`list`) and show what is there. The same holds for a write
  whose bd exited non-zero or whose JSON did not parse.
- **Must not trust exit code or stdout of a request that was in flight at the kill.**
- **`helper.sh` must not trap TERM** (not even `EXIT INT TERM` for cleanup). A trap keeps the helper alive until bd
  returns, delays `h:wait()`, and turns off the 2 s clearing. Its `EXIT` trap covers a normal end; what a killed
  helper leaves behind is removed by the next helper start.
- **`helper.sh` does not forward a second TERM or a KILL to bd.** A second TERM would make bd skip its commit
  flush (`os.Exit(1)`), and the group is cleared without it. bd must stay in the helper's process group: no
  `setsid`, no `nohup`, no `&` with `disown`.
- **Must not assume bd is gone the moment `h:kill()` returns.** The old bd can live up to about 2 s more, and
  the project's `.beads` folder holds lock files (`*.gate.lock`), so a new helper's first read may fail or wait.
  Starting the new helper at once is fine; a failed first read is retried once, a write is not.
- **`h:wait()` after a kill** returns `code = -1, signal = "SIGTERM"` for the trap-free helper. Treat that as
  "killed by us", not as a helper crash, when counting failures for backoff.
- Prefer not to kill at all while a write is in flight: give writes a longer timeout than reads.

Limits: the 2 s clearing was seen with stand-in children, not with a bd that was really stuck; a bd that is cut
off by it mid-commit was not produced. Whether an embedded Dolt write survives SIGKILL cleanly was not tested.
`sh` was dash; macOS `/bin/sh` was not tried.

## env: `env` merges

Method `envcheck` in `t0probe.lua` runs `/usr/bin/env` four ways. The plugin process's own environment was
`PATH HOSTNAME USER LANG BEADS_DIR BD_ACTOR DOLT_ROOT_PATH T0_SERVER_MARK HOME REX_SERVER REX_PLUGIN_PIPES`
(the server's, plus the two `REX_` variables).

```
$ rex --autostart=false block call -b BLOCK envcheck
no env option, and env = {}:
  PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
  HOSTNAME=<container>  USER=<user>  LANG=C.UTF-8  BEADS_DIR=/tmp/t0-beads  BD_ACTOR=t0
  DOLT_ROOT_PATH=/tmp/t0-dolt  T0_SERVER_MARK=1  HOME=<home>
  REX_SERVER=unix://<home>/.local/state/rex/run/server.sock
env = { PATH = rex.exec.login_path() }:
  the same variables, with PATH=/usr/local/bin:/usr/bin:/bin:/usr/local/games:/usr/games
env = { PATH = rex.exec.login_path(), T0_MARK = "yes" }:
  the same again, plus T0_MARK=yes
exec_members: ["login_path:function","start:function"]
```

**Result: merge.** `HOME`, `USER`, `LANG` and the `BEADS_*`/`BD_*`/`DOLT_*` variables survive; a name in `env`
replaces that one variable. Only `REX_PLUGIN_PIPES` is taken out.

**Decision:** `helper.lua` passes `env = { PATH = rex.exec.login_path() }` and nothing else. The explicit list is not
needed.

Two facts that go with it:

- **`rex.exec.login_env` does not exist.** `rex.exec` has only `login_path` and `start`.
- **The child sees the Rex server's environment, not the user's shell's.** A `BEADS_DIR` exported only in a shell
  startup file reaches bd only if the server was started from that shell; `login_path()` recovers `PATH` alone.
  A project chosen through a block option should be passed to bd explicitly rather than assumed from the
  environment.

## Restarts and the old helper

Script: `sh rig-restart.sh` (inside the container), one run, quoted below. For this check the probe plugin starts
its helper from `create` (when `/tmp/t0-autostart` exists), as the plugin does, and `ping` reports `loaded_at`
(when this plugin process loaded the module) and `creates` (how often `create` has run in it). One probe block was
open the whole time; no client was attached; nothing but the script's `ask` (to put a `sleep 30` in flight) called
the block.

| Case | Plugin process | Old helper and its child | `create` ran again, new helper |
|---|---|---|---|
| A. `rex config reload`, nothing changed | same pid | keep running | n/a |
| C. `rex config reload` after a comment-only change to init.lua | same pid | keep running | n/a |
| G. `rex config reload` after `helper-probe.sh` changed | same pid | keep running (the old script) | n/a |
| H. `rex config reload` after a required module (`t0sub.lua`) changed | new pid | gone within 1 s | yes, within 1 s |
| E. `rex config reload` after the plugin's own module file changed | new pid | gone within 1 s | yes, within 1 s |
| D. `rex api call server.plugin_restart '{"name":"yt.probe3.t0"}'` | new pid | gone within 1 s | yes, within 1 s |
| B. the same, helper ignoring TERM (mode `sig`, first round) | new pid | gone within 2 s | not tried |
| F. `rex server stop` | gone | gone within 1 s | n/a |

Columns of `ps`: PID, PPID, PGID, state, command.

```
-- start: helper up from create, request in flight
  10103       0   10103 Ssl  rex server run --listen unix://<home>/.local/state/rex/run/server
  11583   10103   11583 Ssl  /usr/bin/rex __internal lua-plugin --fi
  11598   11583   11598 Ss   sh <home>/.config/rex/t0/helper-probe.sh fg /tmp/t0 sleep
  11618   11598   11598 S    sleep 30
ping: {"creates":1,"helper":true,"loaded_at":1798170834,"mode":"fg","ready":true,"running":true,"started":1,"sub":1}

## A: rex config reload, nothing changed
generation: 2
-- 3s after
  11583   10103   11583 Ssl  /usr/bin/rex __internal lua-plugin --fi
  11598   11583   11598 Ss   sh <home>/.config/rex/t0/helper-probe.sh fg /tmp/t0 sleep
  11618   11598   11598 S    sleep 30
ping: {"creates":1,"helper":true,"loaded_at":1798170834,"mode":"fg","ready":true,"running":true,"started":1,"sub":1}

## C: rex config reload after a comment-only change to init.lua
generation: 3
-- 3s after
  11583   10103   11583 Ssl  /usr/bin/rex __internal lua-plugin --fi
  11598   11583   11598 Ss   sh <home>/.config/rex/t0/helper-probe.sh fg /tmp/t0 sleep
  11618   11598   11598 S    sleep 30
ping: {"creates":1,"helper":true,"loaded_at":1798170834,"mode":"fg","ready":true,"running":true,"started":1,"sub":1}

## G: rex config reload after helper-probe.sh changed
generation: 4
-- 3s after
  11583   10103   11583 Ssl  /usr/bin/rex __internal lua-plugin --fi
  11598   11583   11598 Ss   sh <home>/.config/rex/t0/helper-probe.sh fg /tmp/t0 sleep
  11618   11598   11598 S    sleep 30
ping: {"creates":1,"helper":true,"loaded_at":1798170834,"mode":"fg","ready":true,"running":true,"started":1,"sub":1}

## H: rex config reload after a module the plugin requires (t0sub.lua) changed
generation: 5
-- 1s after
  11783   10103   11783 Ssl  /usr/bin/rex __internal lua-plugin --fi
  11799   11783   11799 Ss   sh <home>/.config/rex/t0/helper-probe.sh fg /tmp/t0 sleep
ping: {"creates":1,"helper":true,"loaded_at":1798170847,"mode":"fg","ready":true,"running":true,"started":1,"sub":2}

## E: rex config reload after the plugin's own module file (t0probe.lua) changed
generation: 6
-- 1s after
  11893   10103   11893 Ssl  /usr/bin/rex __internal lua-plugin --fi
  11908   11893   11908 Ss   sh <home>/.config/rex/t0/helper-probe.sh fg /tmp/t0 sleep
ping: {"creates":1,"helper":true,"loaded_at":1798170852,"mode":"fg","ready":true,"running":true,"started":1,"sub":2}
-- 5s after, request sent again
  11893   10103   11893 Ssl  /usr/bin/rex __internal lua-plugin --fi
  11908   11893   11908 Ss   sh <home>/.config/rex/t0/helper-probe.sh fg /tmp/t0 sleep
  11964   11908   11908 S    sleep 30
ping: {"creates":1,"helper":true,"loaded_at":1798170852,"mode":"fg","ready":true,"running":true,"started":1,"sub":2}

## D: server.plugin_restart with a request in flight
{}
-- 1s after
  11995   10103   11995 Ssl  /usr/bin/rex __internal lua-plugin --fi
  12010   11995   12010 Ss   sh <home>/.config/rex/t0/helper-probe.sh fg /tmp/t0 sleep
ping: {"creates":1,"helper":true,"loaded_at":1798170857,"mode":"fg","ready":true,"running":true,"started":1,"sub":2}

## F: rex server stop with a request in flight       (command: rex --autostart=false server stop)
Rex server stopped.
-- 1s after
-- 4s after
(end of ps)
```

(The server's own `ps` line is left out after the first block; it was pid 10103 throughout. H and D also have a
"5s after, request sent again" block like E's, with a new `sleep 30` under the new helper.)

**`create` runs again for a block that is already open.** In H, E and D the plugin pid and `loaded_at` are new,
`creates` is 1 in the new process, and a new helper (new pid, started from `create`) is there within 1 s, with no
call from outside and no client attached. The old helper and its `sleep 30` are gone in the same second.

Case B, first round, a helper that ignores TERM:

```
-- before                PID    PPID
   7734    7711    7734 Ssl  00:49 /usr/bin/rex __internal lua-plugin … t0/t0probe.lua
   7950    7734    7950 Ss   00:40 sh -c trap '' HUP INT TERM … rex-exec-guard
   8073    7734    8073 Ss   00:21 sh <home>/.config/rex/t0/helper-probe.sh sig /tmp/t0
-- 1s after
   7950       1    7950 Ss   00:44 sh -c trap '' HUP INT TERM … rex-exec-guard
   8073       1    8073 Ss   00:25 sh <home>/.config/rex/t0/helper-probe.sh sig /tmp/t0
   8244    7711    8244 Ssl  00:01 /usr/bin/rex __internal lua-plugin … t0/t0probe.lua
-- 2s after
   8244    7711    8244 Ssl  00:02 /usr/bin/rex __internal lua-plugin … t0/t0probe.lua
trap.log: got TERM / got PIPE / got TERM
```

Each plugin process has a `rex-exec-guard` shell that outlives it. Its whole text, as `ps` shows it:

```sh
trap '' HUP INT TERM
live=
while read -r op id; do
  if [ "$op" = + ]; then live="$live $id"
  else rest=; for g in $live; do [ "$g" = "$id" ] || rest="$rest $g"; done; live=$rest
  fi
done
[ -n "$live" ] || exit 0
exec 2>/dev/null
for g in $live; do kill -TERM "-$g"; done
for wait in 1 2; do
  any=; for g in $live; do kill -0 "-$g" && any=1; done
  [ -n "$any" ] || exit 0
  sleep 1
done
for g in $live; do kill -KILL "-$g"; done
```

When the plugin's end of the pipe closes, the guard sends TERM to every process group still listed, waits up to
2 s, then sends KILL. That matches case B: the TERM-ignoring helper was alive at 1 s and gone at 2 s.

**Result:** the old helper always ends when its plugin process ends (plugin restart, a changed module, server
stop), within 1 s, or 2 s if it ignores TERM. It keeps running across a config reload that leaves the plugin
running.

**Decision:** no code to find or kill a stale helper. After a restart the module's state is new, `create` runs
again for every open block, and the helper starts from there. A request in flight ends with the old helper; treat
it like a killed request (the kill, above).

Also seen:

- **What `rex config reload` restarts:** a plugin whose own module file or a module it `require`s changed (E, H).
  Not for a change to init.lua alone (C), and **not for a changed `helper.sh`** (G): the running helper keeps the
  old script until the plugin restarts. During development, restart the plugin after editing `helper.sh`
  (`rex api call server.plugin_restart '{"name":"…"}'`).
- `server.plugin_restart` and `server.config_reload` work only over the local Unix socket (403 over TCP).
- Not tried: a block open in a client during the restart, and more than one open block.

## The action's folder: an action can read the focused terminal's folder

Probe: `docs/probes/t0cfg.lua` (action `t0cwd`, and the same code bound to F9), started three ways. The terminal
was a plain bash in `<home>/.config`.

**The working call:**

```lua
local p = rex.block.call("com.superlogical.terminal", "process", { session_id = ctx.session_id, block_id = ctx.block_id })
local folder = p and p.foreground and p.foreground.cwd   -- "<home>/.config"
```

```
rex.block.call process ->
{"child":{"argv0":"-bash","cwd":"<home>/.config","name":"bash","pid":7756,…},
 "foreground":{"argv0":"-bash","cwd":"<home>/.config","name":"bash","pid":7756,…},"home":"<home>"}
```

The `pwd` method is weaker: it answers `{}` until the shell has reported its folder with OSC 7, and then gives a
URL, `{"pwd":"file://localhost<home>/.config","owner":{"name":"bash","pid":7756}}`. A stock bash never reports
it. Use `process`; `foreground.cwd` is the folder of the program in front, `child.cwd` the shell's.

**What `ctx` holds depends on how the action was started:**

| Started by | `ctx` |
|---|---|
| `rex do t0cwd` (CLI) | `client_id`, `origin = "api"`; no session or block |
| a key (`client.key`, F9 bound with `rex.bind` to a Lua function; `rex do keyprobe.lua session=S`) | `client_id`, `origin = "key"`, `session_id`, `block_id` (the focused block) |
| the palette (`client.action` with `origin = "palette"` and `session_id`) | `client_id`, `origin = "palette"`, `session_id`, `block_id` (the focused block) |

**Decision:** yes. The `beads.rex` action reads `ctx.session_id` and `ctx.block_id`, calls `process`, and uses
`foreground.cwd` as the default project folder. It needs a fallback for three cases: no `ctx.session_id`
(`rex do`), a focused block that is not a terminal (not tried; the failures that were seen came back as
`nil, message`, not as a raised error), and a terminal with no `cwd`.

Limits:

- The key and palette starts were made through the API (`client.key`, `client.action`), as the app makes them.
  No Rex app was attached; the test server has none.
- `rex.block.call` and `rex.call` return `nil, message` on failure. Without `session_id`, `rex.block.call` works
  only when `ctx` has a session (from `rex do`: `session session:0000… not found`).
- `session.view` gives `active_window_id` and each window's `focused_block_id`, for a caller that has a session
  ID but no block.
- A client can be attached to several sessions (`client.inspect` lists `session_ids`), so the session cannot be
  worked out from `ctx.client_id` alone.

## Other facts found on the way

- **A plugin cannot ask Rex where its files are.** `rex.fs.script_dir()` returns nil in a plugin, both while the
  module loads and in a callback, and the module's `...` is nil. What works: `debug.getinfo(1, "S").source` gives
  the module's path relative to the config root (`t0/t0probe.lua`), and `package.path` starts with that root
  (`<home>/.config/rex/?.lua;<home>/.config/rex/?/init.lua`). `helper.lua` uses these to find `helper.sh`.
- **`rex block call resize` takes `columns` and `rows`**, not `cols`.
- **A bound Lua function that returns nothing** leaves `client.key` answering `{"handled": false}`, though it ran.
- **A `"#rrggbb"` colour inside a `{ light = …, dark = … }` pair works.** The selection band
  (`{ light = "#e8eef8", dark = "#283040" }`) shows as a pale blue row in the Mac app with a light scheme, on
  Rex Server 1.1.0-preview.4. The dark side was not looked at on a screen.
- **Files copied from a Mac with `tar` carry AppleDouble `._*` files** unless `COPYFILE_DISABLE=1` is set. With
  them in the plugin's folder, the plugin did not start and the server logged no error.
- **Files put in the container with `docker cp`** keep the host's uid; `chown` them to the container's user, or that user cannot
  replace them.

## Shapes for the test fixtures

Stock bd 1.4.1 (10e87ad8d), a throwaway `bd init --prefix t2` project (embedded mode), no `BD_JSON_ENVELOPE`. In it:
an epic `t2-4iy`; its child `t2-4iy.1` with a label, a comment and a `blocks` dependency on `t2-vqt`; custom statuses
`review:active,bare`; custom types `errand,incident`. All data is synthetic.

**`bd --readonly blocked --json`** rows carry `blocked_by` and `blocked_by_count`, and no `parent`, `dependencies`,
`dependency_count`, `dependent_count` or `comment_count`, though this issue has all of them in `list`:

```json
[{"id":"t2-4iy.1","title":"Frame the walls","description":"Studs.","status":"open","priority":2,"issue_type":"task","created_at":"2026-12-25T03:57:18Z","created_by":"unknown","updated_at":"2026-12-25T03:57:18Z","labels":["framing"],"blocked_by_count":1,"blocked_by":["t2-vqt"]}]
```

**`bd --readonly statuses --json`** is an object. Custom statuses have only `name` and `category` (`unspecified` when
none was given). Built-in categories are `active`, `wip`, `done` and `frozen` (7 built-ins; two shown):

```json
{"built_in_statuses":[{"category":"active","description":"Available to work (default)","icon":"○","name":"open"},{"category":"wip","description":"Blocked by a dependency","icon":"●","name":"blocked"}],"custom_statuses":[{"category":"unspecified","name":"bare"},{"category":"active","name":"review"}],"schema_version":1}
```

**`bd --readonly types --json`** is an object, and `custom_types` is a list of bare strings (lists shortened):

```json
{"core_types":[{"description":"General work item (default)","name":"task"}],"custom_types":["errand","incident"],"schema_version":1,"system_types":[{"description":"Async coordination gate (bd gate, formula gates)","name":"gate"}]}
```

**Write replies** (`update --json`, `close --json`, `reopen --json`) are arrays of rows with no `parent`,
`dependencies`, `dependency_count`, `dependent_count` or `comment_count`, so `store.patch` keeps those from the old
row. `description`, `labels` and `close_reason` are there when set.

```json
[{"id":"t2-4iy.1","title":"Frame the walls","description":"Studs.","status":"open","priority":1,"issue_type":"task","created_at":"2026-12-25T03:57:18Z","created_by":"unknown","updated_at":"2026-12-25T03:57:21Z","labels":["framing"]}]
[{"id":"t2-4iy.1","title":"Frame the walls","description":"Studs.","status":"closed","priority":1,"issue_type":"task","created_at":"2026-12-25T03:57:18Z","created_by":"unknown","updated_at":"2026-12-25T03:57:21Z","closed_at":"2026-12-25T03:57:21Z","close_reason":"Done","labels":["framing"]}]
```

## What runs while the plugin waits on the helper

Found while building `helper.lua` (25 Dec 2026, the same container and a second server on the Unix socket, as
above). Probe: `docs/probes/t5probe.lua` as plugin `yt.probe5.t5`, two of its blocks in one session. `begin` starts
a `rex.every(1, …)`, then plugin-level `rex.after(0, work)`; `work` starts a helper (`timeout = math.huge, stdin =
true`), schedules plugin-level `rex.after(1, check)` (which re-arms itself) and `rex.after(2, …)`, and waits.

```
$ rex block call -b B begin; sleep 4; rex block call -b B ping        <- 4 s into the wait
{"after_fired":0,"check_chain":0,"every_ticks":0,"helper":true,"out":0,…}
$ rex block call -b B ask; sleep 3; rex block call -b B ping          <- 7 s in, one request answered
{"after_fired":0,"check_chain":0,"every_ticks":0,"helper":true,"out":1,…}
$ rex block call -b B closein; sleep 3; rex block call -b B ping      <- the helper has ended
{"after_fired":1,"check_chain":1,"every_ticks":4,"helper":false,"last":{"ok":true,"r":{"code":0,"ok":true,"stderr":""},…},…}
```

Second round, with `work` ending in `rex.after(1, work)` and a `cross` method that, in block B's callback, calls
`after(1, …)` on block B2 and on itself:

```
$ rex block call -b B begin; sleep 1; rex block call -b B cross; sleep 3; rex block call -b B hits
{"cross":1,"helper":true,"own":1,"restarts":0}
$ rex block call -b B kill; sleep 0.5; rex block call -b B hits; sleep 2; rex block call -b B hits
{"cross":1,"helper":false,"last":{"ok":true,"r":{"code":-1,"ok":false,"signal":"SIGTERM","stderr":""},"waited":4.09},"own":1,"restarts":1}
{"cross":1,"helper":true,…,"restarts":1}
```

- **The plugin's own callbacks are one queue.** While `work` waits, plugin-level timers do not fire; they fire once
  the wait returns. So a plugin-level `rex.after(1, check)` cannot keep a deadline: it would run only after the hung
  helper had gone by itself.
- **The helper's `stdout` callback runs during the wait** (`out` went to 1).
- **Block timers run during the wait, and one block's callback may call another block's `after`.** The deadline
  check is therefore a `block:after(1, …)` on an open block, moved to another block when that one closes.
- **`rex.after(n, work)` from inside `work` starts the next helper** once `work` has returned; `h:wait()` under
  `pcall` returns the usual result.
- **`h:write` returns `true`; after `close_stdin` it returns nil** and does not raise.
- **`debug.getinfo(1, "S").source` has no leading `@`** in a plugin (`t5/t5probe.lua`); `package.searchpath` is nil.
- `self.id` is a string; `rex.sleep` exists; `math.random` differs from call to call without seeding.

### `helper.lua` on the server

`docs/probes/t5live.lua` (plugin `yt.probe5.live`) registers its blocks with `helper.lua`, with `tests/fake_bd.sh`
as bd. One run, in order:

| Step | Seen |
|---|---|
| `show a-1`, `hostile`, `fail` in a row | three replies in order, each 2–3 ms after its `start`; the `hostile` body (a line shaped like a header, a NUL, no last newline) came back whole; `fail` gave `ok = true, code = 1` and its stderr |
| `slow` (2 s) with a 1 s deadline, `show queued` behind it | `slow`: `timeout` after 1.007 s, `may_have_run = true`; `show queued`: `restarted`, `may_have_run = false`; a helper with a new nonce was running at once |
| the helper killed from outside three times | `starting`, `running` 1 s later; `starting`, `running` 2 s later; then `failed`, "the helper ended (SIGTERM)", and a request answered `helper` at once |
| `retry` | `running`; the next request answered |
| one of two blocks closed | the helper stays |
| `slow` in flight, last block closed | the helper and its bd finish the request and are gone within 2.5 s; no reply is heard |
| a new block | a new helper; its request answered |

`helper.sh` was found at `<home>/.config/rex/beads/helper.sh`. In this run each killed helper left its two
temp files behind in `/tmp` (14 after 7 kills). Since then `helper.sh` keeps them in `$TMPDIR/beads.rex.<nonce>`
and, at start, removes every such folder whose helper is no longer running (`tests/helper_test.sh`; not rerun on
the server).

### A helper that does not end

Probe `docs/probes/t5wait.lua` (plugin `yt.probe5.wait`), same server. `work` waits with `h:wait(1)` in a loop.

| Step | Seen |
|---|---|
| a helper that ignores TERM (`trap "" TERM`), 3.5 s in | `h:wait(1)` had returned `nil, "timeout"` three times; the `stdout` callback had run four times between them |
| `h:kill()` on it, 2 s later | still running, two more slices |
| `h:kill("SIGKILL")` | `wait` returned `{ code = -1, signal = "SIGKILL" }`; no process left |
| the callback returns while that helper still runs | Rex ended the helper (no process left), and the next plugin-level `rex.after(0, …)` ran |
| the shell dies on TERM but a child that ignores TERM holds its stdout | `wait` returned `signal = "SIGTERM"` about 2 s after the kill, and the child was gone |

So `helper.lua` waits a second at a time; a helper it killed that is still there after 2 s gets SIGKILL, and after
4 s `work` returns, which ends it, and the next helper starts. The Rex reference documents `h:wait([seconds])` and
`h:kill([signal])` with these meanings.

## The block types, setup and the action on the server

25 Dec 2026, the same container. Read-only facts came from the pid 1 server (`rex -S NAME …`); the plugin itself ran
on a second server on the Unix socket, as above, and everything was removed afterwards (init.lua has its old
checksum, the two sessions were killed, `~/.config/rex/beads` and `/tmp/t13*` are gone).

| Check | Result | Decision |
|---|---|---|
| The action's name | `rex.action: action name "beads.rex" must match [a-z0-9_]+`: `rex config check` fails and the config has errors | The action is `beads`. `setup()` declares the plugin and the action under `pcall` and logs what Rex refuses |
| Rex's version in Lua | There is no `rex.version`, in a plugin or in `rex do`. `rex.call("server.version", {})` gives `{ rex_version = "1.1.0-preview.4", api_revision = 69, commit, built_at, platform, dirty }`, and works in a block's callback (0.5 ms) | `block.lua` asks once, in the callback after `create`, and help shows it |
| `rex.fs.realpath` on a path that is not there | `nil, "<path>: not found"`, no error. `~` is not expanded (`~: not found`). An empty path raises (`path must not be empty`) | `app.lua`'s `pcall` and "a non-empty string or nothing" are right. `settings.lua` expands a leading `~/` itself |
| An untaken key | Config bindings (`rex.bind`) see a key first; a key that none of them takes goes to the focused block, and nothing comes after the block. No sign that the return value of `key()` is read | `key` returns true for a key that the viewer took or refused with a line in the footer, false otherwise |
| `rex.log` in init.lua | In the server's log as `WARN  beads.rex: scope: want … component=config source=beads/init.lua:34`. `rex config check` does not print it | setup's warnings are found in the server log |
| Settings | `rex.plugin{ settings = }` reaches the plugin as `rex.settings` with nested tables (`keys = { close = "X" }` gave `X close` in the footer) | none |
| Events and options | `events = { wrote = { id = "string?", … } }` and `options = { dir = "string?" }` load without a warning; no "ignored unknown fields" from the plugin | none |

### How it was found

`rex -S NAME do docs/probes/t13probe.lua` (the script runs in the CLI on the host, same Rex version):

```
"version_field":"nil"
"realpath_missing":{"a":"nil","b":"/nonexistent/probe: not found","ok":true}
"realpath_tilde":{"a":"nil","b":"~: not found","ok":true}
"realpath_empty":{"a":"…rex.fs.realpath: path must not be empty","ok":false}
"server_version":{"a":"{\"api_revision\":69,…,\"rex_version\":\"1.1.0-preview.4\"}","ok":true}
```

In a plugin process (`rex -S NAME block call -b PROBE api`, the capability probe's block), `rex` has `action after bind
bindings block block_type call client every exec fs invoke json layout lock log mode modes on profile server servers
session settings sleep text time time_left tui unbind` and no `version`, `plugin`, `ui` or `match`.

The key order is from the API's own description of `client.key` in the binary: `handled` is "True if a Lua function
in the client's script or the configuration file took the key. No block received it then."

### The plugin on the second server

`lua/beads` copied to `~/.config/rex/beads`, one marked line in init.lua
(`require("beads").setup({ scope = "mine", keys = { close = "X" } })` under `pcall`), the server started with
its output in a file, a session, and `rex block new yt.lotus.beads.demo`:

```
 beads  lighthouse     Ready  ▏Open▕  All  Closed  1 in progress · 7 ready · 2 blocked · 12 open   tree
────────────────────────────────────────────────────┬───────────────────────────────────────────────────
 ▾ ○ light-k3  Relight the lamp      epic        P1 │ ○ open · epic · P1                       light-k3
   ├ ◐ .2      Order the replaceme…              P1 │ Relight the lamp
   ├ ○ .3    ! Fit the lens                      P1 │ updated 10 d ago
…
 ↩ detail · / search · a claim · s status · p priority · X close · n new · ? help           fresh · 5 s
```

| Step | Seen |
|---|---|
| `block call help`, 70 rows | ` beads.rex 0.1.0   Rex 1.1.0-preview.4   bd 1.4.1` |
| `send-key j…`, `a` | the footer said `claimed light-t7.2` after about a second, and the row had `◐` |
| `block call select {"id":"light-z1"}`, `block call close {}` | the footer said `Error: cannot close light-z1: the demo refuses this one every time` |
| `block call select {"id":"light-nope"}`, `scope {"name":"mine"}` | the CLI fails with `light-nope is not in this list` and `unknown scope: mine` |
| the server stopped and started | the block came back from its saved state and loaded again |
| `block new yt.lotus.beads.app {"dir":"/nonexistent/x"}` | `No beads project is open.` / `no such folder: /nonexistent/x` |
| the same with `{"dir":"/tmp"}` (the container has no bd) | `bd was not found.` / `Looked for "bd" on the login PATH.` |
| `rex do beads` (no session) | `session.view`: `session_id is required`; the action now says there is no tab to open in |
| the action as the palette runs it (`docs/probes/t13act.lua`), in the session above | a floating layer with the viewer, which had the focus |
| again | the popup closed, and the shell had the focus |
| `{ type = "pane" }`, twice | each time the viewer that was already tiled in the tab got the focus, and nothing opened |
| `{ type = "tab" }` | `beads.rex: type must be "popup" or "pane", not "tab"` |
| the action in a new session with one shell in `~/.config`, 154 columns wide | a floating layer at `[0.075, 0.075, 0.85, 0.85]` with the focus, whose header says `beads  .config` |
| `{ type = "pane" }` there | a split, the viewer after the shell, ratio 0.5625 (= 1 − 70/160), with the focus |

A pane asked for while the popup had the focus opened with no folder (`No beads project is open.`): the block in
front was no terminal. The action now asks the tab's other panes (tested with the fake, not run again on the server).

Not tried: a real bd through the helper from these block types (the container had none then; see the next section), a Rex app (the test
server has none), the palette itself, `rex.bind` to the action, and two viewers in one tab.

Also seen: Rex names a plugin's creator after the first parts of its block types' names (`creators: yt.lotus.beads`
for `yt.lotus.beads.app` and `.demo`), and leaves out a creator that another plugin already offers.

## The installer and the viewer with a real bd on the server

25 Dec 2026, the same container. Stock bd 1.4.1 for Linux (`beads_1.4.1_linux_arm64.tar.gz` from the v1.4.1 release
of gastownhall/beads, checksum matched) is now in the container, outside the PATH; it is the one thing these
runs left there.

### Where it ran

Not on the pid 1 server: that one listens on TCP only and refuses `server.config_reload` (above), and its
`init.lua` was not to change. `tests/smoke.sh` sets `HOME=/tmp/beads-smoke/home` inside the container, and with that
Rex keeps everything apart: config `$HOME/.config/rex/init.lua`, state and socket under `$HOME/.local/state/rex`,
the login PATH from `$HOME/.profile`. The second server is `rex server run` with that `HOME`, with
`BEADS_ACTOR=smoke`, `DO_NOT_TRACK=1` (bd sends usage metrics otherwise) and `TMPDIR=/tmp/beads-smoke/tmp`. No Rex
app is attached to it, so every screen below is `rex capture`, every key `rex send-key`, and every mouse event
`block.event` through `rex api call`.

`bd init` needs git, which the container lacks, so the script makes the project on the host (five issues: an epic,
two children of which one waits on the other and has a description, design, acceptance, notes and a comment, a bug
with CJK characters in its title, a chore with an emoji and a combining accent) and copies it in.

```
$ SMOKE_CONTAINER=… SMOKE_BD=/path/in/the/container/to/bd SMOKE_HOST_BD=/path/to/bd sh tests/smoke.sh
…
smoke: ok                                  (71 checks, none failed, in the last run)
smoke: the second server is stopped and /tmp/beads-smoke is gone
```

### What the smoke test saw

| Step | Seen |
|---|---|
| `install.sh --from`, `rex config reload` | two lines between the marks after the user's two (now the `pcall` form, below); `plugin: yt.lotus.beads: running` |
| `rex block new yt.lotus.beads.app '{"dir":…}'` | the five issues on the screen 1094 ms later (through the helper: bd `version`, `context`, `statuses`, `types`, `list`, `ready`, in that order) |
| wide characters | the pane's divider is in cell 52 on every row, with `木の扉` (two cells each), `🚪` (two) and `e` + U+0301 (one) in the titles on the screen |
| `j`, `j`, `k` | the detail pane follows, 10 to 13 ms after `send-key` |
| `↩`, `ctrl+d` | the detail has the keys; the comment, which only `bd show` gives, is there |
| `a` | `claimed ID` in the footer after 1134 ms; bd has `in_progress` and the assignee `smoke`; the row has `◐` |
| `x`, a reason typed with a slip and mended with `←` and `⌫`, `↩` | `closed ID` after 1113 ms; bd has the reason as mended |
| `n`, a title, `tab` `→` `tab` `←`, `↩` | `created ID` after 1090 ms; bd has the title, type `bug` and priority 1 |
| `block call new {title, type, priority}`, `block call close {id, reason}` | both happen; a reason of `Done; touch FILE $(touch FILE)` reaches bd whole and makes no file |
| `block call select {"id":"smoke-nope"}` | the call fails with `smoke-nope is not in this list` |
| `rex events -s SESSION --json` | `"wrote","payload":{"command":"claim","id":"…","ok":true}`, and the same for close and create |
| `?` at 104 × 70 | ` beads.rex 0.1.0   Rex 1.1.0-preview.4   bd 1.4.1`, and no warning of an old Rex |
| `/`, `door` | only what matches; `esc` twice brings the list back |
| a press on a row, on `? help` and `/ search` in the footer, the wheel over the detail | selects; opens help; opens the search; scrolls |
| 72 × 20, 40 × 22, 40 × 10 | medium and narrow screens, the footer trimmed to fit, no row longer than the block |
| 20 × 5, 12 × 3, 5 × 2, 1 × 1, 2 × 40, 300 × 3, then 104 × 24 | the block still draws and answers; 12 × 3 is ` … · Open ▾`, a rule, ` ? help` |
| `--uninstall`, `--bd ~/bin/slowbd` (written with `~` by hand), reload | init.lua as the user had it in between; the plugin restarted by itself (new pid); bd found through `~` |
| with a bd that takes 3 s: `block call refresh`, `block call claim`, `q` at once | the viewer closed with the claim still waiting behind a read (bd's own log had no `update` yet); bd had the claim about 5 s later; the server's log has `after its viewer closed, bd update ID: exit 0`; no helper ran after that |
| the server's log | no `ignored unknown fields`, no ERROR or WARN but the refused `select` |

### Timings: the block answers while bd sleeps

`bd` is a wrapper that sleeps 3 s before the real one. After `block call refresh`, with a bd asleep in the helper
(checked: the wrapper had logged a start and no end when the tenth call came back):

```
idle:               ten calls of select took 14 15 11 9 11 10 12 10 10 12 ms
during the refresh: ten calls of select took 15 12 13 12 9 9 11 11 11 12 ms
a key moved the selection while bd slept: on the screen 12 ms after send-key
```

Each time is one `rex block call` from start to exit, the CLI's own start included. The bar was 200 ms. The first
load through the slow bd took 20 s (its commands go one after the other, 3 s each). In the three runs before
this one the slowest call during the refresh was 13 ms each time.

### Two bugs it found in `lua/`, fixed with a test first

| Bug | Seen | Fix |
|---|---|---|
| **A method whose arguments include one named `type`.** Rex reads an `args` table that has the key `type` as a schema that is written out. `new`'s `{ title = "string?", type = "string?", … }` became the schema `{"type":"string?",…}` | `rex block call new '{"title":…}'` failed: `validating root: type: map[…] has type "object", want "string?"`. The key `n` was not affected | `keymap.lua` writes the schema out for a command that has such an argument (`type = "object"`, `properties`, `additionalProperties = false`). `tests/keys_test.lua`, `test_an_argument_named_type` |
| **`hints:at(x, y)` returns the key of the hint, a string**, not the hint. `draw.lua` read `.key` of it, which is nil for a string | a press on a hint of the footer did nothing | `draw.lua` looks the command up by the string. The fake's `hints:at` returns the string too, and `draw_test`'s `test_hit_maps` and `mouse_test`'s footer taps cover it |

### What the events look like (probe block `docs/probes/t14probe.lua`)

- **Keys from `rex send-key`:** `shift+b` arrives as `{ key = "B", text = "B" }`; a bare `B` as `b`; `shift+[Slash]`
  as `?`; `space` as `{ key = "space", text = " " }`; `left`, `tab`, `enter` with no `text`. So a script types a
  capital as `shift+` and the letter.
- **Mouse through `block.event`:** `{"type":"mouse","payload":{"action":"press","button":"left","mods":"","x":0,"y":0}}`
  arrives in Lua as `{ kind = "press", button = "left", mods = "", x = 1, y = 1 }`: the API counts cells from 0 and
  Lua from 1. `action = "release"` arrives as `kind = "release"`; `drag` and `move` did not arrive.
- **Wheel:** `{"type":"wheel","payload":{"x":3,"y":4,"delta_x":0,"delta_y":2}}` arrives as
  `{ kind = "wheel", dy = 1, x = 4, y = 5 }`. `dy` is 1 or -1 whatever the size of `delta_y`. Which way a real
  wheel or a finger sends is not known from here.
- **`hints:at`** takes the block's coordinates, 1-based, and answers with the key string; nil between hints.
- **`rex.text.width`:** `木の扉` 6, `🚪` 2, `e` + U+0301 1 (as U+00E9), U+2602 U+FE0F 2, a family of three joined
  with ZWJ 2.
- `rex.fs.home_dir()` is there (`/tmp/beads-smoke/home`); `rex.tui.style({})` is taken.

### The synchronous runner and slow mode

`rex.exec.start` and `wait` from a block's callback, as `bd.sync_runner` uses them (probe method `exec`):

| Case | Result |
|---|---|
| `{ "bd", "version" }` with `env = { PATH = rex.exec.login_path() }` | found and run (`code = 0`); the login PATH began with `$HOME/bin` from `.profile` |
| a name that is not on the PATH | `start` returns `nil, "no-such-bd: executable file not found in PATH"` |
| a path that is not there | `nil, "/no/such/bd: fork/exec /no/such/bd: no such file or directory"` |
| `sleep 3` with `timeout = 1` | `wait` returns after 1.0 s with `{ code = -1, ok = false, signal = "SIGTERM", timed_out = true }` |
| the server started with `BEADS_DIR=/tmp/beads-smoke/no-such-beads` | a child sees it; under `/usr/bin/env -u BEADS_DIR` it does not |

Then live, on a server started with that `BEADS_DIR` (with which `bd list` in the project fails: `no beads database
found`): the viewer loaded as before through the helper, which unsets it. The helper was killed from outside three
times (`kill -TERM`): a new one after 1 s, after 2 s, then none, and the footer said
`stale · 15 s · bd: the helper ended (SIGTERM)`, then `slow mode: the helper ended (SIGTERM) · fresh · 0 s`. In slow
mode `block call claim` came back after 407 ms with the claim made (bd agreed), an issue made outside showed up
after 6 s, and no helper ran. `r` started a helper again and the footer was plain.

In slow mode a bd that cannot be started comes back from the runner as `helper`, `cannot start bd: …`, not as
exit 127: the "bd was not found" screen of the helper's way was not looked at in slow mode.

### The helper's deadline, live (`docs/probes/t14-kill.sh`)

bd is a wrapper that, on `list`, ignores TERM and stays for 60 s. A manual refresh has 15 s.

| Helper | Seen, in seconds after the refresh |
|---|---|
| as shipped | 15: helper and bd there. 16: the helper gone, bd an orphan. 17: footer `stale · 17 s · bd: no answer from bd in 15 s`. 18: bd gone, a new helper, and the old helper's folder in `TMPDIR` cleared by the new one |
| a copy with `trap '' TERM` in `helper.sh` | 17: the footer as above, helper and bd both still there. 19: both gone in the same second, a new helper |

So a helper that ignores TERM is gone 2 to 3 s after its deadline, and its bd child with it: `helper.lua`'s SIGKILL
after the grace, as the fake has it. Whether the bd child fell to that SIGKILL or to Rex clearing the group right
after is not told apart by this.

Timers of a block ran throughout with no client attached to the session: the polls, and the deadline check.

### The action, with no client

| Step | Seen |
|---|---|
| `rex do beads` | `Error: beads.rex: there is no tab to open in. Run it with a key or from the palette of a Rex window` |
| as the palette runs it (`docs/probes/t14act.lua`), in a session with one shell in the project | a floating layer with the viewer, focused, at `[0.075, 0.075, 0.85, 0.85]`; its header says `beads  proj` |
| `{ type = "pane" }` while that popup has the focus | a tiled viewer beside the shell, with the project too: the folder came from the tab's shell |
| `{ type = "pane" }` beside a shell of 200 columns | ratio 0.6601941747572815 = 1 − (64 + 6) / (200 + 6): `size` answers without a `session_id` |

### A load error, and what `rex config check` makes of it

| Change (in the copy that the config links to) | `rex config check` | After `rex config reload` |
|---|---|---|
| a syntax error at the end of `block.lua` | exit 0, with `warning beads/init.lua:44: rex.plugin: member "module": beads/block.lua does not parse: … so this entry is ignored and plugin "yt.lotus.beads" is kept as it was` | the plugin that ran keeps running; `rex keymap` still has the user's `alt+cmd+k` and `alt+cmd+b` |
| a syntax error in `settings.lua`, which `init.lua` requires | exit 1, `error: …/beads/init.lua:16: …/settings.lua line:300(column:4) near 'this': syntax error` | the reload reports the same error; the plugin keeps running and `rex keymap` still has both keys |
| `M.FLOOR = "9.0.0"` | | help's last lines: the versions, then `Rex 1.1.0-preview.4 is older than 9.0.0; some things may not work` |

So Rex parses the plugin's module at config time and only warns. `install.sh` therefore asks for more than exit 0:
`rex config check` must list `yt.lotus.beads: Lua module …` among the plugins, or the install is put back.

An error in a module that the config itself loads (`init.lua`, `settings.lua`, `keymap.lua` and what they require)
stopped the user's `init.lua` at the `require` line, with the bare `require(…).setup(…)` that the installer wrote
when these rows were run. The lines are now under `pcall`: see "The installer's lines no longer stop the user's
config" below for the same row with them.

### The installer on a copy of the container's own config

`HOME` a copy of the container's `~/.config/rex` (five lines of plugins and probes), `REX_SERVER` set to the pid 1
server's TCP address so
that `rex server status` asked the pid 1 server for its version and nothing else:

```
$ sh install.sh --from /tmp/beads-smoke/src        → exit 0; the four lines after the last of the five
$ rex --autostart=false config check              → plugins: 5 … yt.lotus.beads: Lua module beads.block, …
$ sh install.sh --uninstall                       → exit 0; init.lua has the md5 of the original again
```

`rex config check` runs the top-level code of the file it checks, so this run ran once more what another probe in
that config starts at load, a writer of a file in `/tmp`. No server and no plugin was started for the copy.

### Not checked here: it needs a Rex app or a phone

| What | Why not here |
|---|---|
| How the screens look: colours, bold and dim, reverse for the selection, the box characters, wide characters and emoji in the app's font | `rex capture` gives the cells' text, and the cells line up; what the app paints is not seen |
| A real click, wheel and trackpad: which way `dy` goes, a tap and a drag on the phone | events were sent through the API in the shape above |
| `y`, copy the ID | the clipboard is the client's |
| The palette entry, `alt+cmd+b` from a keyboard, `esc` closing the popup in a window | no client; the action ran through `client.action` |
| A viewer in a tab that is not in front: do its timers run in the app as they do with no client | no client |
| The helper on the server of the Mac app (macOS `sh` is bash 3.2), the largest project's `list --all` and decode time | Linux and five issues here |
| The widths of the test fake against Rex's for more than the seven texts above | The fake now counts as Rex does for those: a cluster is one thing, an emoji is 2, a combining mark and a joined emoji add nothing, U+FE0F makes 2 (`tests/fake_rex_test.lua`). With that, a status icon of two cells (📌 in a fixture) is replaced by the plain mark in the golden screen, as `detail.lua` means it to be. Other scripts, flags, skin tones and what the app's font does with them were not compared |
| `frame:fill` as the app paints it | On the server it ran: every overlay clears its box with it, and the smoke test checks that the five rows of the create form have nothing of the list or of the panes' divider in them. `frame:field` and `field:key` with the raw event ran there too (the reason typed with a slip, and the title). The style that `fill` leaves, which is the terminal's default background, is the client's to paint |
| Whether SIGKILL of `helper.sh` reaches its bd child | Not told apart here: with a helper that ignores TERM, helper and bd were gone in the same second, by the SIGKILL or by Rex clearing the group after it. It needs a process trace, or a bd child in a group of its own |
| A recording for the README | needs the app; `docs/assets/tapes/tour.sh` plays the session for it and ran here against the demo block |

### The installer's lines no longer stop the user's config

The lines between the marks are now

```lua
local beads_ok, beads_err = pcall(function() require("beads").setup({}) end)
if beads_ok then rex.bind("alt+cmd+b", "beads") else rex.log("error", "beads.rex did not load: " .. tostring(beads_err)) end
```

`rex.plugin` and `rex.action` work from inside the `pcall`ed function: the smoke test installs these lines and the
plugin runs as before. The load-error row above, run again by `tests/smoke.sh` (section "a load error in the
plugin"), with a user's binding before the lines (`alt+cmd+k`) and one after (`alt+cmd+j`), and `this is not lua`
appended to `settings.lua`:

| Step | Seen |
|---|---|
| `rex config check` | exit 0, `bindings: 2`, `plugins: 0`, no error line: the error stays inside the lines |
| `install.sh --from` on the user's two lines, with the plugin broken like that | exit 1, `rex config check does not list the plugin yt.lotus.beads`, `init.lua` byte for byte as before |
| `rex config reload`, the lines already there | `rex keymap` has `alt+cmd+k` and `alt+cmd+j`. The plugin is removed (`saving block state failed … the plugin was removed` for the open viewer): before this change the reload failed as a whole and the old plugin kept running |
| `rex server stop`, then a fresh `rex server run` | `rex keymap` has `alt+cmd+k` and `alt+cmd+j` and not `alt+cmd+b`; `rex server status` lists no `yt.lotus.beads` |
| the fresh server's log | `ERROR beads.rex did not load: …/beads/init.lua:16: …/settings.lua line:300(column:4) near 'this':   syntax error … component=config source=init.lua:5` |
| `settings.lua` mended, `rex config reload` | the plugin runs again and `alt+cmd+b` is bound |

What `rex config check` prints, which the installer now goes by: a check that ran starts with `path: FILE` (after
`Error: the configuration has errors` when there are any, exit 1); `rex config chek` prints
`Error: unknown command "chek" for "rex config"`, exit 2, and no `path:` line. Without a `path:` line the installer
says `could not run rex config check: …` and blames no file.

The two error lines of the refused `select` share one `request_id`; the smoke test now leaves out those two lines
only, and any other method that failed counts.

### What the runs left in the container

The Linux bd named above. The first `bd version` there also made `~/.beads/eventsData` (empty) and
`~/.config/bd/config.yaml` (bd's metrics setting); both were removed again. The other probe's file in `/tmp` has a
new timestamp (above). About 100 more zombie processes hang off pid 1, which does not reap them, until the container restarts.
`init.lua` has the md5 it had, the pid 1 server was not restarted and has its one session and four
plugins, and `docs/probes/rig-cleanup.sh` leaves `~/.bash_history` alone.

## Panes, files and the clipboard

Pane links did not ship in 0.1.0; the last column says what a later version would use.

Checked on 25 Dec 2026 on the container's Rex Server 1.1.0-preview.4, a session with two tabs, the
Mac app (Rex 1.0.3-snapshot.2524) attached over TCP. The probe is `docs/probes/panes-probe.lua`, a block type
`yt.probe.panes.block`; its action is `docs/probes/panes-action.lua`, which `init.lua` requires. Most keys were
sent with `rex block send-key` and read from the server log; `c`, `3`, `4`, `5`, `6` and the shortcut were pressed in
the Mac app, with the owner watching.

| Question | Finding | What a later version would use |
|---|---|---|
| **session ID source** | From a key, timer or focus callback, `rex.session.view{}` and `rex.session.list_blocks{}` with no `session_id` answer the block's own session (7 ms and 12 ms the first time, under 1 ms and 3.4 ms after). `self` has `id`, `options` and `state` only; the key event is `{key="s" text="s"}`. The fallback, `ctx.session_id` put into the block's options by the action, also works | Call both without a session ID; read it from `view{}.session_id` where a key is needed |
| **block_id type** | A string, `"block:01a2…"` | Store it as a string |
| **terminal filter** | Each `list_blocks` entry has `block_id`, `creator_name`, `drop`, `flavor`, `host_id`, `label`, `layer_id`, `owner` (`client:…`, absent when no app shows it), `placement`, `ui`, `window_id`. Blocks of every tab are listed. A terminal has `ui = {"terminal"}` and a flavor starting `com.superlogical.terminal`; there is no `cwd` | A placed terminal: `placement == "placed"` and `ui` contains `"terminal"`, not `self.id` |
| **label field** | `label`, and for terminals it is mostly `shell` | Show the folder beside the label |
| **folder cost** | `rex.block.call(<terminal>, "process")` answers the folder (`<home>/project`) in 0.5–1.2 ms a terminal, 1.7 ms for two | The picker shows each terminal's folder |
| **state folder** | `os.getenv` is a function; `XDG_STATE_HOME` is not set on the container, `HOME` is `<home>`; `rex.fs.home_dir()` answers `<home>` | `$XDG_STATE_HOME`, else `rex.fs.home_dir() .. "/.local/state"` |
| **mkdir** | One `rex.fs.mkdir` makes two missing levels; `write`, `read`, `exists` and `remove` all answer `true` or the text, in under 3 ms | One call |
| **focus** | `rex.session.focus_block{block_id}` from a key callback answers `{revision=…}`. For a terminal in the viewer's own tab, the Mac focuses it (typing goes there). For a terminal in another tab, the server makes it that tab's focused block and, from a CLI key, the active tab, but **the Mac stays on the tab it shows**. `rex.client.queue(action, args)` takes an action name (a string) and fails from a block callback, also as its first call: `no client in scope to perform`, so `session.select` and `client.tab.goto` cannot be asked for | Same tab: `focus_block` from the block. Another tab: only an action run by a client (a key bound with `rex.bind`, or the palette) can do it, see below |
| **callbacks that may call rex.session** | key, `self:after` timer (0.5 ms) and `on.focus` (0.6 ms) | Refresh links on focus and on a timer |
| **session ID after a restart** | Unchanged by `docker restart`; blocks and their IDs survive it too (the probe kept `block:…564684`) | The links file is keyed by session ID |
| **block IDs** | A closed block's ID leaves `list_blocks`; a new block gets a new ID (8 opens, none reused) | A link whose block is not listed is dead |
| **dead sessions** | `view` or `list_blocks` with a gone ID fails with `session … not found (status=404 code=session_not_found)`; `focus_block` on a gone block with `… not found in any window (code=not_found)` | Prune a session's links on `session_not_found` |
| **popup after `w`** | Only one way keeps the viewer: `focus_block`, then `rex.session.set_layer_state{layer_id = <the popup's layer>, state = "minimized"}`, in the same key callback. The popup leaves the screen (on the Mac it becomes a chip at the bottom right) and the action's `set_layer_state{state = "normal", focus = true}` brings back the same block with its state. `close_layer` and `self:close()` close the block (the action then makes a new one); `close_layer` first ends the callback's block before the focus call; `state = "hidden"` is refused: `state must be 'normal' or 'minimized'` | `w` from a popup: focus, then minimize. The action, pressed on a minimized viewer, restores it |
| **clipboard** | `self:copy(text)` from a key pressed in the Mac app puts the text on the Mac's clipboard (`probe 1798253598` pasted into a shell). From a key sent by the CLI the Mac's clipboard is unchanged: the copy goes to the client that pressed the key | `Y` copies with `self:copy` |

### Another tab: only an action can show it

Checked again on a Mac's own server (Rex Server 1.1.0-preview.4, the same build), the Mac app attached locally,
a session with two tabs. From a block callback:

- `rex.client.perform{client_id = <the block's owner>, action = "session.select", …}` is refused: `a block cannot call
  client.perform. It can call the methods of its own session and those of the other blocks in it`. The same call from
  `rex do` with the app's client ID works, and the Mac shows the other tab.
- `rex.invoke("probe_jump")` returns `true, nil`; nothing switches.

From an action bound to a key (`rex.bind("alt+cmd+j", "probe_jump")`), pressed while the probe popup had the focus:
`ctx` has `client_id` (the Mac app), `block_id` (the focused probe) and `origin = "key"`; `focus_block` on a terminal of
another tab and then `rex.client.queue("session.select", {session_id, window_id})` switch the Mac to that tab with the
terminal focused. Pressed again from there, it switches back.

On the Mac's own server the Mac app does apply the server's `rex.bind` keys (⌥⌘P, ⌥⌘J); on the container server
reached as a remote host it did not (below).

Two more things found on the way:

- An action declared with `rex.action` inside a plugin's module does not exist (`no action named "probe_panes"`), and a
  `rex.bind` to it does nothing. Declared from `init.lua`, it works.
- The Mac app does not use the container server's `rex.bind` keys: `rex keymap` there lists `alt+cmd+p` and
  `alt+cmd+b`, but pressed in the Mac app ⌥⌘P went to the shell as `ESC p`. The action by name (`rex do`, the
  command palette) works. The README says so.

beads.rex's action closed an open popup with `close_layer`, which throws the viewer away; since 0.1.0 it minimizes
it instead. Checked on the container with `rex do`: after `set_layer_state{state = "minimized"}` on a focused popup, the
window's `focused_block_id` moves to the tab's terminal, and the layer stays in `view{}` with `state = "minimized"`
(a normal layer has no `state` field). So the next press of the action finds the popup without the focus and
restores it.

## Focus on the server (0.1.0)

Checked on 26 Dec 2026 (UTC) on the container's Rex Server 1.1.0-preview.4 with the `focus` branch at `014add9`,
the demo block driven with `rex block send-key` and read with `rex capture` (no app attached):

| Check | Result |
|---|---|
| Focus at 64×30, 104×30, 130×30 | All five sections, the reason column and, from 104, the detail beside the list |
| The header while the scope changes (`2`, `3`, `4`, `1`) | The scope names stay in the same columns; only the bars move |
| Headings | `h` on an issue goes to its heading, `h` folds it (` ▸`), `l` unfolds, Enter toggles |
| `b`, Esc, Esc in a popup | Searched `k3.4`, Enter, `b`: the detail shows `light-k3.3`, which the search hides; Esc: back to `light-k3.4`; Esc: out of the detail |
| The action on an open popup | Pressed: the layer is `minimized` and the tab's pane has the focus; pressed again: the same block, normal, with the focus. Six presses alternate |
| 500 issues | The draw test's 500-issue Focus draw, run in GopherLua (`rex do`, the CLI's Lua): best of five at 130×30, 5.3 ms. No `views.build` during the draw |
| README screens | Both captured from the demo pane here, `light-k3.4` selected, empty rows left out |

Found: `Z` with the cursor on an issue (`light-t7.1`, under Ready to assign) folds every section and leaves the
cursor on the Other open heading, not on the issue's own. Fixed since: it goes to the issue's own heading.

Not checked here, because it needs an app: the colours of both themes, taps on the iPhone, `Y` reaching the clipboard
(`self:copy` itself reached the Mac's clipboard in the probe above).

## The phone's keyboard (0.1.4)

Checked on 28 Dec 2026 on a Mac's own Rex Server 1.1.0-preview.4, with the Mac app and Rex for iOS 1.0.4-preview.2506
(an iPhone) attached. A probe method on the viewer block, called with `rex block call`:

| Question | Finding | What the viewer does |
|---|---|---|
| **which app shows the block** | `self` has `id`, `options`, `state` and `cache` only, and a mouse event has no client in it (`block.event` takes `type` and `payload`). `rex.session.view{}` with no `session_id` answers the block's own session, and each block in `windows[].layers[].blocks[]` (and `list_blocks`) has `owner`, absent when no app shows it | The block's `owner` from `rex.session.list_blocks{}`, on each tap |
| **its platform** | `rex.call("client.list", {})` from a block callback answers every client, each with `info.platform`: `"ios"` for the iPhone, `"macos"`, `"linux"`, or none for the CLI | Asked once a client: a client keeps its platform |
| **asking the app** | A block cannot call `client.perform` (above, "Another tab"); `rex.client.queue` has no client in a block callback. From a block method, `rex.call("client.perform", …)` to the iPhone waited out the 10 s of `rex block call` with the phone in the background; `rex -C <iPhone> --timeout 5s do client.keyboard.hide` from the CLI said `"iPhone" did not answer within 5s` | `rex -C CLIENT --timeout 1s do client.keyboard.hide` or `show`, started with `rex.exec.start` from the block's callback |
| **a command that is not waited on** | From `rex do`: `h:wait(0)` answers `nil` while the command runs and its result after. In a block plugin `detach = true` is refused: `rex.exec: detach = true does not work in a block plugin, because a command ends with the block that started it` (the server's log, the first try on the phone). `rex` is on the login PATH only when asked from a Rex pane, which has Rex's folder on its PATH; the plugin's has not, and `start` answered `rex: executable file not found in PATH` (the server's log, 28 Dec, 14:02) | The command runs in a timer callback of the block, which waits for it: started and left, Rex stopped it when the callback returned (`exit -1`, the server's log, 14:04). One command at a time a phone; what is asked meanwhile waits, and only the last is sent. `REX_BIN_DIR` and the Mac app's `RexServer/Versions/Current` folder are added to the PATH: from an environment like the plugin's, the phone took `client.keyboard.hide` in 57 ms |

Tried on the iPhone the same day, with Remote Control on: the keyboard goes away as it should, and the server's log has
the phone taking each `client.perform` in 35 to 76 ms. Not measured: how long the keyboard shows before it goes.
