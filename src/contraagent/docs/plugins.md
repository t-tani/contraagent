# Plugins

The prompt carries no task knowledge. The runner writes the task's data to a
**call file** (its params, the JSON Schema of its params model with each field's
description, the output path, format and JSON Schema, where to import the model
from, the command validators, for a kind that emits rows while it runs, the
JSON Schema of a row, and, for a kind that asks flow code questions, those of a question
and of its answer), and the prompt only says
"carry out this call". What to do is the plugin's; what to do it *with* is the
call file's. A plugin can be tried on its own with a call file written by hand.

```
agent_task (interface) ──► call file ──► coding agent + plugin (implementation)
                                             │  stop hook: checks the output in-session
                                             ▼
                          runner: checks the output again, resumes the session if it fails
```

## Layout

A plugin is a directory Claude Code and omp load natively (`--plugin-dir`);
opencode gets its parts as config (its role as `instructions`, its skills as
`skills.paths`, its `.mcp.json` as `mcp`, its rendered hooks as a `plugin`); pi
gets its skills by `--skill`, its rendered hooks as an extension (`-e pi/index.ts`)
and its `.mcp.json` through an extension of contraagent's own; Codex, which
loads no plugin directory, its role's file, its skills, its `.mcp.json` and its
rendered hooks as config (below); and agy, which finds its customizations in the
`.agents/` directory of a folder of its workspace, a copy of its skills, its rendered
hooks and its `.mcp.json` in a directory of the launch's own. [Coding agents](agents.md) has the same in one
table. The docstring of `contraagent.plugins.Plugin` lists its parts. The demo's:

```
examples/demo/plugins/docs/
  .claude-plugin/plugin.json
  agents/                  one role per kind of work: its procedure
    summarizer.md
    reviewer.md
    reviser.md
    writer.md
  skills/write-output/SKILL.md
  hooks.toml               hooks, declared once for every coding agent
  hooks/hooks.json         rendered for Claude Code
  codex/hooks.json         rendered for Codex
  settings.json            permissions
```

## Roles

A role is a named agent definition. Claude Code gets `--agent <role>`; omp and
pi, which have no named-agent flag, get the role's file attached to the prompt,
and Codex and agy get it in their prompt (an agent of agy's own has only the tools
its file lists); opencode gets it added to its own system prompt
(`instructions`: opencode's free models refuse a session whose system prompt is
replaced). The plugin's `settings.json` (what the agent may do) is Claude Code's;
omp runs with `--approval-mode yolo`, pi asks no permission, Codex runs in its
`workspace-write` sandbox, and agy runs in its `auto` mode (commands in its terminal
sandbox), so there a role is held to its procedure, not to permissions. opencode allows the tools the role's `tools:` lists and denies the
others. A role reads its
call file, does the work, writes the output as the call describes, and stops:

::code{file="examples/demo/plugins/docs/agents/summarizer.md"}

## Skills several tasks share

A task's own plugin holds its role, and so its permissions, tools and hooks. A
skill that tasks with different roles share goes in a skill plugin of its own:
a plugin with `skills/` and nothing else that acts (no `agents/`, `commands/`,
`settings.json`, `.mcp.json` or hooks). Each task names it in `skills_from`:

::code{file="examples/skills/tasks.py" from="summarize = agent_task(" to="def notes("}

The coding agent loads the task's plugin first, then each skill plugin
(`--plugin-dir`, in that order); the role, `settings.json` and `.mcp.json` come
from the task's plugin alone. Claude Code names a skill `<plugin name>:<skill>`
(`house-style:house-style`). A skill plugin that holds anything else is refused
where the task is declared, since it would act on every task that loads it.
`plugin lint` checks a skill plugin's skills only, and `contraagent check` lints
every plugin a task loads. A skill plugin declares no hooks, so `plugin render`
writes nothing in it; files an earlier render left there (`package.json`,
`hooks/`, `agy/`, `codex/`, `omp/`, `opencode/`, `pi/`) are named as such by `plugin lint`. The skills' text is part of each task's fingerprint,
as its role file is: a resume runs a task again after its skills changed.

## An implementation per unit

When one step needs different tools for different units (a Python module and a
Go package, or units on hosts with different local tools installed), one
declaration names each implementation, a plugin directory by name. Every other
argument is shared, and the flow chooses the implementation from a fact about
the unit:

::code{file="examples/implementations/flow.py" from="review = agent_task(" to="return {unit: len(result.findings)"}

Each implementation is a kind of its own, `<kind>-<name>` (`review-python`,
`review-go`); `review` is their base kind. `review["go"]` is the declaration of
`review-go`, `review.kinds` lists the kinds, and `review` iterates over the names
as a dict does. Each kind keeps what is its own:

- its definition: its role, skills, permissions and `.mcp.json` (each plugin starts
  its own MCP servers; a session never loads the other's), and its fingerprint,
  so a resume runs again only the tasks of the kind whose role or skills changed;
- its routing: the base kind's `[tasks.review]` table is every implementation's,
  and a `[tasks.review-go]` table changes one implementation's coding agent, model,
  budget or credential key by key; its `fallbacks` replace the base kind's chain;
- in the monitor, its row in Definitions and its numbers in the trends. Its tasks
  are drawn in the base kind's group (one column of the plan, and one line of the
  trends' cost), unless `Monitor(groups=)` (`--groups`) puts the kind in a group.

::code{file="examples/reference/pipeline.toml" from="# A base kind's table" to="timeout_s = 900"}

Every implementation kind is a reachable kind, so `contraagent check` routes and
lints each before the first launch, even before the flow creates a task of it.

## What a task agent sees

A task agent's instructions come from its plugin and its call file. Every coding
agent would also take on what it finds in the task's working directory and the
user's home; every launch keeps that out where the coding agent has a switch for it
(agy has one in a light launch only), and keeps what the agent itself can do:

| | kept out | kept |
|---|---|---|
| Claude Code | the user's, the project's and local settings files (their hooks, skills, commands, agents, plugins, permissions), CLAUDE.md files, auto-memory, skills synced from the account | its built-in tools, skills, subagents and plugins; the task's plugin (roles, skills, hooks, `settings.json`, `.mcp.json`) and the skills of its `skills_from` |
| omp | AGENTS.md, CLAUDE.md, `.omp/`, `.claude/` and other tools' context files, skills, rules, hooks, extensions (`extensions` of `~/.omp/agent` and of `.omp/`), tools and MCP servers; the user's installed Claude Code plugins | its built-in tools and subagents; the extensions of the omp plugins installed for the user (`omp plugin install`, `omp plugin link`); the task's plugin and the skills of its `skills_from`; in a confined launch whose kind asks for [add-ons](workers.md#a-coding-agents-add-ons), the extensions and skills of `~/.omp/agent` |
| opencode | the project's AGENTS.md, `opencode.json` and `.opencode/`; the user's `~/.claude/` (CLAUDE.md, skills) and `~/.agents/` skills; the user's opencode database (a session is kept in memory, or in its own directory when it may be resumed) | its built-in tools, skills and agents; the user's own opencode config (`~/.config/opencode`); the task's plugin and the skills of its `skills_from` |
| pi | AGENTS.md, CLAUDE.md, `.pi/` and `.agents/` files; the user's pi settings, `SYSTEM.md`, extensions, skills, prompt templates and MCP servers | its built-in tools; the user's pi logins and custom providers (`ambient`, `subscription`); the task's plugin (skills, hooks, `.mcp.json`) and the skills of its `skills_from` |
| Codex | AGENTS.md, the project's skills (`.agents/skills`, `.codex/skills`), the user's skills (`~/.agents/skills`), plugins, the user's and the project's hooks, and execpolicy rules; with any credential but `ambient`, the user's `config.toml` | its built-in tools and skills; the task's role, skills, hooks and `.mcp.json`, and the skills of its `skills_from` |
| agy | in a light launch, every rule, skill, hook and MCP server of the project and of the user. In another launch, none of them: agy reads the rules and the `.agents/` directory of the task's working directory and of each directory above it up to the repository's root (`AGENTS.md`, `GEMINI.md`), and the user's own under `~/.gemini/`, and has no switch for them | its built-in tools and skills; the task's skills, hooks and `.mcp.json`, and the skills of its `skills_from` |

A launch also leaves out the variables that tie it to a Claude Code session the
pipeline was started from. A skill, a hook, a permission or an MCP server a task
needs belongs in its plugin. omp's part is a config overlay of contraagent's own;
opencode's, the variables each launch sets. pi runs with an agent
directory of contraagent's own (`PI_CODING_AGENT_DIR`, under
`~/.cache/contraagent/pi/`) that links the user's logins and holds nothing else of
theirs, and with its discovery turned off by flag. The docstrings of
`contraagent.backends.OmpBackend`, `OpencodeBackend` and `PiBackend` give each in full.
Codex finds skills only in fixed places, so it runs with a `HOME` of its own whose
`.agents/skills` links to each skill of the task's plugin, then of its
`skills_from` (a name already taken is not linked again); the commands it runs see
the real `HOME`. It names a skill `<plugin name>:<skill>`, as Claude Code does.
agy gets a copy of each skill, the task's plugin's first, then those of its
`skills_from` (a name already taken is not copied again), under the skill's own name.
A project whose `AGENTS.md` or `GEMINI.md` must not reach a task runs that task on
another coding agent, or in a working directory outside the repository
(`.options(cwd=)`).

A task declared with no tools (`agent_task(tools=())`, a light launch) keeps less
still: no tool, no plugin, and its role's text in place of the coding agent's own
system prompt (see "A judgement in one turn" in [contracts](contracts.md)).

## Tools a task may use

A task gets a tool through its plugin, and each coding agent reads a different
part of it:

| | how a task gets a tool | web search |
|---|---|---|
| Claude Code | the role's `tools:` frontmatter lists it, and the plugin's `settings.json` allows it; a call nothing allows is denied (the launch's `denied` in `launches.jsonl`) | `WebSearch` and `WebFetch` in `tools:`, and `"allow": ["WebSearch", "WebFetch(domain:docs.python.org)"]` with both left out of `deny` |
| omp | every built-in tool is on; it runs `--approval-mode yolo` and reads neither `tools:` nor `settings.json` | the built-in `web_search` (`web_search.enabled`, on by default), with the search provider configured in omp; a page is read with `read` and its URL (`fetch.enabled`) |
| opencode | the role's `tools:` lists it (Claude Code's names, as opencode's permissions); with no `tools:`, every built-in tool is on. It runs `--auto` and does not read `settings.json` | `websearch` (opencode's own search, where opencode offers it) and `webfetch` |
| pi | its default tools are on (`read`, `bash`, `edit`, `write`), and the tools of the plugin's MCP servers; it asks no permission and reads neither `tools:` nor `settings.json` | none built in: a plugin's MCP server or a script the task runs |
| Codex | every built-in tool is on; it runs in its `workspace-write` sandbox (network on), which may write in the task's working directory, in the run's `out/` when that is outside it, and in a temporary directory of its own (its `TMPDIR`, under `<temp dir>/contraagent-<uid>/`, removed when the launch ends) but not in `/tmp` itself, and reads neither `tools:` nor `settings.json` | the built-in `web_search`, which also opens a page by its URL |
| agy | every built-in tool is on, and the tools of the plugin's MCP servers; it runs in its `auto` mode, in which it edits files and runs each command in its terminal sandbox, with the network unless the task denies `WebFetch`; agy reviews a command that asks to leave the sandbox, and ends the launch (`denied`) at one it does not let through. It reads neither `tools:` nor `settings.json`. Its workspace is the task's working directory, the run's `out/` and the input roots | the built-in `search_web`; a page is read with `read_url_content` or a shell command |

`contraagent plugin new` denies `WebFetch` and `WebSearch` so that a Claude
Code task stays on its inputs; a task that searches removes them from `deny`.
The queries a launch made are in its journal row (`web_queries`), for every
coding agent.

## MCP servers built for each task

A plugin's `.mcp.json` gives every task of its kind the same MCP servers. A server
that needs something of the task, such as the folder it serves or a unit's own
address, is built by a function the pipeline is given: `Pipeline(mcp_servers=)`.
The function takes the task, its params as its call file holds them, and its
plugin's servers by name, and returns the servers the coding agent gets, which
replace the plugin's. To add a server, return the plugin's servers with it; to
keep the plugin's as they are, return None; to give none, return `{}`. The
docstring of `contraagent.config.McpServers` states the form of a server.

::code{file="examples/mcp/flow.py" from="research = agent_task(" to="def research_all("}

The function is called before each launch of a task, but not for a light launch,
which loads no MCP server. Every coding agent takes the servers it returns as it
takes a plugin's `.mcp.json` ([Coding agents](agents.md)), and the user's and the
project's MCP servers stay out as before (the table above). What it returns is
written to a file in an owner-only temporary directory, not in the run directory,
since a server's arguments or environment may hold a secret; the file is removed
when the process ends. A function that raises, or returns something that is not a
table of servers each with a `command` or a `url`, ends the launch as
`launch_failed`. `Pipeline.check` calls it for each task the flow creates before its
first wait and reports the same.

On Claude Code and opencode, a role that names its tools (`tools:`) has those tools
alone, so it also names the servers whose tools the agent calls: a server's name
(`mcp__index`) for every tool of the server, or the name of one tool
(`mcp__index__search`). Claude Code also asks before it calls an MCP tool that the
plugin's `settings.json` does not allow, and nobody can answer it in a launch, so
`settings.json` allows the same names. The example's role and its `settings.json` name
both servers:

::code{file="examples/mcp/plugins/research/agents/worker.md" to="You look into"}

::code{file="examples/mcp/plugins/research/settings.json"}

A function is not an argument of the command line, so a pipeline with one is checked
and run from a program, `Pipeline(config, mcp_servers=...).check(...)` and `.run(...)`
(`examples/runner/run.py` is such a program); `contraagent check` and
`contraagent run` build no MCP servers of the task's own.

## Hooks

Hooks are declared once, agent-neutrally, and rendered into each coding agent's
own hook system, so they run inside the agent:

::code{file="examples/demo/plugins/docs/hooks.toml"}

| event | claude | codex | omp, pi | opencode | agy |
|---|---|---|---|---|---|
| `pre_tool` | `PreToolUse`; exit 2 blocks | `PreToolUse`; exit 2 blocks | `tool_call` event, returns `{block, reason}` | `tool.execute.before`; exit 2 blocks, the reason is the error the agent sees | `PreToolUse`; exit 2 denies the call, the reason is the error the agent sees |
| `post_tool` | `PostToolUse`; exit 2 sends the script's words to the agent | `PostToolUse`; exit 2 sends the script's words to the agent | `tool_result` event; exit 2 adds the script's words to the result the agent sees | `tool.execute.after`; exit 2 adds the script's words to the tool's output | `PostToolUse`; exit 2 sends the script's words to the agent before its next response |
| `stop` | the agent checks its own file and carries on in the same launch | `Stop`; as on Claude Code | omp: the `session_stop` event runs the stop hooks of `omp/hooks.json`, and one that exits 2 continues the session, as on Claude Code; pi: none, `pi -p` cannot continue a session from it, and the runner's check resumes the session instead | none, as on pi: `opencode run` ends once the session is idle | `Stop`; as on Claude Code |

On every agent, a `post_tool` script that exits 2 has the agent fix what it says
in the same session, and on Claude Code, Codex, omp and agy a `stop` hook that exits 2
does the same (checked live on each).

Each objection of a `stop` hook sends the agent back to work, so a `stop` script of
the plugin's own must let the agent stop at some point, as `run = "validate"` does. It
exits 0 when the JSON it reads holds `stop_hook_active` true: the agent sends it on a
stop after a stop hook objected, and a script that objects again keeps the agent
working until `max_turns`. It also exits 0 when `CONTRAAGENT_CORRECTIONS_LEFT` is `0`:
each objection is a correction, the runner sets this variable to the corrections left
to the round, and at 0 the task's `max_corrections` are spent
([contracts](contracts.md#checked-twice-by-the-same-rules)).

Codex reads hooks in Claude Code's format, from each layer of its config. The Codex
backend passes `codex/hooks.json` as the launch's config (`-c hooks=...`), with
each `${CLAUDE_PLUGIN_ROOT}` replaced by the plugin's directory; nothing is
written into a `CODEX_HOME`. Codex runs a hook an administrator does not manage
only when the config trusts it: `hooks.state."<key>".trusted_hash` set to the
hook's hash. The launch's config trusts each of the plugin's hooks by its hash and
turns off each hook the user's `config.toml` trusts (`enabled = false`), so the
user's and the project's own hooks do not run; with any credential but `ambient`
the user's `config.toml` is not read at all. Hooks an administrator manages
(`requirements.toml`, MDM) run as Codex decides. A launch with no hook runs with
Codex's hooks turned off. How the key and the hash are made is in the docstring
of `contraagent.backends.CodexBackend`.

agy reads its hooks from a `hooks.json` in the `.agents/` directory of a folder of
its workspace, in a format of its own: a hook answers with JSON on stdout, and agy
fails a tool call whose hook exits with another status than 0. The agy backend
writes such a file into the launch's own directory, where each handler runs
`contraagent plugin hook --agent agy --root <plugin>`. That command runs the hooks
`agy/hooks.json` declares for the event agy reports, each with the JSON Claude Code
sends, and turns an exit status of 2 into agy's answer. The user's and the project's
own hooks run beside the plugin's: agy has no switch for them.

Hook scripts read the JSON Claude Code sends hooks; the omp and pi extensions
(`omp/index.ts`, `pi/index.ts`, both declared in `package.json`) and the opencode
plugin (`opencode/index.js`) build the same
payload, so one script serves every agent. Codex sends its hooks the same JSON with its
own tool names, so a Codex hook with a script runs it through
`contraagent plugin hook --agent codex`, which builds Claude Code's tool calls; agy's
hooks run through `contraagent plugin hook --agent agy`, which does the same. A
script runs under bash on every OS; on Windows under the bash of Git for Windows
([Operating systems](guide.md#operating-systems)), so commit it with LF line ends
(`*.sh text eol=lf` in `.gitattributes`). The tool input comes in Claude Code's names
whatever the agent calls its arguments:

| Claude Code | omp | pi | opencode | Codex | agy |
|---|---|---|---|---|---|
| `file_path` (Read, Write, Edit) | `path`; for an edit of one `input` text, each file the text names; for a `patch` edit, the path it moves the file to | `path` | `filePath`; for Write and Edit, each file of an `apply_patch` | for Write and Edit, each file of an `apply_patch` | `Path` |
| `old_string`, `new_string` (Edit) | `old_string`, `new_string`; of an edit's text or a `patch` edit's `edits`, the lines of the file's change, when it is one | `edits: [{oldText, newText}]`, when it holds one edit | `oldString`, `newString`; of an `apply_patch`, as on Codex | the lines of the file's change, when it is one hunk | `Target`, `Replacement` |
| `replace_all` (Edit) | `replace_all`; of an edit's text, `@@:repn` | none | `replaceAll` | none | none |
| `content` (Write) | the same; of an edit's text, the lines of a file an `apply_patch` adds; of a `patch` edit, the text of the file it creates | the same | the same; of an `apply_patch`, as on Codex | the lines of a file the patch adds | `Content` |
| `command` (Bash) | the same | the same | the same | the same | `CommandLine` |
| `pattern`, `path` (Grep, Glob) | the same | the same | the same | none: no such tool | agy's own argument names |

An `apply_patch` reaches a script once per file: as `Write` for a file it adds, as
`Edit` for a file it updates (`file_path` is the new path of a file it moves). A file
it deletes reaches no script, as Claude Code has no tool that deletes a file. Codex
writes and edits files with `apply_patch` alone. opencode gives it to some models,
GPT's among them, in place of its `write` and `edit`, so a `write` or `edit` hook runs
on it there too. Codex has no tool that reads or searches: it does both with shell
commands, which a `bash` hook sees. A `read`, `grep` or `glob` hook does not run on
Codex, and `plugin render` says so.

omp's `edit` takes what its edit mode asks for, a setting of omp's own (`edit.mode`,
`sloppy` unless it is set), checked here against omp 19.6's definition of each mode.
In the `replace` mode it names its file in `path`, with `old_string` and `new_string`.
In the `patch` mode it names its file in `path` too, and its `edits` say, in order,
what is done to that file: `op: "create"` writes the file's whole text,
`op: "delete"` deletes the file, and any other entry updates it with the hunks of its
`diff`, moving it to its `rename` when it has one. Such an edit reaches a script once:
as `Write` for a file it creates, with `content` when it does nothing else to the
file; as `Edit` for a file it updates, at the path it moves the file to, with
`old_string` and `new_string` when the change is one hunk; and not at all for a file
it deletes. In the other modes its arguments are one `input` text, which reaches a
script once for each file the text names:

- `sloppy`: an `Edit` for each `@@:open PATH`. When the file's change is one `@@:find`
  and its action, `old_string` holds the lines found and `new_string` the lines that
  take their place: those of `@@:rep`, or of `@@:repn`, which sets `replace_all` too;
  with `@@:before` or `@@:after`, the new lines and the lines found together.
- `apply_patch`: Codex's patch, as above.
- `hashline`: an `Edit` for each `[PATH#TAG]`, with the path its `MV` line moves the
  file to; a file that `REM` removes reaches no script.
- `magic`: an `Edit` for each `# PATH` heading.

A text in none of these forms reaches a script as it is, in `input`.

The agy column holds the arguments of the tools agy 1.5.9 gives its models, the same
for its Gemini, Claude and GPT models (`run_command`, `read_file`, `write_file`,
`edit_file`); they search and list files with shell commands, which a `bash` hook
sees. A hook's tool is matched on the other tool names agy's documentation lists for
hooks too (`view_file`, `write_to_file`, `replace_file_content`, `grep_search`,
`find_by_name`), and their arguments reach a script under agy's own names.

`file_path` is an absolute path on every agent, as Claude Code passes it. omp, pi,
opencode, Codex and agy pass on the path the model wrote, which may be relative to the
session's directory (`notes/a.md`); their hooks receive it resolved against that
directory, and `~` against the home directory.

The `tool` of a hook names the tool as `hooks.toml` does (`bash`, `read`, `write`,
`edit`, `grep`, `glob`), so a `glob` hook runs on pi's and omp's `find` too.

## Commands

```
contraagent plugin new plugins/<name>     # a working plugin from the template
contraagent plugin lint plugins/<name>    # its parts agree: roles, skills, JSON, hook scripts, rendered hooks
contraagent plugin render plugins/<name>  # each coding agent's native hooks from hooks.toml
contraagent plugin hook --agent codex --root plugins/<name> hooks/x.sh   # what a rendered Codex hook runs
contraagent plugin hook --agent agy --root plugins/<name>                # what agy runs for the plugin's hooks
```

A role `agent_task` names that the plugin does not define is an error where the
task is declared.
