"""The documentation installed with the package: its index and its examples.

The examples are the documentation's code: they run here, so they cannot go stale.
"""

import inspect
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

import contraagent
from contraagent import CheckReport
from contraagent._internal import docs
from contraagent._internal.cli import main
from contraagent._internal.runs import layout
from contraagent.backends import ClaudeBackend, OmpBackend
from contraagent.config import PipelineConfig
from contraagent.engine import RoutingPlan
from contraagent.plugins import Plugin

EXAMPLES = docs.DIR / "examples"


def test_the_index_lists_every_topic_and_nothing_else():
    listed = {t.name for t in docs.topics()}
    assert listed == {p.stem for p in docs.DIR.glob("*.md")} - {"README"}
    assert all(t.path.is_file() and t.summary for t in docs.topics())


def test_every_relative_link_resolves():
    for page in docs.DIR.glob("*.md"):
        for target in re.findall(r"\]\(([^)#:]+)(?:#[^)]*)?\)", page.read_text(encoding="utf-8")):
            assert (page.parent / target).exists(), f"{page.name}: {target}"


def _resolve(path: str) -> tuple[str, list[str]]:
    """The longest importable module a dotted path starts with, and the names after it,
    each an attribute of the one before."""
    import importlib

    parts = path.split(".")
    for i in range(len(parts), 0, -1):
        try:
            obj = importlib.import_module(".".join(parts[:i]))
        except ImportError:
            continue
        for name in parts[i:]:
            obj = getattr(obj, name)
        return ".".join(parts[:i]), parts[i:]
    raise ImportError(path)


def test_the_topics_name_public_paths_only():
    """A topic names a public module or object, never a file or module of `_internal`
    (but compatibility.md, which says it is not public); every dotted `contraagent.` path
    in code resolves, through a public module and a name in its `__all__`."""
    import importlib

    for page in docs.DIR.glob("*.md"):
        text = page.read_text(encoding="utf-8")
        if page.name != "compatibility.md":
            assert "_internal" not in text, f"{page.name} names _internal"
        for code in re.findall(r"`([^`\n]+)`", text):
            for path in re.findall(r"\bcontraagent(?:\.[A-Za-z_]\w*)+", code):
                if path == "contraagent._internal" and page.name == "compatibility.md":
                    continue
                try:
                    module, names = _resolve(path)
                except (ImportError, AttributeError):
                    pytest.fail(f"{page.name}: `{path}` names nothing")
                public = getattr(importlib.import_module(module), "__all__", None)
                assert "_internal" not in module, f"{page.name}: `{path}` is not public"
                assert not names or public is None or names[0] in public, f"{page.name}: `{path}` is not in {module}.__all__"


def test_the_examples_import_public_modules_only():
    import ast

    for file in EXAMPLES.rglob("*.py"):
        for node in ast.walk(ast.parse(file.read_text(encoding="utf-8"))):
            names = (
                [a.name for a in node.names]
                if isinstance(node, ast.Import)
                else [node.module or ""]
                if isinstance(node, ast.ImportFrom)
                else []
            )
            assert not [n for n in names if "_internal" in n], f"{file.relative_to(EXAMPLES)} imports _internal"


def test_a_topic_is_printed_and_an_unknown_one_named(capsys):
    assert main(["docs", "testing"]) == 0
    assert capsys.readouterr().out.startswith("# Checking and testing")
    assert main(["docs", "nope"]) == 1
    assert "the topics: tutorial, guide, concepts" in capsys.readouterr().err


def test_each_name_a_topic_points_to_has_a_reference():
    """A topic points to the exact rules as `contraagent docs <name>`: each such name that is
    no topic is a public name, whose reference that command prints."""
    topics = {t.name for t in docs.topics()}
    for page in docs.DIR.glob("*.md"):
        for name in re.findall(r"`contraagent docs ([A-Za-z_][\w.]*)`", page.read_text(encoding="utf-8")):
            if name not in topics:
                try:
                    docs.reference(name)
                except docs.DocsError:
                    pytest.fail(f"{page.name}: `contraagent docs {name}` names no topic and no public name")


def test_a_public_name_prints_its_signature_and_docstring(capsys):
    """`contraagent docs <name>` is the reference the topics point to: a bare name, a member,
    a dotted path and a module; a class shows its fields and its members' docstrings."""
    assert main(["docs", "agent_task"]) == 0
    out = capsys.readouterr().out
    assert out.startswith("contraagent.agent_task(kind: str, *, output: Any = None")
    assert inspect.getdoc(contraagent.agent_task) in out
    assert main(["docs", "Pending.cancel"]) == 0
    assert capsys.readouterr().out.startswith("contraagent.Pending.cancel(self, reason: str) -> bool\n\nCancel the task")
    assert main(["docs", "contraagent.config.TaskTable"]) == 0
    out = capsys.readouterr().out
    assert out.startswith("class contraagent.config.TaskTable\n") and "\n  max_turns: int\n" in out
    assert main(["docs", "Pending"]) == 0
    assert "\n  cancel(self, reason: str) -> bool\n      Cancel the task" in capsys.readouterr().out
    assert main(["docs", "contraagent.testing"]) == 0
    assert capsys.readouterr().out.startswith("module contraagent.testing\n")
    assert main(["docs", "TaskTable.nope"]) == 1
    assert "no topic or public name 'TaskTable.nope'" in capsys.readouterr().err


def test_the_pointer_names_the_commands_it_points_to(capsys):
    assert main(["docs", "--pointer"]) == 0
    out = capsys.readouterr().out
    assert out == docs.POINTER and "`contraagent docs`" in out and "`contraagent check`" in out
    # what to read first and the loop that checks a pipeline, each a topic that exists
    assert "Read `guide`, then `tutorial`." in out and "--stub" in out and "StubAgent" in out
    assert {"guide", "tutorial", "testing"} <= {t.name for t in docs.topics()}
    # for any coding agent: no agent's name and no instruction file of one
    for name in ("Claude", "CLAUDE.md", "AGENTS.md", "Codex", "opencode", "omp", " pi "):
        assert name not in out


def test_check_errors_name_topics_that_exist():
    report = CheckReport()
    report.add("routing", ["routing: x"])
    assert "read: (contraagent docs routing)" in str(report)
    names = {t.name for t in docs.topics()}
    source = (docs.DIR.parent / "_internal" / "pipeline" / "check.py").read_text(encoding="utf-8")
    assert set(re.findall(r'\.add\("(\w+)"', source)) <= names


def test_the_reference_config_builds_a_routing_plan():
    config = PipelineConfig.load(EXAMPLES / "reference" / "pipeline.toml")
    backends = {"claude": ClaudeBackend(base_env={}), "omp": OmpBackend(base_env={})}
    kinds = ["summarize", "analyze", "research", "review-python", "review-go"]
    bases = {"review-python": "review", "review-go": "review"}
    plan = RoutingPlan.build(config, kinds, backends, bases=bases, requirements={"analyze": ["zdr"]})
    assert [(plan.configs[k].model, plan.configs[k].timeout_s) for k in ("review-python", "review-go")] == [
        ("claude-sonnet-5-5", 600),
        ("claude-opus-5-5", 900),
    ]
    assert plan.configs["analyze"].credential == "zdr" and plan.configs["summarize"].max_turns == 20
    assert [str(r) for r in plan.routers["research"].routes] == [
        "claude/claude-sonnet-5-5@subs",
        "omp/litellm/claude-sonnet-5-5@company-gateway",
        "claude/claude-opus-5-5@subs",
    ]
    assert [r.stops for r in plan.routers["research"].routes[1:]] == [("rate_limited", "api_error", "auth_failed"), ("refused",)]
    assert plan.credentials["subs"].members == ("token-a", "token-b")
    assert str(plan.routers["summarize"].routes[-1]) == "omp/opencode-go/glm-5.3"  # [[defaults.fallbacks]]
    assert config.table("report")["title"] == "Weekly summary"  # [pipeline.report]


def test_the_security_config_checks_on_its_flow(capsys):
    """`contraagent check --config` on the security example: three hops, three coding agents.
    `--stub`, so the host's own model lists (opencode's, Codex's) do not decide it."""
    flow, config = EXAMPLES / "security" / "flow.py", EXAMPLES / "security" / "pipeline.toml"
    args = ["check", f"{flow}:audit_all", "--config", str(config), "--stub", "--kwargs", '{"modules": ["auth"]}']
    assert main(args) == 0
    out = capsys.readouterr().out
    assert "audit: claude/claude-opus-5-5" in out and "credential=anthropic-key" in out
    assert "codex/gpt-6.1-sol@openai-key then opencode/opencode-go/deepseek-v4.1-flash@opencode-go" in out


def test_the_workers_example_runs_the_kinds_it_cannot_confine_on_a_second_worker():
    """`contraagent check` on the two workers of `examples/workers`: no worker mixes a confined
    kind with another, `review` is confined on `confined` and `exercise` runs on `open`, and the
    flow passes no task the seed, which `hold_out` reads in the run's own process."""
    from contraagent import Pipeline
    from contraagent.docs.examples.workers import flow
    from contraagent.testing import StubAgent

    pipeline = Pipeline(EXAMPLES / "workers" / "pipeline.toml", backends=StubAgent().backends())
    report = pipeline.check(flow.check_all, units=["alpha", "beta", "gamma"])
    assert report.ok, report.errors
    assert sorted(report.workers) == ["confined", "open"] and report.confined_workers == ["confined"]
    configs = pipeline.config.task_tables([])
    assert (configs["review"]["worker"], configs["exercise"]["worker"]) == ("confined", "open")
    assert "confinement" in configs["review"] and "confinement" not in configs["exercise"]
    assert flow.hold_out.executor == "python" and flow.SEED.is_relative_to(Path.home())


def test_a_refusal_moves_only_that_task_along_the_security_chain(tmp_path):
    """What the README's diagram draws: a refused task takes hop 2, then hop 3, and is
    never launched on the same route again; the other tasks stay on hop 1."""
    from contraagent import Pipeline
    from contraagent.backends import Stop
    from contraagent.docs.examples.security import flow
    from contraagent.testing import StubAgent, fails

    refused = fails(Stop.REFUSED, "the provider declined the request")
    findings = {"findings": []}
    agent = StubAgent(
        {
            "audit-upload": lambda launch: refused if launch.model == "claude-opus-5-5" else findings,
            "audit-exploit": refused,
            "audit": findings,
        }
    )
    pipeline = Pipeline(EXAMPLES / "security" / "pipeline.toml", runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path)
    report = pipeline.run(flow.audit_all, modules=["auth", "upload", "exploit"])
    rows = {r["key"]: r for r in map(json.loads, (report.run_dir / "journal.jsonl").read_text(encoding="utf-8").splitlines())}
    assert len(rows) == 3  # one attempt each: a refusal is not retried
    hops = {key: [(h["agent"], h["model"], h["stop"]) for h in row["hops"]] for key, row in rows.items()}
    assert hops["audit-auth"] == [("claude", "claude-opus-5-5", "completed")]
    assert hops["audit-upload"] == [("claude", "claude-opus-5-5", "refused"), ("codex", "gpt-6.1-sol", "completed")]
    assert rows["audit-upload"]["stop"] == "completed" and rows["audit-upload"]["credential"] == "openai-key"
    refusal = "safeguard refusal on hop 1/3 claude/claude-opus-5-5@anthropic-key (the provider declined the request)"
    assert rows["audit-upload"]["reason"].startswith(refusal)
    assert hops["audit-exploit"] == [
        ("claude", "claude-opus-5-5", "refused"),
        ("codex", "gpt-6.1-sol", "refused"),
        ("opencode", "opencode-go/deepseek-v4.1-flash", "refused"),
    ]
    assert rows["audit-exploit"]["stop"] == "refused" and not report.results["audit-exploit"].ok
    assert [launch.model for launch in agent.launches_of("audit-auth")] == ["claude-opus-5-5"]


def test_the_credentials_example_runs_the_restricted_document_as_its_call_s_credential(tmp_path, capsys):
    """The routing topic's example: the document in `RESTRICTED` runs as `company` on the
    primary and, after a 429, on the failover hop; the other runs as the kind's `team`."""
    from contraagent import Pipeline
    from contraagent.docs.examples.credentials import flow
    from contraagent.testing import StubAgent, rate_limited

    path, config = EXAMPLES / "credentials" / "flow.py", EXAMPLES / "credentials" / "pipeline.toml"
    assert (
        main(["check", f"{path}:summarize_all", "--config", str(config), "--stub", "--kwargs", '{"documents": ["plan", "contract"]}']) == 0
    )
    assert "summarize: claude/claude-opus-5-5" in capsys.readouterr().out
    summary = {"text": "a summary"}
    agent = StubAgent(
        {"summarize-contract": lambda launch: rate_limited() if launch.model == "claude-opus-5-5" else summary, "summarize": summary}
    )
    pipeline = Pipeline(config, runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path)
    report = pipeline.run(flow.summarize_all, documents=["plan", "contract"])
    assert report.ok, report.failed
    rows = {r["key"]: r for r in map(json.loads, (report.run_dir / "journal.jsonl").read_text(encoding="utf-8").splitlines())}
    assert [(h["model"], h["credential"]) for h in rows["summarize-contract"]["hops"]] == [
        ("claude-opus-5-5", "company"),
        ("claude-sonnet-5-5", "company"),
    ]
    assert [(h["model"], h["credential"]) for h in rows["summarize-plan"]["hops"]] == [("claude-opus-5-5", "team")]


def test_the_demo_check_counts_no_slow_step_for_contraagents_own_work(monkeypatch, caplog):
    """A slow step is flow code's own time (`FlowLoop.slow_s`): the work contraagent does for
    a task call is left out, however long it takes (on a busy machine, a cold process). Here
    each task call takes ten seconds of contraagent's work, on the flow loop's clock."""
    import time
    from types import SimpleNamespace

    from contraagent import Pipeline
    from contraagent._internal.dispatch import flowloop
    from contraagent._internal.pipeline import origin
    from contraagent.docs.examples.demo.tasks import docs as demo_flow
    from contraagent.testing import StubAgent

    offset = [0.0]
    monkeypatch.setattr(flowloop, "time", SimpleNamespace(monotonic=lambda: time.monotonic() + offset[0]))
    frames_here = origin.frames_here

    def slow_frames_here(*args, **kwargs):
        offset[0] += 10.0
        return frames_here(*args, **kwargs)

    monkeypatch.setattr(origin, "frames_here", slow_frames_here)
    with caplog.at_level("WARNING", logger="contraagent"):
        report = Pipeline(EXAMPLES / "demo" / "pipeline.toml", backends=StubAgent().backends()).check(demo_flow, units=["alpha", "beta"])
    assert report.ok, report
    assert offset[0] >= 40  # each task call of the first steps took its ten seconds
    assert "heavy work belongs in a Python task" not in caplog.text


def test_the_demo_plugin_is_clean():
    assert Plugin.load(EXAMPLES / "demo" / "plugins" / "docs").lint() == []


def test_the_demo_runs_end_to_end_as_its_docstring_says(tmp_path, monkeypatch):
    from contraagent.docs.examples.demo import run as demo

    monkeypatch.chdir(tmp_path)
    report = demo.main(["--no-serve", "--fast"])
    stops = {k: r.stop for k, r in report.results.items()}
    assert stops["python:prepare-zeta"] == "error"
    assert "summarize-zeta" not in stops  # zeta's review loop ends at the await of its prepare
    assert all(r.ok for k, r in report.results.items() if "zeta" not in k) and report.flow_errors == []
    assert report.value == "\n".join(f"{u}: 3 points" for u in ("alpha", "beta", "gamma", "delta", "epsilon"))
    rows = [json.loads(line) for line in (report.run_dir / "journal.jsonl").read_text(encoding="utf-8").splitlines()]
    by = {(r["key"], r["attempt"]): r for r in rows}
    assert by[("summarize-beta", 0)]["route"].startswith("hop 2/2")  # failed over on a 429
    assert by[("summarize-delta", 0)]["rounds"] == 2  # sent back by a Python validator
    assert by[("write_note-alpha", 0)]["rounds"] == 2  # sent back by the linter
    assert [r["stop"] for r in rows if r["key"] == "review-gamma"] == ["error", "error", "completed"]
    assert [r["stop"] for r in rows if r["key"] in ("revise-gamma", "python:score-gamma~2", "review-gamma~2")] == [
        "completed"
    ] * 3  # pass 2

    # Its panel reads the run through its records, not through a path of its own.
    from contraagent.monitor import DirectorySource, RunRecords

    monkeypatch.chdir(tmp_path.parent)
    notes = demo.notes(RunRecords("docs", DirectorySource(tmp_path / "demo-runs")))
    assert sorted(notes) == ["alpha", "beta", "delta", "epsilon", "gamma"]
    assert notes["alpha"].startswith("# alpha\n")


def _example_tests(path: Path, basetemp: Path) -> None:
    """An example's own tests pass, in a pytest session of their own. Its temporary
    directories are under `basetemp`: in pytest's shared one (`<temp dir>/pytest-of-<user>`),
    each session that ends removes the old directories of others, and two sessions that end
    at once can remove the same one. The session that loses that race warns, and warnings
    are errors here: it would fail although every test passed."""
    proc = subprocess.run(
        [sys.executable, "-m", "pytest", "-q", "-p", "no:cacheprovider", "--basetemp", str(basetemp), str(path)],
        capture_output=True,
        text=True,
        encoding="utf-8",
    )
    assert proc.returncode == 0, proc.stdout[-2000:] + proc.stderr[-2000:]


def test_the_demo_tests_pass_on_the_stub_agent(tmp_path):
    _example_tests(EXAMPLES / "demo" / "test_demo.py", tmp_path / "basetemp")


def test_the_survey_example_tests_pass_on_the_process_agent(tmp_path):
    _example_tests(EXAMPLES / "emitted" / "test_flow.py", tmp_path / "basetemp")


def test_the_tutorial_plugin_is_clean():
    assert Plugin.load(EXAMPLES / "tutorial" / "plugins" / "triage").lint() == []


def test_the_tutorial_tests_pass_on_the_stub_agent(tmp_path):
    _example_tests(EXAMPLES / "tutorial" / "test_tutorial.py", tmp_path / "basetemp")


def test_the_tutorial_commands_print_what_the_page_shows(tmp_path):
    """The tutorial's check and stub run, from a project laid out as it says."""
    for part in ("tasks.py", "pipeline.toml", "plugins", "issues"):
        (shutil.copytree if (EXAMPLES / "tutorial" / part).is_dir() else shutil.copy)(EXAMPLES / "tutorial" / part, tmp_path / part)
    page = docs.text("tutorial")
    reports = '{"reports": ["login-timeout", "csv-export", "dark-mode"]}'
    for args in (["check", "tasks.py:triage_all"], ["run", "tasks.py:triage_all", "--stub"]):
        assert f"contraagent {' '.join(args)} --kwargs '{reports}'" in page
        proc = subprocess.run(
            [sys.executable, "-m", "contraagent", *args, "--kwargs", reports],
            cwd=tmp_path,
            capture_output=True,
            text=True,
            encoding="utf-8",
        )
        assert proc.returncode == 0, proc.stdout + proc.stderr
        shown = [line for line in proc.stdout.splitlines() if line.startswith(("✓ 3 tasks", "  triage", "  write_table"))]
        assert shown and all(line in page for line in shown), shown


def test_the_import_commands_replay_the_demo_as_the_testing_page_shows(tmp_path):
    """The testing page's import: a stub run of the demo, imported, then replayed."""
    page = docs.text("testing")
    units = '{"units": ["alpha"]}'
    demo = f"{(EXAMPLES / 'demo').as_posix()}/tasks.py:docs"
    commands = [
        (f"""contraagent run "$demo/tasks.py:docs" --stub --kwargs '{units}'""", ["run", demo, "--stub", "--kwargs", units]),
        ("contraagent recording import runs/docs-stub recordings/", ["recording", "import", "runs/docs-stub", "recordings/"]),
        (
            f"""contraagent run "$demo/tasks.py:docs" --replay recordings/ --kwargs '{units}'""",
            ["run", demo, "--replay", "recordings/", "--kwargs", units],
        ),
    ]
    for line, argv in commands:
        assert line in page
        proc = subprocess.run([sys.executable, "-m", "contraagent", *argv], cwd=tmp_path, capture_output=True, text=True, encoding="utf-8")
        assert proc.returncode == 0, proc.stdout + proc.stderr
        if argv[0] == "recording":
            assert proc.stdout.strip() in page
    rows = [json.loads(line) for line in (tmp_path / "runs" / "docs-replay" / "journal.jsonl").read_text(encoding="utf-8").splitlines()]
    assert len(rows) == 6 and all(r["replayed"] and not r["reason"] for r in rows)


def test_every_page_of_every_package_expands(tmp_path):
    """Each quote resolves: what `contraagent docs` prints and the site renders."""
    root = docs.DIR.parents[2]
    packages = [root / "web/packages" / p for p in ("ui", "elements")]
    for index, home in ((docs.INDEX, docs.DIR), *((p / "README.md", p) for p in packages)):
        for page in [index, *(e.path for e in docs.entries(index))]:
            docs.expand(page, home)
    assert 'title="examples/demo/tasks.py"' in docs.text("tasks") and "def review_loop(" in docs.text("tasks")


def _collector():
    """The documentation site's collector (web/apps/docs/scripts/collect.py), as a module."""
    import importlib.util

    path = docs.DIR.parents[2] / "web/apps/docs/scripts/collect.py"
    spec = importlib.util.spec_from_file_location("collect", path)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_no_page_of_any_package_holds_an_html_tag_in_its_prose():
    """The site renders a page's Markdown: a `<title>` outside a code span is HTML there,
    and swallows the rest of the page. A paragraph marked `<!-- not on the site -->` is
    left out of the site, its mark too."""
    collect = _collector()
    for index, home, _, _ in collect.SECTIONS:
        for page in [index, *(e.path for e in docs.entries(index))]:
            collect.check_html(page, collect.site_only(docs.expand(page, home).splitlines()))
    bad = collect.ROOT / "web/apps/docs/scripts/collect.py"  # any file under the repository, for its name
    with pytest.raises(SystemExit, match=r"<title> \(line 2 .*code span"):
        collect.check_html(bad, ["`<code>` is fine", 'the title, "<title> monitor"', "```", "<title>", "```"])
    marked = ["a", "", collect.NOT_ON_SITE, "![x](images/x.webp)", "Live on the site.", "", "b"]
    assert collect.site_only(marked) == ["a", "", "b"]
    with pytest.raises(SystemExit, match="<!--"):
        collect.check_html(bad, ["<!-- a comment of another kind -->"])


def test_the_site_shows_each_element_live_in_place_of_its_screenshot(tmp_path, monkeypatch):
    """Every screenshot of an element in the web packages becomes the live element on the
    site; a topic of @contraagent/elements, or a screenshot, without one stops the collector."""
    collect = _collector()
    monkeypatch.setattr(collect, "CONTENT", tmp_path / "content")
    monkeypatch.setattr(collect, "SCHEMAS", tmp_path / "schemas")
    collect.main()
    shots = 0
    for index in (collect.ROOT / "web/packages/ui/README.md", collect.ROOT / "web/packages/elements/README.md"):
        for page in [index, *(e.path for e in docs.entries(index))]:
            shots += len(re.findall(r"!\[[^\]]*\]\((?:docs/)?images/", page.read_text(encoding="utf-8")))
    pages = [p.read_text(encoding="utf-8") for p in (tmp_path / "content" / "node").rglob("*.md*")]
    assert shots and sum(p.count("<LiveFigure ") for p in pages) >= shots
    assert not any(re.search(r"!\[[^\]]*\]\((?:docs/)?images/", p) for p in pages)

    live = dict(collect.LIVE)
    monkeypatch.setattr(collect, "LIVE", {k: v for k, v in live.items() if k != "node/elements/graph"})
    with pytest.raises(SystemExit, match="node/elements/graph shows no element live"):
        collect.main()
    monkeypatch.setattr(collect, "NO_ELEMENT", {*collect.NO_ELEMENT, "node/elements/graph"})
    with pytest.raises(SystemExit, match="the screenshot images/graph.webp has no live element"):
        collect.main()


def test_the_site_links_its_pages_relative_to_each_other(tmp_path, monkeypatch):
    """The site is served under a base path (web/apps/docs/site.ts), so a link from one
    collected page to another is relative to the linking page, and a link from the
    server's root stops the collector."""
    collect = _collector()
    monkeypatch.setattr(collect, "CONTENT", tmp_path / "content")
    monkeypatch.setattr(collect, "SCHEMAS", tmp_path / "schemas")
    collect.main()
    links = [m for p in (tmp_path / "content").rglob("*.md*") for m in collect.LINK.findall(p.read_text(encoding="utf-8"))]
    assert any(link.startswith("../") for link in links)
    assert [link for link in links if link.startswith("/")] == []
    # the Python package's last page: every public name's reference, as `contraagent docs <name>` prints it
    reference = (tmp_path / "content" / "python" / "reference.md").read_text(encoding="utf-8")
    assert reference.startswith('---\ntitle: "API reference"\n') and docs.reference("agent_task").strip() in reference

    source = docs.DIR / "tutorial.md"
    pages = {(docs.DIR / "guide.md").resolve(): {"url": "/python/guide/"}}
    assert collect.link(source, {"url": "/python/tutorial/"}, "guide.md#steps", pages) == "../guide/#steps"
    assert collect.link(docs.DIR / "README.md", {"url": "/python/"}, "guide.md", pages) == "guide/"
    with pytest.raises(SystemExit, match="is not relative to the page"):
        collect.link(source, {"url": "/python/tutorial/"}, "/python/guide/", pages)


def test_the_root_readme_code_is_the_example_it_quotes():
    """GitHub does not expand `::code`, so the root README writes the code out: each
    fenced block that follows `<!-- ::code{...} -->` lines is those quotes, two blank lines
    between them (as `ruff format` writes it), and stays identical to the example files."""
    root = docs.DIR.parents[2]
    readme = root / "README.md"
    lines = readme.read_text(encoding="utf-8").splitlines()
    checked = 0
    for i, line in enumerate(lines):
        if not line.startswith("<!-- ::code{") or lines[i - 1].startswith("<!-- ::code{"):
            continue
        quotes, j = [], i
        while lines[j].startswith("<!-- ::code{"):
            attrs = dict(re.findall(r'(\w+)="([^"]*)"', lines[j]))
            quotes.append(docs.quote(readme, attrs, root)[1:-1])
            j += 1
        assert lines[j].startswith("```"), f"README.md:{j + 1}: a fenced block follows the quotes"
        end = next(k for k in range(j + 1, len(lines)) if lines[k].startswith("```"))
        want = [line for n, q in enumerate(quotes) for line in (["", ""] if n else []) + q]
        assert lines[j + 1 : end] == want, f"README.md:{j + 1}: the block differs from what it quotes"
        checked += 1
    assert checked, "the root README quotes an example"


def test_a_quote_that_does_not_resolve_says_where(tmp_path):
    page = tmp_path / "p.md"
    page.write_text('# P\n\n::code{file="x.py" from="nowhere"}\n', encoding="utf-8", newline="\n")
    (tmp_path / "x.py").write_text("a = 1\n", encoding="utf-8", newline="\n")
    with pytest.raises(docs.DocsError, match="p.md: ::code{file='x.py'}: no line contains 'nowhere'"):
        docs.expand(page, tmp_path)


def test_the_implementations_example_launches_each_unit_s_kind_with_its_plugin(tmp_path):
    from contraagent import Pipeline
    from contraagent.docs.examples.implementations import flow
    from contraagent.monitor import Monitor
    from contraagent.testing import StubAgent

    plugins = EXAMPLES / "implementations" / "plugins"
    assert [Plugin.load(plugins / name).lint() for name in ("review-python", "review-go")] == [[], []]
    units = {"parser": "python", "server": "go", "lexer": "python"}
    check = Pipeline(runs_dir=tmp_path / "runs", backends=StubAgent().backends(), cwd=tmp_path).check(flow.review_all, units=units)
    assert check.ok and check.kinds == {"review-python": 2, "review-go": 1} and check.later_kinds == []
    agent = StubAgent(default=lambda launch: {"unit": launch.unit, "findings": [launch.kind]})
    report = Pipeline(runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path).run(flow.review_all, units=units)
    assert report.ok and report.value == {"parser": 1, "server": 1, "lexer": 1}
    assert {(launch.unit, launch.kind, launch.launch.plugin_dirs[0]) for launch in agent.launches} == {
        ("parser", "review-python", str(plugins / "review-python")),
        ("server", "review-go", str(plugins / "review-go")),
        ("lexer", "review-python", str(plugins / "review-python")),
    }
    groups = Monitor(tmp_path / "runs").plan(report.run_dir.name)["groups"]
    assert [(g["id"], g["total"], g["done"]) for g in groups] == [("review", 3, 3)]


def test_the_reference_config_writes_every_key_of_the_schema():
    """Every key the config's JSON Schema names is written in the reference, as a setting or
    as a commented-out `# key = ...` line, in a table of its kind: a kind of credential's
    own keys in a table of that type, the keys every type shares in some credential table
    (in each type's when its default differs between types, as `isolate`'s does);
    `_comment`, which every table takes, at least once."""
    import tomllib

    schema = json.loads((docs.DIR / "schemas" / "pipeline.schema.json").read_text(encoding="utf-8"))
    defs = schema["$defs"]
    types = {
        t: ref.rsplit("/", 1)[-1]
        for t, ref in schema["properties"]["credentials"]["additionalProperties"]["discriminator"]["mapping"].items()
    }
    text = (EXAMPLES / "reference" / "pipeline.toml").read_text(encoding="utf-8")
    config = tomllib.loads(text)

    def table_of(parts: list[str]) -> str | None:
        if parts[0] == "credentials":
            return types[config["credentials"][parts[1]]["type"]]
        return {"run": "RunTable", "defaults": "DefaultsTable", "tasks": "TaskTable", "workers": "WorkerTable"}.get(parts[0])

    written: dict[str, set[str]] = {name: set() for name in defs}
    table = None
    for line in text.splitlines():
        if header := re.match(r"^\[\[?([^\]]+)\]\]?", line):
            parts = header[1].replace('"', "").split(".")
            parent = table_of(parts)
            sub = parts[-1] if len(parts) == (2 if parts[0] in ("run", "defaults") else 3) else None
            if parent and sub:  # a sub-table: [run.claim_capacity], [[tasks.x.fallbacks]]
                written[parent].add(sub)
            table = {"fallbacks": "FallbackTable", "confinement": "ConfinementTable"}.get(sub) if sub else parent
        elif (key := re.match(r"^#?\s*(\w+)\s*=", line)) and table is not None:
            written[table].add(key[1])
    for entry in config["run"]["claim_capacity"].values():
        if isinstance(entry, dict):
            written["PerTaskTable"] |= set(entry)

    credentials = [defs[name] for name in types.values()]
    shared = set.intersection(*(set(d["properties"]) for d in credentials))
    same = {k for k in shared if len({json.dumps(d["properties"][k].get("default")) for d in credentials}) == 1}
    in_some = set().union(*(written[name] for name in types.values()))
    missing = {}
    for name, d in defs.items():
        keys = set(d["properties"]) - written[name] - {"_comment"}
        if name in types.values():
            keys -= same & in_some
        missing[name] = sorted(keys)
    assert {name: keys for name, keys in missing.items() if keys} == {}
    assert set(types) == {config["credentials"][c]["type"] for c in config["credentials"]}
    assert re.search(r"^_comment =", text, re.M)


def test_the_runner_adds_a_journal_column_and_resumes(tmp_path, monkeypatch):
    from contraagent.docs.examples.runner import run as runner
    from contraagent.testing import StubAgent

    monkeypatch.chdir(tmp_path)
    agent = StubAgent({"review": lambda launch: {"severity": "high" if launch.unit == "alpha" else "low", "summary": "s"}})
    assert runner.main(["alpha", "beta"], backends=agent.backends()).ok
    rows = [json.loads(line) for line in (tmp_path / "runs" / "reviews" / "journal.jsonl").read_text(encoding="utf-8").splitlines()]
    assert {r["unit"]: r["severity"] for r in rows} == {"alpha": "high", "beta": "low"}
    assert runner.main(["alpha", "beta", "gamma", "--resume"], backends=agent.backends()).ok
    assert sorted(launch.unit for launch in agent.launches) == ["alpha", "beta", "gamma"]  # the resume reviews gamma only


def test_the_runner_s_quota_rule_rests_past_80_percent():
    from contraagent.config import QuotaReading
    from contraagent.docs.examples.runner.run import rest_past_80

    assert rest_past_80("personal", QuotaReading(five_hour_pct=80)) is None
    rest = rest_past_80("personal", QuotaReading(five_hour_pct=91, five_hour_resets_at="2026-10-15T12:00:00+00:00"))
    assert isinstance(rest, tuple) and rest[0] == "5-hour usage 91% is past 80%" and rest[1].hour == 12


def test_the_converge_loop_stops_flat_at_its_ceiling_or_its_time_box_and_resumes_to_the_same_document(tmp_path):
    """The tasks topic's loop that stops when it stops improving: alpha's open issues stay
    at 2, beta's keep falling until the range ends, and a time box already past defers
    the first critique. A resume skips every task and saves the same documents."""
    from contraagent import Pipeline
    from contraagent.docs.examples.converge import flow
    from contraagent.testing import StubAgent

    issues = {"alpha": [5, 2, 2, 2, 2], "beta": [9, 8, 7, 6, 5]}

    def critique(launch):
        n = int(launch.key.partition("~")[2] or 1)  # critique-beta~3 is beta's third critique
        return {"open_issues": issues[launch.unit][n - 1], "notes": []}

    def draft(launch):
        return {"unit": launch.unit, "text": launch.key}

    agent = StubAgent({"write": draft, "revise": draft, "critique": critique})
    pipeline = Pipeline(runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path)

    def documents(report):
        return {p.stem: json.loads(p.read_text(encoding="utf-8")) for p in sorted((report.run_dir / "pipeline").glob("*.json"))}

    report = pipeline.run(flow.improve, units=["alpha", "beta"], passes=5)
    assert report.ok, report.failed
    saved = documents(report)
    assert saved == {
        "refine-alpha": {"open_issues": [5, 2, 2, 2], "why": "flat"},
        "refine-beta": {"open_issues": [9, 8, 7, 6, 5], "why": "ceiling"},
    }
    assert sorted(p.name for p in (report.run_dir / "pipeline").iterdir()) == ["refine-alpha.json", "refine-beta.json"]
    launched = len(agent.launches)
    resumed = pipeline.run(flow.improve, units=["alpha", "beta"], passes=5, resume=True)
    assert resumed.ok and len(agent.launches) == launched  # every task skipped
    assert documents(resumed) == saved

    boxed = pipeline.run(flow.improve, units=["alpha"], seconds=1e-9, run_id="boxed")  # a deadline past at once
    assert boxed.ok and [r.task.key for r in boxed.deferred] == ["critique-alpha"]
    assert documents(boxed) == {"refine-alpha": {"open_issues": [], "why": "time box"}}


def test_routing_names_every_key_of_the_run_table():
    from contraagent._internal.routing.config import RUN_KEYS

    section = docs.text("routing").split("## The run table", 1)[1].split("\n## ", 1)[0]
    assert [k for k in RUN_KEYS if f"`{k}`" not in section] == []


def test_the_testing_module_lists_every_kind_of_reply():
    import contraagent.testing

    doc = contraagent.testing.__doc__ or ""
    replies = [n for n in contraagent.testing.__all__ if n[0].islower()]
    assert [n for n in replies if f"`{n}(" not in doc] == []


AGENTS = ("claude", "omp", "opencode", "pi", "codex", "agy")


def _agent_table() -> dict[str, dict[str, str]]:
    """agents.md's table of what each coding agent does: {row label: {agent: cell}}."""
    text = (docs.DIR / "agents.md").read_text(encoding="utf-8")
    block = text[text.index("| | claude |") :].split("\n\n", 1)[0].splitlines()
    agents = [c.strip() for c in block[0].strip("|").split("|")][1:]
    table = {}
    for row in block[2:]:
        label, *cells = [c.strip() for c in row.strip("|").split("|")]
        table[label] = dict(zip(agents, cells, strict=True))
    return table


def test_the_agents_table_says_what_each_backend_class_does():
    """Every yes/no cell of agents.md's table, against the agent's `Backend` class."""
    from contraagent._internal.backends import backend_class
    from contraagent.backends import Backend

    table = _agent_table()
    assert all(tuple(cells) == AGENTS for cells in table.values())

    def says(row: str, agent: str) -> bool:
        cell = table[row][agent]
        assert cell.startswith(("yes", "no")), f"{row} / {agent}: {cell}"
        return cell.startswith("yes")

    for agent in AGENTS:
        cls = backend_class(agent)
        assert cls is not None
        assert says("Stop hook continues the session (`stop_hooks_file`)", agent) == (cls.stop_hooks_file is not None)
        assert says("Light launch (`light_launch`)", agent) == cls.light_launch
        assert says("A launch's cost reported (`reports_cost`)", agent) == cls.reports_cost
        assert says("Role file attached to the prompt (`needs_inline_role_file`)", agent) == cls.needs_inline_role_file
        assert says("`disallowed_tools` taken", agent) == (cls.tool_deny_problem(("WebFetch",)) is None)
        reads = cls.usage_reading is not Backend.usage_reading
        assert says("Quota readings read by contraagent before each launch (`usage_reading`)", agent) == reads
        for limit in ("max_turns", "max_budget_usd", "context_budget"):
            row = f"`{limit}` enforced"
            assert ("by contraagent" in table[row][agent]) == (limit in cls.watched_limits), f"{row} / {agent}"
            assert says(row, agent) or limit not in cls.watched_limits, f"{row} / {agent}"
        session = "session's so far" in table["Cost of a resumed session (`cost_is_session_total`)"][agent]
        assert session == cls.cost_is_session_total, agent


def test_the_demo_takes_every_registered_coding_agent(capsys):
    from contraagent.backends import known_agents
    from contraagent.docs.examples.demo.run import main as demo

    with pytest.raises(SystemExit):
        demo(["--help"])
    help = " ".join(capsys.readouterr().out.split())
    assert f"({', '.join(known_agents())})" in help


def test_the_landing_scenes_stage_css_is_current():
    """how-stages.css is what scripts/how_css.py writes, and its stages' shares are the
    ones HowItWorks.astro gives the track (and how-scene.ts reads from it)."""
    import importlib.util
    import re

    root = docs.DIR.parents[2] / "web/apps/docs"
    spec = importlib.util.spec_from_file_location("how_css", root / "scripts/how_css.py")
    assert spec and spec.loader
    how = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(how)
    assert (root / "src/components/home/how-stages.css").read_text(encoding="utf-8") == how.css(), "run web/apps/docs/scripts/how_css.py"
    astro = (root / "src/components/home/HowItWorks.astro").read_text(encoding="utf-8")
    weights = re.search(r"const WEIGHTS = \[([\d, ]+)\]", astro)
    assert weights and [int(w) for w in weights.group(1).split(",")] == how.WEIGHTS


def _landing():
    """The landing page's capture of the CLI's output (web/apps/docs/scripts/landing.py), as a module."""
    import importlib.util

    path = docs.DIR.parents[2] / "web/apps/docs/scripts/landing.py"
    spec = importlib.util.spec_from_file_location("landing", path)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_the_landing_pages_cli_outputs_are_current():
    """landing-outputs.json is what scripts/landing.py writes now: the commands run again here,
    and the file holds no timing, so only a change to what they print makes a difference."""
    landing = _landing()
    assert landing.OUT.read_text(encoding="utf-8") == landing.text(landing.outputs()), "run uv run python web/apps/docs/scripts/landing.py"
    how = (landing.HERE / "src/components/home/how.ts").read_text(encoding="utf-8")
    assert f"export const KWARGS = '{landing.KWARGS}';" in how


def test_the_docs_site_runs_no_command_when_it_renders():
    """What a command prints is captured by a script of web/apps/docs/scripts into src/fixtures;
    a page that ran it would take seconds to answer on the dev server."""
    src = _landing().HERE / "src"
    running = [
        str(f.relative_to(src))
        for f in src.rglob("*")
        if f.suffix in {".ts", ".js", ".mjs", ".astro", ".tsx", ".jsx"}
        and re.search(r"child_process|\bexeca\b", f.read_text(encoding="utf-8"))
    ]
    assert running == []


@pytest.mark.skipif(shutil.which("git") is None, reason="needs git")
def test_the_worktrees_example_merges_two_units_that_change_one_line(tmp_path, monkeypatch):
    from contraagent import Pipeline
    from contraagent.docs.examples.worktrees import flow
    from contraagent.testing import StubAgent

    repo = tmp_path / "repo"
    repo.mkdir()

    def git(*args: str, cwd: Path = repo) -> str:
        return subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True, text=True).stdout

    git("init", "-q", "-b", "main")
    git("config", "user.name", "t")
    git("config", "user.email", "t@example.com")
    (repo / "greeting.txt").write_text("hello\n")
    git("add", "-A")
    git("commit", "-q", "-m", "start")
    monkeypatch.chdir(repo)  # `contraagent run` starts in the repository

    def implement(launch):
        (Path(launch.launch.cwd) / "greeting.txt").write_text(f"hello from {launch.unit}\n")
        return f"greeting of {launch.unit}"

    def resolve(launch):
        tree = Path(launch.launch.cwd)
        (tree / "greeting.txt").write_text("hello from a and b\n")
        git("add", "greeting.txt", cwd=tree)
        return "greeting.txt: both"

    agent = StubAgent({"implement": implement, "resolve": resolve}, execute=["worktree", "land", "remove_worktree"])
    report = Pipeline(runs_dir=tmp_path / "runs", stub=agent, cwd=repo).run(flow.changes, {"a": "greet from a", "b": "greet from b"})
    assert report.ok, report.failed
    assert sorted(launch.kind for launch in agent.launches) == ["implement", "implement", "resolve"]
    assert (repo / "greeting.txt").read_text() == "hello from a and b\n"
    assert git("status", "--porcelain") == "" and git("branch", "--list", "work/*") == ""
    trees = tmp_path / "repo.worktrees"
    assert not (trees / "a").exists() and not (trees / "b").exists()
    plan = [json.loads(line) for line in (report.run_dir / "plan.jsonl").read_text().splitlines()]
    cwd = {row["key"]: row.get("cwd") for row in plan if row["executor"] == "agent"}
    [resolved] = [key for key in cwd if key.startswith("resolve-")]
    assert cwd == {
        "implement-a": (trees / "a").as_posix(),
        "implement-b": (trees / "b").as_posix(),
        resolved: (trees / resolved[-1]).as_posix(),
    }


def _emit_now(launch, rows) -> None:
    """Emit `rows` now, through the emit tool of the launch's contraagent MCP server, as its
    coding agent does in the middle of its work."""
    from contraagent._internal.backends import plugin_files
    from contraagent._internal.contracts import mcp_server

    table = plugin_files.mcp_servers(launch.launch.mcp_config)[mcp_server.SERVER]
    emitter = mcp_server.Emitter.from_env(table["env"])
    for row in rows:
        assert not emitter.emit(row.model_dump(mode="json")).error


def _waits_for(ready, timeout: float = 20.0) -> bool:
    import time

    deadline = time.monotonic() + timeout
    while not ready():
        if time.monotonic() > deadline:
            return False
        time.sleep(0.02)
    return True


def _journal(run_dir: Path) -> list[dict]:
    return [json.loads(line) for line in (run_dir / "journal.jsonl").read_text(encoding="utf-8").splitlines()]


def test_the_emitted_example_verifies_the_first_findings_as_they_come_and_cancels_the_survey(tmp_path):
    """The tasks topic's rows: the survey emits five findings and works on; the flow verifies
    the first three while it runs, and leaving `async with` cancels it."""
    from contraagent import Pipeline
    from contraagent._internal.backends.process import stop_requested
    from contraagent.docs.examples.emitted import flow
    from contraagent.testing import StubAgent, fails

    verified_while_surveying: list[bool] = []

    def survey(launch):
        _emit_now(launch, [flow.Finding(id=f"{launch.unit}-{n}", where=f"src/a.py:{n}", summary="x") for n in range(1, 6)])
        verified_while_surveying.append(_waits_for(lambda: any(seen.kind == "verify" for seen in agent.launches)))
        assert _waits_for(stop_requested)  # cancelled: its launch is asked to stop
        return fails(reason="stub: stopped")

    def verify(launch):
        return {"real": launch.unit != "alpha-2", "reason": "checked"}

    agent = StubAgent({"survey": survey, "verify": verify})
    report = Pipeline(runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None).run(
        flow.audit, "alpha"
    )
    assert report.ok, report.failed
    assert [v.real for v in report.value] == [True, False, True] and verified_while_surveying == [True]
    assert sorted(key for key in report.results if key.startswith("verify-")) == ["verify-alpha-1", "verify-alpha-2", "verify-alpha-3"]
    assert report.results["survey-alpha"].stop == "cancelled" and report.cancelled == [report.results["survey-alpha"]]


def test_the_emitted_example_tells_the_running_survey_of_a_false_finding_and_a_resume_skips_it(tmp_path):
    from contraagent import Pipeline
    from contraagent._internal.platform import envvars
    from contraagent._internal.runs import notices
    from contraagent.docs.examples.emitted import flow
    from contraagent.testing import StubAgent, writes

    handed: list[str] = []

    def survey(launch):
        _emit_now(launch, [flow.Finding(id=f"{launch.unit}-{n}", where=f"src/a.py:{n}", summary="x") for n in (1, 2)])
        log, session = launch.launch.env[envvars.NOTICES], launch.launch.env[envvars.SESSION]
        got: list[notices.Notice] = []
        assert _waits_for(lambda: bool(got.extend(notices.take(log, session, "turn")) or got))  # as the hook at a turn's end
        handed.extend(n.text for n in got)
        return writes(flow.Coverage(files=["src/a.py"]))

    def verify(launch):
        return {"real": launch.unit == "alpha-1", "reason": "The file is closed by the with statement."}

    agent = StubAgent({"survey": survey, "verify": verify})
    pipeline = Pipeline(runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None)
    report = pipeline.run(flow.steer, "alpha")
    assert report.ok, report.failed
    assert report.value == ["alpha-1"]
    assert handed == [
        "alpha-2 at src/a.py:2 is not a real problem: The file is closed by the with statement. Report no more findings like it."
    ]
    assert {r["key"]: r["notified"] for r in _journal(report.run_dir)}["survey-alpha"] is True

    again = pipeline.run(flow.steer, "alpha", resume=True)
    assert again.ok and again.value == ["alpha-1"]
    assert {k: r.stop for k, r in again.results.items()} == {
        "survey-alpha": "skipped",  # its result is final, whatever notices it was sent
        "verify-alpha-1": "skipped",
        "verify-alpha-2": "skipped",
    }
    assert [launch.key for launch in agent.launches].count("survey-alpha") == 1
    held = notices.read(notices.path_of(again.run_dir, "survey-alpha"))
    assert len(held.notices) == 1 and held.closed  # the notice of the first run, numbered 0
    assert held.refused == ()  # the one sent again, of its id and text, is the recorded one


def test_the_inbox_example_turns_a_person_s_notices_into_decisions_and_ends_once_each_unit_has_one(tmp_path):
    import threading

    from contraagent import Pipeline
    from contraagent._internal.runs import notices
    from contraagent.docs.examples.inbox import flow
    from contraagent.testing import StubAgent

    run_dir = tmp_path / "runs" / "release"

    sent: list[str] = []

    def person() -> None:
        plan = run_dir / "plan.jsonl"
        texts = ['{"unit": "alpha", "approve": true}', "yes, release it", '{"unit": "beta", "approve": false, "note": "Name the fix."}']
        try:
            assert _waits_for(lambda: plan.is_file() and "python:inbox" in plan.read_text(), 60)
            env = {k: v for k, v in os.environ.items() if not k.startswith("CONTRAAGENT_")}
            for text in texts:
                command = [sys.executable, "-m", "contraagent", "notice", "send", str(run_dir), "python:inbox", text]
                subprocess.run(command, check=True, capture_output=True, env=env)
                sent.append(text)
        finally:
            if len(sent) < len(texts):  # the inbox would wait for ever: end its notices, and the test fails below
                notices.close(notices.path_of(run_dir, "python:inbox"))

    sender = threading.Thread(target=person)
    sender.start()
    agent = StubAgent({"draft": lambda launch: {"text": f"{launch.unit} starts faster."}})
    pipeline = Pipeline(runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None)
    report = pipeline.run(flow.release, ["alpha", "beta"])
    sender.join()
    assert report.ok, report.failed
    assert len(sent) == 3 and report.value == {"alpha": "alpha starts faster."}
    inbox = report.results["python:inbox"]  # its notices ended as the flow cancelled it
    assert (inbox.stop, inbox.reason) == ("cancelled", "every unit has a decision")
    [kept] = [json.loads(line) for line in (run_dir / "pipeline" / "inbox.jsonl").read_text(encoding="utf-8").splitlines()]
    assert kept["text"] == "yes, release it"

    again = pipeline.run(flow.release, ["alpha", "beta"], resume=True)
    assert again.ok and again.value == report.value  # the inbox skipped: its rows given again, in their order
    assert {key: r.stop for key, r in again.results.items()} == {key: "skipped" for key in again.results} | {"python:inbox": "cancelled"}


def test_the_pages_example_goes_on_from_the_pages_its_first_attempt_emitted(tmp_path, monkeypatch):
    from contraagent import Pipeline
    from contraagent.docs.examples.pages import flow
    from contraagent.testing import StubAgent

    monkeypatch.setattr(flow, "server", flow.IssueServer(flow.server.pages, drops={("api", 2)}))

    def summarize(launch):
        page = launch.params["page"]
        return {"text": f"page {page['number']}: {', '.join(page['issues'])}"}

    agent = StubAgent({"summarize": summarize})
    report = Pipeline(runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None).run(
        flow.triage, "api"
    )
    assert report.ok, report.failed
    assert report.value == ["page 1: login fails, slow search", "page 2: typo on the home page", "page 3: export is empty"]
    rows = [r for r in _journal(report.run_dir) if r["key"] == "python:fetch_pages-api"]
    assert [(r["attempt"], r["stop"]) for r in rows] == [(0, "error"), (1, "completed")]
    assert sorted(launch.unit for launch in agent.launches) == ["api-1", "api-2", "api-3"]  # each page once
    log = report.run_dir / layout.emitted("python:fetch_pages-api")
    assert log.name == "python_fetch_pages-api~d385beeb.jsonl"  # as docs/compatibility.md says
    emitted = [json.loads(line) for line in log.read_text().splitlines()]
    assert [(r["seq"], r["attempt"]) for r in emitted if "seq" in r] == [(0, 0), (1, 1), (2, 1)]


def test_the_ask_example_runs_the_tests_a_review_asks_for_and_a_resume_skips_the_answered_reviews(tmp_path, monkeypatch):
    """The tasks topic's questions: each review asks flow code to run one test, waits, and writes
    its review from the answer. A resume skips both reviews, whatever they were answered, gives
    the flow their recorded questions, skips the test runs, whose params are the same, and
    refuses the answers sent again."""
    from contraagent import Pipeline
    from contraagent.docs.examples.ask import flow
    from contraagent.testing import StubAgent, asks

    monkeypatch.chdir(tmp_path)  # run_tests runs pytest in the process's current directory
    (tmp_path / "tests").mkdir()
    test_file = "def test_hit():\n    assert True\n\n\ndef test_expiry():\n    assert False\n"
    (tmp_path / "tests" / "test_cache.py").write_text(test_file, encoding="utf-8")
    answers: list[tuple[str, bool]] = []

    def review(launch):
        def write(outcome):
            answers.append((launch.unit, outcome["passed"]))
            return flow.Review(approve=outcome["passed"], notes=[] if outcome["passed"] else ["test_expiry fails"])

        test = "test_hit" if launch.unit == "c1" else "test_expiry"
        return asks(flow.RunTests(tests=f"tests/test_cache.py::{test}"), write)

    agent = StubAgent({"review": review})
    pipeline = Pipeline(runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None)
    report = pipeline.run(flow.review_all, ["c1", "c2"])
    assert report.ok, report.failed
    assert report.value == {"c1": True, "c2": False} and sorted(answers) == [("c1", True), ("c2", False)]
    assert {k: r.stop for k, r in report.results.items() if k.startswith("python:")} == {
        "python:run_tests-c1-0": "completed",
        "python:run_tests-c2-0": "completed",
    }
    sent = [json.loads(line) for line in (report.run_dir / "notices" / "review-c2.jsonl").read_text().splitlines()]
    assert [(json.loads(r["sent"])["passed"], r["sender"], r["answers"]["number"]) for r in sent if "sent" in r] == [(False, "flow", 0)]
    assert all(r["notified"] for r in _journal(report.run_dir) if r["key"].startswith("review-"))

    launches = len(agent.launches)
    again = pipeline.run(flow.review_all, ["c1", "c2"], resume=True)
    assert again.ok and again.value == report.value
    assert {k: r.stop for k, r in again.results.items()} == {
        "review-c1": "skipped",
        "review-c2": "skipped",
        "python:run_tests-c1-0": "skipped",
        "python:run_tests-c2-0": "skipped",
    }
    assert len(agent.launches) == launches and sorted(answers) == [("c1", True), ("c2", False)]
    log = [json.loads(line) for line in (again.run_dir / "notices" / "review-c2.jsonl").read_text().splitlines()]
    assert [r for r in log if "sent" in r] == [r for r in sent if "sent" in r]  # the answer of the first run
    assert [(r["refused"], json.loads(r["text"])["passed"], r["answers"]["number"]) for r in log if "refused" in r] == [("ended", False, 0)]


def test_the_restart_example_restarts_the_service_a_task_asks_for_and_the_run_s_end_stops_it(tmp_path, monkeypatch):
    """The tasks topic's restart: the build, which claims the cache server, asks flow code to
    restart it; a Python task restarts it in the run's own process, not in a launch; the build
    goes on in an answer round that reaches the new server; and the run's end stops it. The
    server's stop reads its cause: the restart keeps its log, the run's end removes it. A
    resume skips the build and the restart, and starts no server."""
    import urllib.request

    from contraagent.docs.examples.restart import flow
    from contraagent.testing import StubAgent, asks

    monkeypatch.chdir(tmp_path)  # the cache server serves cache/ of the process's current directory
    (tmp_path / "cache").mkdir()
    (tmp_path / "cache" / "lib.txt").write_text("cached", encoding="utf-8")
    started: list[subprocess.Popen] = []

    class Noted(subprocess.Popen):
        def __init__(self, *args, **kwargs):
            super().__init__(*args, **kwargs)
            started.append(self)

    monkeypatch.setattr(subprocess, "Popen", Noted)

    def fetch(address: str) -> str:
        with urllib.request.urlopen(f"{address}/lib.txt", timeout=10) as response:
            return response.read().decode()

    seen: list[tuple[bool, str]] = []

    def build(launch):
        address = launch.launch.env["CONTRAAGENT_SERVICE_CACHE"]
        seen.append((launch.resumed, address))
        assert fetch(address) == "cached"  # the server of this round answers

        def write(answer):
            assert launch.resumed and answer["address"] == address  # the answer round's variable holds the new address
            served = (tmp_path / flow.LOG).read_text(encoding="utf-8")
            assert served.count("GET /lib.txt") == 2  # the restart kept the log: the first server's request, then this one's
            return flow.Build(ok=True, notes=[])

        return asks(flow.RestartCache(reason="no answer"), write)

    agent = StubAgent({"build": build})
    pipeline = flow.pipeline(runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None)
    report = pipeline.run(flow.build_all, ["alpha"])
    assert report.ok, report.failed
    assert report.value == {"alpha": True}
    assert {k: r.stop for k, r in report.results.items()} == {"build-alpha": "completed", "python:restart_cache-alpha-0": "completed"}
    (first, before), (resumed, after) = seen
    assert not first and resumed and before != after  # the build went on in an answer round, at the new address
    servers = [p for p in started if "http.server" in p.args]
    assert len(servers) == 2 and all(p.returncode is not None for p in servers)  # restarted once, and stopped with the run
    assert not (tmp_path / flow.LOG).exists()  # the stop at the run's end removed the log
    events = [json.loads(line) for line in (report.run_dir / "services.jsonl").read_text(encoding="utf-8").splitlines()]
    assert [(e["event"], e.get("key"), e.get("address"), e.get("cause")) for e in events] == [
        ("start", "build-alpha", before, None),
        ("stop", None, None, "restart"),
        ("start", "python:restart_cache-alpha-0", after, None),
        ("stop", None, None, "run_end"),
    ]
    asked = [json.loads(line) for line in (report.run_dir / layout.emitted("build-alpha")).read_text(encoding="utf-8").splitlines()]
    assert [r["question"] for r in asked if r.get("asked")] == [{"reason": "no answer"}]  # the build asked flow code

    launches = len(agent.launches)
    again = pipeline.run(flow.build_all, ["alpha"], resume=True)
    assert again.ok and again.value == report.value
    assert {k: r.stop for k, r in again.results.items()} == {"build-alpha": "skipped", "python:restart_cache-alpha-0": "skipped"}
    assert len(agent.launches) == launches and len([p for p in started if "http.server" in p.args]) == 2


def _arrival_rows(run_dir: Path) -> list[dict]:
    log = run_dir / "arrivals.jsonl"
    return [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines()] if log.exists() else []


def test_the_race_example_takes_the_first_attempt_that_ends_ok_and_a_resume_takes_it_again(tmp_path, monkeypatch):
    """The tasks topic's race: the `rewrite` attempt ends first and is reviewed, the `minimal` one
    is cancelled. On the resume `minimal` runs again and ends at once, but the record names
    `rewrite`, which the resume skips: it is taken again, and its review is skipped."""
    from contraagent import Pipeline
    from contraagent._internal.backends.process import stop_requested
    from contraagent.docs.examples.race import flow
    from contraagent.testing import StubAgent, fails

    repo = tmp_path / "repo"
    repo.mkdir()
    for args in (["init", "-q", "-b", "main"], ["config", "user.name", "t"], ["config", "user.email", "t@example.com"]):
        subprocess.run(["git", *args], cwd=repo, check=True, capture_output=True)
    (repo / "cache.py").write_text("CACHE = {}\n")
    subprocess.run(["git", "add", "-A"], cwd=repo, check=True, capture_output=True)
    subprocess.run(["git", "commit", "-q", "-m", "start"], cwd=repo, check=True, capture_output=True)
    monkeypatch.chdir(repo)
    cwds: dict[str, str] = {}

    def attempt(launch):
        cwds[launch.unit] = Path(launch.launch.cwd).as_posix()
        if launch.unit == "minimal":
            assert _waits_for(stop_requested)  # cancelled once the other attempt won
            return fails(reason="stub: stopped")
        (Path(launch.launch.cwd) / "cache.py").write_text("CACHE = {}\n\n\ndef clear():\n    CACHE.clear()\n")
        return {"summary": "Added clear().", "files": ["cache.py"]}

    agent = StubAgent({"attempt": attempt, "review": {"approved": True, "note": ""}})
    pipeline = Pipeline(runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=repo, progress=lambda line: None)
    report = pipeline.run(flow.fastest, "the cache is never cleared")
    assert report.ok, report.failed
    patch, review = report.value
    assert patch.files == ["cache.py"] and review.approved
    assert report.results["attempt-minimal"].stop == "cancelled" and report.results["review-rewrite"].stop == "completed"
    trees = tmp_path / "repo.race"
    assert cwds == {"minimal": (trees / "minimal").as_posix(), "rewrite": (trees / "rewrite").as_posix()}
    assert "clear" in (trees / "rewrite" / "cache.py").read_text() and (repo / "cache.py").read_text() == "CACHE = {}\n"
    recorded = _arrival_rows(report.run_dir)
    assert [(r["place"], r["key"]) for r in recorded] == [(0, "attempt-rewrite")]

    agent = StubAgent({"attempt": {"summary": "Cleared it.", "files": ["cache.py"]}, "review": {"approved": False, "note": "x"}})
    pipeline = Pipeline(runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=repo, progress=lambda line: None)
    again = pipeline.run(flow.fastest, "the cache is never cleared", resume=True)
    assert again.ok and again.value == report.value
    assert again.results["attempt-rewrite"].stop == "skipped" and again.results["review-rewrite"].stop == "skipped"
    assert _arrival_rows(again.run_dir) == recorded


def test_the_deadline_example_cancels_a_review_the_deadline_beat_and_a_resume_takes_the_same_path(tmp_path):
    """The tasks topic's deadline: the review runs past the box's deadline, which arrives first, and
    the flow cancels the review with the reason `deadline`. The resume gives the box first again,
    at its recorded place, and does not start the review. Under `deadline_from = "invocation"`, the
    default, the resume enters the box anew and writes its new deadline. A review that ends in
    time gives its verdict."""
    from contraagent import Pipeline
    from contraagent._internal.backends.process import stop_requested
    from contraagent.docs.examples.deadline import flow
    from contraagent.testing import StubAgent, fails

    def late(launch):
        assert _waits_for(stop_requested)  # cancelled once the deadline arrived
        return fails(reason="stub: stopped")

    def run(agent, seconds, **kwargs):
        pipeline = Pipeline(runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None)
        return pipeline.run(flow.review_in_time, "change-1", seconds, **kwargs)

    report = run(StubAgent({"review": late}), 0.2, run_id="late")
    assert report.ok and report.value is None, report.failed
    cancelled = report.results["review-change-1"]
    assert (cancelled.stop, cancelled.reason) == ("cancelled", "deadline")
    recorded = _arrival_rows(report.run_dir)
    assert [(r["place"], r["key"], r.get("deadline")) for r in recorded] == [(0, "", {"call": "0", "number": 0})]
    deadlines = (report.run_dir / "deadlines.jsonl").read_text(encoding="utf-8").splitlines()

    agent = StubAgent({"review": {"approved": True, "note": ""}})
    again = run(agent, 0.2, run_id="late", resume=True)
    assert again.ok and again.value is None and agent.launches == []
    assert _arrival_rows(again.run_dir) == recorded
    rows = (again.run_dir / "deadlines.jsonl").read_text(encoding="utf-8").splitlines()
    assert len(deadlines) == 1 and rows[:1] == deadlines and len(rows) == 2  # the box fixed anew
    assert (json.loads(rows[1])["call"], json.loads(rows[1])["number"]) == ("0", 0)

    on_time = run(StubAgent({"review": {"approved": True, "note": "fine"}}), 600, run_id="on-time")
    assert on_time.ok and on_time.value is not None and on_time.value.note == "fine"


def test_the_quorum_example_keeps_the_first_real_findings_and_cancels_the_rest(tmp_path):
    """The tasks topic's quorum: two surveys emit their findings and work on; each finding is
    verified as it comes, and the second real verdict ends the reading, which cancels the
    surveys. The cancels hold on a resume: the surveys do not run again, and the resume gives the
    rows each emitted before, then its cancel, so the quorum follows its record and keeps the same
    findings."""
    from contraagent import Pipeline
    from contraagent._internal.backends.process import stop_requested
    from contraagent.docs.examples.quorum import flow
    from contraagent.testing import StubAgent, fails

    def survey(launch):
        _emit_now(launch, [flow.Finding(id=f"{launch.unit}-{n}", where=f"src/{launch.unit}.py:{n}", summary="x") for n in (1, 2)])
        assert _waits_for(stop_requested)  # cancelled once the quorum is reached
        return fails(reason="stub: stopped")

    def verify(launch):
        return {"real": launch.unit.endswith("-2"), "reason": "checked"}

    agent = StubAgent({"survey": survey, "verify": verify})
    pipeline = Pipeline(runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None)
    report = pipeline.run(flow.quorum, ["alpha", "beta"], enough=2)
    assert report.ok, report.failed
    assert sorted(report.value) == ["alpha-2", "beta-2"]
    assert {report.results[f"survey-{unit}"].stop for unit in ("alpha", "beta")} == {"cancelled"}
    before = _arrival_rows(report.run_dir)
    assert {r["key"] for r in before if r["row"] is None} <= {f"verify-{u}-{n}" for u in ("alpha", "beta") for n in (1, 2)}

    launched = len(agent.launches)
    again = pipeline.run(flow.quorum, ["alpha", "beta"], enough=2, resume=True)
    assert again.ok and sorted(again.value) == sorted(report.value) and agent.launches[launched:] == []
    assert {again.results[f"survey-{unit}"].reason for unit in ("alpha", "beta")} == {"unawaited"}
    assert _arrival_rows(again.run_dir) == before  # every item came from the record


def test_the_deadline_example_wraps_up_once_the_run_s_deadline_arrives(tmp_path):
    """The tasks topic's run deadline: one review ends in time, the other runs past the run's
    deadline, which arrives first. The flow cancels the late review and writes the summary, in a
    shield box, past the deadline. A run whose reviews all end in time summarizes them all."""
    from contraagent import Pipeline
    from contraagent._internal.backends.process import stop_requested
    from contraagent.docs.examples.deadline import flow
    from contraagent.testing import StubAgent, fails

    def review(launch):
        if launch.unit == "c2":
            assert _waits_for(stop_requested)  # cancelled once the run's deadline arrived
            return fails(reason="stub: stopped")
        return {"approved": True, "note": ""}

    def run(agent, deadline_s, run_id):
        run = {"deadline_s": deadline_s}
        pipeline = Pipeline({"run": run}, runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None)
        return pipeline.run(flow.reviews_until_the_deadline, ["c1", "c2"], run_id=run_id)

    agent = StubAgent({"review": review, "summary": {"text": "c1 may be merged; c2 was not reviewed in time."}})
    late = run(agent, 0.5, "late")
    assert late.ok and late.value.text.startswith("c1"), late.flow_errors
    assert late.results["review-c2"].stop == "cancelled" and late.results["summary-all"].ok
    assert set(next(launch for launch in agent.launches if launch.kind == "summary").params["verdicts"]) == {"c1"}

    agent = StubAgent({"review": {"approved": True, "note": ""}, "summary": {"text": "Both may be merged."}})
    in_time = run(agent, 3600, "in-time")
    assert in_time.ok and set(next(launch for launch in agent.launches if launch.kind == "summary").params["verdicts"]) == {"c1", "c2"}
