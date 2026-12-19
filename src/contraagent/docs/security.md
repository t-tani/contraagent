# Security model

This topic states what a task's coding agent can see and do, what contraagent
enforces and on which coding agent, what a run records, and who can read the
records. It also states the limits of each of these. The other topics describe each
part in full, and this one links to them.

## What a task's session receives

Each task runs in a new session of its coding agent. The session receives the task's
role, its plugin (skills, hooks, MCP servers, permissions), its call file (the
parameters and the output contract), the working directory, one credential and the
coding agent's built-in tools. The user's and the project's settings, instruction
files (`CLAUDE.md`, `AGENTS.md`), the user's skills, hooks and MCP servers, and the
sessions of other tasks are kept out. The table in
[What a task agent sees](plugins.md#what-a-task-agent-sees) lists what each coding
agent keeps out and keeps.

Claude Code runs with `--setting-sources ""` and `--strict-mcp-config`, and its
`CLAUDE.md` files and auto-memory are disabled. Codex runs with `--ignore-rules`, its
plugins are disabled, and it reads no `AGENTS.md`.

Four exceptions remain:

- opencode reads the user's `~/.config/opencode`. A light launch (a task with no
  tools) does not.
- Codex reads the user's `config.toml` when it runs on `ambient`, the host's own
  login. On any other credential it runs with an empty `CODEX_HOME`.
- On omp, contraagent verifies that a launch uses only its own credential for the
  providers `anthropic`, `openai-codex` and `litellm`. It does not verify other omp
  providers, so a task that requires traits is refused on them.
- agy has no switch for the project's or the user's own customizations. A launch on
  it reads the rules and the `.agents/` directory of the task's working directory and
  of each directory above it up to the repository's root (`AGENTS.md`, `GEMINI.md`,
  skills, hooks, MCP servers), and the user's own under `~/.gemini/`. A light launch
  reads none of them. agy also saves each conversation in the user's
  `~/.gemini/antigravity-cli/`, where contraagent removes it once the launch's
  session is no longer needed.

A pipeline can give a session more than its plugin holds:

- [MCP servers built for each task](plugins.md#mcp-servers-built-for-each-task):
  `Pipeline(mcp_servers=)` returns the servers of each task, which replace its
  plugin's. The coding agent starts them as it starts a plugin's, and they see what
  the function gives them from the task's params. contraagent writes them to a file in an owner-only
  temporary directory, not to the run directory, because a server's arguments or
  environment may hold a secret, and removes the file when the process ends: at its
  normal end, after an exception or Ctrl-C, and on SIGTERM. A process killed outright
  (SIGKILL) removes nothing.
- [Services](tasks.md#services-a-server-that-the-tasks-of-a-claim-share): a task
  that claims a service's name gets its address in `CONTRAAGENT_SERVICE_<NAME>`, and
  a task that claims no service gets no such variable. The pipeline's own process
  starts a service, with its rights, outside any sandbox of a coding agent.
  `services.jsonl` and the monitor show its address, so an address holds no secret.
- [Input roots](tasks.md#files-outside-the-working-directory-input-roots):
  `Pipeline(input_roots=)` and `--input-root` name directories outside the working
  directory, and every agent task's coding agent may read them, not only the files its
  call file names. Claude Code and agy get each one as `--add-dir`, which does not limit
  them to reading, and opencode as an allowed `external_directory`. Codex's sandbox reads
  every directory already and writes in none of them. So a root names only a directory
  that every task of the run may read.
- [Files a task changes](tasks.md#files-a-task-changes): a kind declared with
  `keep_failed_changes` leaves the files a failed attempt created in the working
  directory, and the next attempt, and any later task, sees them. Nothing marks them
  as the output of a failed attempt but the journal row's `changes.kept`.

## A refused task and its failover chain

A launch that a model's safeguards refuse ends with the stop `refused`. The task
then moves to the next hop of its kind's failover chain, and a hop can name another
coding agent, model and credential. The chain below runs the kind `audit` on Claude
Code, then on Codex CLI, then on opencode:

::code{file="examples/security/pipeline.toml" from="[tasks.audit]"}

In a run where the task `audit · upload` is refused on hop 1 and the task
`audit · auth` is not, the runner does this:

1. It launches `audit · upload` on hop 1 (Claude Code). The launch ends `refused`.
2. It launches `audit · upload` on hop 2 (Codex CLI), with the same call file. It
   does not launch the task on hop 1 again.
3. The output file passes its checks, and the journal row of the attempt lists hops
   1 and 2.
4. It launches `audit · auth` on hop 1, because a refusal moves only the refused
   task. The output passes, and the row lists hop 1.

These rules hold for every refusal:

- contraagent reads the refusal from the coding agent's output. The attempt's reason
  holds the provider's text, for example `safeguard refusal on hop 1/3
  claude/claude-opus-5-5@anthropic-key (<the provider's text>); failing over to hop
  2/3 codex/gpt-6.1-sol@openai-key; ran on hop 2/3 codex/gpt-6.1-sol@openai-key`.
- The hops follow the order of the `[[tasks.<kind>.fallbacks]]` blocks. A kind's own
  blocks replace `[[defaults.fallbacks]]`.
- A rate limit (a 429) is different: it moves every task of the kind until the first
  hop answers again ([Failover](routing.md#failover)).
- When every hop refuses, the task fails with the stop `refused`. It is not retried,
  and a task that needs its output does not start.
- The journal row lists each hop with its coding agent, model, credential and stop.
  The monitor shows it as a model switch.
- Before the first launch, contraagent checks every hop as it checks the first one.

## Credentials

[Credentials](routing.md#credentials) gives each type and what each coding agent
accepts. The facts that concern security:

- A secret in the config is a reference, `env:NAME` or `file:PATH`. contraagent
  refuses an inline value. It reads the value in the launching process and writes
  it nowhere.
- The journal records a credential's name, never its value.
- A launch on any credential but `ambient` starts without the host's credential
  variables (`ANTHROPIC_API_KEY`, any `*_API_KEY`, `*_AUTH_TOKEN`, ...), then gets
  the one credential that its hop names. A tool that needs a key of its own gets it
  through `Pipeline(env=...)`.
- A launch on `ambient` keeps the host's environment as it is.
- A task call may name the credential of that one task
  ([A task call's credential](routing.md#a-task-calls-credential)). It runs as that
  credential on every hop of its kind, so a refusal or a 429 never moves it to
  another identity. A credential that lacks a trait the task `requires` is refused
  before the task launches, as for a kind's own. `plan.jsonl` records the call's
  credential, and the journal the one each launch ran as.
- A launch whose coding agent reports a credential source that does not match its
  credential ends with the stop `credential_mismatch`. It does not move to another
  hop.
- A gateway's `headers` are plain config values, not secrets. On Codex, a gateway's
  `base_url` and `headers` are arguments of the command line (`-c
  model_providers...`), so `launches.jsonl` records them. Its token is in the
  environment, not on the command line.

## What each coding agent enforces

The coding agents' CLIs do not enforce the same things. The table in
[What each one does](agents.md#what-each-one-does) has a row for each:

- `disallowed_tools`: Claude Code, opencode, omp and agy deny tools and some patterns, pi
  whole tools only; Codex cannot, so a route on it is refused before anything launches,
  as is a route whose agent cannot deny a pattern the task names.
- On omp, `disallowed_tools` is enforced by an extension of contraagent's own inside
  the agent's process, which sees each tool call before it runs. omp has no
  permission checks of its own (`--approval-mode yolo`), so the extension is the only
  thing that denies a call. As on Claude Code, a pattern does not hold what another
  tool does: a `Read(secrets/**)` pattern does not stop `bash` from printing the file.
  Deny the whole tool (`Bash`) when that matters.
- `max_budget_usd`: Codex and agy report no cost, so the cap does not hold there.
- `max_spend_usd`: a kind with one is refused before anything launches on a hop of
  Codex or agy, which report no cost.
- `max_run_spend_usd`: in a run with one, a hop of Codex or agy is refused for every kind
  before anything launches.
- `context_budget`: only Claude Code, opencode and agy launches are stopped by it.

`timeout_s` and `max_turns` bound every kind: 600 seconds and 50 turns a launch when no task
table gives them. `max_budget_usd`, `max_spend_usd`, `stall_s` and `context_budget` apply
only when the config or the task sets them, and `max_run_spend_usd` only when the run table
sets it.

## Processes and files

- Each launch runs in a process group of its own (on Windows, also in a Job Object).
  A launch ends only once no process of its group is alive: contraagent stops what
  the agent left running when the agent exits, and ends the group when the pipeline
  ends or is interrupted (SIGTERM, Ctrl-C).
- On Linux each launch also runs under a subreaper of its own, so a process that
  leaves the group (a session of its own, as a daemon starts) stays below the
  subreaper and is stopped with the launch. macOS has no subreaper: there such a
  process outlives its launch, a limit of local runs. A worker that confines a
  launch holds it in a PID namespace of its own. A helper that must outlive the
  launch is a [service](tasks.md#a-helper-that-outlives-each-launch-restarted-on-request),
  which the run starts in its own process and stops as the run ends.
- When the pipeline's process is killed outright (SIGKILL, the out-of-memory
  killer), a watchdog process stops the agent groups that are still running; on
  Windows the OS ends each launch's job. The watchdog compares the start time of
  each group's first process with the one it recorded, so it does not signal an
  unrelated process that the OS later gave the same process id. On Linux a
  launch's subreaper starts the agent only once the watchdog knows its group. On
  macOS and Windows the agent starts a moment before the watchdog or the job holds
  it, and a kill in that moment leaves the agent running. A resume of the run
  stops the groups that the run's in-flight markers name, and waits until none is
  alive, before it starts a task.
- Codex runs in its `workspace-write` sandbox (the OS's own: bubblewrap on Linux,
  Seatbelt on macOS, Codex's Windows sandbox), with the network on, and with a
  temporary directory of its own for each launch. Claude Code takes its permissions
  from the plugin's `settings.json`, and opencode from the role's `tools:`. omp
  (`--approval-mode yolo`) and pi run with no permission checks. agy runs in its
  `auto` mode, which the launch sets for itself: it edits files without asking, and not
  only in its workspace, and runs each command in its terminal sandbox. The launch gives
  that sandbox the network (an allow rule for every domain), as Codex's has it, so a
  command there can send what it reads to another host, and agy does not review it. A
  kind whose `disallowed_tools` name `WebFetch` runs with no network in the sandbox.
  agy itself reviews a command that asks to leave the sandbox. A command its
  review does not let through needs an approval nobody can give, so agy ends the
  launch there (`denied`).
- Scratch directories are under `<temp dir>/contraagent-<uid>/` (`<temp dir>` is
  `$TMPDIR`, else `/tmp`), and only their owner can use them. contraagent refuses a
  symbolic link or another user's directory there. On Windows they are under
  `%TEMP%\contraagent\`, in the user's own temporary directory.
- pi's agent directory and Codex's `CODEX_HOME` are under `~/.cache/contraagent/`
  ([Directories outside the run](agents.md#directories-outside-the-run)).

## What a task's coding agent can reach

A task's coding agent runs as the user who runs the pipeline, on the same host. Its tools
reach what that user reaches: the pipeline's process and its watchdog, and the run
directory with its journal, its call files and the output files of every task.
contraagent does not keep the agent from them. Only each coding agent's own limits apply,
as [What each coding agent enforces](#what-each-coding-agent-enforces) lists them. The run
directory is `runs/<run_id>/` under the directory the pipeline starts in, unless
`runs_dir` names another, and an agent that may write in its working directory may write
there when the run directory is under it.

A run's records rest on the agents leaving them as the pipeline wrote them. A resume
skips a task by its journal row and by the output file it reads, and it reads a row or a
file that an agent wrote as the pipeline's own. An agent that stops the pipeline's
process and the watchdog leaves its own processes running, and on macOS a process that
leaves its process group is not stopped with the group.

To keep a task's coding agent apart from this host, run its kind on a
[worker](workers.md#what-keeps-this-host-apart), on another host or in a container.

## What a confinement promises

A kind's [confinement](workers.md#confine-a-kind) narrows what its coding agent reaches on
its worker. The promises hold for the agent and for every process it starts: a subagent, a
shell command, a stdio MCP server, a hook and contraagent's own stop hook.

- A file of the working directory that the confinement does not show is not sent to the
  worker, and never leaves this host.
- Of the worker's host, a launch sees the system directories, the coding agent's install,
  the worker's `read`, the paths its kind's `read` and `mount` name, which the worker offers,
  the coding agent's [add-ons](workers.md#a-coding-agents-add-ons) when its kind asks for them,
  and its own copy and state directory. It writes none of them but its copy's `write`
  directories, its output and its state directory. It sees no home directory, no
  credential file, no file its coding agent keeps a secret in (its login, settings or
  config), and no variable of the worker's but its route's credential. It sees no
  other launch's copy and nothing of the worker: its records, its processes and its
  connection.
- A path of the host that its kind hides (`hide`) does not exist for a launch: the mounts show
  nothing of it, and the Landlock rules alone let the launch read no file in it. Its names are
  kept from a listing by the mounts: a Landlock rule that lets the launch list a directory above
  it lets the launch list beneath it, and only bubblewrap's directories keep a hidden name out.
  A value of the task call never decides whether a hidden path is shown. A path that names
  `{unit}`, `{key}` or `{kind}` lies under the part before its first field for every task call,
  and passes through no symbolic link below what the worker offers, so a link in one task's
  directory cannot lead to another's. No path a value fills in names a git directory, and the
  run sends no file of one to a worker.
- A file shown read-only stays as the run sent it. The worker compares each one at its path
  after the launch. A launch that changed the content of one fails, and the worker confines
  no other. A launch that moved or removed one, by renaming a directory above it, broke
  only its own copy: it fails, and the worker goes on confining.
- The worker reads and writes what a launch wrote (its state directory, its `write`
  directories and its output) through no symbolic link the launch left there, opens no FIFO
  or device there, and reads at most a bounded size. This holds for the output it returns,
  the walk that finds the launch's changes (which enters no link and no mount), the coding
  agent's own files there, and the copy that a later round of the same session reuses: the
  files the run sends it and the directories a plan mounts writable. A launch that left a
  link where the worker reads or writes fails, and no file of the worker changes.
- A launch on a login gets a copy of the login's file. The worker writes the copy back over
  its own login only when the copy is a login of the same account, newer than the worker's,
  as a refresh makes it. It keeps its own login, byte for byte, in any other case, and the
  launch's record says why.
- A launch's record says that its confinement held only when its coding agent started under
  the plan, each of its processes got past the plan's start, and each read-only file is as
  the run sent it.
- A launch connects only through its egress, and only to the names that the confinement,
  the worker and its route list, at port 443 for HTTPS and 80 for HTTP unless an entry
  names its port (`name:port`). It never reaches an address that is not global, whatever
  name leads there: an address of the worker's host, a private, shared, loopback,
  link-local, unique-local, multicast or reserved one (a cloud's metadata among them), nor
  an IPv6 address that carries one of these IPv4 addresses (IPv4-mapped, NAT64). The
  IPv4-compatible, 6to4, Teredo and local NAT64 forms are refused whole.
- A change comes back only under the kind's `changes` patterns, inside a `write` directory,
  and never into a git directory, at any depth, whose hooks and config would later run
  outside the confinement on this host. A git directory is `.git` in every form some host
  reads as `.git`, by git's own rules for NTFS and HFS+: any case, dots and spaces at its
  end, the short name `GIT~1`, and the code points HFS+ leaves out. Such a change fails the
  hop, and nothing of the attempt is written back.

The proofs of `lean/README.md` state these promises over the plan a worker runs. They rest on
the kernel, bubblewrap and the egress doing what they are given, which each worker's canary
and the tests check, and on the worker's install being as it was installed: a container
started for the run, or an SSH user that never ran an unconfined coding agent and cannot
write the install. A launch runs as the worker's user, so the worker runs as a user other
than root: a worker that runs as root does not confine.

A confinement does not promise the rest:

- What a launch can read, it can send to its model's provider and to any name the
  confinement lists. Only what it does not see stays secret.
- The credential a launch uses can be read inside the launch, a copy of a login among them.
  Use a key that can be revoked, or a gateway with a short-lived token.
- The worker judges a copy of a login by the account its file names, and does not ask the
  provider. A refresh inside a launch whose copy the worker does not write back can leave the
  worker's login signed out; sign in on the worker again.
- A fault of the kernel breaks every namespace. For a stronger boundary, run the worker in a
  virtual machine; the confinement still applies inside it.
- A launch may use all the processor time, memory and disk of the worker's host.
- What it writes in its `write` directories and its output is the contract's and the
  write-back's to check, not the confinement's.
- What goes through a listed name is beyond the egress: data sent through DNS or by domain
  fronting, an API call such as a push, and what a remote MCP server or a provider's own
  agent does.
- A run's own host gets nothing from a confinement: a confined kind never runs there.
- A launch sees the names of the directories above each path it is shown, and can list such a
  directory up to the path of the worker's `read` or `offer` that holds the path: the listing
  names only what lies on the way to what it is shown.
- The worker compares each path a launch is shown, and each directory above it, with the hidden
  paths themselves by device and inode, and shows no file with another name and no mount's root
  in a directory it walks; an alias the host made of something in a hidden path outside every
  directory the worker walks (a bind mount, or a hard link, at a path `read` names or in a
  directory shown whole) shows its content again.
- A value of the task call keeps a path in its place, not its owner: when a template keeps the
  work of different owners apart, the units come from the pipeline's own records, never from
  what an agent wrote.
- A worker checks the paths it shows against the files every worker keeps under its own cache
  directory, and does not know where a worker with another cache directory keeps its files. In `/proc/self/mountinfo`, it sees the
  device and the directory of the worker's file system that each of its mounts comes from.
- A socket under a path a launch is shown lets the launch connect to the process outside
  that listens there. The worker refuses a launch when it finds a socket under a path of the
  host the kind shows or under the worker's `read`, but a socket made there while the launch
  runs is reachable. Show only paths whose content does not change while launches run.

## What a run records

| What | Where it is enforced or recorded |
|---|---|
| Tools a kind may not use | `disallowed_tools` in the config. A route whose coding agent cannot deny the tools is refused before anything launches. |
| Limits of a launch | `timeout_s` and `max_turns` for every kind; `max_budget_usd`, `stall_s` and `context_budget` when they are set. |
| The processes of a launch | A process group of its own, and the watchdog after a SIGKILL; on Windows a Job Object the OS ends with the pipeline. |
| Codex's sandbox | `workspace-write`, with the network on; `danger-full-access` in a confined launch, which the confinement holds instead. |
| Scratch directories | `<temp dir>/contraagent-<uid>/`, owner-only. |
| Each attempt | `journal.jsonl`: the coding agent, model, credential name, hops, tokens, cost, web searches, and the changed files among those the task declares with `changes=`. |
| Each service | `services.jsonl`: each start, with the task that started it and its address, and each stop. |
| Each launch | `launches.jsonl`: the command line, with the prompt cut to 200 characters, and the refused tool calls. |
| A confined launch | `launches.jsonl` `confinement`: a digest of what its worker enforced, whether it held, and the requests its egress refused; `journal.jsonl` `Hop.confinement`: the counts and the first refused requests. |
| Each worker | `workers.jsonl`: its hello on each connection, with its host's kernel, bubblewrap, Landlock ABI and settings of user namespaces, and each item of its canary. |
| What each agent was given, and what it did | The run directory: the call file of each task (`calls/`) and the transcript of each task (`streams/`). |

The journal and the transcripts hold what each coding agent reports in its own
output. The monitor adds a live process tree from the OS. Neither is a kernel-level
capture of every file or network access.
[Compatibility](compatibility.md) lists every file of a run directory.

## Who can read the records

- The [monitor](monitor.md) answers GET requests only and binds to `127.0.0.1` by
  default. It answers only local host names and the names given with
  `--allow-host`.
- The monitor has no login of its own. Behind a
  [reverse proxy](monitor.md#behind-a-reverse-proxy) (`--base-path`), it answers
  everyone the proxy passes, so the proxy checks who may read it, or it serves a hub
  with a read token. The `Host` check still applies: a proxy that passes the
  browser's host name needs that name given with `--allow-host`, and `*` turns the
  check off.
- `contraagent monitor export` never includes transcripts or processes. By default
  it redacts paths and the host's name
  ([Without a server: an export](monitor.md#without-a-server-an-export)).
- A [hub](hub.md) requires `--ingest-token-file`. A token in it is bound to one host
  (`<host_id> <token>`) or good for any host (a line with the token alone). A token
  bound to one host cannot send the runs of another host.
- The hub's monitor requires the read token when the hub has one
  (`--read-token-file`). With no read token, the monitor is open to anyone who
  reaches the port, and a hub bound to an address other than loopback logs a
  warning. Under a base path, its `/login` sets the cookie for that path only.
- The hub reads its tokens from files and compares them in constant time.
  [Operating a hub](hub-operations.md#tokens) shows how to add and rotate them.
