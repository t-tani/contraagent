"""The layout of a run directory, `runs/<run-id>/`: the name of each run record.

It is the contract between the process that writes a run (`execution.Run`, the
runners, `contracts.record_contracts`, the call files) and every reader of it (a
`RunSource`, `JournalEstimates`, a relay). They name each record through this module,
so the layout is written down once; a record's name relative to the run directory
(`journal.jsonl`, `streams/<file>.stream.jsonl`) is its layout name.

Logs (one JSON object per line, appended, never rewritten; `files.append_lines`
writes them, or `files.open_log` for a transcript, and `files.read_lines` reads complete
lines only): `JOURNAL`, `LAUNCHES`, `PLAN`, `FLOW_CALLS`, `DEFERRED`, `RESTS`, `SERVICES`,
`SPEND`, `ARRIVALS`, `WORKERS`, `CANCELS`, `DEADLINES`, one transcript per task, `stream(key)`, the tasks'
emitted rows and notices (`TASK_LOGS`: `emitted(key)`, `notices(key)`), and the pipeline logs,
`pipeline_log(name)`.

Documents (a whole JSON file, replaced atomically by `files.write_document`):
`RUN_INFO`, `CURSOR`, and one file per entry in the folders `CONTRACTS`, `DEFINITIONS`,
`CALLS`, `INFLIGHT` and `PIPELINE` (the pipeline documents, `pipeline_document(name)`).

A file of a task (its transcript, contract record, call file, in-flight marker) is named
by `file_name(key)`, one rule for every folder.

`PIPELINE` (`pipeline/`) holds the pipeline's own files, written by its flow code and
its Python tasks with `contraagent.log` (a pipeline log, `<name>.jsonl`) and
`contraagent.save` (a pipeline document, `<name>.json`); contraagent itself writes
nothing there.

`TRENDS` is the one document a reader writes: the monitor's digest of a finished
run for its trends (`monitor.trends`), made again from the logs whenever they
change (`RunSource.kept`, `RunSource.keep`). Nothing else reads it, and a relay does not
ship it.

`RUN_INFO` (`run.json`) also says which run this is across hosts: `run_uid`, an id
no other run has, kept when the run is resumed, and `host_id`, the host that
drives it (`CONTRAAGENT_HOST_ID`, else the host name). Its `cwd` is the directory a
relative path in a contract record is relative to (`file_path`), and its `format` the run
format of the whole run directory (`FORMAT`, `format_of`).
"""

from __future__ import annotations

import json
import os
import re
import socket
from collections.abc import Iterable, Mapping
from pathlib import Path

from contraagent._internal.runs.names import is_plain, is_portable, portable, safe_chars

#: The run format of a run directory this release writes, as `run.json` records it (`format`):
#: this layout and the schemas of its records (`contraagent/docs/schemas/`). It goes up
#: by one when a record changes in a way a reader of the run format before cannot read.
FORMAT = 2

#: The run formats this release reads: the monitor, an export, a relay and a hub read a run of
#: each, its tasks' files named by its format (`file_name`). A run is resumed only in `FORMAT`;
#: a new run resumes from a run of each (`execution.resume_from`).
FORMATS = (1, 2)

RUN_INFO = "run.json"
JOURNAL = "journal.jsonl"
#: The journal of the run a run resumes from (`resume_from`), as the run read it as it started:
#: its rows, which a resume of the run reads before the run's own journal.
RESUMED_FROM = "resumed_from.jsonl"
LAUNCHES = "launches.jsonl"
PLAN = "plan.jsonl"
FLOW_CALLS = "flow_calls.jsonl"
DEFERRED = "deferred.jsonl"
RESTS = "rests.jsonl"
SERVICES = "services.jsonl"
#: The run's spend log (`runs.spend`): what each launch round reserved of the run spend cap,
#: and what it cost.
SPEND = "spend.jsonl"
#: The run's arrivals log (`runs.arrivals`): the order in which each `Arrivals` of the flow code
#: gave its items.
ARRIVALS = "arrivals.jsonl"
#: The run's deadlines log (`runs.arrivals`): the time of each deadline flow code made.
DEADLINES = "deadlines.jsonl"
#: Each worker's hello, once per connection: what it tells of its host and its canary.
WORKERS = "workers.jsonl"
#: The run's cancels log (`runs.cancels`): a row for each task the run cancelled, with the reason.
CANCELS = "cancels.jsonl"
CURSOR = "cursor.json"
TRENDS = "trends.json"
STREAMS = "streams"
#: The folder of the tasks' notices logs (`notices`), one for each task sent a notice.
NOTICES = "notices"
#: The folder of the tasks' emitted rows logs (`emitted`), one for each task that began a life.
EMITTED = "emitted"
#: The folder of the Python tasks' checkpoints logs (`checkpoints`), one for each task that
#: called `contraagent.checkpoint`.
CHECKPOINTS = "checkpoints"
CONTRACTS = "contracts"
DEFINITIONS = "definitions"
CALLS = "calls"
INFLIGHT = "inflight"
#: The folder of the processes a worker reports of a task's running launch (`Run.note_remote`).
REMOTE = "remote"
PIPELINE = "pipeline"
OUT = "out"

#: The folders whose `*.jsonl` files are logs of one task each, named by `file_name(key)`: its
#: emitted rows (`emitted(key)`) and its notices (`notices(key)`).
TASK_LOGS = (EMITTED, NOTICES)

#: The folders whose `*.json` files are documents, one per entry.
FOLDERS = (CONTRACTS, DEFINITIONS, CALLS, INFLIGHT, REMOTE, PIPELINE)

#: The suffix of a task's transcript in `STREAMS`.
STREAM_SUFFIX = ".stream.jsonl"

#: The append-only logs every run has, by name (a task's transcript is `stream(key)`).
LOGS = (JOURNAL, LAUNCHES, PLAN, FLOW_CALLS, DEFERRED, RESTS, SERVICES, SPEND, ARRIVALS, WORKERS, CANCELS, DEADLINES)

#: Every entry of a run directory contraagent writes, and the pipeline's own folder: all
#: of it but `out/`, the tasks' outputs.
OWN = (
    RUN_INFO,
    *LOGS,
    RESUMED_FROM,
    CURSOR,
    TRENDS,
    STREAMS,
    NOTICES,
    EMITTED,
    CHECKPOINTS,
    CONTRACTS,
    DEFINITIONS,
    CALLS,
    INFLIGHT,
    REMOTE,
    PIPELINE,
)

#: Names the host that drives a run in `run.json` (`host_id`); unset, the host name.
HOST_ID_ENV = "CONTRAAGENT_HOST_ID"


#: A key that is a name of its own (`file_name`): lowercase letters, digits, `-`, `_` and `.`.
_OWN_NAME = re.compile(r"[a-z0-9._-]+")

#: The most characters of a key that is a name of its own, and of the readable part of a name
#: with a hash (`file_name`): a name stays far below the 255 bytes every file system allows.
NAME_LENGTH = 96


def file_name(key: str, format: int = FORMAT) -> str:
    """The name task `key`'s files take in a run of run format `format`, without a suffix. Of
    run format 1, `key` with every character but a letter, a digit, `-`, `_` and `.` turned into
    `_`, as are a leading `.` and each `..` (`names.safe_chars`), which two keys can share. Of
    run format 2, one to one with the key on every
    operating system, those where two names that differ only in case name one file (macOS,
    Windows) too. A key of lowercase letters, digits, `-`, `_` and `.`, of at most `NAME_LENGTH`
    characters, that is a file name everywhere (`names.is_portable`: no leading `.`, no `..`, no
    trailing `.`, no Windows device name) is its own name: `review-alpha`. Any other key is a
    readable part, the key made portable (`names.portable`) and cut to `NAME_LENGTH`
    characters, then `~` and its hash (`key_hash`): `python:fetch-alpha` is
    `python_fetch-alpha~8ff93308`. A name of its own holds no `~`, and the readable part of a
    name with a hash holds none, so two keys share a name only when their hashes do and their
    readable parts are one name in some case."""
    if format == 1:
        return safe_chars(key)
    if len(key) <= NAME_LENGTH and _OWN_NAME.fullmatch(key) and is_portable(key):
        return key
    return f"{portable(key)[:NAME_LENGTH]}~{key_hash(key)}"


def keys_by_name(keys: Iterable[str], format: int) -> dict[str, list[str]]:
    """The keys of `keys` that name each file in a run of run format `format` (`file_name`), by
    that name case-folded, each key once, in the order given: in run format 1 two keys can
    share a name (`pair:x` and `pair_x`), and on macOS and Windows two names that differ only
    in case are one file. A file whose name has one key here is that key's; one with more
    holds the records of each, which nothing tells apart."""
    owners: dict[str, list[str]] = {}
    for key in dict.fromkeys(keys):
        owners.setdefault(file_name(key, format).casefold(), []).append(key)
    return owners


def key_hash(key: str) -> str:
    """The 32-bit FNV-1a hash of `key`'s UTF-8, as 8 lowercase hexadecimal digits: what tells
    apart, in their file names (`file_name`), two keys whose readable parts are one name.
    `taskFileName` of `@contraagent/api` computes the same."""
    h = 0x811C9DC5
    for byte in key.encode("utf-8", "surrogatepass"):
        h = ((h ^ byte) * 0x01000193) & 0xFFFFFFFF
    return f"{h:08x}"


def stream(key: str, format: int = FORMAT) -> str:
    """The transcript log of task `key`, relative to the directory of a run of run format `format`."""
    return f"{STREAMS}/{file_name(key, format)}{STREAM_SUFFIX}"


def notices(key: str, format: int = FORMAT) -> str:
    """The notices log of task `key` (`runs.notices`), relative to the directory of a run of run format `format`."""
    return f"{NOTICES}/{file_name(key, format)}.jsonl"


def emitted(key: str, format: int = FORMAT) -> str:
    """The emitted rows log of task `key` (`runs.emitted`), relative to the directory of a run of run format `format`."""
    return f"{EMITTED}/{file_name(key, format)}.jsonl"


def checkpoints(key: str, format: int = FORMAT) -> str:
    """The checkpoints log of task `key` (`runs.checkpoints`), relative to the directory of a run of run format `format`."""
    return f"{CHECKPOINTS}/{file_name(key, format)}.jsonl"


def stream_name(log: str) -> str | None:
    """The `file_name` of the task whose transcript `log` is (a layout name); None for
    any other log."""
    if log.startswith(STREAMS + "/") and log.endswith(STREAM_SUFFIX):
        return log[len(STREAMS) + 1 : -len(STREAM_SUFFIX)]
    return None


def task_log_name(log: str) -> str | None:
    """The `file_name` of the task whose transcript, emitted rows or notices `log` is (a
    layout name); None for any other log."""
    name = stream_name(log)
    if name is not None:
        return name
    folder, _, file = log.partition("/")
    if folder in TASK_LOGS and file.endswith(".jsonl") and "/" not in file and len(file) > len(".jsonl"):
        return file[: -len(".jsonl")]
    return None


def task_entry(folder: str, key: str, format: int = FORMAT) -> str:
    """The document of task `key` in `folder` (`contracts/<file_name(key)>.json`), relative
    to the directory of a run of run format `format`."""
    return entry(folder, file_name(key, format))


def entry(folder: str, name: str) -> str:
    """The document `name` in `folder` (`contracts/<name>.json`), relative to the run directory."""
    return f"{folder}/{name}.json"


def pipeline_name(name: str) -> str:
    """`name` itself when it names a pipeline log or document: a plain file name (not
    empty, no `/`, `\\` or control character, no leading `.`, no `..`) without the
    `.json` or `.jsonl` its file takes. ValueError naming the fault otherwise."""
    if not isinstance(name, str) or not name:
        raise ValueError(f"a pipeline log or document needs a name, not {name!r}")
    if not is_plain(name):
        raise ValueError(f"{name!r} is not a plain name for a pipeline log or document (no '/', no leading '.', no '..')")
    if name.endswith((".json", ".jsonl")):
        raise ValueError(f"{name!r}: name a pipeline log or document without its suffix ({name.rsplit('.', 1)[0]!r})")
    return name


def pipeline_log(name: str) -> str:
    """The pipeline log `name`, `pipeline/<name>.jsonl`, relative to the run directory."""
    return f"{PIPELINE}/{pipeline_name(name)}.jsonl"


def pipeline_document(name: str) -> str:
    """The pipeline document `name`, `pipeline/<name>.json`, relative to the run directory."""
    return entry(PIPELINE, pipeline_name(name))


def read_format(info: Mapping | None) -> int:
    """The run format a reader names the files of a task by (`file_name`), of the run whose
    `run.json` holds `info`: its run format when this release reads it (`FORMATS`); `FORMAT` for
    a run with no `run.json` yet, and for one this release does not read."""
    found = format_of(info) if info else None
    return found if found in FORMATS else FORMAT


def format_of(info: Mapping) -> int | None:
    """The run format of the run whose `run.json` holds `info`: its `format`, 1 when it records
    none; None when `format` is not a positive whole number."""
    value = info.get("format", 1)
    if isinstance(value, bool) or not isinstance(value, int) or value < 1:
        return None
    return value


def host_id() -> str:
    """This host's id for `run.json`: `CONTRAAGENT_HOST_ID`, else the host name."""
    return os.environ.get(HOST_ID_ENV) or socket.gethostname()


def file_path(path: str, cwd: str | os.PathLike[str] | None) -> Path:
    """Where a file a contract record names (`outputs[].path`, `inputs[].path`) is, on the
    host that drove the run: an absolute path as it is, a relative one under the run's
    working directory `cwd` (`run.json`'s `cwd`; the current directory when unknown)."""
    p = Path(path)
    return p if p.is_absolute() or not cwd else Path(cwd) / p


def contract_paths(records: Iterable[str]) -> list[str]:
    """The paths of the files the contract records (`CONTRACTS`' documents, as text) name,
    outputs and inputs, each once, in order; a record that does not parse is skipped."""
    out: dict[str, None] = {}
    for text in records:
        try:
            rec = json.loads(text)
        except ValueError:
            continue
        if not isinstance(rec, dict):
            continue
        for spec in [*rec.get("outputs", []), *rec.get("inputs", [])]:
            if isinstance(spec, dict) and isinstance(spec.get("path"), str) and spec["path"]:
                out[spec["path"]] = None
    return list(out)
