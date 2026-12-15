"""Questions that a running agent task asks flow code, and flow code's answers, joined as
`lean/Contraagent/Pipeline/Pipeline.lean` says: a question reaches flow code through
`Pending.asks()`, `Ask.answer` sends the answer to the task's notices log, a question that no
flow call reads is answered at once with no value, the run closes the questions nothing else
will answer before it closes any flow call, an answered task runs again on a resume, and a
skipped task's questions reach flow code before its result."""

from __future__ import annotations

from pathlib import Path

import pytest
from pydantic import BaseModel, Field

from contraagent import Ask, ConfigError, Pipeline, PipelineConfig, agent_task, python_task
from contraagent._internal.backends import plugin_files
from contraagent._internal.backends.notice_hooks import notice as notice_hook
from contraagent._internal.contracts import mcp_server
from contraagent._internal.pipeline import pipeline as pipeline_module
from contraagent._internal.platform import envvars
from contraagent._internal.runs import emitted, files, layout, notices
from contraagent.testing import StubAgent, StubLaunch, asks, writes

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


review = agent_task("review", instructions="Review.", output=Review, asks=Question, answers=Answer, **BUDGET)


@python_task(kind="check")
def check(command: str) -> Checked:
    return Checked(passed=command != "ruff")


def pipeline(tmp_path: Path, agent: StubAgent) -> Pipeline:
    return Pipeline(PipelineConfig({}), runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path, log=lambda line: None)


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
        async for ask in r.asks():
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
    assert [row["answered"] for row in log if "answered" in row] == [0, 1]
    asked = [row for row in rows(emitted.path_of(report.run_dir, "review-a")) if row.get("asked")]
    assert [(row["number"], row["question"]) for row in asked] == [(0, {"command": "pytest"}), (1, {"command": "ruff"})]
    [row] = [r for r in files.read_rows(report.run_dir / layout.JOURNAL) if r["key"] == "review-a"]
    assert row["notified"] is True and row["emitted_life"] == 0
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
        async with r.asks():  # open, and never read: the flow call waits for the task that waits for it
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
        async for ask in r.asks():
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
        async with r.asks() as questions:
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


def test_a_task_that_got_an_answer_runs_again_on_a_resume(tmp_path):
    async def flow():
        r = review("a")
        async for ask in r.asks():
            ask.answer(Answer(passed=True))
        return (await r).verdict

    agent = StubAgent({"review": reviews})
    pipeline(tmp_path, agent).run(flow, run_id="r")
    again = pipeline(tmp_path, agent).run(flow, run_id="r", resume=True)
    assert again.ok, again.failed
    assert len(agent.launches_of("review-a")) == 2


def test_a_skipped_task_s_questions_reach_flow_code_before_its_result_and_its_answers_are_refused(tmp_path, monkeypatch):
    # The task ends before the poll finds its questions: they reach the driver with its result, and
    # flow code's answers to them are refused, so the task got no answer and a resume skips it.
    monkeypatch.setattr(pipeline_module._Wiring, "poll_ask", lambda self, key: False)
    order: list[str] = []

    async def flow():
        r = review("a")
        async with r.asks() as questions:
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
        async for ask in r.asks():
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
    assert emitted.ask(log, {"a": 1}, max_asks=1, attempt=0, session="0.a") == "not_begun"
    emitted.begin(log)
    assert emitted.ask(log, {"a": 1, "b": 2}, max_asks=1, attempt=0, session="0.a") == 0
    assert emitted.ask(log, {"b": 2, "a": 1}, max_asks=1, attempt=1, session="1.b") == 0  # the same question
    assert emitted.ask(log, {"a": 2}, max_asks=1, attempt=1, session="1.b") == "full"
    assert [q.number for q in emitted.told_asks(log)] == [0] and emitted.asks_count_of(log, 0) is None
    emitted.finish(log)
    assert emitted.ask(log, {"a": 3}, max_asks=None, attempt=1, session="1.b") == "ended"
    assert emitted.asks_count_of(log, 0) == 1 and emitted.count_of(log, 0) == 0


@pytest.mark.parametrize(
    ("given", "says"),
    [
        ({"asks": Question}, "asks= is given without answers="),
        ({"answers": Answer}, "answers= is given without asks="),
        ({"max_asks": 2}, "max_asks caps the questions"),
        ({"asks": dict, "answers": Answer}, "asks must be a pydantic model"),
        ({"asks": Question, "answers": Answer, "tools": (), "output_from": "message"}, "cannot ask questions"),
    ],
)
def test_a_declaration_of_questions_is_checked(given, says):
    with pytest.raises(TypeError, match=says):
        agent_task("asker", instructions="Ask.", output=Review, **given)


def test_max_asks_is_a_whole_number_of_one_or_more():
    with pytest.raises(ConfigError, match="max_asks"):
        PipelineConfig({"tasks": {"review": {"max_asks": 0}}}).task_tables()
    assert agent_task("capped", instructions="Ask.", output=Review, asks=Question, answers=Answer, max_asks=3).config == {"max_asks": 3}


def test_reading_the_questions_of_a_kind_that_asks_none_raises(tmp_path):
    plain = agent_task("plain", instructions="Plain.", output=Review, **BUDGET)

    async def flow():
        with pytest.raises(TypeError, match="asks no questions"):
            plain("a").asks()
        return (await plain("a")).verdict

    report = pipeline(tmp_path, StubAgent({"plain": writes(Review(verdict="ok"))})).run(flow, run_id="r")
    assert report.ok, report.failed


# --- what an earlier review found ----------------------------------------------------------------


class Aliased(BaseModel):
    passed: bool = Field(alias="testsPassed")


aliased = agent_task("aliased", instructions="Review.", output=Review, asks=Question, answers=Aliased, **BUDGET)
asking = agent_task("asking", instructions="Ask.", output=Review, asks=Question, answers=Answer, max_turns=5, timeout_s=8)


def test_an_answer_is_the_json_of_the_schema_the_agent_is_given(tmp_path):
    got: list[object] = []

    def reply(launch: StubLaunch) -> object:
        return asks(Question(command="pytest"), lambda answer: (got.append(answer), Review(verdict="ok"))[1])

    async def flow():
        r = aliased("a")
        async for ask in r.asks():
            ask.answer(Aliased(testsPassed=True))
        return (await r).verdict

    agent = StubAgent({"aliased": reply})
    report = pipeline(tmp_path, agent).run(flow, run_id="r")
    assert report.ok, report.failed
    schema = agent.launches_of("aliased-a")[0].call.asks.answers_json_schema
    assert got == [{"testsPassed": True}] and set(schema["properties"]) == {"testsPassed"}


def test_a_launch_of_a_kind_that_only_asks_gets_no_server_it_cannot_start(tmp_path):
    servers: list[object] = []

    def reply(launch: StubLaunch) -> object:
        config = launch.launch.mcp_config
        servers.append(plugin_files.mcp_servers(config).get(mcp_server.SERVER) if config else None)
        return asks(Question(command="pytest"), lambda answer: Review(verdict=str(answer)))

    async def flow():
        r = asking("a")
        async for ask in r.asks():
            ask.answer(Answer(passed=True))
        return (await r).verdict

    report = pipeline(tmp_path, StubAgent({"asking": reply})).run(flow, run_id="r")
    assert report.ok, report.failed
    assert servers == [None] and report.value == "{'passed': True, 'output': ''}"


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
            r = asking("a")
            async for ask in r.asks():
                ask.answer(Answer(passed=True, output=output))
            return (await r).verdict

        return answering

    agent = StubAgent({"asking": reply})
    pipeline(tmp_path, agent).run(flow("first"), run_id="r")
    again = pipeline(tmp_path, agent).run(flow("second"), run_id="r", resume=True)
    assert again.ok, again.failed
    assert got == [{"passed": True, "output": "first"}, {"passed": True, "output": "second"}]
