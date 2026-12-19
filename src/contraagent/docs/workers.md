# Workers: coding agents on another host

A kind's launches can run on a **worker**: a process on another host, or in a container,
that starts the kind's coding agent there. The flow, the queue, the checks of each output
and the run's records stay in the pipeline's process, on this host. Only the coding agent's
process runs on the worker's host, in a copy of what the launch needs.

Use a worker when a task's coding agent needs another host's environment (an operating
system, a GPU, a network, a build), or when it must not reach this host. On this host, a
task's coding agent runs as the user who runs the pipeline and reaches what that user
reaches ([What a task's coding agent can reach](security.md#what-a-tasks-coding-agent-can-reach)).
A worker is the way to keep it apart.

## Start a worker

The run starts each worker with a command whose stdin and stdout carry the connection, and
the command runs `contraagent worker` on the worker's host:

::code{file="examples/reference/pipeline.toml" from="[workers.gpu]" to="# --- the pipeline's own tables"}

- The worker's host runs Linux or macOS, with the same version of contraagent as the
  run: a worker of another version refuses the connection. `uvx contraagent@<version>
  worker` in the command runs that version without installing it.
- The coding agents that the kind's routes name are on the worker's `PATH`, logged in as
  the worker's user.
- Nothing but the worker writes to the command's stdout. A login shell that prints a
  message on SSH breaks the connection; so does a `docker run` without `-i`.
- `ssh -a -x` gives the worker's host no way back to this host, and `ServerAliveInterval`
  makes SSH notice a connection that went silent.

The run starts a worker at the first launch of a kind that runs on it, and ends its
connection when the run ends. A worker keeps its files under
`~/.cache/contraagent/workers/<run uid>/<worker name>/` on its host
(`$XDG_CACHE_HOME`, when set, in place of `~/.cache`).

## Run a kind on a worker

`worker` in a kind's task table names the worker, as `agent` names its coding agent.
`[defaults]` gives the worker of every kind without its own, and
`agent_task(..., table={"worker": ...})` the kind's default, which the config outranks. A kind with no
worker runs on this host.

Every hop of the kind's failover chain runs on its worker: a hop changes the coding agent,
the model or the credential, never the host. A run checks the kind's worker when it routes
the kind, and refuses a kind that names a worker with no `[workers.<name>]` table.

## Confine a kind

A kind's confinement lists what its coding agent may read, write and connect to. Whatever
it does not list does not exist for the agent, and a worker confines each launch of the
kind to it, with every process the launch starts. It has six keys:

- `read`: what the agent sees read-only: files of the working directory, patterns as
  `changes` reads them (`"tests/**"`, `"!tests/fixtures/secrets/**"`), and paths of the
  worker's host, absolute, each at its own path (`"/srv/datasets/news"`).
- `write`: the directories of the working directory shown writable, relative, with no `..`.
- `network`: the names a launch may connect to besides those its route uses: a DNS name,
  `*.` and a name for every name under it, or `*` for any name. A name allows HTTPS at port
  443 and plain HTTP at port 80; `name:port` (`"git.example.com:8443"`) allows that port
  instead.
- `mount`: paths of the worker's host shown read-only under the working directory, each at the
  relative path its key names (`{ "vendor/style" = "/opt/libs/style" }`), for a library or a
  dataset that a tool looks for there. No mount is under another, and the agent sees the
  path of the host at its own path too.
- `hide`: paths of the worker's host left out of those `read` shows
  (`"/srv/datasets/news/private"`); see [Hide paths of the host](#hide-paths-of-the-host).
- `add_ons`: `true` to show the coding agent's add-ons on the worker, read-only, where it
  looks for them: the plugins, skills, agent definitions, commands and extensions a user
  installed into the coding agent's own home (see below). It is off by default, as what a
  launch's agent does then depends on the worker's home beside the task's plugin.

`agent_task(..., table={"confinement": Confinement(read=[...], write=[...], network=[...], mount={...}, hide=[...], add_ons=True)})`
declares it, and `[tasks.<kind>.confinement]` in the config outranks the declaration key by key.
`Confinement()` with no key is the narrowest: the agent sees no file of the working
directory, writes only its output and connects only to its route's names. A worker's
`read`, paths of its host, and `network` add to the confinement of every launch it runs. Its
`offer` lists the paths of its host that a kind's `read` and `mount` may name: a kind may show
a path of the worker's `read` or `offer`, or a path under one, and no other. The worker checks
each path again with its links resolved. A launch fails with the reason when a path it is shown
is not on the worker's host, is under no path of its `read` and `offer`, or passes through a
symbolic link below the path of `read` or `offer` that holds it: name the path the link leads
to, or offer it. No path a launch is shown may hold or lie in the directory that holds every
worker's files under the worker's cache directory (`~/.cache/contraagent/workers`), so a launch
sees no copy of another launch of any run there. A worker started with another cache directory,
by another user or with another `XDG_CACHE_HOME`, keeps its files where this worker does not
look: offer no path that holds them.

A launch sees each path of the host where its links lead. When a path of `read` or `offer`, or a
directory above it, is a symbolic link (a home directory that is itself a link, say), the
launch finds what lies under it at the path the link leads to; the path as written leads there
only when a path the launch is shown holds the link. Write the path the link leads to in the
config and in what the task is told. `contraagent check` warns of each path that a confined
kind or its worker's `read` shows whose links lead elsewhere on the run's host.

A socket under a path a launch is shown lets the launch connect to the process outside that
listens there, which could then act for it. Before each launch, the worker looks for a socket
under each path of the host the kind shows, by `read` or `mount`, and under each path of its
own `read`, and the launch fails with the socket's path when it finds one. A socket made
there later, while the launch runs, is not looked for, and the launch can reach it: show
only paths whose content does not change while launches run, such as an installed library
or a dataset, never a directory where programs keep their sockets.
`examples/reference/pipeline.toml` shows each key.

`contraagent check`, and the run's start, refuse a kind with a confinement:

- that has no worker: only a worker confines a launch;
- that has a route whose coding agent cannot run confined (`Backend.confined`): Claude Code,
  Codex and omp run confined; the other coding agents do not yet;
- that has a route whose credential is of type `workload_identity`: it is the worker host's
  own identity, which no launch sees;
- whose `changes` pattern is under no `write` directory, as its agent could not make such
  a change;
- whose `changes` patterns may cover `.git` and do not leave it out with `"!.git"` or
  `"!.git/**"`, as what a launch writes there would run outside the confinement later;
- that shows a path of the worker's host, by `read` or `mount`, that its worker does not
  offer: one whose declared parent is under no path of the worker's `read` or `offer`;
- that shows a path of the worker's host, by `read` or `mount`, whose declared parent is the
  run's working directory or under it: a launch sees the working directory only through its
  copy, so a relative `read` pattern shows those files;
- with a mount over a path the kind writes or changes: a `write` directory that may be the
  mount's path, under it or above it, or a `changes` pattern that may cover a path under it,
  any value filled in, as a mount is read-only;
- with a mount whose path names a git directory.

The write-back holds to the same rule for every path. When a launch of a kind with a
confinement changed a path that goes into a git directory, at any depth, the hop fails and
nothing of it is written back; the error names the paths. A git directory is `.git` in every
form that some host reads as `.git`, as git itself checks a path: in any case (`.GIT`), with
dots or spaces at its end (`.git.`), as the short name `GIT~1`, and with the code points that
macOS leaves out of a name (U+200C and the like).

They also refuse a worker that runs both kinds with a confinement and kinds without one.
The run's start then starts each worker that a kind with a confinement names, before any
launch, and refuses the run when the worker's hello does not say that it confines. A launch
of such a kind that reaches a worker that does not confine ends `launch_failed`, not
retried, with the reason.

A worker confines on Linux, as a user other than root, with bubblewrap 0.9 or later (`bwrap`,
not setuid; Debian 13 and Ubuntu 24.04 ship one) on its `PATH`, user namespaces that it may
make, and Landlock ABI 2 or later (Linux 5.19). A
worker that runs as root does not confine: inside, a launch's user would be root of the
worker's host, with each of its files that the plan shows. Before its hello, it
runs a canary: a child started as a confined launch is, which tries what a confinement
refuses and what it allows. Its hello says that it confines only when each item gave what
it should, and the run's refusal names the first item that did not. The worker's directory
must not be under `/tmp`, as each launch sees a new `/tmp` of its own: set `XDG_CACHE_HOME`
in its command when the cache of its user is there. For the same reason, the worker's Python
and the contraagent it runs must not be under `/tmp`: a launch sees them at their own path,
where its new `/tmp` would hide them. The canary's plan then cannot be made, so the worker
does not confine, and `contraagent check --workers` and the run's start say why, naming the
two paths as placed so that a plan could show what it must not. Install them elsewhere, as
`uv tool install` and a virtual environment in a project do. A virtual environment whose
`python` leads, through symbolic links, to an installation elsewhere (one that uv installs, say)
runs inside too: the worker shows the installation, and makes each link on the way to it again
inside. A cache directory reached through a symbolic link is fine: the worker resolves its
directory once as it starts, and the rule on `/tmp` holds for the path the link leads to.

A confined launch runs in bubblewrap, in new namespaces, over an empty root. It sees the
system directories of the worker's host, the worker's Python and contraagent, the coding
agent's install, the worker's `read`, the paths of the host its kind shows and its copy
read-only, with each mount of its kind at its path under the copy; its `write` directories, the
directory of its output and a state directory of its own (its `HOME`) writable; and a new
`/tmp`. It also sees, read-only, a directory of its own with two sockets: its egress's, and
the one through which its rows, questions and notices go to the run (see below). Before the
coding agent starts, contraagent applies Landlock rules to the same paths and a seccomp filter,
and checks both. The launch reaches the network only through its egress, an HTTP proxy that the worker runs for it, which lets through the names of
`network`, the worker's and the route's, each at its port, and refuses every address that is
not global: an address of the worker's host, a private, shared (`100.64.0.0/10`), loopback,
link-local, unique-local (`fc00::/7`), multicast or reserved one, and an IPv6 address that
carries such an IPv4 address (IPv4-mapped, NAT64). A cloud's metadata address is among
them. Every process the agent starts stays inside, and ends when the
launch ends.

The launch's row of `launches.jsonl` holds its `confinement`: a digest of what the worker
enforced, whether the confinement held, and the requests its egress refused, with the
egress's log on the worker's host. Its hop in `journal.jsonl` holds the counts and the first
requests refused (`Hop.confinement`), which the monitor shows under the task's output. A
confinement that did not hold ends the launch `launch_failed`, not retried, and nothing of it
comes back. When the content of a file the launch could not write changed at its path, the
worker confines no other launch. A launch that moved such a file, by renaming a directory
above it, broke only its own copy: it fails, and the worker goes on. The worker reads and
writes what a launch wrote (its state directory, its `write` directories, its output) through
no symbolic link the launch left there, and a launch that left one in the worker's way fails.

### A path for each task

Each path of a confinement may name `{unit}`, `{key}` and `{kind}`, as `changes` does: `{unit}`
is the task's unit, or its key when its call gives one (or no unit), `{key}` its key and
`{kind}` its kind. A launch sees the path with its task call's values filled in, so one
declaration gives each task a directory of its own:

```toml
[tasks.audit.confinement]
read = ["/srv/sessions/{unit}"]
```

A field is exactly `{unit}`, `{key}` or `{kind}`, with no format spec and no conversion: the
config refuses `{unit:.2}` and `{unit!r}`. A mount's path in the working directory and a hidden
path name none, so the check can compare them. A value fills a field only when it is a name of
one segment: not empty, not dots alone (`.`, `..`), and with no `/`, `\`, control character or
lone surrogate. No path a value fills in may name a git directory (`.git` in any form some host
reads as `.git`): its hooks and config would run outside the confinement, and its config may
hold a token. The run never puts a file in a git directory into a confined launch's copy, by
its place in the copy or by its path on its own host with every link followed: not a file of
the working directory, an input file, the output file, a file of a plugin directory (a plugin
that is a git checkout goes without its `.git`), the settings or a context file. A task call whose values do not fit is refused before it launches: by `contraagent
check` and by `Pipeline.run`, before anything launches, for the tasks the flow creates before
its first wait, and at the task call for a task an async flow creates later (a `ValueError` in
that flow call). So is the n-th task of one kind and unit in a flow call (`<kind>-<unit>~n`) when
its confinement names its key: give it a key of its own with `.options(key=)`.

The part of a path before its first field is its declared parent, and every path a value
fills in lies under it: `contraagent check` asks that the worker offer the declared parent,
and refuses a path that may be the run's working directory or lie under it once filled in. The
worker shows a filled path only when it passes through no symbolic link below the path of its
`read` or `offer` that holds it, so a link in one task's directory cannot lead to another's.
The launch's row of `launches.jsonl` holds its confinement with the values filled in. The
values are those of the task call, so a resume gives a task the same paths again.

A value of the task call keeps a path in its place, but it does not say who may see it: the
flow chooses each unit. When a template keeps the work of different owners apart, take the
units from your own records, never from what an agent wrote: an agent that names another
owner's unit in its output would get that owner's directory in the next task.

### Hide paths of the host

`hide` leaves paths of the worker's host out of those `read` shows, and a hidden path always
wins: nothing under it is shown, whatever `read` names. The one way into a hidden path is a
hole, a path of `read` that is a hidden path and one segment that is exactly a field. It shows
that one entry of the hidden path, the one the task call's value names:

```toml
[tasks.audit.confinement]
read = ["/srv/project", "/srv/project/sessions/{unit}"]
hide = ["/srv/project/sessions", "/srv/project/.git"]
```

This shows the project but its git directory, and none of its sessions but the task's own. A
hidden path is a whole path of the host, with no field, written as the host spells it (no `/`
at its end, no `//`), under a path that the same `read` shows with no field. Any other path of
`read` that a value could fill in to show part of a hidden path is refused: a path with no
field in a hidden path, a path with a field whose declared parent lies above a hidden path or
in one, but for a hole, and a hole in a hidden path that holds another hidden path. A mount is
never a hole: its path of the host lies in no hidden path and holds none. So a value of the
task call never decides whether a hidden path is shown.

The rule is the confinement's own. Building a `Confinement` checks it, through
a declaration's `table=`, `KindConfig` or the config file, and raises `ValueError` for one
that breaks it. The run fills each hole in for a task call and hands it to the worker apart
from `read`, and the worker shows a path in a hidden one only as a hole the run's filling of
the declaration made, one entry below the hidden path. No caller names a hole another way.

The worker shows a path that holds a hidden one entry by entry: each entry of the directory but
the hidden one, and on the way down to a hidden path, each entry of each directory on the way.
A hidden path does not exist for the launch, the same as any path the confinement does not
list. The worker finds each hidden path, and each directory on the way to it, by its device
and inode in the listing of the directory that holds it, so a listing that spells a name
otherwise (another case, on a file system that folds case) leaves it out all the same. A hidden
path must be on the worker's host as written; one that is not refuses the launch. An entry that
is a symbolic link is not shown in a directory the worker shows entry by entry, and an entry
that appears after the launch starts is not shown either.

The worker compares every path a launch is shown, and each directory above it, with the hidden
paths by device and inode, and refuses the launch when one is a hidden path under another name:
a hard link or a bind mount at a path the kind shows, or another spelling on a file system that
folds case. It opens each path the kind shows as it finds it, and bubblewrap mounts what it
opened (`--ro-bind-fd`, which needs bubblewrap 0.9; the canary checks it), so a rename on the
host after that changes nothing the launch sees: it opens each path entry by entry from the
root, through no link, and judges the device and inode each step's descriptor gives. In a
directory it shows entry by entry, the worker shows no symbolic link, no regular file that has
another name, and no entry that is the root of a mount: a hard link or a bind mount there could
name a hidden file or directory. This leaves out a file that is legitimately hard-linked too,
such as a uv or pnpm environment that links its files from a shared cache: show the directory
that holds it as a whole path of `read`, or as a hole, rather than in a directory the worker
walks.

The worker compares with the hidden paths themselves, not with what lies in them, and it does
not look inside a directory it shows whole. So an alias that the host itself made of something
in a hidden path, outside every directory the worker walks, shows its content again: a bind
mount of a directory in a hidden one, or a hard link to a file in one, at a path `read` names or
inside a directory shown whole. Keep such names out of what a kind shows.

Each path the kind shows is a mount, and bubblewrap takes a limited number of arguments: a kind
that shows more than 2500 paths of the host (entries beside a hidden path included) is refused
before its launch. Hide a path in a directory with fewer entries, or name a directory nearer the
hidden path.

### Directories above a path of the host

A launch can list each directory above a path of the host its kind shows, up to the path of the
worker's `read` or `offer` that holds it, and each directory the worker shows entry by entry. A
Landlock rule lets the launch list beneath each such directory and read no file there. The
names a listing gives are kept apart by the mounts: a directory that bubblewrap makes names only
what lies on the way to what the launch is shown, so a hidden path's name appears only on the
way to a hole, and the names in it never. The mounts and the Landlock rules each keep a hidden
file from being read. A directory above the path of `read` or `offer` is not listed: the launch
reaches what is under it by its path alone.

Python needs this for a package installed in editable mode. The installer writes a `.pth`
file into the environment's `site-packages` that names the directory holding the package (the
project, or its `src`), and Python lists that directory to find the package in it. Show the
environment, the package's directory and the Python the environment was made from, and offer
the project or a directory above it, so the directory the `.pth` file names can be listed:

```toml
[workers.box]
command = ["contraagent", "worker"]
offer = ["/srv/project", "/opt/python"]

[tasks.audit.confinement]
read = ["/srv/project/.venv", "/srv/project/mypackage", "/opt/python"]
```

### Claude Code, Codex and omp inside a confinement

A confined launch's coding agent sees its own install read-only: for Claude Code,
`~/.local/bin/claude` and the version it leads to; for Codex, the `codex` script, its npm
package with the native program, and `node`; for omp, `~/.local/bin/omp` and the one program
it leads to. Its `PATH` names their directories and the system's. Its state directory is its
`HOME` and its config directory (`CLAUDE_CONFIG_DIR`, `CODEX_HOME`; for omp, its agent
directory `PI_CODING_AGENT_DIR` is `agent` of the state directory, in place of any omp
profile), made for the copy and removed with it, so the rounds that resume a session find it.
The files the backend writes for a launch (a system prompt, an output schema, the links to a
plugin's skills) are in the state directory too. omp unpacks its native addon there
(`PI_NATIVES_DIR`), about 155 MB, on the first launch of each copy.

Its variables are built from nothing of the worker's: those above, the coding agent's own
(Claude Code gets `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1` and `DISABLE_AUTOUPDATER=1`;
omp gets contraagent's config overlay and its tool rules), the credential's,
`Pipeline(env=)`'s, the run's `CONTRAAGENT_*` and the egress's. The worker reads the
credential's secrets from its own variables, as for any launch on it, and passes only those; a
`vertex` key file is copied into the state directory.

A launch on a login, `subscription` or `ambient`, gets a copy of the login in its state
directory, owner-only. For Claude Code it is the file `.credentials.json` from the
subscription's `config_dir`, else from the worker's `CLAUDE_CONFIG_DIR` or `~/.claude`. For
Codex it is the file `auth.json` from the `config_dir`, else from the worker's `CODEX_HOME` or
`~/.codex`. omp keeps every login in one database, `agent.db` of its agent directory: the
copy is a new `agent.db` in the launch's agent directory that holds the tables of omp's logins
and one row, the first one not disabled of the route's provider, taken from the `agent.db` of
the subscription's `profile`, else of the worker's `PI_CODING_AGENT_DIR` or `~/.omp/agent`. On
`ambient` the launch gets the worker's own login (for omp, of the model's provider) and none of
the worker's variables. A worker that has no such login refuses the launch, and so does one
whose omp login is encrypted (`OMP_AUTH_ENCRYPT`).

The coding agent may refresh its copy during the launch. When the launch ends, the worker writes
the copy back over its own login only when the copy is a login of that coding agent, names the
same account as the worker's login, and is newer:

| Coding agent | Account | Newer |
|---|---|---|
| Claude Code | `claudeAiOauth.accountUuid` | a later `claudeAiOauth.expiresAt` |
| Codex | `tokens.account_id` with the `email` of `tokens.id_token` | a later `last_refresh` |
| omp | the `accountId` of the row's `data` with its `email` | a later `expires` |

The worker reads the copy through no link the launch left; omp's copy, with its write-ahead log,
in a directory of the worker's own, where SQLite checks it before the worker reads its row.
Then the worker reads its own login again and decides. It writes the copy back holding a lock
on the directory of its own login that every worker of the host takes, and only while its own
login is still the one it read: Claude Code's and Codex's file is replaced whole, so a reader
finds the old login or the new one, and omp's row gets the copy's `data` in one transaction of
the worker's `agent.db`. The worker keeps its own login in any other case: a copy that is not a
regular file, not a login, of no account or of another, or not newer, and a login of its own
that is gone or changed meanwhile. The launch's row of `launches.jsonl` says what became of the
copy (`confinement.login`) and why the worker kept its own (`confinement.login_why`).

The names its route uses are added to the egress: `api.anthropic.com` for Claude Code with an
`api_key` or `oauth_token`, and with `platform.claude.com` and `claude.ai` on a login;
`api.openai.com` for Codex with an `api_key`, `chatgpt.com` and `auth.openai.com` on a ChatGPT
login, and all three on `ambient`, whose `auth.json` may hold either; the `base_url`'s name
for a `gateway`, `bedrock-runtime.<region>.amazonaws.com` for `bedrock` with a `bearer` token,
and `<region>-aiplatform.googleapis.com` and `oauth2.googleapis.com` for `vertex` with a
`credentials_file`. A `bedrock` credential with an AWS profile and a `vertex` one without a key
file read files of the worker's home, which no launch sees, so they do not run confined.

omp's names are those of the model's provider:

| omp provider | Names |
|---|---|
| `anthropic` | `api.anthropic.com`; on a login, `platform.claude.com` and `claude.ai` too |
| `openai` | `api.openai.com` |
| `openai-codex` (a ChatGPT login) | `chatgpt.com`, `auth.openai.com` |
| `opencode-zen`, `opencode-go` | `opencode.ai` |
| a `gateway`'s provider | the `base_url`'s name |
| another provider, on a login | none: the kind's or the worker's `network` lists its hosts |

A route of omp with a key of another provider does not run confined. A route on a login of
another provider does, with no name of its own: an omp login of any provider is a row of
`agent.db`, which the launch gets a copy of and the worker writes back as above. Such a provider
may be one that an omp extension adds, in a plugin installed with `omp plugin install` or
`omp plugin link`, which the launch loads as an add-on (below). Its API and the refresh of its
login go to hosts that only the extension knows, such as an identity provider and its token
endpoint, so contraagent cannot know them: list them in the kind's `network`, or in the
worker's. `contraagent check` names each such provider, with what the kind's and the worker's
`network` list now, as a reminder. A login of such a provider is billed as any login,
flat-rate, unless its credential declares its [billing](routing.md#budgets) `metered`: declare
it for a login that the extension exchanges for a token charged for each call.

As it starts, omp asks for the model lists of other providers, local servers among them; the
egress refuses those requests, and the launch goes on.

A stdio MCP server runs inside the launch's confinement too, so its program and its files must
be among what the launch sees: the system directories, the worker's `read`, or the files of the
working directory that the confinement shows. The worker's `/tmp` is not among them.

The coding agent's own sandbox is off inside: the confinement does not let a launch make a user
namespace, which both sandboxes need. Codex runs with `sandbox_mode = "danger-full-access"`,
with no usage data sent and no check for a newer version. Claude Code runs with the permission
mode of the launch, as on any host. omp has no sandbox of its own and runs as on any host. A launch runs as the worker's user, which is not root.

### A coding agent's add-ons

A launch's state directory is its coding agent's home and config directory, so what a user
installed into the coding agent's own home on the worker is not there. With `add_ons = true`,
the worker shows the coding agent's add-ons read-only, at their own path, and links the place
in the state directory where the coding agent looks for them to each:

| Coding agent | Add-ons | Where the launch finds them |
|---|---|---|
| Claude Code | `skills`, `agents` and `commands` of its config directory; each plugin installed for the user and enabled in its settings (`installed_plugins.json`, `enabledPlugins`) | `skills`, `agents` and `commands` of the state directory; each plugin by `--plugin-dir`, and the launch reads the user's sources (`--setting-sources user`) |
| Codex | the user's skills (`~/.agents/skills`) and `prompts` of its `CODEX_HOME` | each skill in `.agents/skills` of the state directory, after the task's plugins' skills, which win on a name; `prompts` of the state directory |
| omp | the plugins installed for the profile (`~/.omp/plugins`, `profiles/<profile>/plugins`, or `omp/plugins` of `XDG_DATA_HOME`), whose extensions omp loads, a provider's among them; `extensions` and `skills` of its agent directory (`~/.omp/agent`, or the profile's) | `.omp/plugins` of the state directory; the extensions and skills at their own path, named by a config overlay of the launch's own (`extensions`, `skills.customDirectories`) |

A link in an add-on that leads elsewhere, such as a plugin that `omp plugin link` linked from a
directory of its own, is followed only to a path under the worker's `read` or `offer`: offer
that directory. A link to any other path leads nowhere inside. The launch's row of
`launches.jsonl` lists what the worker showed (`confinement.add_ons`), and `contraagent check`
names each add-on directory on its route line, as this host's coding agent keeps them.

No file that holds a coding agent's secrets is shown, whether a kind asks for add-ons or not:
Claude Code's `.credentials.json`, `settings.json`, `settings.local.json` and `.claude.json`;
Codex's `auth.json` and `config.toml`; omp's `agent.db`, `config.yml` and `models.yml`. The
worker refuses a launch whose worker `read`, kind's `read` or mount would show one, naming it.
So the settings, hooks, permissions and MCP servers of the coding agent's own config do not
reach a launch: give an MCP server to a task through `Pipeline(mcp_servers=)`, and its secret
through a variable of the worker. omp loads the extensions and skills of its agent directory
only as add-ons, and nothing of the project's `.omp/`: contraagent turns off what omp finds in
the user's home and the project ([what a task agent sees](plugins.md#what-a-task-agent-sees)),
and the launch's own overlay names the two directories alone. So an extension that a confined
launch needs, a provider's among them, can stay in `~/.omp/agent/extensions` or go into an
installed plugin, and `add_ons` shows either. pi does not run confined yet.

### A worker in a container or over SSH

bubblewrap runs in a container only when the container's seccomp profile, its AppArmor
profile and the masked paths of its `/proc` are lifted: docker's default seccomp profile
refuses a new user namespace, its AppArmor profile refuses the mounts, and the masked paths
keep a new `/proc` from being made. With any one of the three left in place, the canary does
not start. The `[workers.sandbox]` table in [Start a worker](#start-a-worker) gives the
options: `--security-opt` with `seccomp=unconfined`, `apparmor=unconfined` and
`systempaths=unconfined`.

The image holds bubblewrap, contraagent, the coding agents and a user other than root, whom
`--user` names: a worker that runs as root does not confine. `--init` makes a small init the
container's first process, which reaps what a stopped launch leaves. The launches stay
confined by the plan: the options lift docker's limits on the container, not the worker's on
each launch, and the worker is the only process that runs in the container unconfined.

A worker over SSH needs no option of its own: its host runs Linux with bubblewrap, and the
user that SSH logs in as is not root and may make user namespaces, as `[workers.gpu]` shows.

## Check a worker

`contraagent check --workers` starts each worker that a kind names, reads its hello, and ends
its connection. For each worker it prints one line, which ends with the user the worker runs
as and the name of its host. A launch on the worker has that user's rights, and inside a
confinement no more than its plan shows. For a worker that a kind with a confinement names,
the line also says what its canary gave:

```
✓ worker box confines: Linux 6.8.0, bubblewrap 0.9.0, Landlock ABI 4; canary 18 of 18; it keeps launches out of the workers' files under its own cache directory alone: offer no path that holds those of a worker with another; runs as ca-confined (uid 1001) on build-3
✓ worker open runs as ca-open (uid 1002) on build-3; no kind it runs has a confinement, so each launch reaches what that user reaches
✗ worker gpu does not confine: its canary gave no outcome (bwrap: setting up uid map: Permission denied); AppArmor restricts user namespaces on its host (kernel.apparmor_restrict_unprivileged_userns=1); runs as worker (uid 1000) on gpu1
✗ worker old does not confine: canary item 11 (a new user namespace) gave ok, not ENOSPC; runs as worker (uid 1000) on old-box
✗ worker legacy does not confine: its canary gave no outcome (bubblewrap 0.9 or later is needed, which mounts a path from a descriptor (--ro-bind-fd); this host has bubblewrap 0.8.0); runs as worker (uid 1000) on legacy-box
```

The check fails when a worker does not answer, or when one that a kind with a confinement names
does not confine. A user that the worker's host does not name, such as the number that
`docker run --user 4321` gives, shows as `uid 4321`. Each run records every worker's hello in
`workers.jsonl`, once per connection: its kernel, bubblewrap, the Landlock ABI, the settings
of user namespaces, the user it runs as and its host (`user`, `uid`, `hostname`), and each item
of its canary with what it should give and what it gave.

When the canary does not start, the host keeps bubblewrap from making a user namespace:

- On Ubuntu 23.10 and later, AppArmor restricts user namespaces
  (`kernel.apparmor_restrict_unprivileged_userns=1`). Load an AppArmor profile that lets
  `/usr/bin/bwrap` make them, as Ubuntu's `bwrap-userns-restrict` profile does, or set the
  setting to 0 on a host that runs only workers.
- On a host with `kernel.unprivileged_userns_clone=0` or `user.max_user_namespaces=0`, set
  them to 1 and to a number above 0.
- In a container, start it with the options of the section above.

A worker that runs as root does not confine, whatever its canary gives. Run it as a user
other than root: for docker, give `--user` a user of the image; over SSH, log in as one.

## What goes to the worker and what comes back

Each launch runs in a copy on the worker's host, made as its hop starts. The copy holds the
task's working directory as it is then: each of its files but those the worker's `exclude`
patterns leave out (`[".git", "node_modules"]`, read as a task's `changes` patterns), and
symbolic links. The run also sends, by content, the plugin directories, the call file, the
input files that the call file names, the files that the launch's settings, MCP servers and
attachments name, and the task's output file as it is. A content goes once on a connection,
however many copies hold it.

No copy holds the runs directory or the config file the run was started with, by any of these
ways, when they lie in the working directory: not another run's transcripts, journals and
outputs, and not the config, which names credentials. The run finds both by device and inode,
not by name, so another name or a link to them leaves them out all the same. Of the runs
directory, a copy holds only the launch's own call file and the outputs of its run (`out/`),
which it may be given as input files: an input file that names the run's journal, records,
transcripts, emitted rows or notices, or another task's call file, does not reach it. Each path of the launch, and
each such path in the prompt, the call file and the environment, is written as its place in
the copy, so the coding agent finds every file where its call file says.

While the launch runs, its transcript comes to the run's `streams/` as the agent writes it,
and the monitor shows it as for any launch. The rows the task emits, the questions its agent
asks, and the notices that its hooks take reach the run while the launch runs, as for a launch
on this host. The worker gives each launch a socket of its own (`CONTRAAGENT_REQUESTS` in its
environment), through which contraagent's MCP server and notice hooks send these requests to
the run. The run records each one in its own logs before it replies, as the session it sent the
launch as: the agent names no task and no session. A request that comes once the launch has
ended, or once the connection has ended, is refused and records nothing, and the tool tells the
agent so. Each request has an id of its own. When the run's reply does not reach the worker
within 30 seconds, the request is sent again with the same id, for two minutes at most; the
worker sends it to the run once, and gives each sending the run's one reply, so a row is
never emitted twice. When the worker reports that the launch ended,
the task's output file comes back to the run's `out/`, and the run checks it there. A
correction round, or a continuation round, runs in the same copy, in the session of the
round before it. A worker removes its copies as it ends, so a round that comes on a later
connection, after a cut, finds no copy: it runs as a session of its own instead, in a copy made
afresh of the working directory as it is then, told the task's prompt before the round's own.
What the earlier rounds changed in the lost copy does not come back.

A run records where each attempt ran: its journal row, each of its hops and each line of
`launches.jsonl` name the worker (`worker`), empty for this host. In a run where an attempt
ran on a worker, the monitor shows the worker of each attempt beside its identity, in the
history and in the task's attempts. A launch's command line and working directory, at the
head of its transcript, are those of the worker's copy. While a launch runs, the worker reports
its processes every two seconds, the run keeps the last report in `remote/<key>.json`, and
the monitor (and a hub) shows them as the launch's processes, with their pids on the worker's
host.

The changes of a task that declares `changes` come back when its hop ends. When the hop
is kept (it ended ok, or its kind keeps a failed attempt's changes), the files the worker
reports created, changed or removed in the copy under the task's patterns are written to the
working directory here, and the run records them as the attempt's changes, as for an attempt
on this host. A path the patterns do not declare, or one that leaves the working directory,
is left out. A hop that is not kept writes nothing back: unlike an attempt on this host, a
failed attempt leaves no file it changed. The run writes back only over files that hold what
they held when the copy was made; when one changed here since (something but the task wrote
it), it writes nothing, and the hop ends `error` with that file named, so the next hop, or the
next attempt, works in a new copy. The check is on the files the hop writes, not those it
read: a hop may have read a file that another task changed meanwhile, as two tasks that run at
once on this host may.

Nothing else comes back. A launch that the run ends itself leaves the run's files as they
were: one past its `timeout_s` and the worker's `timeout_grace_s`, one whose task was
cancelled, and one whose connection was cut. The run gives such a launch its stop
(`timeout`, `launch_failed`) without the worker's word, and takes no output and no change of
it. Such a launch still returns to its task, which may then start its next attempt on any
route, only once the worker has said that no process of the launch is alive, or, when the
connection was cut, once the worker of the next connection has said hello. When the
worker's host is out of reach, no hello comes: the launch returns once the worker's lease and
`kill_grace_s` have passed since the cut. The run writes to the worker at least four times
within the lease (30 seconds), and a worker that hears nothing for its lease stops its
launches as it does when its connection ends, so by then it has killed what was left.
Neither side waits for the other to read what it writes: a worker whose run reads nothing
still keeps its lease and its kills, and a run whose worker reads nothing still ends each
launch past its `timeout_s`. A frame that makes no progress for the lease ends the connection on
either side.

When the run is stopped while such a launch waits, the launch goes on waiting. When the
run's process ends first, the task's in-flight marker (`inflight/<key>.json`) holds the time
of the cut and the time until which the launch must wait (`lost`), and a resume of the run
starts that task, on any route, no earlier. The task holds its slot while it waits, and the
other tasks go on. A run that resumes from that run (`resume_from`) reads the time there and
waits for it too, but writes it nowhere of its own: when its process ends while it waits, a
resume of it starts the task with no wait. A process that is killed outright while a launch runs on a connection that
is not cut leaves no such time: the worker stops the launch once its connection ends, and a
resume may start the task on another route before that.

## What a worker does not do

- The run sends the input files that the call file names, not the input roots whole.
- The preflight does not probe a kind on a worker: its coding agent is on the worker's host,
  and the kind's first launch is its probe.
- Credentials are the worker's. `ambient` is the login of the worker's host, and a
  secret's `env:` and `file:` name the worker's environment and files. The account a
  credential bills is unknown to the run, so a quota cap does not rest a credential of a
  kind on a worker.
- A service's address and an MCP server's command are what the run gives: an address of
  this host does not reach the worker's host, and the command of a local MCP server runs on
  the worker's host.

## What keeps this host apart

A task's coding agent has a shell on the worker's host, so it can stop the worker or write
to the connection in the worker's place. The run therefore trusts the worker for nothing it
decides. Whatever the worker sends:

- a launch ends past its `timeout_s` on the run's own clock, and the run waits at most
  `kill_grace_s` more for the worker to stop it before it cuts the connection;
- only the task's output file and its declared changes come back, only for a launch whose
  end the worker reported before the run ended it; the run checks the output as any output,
  and writes a change only under the task's patterns, in the working directory, over a file
  as it was when the copy was made;
- the run sends no launch of a task, or in a copy, while the worker has not said that an
  earlier launch of the same has ended;
- a request that the worker relays is recorded only for the task and the session of the launch
  the run sent with that number, and only while that launch runs.

That no process of a launch is left on the worker's host holds while the coding agent cannot
reach the worker: it cannot stop the worker's process, change its file of records or write to
its connection. The worker stops every process group it started when its connection ends,
and a worker that starts stops what a worker before it of the same run left and says hello
only once none of it is alive. A launch ends once no process of its group is alive, a command
that its coding agent left running included. A process that leaves its group (a session of its
own) is held only by a confined launch's PID namespace. Two setups give the worker that
ground:

- A container that the command starts for the run (`docker run --rm -i ... contraagent
  worker`): the worker is its first process, and the container ends with it.
- A worker that runs its coding agents as another user of its host, which cannot signal
  the worker or write its files.

Where the worker and the coding agent run as one user in one place, a process that the
agent starts on its own can outlive the connection, and only the run's side holds.

## Kinds that cannot be confined, beside kinds that can

Some kinds cannot be confined: their coding agent needs what a confinement refuses, such as to
make a user namespace, to use a network device of the host such as a tap, or to connect to a
service on the host's loopback. A worker that confines runs confined kinds only, so such kinds
run on a second worker, which does not confine them. Each launch there has every right of that
worker's user. On one host, three users keep the run, the confined kinds and the other kinds
apart:

- The run's own user runs the pipeline and holds its files: the working directory, the config,
  the runs directory, and a secret of the flow's, such as the seed that chooses a sample.
- The worker of the confined kinds runs as a user of its own. Its launches see only what their
  confinement shows.
- The worker of the other kinds runs as another user of its own. Its launches reach what that
  user reaches: its own files, each file of the host that every user may read, the host's
  loopback and the network.

The run starts each worker as its user, with that user's environment and none of the run's,
by `sudo -n -u <user> -H -- <contraagent> worker`. A sudoers rule lets the run's user start
that one command as that user with no password:

```
pipeline ALL=(ca-confined,ca-open) NOPASSWD: /opt/contraagent/bin/contraagent worker
```

sudo needs no other process on the host, grants the run's user nothing but that command, and
gives the worker a fresh environment of its user (`env_reset`). `ssh -a -x <user>@localhost`
starts a worker as well and keeps the run's environment out too, but it needs an SSH server on
the host and a key of the run's user that the worker's user accepts, which allows every
command unless its `authorized_keys` line limits it. The two workers' users differ, so that a
launch of the second cannot signal the first worker or write its files, as
[What keeps this host apart](#what-keeps-this-host-apart) explains:

::code{file="examples/workers/pipeline.toml" from="[workers.confined]" to="# No confinement"}

The secret stays with the run's user when nothing the run gives a worker holds it, and no
file of it is readable by another user:

- Keep the secret in a file of mode 0600 outside the working directory. A worker's copy holds
  the working directory and the files a launch names, and never a file outside them. No copy
  holds the config file or the runs directory that the run was started with, wherever they
  lie, as [What goes to the worker and what comes back](#what-goes-to-the-worker-and-what-comes-back)
  says. Keep them outside the working directory all the same: a copy leaves out those two
  alone, so another config file there, or a runs directory that another run used, is in each
  copy.
- Read it in a Python task, which runs in the run's own process, and return only what the flow
  needs, never the secret. A task's params, its call file and its prompt go to its worker.
- Start the run with `umask 077`, so that each file of the run is its user's alone: the outputs
  of the Python task among them. contraagent makes no file of a run readable by more users than
  the umask allows.
- A service on the host's loopback is open to the second worker's launches. A monitor
  (`contraagent monitor`) serves every run of its runs directory there with no login, so do not
  serve one on that host while such a launch runs: read the run there afterwards, or through a
  [hub](hub.md) on another host.

::code{file="examples/workers/flow.py" from="#: The seed:"}

`contraagent check --workers` names the user and the host of each worker: check that the two
users differ. It warns when a worker of kinds with no confinement runs on the run's own host as
the run's own user, as its launches can then read every file and variable the flow can:

```
✓ worker open runs as pipeline (uid 1000) on build-3; no kind it runs has a confinement, so each launch reaches what that user reaches
  warning: workers: worker open runs on this host as this run's own user, pipeline (uid 1000) on build-3, and no kind it runs has a confinement: each launch can read every file and variable the flow can; run the worker as a user of its own (contraagent docs workers, Kinds that cannot be confined, beside kinds that can)
```

## Times

`timeout_grace_s` is how long past a launch's `timeout_s` the run waits for the worker's end
(30 seconds); `kill_grace_s`, how long the run waits for the worker to stop a launch it
ended, past its `timeout_s` or by a cancel, before it cuts the connection (30); `start_timeout_s`, how
long the worker may take to answer once its command starts (120). A connection that was cut
is not used again: the next launch starts the worker's command again. The lease rests on
`kill_grace_s` covering the worker's own wait before it kills a group (10 seconds), and on
the clocks of the two hosts running at nearly the same rate. A worker's table takes no
`kill_grace_s` below 10.5 seconds: that wait, and two of the worker's looks at its clock,
which it takes every quarter of a second; the delay of the link comes on top.
