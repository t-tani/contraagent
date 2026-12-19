"""Questions that a running agent task asks flow code, and flow code's answers, joined as
`lean/Contraagent/Pipeline/Pipeline.lean` says: a question reaches flow code through `async for`
over the task's `Pending`, which gives the task's rows and questions in the order the task sent
them, `Ask.answer` sends the answer to the task's notices log, a question that no flow call reads
is answered at once with no value, a task whose question has no answer stops and waits, queued,
holding no slot, until the answer comes, and then goes on with its attempt; the run answers with
no value the questions the waiting tasks wait for when nothing else will, one cap (`max_emitted`)
counts a life's rows and questions together, a resume skips a finished task whatever it was
answered, and a skipped task's questions reach flow code among its rows as the task sent them,
before its result, and their answers are refused."""

from __future__ import annotations

import asyncio
import contextlib
import dataclasses
import threading
import time
from collections.abc import Callable
from datetime import UTC, datetime, timedelta
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest
from pydantic import BaseModel, Field

from contraagent import Ask, ConfigError, Pipeline, Task, TaskResult, agent_task, python_task
from contraagent._internal.backends import plugin_files
from contraagent._internal.backends.notice_hooks import notice as notice_hook
from contraagent._internal.contracts import mcp_server
from contraagent._internal.contracts.calls import CallFile
from contraagent._internal.contracts.contract import answer_prompt
from contraagent._internal.dispatch.queue import WorkQueue, going_on
from contraagent._internal.dispatch.records import QuotaReading
from contraagent._internal.dispatch.task import STOP_ASKED
from contraagent._internal.execution.run import Run
from contraagent._internal.execution.runner import AgentRunner
from contraagent._internal.pipeline import pipeline as pipeline_module
from contraagent._internal.platform import envvars
from contraagent._internal.runs import emitted, files, layout, notices
from contraagent._internal.runs import spend as spend_log
from contraagent.backends import Stop
from contraagent.config import PipelineConfig
from contraagent.testing import StubAgent, StubLaunch, asks, fails, rate_limited, writes

BUDGET = {"max_turns": 5, "timeout_s": 30}


class Question(BaseModel):
    command: str


class Answer(BaseModel):
    passed: bool
    output: str = ""


class Review(BaseModel):
    verdict: str


class Checked(BaseModel):
    passed: bool


review = agent_task("review", instructions="Review.", output=Review, asks=Question, answers=Answer, table=BUDGET)


@python_task(kind="check")
def check(command: str) -> Checked:
    return Checked(passed=command != "ruff")


def pipeline(tmp_path: Path, agent: StubAgent) -> Pipeline:
    return Pipeline(PipelineConfig({}), runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None)


def rows(path: Path) -> list[dict]:
    return [{k: v for k, v in row.items() if k != "at"} for row in files.read_rows(path)]


def reviews(launch: StubLaunch) -> object:
    """Ask flow code to run two commands, then write a verdict of what it answered."""

    def verdict(first: object, second: object) -> Review:
        return Review(verdict=f"{first} | {second}")

    return asks(Question(command="pytest"), lambda first: asks(Question(command="ruff"), lambda second: verdict(first, second)))


def test_flow_code_reads_each_question_once_and_its_answer_reaches_the_task(tmp_path):
    seen: list[tuple[int, str]] = []

    async def flow():
        r = review("a")
        async for ask in r:
            assert isinstance(ask, Ask) and isinstance(ask.question, Question)
            seen.append((ask.number, ask.question.command))
            ran = await check(ask.question.command)
            ask.answer(Answer(passed=ran.passed, output=ask.question.command))
        return (await r).verdict

    agent = StubAgent({"review": reviews})
    report = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert report.ok, report.failed
    assert seen == [(0, "pytest"), (1, "ruff")]
    assert report.value == "{'passed': True, 'output': 'pytest'} | {'passed': False, 'output': 'ruff'}"
    log = rows(notices.path_of(report.run_dir, "review-a"))
    sent = [row for row in log if "sent" in row]
    assert [(row["answers"]["number"], row["sender"]) for row in sent] == [(0, "flow"), (1, "flow")]
    assert {row["answered"] for row in log if "answered" in row} == {0, 1}  # handed to each session that asked
    asked = [row for row in rows(emitted.path_of(report.run_dir, "review-a")) if row.get("asked")]
    assert [(row["number"], row["question"]) for row in asked] == [(0, {"command": "pytest"}), (1, {"command": "ruff"})]
    [row] = [r for r in files.read_rows(report.run_dir / layout.JOURNAL) if r["key"] == "review-a"]
    assert row["notified"] is True and row["life"] == 0
    assert agent.launches_of("review-a")[0].call.asks.answers_json_schema == Answer.model_json_schema()


def test_a_question_that_no_flow_call_reads_is_answered_at_once_with_no_value(tmp_path):
    async def flow():
        return (await review("a")).verdict

    report = pipeline(tmp_path, StubAgent({"review": reviews})).run(flow, run_id="r")
    assert report.ok, report.failed
    assert report.value == "None | None"
    sent = [row for row in rows(notices.path_of(report.run_dir, "review-a")) if "sent" in row]
    assert [(row["sent"], row["answers"]["number"]) for row in sent] == [(notices.NO_READER, 0), (notices.NO_READER, 1)]


def test_a_flow_call_that_awaits_the_task_it_must_answer_does_not_keep_the_run_waiting(tmp_path):
    async def flow():
        r = review("a")
        aiter(r)  # a reader, open and never read: the flow call waits for the task that waits for it
        return (await r).verdict

    report = pipeline(tmp_path, StubAgent({"review": reviews})).run(flow, run_id="r")
    assert report.ok, report.failed
    assert report.value == "None | None"
    sent = [row for row in rows(notices.path_of(report.run_dir, "review-a")) if "sent" in row]
    assert [(row["sent"], row["answers"]["number"]) for row in sent] == [(notices.NO_ANSWER, 0), (notices.NO_ANSWER, 1)]


def test_a_second_answer_and_an_answer_of_another_model_raise_and_change_nothing(tmp_path):
    raised: list[str] = []

    async def flow():
        r = review("a")
        async for ask in r:
            try:
                ask.answer(Checked(passed=True))
            except TypeError:
                raised.append("type")
            ask.answer(Answer(passed=True))
            try:
                ask.answer(Answer(passed=False))
            except RuntimeError:
                raised.append("again")
        return (await r).verdict

    report = pipeline(tmp_path, StubAgent({"review": reviews})).run(flow, run_id="r")
    assert report.ok, report.failed
    assert raised == ["type", "again", "type", "again"]
    sent = [row for row in rows(notices.path_of(report.run_dir, "review-a")) if "sent" in row]
    assert [row["answers"]["number"] for row in sent] == [0, 1]


@pytest.mark.parametrize("again", [True, False])
def test_an_answer_that_cannot_be_written_raises_and_leaves_the_question_open(tmp_path, monkeypatch, again):
    real = notices.send_answer
    failed: list[int] = []

    def full_disk(log, life, question, text, *, ended=False):
        if not failed:
            failed.append(question)
            raise OSError(28, "No space left on device")
        return real(log, life, question, text, ended=ended)

    monkeypatch.setattr(notices, "send_answer", full_disk)

    async def flow():
        r = review("a")
        questions = aiter(r)
        ask = await anext(questions)
        try:
            ask.answer(Answer(passed=True))
        except OSError:
            if again:  # flow code may answer it again
                ask.answer(Answer(passed=True, output="again"))
        async for later in questions:
            later.answer(Answer(passed=True))
        return (await r).verdict

    report = pipeline(tmp_path, StubAgent({"review": reviews})).run(flow, run_id="r")
    assert report.ok, report.failed
    sent = [row for row in rows(notices.path_of(report.run_dir, "review-a")) if "sent" in row]
    first = '{"passed":true,"output":"again"}' if again else notices.NO_ANSWER  # else the run's close answers it
    assert failed == [0] and sent[0] == {"sent": first, "sender": "flow", "answers": {"life": 0, "number": 0}}


def test_a_resume_skips_a_task_that_got_answers_refuses_them_again_and_gives_a_notice_its_record(tmp_path):
    """A finished attempt's result is final: the answers its life got are part of its record.
    Flow code that runs again reads the recorded questions and the result; the answers it sends
    again reach a life that ended, and are refused and recorded, with no number. The notice it
    sends again has the id of the recorded one, its position, with the same text: it reads that
    notice's outcome, the refusal the first invocation gave it, and adds no row."""

    async def flow():
        r = review("a")
        async for ask in r:
            ask.answer(Answer(passed=ask.number == 0))
        done = await r
        thanks = r.notify("Thanks.")
        return done.verdict, await thanks

    agent = StubAgent({"review": reviews})
    first = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert first.ok, first.failed
    assert first.value[1] == "ended"  # sent once the task ended
    # A launch for each question it waits on, and one that writes the verdict.
    assert len(agent.launches_of("review-a")) == 3
    log = notices.path_of(first.run_dir, "review-a")
    before = rows(log)
    assert before[-1] == {"refused": "ended", "text": "Thanks.", "id": {"call": "0", "number": 0}}
    asked = rows(emitted.path_of(first.run_dir, "review-a"))
    again = pipeline(tmp_path, agent).run(flow, run_id="r", resume=True)
    assert again.ok, again.failed
    assert again.results["review-a"].stop == "skipped" and again.value == first.value
    assert len(agent.launches_of("review-a")) == 3 and rows(emitted.path_of(again.run_dir, "review-a")) == asked
    after = rows(log)
    assert after[: len(before)] == before
    refused = [(row["refused"], row["text"], (row.get("answers") or {}).get("number")) for row in after[len(before) :] if "refused" in row]
    assert refused == [("ended", '{"passed":true,"output":""}', 0), ("ended", '{"passed":false,"output":""}', 1)]
    assert not any("sent" in row for row in after[len(before) :])
    held = notices.read(log)
    assert held.closed and [n.number for n in held.notices] == [0, 1]  # the answers of the first run only


def test_a_skipped_task_s_questions_reach_flow_code_before_its_result_and_its_answers_are_refused(tmp_path, monkeypatch):
    # The task ends before the poll finds its questions: they reach the driver with its result, and
    # flow code's answers to them are refused. A resume skips the task, and refuses them again.
    monkeypatch.setattr(pipeline_module._Wiring, "poll_ask", lambda self, key: False)
    monkeypatch.setattr(AgentRunner, "_unanswered", staticmethod(lambda launch, given: None))  # it does not wait for them
    order: list[str] = []

    async def flow():
        r = review("a")
        questions = aiter(r)
        done = await r
        order.append("result")
        async for ask in questions:
            order.append(ask.question.command)
            ask.answer(Answer(passed=True))
        return done.verdict

    def asks_and_ends(launch: StubLaunch) -> object:
        asker = mcp_server.Asker(launch.call, session=launch.launch.env[envvars.SESSION], attempt=0)
        for command in ("pytest", "ruff"):
            asker.ask({"command": command})
        return writes(Review(verdict="ended"))

    agent = StubAgent({"review": asks_and_ends})
    first = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert first.ok, first.failed
    assert order == ["result", "pytest", "ruff"]
    monkeypatch.undo()
    order.clear()

    async def reads_first():
        r = review("a")
        async for ask in r:
            order.append(ask.question.command)
            ask.answer(Answer(passed=False))
        order.append("result")
        return (await r).verdict

    again = pipeline(tmp_path, agent).run(reads_first, run_id="r", resume=True)
    assert again.ok, again.failed
    assert len(agent.launches_of("review-a")) == 1 and again.value == "ended"
    assert order == ["pytest", "ruff", "result"]
    log = rows(notices.path_of(again.run_dir, "review-a"))
    refused = [(row["refused"], row["answers"]["number"]) for row in log if "refused" in row]
    assert refused == [("ended", 0), ("ended", 1)] * 2 and not any("sent" in row for row in log)


class Finding(BaseModel):
    id: str


triage = agent_task("triage", instructions="Triage.", output=Review, emits=Finding, asks=Question, answers=Answer, table=BUDGET)


def emit_now(launch: StubLaunch, ids: str) -> None:
    """Emit a row of each id of `ids` now, through the emit tool of the launch's contraagent MCP
    server, as its coding agent does in the middle of its work."""
    table = plugin_files.mcp_servers(launch.launch.mcp_config)[mcp_server.SERVER]
    emitter = mcp_server.Emitter.from_env(table["env"])
    for id in ids:
        emitter.emit({"id": id})


def triages(launch: StubLaunch) -> object:
    """Emit the row a, ask pytest, emit the row b once answered, ask ruff, and write the verdict with
    the row c: each session emits only the rows its round reaches first."""

    def after_pytest(answer: object) -> object:
        if launch.n == 2:  # the answer round of pytest
            emit_now(launch, "b")
        return asks(Question(command="ruff"), lambda answer: writes(Review(verdict="done"), emits=[Finding(id="c")]))

    if launch.n == 1:
        emit_now(launch, "a")
    return asks(Question(command="pytest"), after_pytest)


async def _read_in_order():
    """Read the triage's rows and questions with one reader, answering each question: what it is
    given, in order, then the result."""
    t = triage("a")
    seen: list[str] = []
    async for item in t:
        if isinstance(item, Ask):
            seen.append(f"ask {item.question.command}")
            item.answer(Answer(passed=True))
        else:
            seen.append(f"row {item.id}")
    seen.append(f"result {(await t).verdict}")
    return seen


def test_a_reader_gives_a_task_s_rows_and_questions_in_the_order_it_sent_them_also_on_a_resume(tmp_path):
    """A question the task asked after a row comes after that row, and a row it emitted after a
    question after that question. A resume that skips the task gives them in the same order, from
    where each question came among the rows of the life its record names, before the result."""
    agent = StubAgent({"triage": triages})
    first = pipeline(tmp_path, agent).run(_read_in_order, run_id="r")
    assert first.ok, first.failed
    order = ["row a", "ask pytest", "row b", "ask ruff", "row c", "result done"]
    assert first.value == order
    log = emitted.path_of(first.run_dir, "triage-a")
    assert emitted.count_of(log, 0) == 3 and emitted.asks_after_of(log, 0) == [1, 2]
    launches = len(agent.launches)
    again = pipeline(tmp_path, agent).run(_read_in_order, run_id="r", resume=True)
    assert again.ok, again.failed
    assert again.results["triage-a"].stop == "skipped" and len(agent.launches) == launches
    assert again.value == order


def test_no_take_hands_an_answer_and_a_new_session_is_told_the_answers_handed(tmp_path):
    log = notices.path_of(tmp_path, "t")
    assert notices.send_answer(log, 0, 0, '{"passed":true}') == 0
    assert notices.send_answer(log, 0, 0, '{"passed":false}') is None  # one answer of each question
    assert notices.send(log, "note", sender="flow") == 1
    assert [n.number for n in notices.take(log, "0.a", "turn")] == [1]
    assert notices.told_answers(log, 0) == []
    assert not notice_hook.pending(str(log), "0.a")
    assert notices.hand_answer(log, "0.a", 1, 0) is None  # the question 0 of another life
    handed = notices.hand_answer(log, "0.a", 0, 0)
    assert handed is not None and handed.text == '{"passed":true}' and handed.answers == (0, 0)
    assert [n.number for n in notices.told_answers(log, 0)] == [0] and notices.told_answers(log, 1) == []
    notices.close(log)
    assert notices.hand_answer(log, "0.b", 0, 0) is None
    assert notices.send_answer(log, 0, 1, "x") is None and notices.read(log).refused[-1].answers == (0, 1)


def test_a_question_asked_again_waits_for_the_first_and_the_cap_refuses_new_ones(tmp_path):
    log = emitted.path_of(tmp_path, "t")
    assert emitted.ask(log, {"a": 1}, max_emitted=1, attempt=0, session="0.a") == "not_begun"
    emitted.begin(log, "", 0)
    assert emitted.ask(log, {"a": 1, "b": 2}, max_emitted=1, attempt=0, session="0.a") == 0
    assert emitted.ask(log, {"b": 2, "a": 1}, max_emitted=1, attempt=1, session="1.b") == 0  # the same question
    assert emitted.ask(log, {"a": 2}, max_emitted=1, attempt=1, session="1.b") == "full"
    assert [q.number for q in emitted.told_asks(log)] == [0] and emitted.asks_after_of(log, 0) is None
    emitted.finish(log)
    assert emitted.ask(log, {"a": 3}, max_emitted=None, attempt=1, session="1.b") == "ended"
    assert emitted.asks_after_of(log, 0) == [0] and emitted.count_of(log, 0) == 0


def test_max_emitted_counts_the_rows_and_the_questions_of_a_life_together(tmp_path):
    """A question is no row: it changes no number of a row and no count of the life's end. The
    cap bounds both together, and a reader knows how many rows came before each question."""
    log = emitted.path_of(tmp_path, "t")
    emitted.begin(log, "", 0)
    assert emitted.emit(log, {"n": 0}, max_emitted=3, attempt=0, session="0.a") == 0
    assert emitted.ask(log, {"q": "first"}, max_emitted=3, attempt=0, session="0.a") == 0
    assert emitted.emit(log, {"n": 1}, max_emitted=3, attempt=0, session="0.a") == 1  # the second row is row 1
    assert emitted.emit(log, {"n": 2}, max_emitted=3, attempt=0, session="0.a") == "full"
    assert emitted.ask(log, {"q": "second"}, max_emitted=3, attempt=0, session="0.a") == "full"
    assert emitted.ask(log, {"q": "first"}, max_emitted=3, attempt=0, session="0.a") == 0  # that one: nothing new
    assert emitted.ask(log, {"q": "second"}, max_emitted=4, attempt=0, session="0.a") == 1
    assert emitted.emit(log, {"n": 2}, max_emitted=4, attempt=0, session="0.a") == "full"
    emitted.finish(log)
    assert emitted.count_of(log, 0) == 2 and emitted.asks_after_of(log, 0) == [1, 2]


@pytest.mark.parametrize(
    ("given", "says"),
    [
        ({"asks": Question}, "asks= is given without answers="),
        ({"answers": Answer}, "answers= is given without asks="),
        ({"table": {"max_emitted": 2}}, "max_emitted caps the rows and questions a task sends: give emits= or asks="),
        ({"table": {"max_asks": 2}}, "'max_asks' is not one"),
        ({"asks": dict, "answers": Answer}, "asks must be a pydantic model"),
        ({"asks": Question, "answers": Answer, "tools": (), "output_from": "message"}, "cannot ask questions"),
    ],
)
def test_a_declaration_of_questions_is_checked(given, says):
    with pytest.raises(TypeError, match=says):
        agent_task("asker", instructions="Ask.", output=Review, **given)


def test_max_emitted_caps_a_kind_that_only_asks_and_is_a_whole_number_of_one_or_more():
    with pytest.raises(ConfigError, match=r"\[tasks.review\].max_emitted = 0 is not a whole number of 1 or more"):
        PipelineConfig({"tasks": {"review": {"max_emitted": 0}}}).task_tables()
    capped = agent_task("capped", instructions="Ask.", output=Review, asks=Question, answers=Answer, table={"max_emitted": 3})
    assert capped.config == {"max_emitted": 3}


def test_a_config_key_max_asks_says_it_is_merged_into_max_emitted(tmp_path):
    toml = tmp_path / "pipeline.toml"
    toml.write_text("[defaults]\nmax_asks = 3\n\n[tasks.review]\nmax_asks = 2\n", encoding="utf-8")
    config = PipelineConfig.load(toml)
    merged = r"'max_asks' \(merged into max_emitted, which counts rows and questions together\)"
    with pytest.raises(ConfigError, match=r"\[tasks.review\] has unknown keys " + merged):
        config.task_tables()
    with pytest.raises(ConfigError, match=merged):
        config.defaults()


def test_reading_the_questions_of_a_kind_that_asks_none_raises(tmp_path):
    plain = agent_task("plain", instructions="Plain.", output=Review, table=BUDGET)

    async def flow():
        with pytest.raises(TypeError, match="asks no questions"):
            aiter(plain("a"))
        return (await plain("a")).verdict

    report = pipeline(tmp_path, StubAgent({"plain": writes(Review(verdict="ok"))})).run(flow, run_id="r")
    assert report.ok, report.failed


# --- what an earlier review found ----------------------------------------------------------------


class Aliased(BaseModel):
    passed: bool = Field(alias="testsPassed")


aliased = agent_task("aliased", instructions="Review.", output=Review, asks=Question, answers=Aliased, table=BUDGET)
asking = agent_task("asking", instructions="Ask.", output=Review, asks=Question, answers=Answer, table={"max_turns": 5, "timeout_s": 8})


def test_an_answer_is_the_json_of_the_schema_the_agent_is_given(tmp_path):
    got: list[object] = []

    def reply(launch: StubLaunch) -> object:
        return asks(Question(command="pytest"), lambda answer: (got.append(answer), Review(verdict="ok"))[1])

    async def flow():
        r = aliased("a")
        async for ask in r:
            ask.answer(Aliased(testsPassed=True))
        return (await r).verdict

    agent = StubAgent({"aliased": reply})
    report = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert report.ok, report.failed
    schema = agent.launches_of("aliased-a")[0].call.asks.answers_json_schema
    assert got == [{"testsPassed": True}] and set(schema["properties"]) == {"testsPassed"}


def test_a_kind_that_only_asks_gets_the_server_and_its_answer_round_resumes_the_session(tmp_path):
    seen: list[StubLaunch] = []

    def reply(launch: StubLaunch) -> object:
        seen.append(launch)
        return asks(Question(command="pytest"), lambda answer: Review(verdict=str(answer)))

    async def flow():
        r = asking("a")
        async for ask in r:
            ask.answer(Answer(passed=True))
        return (await r).verdict

    report = pipeline(tmp_path, StubAgent({"asking": reply})).run(flow, run_id="r")
    assert report.ok, report.failed
    assert report.value == "{'passed': True, 'output': ''}"
    first, again = seen
    table = plugin_files.mcp_servers(first.launch.mcp_config or "")[mcp_server.SERVER]
    assert table["env"][envvars.SESSION] == first.launch.env[envvars.SESSION]
    assert first.launch.allowed_tools == (mcp_server.ASK_TOOL,) and "`ask` tool" in first.prompt and not first.resumed
    # The answer round: the same session, resumed with one sentence of its answer, on the same server.
    assert again.resumed and again.launch.env[envvars.SESSION] == first.launch.env[envvars.SESSION]
    assert again.prompt.endswith(answer_prompt(0)) and again.launch.mcp_config == first.launch.mcp_config
    [row] = [r for r in files.read_rows(report.run_dir / layout.JOURNAL) if r["key"] == "asking-a"]
    assert row["attempt"] == 0 and row["rounds"] == 2  # one attempt, whose session ran two rounds


def test_an_answer_with_no_value_that_cannot_be_written_leaves_the_question_to_the_close(tmp_path, monkeypatch):
    real = notices.send_answer
    failed: list[str] = []

    def full_disk(*args, **kwargs):
        if notices.NO_READER in args and not failed:
            failed.append(notices.NO_READER)
            raise OSError(28, "No space left on device")
        return real(*args, **kwargs)

    monkeypatch.setattr(notices, "send_answer", full_disk)

    async def flow():
        return (await asking("a")).verdict  # it reads no question: the run answers at once, and that append fails

    def reply(launch: StubLaunch) -> object:
        return asks(Question(command="pytest"), lambda answer: Review(verdict=str(answer)))

    report = pipeline(tmp_path, StubAgent({"asking": reply})).run(flow, run_id="r")
    assert report.ok, report.failed
    sent = [row for row in rows(notices.path_of(report.run_dir, "asking-a")) if "sent" in row]
    assert failed == [notices.NO_READER] and [row["sent"] for row in sent] == [notices.NO_ANSWER]


def test_an_answer_of_an_earlier_life_is_not_handed_to_a_later_question_of_the_same_number(tmp_path, monkeypatch):
    # The run cannot close the task's notices log (as the task ends, nor as the resume opens), so
    # the log's current life goes on into the resume, with the first invocation's answer in it.
    # The kind runs again on every resume (`on_resume="run_again"`): a resume skips a finished task
    # whatever it was answered.
    again_asking = agent_task(
        "asking",
        instructions="Ask.",
        output=Review,
        asks=Question,
        answers=Answer,
        on_resume="run_again",
        table={"max_turns": 5, "timeout_s": 8},
    )
    real = notices._append

    def cannot_close(log, row):
        if row.get("closed") is True:
            raise OSError(5, "Input/output error")
        real(log, row)

    monkeypatch.setattr(notices, "_append", cannot_close)
    got: list[object] = []

    def reply(launch: StubLaunch) -> object:
        return asks(Question(command="pytest"), lambda answer: (got.append(answer), Review(verdict="ok"))[1])

    def flow(output: str):
        async def answering():
            r = again_asking("a")
            async for ask in r:
                ask.answer(Answer(passed=True, output=output))
            return (await r).verdict

        return answering

    agent = StubAgent({"asking": reply})
    pipeline(tmp_path, agent).run(flow("first"), run_id="r")
    again = pipeline(tmp_path, agent).run(flow("second"), run_id="r", resume=True)
    assert again.ok, again.failed
    assert got == [{"passed": True, "output": "first"}, {"passed": True, "output": "second"}]


def test_a_task_that_waits_for_an_answer_holds_no_slot(tmp_path):
    """The answer needs a Python task, and the run has one slot: the review that waits gives it up."""

    async def flow():
        r = review("a")
        async for ask in r:
            ran = await check(ask.question.command)
            ask.answer(Answer(passed=ran.passed))
        return (await r).verdict

    def reply(launch: StubLaunch) -> object:
        return asks(Question(command="pytest"), lambda answer: Review(verdict=str(answer)))

    agent = StubAgent({"review": reply})
    report = Pipeline(
        {"run": {"max_concurrent": 1}}, runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None
    ).run(flow, run_id="r")
    assert report.ok, report.failed
    assert report.value == "{'passed': True, 'output': ''}"
    assert [launch.n for launch in agent.launches_of("review-a")] == [1, 2]


def test_reviews_that_each_wait_for_a_check_all_finish(tmp_path):
    async def review_change(change: str) -> str:
        r = review(change)
        async for ask in r:
            ran = await check.options(key=f"check-{change}-{ask.number}")(ask.question.command)
            ask.answer(Answer(passed=ran.passed))
        return (await r).verdict

    async def flow():
        return await asyncio.gather(*(review_change(change) for change in "abcd"))

    report = pipeline(tmp_path, StubAgent({"review": reviews})).run(flow, run_id="r")
    assert report.ok, report.failed
    assert report.value == ["{'passed': True, 'output': ''} | {'passed': False, 'output': ''}"] * 4


class _Asking:
    """A runner whose task stops `asked` on question 3 on its first run, and ends well when it goes on."""

    def __init__(self) -> None:
        self.ran: list[int | None] = []

    def config(self, task: Task) -> SimpleNamespace:
        return SimpleNamespace(max_concurrent=None)

    def run(self, task: Task) -> TaskResult:
        waited = going_on()
        self.ran.append(waited.question if waited is not None else None)
        if waited is None:
            return TaskResult(task=task, ok=False, stop=STOP_ASKED, question=3)
        return TaskResult(task=task, ok=True, stop="completed")


def test_the_queue_holds_a_task_that_asked_until_its_answer_and_counts_no_attempt():
    runner = _Asking()
    events: list[tuple] = []
    results: list[tuple[str, int]] = []
    q = WorkQueue(
        runner,
        on_event=lambda event, task, **fields: events.append((event, fields.get("attempt", fields.get("question")))),
        on_result=lambda result, attempt: results.append((result.stop, attempt)),
    )

    async def main() -> None:
        q.add(Task("ask", key="a"))
        running = asyncio.ensure_future(q.run_async())
        while ("asked", 3) not in events:
            await asyncio.sleep(0.01)
        await asyncio.sleep(0.05)  # it waits: the queue neither starts it nor gives up on it
        assert not running.done() and runner.ran == [None]
        q.answered("a", 2)  # an answer to another question wakes nothing
        await asyncio.sleep(0.05)
        assert runner.ran == [None]
        q.answered("a", 3)
        await running

    asyncio.run(main())
    assert runner.ran == [None, 3]
    assert [e for e in events if e[0] != "end"] == [("queued", None), ("start", 1), ("asked", 3), ("continued", 1)]
    assert results == [("completed", 1)]


def test_an_attempt_that_goes_on_keeps_the_fingerprint_and_the_outside_state_it_started_with():
    """The queue asks `starting` once, as the attempt begins: the run that goes on once the answer
    came is of the task as it started, its fingerprint and outside state the attempt's first."""

    class Runner(_Asking):
        def __init__(self) -> None:
            super().__init__()
            self.starts = 0
            self.seen: list[tuple[str, str]] = []

        def starting(self, task: Task) -> Task:
            self.starts += 1
            return dataclasses.replace(task, fingerprint=f"fp{self.starts}", outside=f"out{self.starts}")

        def run(self, task: Task) -> TaskResult:
            self.seen.append((task.fingerprint, task.outside))
            return super().run(task)

    runner = Runner()
    q = WorkQueue(runner)

    async def main() -> None:
        q.add(Task("ask", key="a", fingerprint_at_start=True))
        running = asyncio.ensure_future(q.run_async())
        while runner.ran != [None]:
            await asyncio.sleep(0.01)
        await asyncio.sleep(0.05)
        q.answered("a", 3)
        await running

    asyncio.run(main())
    assert runner.ran == [None, 3] and runner.starts == 1 and runner.seen == [("fp1", "out1"), ("fp1", "out1")]


def test_a_task_that_waits_when_the_invocation_ends_leaves_its_marker_and_no_row(tmp_path):
    with Run("r", tmp_path / "runs") as run:
        q = run.queue(_Asking())

        async def main() -> None:
            q.add(Task("ask", key="a"))
            with pytest.raises(TimeoutError):
                await asyncio.wait_for(q.run_async(), 0.3)

        asyncio.run(main())
        rows_now = run.journal.count()
    assert (tmp_path / "runs" / "r" / layout.task_entry(layout.INFLIGHT, "a")).exists()
    assert rows_now == 0


edit_a = agent_task("edit_a", instructions="Edit.", output=Review, asks=Question, answers=Answer, changes=["src/**"], table=BUDGET)
edit_b = agent_task("edit_b", instructions="Edit.", output=Review, changes=["src/**"], table=BUDGET)


def _edits(tmp_path: Path, then: Callable[[Any], Any]) -> tuple[StubAgent, dict[str, dict]]:
    """`edit_a` asks; flow code runs `edit_b`, whose `changes` overlap `edit_a`'s, before it answers."""

    def a(launch: StubLaunch) -> object:
        return asks(Question(command="pytest"), then)

    def b(launch: StubLaunch) -> object:
        src = Path(launch.launch.cwd) / "src"
        src.mkdir(exist_ok=True)
        (src / "b.txt").write_text("b's work\n")
        return writes(Review(verdict="b"))

    async def flow():
        t = edit_a("x")
        async for ask in t:
            await edit_b("y")
            with contextlib.suppress(RuntimeError):  # the close may have answered it
                ask.answer(Answer(passed=True))
        return (await t).verdict

    agent = StubAgent({"edit_a": a, "edit_b": b})
    report = pipeline(tmp_path, agent).run(flow, run_id="r")
    return agent, {r["key"]: r for r in files.read_rows(report.run_dir / layout.JOURNAL)}


def test_a_task_that_waits_keeps_its_conflicts_so_its_changes_are_its_own(tmp_path):
    """`edit_b` may not run while `edit_a`'s attempt goes on: the close answers `edit_a`, which ends
    before `edit_b` starts, and `edit_b`'s file is not among `edit_a`'s changes."""
    agent, journal = _edits(tmp_path, lambda answer: Review(verdict="a"))
    assert [launch.key for launch in agent.launches] == ["edit_a-x", "edit_a-x", "edit_b-y"]
    assert "src/b.txt" not in str(journal["edit_a-x"].get("changes") or {})
    assert journal["edit_b-y"]["stop"] == "completed"


def test_a_failed_attempt_that_waited_removes_no_file_of_a_task_whose_changes_overlap(tmp_path):
    _, journal = _edits(tmp_path, lambda answer: fails(reason="a gave up"))
    assert journal["edit_a-x"]["stop"] != "completed"
    assert (tmp_path / "src" / "b.txt").exists()


def test_a_task_cancelled_while_it_waits_ends_its_attempt_with_its_launch(tmp_path):
    """A `cancel_unawaited` task that waits is cancelled when the flow call that reads it ends, which
    closes its reader: its attempt ends `cancelled` without a launch, and its journal row holds the
    launch that asked."""

    @python_task(kind="gate")
    def gate(unit: str) -> str:
        raise RuntimeError(f"{unit} is closed")

    @python_task(kind="later")
    def later(unit: str) -> str:
        return unit

    def reply(launch: StubLaunch) -> object:
        src = Path(launch.launch.cwd) / "src"
        src.mkdir(exist_ok=True)
        (src / "half.txt").write_text("half done\n")
        return asks(Question(command="pytest"), lambda answer: Review(verdict="done"))

    got = asyncio.Event()

    async def asker():
        async for _ in edit_a.options(cancel_unawaited=True)("a"):
            got.set()
            await asyncio.Event().wait()  # holds the question, never answers

    async def failer():
        await got.wait()
        await gate("door")

    async def flow():
        with contextlib.suppress(ExceptionGroup):
            async with asyncio.TaskGroup() as group:
                group.create_task(asker())
                group.create_task(failer())
        for i in range(3):
            await later(str(i))
        return "closed"

    agent = StubAgent({"edit_a": reply})
    report = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert report.value == "closed"
    assert len(agent.launches_of("edit_a-a")) == 1
    [row] = [r for r in files.read_rows(report.run_dir / layout.JOURNAL) if r["key"] == "edit_a-a"]
    assert row["stop"] == "cancelled"
    assert row.get("hops")


def test_a_cancel_before_the_queue_takes_an_asked_result_ends_the_task_cancelled():
    """The runner returned `asked`, and the task is cancelled before the queue takes the result:
    the task does not wait, and its result is `cancelled`."""
    ran, go = threading.Event(), threading.Event()
    cancelled: list[bool] = []
    results: list[tuple[str, int]] = []

    class Runner(_Asking):
        def run(self, task: Task) -> TaskResult:
            if going_on() is None:
                go.wait(5)
                ran.set()
            return super().run(task)

        def cancel(self, task: Task) -> None:
            pass

    async def between() -> bool:
        if q._running and not cancelled:
            go.set()
            ran.wait(5)
            time.sleep(0.05)  # the runner returned; its result is on its way to the loop
            cancelled.append(q.cancel("a"))
        return False

    q = WorkQueue(Runner(), on_result=lambda result, attempt: results.append((result.stop, attempt)), between_passes=between)
    q.add(Task("ask", key="a"))
    asyncio.run(asyncio.wait_for(q.run_async(), 5))
    assert cancelled == [True]
    assert results == [("cancelled", 1)]


# --- the turn's end and the answer round, as rounds of the attempt's walk ----------------------


class _SlowToEndItsTurn(StubAgent):
    """A coding agent that, told to end its turn, takes a while to write its last message: long
    enough for the run to give the question to flow code, or to answer it with no value, and to
    append the answer before the turn ends."""

    def run(self, launch):
        result = super().run(launch)
        path = CallFile.path_of(launch)
        call = CallFile.read(path) if path is not None else None
        if call is not None and call.asks is not None:
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                log = emitted.EmittedLog(call.asks.log)
                life = log.current_life()
                asked = [a.number for a in log.asks_of(life)] if life is not None else []
                held = notices.read(call.asks.notices)
                if not asked or all(held.answer_of(life, n) is not None for n in asked):
                    break
                time.sleep(0.02)
        return result


def _row(report, key: str) -> dict:
    [row] = [r for r in files.read_rows(report.run_dir / layout.JOURNAL) if r["key"] == key]
    return row


@pytest.mark.parametrize("reads", [True, False])
@pytest.mark.parametrize("kind", ["review", "asking"])
def test_an_answer_that_came_before_the_turn_ended_gets_its_answer_round(tmp_path, kind, reads):
    """The answer is appended after the tool `ask` said "not yet" and before the agent ended its
    turn: by flow code, or at once with no value when no flow call reads the task's questions. The
    session was handed no answer, so the attempt waits, is woken at once, and its next round is
    the answer round, not a correction."""
    seen: list[StubLaunch] = []

    def reply(launch: StubLaunch) -> object:
        seen.append(launch)
        return asks(Question(command="pytest"), lambda answer: Review(verdict=str(answer)))

    task = review if kind == "review" else asking

    async def flow():
        r = task("a")
        if reads:
            async for ask in r:
                ask.answer(Answer(passed=True))
        return (await r).verdict

    report = pipeline(tmp_path, _SlowToEndItsTurn({kind: reply})).run(flow, run_id="r")
    assert report.ok, report.failed
    assert report.value == ("{'passed': True, 'output': ''}" if reads else "None")
    first, again = seen
    assert again.resumed and again.prompt.endswith(answer_prompt(0)), again.prompt[-300:]
    row = _row(report, f"{kind}-a")
    assert row["rounds"] == 2 and row["answer_rounds"] == 1 and row["round_errors"] == []


def test_a_new_session_that_asks_a_question_of_an_earlier_session_again_waits_for_its_answer(tmp_path):
    """A fresh attempt's session asks again a question that an earlier session of the life asked
    and that has no answer: its turn's end waits for it, whichever session asked it."""
    retried = agent_task(
        "retried", instructions="Review.", output=Review, asks=Question, answers=Answer, table={**BUDGET, "max_corrections": 0}
    )

    def reply(launch: StubLaunch) -> object:
        if launch.n == 1:  # the first session asks two questions, and ends its turn on the first
            call = CallFile.read(CallFile.path_of(launch.launch))
            session = launch.launch.env[envvars.SESSION]
            mcp_server.Asker(call, session=session, attempt=0).ask({"command": "ruff"})
            return asks(Question(command="pytest"), lambda answer: Review(verdict="unreachable"))
        if launch.n == 2:  # its answer round fails: a fresh attempt follows
            return fails(Stop.ERROR, "flaky")
        return asks(Question(command="ruff"), lambda answer: Review(verdict=f"ruff: {answer}"))

    async def flow():
        t = retried("a")
        async for ask in t:
            if ask.question.command == "pytest":
                ask.answer(Answer(passed=True))  # the other is left to the run's close
        return (await t).verdict

    cfg = PipelineConfig({"tasks": {"retried": {"retries": 1}}})
    agent = StubAgent({"retried": reply})
    report = Pipeline(cfg, runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None).run(
        flow, run_id="r"
    )
    assert report.ok, report.failed
    assert report.value == "ruff: None"


FALLBACK = {"defaults": {"fallbacks": [{"agent": "claude", "model": "m2"}]}}


def test_an_answer_round_keeps_the_hops_and_the_spend_of_the_attempt(tmp_path):
    """A hop failed over before the session that asked: the attempt's result, which its answer
    round ends, holds that hop and its spend, and the asking hop goes on as one hop."""

    def reply(launch: StubLaunch) -> object:
        if launch.n == 1:
            return writes(Review(verdict="x"), stop=Stop.ERROR, cost_usd=0.5)
        return dataclasses.replace(asks(Question(command="pytest"), lambda answer: Review(verdict=str(answer))), cost_usd=0.25)

    async def flow():
        t = review("a")
        async for ask in t:
            ask.answer(Answer(passed=True))
        return (await t).verdict

    agent = StubAgent({"review": reply})
    report = Pipeline(
        PipelineConfig(FALLBACK), runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None
    ).run(flow, run_id="r")
    assert report.ok, report.failed
    row = _row(report, "review-a")
    assert [(h["route"].split()[1], h["stop"], h["cost_usd"]) for h in row["hops"]] == [("1/2", "error", 0.5), ("2/2", "completed", 0.25)]
    assert row["cost_usd"] == pytest.approx(0.75) and row["rounds"] == 2 and row["answer_rounds"] == 1


@pytest.mark.parametrize("fallback", [False, True])
def test_an_answer_round_that_the_spend_cap_keeps_back_ends_on_the_attempt_s_launches(tmp_path, fallback):
    capped = agent_task(
        "capped", instructions="Review.", output=Review, asks=Question, answers=Answer, table={**BUDGET, "max_spend_usd": 1.0}
    )

    def reply(launch: StubLaunch) -> object:
        return dataclasses.replace(asks(Question(command="pytest"), lambda answer: Review(verdict="x")), cost_usd=2.0)

    async def flow():
        t = capped("a")
        async for ask in t:
            ask.answer(Answer(passed=True))
        return await t

    agent = StubAgent({"capped": reply})
    cfg = PipelineConfig(FALLBACK if fallback else {})
    report = Pipeline(cfg, runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None).run(
        flow, run_id="r"
    )
    row = _row(report, "capped-a")
    assert row["stop"] == "budget" and row["cost_usd"] == 2.0 and len(row["hops"]) == 1
    assert row["reason"].endswith("no answer round launches: 2 USD of the task, max_spend_usd 1"), row["reason"]
    assert len(agent.launches_of("capped-a")) == 1


def test_an_answer_round_whose_reservation_is_not_written_fails_its_launch(tmp_path, monkeypatch):
    budgeted = agent_task(
        "budgeted", instructions="Review.", output=Review, asks=Question, answers=Answer, table={**BUDGET, "max_budget_usd": 1}
    )
    real, calls = spend_log.reserved, []

    def second_fails(log, key, amount):
        calls.append(key)
        if len(calls) == 2:
            raise OSError(28, "No space left on device")
        real(log, key, amount)

    monkeypatch.setattr(spend_log, "reserved", second_fails)

    def reply(launch: StubLaunch) -> object:
        return dataclasses.replace(asks(Question(command="pytest"), lambda answer: Review(verdict=str(answer))), cost_usd=0.25)

    async def flow():
        t = budgeted("a")
        async for ask in t:
            ask.answer(Answer(passed=True))
        return await t

    agent = StubAgent({"budgeted": reply})
    report = Pipeline(
        {"run": {"max_run_spend_usd": 10}}, runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None
    ).run(flow, run_id="r")
    first = next(r for r in files.read_rows(report.run_dir / layout.JOURNAL) if r["key"] == "budgeted-a")
    assert first["stop"] == "launch_failed" and "the run's spend log could not be written" in first["reason"]
    assert first["cost_usd"] == 0.25 and first["hops"][0]["stop"] == "completed"  # the launch that asked


def _quota(pct: float) -> QuotaReading:
    now = datetime.now(UTC)
    return QuotaReading(
        five_hour_pct=pct,
        five_hour_resets_at=(now + timedelta(hours=2)).isoformat(),
        observed_at=now.isoformat(),
        credential="personal",
    )


def _resting(tmp_path: Path, fallback: bool) -> PipelineConfig:
    f = tmp_path / "p.toml"
    text = '[credentials.personal]\ntype = "subscription"\nmax_five_hour_pct = 90\n\n[defaults]\ncredential = "personal"\n'
    if fallback:
        text += '\n[[defaults.fallbacks]]\nagent = "claude"\nmodel = "m2"\ncredential = "ambient"\n'
    f.write_text(text)
    return PipelineConfig.load(f)


@pytest.mark.parametrize("fallback", [True, False])
def test_an_answer_round_on_a_credential_that_rests_now_passes_its_hop_over(tmp_path, fallback):
    """The launch that asked read its credential past its cap: the answer round does not resume
    the session there. The attempt goes on as a fresh session on the next hop, told the question
    and its answer; with no hop left, it is deferred."""
    seen: list[StubLaunch] = []

    def reply(launch: StubLaunch) -> object:
        seen.append(launch)
        quota = _quota(95) if launch.n == 1 else None
        return dataclasses.replace(asks(Question(command="pytest"), lambda answer: Review(verdict=str(answer))), quota=quota)

    async def flow():
        t = review("a")
        async for ask in t:
            ask.answer(Answer(passed=True))
        return (await t).verdict

    agent = StubAgent({"review": reply})
    report = Pipeline(
        _resting(tmp_path, fallback), runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None
    ).run(flow, run_id="r")
    if not fallback:
        assert [r.stop for r in report.results.values()] == ["deferred"] and len(seen) == 1
        return
    assert report.ok, report.failed
    first, again = seen
    assert not again.resumed and again.model == "m2" and again.launch.env[envvars.SESSION] != first.launch.env[envvars.SESSION]
    row = _row(report, "review-a")
    assert [h["route"].split()[1] for h in row["hops"]] == ["1/2", "2/2"] and row["answer_rounds"] == 0
    assert row["skipped_hops"] and row["skipped_hops"][0]["credential"] == "personal"


def test_an_answer_round_s_429_moves_the_breaker_and_the_task_to_the_next_hop(tmp_path):
    def reply(launch: StubLaunch) -> object:
        if launch.key == "review-a" and launch.resumed:
            return rate_limited(retry_after_s=600)
        return asks(Question(command="pytest"), lambda answer: Review(verdict=str(answer)))

    async def flow():
        t = review("a")
        async for ask in t:
            ask.answer(Answer(passed=True))
        await t
        later = review("b")
        async for ask in later:
            ask.answer(Answer(passed=False))
        return (await later).verdict

    agent = StubAgent({"review": reply})
    report = Pipeline(
        PipelineConfig(FALLBACK), runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None
    ).run(flow, run_id="r")
    assert report.ok, report.failed
    row = _row(report, "review-a")
    assert [(h["route"].split()[1], h["stop"]) for h in row["hops"]] == [("1/2", "rate_limited"), ("2/2", "completed")]
    # The breaker heard the 429: the next task starts on the second hop.
    assert {launch.model for launch in agent.launches_of("review-b")} == {"m2"}


POOL = """
[credentials.sub-a]
type = "subscription"

[credentials.sub-b]
type = "subscription"

[credentials.subs]
type = "pool"
members = ["sub-a", "sub-b"]

[defaults]
credential = "subs"
"""


@pytest.mark.parametrize("fallback", [False, True])
def test_an_answer_round_s_429_cools_its_pool_member_and_the_next_member_goes_on(tmp_path, fallback):
    """The session that asked ran on the first member of a pool, whose answer round answers 429:
    the member cools down in its pool, as after a 429 of any round of the hop, and the pool's
    next member goes on with the attempt in a fresh session on the same hop, told the question
    and its answer. A later task starts on that member too."""

    def reply(launch: StubLaunch) -> object:
        if launch.key == "review-a" and launch.resumed:
            return rate_limited(retry_after_s=600)
        return asks(Question(command="pytest"), lambda answer: Review(verdict=str(answer)))

    async def flow():
        t = review("a")
        async for ask in t:
            ask.answer(Answer(passed=True))
        await t
        later = review("b")
        async for ask in later:
            ask.answer(Answer(passed=False))
        return (await later).verdict

    f = tmp_path / "p.toml"
    f.write_text(POOL + ('\n[[defaults.fallbacks]]\nagent = "claude"\nmodel = "m2"\n' if fallback else ""))
    agent = StubAgent({"review": reply})
    report = Pipeline(
        PipelineConfig.load(f), runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, progress=lambda line: None
    ).run(flow, run_id="r")
    assert report.ok, report.failed
    seen = [(launch.launch.credential.label, launch.resumed) for launch in agent.launches_of("review-a")]
    assert seen == [("sub-a", False), ("sub-a", True), ("sub-b", False)]
    row = _row(report, "review-a")
    assert [(h["route"].split()[1], h["stop"]) for h in row["hops"]] == [("1/2" if fallback else "1/1", "completed")]
    assert "pool subs: sub-a rate limited, ran on sub-b" in row["reason"]
    # sub-a cools down in its pool: the next task starts on sub-b.
    assert {launch.launch.credential.label for launch in agent.launches_of("review-b")} == {"sub-b"}
