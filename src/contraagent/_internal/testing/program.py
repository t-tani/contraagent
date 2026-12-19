"""The program of the process agent (`process.py`, `ProcessAgent`): a coding agent for tests that
runs in place of Claude Code, started by `ClaudeBackend` as Claude Code is, in the process group
of the launch, and that speaks Claude Code's wire (`--output-format stream-json`).

`ProcessAgent` writes this file into its home as `bin/claude`, with its home as `HOME_DIR`. Its
script is `<home>/script.json`, as `ProcessAgent` writes it: by task key or kind, the acts of
each launch of the task (`Acts`). It notes what each launch did in `<home>/launches.jsonl`, one
JSON object per line, appended whole (`_note`), so the note of a launch killed outright holds
what it did before the kill:

    {"launch": "...", "event": "start", "run": ..., "key": ..., "n": 1, "pid": ..., "alive": [...], ...}
    {"launch": "...", "event": "process", "pid": ..., "start": ..., "what": "child" | "server"}
    {"launch": "...", "event": "emitted" | "asked" | "notices" | "signal" | "end", ...}

A launch is numbered among the launches of its task in its run (`n`, from 1), under a lock of
the home, as it starts; it reads its acts then: the n-th of a list, the last one repeating. As it
starts it notes which processes the earlier launches of its task started are still alive
(`alive`): their pids, a process told by its pid and its start (`_starts`), a zombie not alive.

An emitted row and a question go through contraagent's own MCP server, which it starts as Claude
Code does, from the launch's `--mcp-config`, and calls over stdio (`_Server`). A take of notices
runs the `PostToolBatch` hooks of the launch's `--plugin-dir`s, as Claude Code runs them after a
turn's tool calls, and notes what they handed. A stop signal (SIGTERM, SIGINT, SIGHUP) is noted
with the time it came and the reason the run's cancels log held for the task then; then the
program ends, unless an act said to ignore SIGTERM.

Only the standard library: a launch pays for no import of contraagent, which the MCP server it
starts does, as the one Claude Code starts does. POSIX only (`fcntl`, `os.setsid`).
"""

from __future__ import annotations

import fcntl
import json
import os
import signal
import subprocess
import sys
import time
import uuid
from pathlib import Path
from typing import Any

if sys.platform == "win32":
    raise SystemExit("the process agent's program runs on Linux and macOS")

#: The process agent's home: where its script is and where it notes its launches. Written in
#: by `ProcessAgent` as it writes this program.
HOME_DIR = ""

#: What `claude --version` answers: the Claude Code release whose wire this program speaks.
VERSION = "2.1.347 (Claude Code)"

#: Claude Code's options that take a value, and those that take every argument after them.
_VALUED = frozenset(
    {
        "--plugin-dir",
        "--model",
        "--output-format",
        "--fallback-model",
        "--resume",
        "--session-id",
        "--permission-mode",
        "--permission-prompts",
        "--agent",
        "--effort",
        "--add-dir",
        "--system-prompt-file",
        "--append-system-prompt-file",
        "--json-schema",
        "--settings",
        "--setting-sources",
        "--mcp-config",
        "--max-turns",
        "--max-budget-usd",
        "--tools",
    }
)
_VARIADIC = frozenset({"--allowedTools", "--disallowedTools"})
_STOPS = (signal.SIGTERM, signal.SIGINT, signal.SIGHUP)

#: The MCP revision this program asks the server for.
_MCP_VERSION = "2025-06-18"

#: How a child that sleeps until it is ended runs: `<python> -I -c <code> <ignores_term>`.
_CHILD = "import signal, sys, time\nif sys.argv[1] == '1': signal.signal(signal.SIGTERM, signal.SIG_IGN)\nwhile True: time.sleep(3600)\n"


def _options(argv: list[str]) -> tuple[dict[str, list[str]], str | None]:
    """The options of Claude Code's command line, each with its values in order, and the prompt
    (the argument that is no option's), None when the prompt comes over stdin."""
    options: dict[str, list[str]] = {}
    prompt: str | None = None
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg in _VARIADIC:
            options.setdefault(arg, []).extend(argv[i + 1 :])
            break
        if arg in _VALUED and i + 1 < len(argv):
            options.setdefault(arg, []).append(argv[i + 1])
            i += 2
            continue
        if not arg.startswith("-") and prompt is None:
            prompt = arg
        i += 1
    return options, prompt


def _starts(pid: int) -> int | str | None:
    """The start of process `pid` (field 22 of `/proc/<pid>/stat`, clock ticks after boot), or
    where there is no `/proc`, the start `ps` says; None when it is gone or a zombie. A later
    process given the same pid has another."""
    try:
        data = Path("/proc", str(pid), "stat").read_text(encoding="utf-8")
    except FileNotFoundError:
        if Path("/proc/self").exists():
            return None
        return _ps_start(pid)
    except OSError:
        return None
    rest = data[data.rfind(")") + 2 :].split()
    if len(rest) < 20 or rest[0] == "Z" or not rest[19].isdigit():
        return None
    return int(rest[19])


def _ps_start(pid: int) -> str | None:
    """Of a system with no `/proc`: the start of `pid` as `ps` says it, None when it is gone or
    a zombie."""
    try:
        ps = ["ps", "-o", "stat=,lstart=", "-p", str(pid)]
        out = subprocess.run(ps, capture_output=True, encoding="utf-8", errors="replace", timeout=10).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return None
    if not out or out.startswith("Z"):
        return None
    return out.split(None, 1)[-1]


class _Launch:
    """One launch of the program: its id, its home and its note of what it did."""

    def __init__(self, home: Path) -> None:
        self.home = home
        self.id = uuid.uuid4().hex[:12]
        self.ignores_term = False
        self.run_dir: Path | None = None
        self.key = ""
        self.out = sys.stdout

    def note(self, event: str, **fields: Any) -> None:
        """Append one event to the home's notes of launches, whole, with one write."""
        line = json.dumps({"launch": self.id, "event": event, "at": time.time(), **fields}, ensure_ascii=False) + "\n"
        fd = os.open(self.home / "launches.jsonl", os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
        try:
            os.write(fd, line.encode("utf-8"))
        finally:
            os.close(fd)

    def print(self, event: dict[str, Any]) -> None:
        """One line of the wire on standard output."""
        self.out.write(json.dumps(event, ensure_ascii=False) + "\n")
        self.out.flush()

    def started(self, pid: int, what: str) -> None:
        """Note a process this launch started, with its start."""
        self.note("process", pid=pid, start=_starts(pid), what=what)

    def cancel_recorded(self) -> str | None:
        """The reason the run's cancels log holds for this launch's task now, None when it holds none."""
        if self.run_dir is None:
            return None
        try:
            lines = (self.run_dir / "cancels.jsonl").read_text(encoding="utf-8").splitlines()
        except OSError:
            return None
        for line in lines:
            try:
                row = json.loads(line)
            except ValueError:
                continue
            if isinstance(row, dict) and row.get("key") == self.key and isinstance(row.get("reason"), str):
                return row["reason"]
        return None

    def on_signal(self, signum: int, frame: Any) -> None:
        """A stop signal: noted, with the reason the cancels log holds for the task; then the end,
        but for a SIGTERM this launch ignores."""
        name = signal.Signals(signum).name
        ignored = signum == signal.SIGTERM and self.ignores_term
        self.note("signal", signal=name, cancel=self.cancel_recorded(), ignored=ignored)
        if not ignored:
            os._exit(128 + signum)


class _Server:
    """contraagent's own MCP server of the launch, started from its `--mcp-config` as Claude Code
    starts an MCP server: a child of this process, spoken to over its stdin and stdout."""

    def __init__(self, table: dict[str, Any], launch: _Launch) -> None:
        env = {**os.environ, **{str(k): str(v) for k, v in (table.get("env") or {}).items()}}
        command = [str(table.get("command")), *[str(a) for a in table.get("args") or []]]
        self.proc = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env)
        launch.started(self.proc.pid, "server")
        self.ids = 0
        hello = {"protocolVersion": _MCP_VERSION, "capabilities": {}, "clientInfo": {"name": "claude-code", "version": VERSION}}
        self.request("initialize", hello)
        self.send({"jsonrpc": "2.0", "method": "notifications/initialized"})

    def send(self, message: dict[str, Any]) -> None:
        assert self.proc.stdin is not None
        self.proc.stdin.write(json.dumps(message).encode("utf-8") + b"\n")
        self.proc.stdin.flush()

    def request(self, method: str, params: dict[str, Any]) -> dict[str, Any]:
        """Send one request; its result, or `{"error": ...}`."""
        self.ids += 1
        self.send({"jsonrpc": "2.0", "id": self.ids, "method": method, "params": params})
        assert self.proc.stdout is not None
        while True:
            line = self.proc.stdout.readline()
            if not line:
                return {"error": "the MCP server ended"}
            try:
                message = json.loads(line)
            except ValueError:
                continue
            if isinstance(message, dict) and message.get("id") == self.ids:
                return message.get("result") or {"error": message.get("error")}

    def call(self, tool: str, arguments: Any) -> tuple[str, bool]:
        """Call `tool`: the text of its result and whether it is an error."""
        result = self.request("tools/call", {"name": tool, "arguments": arguments})
        if "error" in result and "content" not in result:
            return str(result["error"]), True
        text = "".join(str(part.get("text", "")) for part in result.get("content") or [] if isinstance(part, dict))
        return text, bool(result.get("isError"))

    def close(self) -> None:
        if self.proc.stdin is not None:
            self.proc.stdin.close()
        try:
            self.proc.wait(timeout=30)
        except subprocess.TimeoutExpired:
            self.proc.kill()


class _Played:
    """What a launch plays: its acts, and what it needs to play them."""

    def __init__(self, launch: _Launch, call: dict[str, Any], options: dict[str, list[str]], session: str) -> None:
        self.launch = launch
        self.call = call
        self.options = options
        self.session = session
        self.server: _Server | None = None
        self.message = ""
        self.tools = 0

    def tool(self, name: str, arguments: Any, text: str, error: bool) -> None:
        """One tool call and its result on the wire, as Claude Code prints them."""
        self.tools += 1
        cid = f"toolu_{self.launch.id}_{self.tools}"
        use = {"type": "tool_use", "id": cid, "name": name, "input": arguments}
        message = {"id": f"msg_{cid}", "role": "assistant", "content": [use], "usage": {"input_tokens": 0, "output_tokens": 0}}
        self.launch.print({"type": "assistant", "message": message, "session_id": self.session})
        result = {"type": "tool_result", "tool_use_id": cid, "content": text, "is_error": error}
        self.launch.print({"type": "user", "message": {"role": "user", "content": [result]}, "session_id": self.session})

    def mcp(self) -> _Server | None:
        """The launch's contraagent MCP server, started at its first call; None when the launch
        has none (its kind emits no rows and asks nothing)."""
        if self.server is None:
            for path in self.options.get("--mcp-config", []):
                try:
                    servers = json.loads(Path(path).read_text(encoding="utf-8")).get("mcpServers") or {}
                except (OSError, ValueError, AttributeError):
                    continue
                table = servers.get("contraagent") if isinstance(servers, dict) else None
                if isinstance(table, dict):
                    self.server = _Server(table, self.launch)
                    break
        return self.server

    def emit(self, row: Any) -> None:
        server = self.mcp()
        if server is None:
            text, error = "the launch has no emit tool: its kind emits no rows (agent_task(emits=))", True
        else:
            text, error = server.call("emit", row)
        self.tool("mcp__contraagent__emit", row, text, error)
        self.launch.note("emitted", row=row, answer=text, error=error)

    def ask(self, question: Any) -> bool:
        """Ask `question`; whether the launch goes on: the answer came (or the question was
        refused), else the launch ends its turn to wait for it."""
        server = self.mcp()
        if server is None:
            text, error = "the launch has no ask tool: its kind asks no questions (agent_task(asks=))", True
        else:
            text, error = server.call("ask", question)
        self.tool("mcp__contraagent__ask", question, text, error)
        waits = not error and text.startswith("Asked as question")
        answer: Any = None
        if not error and not waits and "\n" in text and "has no answer" not in text.partition("\n")[0]:
            try:
                answer = json.loads(text.partition("\n")[2])
            except ValueError:
                answer = None
        self.launch.note("asked", question=question, answer=answer, waits=waits, text=text, error=error)
        return not waits

    def take_notices(self) -> None:
        """Run the `PostToolBatch` hooks of the launch's plugins, as Claude Code runs them after
        a turn's tool calls, and note what they handed the session."""
        handed: list[str] = []
        payload = json.dumps({"hook_event_name": "PostToolBatch", "session_id": self.session})
        for plugin in self.options.get("--plugin-dir", []):
            try:
                declared = json.loads((Path(plugin) / "hooks" / "hooks.json").read_text(encoding="utf-8")).get("hooks", {})
            except (OSError, ValueError, AttributeError):
                continue
            env = {**os.environ, "CLAUDE_PLUGIN_ROOT": plugin}
            for group in declared.get("PostToolBatch", []) if isinstance(declared, dict) else []:
                for hook in group.get("hooks", []) if isinstance(group, dict) else []:
                    command = hook.get("command") if isinstance(hook, dict) else None
                    if not isinstance(command, str):
                        continue
                    handed += _context(_hook(command, payload, env))
        self.launch.note("notices", handed=handed)

    def write(self, output: Any) -> None:
        """Write `output` where the call says its output goes: its file, or the final message."""
        declared = self.call.get("output")
        if not isinstance(declared, dict):
            return
        text = _text(output, str(declared.get("format", "json")))
        if declared.get("from") == "message":
            self.message = text
            return
        path = Path(str(declared["path"]))
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8", newline="\n")
        self.tool("Write", {"file_path": str(path)}, "ok", False)


def _hook(command: str, payload: str, env: dict[str, str]) -> str:
    """What a hook's command printed, given `payload` on its stdin, as Claude Code runs it."""
    argv = ["bash", "-c", command]
    done = subprocess.run(argv, input=payload, capture_output=True, encoding="utf-8", errors="replace", env=env, timeout=120)
    return done.stdout


def _context(stdout: str) -> list[str]:
    """What a hook's answer hands the session (`hookSpecificOutput.additionalContext`)."""
    try:
        said = json.loads(stdout)
    except ValueError:
        return [stdout.strip()] if stdout.strip() else []
    out = said.get("hookSpecificOutput") if isinstance(said, dict) else None
    context = out.get("additionalContext") if isinstance(out, dict) else None
    return [context] if isinstance(context, str) and context else []


def _text(value: Any, format: str) -> str:
    """An output as its file holds it: a JSON value as JSON, a `str` as it is; rows (`jsonl`), one
    JSON object per line."""
    if isinstance(value, str):
        return value
    if format == "jsonl":
        rows = value if isinstance(value, list) else [value]
        return "".join(json.dumps(row, ensure_ascii=False) + "\n" for row in rows)
    return json.dumps(value, ensure_ascii=False, indent=2)


def _acts(home: Path, call: dict[str, Any], n: int) -> list[dict[str, Any]] | str:
    """The acts of the n-th launch of the task `call` is of, from the script: by its key, else
    by its kind, else the default; a list's n-th, the last one repeating. A reason when there
    are none."""
    script = json.loads((home / "script.json").read_text(encoding="utf-8"))
    tasks = script.get("tasks", {})
    entry = tasks.get(call.get("key"), tasks.get(call.get("kind"), script.get("default")))
    if not entry:
        scripted = ", ".join(sorted(tasks)) or "nothing"
        return f"process agent: no acts scripted for {call.get('key')} (kind {call.get('kind')}); scripted: {scripted}"
    return entry[min(n, len(entry)) - 1]


def _numbered(launch: _Launch, call: dict[str, Any], **noted: Any) -> int:
    """This launch's number among its task's launches in its run; its start noted, with the
    processes the earlier ones started that are alive and `noted`, all under the home's lock."""
    with open(launch.home / "lock", "ab") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            ours: set[str] = set()
            processes: list[tuple[int, int | str | None]] = []
            try:
                lines = (launch.home / "launches.jsonl").read_text(encoding="utf-8").splitlines()
            except FileNotFoundError:
                lines = []
            for line in lines:
                try:
                    event = json.loads(line)
                except ValueError:
                    continue
                if event.get("event") == "start" and event.get("run") == call.get("run") and event.get("key") == call.get("key"):
                    ours.add(event["launch"])
                    processes.append((event["pid"], event.get("start")))
                elif event.get("event") == "process" and event.get("launch") in ours:
                    processes.append((event["pid"], event.get("start")))
            alive = [pid for pid, start in processes if start is not None and _starts(pid) == start]
            n = len(ours) + 1
            launch.note(
                "start",
                run=call.get("run"),
                key=call.get("key"),
                kind=call.get("kind"),
                unit=call.get("unit", ""),
                n=n,
                pid=os.getpid(),
                start=_starts(os.getpid()),
                group=os.getpgid(0),
                session=os.getsid(0),
                alive=alive,
                **noted,
            )
            return n
        finally:
            fcntl.flock(lock, fcntl.LOCK_UN)


def main(argv: list[str]) -> int:
    if "--version" in argv:
        sys.stdout.write(VERSION + "\n")
        return 0
    home = Path(HOME_DIR)
    launch = _Launch(home)
    options, prompt = _options(argv)
    if prompt is None and not sys.stdin.isatty():
        prompt = sys.stdin.read()
    resumed = options.get("--resume", [])
    session = (resumed or options.get("--session-id") or [str(uuid.uuid4())])[-1]
    model = (options.get("--model") or [""])[-1]
    launch.print(
        {
            **{"type": "system", "subtype": "init", "cwd": os.getcwd(), "session_id": session, "model": model},
            **{"tools": [], "apiKeySource": "none", "claude_code_version": VERSION.split()[0]},
        }
    )
    call_path = os.environ.get("CONTRAAGENT_CALL")
    if not call_path:  # no task's launch (a preflight's probe): it answers
        _result(launch, session, "ok")
        return 0
    call = json.loads(Path(call_path).read_text(encoding="utf-8"))
    launch.key = str(call.get("key", ""))
    notices_log = os.environ.get("CONTRAAGENT_NOTICES")
    launch.run_dir = Path(notices_log).parent.parent if notices_log else None
    for stop in _STOPS:
        signal.signal(stop, launch.on_signal)
    n = _numbered(launch, call, prompt=prompt or "", resumed=bool(resumed))
    acts = _acts(home, call, n)
    if isinstance(acts, str):
        sys.stderr.write(acts + "\n")
        launch.note("end", code=1)
        return 1
    played = _Played(launch, call, options, session)
    code = 0
    try:
        for act in acts:
            name = act["act"]
            if name == "sleeps":
                deadline = time.monotonic() + float(act["seconds"])
                while (left := deadline - time.monotonic()) > 0:
                    time.sleep(min(left, 1.0))
            elif name == "starts_child":
                child = subprocess.Popen(
                    [sys.executable, "-I", "-c", _CHILD, "1" if act["ignores_term"] else "0"],
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    start_new_session=bool(act["session"]),
                )
                launch.started(child.pid, "child")
            elif name == "ignores_term":
                launch.ignores_term = True
            elif name == "emits":
                played.emit(act["row"])
            elif name == "asks":
                if not played.ask(act["question"]):
                    break  # its turn ends: the task waits for the answer
            elif name == "takes_notices":
                played.take_notices()
            elif name == "exits":
                if "output" in act:
                    played.write(act["output"])
                break
            elif name == "fails":
                code = int(act["code"])
                break
    finally:
        if played.server is not None:
            played.server.close()
    launch.note("end", code=code)
    if code:
        sys.stderr.write(f"process agent: exits {code}, as scripted\n")
        return code
    _result(launch, session, played.message or "done")
    return 0


def _result(launch: _Launch, session: str, text: str) -> None:
    """The launch's last line on the wire: it ran to its end."""
    launch.print(
        {
            "type": "result",
            "subtype": "success",
            "is_error": False,
            "result": text,
            "session_id": session,
            "num_turns": 1,
            "total_cost_usd": 0,
            "usage": {"input_tokens": 0, "output_tokens": 0},
        }
    )


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
