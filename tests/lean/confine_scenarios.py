"""Scenarios of a kind's confinement, played on `remote/confine.py` and on the Lean
specification.

    uv run python tests/lean/confine_scenarios.py   # rewrites tests/lean/confine_scenarios.jsonl

A scenario has a part for each decision (`lean/Conformance/Confine.lean` has its fields): a
launch's input and the mechanisms a worker measured (`compile`, of the input and of its
canary's), an egress's names, the worker host's own addresses, what DNS answers and the requests
it is asked (`egress`), hellos (`Hello.why`, `Hello.features`), kinds with their routes, what
each route can do and the hello of each worker (`check_problems`, `start_problems`), pairs of a
pattern and a directory (`within_dir`), patterns (`covers_git`), lists of patterns
(`keeps_git_out`), the files of a working directory with what a `read` pattern matches, what
the worker leaves out and what the launch needs (`sends`, `copy_of`), a launch's copies of its
login, as logins (`login_write_back`) and as contents with what each names (`settle_login`), the
paths a kind hides and the holes in them with a path (`hidden_at`), mounts with a directory
(`listing`), the paths a worker offers with a path as written and as resolved (`through_no_link`),
values (`fillable`), templates with the call's values (`fill_path`), paths (`declared_parent`,
`as_glob`) and pairs of them (`may_under`).
`play` plays one on the code (`lake exe contraagent-lean confine`). The host paths are over a few names, so that they
overlap and some inputs are misplaced; the addresses are public, private, loopback, link-local,
unspecified, the host's own, and IPv4 ones written in IPv6.
"""

from __future__ import annotations

import importlib.util
import ipaddress
import random
from pathlib import Path
from typing import Any

from contraagent._internal.backends.launch import (
    Confinement,
    Login,
    Needs,
    clear_of_hide,
    fill_path,
    fillable,
    hide_problems,
    is_hole,
)
from contraagent._internal.remote.confine import (
    PROBES,
    Address,
    Bind,
    Bwrap,
    CanaryFailed,
    ConfineInput,
    Connect,
    Git,
    Hello,
    Here,
    Http,
    KindSpec,
    Leaves,
    LoginCopy,
    Mechanism,
    Misplaced,
    Missing,
    Mixed,
    Mode,
    MountGit,
    MountOver,
    NoBwrap,
    NotLinux,
    Other,
    Outside,
    Pass,
    Plan,
    Problem,
    Refused,
    Root,
    RouteFacts,
    Shipped,
    Unaccepted,
    Unconfinable,
    Unconfining,
    UnderWorkdir,
    Unoffered,
    Unverified,
    as_glob,
    check_problems,
    compile,
    copy_of,
    covers_git,
    declared_parent,
    egress,
    frame,
    hidden_at,
    host_path,
    keeps_git_out,
    left_out,
    listing,
    login_write_back,
    may_under,
    refused_by_file,
    render_path,
    sends,
    settle_login,
    start_problems,
    through_no_link,
    within_dir,
)
from contraagent._internal.routing.router import Route

FILE = Path(__file__).with_name("confine_scenarios.jsonl")
#: What `lake exe contraagent-lean` is asked to play.
WHAT = "confine"
#: The scenarios of the committed file: `scenarios(SEED, COUNT)`.
SEED, COUNT = 20261216, 70

NAMES = ["h", "w", "s", "e", "tmp", "usr", "x"]
AGENTS = ["claude", "codex", "opencode", "pi", "omp", "agy", "stub"]
PATTERNS = [
    "src/**",
    "src",
    "./src/a.py",
    "out/u/*.json",
    "out/{unit}/**",
    "docs/**",
    "**",
    "*.md",
    ".git/**",
    ".Git/hooks",
    "s[ab]c/**",
    "sr?/x",
    "src\\b.py",
    "!.git",
    "!.git/**",
    "!.GIT",
    "!.git/*",
    "!src/x",
]
DIRS = ["src", "./src", "src/", "out/u", "out/{unit}", "docs", "s*", "s[ab]c", "tests\\x", "", "**"]
#: The paths of the working directory a kind's confinement mounts at, some over a `write`
#: directory or a `changes` pattern, some naming a git directory.
MOUNTS = ["vendor/x", "src", "src/lib", "out", "docs/a", ".git", "a/.GIT/b", "lib"]
#: A launch's mounts: each a path under its copy and the path of the worker's host it shows,
#: one of them over a writable directory, one showing a path under no shared path.
MOUNTED = [[["cwd", "vendor", "x"], ["opt", "libs", "x"]], [["src", "v"], ["srv", "data"]], [["cwd", "d"], ["etc"]]]
#: The paths of the worker's host a mount shows.
HOST_PATHS = ["/srv/data", "/opt/libs/x", "/data/set", "/srvx", "/srv/{unit}"]
ASK_NAMES = ["api.example.com", "a.b.example.com", "example.com", "notexample.com", "other.org", "evil.com", "canary.contraagent.invalid"]
LIST_NAMES = [
    "*",
    "*.example.com",
    "api.example.com",
    "example.com",
    "*.",
    "other.org",
    "canary.contraagent.invalid",
    "example.com:8443",
    "api.example.com:80",
    "*:8080",
    "other.org:x",
    "other.org:",
    "a:b:22",
]
PORTS = [443, 443, 80, 22, 8443, 8080]
ADDRESSES: list[dict[str, list[int]]] = [
    {"v4": [93, 184, 216, 34]},
    {"v4": [8, 8, 8, 8]},
    {"v4": [10, 0, 0, 5]},
    {"v4": [127, 0, 0, 1]},
    {"v4": [127, 1, 2, 3]},
    {"v4": [169, 254, 169, 254]},
    {"v4": [0, 0, 0, 0]},
    {"v4": [0, 1, 2, 3]},
    {"v6": [0x2606, 0x4700, 0, 0, 0, 0, 0, 0x1111]},
    {"v6": [0x2001, 0xDB8, 0, 0, 0, 0, 0, 5]},
    {"v6": [0, 0, 0, 0, 0, 0, 0, 1]},
    {"v6": [0, 0, 0, 0, 0, 0, 0, 0]},
    {"v6": [0xFE80, 0, 0, 0, 0, 0, 0, 1]},
    {"v6": [0xFEBF, 0, 0, 0, 0, 0, 0, 1]},
    {"v6": [0xFEC0, 0, 0, 0, 0, 0, 0, 1]},
    {"v6": [0xFD00, 0, 0, 0, 0, 0, 0, 1]},
    {"v6": [0, 0, 0, 0, 0, 0xFFFF, 0x7F00, 1]},
    {"v6": [0, 0, 0, 0, 0, 0xFFFF, 0x5DB8, 0xD822]},
    {"v6": [0, 0, 0, 0, 0, 0xFFFF, 0x0A00, 5]},
    {"v6": [0, 0, 0, 0, 0, 0xFFFF, 0xA9FE, 0xA9FE]},
    {"v6": [0xFD00, 0xEC2, 0, 0, 0, 0, 0, 0x254]},
    {"v4": [100, 100, 100, 200]},
    {"v4": [100, 63, 255, 255]},
    {"v4": [100, 128, 0, 0]},
    {"v4": [172, 17, 0, 1]},
    {"v4": [172, 32, 0, 1]},
    {"v4": [192, 168, 1, 1]},
    {"v4": [192, 0, 0, 9]},
    {"v4": [198, 18, 0, 1]},
    {"v4": [224, 0, 0, 1]},
    {"v4": [255, 255, 255, 255]},
    {"v4": [8, 8, 4, 4]},
    {"v6": [0, 0, 0, 0, 0, 0xFFFF, 0x0808, 0x0404]},
    {"v6": [0x64, 0xFF9B, 0, 0, 0, 0, 0xA9FE, 0xA9FE]},
    {"v6": [0x64, 0xFF9B, 0, 0, 0, 0, 0x0808, 0x0808]},
    {"v6": [0x64, 0xFF9B, 0, 0, 0, 0, 0x0808, 0x0404]},
    {"v6": [0x64, 0xFF9B, 1, 0, 0, 0, 0x0808, 0x0808]},
    {"v6": [0, 0, 0, 0, 0, 0, 0x7F00, 1]},
    {"v6": [0, 0, 0, 0, 0, 0, 0x0808, 0x0808]},
    {"v6": [0x2002, 0x0808, 0x0808, 0, 0, 0, 0, 1]},
    {"v6": [0x2001, 0, 0x4136, 0xE378, 0x8000, 0x63BF, 0x3FFF, 0xFDD2]},
    {"v6": [0xFF02, 0, 0, 0, 0, 0, 0, 1]},
    {"v6": [0x3FFE, 0, 0, 0, 0, 0, 0, 1]},
    {"v6": [0x3FFF, 0, 0, 0, 0, 0, 0, 1]},
    {"v6": [0x4000, 0, 0, 0, 0, 0, 0, 1]},
]
OWN = [{"v4": [10, 0, 0, 5]}, {"v6": [0x2001, 0xDB8, 0, 0, 0, 0, 0, 5]}, {"v4": [8, 8, 4, 4]}]
#: Places in a launch's copy of the files it needs, and directories of the run's host files are read from.
COPY_PLACES = ["calls/c.json", "plugins/0/agents/a.md", "plugins/0/.git/config", "files/0/config", "files/1/.git", "cwd/.Git/x"]
RUN_ROOTS = ["/w/", "/w/.git/", "/w/.GIT./", "/w/git~1/", "/w/plug/"]
SEND_PATHS = ["src/a.py", "./src/b.py", "src", "srcx/a", "tests/t.py", "secrets/k", "out/u/r.json", "calls/c.json", "a//b", ".git/config"]
CREDENTIALS = {"key": ["api_key"], "token": ["oauth_token"], "login": ["subscription"], "ambient": ["ambient"], "gw": ["gateway"]}


# --- the code's side -------------------------------------------------------------------------


def _input(j: dict[str, Any]) -> ConfineInput:
    def paths(key: str) -> tuple[tuple[str, ...], ...]:
        return tuple(tuple(p) for p in j[key])

    def pairs(key: str) -> tuple[tuple[str, str], ...]:
        return tuple((a, b) for a, b in j[key])

    needs = j["needs"]
    return ConfineInput(
        agent=j["agent"],
        copy=tuple(j["copy"]),
        state=tuple(j["state"]),
        socket=tuple(j["socket"]),
        home=tuple(j["home"]),
        write=paths("write"),
        outputs=paths("outputs"),
        read_only=paths("readOnly"),
        tmp=tuple(j["tmp"]),
        proc=tuple(j["proc"]),
        dev=tuple(j["dev"]),
        links=tuple((tuple(a), tuple(b)) for a, b in j["links"]),
        workdir=tuple(j["workdir"]),
        hidden=paths("hidden"),
        system=paths("system"),
        worker_read=paths("workerRead"),
        kind_read=paths("kindRead"),
        mounts=tuple((tuple(a), tuple(b)) for a, b in j["mounts"]),
        add_ons=paths("addOns"),
        hide=paths("hide"),
        holes=paths("holes"),
        listable=paths("listable"),
        needs=Needs(
            install=tuple(render_path(tuple(p)) for p in needs["install"]),
            env=tuple((a, b) for a, b in needs["env"]),
            names=tuple(needs["names"]),
            secrets=tuple(render_path(tuple(p)) for p in needs["secrets"]),
        ),
        network=tuple(j["network"]),
        worker_network=tuple(j["workerNetwork"]),
        credential_env=pairs("credentialEnv"),
        pipeline_env=pairs("pipelineEnv"),
        run_env=pairs("runEnv"),
        port=j["port"],
    )


def _bind(b: Bind) -> list[Any]:
    """A mount as `[path, mode]`, and a link's target or a mount's source after them."""
    return [list(b.path), b.mode.value, *([list(b.target)] if b.mode in (Mode.LINK, Mode.MOUNTED) else [])]


def _plan(pl: Plan) -> dict[str, Any]:
    return {
        "binds": [_bind(b) for b in pl.binds],
        "rules": [[list(r.path), r.right.value] for r in pl.rules],
        "seccomp": list(pl.seccomp),
        "names": list(pl.names),
        "env": [[k, v] for k, v in pl.env],
        "namespaces": [n.value for n in pl.namespaces],
        "fds": list(pl.fds),
        "cwd": list(pl.cwd),
        "kinds": [k.value for k in pl.kinds()],
    }


def _compiled(answer: Plan | Missing | Misplaced) -> dict[str, Any]:
    match answer:
        case Missing(mechanisms=ms):
            return {"missing": [m.value for m in ms]}
        case Misplaced(a=a, b=b):
            return {"misplaced": [list(a), list(b)]}
        case Plan():
            return {"plan": _plan(answer)}


def _canary(answer: Plan | Missing | Misplaced, probe: tuple[str, ...], file: tuple[str, ...]) -> dict[str, Any]:
    """The canary's plan by what sets it apart from the launch's: its mounts, its names, the
    directories its Landlock rules let a process list, and the kinds of rule it uses, and those of
    its probe's."""
    if not isinstance(answer, Plan):
        return _compiled(answer)
    return {
        "binds": [_bind(b) for b in answer.binds],
        "names": list(answer.names),
        "lists": [list(r.path) for r in answer.rules if r.right.value == "list"],
        "kinds": [k.value for k in answer.kinds()],
        "probeKinds": [k.value for k in answer.probe(probe, file).kinds()],
    }


def _template_text(template: list[list[dict[str, str]]]) -> str:
    """A template of the scenario as the code reads it: text, a field in braces, a brace of the
    text doubled."""

    def piece(p: dict[str, str]) -> str:
        return "{" + p["field"] + "}" if "field" in p else p["lit"].replace("{", "{{").replace("}", "}}")

    return "/" + "/".join("".join(piece(p) for p in seg) for seg in template)


def _fill(j: dict[str, Any]) -> list[str] | None:
    filled = fill_path(_template_text(j["template"]), {"unit": j["unit"], "key": j["key"], "kind": j["kind"]})
    return None if filled is None else list(host_path(filled))


def _holes(j: dict[str, Any]) -> dict[str, Any]:
    """Of each template, whether it is a hole and whether it keeps clear of what is hidden, and
    what `fill_confinement` makes of them: the paths it shows as they are and its holes."""
    texts = [_template_text(t) for t in j["read"]]
    hide = ["/" + "/".join(h) for h in j["hide"]]
    values = {"unit": j["unit"], "key": j["key"], "kind": j["kind"]}
    holes = [any(is_hole(t, h) for h in hide) for t in texts]
    filled = [fill_path(t, values) for t in texts]
    split = None
    if all(f is not None for f in filled):
        split = [[list(host_path(f)) for f, hole in zip(filled, holes, strict=True) if not hole and f is not None]]
        split.append([list(host_path(f)) for f, hole in zip(filled, holes, strict=True) if hole and f is not None])
    return {
        "holes": holes,
        "clear": [[not clear_of_hide(t, hide, mount=False), not clear_of_hide(t, hide, mount=True)] for t in texts],
        "split": split,
    }


def _apart(j: dict[str, Any]) -> list[str] | None:
    """The first path a worker would refuse to show by device and inode (`refused_by_file`)."""
    table = {tuple(p): i for p, i in j["files"]}
    hide = [tuple(h) for h in j["hide"]]

    def ident(p: tuple[str, ...]) -> int:
        return table.get(tuple(p), 0)

    marks = {ident(h): h for h in hide}
    above = {ident(h[:n]): h[:n] for h in hide for n in range(len(h))}
    found = refused_by_file(ident, [tuple(p) for p in j["shown"]], {tuple(o) for o in j["holes"]}, marks, above)
    return None if found is None else list(found)


def _address(j: dict[str, list[int]]) -> Address:
    if "v4" in j:
        return ipaddress.IPv4Address(bytes(j["v4"]))
    return ipaddress.IPv6Address(b"".join(g.to_bytes(2, "big") for g in j["v6"]))


def _address_json(a: Address) -> dict[str, list[int]]:
    if isinstance(a, ipaddress.IPv4Address):
        return {"v4": list(a.packed)}
    return {"v6": [int.from_bytes(a.packed[i : i + 2], "big") for i in range(0, 16, 2)]}


def _ask(j: dict[str, Any]) -> Connect | Http | Other:
    if j["kind"] == "connect":
        return Connect(j["name"], j["port"])
    if j["kind"] == "http":
        return Http(j["name"], j["port"])
    return Other()


def _hello(j: dict[str, Any]) -> Hello:
    bwrap = Bwrap(j["bwrap"]) if j["bwrap"] in ("found", "setuid") else Bwrap.MISSING
    return Hello(j["os"], bwrap, tuple((item, outcome) for item, outcome in j["canary"]), root=j["root"])


def _why(why: Unconfining | None) -> Any:
    match why:
        case None:
            return None
        case NotLinux(os=os):
            return {"notLinux": os}
        case NoBwrap(seen=seen):
            return {"noBwrap": seen.value}
        case Root():
            return "root"
        case CanaryFailed(item=item):
            return {"canaryFailed": item}


def _problem(p: Problem) -> dict[str, Any]:
    match p:
        case Here(kind=k):
            return {"here": k}
        case Unconfinable(kind=k, route=route):
            return {"unconfinable": [k, list(route)]}
        case Unaccepted(kind=k, credential=c, type=t):
            return {"unaccepted": [k, c, t]}
        case Outside(kind=k, pattern=pattern):
            return {"outside": [k, pattern]}
        case Git(kind=k, pattern=pattern):
            return {"git": [k, pattern]}
        case Unoffered(kind=k, path=path):
            return {"unoffered": [k, path]}
        case UnderWorkdir(kind=k, path=path):
            return {"under_workdir": [k, path]}
        case MountOver(kind=k, mount=m, over=over):
            return {"mount_over": [k, m, over]}
        case MountGit(kind=k, mount=m):
            return {"mount_git": [k, m]}
        case Mixed(worker=w, kind=k):
            return {"mixed": [w, k]}
        case Unverified(worker=w, why=why):
            return {"unverified": [w, _why(why)]}


def _confinement(j: dict[str, Any]) -> Confinement:
    return Confinement(
        read=tuple(j["read"]), write=tuple(j["write"]), network=tuple(j["network"]), mount=dict(j["mount"]), hide=tuple(j["hide"])
    )


#: The hello of a worker the scenario gives none: one that confines.
DEFAULT_HELLO = Hello("linux", Bwrap.FOUND, tuple((p.item, p.expected[0]) for p in PROBES))


def _login(j: dict[str, Any] | None) -> Login | None:
    return None if j is None else Login(j["account"], j["fresh"])


def _copy(j: dict[str, Any]) -> LoginCopy:
    login = _login(j["login"])
    return login if j["kind"] == "login" and login is not None else j["kind"]


def _settle(j: dict[str, Any]) -> list[Any]:
    table: dict[str, Login | None] = {}
    for content, login in j["parse"]:
        table.setdefault(content, _login(login))
    after, outcome = settle_login(lambda c: table.get(c), j["placed"], j["source"], j["copy"])
    return [after, outcome.value]


def play(scenario: dict[str, Any]) -> dict[str, Any]:
    """Play `scenario` on `remote/confine.py`."""
    features = [Mechanism(m) for m in scenario["features"] if m in Mechanism._value2member_map_]
    given = _input(scenario["input"])
    eg = scenario["egress"]
    table = {}
    for name, addresses in eg["resolve"]:
        table.setdefault(name, [_address(a) for a in addresses])
    own = [_address(a) for a in eg["own"]]
    answers: list[Any] = []
    for ask in eg["asks"]:
        match egress(eg["names"], own, lambda name: table.get(name, []), _ask(ask)):
            case Pass(addresses=addresses):
                answers.append({"pass": [_address_json(a) for a in addresses]})
            case Refused(why=why):
                answers.append({"refused": why})
    hellos = [_hello(h) for h in scenario["hellos"]]
    facts_by: dict[tuple[str, str, str], dict[str, Any]] = {}
    for f in scenario["facts"]:
        facts_by.setdefault((f["agent"], f["model"], f["credential"]), f)
    facts = RouteFacts(
        confinable=lambda r: bool(facts_by.get((r.agent, r.model, r.credential), {}).get("confinable", False)),
        types=lambda r: facts_by.get((r.agent, r.model, r.credential), {}).get("types", []),
    )
    kinds = [
        KindSpec(
            name=k["name"],
            confinement=None if k["confinement"] is None else _confinement(k["confinement"]),
            worker=k["worker"],
            routes=tuple(Route(r["agent"], r["model"], r["credential"]) for r in k["routes"]),
            changes=tuple(k["changes"]),
            offered=tuple(k["offered"]),
            workdir=k["workdir"],
        )
        for k in scenario["kinds"]
    ]
    workers: dict[str, Hello] = {}
    for w, h in scenario["workers"]:
        workers.setdefault(w, _hello(h))
    s = scenario["sends"]
    read, excluded = set(s["read"]), set(s["excluded"])
    needed = [Shipped(n["copy"], n["source"]) for n in s["needed"]]
    walked = [(p, Shipped(f"cwd/{p}", s["root"] + p)) for p in s["paths"]]
    leaves = Leaves(tuple(s["leaves"]["left"]), s["leaves"]["call"], s["leaves"]["out"])

    def left(source: str) -> bool:
        return left_out(lambda d, p: bool(d) and p.startswith(f"{d}/"), lambda a, b: bool(a) and a == b, leaves, source)

    c = _confinement(s["confinement"])
    files: dict[str, str] = {}
    for path, digest in s["dir"]:
        files.setdefault(path, digest)
    copy = copy_of(read.__contains__, excluded.__contains__, c, files)
    tree = tuple(scenario["tree"])
    through = [
        through_no_link([(tuple(a), tuple(b)) for a, b in t["offered"]], tuple(t["written"]), tuple(t["real"])) for t in scenario["through"]
    ]
    return {
        "compile": _compiled(compile(features, given)),
        "canary": _canary(compile(features, given.canary(tree)), (*given.home, "probe"), (*tree, "p")),
        "egress": answers,
        "hellos": [{"why": _why(h.why()), "features": [m.value for m in h.features()]} for h in hellos],
        "check": [_problem(p) for p in check_problems(facts, kinds)],
        "start": [_problem(p) for p in start_problems(facts, kinds, lambda w: workers.get(w, DEFAULT_HELLO))],
        "within": [within_dir(p, d) for p, d in scenario["within"]],
        "coversGit": [covers_git(p) for p in scenario["coversGit"]],
        "keepsGitOut": [keeps_git_out(ps) for ps in scenario["keepsGitOut"]],
        "sends": [sends(read.__contains__, excluded.__contains__, c, p) for p in s["paths"]],
        "frame": [[f.copy, f.source] for f in frame(read.__contains__, excluded.__contains__, left, c, walked, needed)],
        "copy": [[p, copy.get(p)] for p in s["paths"]],
        "logins": [login_write_back(_login(c["source"]), _copy(c["copy"])).value for c in scenario["logins"]],
        "settles": [_settle(j) for j in scenario["settles"]],
        "assembled": [_compiled(compile(features, _input(j))) for j in scenario["assembled"]],
        "hidden": [hidden_at([tuple(h) for h in j["hide"]], [tuple(o) for o in j["holes"]], tuple(j["path"])) for j in scenario["hidden"]],
        "listings": [listing([Bind(tuple(q), Mode.READ_ONLY) for q in ps], tuple(p)) for ps, p in scenario["listings"]],
        "through": [None if t is None else list(t) for t in through],
        "fillable": [fillable(v) for v in scenario["fillable"]],
        "fills": [_fill(j) for j in scenario["fills"]],
        "holes": [_holes(j) for j in scenario["holes"]],
        "apart": [_apart(j) for j in scenario["apart"]],
        "parents": [declared_parent(p) for p in scenario["parents"]],
        "mayUnder": [may_under(a, b) for a, b in scenario["mayUnder"]],
        "globs": [as_glob(p) for p in scenario["globs"]],
    }


# --- scenarios -------------------------------------------------------------------------------


#: Links a plan makes again: at the root, and below it on the way to the worker's Python (one
#: beside the installation it leads into, one inside a shared path, which the mount shows as it is
#: and the plan refuses to make again).
LINKS = [
    [["bin"], ["usr", "bin"]],
    [["lib64"], ["lib", "x"]],
    [["sbin"], ["nowhere"]],
    [["opt", "py", "3.12"], ["usr", "py", "3.12.8"]],
    [["usr", "bin", "python3"], ["usr", "bin", "python3.12"]],
]


def _some[T](rng: random.Random, items: list[T], p: float = 0.5) -> list[T]:
    return [x for x in items if rng.random() < p]


def _path(rng: random.Random) -> list[str]:
    return [rng.choice(NAMES) for _ in range(rng.randint(1, 3))]


def _shipped(rng: random.Random) -> dict[str, str]:
    return {"copy": rng.choice(COPY_PLACES), "source": rng.choice(RUN_ROOTS) + rng.choice(SEND_PATHS)}


def _launch_input(rng: random.Random) -> dict[str, Any]:
    """A launch's input, its paths placed well but for one in three or so, which is moved over a
    few names so that it may meet another."""
    n = rng.choice(["1", "2"])
    given: dict[str, Any] = {
        "agent": rng.choice(AGENTS),
        "copy": ["h", "w", n],
        "write": [rng.choice([["src"], ["out", "u"], ["src", "a"]]) for _ in range(rng.randint(0, 2))],
        "outputs": [["out"]] if rng.random() < 0.5 else [],
        "readOnly": _some(rng, [["src", "r.py"], ["out", "in.json"], ["calls", "c.json"], ["tests"]]),
        "state": ["h", "s", n],
        "socket": ["h", "e", n],
        "tmp": ["tmp"],
        "proc": ["proc"],
        "dev": ["dev"],
        "links": _some(rng, LINKS, 0.4),
        "workdir": rng.choice([[], ["cwd"], ["cwd", "src"]]),
        "home": ["h"],
        "hidden": _some(rng, [["h", "records.json"], ["run"]], 0.7),
        "system": _some(rng, [["usr"], ["lib"], ["etc", "ssl"]], 0.7),
        "workerRead": _some(rng, [["opt", "tools"], ["data"]], 0.4),
        "kindRead": _some(rng, [["srv", "data"], ["opt", "libs", "x"]], 0.4),
        "mounts": _some(rng, MOUNTED, 0.4),
        "addOns": _some(rng, [["u", ".agent", "skills"], ["u", ".agent", "plugins"], ["dev", "plugin"]], 0.4),
        "hide": _some(rng, HIDE, 0.35),
        "holes": _some(rng, HOLES, 0.3),
        "listable": _some(rng, [["srv"], ["opt"], ["h"], ["srv", "data"]], 0.3),
        "needs": {
            "install": _some(rng, [["opt", "agent"], ["usr", "bin", "agent"]], 0.5),
            "env": _some(rng, [["AGENT_FLAG", "1"], ["NO_UPDATE", "1"]]),
            "names": _some(rng, ["api.example.com", "login.example.com"]),
            "secrets": _some(rng, [["u", ".agent", "auth.json"], ["u", ".agent", "skills", "token"], ["u", ".agent"]], 0.4),
        },
        "network": _some(rng, ["pypi.org", "*.example.org"]),
        "workerNetwork": _some(rng, ["mirror.internal"]),
        "credentialEnv": _some(rng, [["API_KEY", "k"]]),
        "pipelineEnv": _some(rng, [["STAGE", "test"], ["HOME", "/elsewhere"]]),
        "runEnv": _some(rng, [["CONTRAAGENT_RUN", "r1"], ["CONTRAAGENT_TASK", "t"], ["PATH", "/bin"], ["XCONTRAAGENT_", "x"]], 0.6),
        "port": rng.randint(0, 65535),
    }
    for _, source in given["mounts"]:  # the worker shows a mount's path at its own path too, but for one in five
        if rng.random() < 0.8 and source not in given["kindRead"]:
            given["kindRead"].append(source)
    for _ in range(rng.choice([0, 0, 1, 1, 2])):
        key = rng.choice(["copy", "state", "socket", "tmp", "proc", "dev", "home", "system", "hidden", "workerRead", "kindRead"])
        if key in ("system", "hidden", "workerRead", "kindRead"):
            given[key] = [*given[key], _path(rng)]
        else:
            given[key] = _path(rng)
    return given


def _hello_json(rng: random.Random) -> dict[str, Any]:
    canary: list[list[Any]] = []
    whole = rng.random() < 0.4
    for p in PROBES:
        roll = rng.random()
        if whole or roll < 0.8:
            canary.append([p.item, rng.choice(p.expected)])
        elif roll < 0.9:
            canary.append([p.item, rng.choice(["EACCES", "ok", "EPERM", "ENOENT", "?"])])
    if rng.random() < 0.2:
        canary.insert(0, [rng.choice(PROBES).item, "EIO"])  # the first outcome of an item counts
    if rng.random() < 0.2:
        canary.append([17, "ok"])
    if rng.random() < 0.3:
        rng.shuffle(canary)
    return {
        "os": rng.choices(["linux", "darwin", ""], [8, 1, 1])[0],
        "bwrap": rng.choices(["found", "missing", "setuid"], [8, 1, 1])[0],
        "root": rng.random() < 0.15,
        "canary": canary,
    }


def _route(rng: random.Random) -> dict[str, str]:
    credential = rng.choice([*CREDENTIALS, "pool"])
    return {"agent": rng.choice(["stub", "claude", "agy"]), "model": rng.choice(["m1", ""]), "credential": credential}


#: What a kind's `read` may name.
KIND_READ = ["tests/**", "!secrets/**", "/srv/data", "/opt/libsx", "/data/set/a", "/srv/{unit}/x", "!/srv/data/k", "/{key}"]


def _kept_clear(c: dict[str, Any]) -> dict[str, Any]:
    """A confinement's JSON with only the hidden paths a confinement may hide beside what it shows
    (`hide_problems`), so a `Confinement` can be built of it."""
    sources = [source for _, source in c["mount"]]
    hide = [h for h in c["hide"] if not hide_problems(c["read"], [h], sources)]
    return {**c, "hide": hide if not hide_problems(c["read"], hide, sources) else []}


def _kinds(rng: random.Random) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    kinds = []
    for n in range(rng.randint(1, 4)):
        confined = rng.random() < 0.6
        kinds.append(
            {
                "name": f"k{n + 1}",
                "confinement": _kept_clear(
                    {
                        "read": _some(
                            rng,
                            [
                                "tests/**",
                                "!secrets/**",
                                "/srv/data",
                                "/opt/libsx",
                                "/data/set/a",
                                "/srv/{unit}/x",
                                "!/srv/data/k",
                                "/{key}",
                            ],
                        ),
                        "write": _some(rng, DIRS, 0.25),
                        "network": _some(rng, ["pypi.org"]),
                        "mount": [[m, rng.choice(HOST_PATHS)] for m in _some(rng, MOUNTS, 0.15)],
                        "hide": _some(rng, ["/srv/data/k", "/opt/libsx/p"], 0.3),
                    }
                )
                if confined
                else None,
                "worker": rng.choice([None, "w1", "w1", "w2"]),
                "routes": [_route(rng) for _ in range(rng.randint(1, 3))],
                "changes": _some(rng, PATTERNS, 0.2),
                "offered": _some(rng, ["/srv", "/opt/libs/", "/data/set", "/"], 0.3),
                "workdir": rng.choice([None, "/home/dev/project", "/srv/data", "/data/", "/opt/libs"]),
            }
        )
    facts = []
    for k in kinds:
        for r in k["routes"]:
            types = CREDENTIALS.get(r["credential"]) or rng.choice([["api_key", "oauth_token"], ["api_key", "subscription"]])
            facts.append({**r, "confinable": r["agent"] == "stub" or rng.random() < 0.3, "types": types})
    return kinds, facts


def scenario(rng: random.Random) -> dict[str, Any]:
    """A random scenario of every part."""
    mechanisms = [m.value for m in Mechanism]
    features = mechanisms if rng.random() < 0.6 else _some(rng, mechanisms, 0.8)
    asks = [
        {"kind": rng.choices(["connect", "http", "other"], [6, 3, 1])[0], "name": rng.choice(ASK_NAMES), "port": rng.choice(PORTS)}
        for _ in range(rng.randint(1, 6))
    ]
    kinds, facts = _kinds(rng)
    paths = _some(rng, SEND_PATHS, 0.8)
    return {
        "tree": rng.choice([["t"], ["srv", "t"], ["h", "t"]]),
        "features": features,
        "input": _launch_input(rng),
        "egress": {
            "names": _some(rng, LIST_NAMES, 0.35),
            "own": _some(rng, OWN, 0.7),
            "resolve": [[name, [rng.choice(ADDRESSES) for _ in range(rng.choice([0, 1, 1, 2, 3]))]] for name in _some(rng, ASK_NAMES, 0.8)],
            "asks": asks,
        },
        "hellos": [_hello_json(rng) for _ in range(rng.randint(1, 2))],
        "kinds": kinds,
        "facts": facts,
        "workers": [[w, _hello_json(rng)] for w in _some(rng, ["w1", "w2"], 0.8)],
        "within": [[rng.choice(PATTERNS), rng.choice(DIRS)] for _ in range(rng.randint(1, 5))],
        "coversGit": _some(rng, PATTERNS, 0.3),
        "keepsGitOut": [_some(rng, PATTERNS, 0.2) for _ in range(rng.randint(1, 3))],
        "sends": {
            "read": _some(rng, SEND_PATHS, 0.3),
            "excluded": _some(rng, SEND_PATHS, 0.15),
            "confinement": {
                "read": [],
                "write": _some(rng, ["src", "./src/", "out/u", "", "a"], 0.3),
                "network": [],
                "mount": [],
                "hide": [],
            },
            "needed": [_shipped(rng) for _ in range(rng.randint(0, 4))],
            "root": rng.choice(RUN_ROOTS),
            "leaves": {
                "left": _some(rng, ["/w", "/w/.runs", "/w/plug", "/w/src/a.py"], 0.3),
                "call": rng.choice(["", "/w/.runs/r/calls/c.json", "/w/src/a.py"]),
                "out": rng.choice(["", "/w/.runs/r/out", "/w/plug"]),
            },
            "paths": paths,
            "dir": [[p, f"d{i}"] for i, p in enumerate(paths) if rng.random() < 0.8],
        },
        **_logins(rng),
        "assembled": [_assembled_input(rng) for _ in range(rng.randint(1, 3))],
        "hidden": [
            {"hide": _some(rng, HIDE, 0.5), "holes": _some(rng, HOLES, 0.5), "path": rng.choice(HOST_SEGMENTS)}
            for _ in range(rng.randint(1, 4))
        ],
        "listings": [[_some(rng, HOST_SEGMENTS, 0.4), rng.choice(HOST_SEGMENTS)] for _ in range(rng.randint(1, 3))],
        "through": [_through(rng) for _ in range(rng.randint(1, 4))],
        "fillable": _some(rng, VALUES, 0.4),
        "fills": [_fill_json(rng) for _ in range(rng.randint(1, 4))],
        "holes": [_holes_json(rng) for _ in range(rng.randint(1, 3))],
        "apart": [_apart_json(rng) for _ in range(rng.randint(1, 3))],
        "parents": _some(rng, TEMPLATE_TEXTS, 0.4),
        "mayUnder": [[rng.choice(DIRS), rng.choice(MOUNTS)] for _ in range(rng.randint(1, 4))],
        "globs": _some(rng, [*PATTERNS, "{kind}/{key}", "a{unit}b/{unit}"], 0.3),
    }


#: The paths of the host a kind hides, over a few names so that they lie under one another, and
#: holes, one entry below some of them or not.
HIDE: list[list[str]] = [["srv", "data"], ["srv", "data", "x", "y"], ["opt", "libs"], ["h", "w"], ["usr", "x"]]
HOLES: list[list[str]] = [["srv", "data", "x"], ["opt", "libs", "x"], ["srv", "data", "x", "y", "z"], ["srv", "q"]]
#: Paths of the host, some under others.
HOST_SEGMENTS = [["srv"], ["srv", "data"], ["srv", "data", "x"], ["srv", "data", "x", "y"], ["opt", "libs", "x"], ["h", "w", "1"], []]
#: Values of the task call, some that fit and some that do not.
VALUES = ["s1", "a b", "", ".", "..", "...", "a/b", "a\\b", "x\x00y", "tab\there", ".hidden", "a..", "ü", "{unit}", "*", "-x", "\x7f"]
VALUES += ["\x85", "a\x9fb", "\xa0"]
#: Templates as text, some naming fields.
TEMPLATE_TEXTS = ["/srv/{unit}/x", "/srv/data", "/{key}", "/a/b{kind}/c", "/srv/s-{unit}", "/a/{{b}}/c", "srv/{unit}", ""]


def _assembled_input(rng: random.Random) -> dict[str, Any]:
    """A launch's input whose own paths are placed well, with a kind that shows a project but hides
    its sessions (`p/s`) with a hole for one session, some of what the worker shows of it, and now
    and then a shared path of the system or the worker's `read` in or above a hidden path."""
    empty: dict[str, Any] = {"install": [], "env": [], "names": [], "secrets": []}
    return {
        "agent": "claude",
        "copy": ["h", "w", "1"],
        "write": [],
        "outputs": [],
        "readOnly": [],
        "state": ["h", "s", "1"],
        "socket": ["h", "e", "1"],
        "tmp": ["tmp"],
        "proc": ["proc"],
        "dev": ["dev"],
        "links": [],
        "workdir": [],
        "home": ["h"],
        "hidden": [["h", "records.json"]],
        "system": [["usr"], *([["p", "s", "s3"]] if rng.random() < 0.15 else [])],
        "workerRead": [["p", "s"]] if rng.random() < 0.1 else [],
        "kindRead": [
            *_some(rng, [["p", "src"], ["p", ".venv"], ["p", "s", "s1"]], 0.6),
            *_some(rng, [["p", "s", "s2"], ["p"], ["p", "s", "s1", "k"]], 0.1),
        ],
        "mounts": [],
        "addOns": [],
        "hide": [*_some(rng, [["p", "s"]], 0.8), *_some(rng, [["p", "s", "s1", "k"]], 0.15)],
        "holes": [*_some(rng, [["p", "s", "s1"]], 0.8), *_some(rng, [["p", "s", "s1", "k", "m"], ["p", "q"]], 0.1)],
        "listable": _some(rng, [["p"], ["p", "s"]], 0.6),
        "needs": empty,
        "network": [],
        "workerNetwork": [],
        "credentialEnv": [],
        "pipelineEnv": [],
        "runEnv": [],
        "port": 0,
    }


def _through(rng: random.Random) -> dict[str, Any]:
    offered = _some(rng, [[["srv"], ["srv"]], [["data"], ["mnt", "data"]], [["srv", "data"], ["srv", "data"]], [["opt"], ["opt"]]], 0.6)
    written = rng.choice([["srv", "data", "x"], ["data", "x"], ["srv", "..", "etc"], ["opt", "a"], ["etc"]])
    real = rng.choice([written, ["mnt", "data", "x"], ["srv", "other", "x"], ["etc"], [*written]])
    return {"offered": offered, "written": written, "real": real}


def _holes_json(rng: random.Random) -> dict[str, Any]:
    """Templates of paths of the host and hidden paths among them, of names with no brace."""
    segments = [
        [{"lit": "srv"}],
        [{"lit": "s"}],
        [{"lit": "x"}],
        [{"field": "unit"}],
        [{"field": "key"}],
        [{"lit": "s-"}, {"field": "kind"}],
    ]
    read = [[[{"lit": "srv"}], *(rng.choice(segments) for _ in range(rng.randint(0, 3)))] for _ in range(rng.randint(1, 4))]
    hide = _some(rng, [["srv"], ["srv", "s"], ["srv", "x"], ["srv", "s", "x"], ["srv", "srv"]], 0.4)
    return {"read": read, "hide": hide, "unit": rng.choice(["s", "x", "a"]), "key": rng.choice(["k", ".."]), "kind": "fix"}


def _apart_json(rng: random.Random) -> dict[str, Any]:
    """Paths of names `a`, `b`, `s`, some of which the worker observed as one file."""
    paths = [tuple(rng.choice("abs") for _ in range(rng.randint(1, 3))) for _ in range(8)]
    every = sorted({p[:n] for p in paths for n in range(len(p) + 1)})
    hide = _some(rng, paths, 0.25)
    holes = [(*h, "s") for h in _some(rng, hide, 0.5)]
    shown = _some(rng, [*paths, *holes], 0.5)
    return {
        "files": [[list(p), rng.randint(1, 12)] for p in every],
        "hide": [list(h) for h in hide],
        "holes": [list(o) for o in holes],
        "shown": [list(p) for p in shown],
    }


def _fill_json(rng: random.Random) -> dict[str, Any]:
    pieces = [{"lit": "srv"}, {"lit": "s-"}, {"lit": ".x"}, {"lit": "a{b"}, {"field": "unit"}, {"field": "key"}, {"field": "kind"}]
    template = [[rng.choice(pieces) for _ in range(rng.randint(1, 2))] for _ in range(rng.randint(1, 3))]
    for seg in template:  # a segment of the text is a name: not empty, not `.`, which the code would leave out
        if all("lit" in p for p in seg) and "".join(p["lit"] for p in seg) in ("", "."):
            seg.append({"lit": "n"})
    return {"template": template, "unit": rng.choice(VALUES), "key": rng.choice(VALUES), "kind": rng.choice(["fix", "a.b", ".."])}


ACCOUNTS = ["a", "a", "b", None]
CONTENTS = ["placed", "own", "refreshed", "theirs", "older", "junk"]


def _login_json(rng: random.Random) -> dict[str, Any]:
    return {"account": rng.choice(ACCOUNTS), "fresh": rng.randint(0, 3)}


def _copy_json(rng: random.Random) -> dict[str, Any]:
    kind = rng.choices(["unfit", "unchanged", "malformed", "login"], [1, 1, 1, 5])[0]
    return {"kind": kind, "login": _login_json(rng) if kind == "login" else None}


def _settle_json(rng: random.Random) -> dict[str, Any]:
    parse = [[c, None if rng.random() < 0.2 else _login_json(rng)] for c in _some(rng, CONTENTS, 0.8)]
    return {
        "parse": parse,
        "placed": rng.choice(CONTENTS),
        "source": rng.choice([*CONTENTS, None]),
        "copy": rng.choice([*CONTENTS, "placed", None]),
    }


def _logins(rng: random.Random) -> dict[str, Any]:
    return {
        "logins": [
            {"source": None if rng.random() < 0.15 else _login_json(rng), "copy": _copy_json(rng)} for _ in range(rng.randint(1, 6))
        ],
        "settles": [_settle_json(rng) for _ in range(rng.randint(1, 4))],
    }


def scenarios(seed: int, count: int) -> list[dict[str, Any]]:
    rng = random.Random(seed)
    return [scenario(rng) for _ in range(count)]


def _exe() -> Any:
    spec = importlib.util.spec_from_file_location("lean_exe", Path(__file__).with_name("exe.py"))
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


if __name__ == "__main__":
    _exe().rewrite(FILE, WHAT, scenarios(SEED, COUNT))
