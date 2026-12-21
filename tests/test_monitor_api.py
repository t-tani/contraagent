"""The monitor's HTTP contract: typed, published, compatible with the bundled UI, and local-only."""

import asyncio
import importlib.util
import json
import re
import shutil
from pathlib import Path

import pytest

pytest.importorskip("fastapi")
pytest.importorskip("sse_starlette")

from fastapi.testclient import TestClient
from pydantic import TypeAdapter

from contraagent._internal.cli import main as cli_main
from contraagent._internal.commandline import base_path
from contraagent._internal.monitor import api, core, server
from contraagent._internal.runs import emitted, layout
from contraagent._internal.runs.liveness import StaticLiveness, empty_snapshot
from contraagent._internal.runs.names import BadName, check_name
from contraagent.backends import normalize_stream_line
from contraagent.monitor import DirectorySource, Monitor, Panel


def client_for(monitor: Monitor, **kwargs) -> TestClient:
    return TestClient(server.create_app(monitor, **kwargs), base_url="http://127.0.0.1")


def raw(value) -> object:
    """What the core computed, as JSON: the wire before the contract existed."""
    return json.loads(json.dumps(value, default=str))


def test_every_endpoint_carries_what_the_core_computed(demo_runs):
    """The models are a description of the wire, not a change to it: each response
    equals the core's own dict (plus `api_version` on /api/info), so the bundled UI
    reads exactly what it read before."""
    mon = Monitor(demo_runs, panels={"notes": Panel(lambda r: {"run": r.id}, title="notes")})
    c = client_for(mon)
    info = c.get("/api/info").json()
    assert info == {"title": mon.title, "panels": raw(mon.panel_info()), "api_version": api.API_VERSION, "hosts": False}
    assert c.get("/api/runs").json() == raw(mon.runs())
    seen_streams = 0
    for run in [r["run"] for r in mon.runs()]:
        entries, total = mon.journal(run, 0)
        assert c.get(f"/api/runs/{run}/journal").json() == raw({"entries": entries, "total": total})
        for ep, want in (
            ("plan", mon.plan(run)),
            ("outputs", mon.outputs(run)),
            ("forecast", mon.forecast(run)),
            ("definitions", mon.definitions(run)),
            ("cursor", mon.cursor(run) or {}),
            ("procs", mon.procs(run)),
            ("panels/notes", mon.panel("notes", run)),
        ):
            assert c.get(f"/api/runs/{run}/{ep}").json() == raw(want), ep
        for key in {n["key"] for n in mon.plan(run)["nodes"]}:
            assert c.get(f"/api/runs/{run}/task/{key}").json() == raw(mon.task_detail(run, key))
        for key in sorted(n["key"] for n in mon.plan(run)["nodes"] if (demo_runs / run / layout.stream(n["key"])).exists()):
            page, total = mon.stream(run, key, 0)
            got = c.get(f"/api/runs/{run}/stream/{key}").json()
            assert got == raw({**page, "total": total})
            assert got["events"]
            seen_streams += 1
    assert seen_streams


def test_the_demo_transcripts_parse_as_their_declared_events(demo_runs):
    mon = Monitor(demo_runs)
    page = TypeAdapter(api.StreamPage)
    kinds = set()
    for f in sorted((demo_runs / "docs" / "streams").glob("*.stream.jsonl")):
        events = page.validate_python(mon.stream("docs", f.name.removesuffix(".stream.jsonl"), 0)[0]).events
        assert not [e for e in events if isinstance(e, api.OtherEvent)]
        kinds |= {type(e).__name__ for e in events}
    assert {"LaunchEvent", "MessageUpdateEvent", "ToolStartEvent", "ToolEndEvent"} <= kinds


OMP = [
    ({"type": "message_update", "assistantMessageEvent": {"type": "text_delta", "delta": "hi"}}, api.MessageUpdateEvent),
    ({"type": "tool_execution_start", "toolName": "bash", "args": {"command": "ls"}, "toolCallId": "c1"}, api.ToolStartEvent),
    ({"type": "tool_execution_update", "toolName": "bash", "args": {}, "toolCallId": "c1"}, api.ToolStartEvent),
    ({"type": "tool_execution_end", "toolName": "bash", "result": {"content": [{"text": "ok"}]}, "toolCallId": "c1"}, api.ToolEndEvent),
    (
        {
            "type": "message_end",
            "message": {"role": "assistant", "content": [{"type": "toolCall", "name": "read", "arguments": {"path": "a"}, "id": "c2"}]},
        },
        api.ToolCallEchoEvent,
    ),
    (
        {
            "type": "message_end",
            "message": {"role": "toolResult", "toolName": "read", "toolCallId": "c2", "content": [{"type": "text", "text": "x"}]},
        },
        api.ToolResultEchoEvent,
    ),
    ({"type": "message_end", "message": {"role": "custom", "content": [{"type": "text", "content": "note"}]}}, api.SessionLineEvent),
    ({"type": "message_end", "message": {"role": "assistant", "content": [{"type": "thinking", "thinking": "hm"}]}}, api.MessageEvent),
    ({"type": "message_start", "message": {"role": "user", "content": [{"type": "text", "text": "do it"}]}}, api.MessageEvent),
    ({"type": "turn_end", "message": {"content": [{"type": "thinking", "thinking": "done"}]}}, api.MessageEvent),
    ({"type": "auto_retry_start", "attempt": 2, "errorMessage": "429"}, api.RetryEvent),
    ({"type": "agent_start"}, api.OtherEvent),
    ({"type": "launch", "argv": ["omp"], "cwd": "/w", "prompt": "p", "ts": 1767225600.5}, api.LaunchEvent),
]
CLAUDE = [
    ({"type": "assistant", "message": {"content": [{"type": "text", "text": "hi"}]}}, api.MessageUpdateEvent),
    ({"type": "assistant", "message": {"content": [{"type": "thinking", "thinking": "hm"}]}}, api.MessageUpdateEvent),
    (
        {"type": "assistant", "message": {"content": [{"type": "tool_use", "name": "Bash", "id": "t1", "input": {"command": "ls"}}]}},
        api.ToolStartEvent,
    ),
    ({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "t1", "content": "ok"}]}}, api.ToolEndEvent),
    ({"type": "system", "subtype": "init", "model": "m"}, api.SessionLineEvent),
    ({"type": "rate_limit_event", "rate_limit_info": {"status": "allowed"}}, api.SessionLineEvent),
]


@pytest.mark.parametrize("format,raw_event,model", [("omp", e, m) for e, m in OMP] + [("claude", e, m) for e, m in CLAUDE])
def test_each_normalized_event_has_its_model(format, raw_event, model):
    [ev] = normalize_stream_line(format, json.dumps(raw_event))
    page = TypeAdapter(api.StreamPage)
    parsed = page.validate_python({"events": [ev], "total": 1, "behind": 0, "end": 1})
    assert type(parsed.events[0]) is model
    assert json.loads(page.dump_json(parsed, exclude_unset=True))["events"] == [ev]  # the wire is unchanged


def test_plain_text_and_custom_events_pass_through():
    [text] = normalize_stream_line("omp", "plain narration")
    odd = {"type": "message_update", "delta": None, "mine": 1}  # a custom normalizer's own idea
    parsed = TypeAdapter(api.StreamPage).validate_python({"events": [text, odd], "total": 2, "behind": 0, "end": 2})
    assert type(parsed.events[0]) is api.MessageUpdateEvent and type(parsed.events[1]) is api.OtherEvent
    assert parsed.model_dump(exclude_unset=True)["events"][1] == odd


def test_the_live_feed_says_when_the_journal_replay_is_over(demo_runs):
    """`ready` follows the first round: every journal row on disk, then every other view."""
    mon = Monitor(demo_runs)
    run = mon.runs()[0]["run"]

    async def first_round() -> list[dict[str, str]]:
        async def connected() -> bool:
            return False

        out = []
        async for msg in server.run_feed(mon, run, connected):
            out.append(msg)
            if msg["event"] == "ready":
                return out
        raise AssertionError("the feed ended")

    msgs = asyncio.run(asyncio.wait_for(first_round(), 30))
    names = [m["event"] for m in msgs]
    assert names.count("journal") == json.loads(msgs[-1]["data"])["journal"] == mon.journal(run)[1] > 0
    assert names.count("ready") == 1
    assert {"procs", "plan", "outputs", "forecast", "cursor"} <= set(names)


def test_the_committed_openapi_document_is_current():
    committed = server.OPENAPI_FILE.read_text(encoding="utf-8")
    assert committed == server.openapi_document(), (
        "openapi.json is stale: run `uv run contraagent monitor --openapi src/contraagent/_internal/monitor/openapi.json`"
    )


def test_the_contract_is_served_and_describes_the_live_feeds(tmp_path):
    c = client_for(Monitor(tmp_path))
    doc = c.get("/api/openapi.json").json()
    assert doc == json.loads(server.openapi_document())
    assert doc["info"]["version"] == api.API_VERSION == c.get("/api/info").json()["api_version"]
    sse = doc["paths"]["/events"]["get"]["responses"]["200"]["content"]["text/event-stream"]["schema"]
    assert sse == {"$ref": "#/components/schemas/RunEvent"}
    names = {m["$ref"].rsplit("/", 1)[-1] for m in doc["components"]["schemas"]["RunEvent"]["anyOf"]}
    assert names == {
        "JournalMessage",
        "ProcsMessage",
        "PlanMessage",
        "OutputsMessage",
        "ForecastMessage",
        "CursorMessage",
        "EmittedMessage",
        "NoticesMessage",
        "AsksMessage",
        "PanelMessage",
        "ReadyMessage",
    }
    assert "StreamMessage" in doc["components"]["schemas"]
    assert c.get("/api/docs").status_code == 404  # interactive docs are opt-in
    assert client_for(Monitor(tmp_path), docs=True).get("/api/docs").status_code == 200


def test_openapi_flag_writes_the_document(tmp_path):
    out = tmp_path / "openapi.json"
    assert cli_main(["monitor", "--openapi", str(out)]) == 0
    assert out.read_text(encoding="utf-8") == server.openapi_document()


# --- security ----------------------------------------------------------------


def test_no_other_origin_can_read_the_api(tmp_path):
    evil = {"Origin": "https://evil.example"}
    r = client_for(Monitor(tmp_path)).get("/api/runs", headers=evil)
    assert r.status_code == 200 and "access-control-allow-origin" not in r.headers
    dev = client_for(Monitor(tmp_path), cors_origins=["http://localhost:5173"])
    assert (
        dev.get("/api/runs", headers={"Origin": "http://localhost:5173"}).headers["access-control-allow-origin"] == "http://localhost:5173"
    )
    assert "access-control-allow-origin" not in dev.get("/api/runs", headers=evil).headers


def test_only_local_host_names_are_answered(tmp_path):
    app = server.create_app(Monitor(tmp_path))
    for base in ("http://127.0.0.1:8787", "http://localhost:8787", "http://[::1]:8787"):
        assert TestClient(app, base_url=base).get("/api/info").status_code == 200, base
    rebound = TestClient(app, base_url="http://attacker.example:8787")  # DNS rebinding: a page's own name
    assert rebound.get("/api/runs").status_code == 400
    assert rebound.get("/events?run=x").status_code == 400
    lan = server.create_app(Monitor(tmp_path), allowed_hosts=["box.lan"])
    assert TestClient(lan, base_url="http://box.lan").get("/api/info").status_code == 200


@pytest.fixture
def secret_layout(tmp_path):
    """runs/r1 is a real run; secret/ sits next to runs/ with files a traversal would read."""
    runs = tmp_path / "runs"
    (runs / "r1" / "streams").mkdir(parents=True)
    (runs / "r1" / "journal.jsonl").write_text("", encoding="utf-8", newline="\n")
    secret = tmp_path / "secret"
    (secret / "streams").mkdir(parents=True)
    row = {"ts": "t", "key": "leak", "kind": "k", "stop": "completed", "ok": True}
    (secret / "journal.jsonl").write_text(json.dumps(row) + "\n", encoding="utf-8", newline="\n")
    (secret / "streams" / "leak.stream.jsonl").write_text(
        '{"type":"launch","argv":["SECRET"],"cwd":"","prompt":""}\n', encoding="utf-8", newline="\n"
    )
    (runs / "r1" / "streams" / "ok.stream.jsonl").write_text("", encoding="utf-8", newline="\n")
    return runs


BAD_RUNS = ["..", ".hidden", "..%2Fsecret", "a..b", "%2E%2E"]


def test_traversal_is_refused_by_the_python_api(secret_layout):
    mon = Monitor(secret_layout)
    for call in (
        lambda: mon.stream("../secret", "leak", 0),
        lambda: mon.stream("r1", "../../secret/streams/leak", 0),
        lambda: mon.journal("../secret"),
        lambda: mon.plan("../secret"),
        lambda: mon.outputs(".."),
        lambda: mon.definitions(".."),
        lambda: mon.cursor("../secret"),
        lambda: mon.procs("../secret"),
        lambda: mon.task_detail("../secret", "leak"),
        lambda: mon.task_detail("r1", "../x"),
        lambda: mon.stream_size("r1", ".x"),
        lambda: mon.stream("r1", ".x", 0),
    ):
        with pytest.raises(ValueError):
            call()
    assert mon.stream("r1", "ok", 0)[0]["events"] == []
    assert mon.journal("r1") == ([], 0)


@pytest.mark.parametrize("bad", BAD_RUNS)
def test_traversal_is_refused_on_every_endpoint(secret_layout, bad):
    c = client_for(Monitor(secret_layout, panels={"p": lambda r: {"r": r.id}}))
    for ep in ("journal", "plan", "outputs", "definitions", "cursor", "procs", "task/leak", "stream/leak", "panels/p"):
        r = c.get(f"/api/runs/{bad}/{ep}")
        assert r.status_code == 404, (bad, ep, r.status_code)
        assert "SECRET" not in r.text and "leak" not in r.json().get("entries", [])
    assert c.get(f"/events?run={bad}").status_code == 404
    assert c.get(f"/events/stream?run={bad}&key=leak").status_code == 404


@pytest.mark.parametrize("bad", ["..%2F..%2Fsecret%2Fstreams%2Fleak", "..", ".leak", "a%2Fb", "x%5C..%5Cy"])
def test_traversal_through_a_task_key_is_refused(secret_layout, bad):
    c = client_for(Monitor(secret_layout))
    assert c.get(f"/events/stream?run=r1&key={bad}").status_code == 404
    for ep in ("stream", "task"):
        r = c.get(f"/api/runs/r1/{ep}/{bad}")
        assert r.status_code == 404 and "SECRET" not in r.text, (ep, bad)


def test_task_keys_keep_their_legitimate_characters():
    for key in ("python:prepare-alpha", "summarize-beta", "a_b.c@v2", "write_note-alpha"):
        assert check_name(key) == key
    for bad in ("", ".", "..", "a/b", "a\\b", "a..b", ".x", "a\0b", "a\nb"):
        with pytest.raises(BadName):
            check_name(bad)


# --- small items ---------------------------------------------------------------


def test_a_missing_extra_is_named_not_a_traceback(monkeypatch, capsys):
    real = importlib.util.find_spec
    monkeypatch.setattr(importlib.util, "find_spec", lambda name, *a: None if name == "uvicorn" else real(name, *a))
    assert cli_main(["monitor", "--runs-dir", "nowhere"]) == 2
    err = capsys.readouterr().err
    assert err.startswith("contraagent monitor: ") and "contraagent[monitor]" in err and "uvicorn" in err
    with pytest.raises(ModuleNotFoundError, match=r"contraagent\[monitor\]"):
        server.create_app(Monitor("nowhere"))


# --- under a base path (behind a reverse proxy) ---------------------------------------

#: Every URL the page names in an attribute or in its styles (a font).
PAGE_URLS = re.compile(r'\s(?:href|src)="([^"]*)"|url\(([^)]*)\)')


def test_without_a_base_path_the_page_is_served_as_built(tmp_path):
    page = client_for(Monitor(tmp_path)).get("/")
    assert page.status_code == 200
    assert page.content == (Path(server.STATIC) / "index.html").read_bytes()
    assert "<ca-monitor></ca-monitor>" in page.text


def test_under_a_base_path_the_page_names_it_in_every_url(tmp_path):
    c = client_for(Monitor(tmp_path), base_path="/monitor/")
    page = c.get("/")
    assert page.status_code == 200 and page.headers["content-type"].startswith("text/html")
    assert '<ca-monitor base-url="/monitor"></ca-monitor>' in page.text
    urls = [a or b for a, b in PAGE_URLS.findall(page.text)]
    assert {"/monitor/app.js", "/monitor/favicon.svg", "/monitor/favicon-32.png", "/monitor/apple-touch-icon.png"} <= set(urls)
    assert {"/monitor/plex-sans.woff2", "/monitor/plex-mono.woff2", "/monitor/plex-mono-semibold.woff2"} <= set(urls)
    assert all(u.startswith("/monitor/") for u in urls), urls
    # the proxy takes the base path off: the server answers each of them at /
    for url in urls:
        got = c.get(url.removeprefix("/monitor"))
        assert got.status_code == 200, url
        if url.endswith(".woff2"):
            assert got.headers["content-type"] == "font/woff2"
    assert c.get("/index.html").text == page.text
    assert c.get("/api/info").status_code == 200
    # and only there: a request that still carries the base path is a proxy that did not take it off
    for url in ("/monitor/api/info", "/monitor/api/runs", "/monitor/app.js", "/monitor/"):
        assert c.get(url).status_code == 404, url


def test_under_a_base_path_the_api_docs_name_it(tmp_path):
    c = client_for(Monitor(tmp_path), base_path="/tools/monitor", docs=True)
    assert c.get("/api/openapi.json").json()["servers"] == [{"url": "/tools/monitor"}]
    assert "'/tools/monitor/api/openapi.json'" in c.get("/api/docs").text
    # the committed contract names no base path
    assert "servers" not in json.loads(server.openapi_document())


def test_a_base_path_is_escaped_into_the_page():
    built = (Path(server.STATIC) / "index.html").read_text(encoding="utf-8")
    assert server.page(built, "") == built
    assert '<ca-monitor base-url="/a&quot;&lt;b"></ca-monitor>' in server.page(built, '/a"<b')


@pytest.mark.parametrize(
    ("value", "normal"),
    [("", ""), ("/", ""), ("/monitor", "/monitor"), ("/monitor/", "/monitor"), ("/a/b-c_d.e~f%20", "/a/b-c_d.e~f%20")],
)
def test_a_base_path_is_a_path_with_no_trailing_slash(tmp_path, value, normal):
    assert base_path(value) == normal


@pytest.mark.parametrize(
    ("value", "says"),
    [
        ("monitor", "starts with /"),
        ("https://example.com/monitor", "no scheme or host"),
        ("//example.com/monitor", "no scheme or host"),
        ("/a//b", "empty"),
        ("/a/../b", ".."),
        ('/a"b', "only letters"),
        ("/a b", "only letters"),
        ("/a?b", "only letters"),
        ("/a#b", "only letters"),
        ("/a<b>", "only letters"),
    ],
)
def test_a_base_path_that_is_not_a_path_is_refused(tmp_path, capsys, value, says):
    with pytest.raises(ValueError, match=says):
        server.create_app(Monitor(tmp_path), base_path=value)
    with pytest.raises(SystemExit) as exc:
        cli_main(["monitor", "--runs-dir", str(tmp_path), "--base-path", value])
    assert exc.value.code == 2
    err = capsys.readouterr().err
    assert "usage: contraagent monitor" in err and "argument --base-path" in err and says in err


def test_the_page_makes_no_third_party_requests():
    static = Path(server.STATIC)
    for f in static.iterdir():
        if f.suffix in (".png", ".woff2"):  # an image or a font requests nothing
            continue
        text = f.read_text(encoding="utf-8")
        assert "googleapis" not in text and "gstatic" not in text, f.name


def test_the_plan_shows_the_failed_task_and_nothing_after_it(demo_runs):
    """`prepare-zeta` raised at the await of zeta's review loop: its summary was never created."""
    state = {n["key"]: n["state"] for n in Monitor(demo_runs).plan("docs")["nodes"]}
    assert state["python:prepare-zeta"] == "failed"
    assert "summarize-zeta" not in state
    assert state["review-gamma"] == "done"  # failed twice, then succeeded
    assert state["python:report"] == "done"


def test_a_task_shows_every_param_it_was_given(demo_runs):
    """A value from an earlier task is a param too (the call file has it; the contract record keeps scalars only)."""
    io = Monitor(demo_runs).task_detail("docs", "summarize-delta")["io"]
    assert io["params"]["prepared"]["unit"] == "delta"
    assert Monitor(demo_runs).task_detail("docs", "python:report")["io"]["params"] == {}


def test_the_run_list_counts_tasks_as_the_run_page_does(demo_runs):
    """30 tasks: 28 done, 1 partial (score-epsilon), 1 failed (prepare-zeta); 32 journal rows."""
    row = next(r for r in Monitor(demo_runs).runs() if r["run"] == "docs")
    assert row["tasks"] == {
        "total": 30,
        "done": 28,
        "partial": 1,
        "failed": 1,
        "not_started": 0,
        "running": 0,
        "asked": 0,
        "waiting": 0,
        "not_run": 0,
        "skipped": 0,
        "cancelled": 0,
    }
    assert (row["attempts"], row["not_run"]) == (32, 0)


def test_a_python_task_kind_records_its_function(demo_runs):
    """A Python task's definition is its function: where it is, what it takes and returns, its source."""
    d = next(x for x in Monitor(demo_runs).definitions("docs") if x["kind"] == "prepare")
    assert d["executor"] == "python" and d["function"].endswith("prepare")
    assert d["signature"] == "prepare(unit: str) -> contraagent.docs.examples.demo.tasks.Prepared"
    assert d["output"] == "Prepared" and d["file"].endswith("tasks.py") and d["line"] > 0
    assert "checked description of the input" in d["doc"]
    assert d["files"][0]["text"].lstrip().startswith("@python_task")


def test_the_run_list_says_how_the_subscription_went(demo_runs):
    """The demo's stub reports a rising 5-hour utilization; the run keeps its first and last reading."""
    row = next(r for r in Monitor(demo_runs).runs() if r["run"] == "docs")
    [account] = row["quota"]  # the demo runs on one credential
    assert account["credential"] == "ambient"
    first, last = account["first"], account["last"]
    assert first["observed_at"] <= last["observed_at"] and first["five_hour_pct"] < last["five_hour_pct"]
    assert row["cost_usd"] > 0 and row["tokens"]["calls"] > 0


def test_utilization_is_kept_per_account():
    """Two subscriptions (a pool): each account's readings stay apart; the one closest to its weekly limit first."""
    from contraagent._internal.monitor.core import _first_last

    def r(cred, at, week):
        return {"credential": cred, "observed_at": f"2026-10-11T00:00:0{at}+00:00", "seven_day_pct": week, "five_hour_pct": 10.0}

    accounts = _first_last([r("sub-a", 1, 40.0), r("sub-b", 2, 70.0), r("sub-a", 3, 42.0), r("sub-b", 4, 75.0)])["quota"]
    assert [(a["credential"], a["first"]["seven_day_pct"], a["last"]["seven_day_pct"]) for a in accounts] == [
        ("sub-b", 70.0, 75.0),
        ("sub-a", 40.0, 42.0),
    ]


def test_a_text_output_is_shown_as_its_text(demo_runs):
    notes = [o for r in Monitor(demo_runs).outputs("docs")["contracts"] for o in r["outputs"] if o["path"].endswith(".md")]
    written = [o["file"]["content"] for o in notes if o["file"]["exists"]]
    assert written and all(isinstance(c, str) and c.startswith("# ") for c in written)


def test_a_unitless_python_task_has_the_same_unit_everywhere(demo_runs):
    mon = Monitor(demo_runs)
    record = next(r for r in mon.outputs("docs")["contracts"] if r["key"] == "python:report")
    row = next(r for r in mon.journal("docs")[0] if r["key"] == "python:report")
    assert record["unit"] == row["unit"] == ""


def test_the_tasks_a_task_was_given_from_are_upstream_of_it(demo_runs):
    mon = Monitor(demo_runs)
    io = mon.task_detail("docs", "python:report")["io"]
    # Given the outputs the flow received: each is upstream by the task that wrote it.
    upstream = {u["key"]: u for u in io["upstream"]}
    assert {"summarize-alpha", "revise-gamma"} <= set(upstream), upstream  # gamma's summary was revised
    assert "summarize-gamma" not in upstream
    assert upstream["summarize-alpha"]["outputs"][0]["path"].endswith("out/summarize/alpha.json")
    plan = {n["key"]: n for n in mon.plan("docs")["nodes"]}
    assert "revise-gamma" in plan["python:report"]["given_from"] and plan["python:report"]["after"] == []
    assert "python:report" in {d["key"] for d in mon.task_detail("docs", "revise-gamma")["io"]["downstream"]}


# --- flow calls and origins ----------------------------------------------------


@pytest.fixture(scope="module")
def review_run(tmp_path_factory):
    """The review example on the stub agent: unit b is revised once (review-b~2)."""
    from contraagent import Pipeline
    from contraagent.docs.examples.review import flow as example
    from contraagent.testing import StubAgent

    def verdict(launch):
        return {"approved": launch.unit != "b" or launch.key.endswith("~2"), "note": "more"}

    agent = StubAgent(
        {"summarize": lambda launch: {"unit": launch.unit, "points": ["p"]}, "revise": lambda launch: launch.params["summary"]}
        | {"review": verdict}
    )
    runs = tmp_path_factory.mktemp("review") / "runs"
    examples = Path(example.__file__).resolve().parents[1]  # the run's working directory holds the flow's file
    rep = Pipeline(None, runs_dir=runs, backends=agent.backends(), cwd=examples, progress=lambda line: None).run(
        example.docs, units=["a", "b"]
    )
    assert rep.ok, rep.failed
    return runs


def test_the_plan_carries_each_tasks_origin_and_the_flow_calls(review_run):
    plan = client_for(Monitor(review_run)).get("/api/runs/docs/plan").json()
    nodes = {n["key"]: n for n in plan["nodes"]}
    module = "contraagent.docs.examples.review.flow"
    second = nodes["review-b~2"]
    assert [f["function"] for f in second["flow"]] == [f"{module}.docs", f"{module}.review_loop"]
    assert {f["file"] for f in second["flow"]} == {"review/flow.py"}  # relative to the run's working directory
    [loop] = second["flow"][1]["loops"]
    assert loop["pass"] == 2 and loop["line"] < second["flow"][1]["line"] and second["flow"][0]["loops"] == []
    assert (second["created_from"], second["flow_call"]) == (["revise-b"], "0.2")
    assert nodes["python:report"]["flow_call"] == "0" and nodes["python:report"]["created_from"] == ["review-a", "review-b~2"]
    calls = plan["flow_calls"]
    assert [(c["id"], c["parent"], c["function"], c["state"], c["error"]) for c in calls] == [
        ("0", None, f"{module}.docs", "returned", None),
        ("0.1", "0", f"{module}.review_loop", "returned", None),
        ("0.2", "0", f"{module}.review_loop", "returned", None),
    ]
    assert calls[0]["flow"] == [] and [(f["function"], f["file"], f["loops"]) for f in calls[1]["flow"]] == [
        (f"{module}.docs", "review/flow.py", [])
    ]


def test_journal_rows_carry_the_fingerprint_and_flow_call(review_run):
    entries = client_for(Monitor(review_run)).get("/api/runs/docs/journal").json()["entries"]
    row = next(e for e in entries if e["key"] == "review-b~2")
    assert len(row["fingerprint"]) == 64 and row["flow_call"] == "0.2"


def test_a_file_outside_the_runs_working_directory_is_served_as_recorded(review_run, tmp_path):
    run = tmp_path / "docs"
    run.mkdir()
    for name in ("plan.jsonl", "flow_calls.jsonl", "journal.jsonl"):
        (run / name).write_text((review_run / "docs" / name).read_text(encoding="utf-8"), encoding="utf-8", newline="\n")
    (run / "run.json").write_text(json.dumps({"run_id": "docs", "cwd": str(tmp_path)}), encoding="utf-8", newline="\n")
    plan = Monitor(tmp_path).plan("docs", live={})
    files = {f["file"] for n in plan["nodes"] for f in n["flow"]} | {f["file"] for c in plan["flow_calls"] for f in c["flow"]}
    assert len(files) == 1 and Path(files.pop()).is_absolute()


def test_a_flow_call_that_raised_says_where_and_because_of_which_task(tmp_path):
    run = tmp_path / "stopped"
    run.mkdir()
    at = {"function": "flows.per_unit", "file": str(tmp_path / "flows.py"), "line": 12}
    rows = [
        {"ts": "2026-10-20T10:00:00+00:00", "id": "0", "event": "start", "parent": None, "function": "flows.top", "flow": []},
        {"ts": "2026-10-20T10:00:01+00:00", "id": "0", "event": "end", "state": "raised", "error": "TaskFailed: task step-a error"}
        | {"raised_at": at, "raised_by": "step-a"},
    ]
    (run / "flow_calls.jsonl").write_text("".join(json.dumps(r) + "\n" for r in rows), encoding="utf-8", newline="\n")
    (run / "run.json").write_text(json.dumps({"run_id": "stopped", "cwd": str(tmp_path)}), encoding="utf-8", newline="\n")
    [call] = client_for(Monitor(tmp_path)).get("/api/runs/stopped/plan").json()["flow_calls"]
    assert call["state"] == "raised" and call["raised_by"] == "step-a"
    assert call["raised_at"] == {"function": "flows.per_unit", "file": "flows.py", "line": 12}


def test_a_run_whose_tasks_no_flow_created_has_no_flow_call(tmp_path):
    run = tmp_path / "byhand"
    run.mkdir()
    (run / "plan.jsonl").write_text(
        json.dumps({"key": "a", "kind": "a", "unit": "", "after": [], "executor": "agent"}) + "\n", encoding="utf-8", newline="\n"
    )
    plan = client_for(Monitor(tmp_path)).get("/api/runs/byhand/plan").json()
    assert plan["flow_calls"] == [] and "flow_call" not in plan["nodes"][0]  # an origin field it never had is absent


def test_the_live_feed_sends_the_plan_when_a_flow_call_ends(review_run, tmp_path, monkeypatch):
    monkeypatch.setattr(server, "TICK_S", 0.01)
    run = tmp_path / "docs"
    run.mkdir()
    rows = (review_run / "docs" / "flow_calls.jsonl").read_text(encoding="utf-8").splitlines()
    starts = [r for r in rows if json.loads(r)["event"] == "start"]
    (run / "flow_calls.jsonl").write_text("\n".join(starts) + "\n", encoding="utf-8", newline="\n")
    (run / "plan.jsonl").write_text((review_run / "docs" / "plan.jsonl").read_text(encoding="utf-8"), encoding="utf-8", newline="\n")
    mon = Monitor(tmp_path)

    async def feed() -> list[str]:
        async def connected() -> bool:
            return False

        states: list[str] = []
        async for msg in server.run_feed(mon, "docs", connected):
            if msg["event"] == "plan":
                plan = json.loads(msg["data"])
                states.append(plan["flow_calls"][0]["state"])
                looped = next(n for n in plan["nodes"] if n["key"] == "review-b~2")
                assert looped["flow"][1]["loops"][0]["pass"] == 2  # the wire's name, as in plan.jsonl
            if msg["event"] == "ready":
                with open(run / "flow_calls.jsonl", "a", encoding="utf-8", newline="\n") as f:
                    f.write(json.dumps({"ts": "", "id": "0", "event": "end", "state": "raised", "error": "ValueError: no"}) + "\n")
            if len(states) == 2:
                return states
        raise AssertionError("the feed ended")

    assert asyncio.run(asyncio.wait_for(feed(), 30)) == ["running", "raised"]


def test_a_task_s_emitted_rows_and_notices_are_in_its_detail_and_come_by_the_run_feed(demo_runs, tmp_path, monkeypatch):
    """The detail holds the rows by life and the notices in the order of their log, a refused
    one at its place; the feed sends every row on connect and then only the new ones, and the
    notices whole whenever they change, none for a task whose log holds no notice."""
    monkeypatch.setattr(server, "TICK_S", 0.01)
    shutil.copytree(demo_runs / "docs", tmp_path / "docs")
    run, key = tmp_path / "docs", "review-gamma"
    call = run / "calls" / f"{key}.json"  # its kind emits rows
    call.write_text(json.dumps({**json.loads(call.read_text()), "emits": {"log": "", "json_schema": {}}}))
    (run / "emitted").mkdir()
    rows = run / "emitted" / "review-gamma.jsonl"
    rows.write_text(
        '{"life": 0, "began": true, "at": "2026-10-13T00:00:01+00:00"}\n'
        '{"life": 0, "seq": 0, "attempt": 0, "session": "0.a1", "row": {"id": "f1"}, "at": "2026-10-13T00:00:02+00:00"}\n'
        '{"life": 0, "ended": true, "count": 1, "at": "2026-10-13T00:00:03+00:00"}\n'
        '{"life": 1, "began": true, "at": "2026-10-14T00:00:01+00:00"}\n',
        newline="\n",
    )
    notices = run / "notices" / "review-gamma.jsonl"
    notices.parent.mkdir(exist_ok=True)
    notices.write_text(
        '{"sent": "Look at the tests too.", "at": "2026-10-13T00:00:02+00:00"}\n'
        '{"refused": "full", "text": "Stop.", "at": "2026-10-13T00:00:02+00:00"}\n'
        '{"sent": "Stop after f1.", "sender": "flow", "at": "2026-10-13T00:00:02+00:00"}\n'
        '{"handed": [0, 1], "session": "0.a1", "point": "turn", "at": "2026-10-13T00:00:04+00:00"}\n'
        '{"handed": [0], "session": "1.b2", "point": "start", "at": "2026-10-13T00:00:05+00:00"}\n',
        newline="\n",
    )
    (run / "notices" / "write-gamma.jsonl").write_text('{"closed": true}\n', newline="\n")
    # review-gamma runs again: the feed looks at its logs at every tick
    launch = {"pid": 1, "age_s": 1, "cmd": "", "full_cmd": "", "key": key, "kind": "review", "unit": "gamma"}
    launch |= {"role": "", "model": "", "plugin": ""}
    snap = empty_snapshot("docs", json.loads((run / "run.json").read_text()), True) | {"launches": [launch]}
    mon = Monitor(tmp_path, liveness=StaticLiveness(DirectorySource(tmp_path), live=["docs"], snapshots={"docs": snap}))
    detail = json.loads(client_for(mon).get(f"/api/runs/docs/task/{key}").text)
    assert [(life["life"], [r["row"] for r in life["rows"]], life["ended"], life["count"]) for life in detail["emitted"]] == [
        (0, [{"id": "f1"}], True, 1),
        (1, [], False, None),
    ]
    assert [
        (n["number"], n["sender"], n.get("refused"), [h["point"] for h in n["handed"]] if "handed" in n else None)
        for n in detail["notices"]
    ] == [
        (0, "person", None, ["turn", "start"]),
        (None, "flow", "full", None),
        (1, "flow", None, ["turn"]),
    ]
    assert mon.task_detail("docs", "write-gamma")["emitted"] == [] == mon.task_detail("docs", "write-gamma")["notices"]

    async def feed() -> list[tuple[str, dict]]:
        async def connected() -> bool:
            return False

        got: list[tuple[str, dict]] = []
        async for msg in server.run_feed(mon, "docs", connected):
            if msg["event"] in ("emitted", "notices"):
                got.append((msg["event"], json.loads(msg["data"])))
            if msg["event"] == "ready":
                with open(rows, "a", encoding="utf-8", newline="\n") as f:
                    f.write('{"life": 1, "seq": 0, "attempt": 0, "session": "0.c3", "row": {"id": "f9"}}\n')
                with open(notices, "a", encoding="utf-8", newline="\n") as f:
                    f.write('{"handed": [1], "session": "1.b2", "point": "final"}\n')
            if len(got) == 4:
                return got
        raise AssertionError("the feed ended")

    first_rows, first_notices, new_rows, new_notices = asyncio.run(asyncio.wait_for(feed(), 30))
    assert first_rows == ("emitted", {"key": key, "lives": detail["emitted"]})
    assert first_notices == ("notices", {"key": key, "notices": detail["notices"]})
    assert new_rows == (
        "emitted",
        {
            "key": key,
            "lives": [
                {
                    "life": 1,
                    "rows": [{"seq": 0, "attempt": 0, "session": "0.c3", "at": "", "row": {"id": "f9"}, "carried_from": None}],
                    "ended": False,
                    "count": None,
                }
            ],
        },
    )
    assert new_notices[0] == "notices" and [h["point"] for h in new_notices[1]["notices"][2]["handed"]] == ["turn", "final"]


def _lines(*rows: dict) -> str:
    return "".join(json.dumps(row) + "\n" for row in rows)


def test_a_task_s_questions_hold_their_answers_and_a_task_waits_for_one_while_the_run_lives(demo_runs, tmp_path, monkeypatch):
    """The detail holds each question with its answer: flow code's, handed to a session, one with
    no value, one refused and none yet; the notices leave the answers out. While the run lives, a
    task whose current life holds a question with no answer waits for it (plan state `asked`,
    counted as such), and the answer appended to its notices log ends the wait; the feed sends the
    questions whole on connect and again as the answer comes."""
    monkeypatch.setattr(server, "TICK_S", 0.01)
    monkeypatch.setattr(core, "TASK_LOGS_S", 0.0)
    shutil.copytree(demo_runs / "docs", tmp_path / "docs")
    run, key = tmp_path / "docs", "review-gamma"
    (run / "emitted").mkdir()
    asked = {"asked": True, "attempt": 0, "session": "0.a1"}
    (run / "emitted" / f"{key}.jsonl").write_text(
        _lines(
            {"life": 0, "began": True, "at": "2026-10-13T00:00:01+00:00"},
            {"life": 0, "number": 0, **asked, "question": {"command": "pytest"}, "at": "2026-10-13T00:00:02+00:00"},
            {"life": 0, "number": 1, **asked, "question": {"command": "ruff"}, "at": "2026-10-13T00:00:03+00:00"},
            {"life": 0, "number": 2, **asked, "question": {"command": "mypy"}, "at": "2026-10-13T00:00:04+00:00"},
            {"life": 0, "ended": True, "count": 0, "at": "2026-10-13T00:00:09+00:00"},
            {"life": 1, "began": True, "at": "2026-10-14T00:00:01+00:00"},
            {"life": 1, "number": 0, **asked, "question": {"command": "pytest"}, "at": "2026-10-14T00:00:02+00:00"},
        ),
        newline="\n",
    )
    log = run / "notices" / f"{key}.jsonl"
    log.parent.mkdir(exist_ok=True)
    log.write_text(
        _lines(
            {"sent": "Look at the tests too.", "at": "2026-10-13T00:00:02+00:00"},
            {"sent": '{"passed": true}', "sender": "flow", "answers": {"life": 0, "number": 0}, "at": "2026-10-13T00:00:05+00:00"},
            {"answered": 1, "session": "0.a1", "at": "2026-10-13T00:00:06+00:00"},
            {"sent": "no_reader", "sender": "flow", "answers": {"life": 0, "number": 1}, "at": "2026-10-13T00:00:07+00:00"},
            {"closed": True, "at": "2026-10-13T00:00:09+00:00"},
            {"refused": "ended", "text": '{"passed": false}', "answers": {"life": 0, "number": 2}, "at": "2026-10-13T00:00:10+00:00"},
            {"reopened": True, "at": "2026-10-14T00:00:01+00:00"},
        ),
        newline="\n",
    )
    snap = empty_snapshot("docs", json.loads((run / "run.json").read_text()), True)
    mon = Monitor(tmp_path, liveness=StaticLiveness(DirectorySource(tmp_path), live=["docs"], snapshots={"docs": snap}))
    detail = json.loads(client_for(mon).get(f"/api/runs/docs/task/{key}").text)
    assert [(n["number"], n["text"]) for n in detail["notices"]] == [(0, "Look at the tests too.")]
    handed = [{"session": "0.a1", "at": "2026-10-13T00:00:06+00:00"}]
    answers = [
        {"number": 1, "value": {"passed": True}, "no_value": None, "at": "2026-10-13T00:00:05+00:00", "handed": handed, "refused": None},
        {"number": 2, "value": None, "no_value": "no_reader", "at": "2026-10-13T00:00:07+00:00", "handed": [], "refused": None},
        {"number": None, "value": {"passed": False}, "no_value": None, "at": "2026-10-13T00:00:10+00:00", "handed": [], "refused": "ended"},
        None,
    ]
    assert [(q["life"], q["number"]) for q in detail["asks"]] == [(0, 0), (0, 1), (0, 2), (1, 0)]
    assert [q["answer"] for q in detail["asks"]] == answers
    assert detail["emitted"] == []  # its kind emits no rows: its call file says so
    assert mon.task_detail("docs", "write-gamma")["asks"] == []

    def state(m: Monitor) -> str:
        return next(n for n in m.plan("docs")["nodes"] if n["key"] == key)["state"]

    assert state(mon) == "asked"
    [row] = [r for r in mon.runs() if r["run"] == "docs"]
    [before] = [r for r in Monitor(demo_runs).runs() if r["run"] == "docs"]
    assert row["tasks"]["asked"] == 1 and row["tasks"]["done"] == before["tasks"]["done"] - 1
    assert state(Monitor(tmp_path, liveness=StaticLiveness(DirectorySource(tmp_path), live=[]))) == "done"  # the run does not live

    async def feed() -> tuple[list[dict], list[str]]:
        async def connected() -> bool:
            return False

        got: list[dict] = []
        states: list[str] = []
        async for msg in server.run_feed(mon, "docs", connected):
            if msg["event"] == "asks":
                got.append(json.loads(msg["data"]))
            if msg["event"] == "plan":
                states.append(next(n for n in json.loads(msg["data"])["nodes"] if n["key"] == key)["state"])
            if msg["event"] == "ready":
                with open(log, "a", encoding="utf-8", newline="\n") as f:
                    f.write(_lines({"sent": '{"passed": false}', "sender": "flow", "answers": {"life": 1, "number": 0}}))
            if len(got) == 2 and states[-1] == "done":
                return got, states
        raise AssertionError("the feed ended")

    got, states = asyncio.run(asyncio.wait_for(feed(), 30))
    assert got[0] == {"key": key, "asks": detail["asks"]}
    assert got[1]["asks"][3]["answer"] == {
        "number": 3,
        "value": {"passed": False},
        "no_value": None,
        "at": "",
        "handed": [],
        "refused": None,
    }
    assert states == ["asked", "done"]
    [row] = [r for r in mon.runs() if r["run"] == "docs"]
    assert row["tasks"]["asked"] == 0


def test_a_question_holds_its_place_among_the_rows_of_its_life(demo_runs, tmp_path, monkeypatch):
    """A question says how many rows of its life the task emitted before it (`after`): in the
    detail, and in the run feed when its line comes after the feed sent the rows before it."""
    monkeypatch.setattr(server, "TICK_S", 0.01)
    monkeypatch.setattr(core, "TASK_LOGS_S", 0.0)
    shutil.copytree(demo_runs / "docs", tmp_path / "docs")
    run, key = tmp_path / "docs", "review-gamma"
    call = run / "calls" / f"{key}.json"  # its kind emits rows
    call.write_text(json.dumps({**json.loads(call.read_text()), "emits": {"log": "", "json_schema": {}}}))
    (run / "emitted").mkdir()
    log = run / "emitted" / f"{key}.jsonl"
    journal = [json.loads(line) for line in (run / "journal.jsonl").read_text().splitlines()]
    attempt = 1 + max(r["attempt"] for r in journal if r["key"] == key)  # no journal row: the task waits for an answer
    by = {"attempt": attempt, "session": f"{attempt}.a1"}
    log.write_text(
        _lines(
            {"life": 0, "began": True},
            {"life": 0, "seq": 0, **by, "row": {"id": "f1"}},
            {"life": 0, "asked": True, "number": 0, **by, "question": {"command": "pytest"}},
            {"life": 0, "seq": 1, **by, "row": {"id": "f2"}},
        ),
        newline="\n",
    )
    snap = empty_snapshot("docs", json.loads((run / "run.json").read_text()), True)
    mon = Monitor(tmp_path, liveness=StaticLiveness(DirectorySource(tmp_path), live=["docs"], snapshots={"docs": snap}))
    assert [(q["number"], q["after"]) for q in mon.task_detail("docs", key)["asks"]] == [(0, 1)]

    async def feed() -> list[dict]:
        async def connected() -> bool:
            return False

        got: list[dict] = []
        async for msg in server.run_feed(mon, "docs", connected):
            if msg["event"] == "asks":
                got.append(json.loads(msg["data"]))
            if msg["event"] == "ready":
                with open(log, "a", encoding="utf-8", newline="\n") as f:
                    f.write(_lines({"life": 0, "asked": True, "number": 1, **by, "question": {"command": "ruff"}}))
            if len(got) == 2:
                return got
        raise AssertionError("the feed ended")

    got = asyncio.run(asyncio.wait_for(feed(), 30))
    assert [[(q["number"], q["after"]) for q in sent["asks"]] for sent in got] == [[(0, 1)], [(0, 1), (1, 2)]]


def test_the_run_feed_sends_a_notice_refused_to_a_task_that_ended(demo_runs, tmp_path, monkeypatch):
    """Flow code that sends a notice to a task that ended has it refused into the task's log,
    and the plan does not change: the feed of a live run sends it all the same, by a look at
    such logs at a slower rate (`ENDED_NOTICES_S`); a run that is not live has no such look."""
    monkeypatch.setattr(server, "TICK_S", 0.01)
    monkeypatch.setattr(core, "TASK_LOGS_S", 0.0)
    monkeypatch.setattr(core, "ENDED_NOTICES_S", 0.05)
    shutil.copytree(demo_runs / "docs", tmp_path / "docs")
    run, key = tmp_path / "docs", "summarize-alpha"
    log = run / "notices" / f"{key}.jsonl"
    log.parent.mkdir(exist_ok=True)
    log.write_text('{"closed": true, "at": "2026-10-13T00:00:01+00:00"}\n', newline="\n")
    refusal = '{"refused": "ended", "text": "Stop.", "at": "2026-10-13T00:00:02+00:00"}\n'
    snap = empty_snapshot("docs", json.loads((run / "run.json").read_text()), True)
    mon = Monitor(tmp_path, liveness=StaticLiveness(DirectorySource(tmp_path), live=["docs"], snapshots={"docs": snap}))
    assert next(n for n in mon.plan("docs")["nodes"] if n["key"] == key)["state"] == "done"

    async def feed() -> tuple[int, dict]:
        async def connected() -> bool:
            return False

        plans = 0
        async for msg in server.run_feed(mon, "docs", connected):
            plans += msg["event"] == "plan"
            if msg["event"] == "ready":
                with open(log, "a", encoding="utf-8", newline="\n") as f:
                    f.write(refusal)
            if msg["event"] == "notices":
                return plans, json.loads(msg["data"])
        raise AssertionError("the feed ended")

    plans, sent = asyncio.run(asyncio.wait_for(feed(), 30))
    assert plans == 1  # sent on connect only: the plan did not change
    assert sent["key"] == key
    assert [(n["number"], n["sender"], n["text"], n["refused"]) for n in sent["notices"]] == [(None, "flow", "Stop.", "ended")]

    stopped = Monitor(tmp_path, liveness=StaticLiveness(DirectorySource(tmp_path), live=[]))
    before = dict((name, size) for _, name, size in stopped._task_logs("docs"))
    with open(log, "a", encoding="utf-8", newline="\n") as f:
        f.write(refusal)
    assert dict((name, size) for _, name, size in stopped._task_logs("docs")) == before  # the plan alone says when to look


def test_a_notice_of_flow_code_carries_its_id_and_what_became_of_it(demo_runs, tmp_path):
    """Each notice of flow code carries its id, a name flow code gave it or its position, and its
    outcome as `await sent` reads it: `handed` once a session took it, `untaken` once its life ended
    first, its refusal (an id sent again with another text, `reused`), null while its life goes on;
    a person's has neither."""
    shutil.copytree(demo_runs / "docs", tmp_path / "docs")
    run, key = tmp_path / "docs", "summarize-alpha"
    log = run / "notices" / f"{key}.jsonl"
    log.parent.mkdir(exist_ok=True)
    log.write_text(
        _lines(
            {"sent": "Look at f1.", "sender": "flow", "id": "f1"},
            {"sent": "Look at the tests too."},
            {"refused": "reused", "text": "Look at f2.", "id": "f1"},
            {"sent": "Stop after f2.", "sender": "flow", "id": {"call": "0.1", "number": 0}},
            {"handed": [1, 2], "session": "0.a1", "point": "turn"},
            {"closed": True},
            {"reopened": True},
            {"sent": "Look at f1.", "sender": "flow", "id": "f1"},
        ),
        newline="\n",
    )
    detail = json.loads(client_for(Monitor(tmp_path)).get(f"/api/runs/docs/task/{key}").text)
    assert [(n["number"], n["sender"], n["life"], n["id"], n["outcome"]) for n in detail["notices"]] == [
        (0, "flow", 0, "f1", "untaken"),
        (1, "person", 0, None, None),
        (None, "flow", 0, "f1", "reused"),
        (2, "flow", 0, {"call": "0.1", "number": 0}, "handed"),
        (3, "flow", 1, "f1", None),
    ]
    assert detail["notices"][2]["refused"] == "reused"


def test_a_task_detail_is_one_task_key(demo_runs):
    """Two passes of one task are two tasks: review-gamma's detail holds none of review-gamma~2's rows."""
    mon = Monitor(demo_runs)
    first, second = mon.task_detail("docs", "review-gamma"), mon.task_detail("docs", "review-gamma~2")
    assert first["rows"] and {r["key"] for r in first["rows"]} == {"review-gamma"}
    assert second["rows"] and {r["key"] for r in second["rows"]} == {"review-gamma~2"}
    assert first["definition"]["kind"] == second["definition"]["kind"] == "review"


def test_a_pipelines_own_journal_columns_are_named_and_passed_through(tmp_path):
    """`Run(row_extras=)` columns reach the API as written, and the run and the task name them."""
    d = tmp_path / "r1"
    d.mkdir()
    done = {"kind": "write", "stop": "completed", "ok": True}
    rows = [
        {"ts": "2026-10-14T00:00:00+00:00", "key": "write-a", **done, "effect": "new"},
        {"ts": "2026-10-14T00:01:00+00:00", "key": "write-b", **done, "effect": "updated", "lines": 3},
    ]
    (d / "journal.jsonl").write_text("".join(json.dumps(r) + "\n" for r in rows), encoding="utf-8", newline="\n")
    client = client_for(Monitor(tmp_path))
    [summary] = client.get("/api/runs").json()
    assert summary["row_extras"] == ["effect", "lines"]
    page = client.get("/api/runs/r1/journal").json()
    assert [e.get("effect") for e in page["entries"]] == ["new", "updated"] and page["entries"][1]["lines"] == 3
    detail = client.get("/api/runs/r1/task/write-b").json()
    assert detail["row_extras"] == ["effect", "lines"]
    assert client.get("/api/runs/r1/task/write-a").json()["row_extras"] == ["effect"]


def test_a_carried_row_names_the_life_it_came_from():
    """A row a carry copied into a later life names the life it came from (`carried_from`); a row a
    session emitted names none."""
    rows = [
        {"life": 0, "began": True, "fingerprint": "f"},
        {"life": 0, "seq": 0, "attempt": 0, "session": "0.a", "row": {"id": "f1"}, "at": "t0"},
        {"life": 1, "began": True, "fingerprint": "f"},
        {"life": 1, "seq": 0, "attempt": 0, "session": "0.a", "row": {"id": "f1"}, "from": 0, "at": "t1"},
        {"life": 1, "seq": 1, "attempt": 0, "session": "0.b", "row": {"id": "f2"}, "at": "t2"},
    ]
    lives = core.emitted_lives(emitted.parse(rows))
    assert [[r["carried_from"] for r in life["rows"]] for life in lives] == [[None], [0, None]]
    for life in lives:
        api.EmittedLife.model_validate(life)
