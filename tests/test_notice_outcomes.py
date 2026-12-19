"""What flow code reads of a notice it sends a task (`Pending.notify`, `await sent`), as
`lean/Contraagent/Pipeline/Pipeline/Outcomes.lean` and `Known.lean` prove it of a run: every notice
has an id, the name flow code gave it or its position, which takes effect once in a life; an
outcome is decided once and stays, `handed` only once a session took the
notice, decided at the task's end at the latest; a notice sent before its task started is written
as it starts; a resume gives a skipped task's notices the outcomes its record gave them, in the
order its `Arrivals` recorded; and the appends that fail."""

from __future__ import annotations

import threading
import time
from pathlib import Path

import pytest
from pydantic import BaseModel

import contraagent
from contraagent import Pipeline, agent_task
from contraagent._internal.backends import plugin_files
from contraagent._internal.contracts import mcp_server
from contraagent._internal.platform import envvars
from contraagent._internal.runs import arrivals, files, layout, notices
from contraagent.backends import Stop
from contraagent.testing import StubAgent, StubLaunch, fails, writes

BUDGET = {"max_turns": 5, "timeout_s": 60}


class Finding(BaseModel):
    id: str


class Report(BaseModel):
    count: int


class Verdict(BaseModel):
    real: bool


survey = agent_task("survey", instructions="Survey.", output=Report, emits=Finding, table=BUDGET)
verify = agent_task("verify", instructions="Verify.", output=Verdict, table=BUDGET)
#: A kind whose runner tries once: the queue retries a launch that never ran, with a start of its own.
once = agent_task("once", instructions="Once.", output=Report, table={**BUDGET, "retries": 0})


def emit_now(launch: StubLaunch, rows: list[Finding]) -> None:
    """Emit `rows` now, through the emit tool of the launch's contraagent MCP server."""
    table = plugin_files.mcp_servers(launch.launch.mcp_config)[mcp_server.SERVER]
    emitter = mcp_server.Emitter.from_env(table["env"])
    for row in rows:
        emitter.emit(row.model_dump(mode="json"))


def wait_for(ready, timeout: float = 10.0) -> bool:
    deadline = time.monotonic() + timeout
    while not ready():
        if time.monotonic() > deadline:
            return False
        time.sleep(0.02)
    return True


def pipeline(tmp_path: Path, agent: StubAgent) -> Pipeline:
    return Pipeline(
        {"run": {"retry_wait_s": 0}}, runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None
    )


def rows_of(run_dir: Path, key: str) -> list[dict]:
    """The rows of a task's notices log, without their times and sessions."""
    drop = ("at", "session")
    return [{k: v for k, v in row.items() if k not in drop} for row in files.read_rows(notices.path_of(run_dir, key))]


def log_of(launch: StubLaunch) -> str:
    return launch.launch.env[envvars.NOTICES]


def test_an_id_takes_effect_once_in_a_life_and_handed_needs_a_session_that_took_it(tmp_path):
    """A second notice of an id and its text adds no row and reads the first's outcome; one of the
    id with another text is refused `reused` and recorded. `handed` comes once a session took it."""

    def surveys(launch):
        emit_now(launch, [Finding(id="a")])
        log = log_of(launch)
        assert wait_for(lambda: len(notices.read(log).refused) == 1)  # the flow sent its three
        assert notices.read(log).outcome(0) is None  # sent, and no session took it yet
        taken = notices.take(log, launch.launch.env[envvars.SESSION], "turn")
        return writes(Report(count=len(taken)))

    async def flow():
        s = survey("alpha")
        async for _ in s:
            sent = [s.notify("Look at the tests.", id="tests") for _ in range(2)] + [s.notify("Look at the docs.", id="tests")]
        report = await s
        return report.count, [await n for n in sent], [(n.key, n.id, n.text) for n in sent][2]

    report = pipeline(tmp_path, StubAgent({"survey": surveys})).run(flow, run_id="r")
    assert report.ok and report.value == (1, ["handed", "handed", "reused"], ("survey-alpha", "tests", "Look at the docs."))
    assert rows_of(report.run_dir, "survey-alpha") == [
        {"sent": "Look at the tests.", "sender": "flow", "id": "tests"},
        {"refused": "reused", "text": "Look at the docs.", "id": "tests"},
        {"handed": [0], "point": "turn"},
        {"closed": True},
    ]
    held = notices.read(notices.path_of(report.run_dir, "survey-alpha"))
    assert held.outcome(0) == "handed" and held.life_ended(0)  # final: the life's end changes it no more


def test_a_notice_no_session_took_is_untaken_at_its_task_s_end_and_arrives_before_the_result(tmp_path):
    """The outcome is decided as the task ends, before its result is given, so an `Arrivals` gives
    it after the row the task emitted before it and before the result; a resume that skips the
    task follows the record and reads the same outcome."""

    def surveys(launch):
        emit_now(launch, [Finding(id="a")])
        assert wait_for(lambda: len(notices.read(log_of(launch)).notices) == 1)
        return writes(Report(count=1))  # and takes no notice

    async def flow():
        s = survey("alpha")
        async for _ in s:
            sent = s.notify("Stop after this one.", id="stop")
            break
        arrived = contraagent.arrivals(sent, s)
        order = [("outcome" if item is sent else "result") async for _, item in arrived if item is sent or item is s]
        return order, await sent

    agent = StubAgent({"survey": surveys})
    first = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert first.ok and first.value == (["outcome", "result"], "untaken")
    recorded = arrivals.read(arrivals.path_of(first.run_dir)).rows
    assert [(r.item, r.mark) for r in recorded] == [
        (arrivals.ArrivalItem("survey-alpha", row=0), 0),
        (arrivals.ArrivalItem("survey-alpha", notice=0), arrivals.NoticeMark(0)),
        (arrivals.ArrivalItem("survey-alpha"), files.read_rows(first.run_dir / layout.JOURNAL)[-1]["attempt_id"]),
    ]
    again = pipeline(tmp_path, agent).run(flow, run_id="r", resume=True)
    assert again.ok and again.value == first.value and again.results["survey-alpha"].stop == "skipped"
    assert arrivals.read(arrivals.path_of(again.run_dir)).rows == recorded  # followed: nothing written


def test_a_notice_sent_before_its_task_starts_is_written_as_it_starts(tmp_path):
    seen: list[tuple[notices.Notice, ...]] = []
    run_dir = tmp_path / "runs" / "r"

    def verifies(launch):  # runs while the survey waits for it
        seen.append(notices.read(notices.path_of(run_dir, "survey-alpha")).notices)
        return writes(Verdict(real=True))

    async def flow():
        v = verify("first")
        s = survey.options(after=[v])("alpha")
        sent = s.notify("Look at the tests too.", id="tests")
        await s
        return await sent

    agent = StubAgent({"verify": verifies, "survey": writes(Report(count=0))})
    report = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert report.ok and report.value == "handed" and seen == [()]
    assert "Look at the tests too." in next(launch.prompt for launch in agent.launches if launch.key == "survey-alpha")


def test_a_resume_gives_a_skipped_task_s_notices_the_outcomes_its_record_holds(tmp_path):
    """Of a task a resume skipped, a notice whose id the recorded life holds, of the same text,
    reads that notice's outcome and adds no row; another text is refused `reused`; a notice whose
    id, a name or its position, the record does not hold is refused `ended`. Each refusal is
    recorded with its id."""
    resumed = False

    async def flow():
        s = survey("alpha")
        first = s.notify("Look at the tests.", id="tests")
        if not resumed:
            await s
            return [await first]
        sent = [first, s.notify("Look at the docs.", id="tests"), s.notify("Look again."), s.notify("New.", id="new")]
        await s
        return [await n for n in sent]

    agent = StubAgent({"survey": writes(Report(count=1))})
    report = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert report.ok and report.value == ["handed"]
    before = rows_of(report.run_dir, "survey-alpha")
    resumed = True
    again = pipeline(tmp_path, agent).run(flow, run_id="r", resume=True)
    assert again.ok and again.value == ["handed", "reused", "ended", "ended"] and len(agent.launches) == 1
    assert rows_of(again.run_dir, "survey-alpha")[len(before) :] == [
        {"reopened": True},
        {"closed": True},
        {"refused": "reused", "text": "Look at the docs.", "id": "tests"},
        {"refused": "ended", "text": "Look again.", "id": {"call": "0", "number": 2}},
        {"refused": "ended", "text": "New.", "id": "new"},
    ]


def test_a_resume_gives_a_notice_sent_again_at_its_position_the_outcome_its_record_holds(tmp_path):
    """A notice flow code gives no name has its position as its id: the flow call that sent it and
    its number among that flow call's notices to the task. Of a task a resume skipped, a notice
    sent again at a position the recorded life holds, of the same text, reads that notice's outcome
    and adds no row; another text there is refused `reused`, and a notice at a position the record
    does not hold is refused `ended`."""
    resumed = False

    async def flow():
        s = survey("alpha")
        texts = ["Look at the tests.", "Look at the code.", "Look again."] if resumed else ["Look at the tests.", "Look at the docs."]
        sent = [s.notify(text) for text in texts]
        await s
        return [await n for n in sent], [n.id for n in sent]

    agent = StubAgent({"survey": writes(Report(count=1))})
    report = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert report.ok and report.value == (["handed", "handed"], [None, None])  # a position is no name
    before = rows_of(report.run_dir, "survey-alpha")
    assert [row.get("id") for row in before if "sent" in row] == [{"call": "0", "number": 0}, {"call": "0", "number": 1}]
    resumed = True
    again = pipeline(tmp_path, agent).run(flow, run_id="r", resume=True)
    assert again.ok and again.value[0] == ["handed", "reused", "ended"] and len(agent.launches) == 1
    assert again.results["survey-alpha"].stop == "skipped"
    assert rows_of(again.run_dir, "survey-alpha")[len(before) :] == [
        {"reopened": True},
        {"closed": True},
        {"refused": "reused", "text": "Look at the code.", "id": {"call": "0", "number": 1}},
        {"refused": "ended", "text": "Look again.", "id": {"call": "0", "number": 2}},
    ]


def test_a_resume_follows_the_record_through_a_refused_notice(tmp_path):
    """The record marks the outcome of a refused notice with its refusal, and a resume that skips the
    task gives the notice that refusal again, so it follows the record through it: the flow code
    reads the items in the order recorded, although they arrive in another order now."""
    resumed = False
    run_dir = tmp_path / "runs" / "r"

    def surveys(launch):  # alpha ends once the notice to beta was refused
        if launch.key == "survey-alpha":
            assert wait_for(lambda: len(notices.read(notices.path_of(run_dir, "survey-beta")).refused) == 1)
        return writes(Report(count=1))

    async def flow():
        s, t = survey("alpha"), survey("beta")
        await t
        if resumed:
            await s  # alpha's result is given before the notice is refused
        sent = t.notify("Too late.", id="late")
        order = [("outcome" if item is sent else "result") async for _, item in contraagent.arrivals(sent, s)]
        return order, await sent

    agent = StubAgent({"survey": surveys})
    first = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert first.ok and first.value == (["outcome", "result"], "ended")
    recorded = arrivals.read(arrivals.path_of(first.run_dir)).rows
    assert [(r.item, r.mark) for r in recorded][0] == (arrivals.ArrivalItem("survey-beta", notice=0), arrivals.NoticeMark("ended"))
    resumed = True
    again = pipeline(tmp_path, agent).run(flow, run_id="r", resume=True)
    assert again.ok and again.value == first.value and len(agent.launches) == 2
    assert arrivals.read(arrivals.path_of(again.run_dir)).rows == recorded  # followed: nothing written


def failing_once(monkeypatch: pytest.MonkeyPatch, what: str) -> list[str]:
    """The next append of a notices row that holds `what` fails, as on a full disk: none of the
    rows of that append is written. The texts of the rows it refused."""
    refused: list[str] = []

    def failing(real):
        def append(path, lines, **kwargs):
            lines = list(lines)
            if not refused and any(what in line for line in lines):
                refused.extend(lines)
                raise OSError(28, "No space left on device")
            return real(path, lines, **kwargs)

        return append

    for name in ("append_lines", "append_or_none"):
        monkeypatch.setattr(notices, name, failing(getattr(notices, name)))
    return refused


def test_a_notice_whose_append_fails_raises_and_its_id_takes_effect_when_sent_again(tmp_path, monkeypatch):
    refused = failing_once(monkeypatch, '"id": "tests"')

    def surveys(launch):
        emit_now(launch, [Finding(id="a")])
        assert wait_for(lambda: len(notices.read(log_of(launch)).notices) == 1)
        notices.take(log_of(launch), launch.launch.env[envvars.SESSION], "turn")
        return writes(Report(count=1))

    async def flow():
        s = survey("alpha")
        async for _ in s:
            with pytest.raises(OSError, match="No space left"):
                s.notify("Look at the tests.", id="tests")
            sent = s.notify("Look at the tests.", id="tests")
        await s
        return await sent, sent

    report = pipeline(tmp_path, StubAgent({"survey": surveys})).run(flow, run_id="r")
    assert report.ok and report.value[0] == "handed" and repr(report.value[1]) == "SentNotice(survey-alpha#0, id='tests')"
    assert refused and report.summary["record_failures"] == {"notices": 1}
    assert rows_of(report.run_dir, "survey-alpha")[0] == {"sent": "Look at the tests.", "sender": "flow", "id": "tests"}


def test_held_notices_whose_append_fails_at_a_start_are_written_at_the_next_start(tmp_path, monkeypatch):
    """The notices the run held stay held when their append at the task's start fails: the attempt
    runs without them, and the retry's start writes them, in the order sent."""
    failing_once(monkeypatch, '"sender": "flow"')
    prompts: list[str] = []

    def tries(launch):
        prompts.append(launch.prompt)
        return fails(Stop.API_ERROR) if launch.n == 1 else writes(Report(count=1))

    async def flow():
        s = once("alpha")
        sent = [s.notify("First."), s.notify("Second.", id="two")]
        await s
        return [await n for n in sent]

    report = pipeline(tmp_path, StubAgent({"once": tries})).run(flow, run_id="r")
    assert report.ok and report.value == ["handed", "handed"] and len(prompts) == 2
    assert "First." not in prompts[0] and "First." in prompts[1] and prompts[1].index("First.") < prompts[1].index("Second.")


def test_held_notices_whose_append_fails_at_an_end_are_decided_all_the_same(tmp_path, monkeypatch):
    """As a task ends before it starts (here cancelled while it waits for another), the run writes
    the notices it held after the log closed; when that append fails, it decides each as the
    append would have, and flow code reads it."""
    refused = failing_once(monkeypatch, '"refused"')
    cancelled = threading.Event()

    def verifies(launch):  # holds the survey queued until the flow cancelled it
        assert cancelled.wait(10)
        return writes(Verdict(real=True))

    async def flow():
        first = verify("first")
        s = survey.options(cancel_unawaited=True, after=[first])("alpha")
        await verify("second")
        arrived = contraagent.arrivals(s)
        sent = s.notify("Look again.", id="again")  # held: the survey has not started
        await arrived.aclose()  # nothing waits for the survey any more: it is cancelled while queued
        cancelled.set()
        await first
        return await sent

    agent = StubAgent({"verify": lambda launch: verifies(launch) if launch.unit == "first" else writes(Verdict(real=True))})
    report = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert report.value == "ended" and report.results["survey-alpha"].stop == "cancelled" and refused
    assert not any("refused" in row for row in rows_of(report.run_dir, "survey-alpha"))


def test_held_notices_decided_in_memory_are_decided_in_the_order_sent(tmp_path, monkeypatch):
    """The notices the run decides in memory at an end are decided as the append would have
    decided them: in the order sent, each against the rows the ones before it would have
    appended, so of two notices with one id and two texts the second is refused `reused`."""
    refused = failing_once(monkeypatch, '"refused"')
    cancelled = threading.Event()

    def verifies(launch):  # holds the survey queued until the flow cancelled it
        assert cancelled.wait(10)
        return writes(Verdict(real=True))

    async def flow():
        first = verify("first")
        s = survey.options(cancel_unawaited=True, after=[first])("alpha")
        await verify("second")
        arrived = contraagent.arrivals(s)
        sent = [s.notify("Look again.", id="again"), s.notify("Look once more.", id="again")]
        await arrived.aclose()
        cancelled.set()
        await first
        return [await n for n in sent]

    agent = StubAgent({"verify": lambda launch: verifies(launch) if launch.unit == "first" else writes(Verdict(real=True))})
    report = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert report.value == ["ended", "reused"] and refused
    assert not any("refused" in row for row in rows_of(report.run_dir, "survey-alpha"))


def closing_fails(monkeypatch: pytest.MonkeyPatch) -> list[str]:
    """Every append of a `closed` row of a notices log fails, as on a full disk; the logs it was
    refused for."""
    refused: list[str] = []
    real = notices._append

    def append(log, row):
        if row.get("closed") is True:
            refused.append(str(log))
            raise OSError(28, "No space left on device")
        real(log, row)

    monkeypatch.setattr(notices, "_append", append)
    return refused


def test_a_notice_is_decided_at_its_task_s_end_although_the_closed_row_cannot_be_written(tmp_path, monkeypatch):
    """The run knows the life ended whether or not its `closed` row reaches the file: a notice no
    session took is `untaken` at the task's end, a notice sent after it is refused `ended`, and a
    resume writes the missing row before anything starts."""
    refused = closing_fails(monkeypatch)

    def surveys(launch):
        emit_now(launch, [Finding(id="a")])
        assert wait_for(lambda: len(notices.read(log_of(launch)).notices) == 1)
        return writes(Report(count=1))  # takes no notice

    async def flow():
        s = survey("alpha")
        async for _ in s:
            sent = s.notify("Stop after this one.", id="stop")
            break
        await s
        late = s.notify("Too late.")
        return [await sent, await late]

    report = pipeline(tmp_path, StubAgent({"survey": surveys})).run(flow, run_id="r")
    assert report.ok and report.value == ["untaken", "ended"] and refused
    assert report.summary["record_failures"][layout.NOTICES] >= 1
    log = notices.path_of(report.run_dir, "survey-alpha")
    assert not notices.read(log).closed  # the file lacks the row the run could not write
    monkeypatch.undo()
    again = pipeline(tmp_path, StubAgent({"survey": surveys})).run(flow, run_id="r", resume=True)
    assert again.ok and again.value == ["untaken", "ended"]
    shapes = [next(iter(row)) for row in rows_of(report.run_dir, "survey-alpha")]
    assert shapes[:4] == ["sent", "refused", "closed", "reopened"]  # the row the resume wrote before it queued the task


def test_a_new_life_begins_after_the_closed_row_the_run_could_not_write(tmp_path):
    """A new life of a task whose `closed` row the run could not write begins after that row: the
    run writes both in one append (`notices.reopen` with `ended`)."""
    log = tmp_path / "notices" / "t.jsonl"
    notices.send(log, "Use base 10.", sender="flow")
    notices.reopen(log)  # the current life goes on: it did not end
    assert notices.read(log).life == 0
    notices.reopen(log, ended=True)
    now = notices.read(log)
    assert now.life == 1 and not now.closed and [n.eligible(1) for n in now.notices] == [False]
    assert [next(iter(row)) for row in files.read_rows(log)] == ["sent", "closed", "reopened"]
    assert notices.ended_at(1)([{"sent": "a"}, {"sent": "b"}]) == [{"sent": "a"}, {"closed": True}, {"sent": "b"}]
    assert notices.ended_at(None)([{"sent": "a"}]) == [{"sent": "a"}, {"closed": True}]
