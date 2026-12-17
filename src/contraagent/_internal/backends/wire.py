"""What every coding agent's wire reader shares.

A coding agent's wire is what it prints about a launch as it runs: one event per line
(`<agent>/wire.py` reads each one). Its reader is an `EventFold`: fed one line at a time
while the launch runs (`Backend.run`), or every line of a finished output at once
(`EventFold.read`), it folds the events into the facts of a `LaunchResult` (`result`).
The base keeps what every wire reports alike: whether anything was seen, the session id,
each tool call (a bounded sample of its arguments), web searches, the tokens and cost of
each API call, the turns, the context window, and the events it could not read
(`unread_events`).

A turn is one response of the launch's model in its agent loop: one API call, the tool
calls it asks for included, whether they run in parallel or one after another; a call a
subagent makes is not one. Every reader counts turns so (`begin_turn`, `end_turn`), and
`max_turns` caps them for every coding agent alike: one that enforces it itself (Claude
Code's `--max-turns`, opencode's `steps`) stops before the turn past it, and `LimitsWatch`
ends the launch of another one as that turn begins (as it ends, on a wire that marks no
turn's start).

A launch's cost is what its coding agent reports it spent (USD), else an unknown cost: the
result's `cost_usd` is then None, never 0. That is what a reader gives; on a flat-rate login
(`Backend.metered`) `Backend.run` makes it the launch's list-price estimate, and the cost 0. A reader adds each cost the wire reports
(`add_cost`, a call's or a subagent's), and None for spend whose cost the wire does not
give: no number, 0 for spend that used tokens (`reported_cost`: the coding agent's price
table has no price for the model, or its login prices every model at 0), or a subagent
whose spend the wire does not show. A coding agent that reports no cost (codex, agy) adds
none, and the cost of each of its launches is unknown.

An unread event is counted under a key that says what was not read: `<type>`, a type the
reader does not know; `<event>.<field>`, a field the reader reads (`read_fields`) that the
event lacked or held as another JSON type (`result.total_cost_usd`); `<event>: <error>`, an
event whose reading failed (`assistant: TypeError`), which the reader then skips. `<event>`
is the event's type, or its type and kind (`system/init`). Each tells of a coding agent
newer or older than its reader; the launch goes on, and what the event would have told is
missing from its result.

`LimitsWatch` ends a launch on the budgets a coding agent cannot enforce itself
(`max_budget_usd`, `context_budget`, `max_turns`), from what the fold has read so far.
`tool_preview` is the one-line preview of a tool call the monitor shows.
"""

from __future__ import annotations

import json
import logging
from collections import Counter
from collections.abc import Iterator, Mapping
from typing import Any, Literal, Self

from contraagent._internal.backends.launch import CallUsage, Launch, LaunchResult, Limits, Stop, Usage, note_web_query
from contraagent._internal.backends.refusal import Ending, Signals, classify_stop

_logger = logging.getLogger(__name__)
_warned: set[tuple[str, str]] = set()  # (agent, unread event type) already logged by this process

#: A JSON type, as JSON Schema names it.
JsonType = Literal["string", "integer", "number", "boolean", "object", "array"]
_JSON_TYPES: dict[str, tuple[type, ...]] = {
    "string": (str,),
    "integer": (int,),
    "number": (int, float),
    "boolean": (bool,),
    "object": (dict,),
    "array": (list,),
}
#: What a reader may fail with on an event of a shape it does not expect.
READ_ERRORS = (AttributeError, LookupError, TypeError, ValueError)

#: Arguments kept per tool (`LaunchResult.raw_result["tool_args"]`), and characters per sample.
TOOL_ARGS_MAX = 20
TOOL_ARG_CHARS = 500


def parse_line(raw: bytes | str) -> dict[str, Any] | None:
    """One wire line as an event: a JSON object, else None (blank, not JSON, not an object)."""
    text = raw.decode("utf-8", "replace") if isinstance(raw, bytes) else raw
    if not text.strip():
        return None
    try:
        ev = json.loads(text)
    except ValueError:
        return None
    return ev if isinstance(ev, dict) else None


def iter_jsonl(data: bytes) -> Iterator[dict[str, Any]]:
    """Every event of a finished output, in order (`parse_line` of each line)."""
    for raw in data.split(b"\n"):
        ev = parse_line(raw)
        if ev is not None:
            yield ev


def tokens(d: object, *keys: str) -> int:
    """The token counts `d` holds under `keys`, summed; 0 for one missing or empty.
    Raises ValueError or TypeError for one that is not a number."""
    if not isinstance(d, dict):
        return 0
    return sum(int(d.get(k) or 0) for k in keys)


def reported_cost(cost: object, used: int) -> float | None:
    """A cost (USD) as a wire reports it for spend that used `used` tokens, or None when it
    is not known: not a number, or 0 although tokens were used (a coding agent prices tokens
    from a table of its own, and one with no price for the model gives 0). Spend that used no
    tokens and reports 0 cost 0."""
    if isinstance(cost, bool) or not isinstance(cost, int | float):
        return None
    return None if cost == 0 and used > 0 else float(cost)


def positive_int(v: object) -> int | None:
    """`v` when it is a whole number above 0 (a context window, as a wire or a catalogue lists
    it), else None."""
    return v if isinstance(v, int) and not isinstance(v, bool) and v > 0 else None


def first_text(args: object, *keys: str) -> str:
    """The first of `keys` with a value in `args` (a tool call's input), as text; '' with none."""
    if not isinstance(args, dict):
        return ""
    return str(next((args[k] for k in keys if args.get(k)), "") or "")


def tool_preview(cmd: object, *, web_query: bool = False, web_fetch: bool = False) -> dict[str, Any]:
    """A tool call's one-line preview for the monitor (`cmd`, cut at 800 characters): also its
    query when it is a web search (`web_query`), its URL when it reads a web page (`web_fetch`)."""
    text = str(cmd or "")[:800]
    if web_query:
        return {"cmd": text, "web_query": text}
    if web_fetch:
        return {"cmd": text, "web_fetch": text}
    return {"cmd": text}


class EventFold:
    """Folds one coding agent's wire into a `LaunchResult`: the base of every wire's reader.

    A subclass reads its own events in `feed` (returning a `Stop` ends the launch there:
    a refused credential that will not heal by waiting), says how the launch ended in
    `ending`, and adds its own facts to the result in `result`.
    """

    #: The coding agent whose wire this is, in the warning about an unread event.
    agent: str = ""
    #: The event types this reader knows; another is counted in `unread_events`. None: every type.
    known_events: frozenset[str] | None = None
    #: The fields this reader reads on the events it knows, by event (`system/init`) and
    #: path (`message.usage`), with the JSON type each holds: one an event lacks or holds
    #: as another type is counted in `unread_events` (`<event>.<path>`). Only fields every
    #: such event carries, whatever the launch did.
    read_fields: Mapping[str, Mapping[str, JsonType]] = {}
    #: How this wire words a refusal (`refusal.Signals`).
    signals: Signals = Signals()

    def __init__(self) -> None:
        self.saw_any = False
        self.session_id = ""
        self.tool_uses: Counter[str] = Counter()
        self.tool_args: dict[str, list[str]] = {}
        self.web_queries: list[str] = []
        self.calls: list[CallUsage] = []
        #: The turns the launch's model has given so far, and whether one has begun and not ended.
        self.turns: int = 0
        self.turn_open: bool = False
        #: The sum of the costs (USD) the wire reported so far (`add_cost`); None before the first.
        self.cost: float | None = None
        #: True once the wire showed spend whose cost is not known (`add_cost(None)`): the
        #: launch's result then reports no cost, whatever `cost` holds.
        self.cost_unknown: bool = False
        self.unread: Counter[str] = Counter()
        #: The model's context window, when the wire reports one.
        self.context_window: int | None = None

    # --- reading ------------------------------------------------------------

    def feed_line(self, raw: bytes | str) -> Stop | None:
        """One line of the wire as it arrives (`Backend.run`'s sink)."""
        ev = parse_line(raw)
        return self._feed(ev) if ev is not None else None

    def _feed(self, ev: dict[str, Any]) -> Stop | None:
        """`feed`, with an event whose reading fails counted in `unread_events` and skipped."""
        try:
            return self.feed(ev)
        except READ_ERRORS as exc:
            self.unread[f"{ev.get('type') or '<untyped>'}: {type(exc).__name__}"] += 1
            return None

    def feed(self, ev: dict[str, Any]) -> Stop | None:
        """One event. A `Stop` ends the launch there."""
        raise NotImplementedError

    def read(self, data: bytes) -> Self:
        """Every line of a finished output, folded."""
        for ev in iter_jsonl(data):
            self._feed(ev)
        return self

    def unknown(self, typ: str) -> bool:
        """Whether event type `typ` is one this reader does not know; it is counted if so."""
        if self.known_events is None or typ in self.known_events:
            return False
        self.unread[typ or "<untyped>"] += 1
        return True

    def check_fields(self, event: str, ev: dict[str, Any]) -> None:
        """Count in `unread_events` each field of `read_fields[event]` that `ev` lacks or
        holds as another JSON type."""
        for path, kind in self.read_fields.get(event, {}).items():
            value: Any = ev
            for part in path.split("."):
                value = value.get(part) if isinstance(value, dict) else None
            types = _JSON_TYPES[kind]
            if not isinstance(value, types) or (isinstance(value, bool) and bool not in types):
                self.unread[f"{event}.{path}"] += 1

    def note_tool(self, name: str, args: object = None) -> None:
        """One tool call: counted, with a bounded sample of its arguments (what did 138 bash calls run?)."""
        if not name:
            return
        self.tool_uses[name] += 1
        buf = self.tool_args.setdefault(name, [])
        if not isinstance(args, dict) or len(buf) >= TOOL_ARGS_MAX:
            return
        try:
            buf.append(json.dumps(args, ensure_ascii=False)[:TOOL_ARG_CHARS])
        except (TypeError, ValueError):
            pass

    def note_web_query(self, query: object) -> None:
        note_web_query(self.web_queries, query)

    def begin_turn(self) -> None:
        """A turn begins: the agent asks its model for the next response. A wire with no
        such event counts each turn at its end only."""
        self.turn_open = True

    def end_turn(self) -> None:
        """A turn ended: the model gave its response."""
        self.turns += 1
        self.turn_open = False

    def refresh(self) -> None:
        """Read what the coding agent writes beside its wire so far (`LimitsWatch` calls it
        before it checks). Default: nothing; codex counts its turns in its rollout file."""

    def add_call(self, call: CallUsage, cost: float | None = None) -> None:
        """One API call's tokens, the launch's own or a subagent's (no turn of the launch), and
        its cost (USD) when the wire reports one. A wire that shows a call whose cost is not
        known says so by `add_cost(None)`."""
        self.calls.append(call)
        if cost is not None:
            self.add_cost(cost)

    def add_cost(self, cost: float | None) -> None:
        """The cost (USD) of some of the launch's spend, one call's or a subagent's, as the wire
        reports it; None when the wire shows that spend but its cost is not known. A subagent's
        cost may come apart from any call (omp's `task` result sums its spawns'): it is added
        here, not as a call."""
        if cost is None:
            self.cost_unknown = True
        else:
            self.cost = cost if self.cost is None else self.cost + cost

    # --- the end ------------------------------------------------------------

    def ending(self, *, exit_code: int | None, killed: Stop | None) -> Ending:
        """What this reader observed, for `classify_stop`."""
        return Ending(killed=killed, exit_code=exit_code, saw_any=self.saw_any)

    def stop(self, *, exit_code: int | None, killed: Stop | None) -> Stop:
        """How the launch ended (`refusal.classify_stop` over `ending`)."""
        return classify_stop(self.ending(exit_code=exit_code, killed=killed), self.signals)

    def usage(self) -> Usage:
        """The tokens of every API call; the output total their sum."""
        return Usage(calls=list(self.calls), output_total=sum(c.output for c in self.calls))

    def warn_unread(self) -> None:
        """Log each unread event's key once per process."""
        for key in sorted(k for k in self.unread if (self.agent, k) not in _warned):
            _warned.add((self.agent, key))
            _logger.warning(
                f"[{self.agent}] unread event {key!r}: another version of {self.agent} than this contraagent reads?"
                " (LaunchResult.unread_events)"
            )

    def launch_result(self, launch: Launch, agent: str, stop: Stop, *, exit_code: int | None, **fields: Any) -> LaunchResult:
        """The `LaunchResult` with what every wire reports alike, and `fields` over it."""
        self.warn_unread()
        base: dict[str, Any] = dict(
            label=launch.label,
            agent=agent,
            stop=stop,
            ok=stop is Stop.COMPLETED,
            exit_code=exit_code,
            model=launch.model,
            session_id=self.session_id,
            num_turns=self.turns,
            tool_uses=dict(self.tool_uses),
            web_queries=list(self.web_queries),
            usage=self.usage(),
            cost_usd=round(self.cost, 6) if self.cost is not None and not self.cost_unknown else None,
            raw_result={"tool_args": dict(self.tool_args)},
            unread_events=dict(self.unread),
            context_window=self.context_window,
        )
        return LaunchResult(**{**base, **fields})

    def result(self, launch: Launch, agent: str, *, exit_code: int | None, killed: Stop | None) -> LaunchResult:
        """How the launch ended, and everything read on the way."""
        stop = self.stop(exit_code=exit_code, killed=killed)
        return self.launch_result(launch, agent, stop, exit_code=exit_code)


class LimitsWatch:
    """Ends a launch on the budgets its coding agent cannot enforce itself, from what its
    reader (`fold`) has read so far: `context_budget` (one call's whole input past it),
    `max_budget_usd` (the costs reported so far past it), `max_turns` (a turn past it begun, or
    given by a wire that marks no turn's start). `watched` names the `Limits` fields this
    agent leaves to the wrapper.

    A launch on a flat-rate login runs under no cost cap (`Backend.run`), so none of this holds
    there. A launch under a cost cap (`max_budget_usd`, watched or not) ends `budget` the moment its
    wire shows spend whose cost is not known (`EventFold.cost_unknown`: a subagent that runs on
    in the background, one whose calls the wire does not show, a call that reports no cost):
    past that point nothing bounds what it spends. So a launch passes its cost cap by at most
    what one API call of its own model costs, or what one subagent it waits for costs, whose
    cost the wire reports as that subagent ends."""

    def __init__(self, limits: Limits, watched: frozenset[str], fold: EventFold):
        self.fold = fold
        self.context: int | None = limits.context_budget if "context_budget" in watched else None
        self.budget: float | None = limits.max_budget_usd if "max_budget_usd" in watched else None
        self._capped = limits.max_budget_usd is not None
        self.max_turns: int | None = limits.max_turns if "max_turns" in watched else None
        self._seen = 0  # calls already checked against the context budget

    def __call__(self) -> Stop | None:
        f = self.fold
        f.refresh()
        if self.context is not None:
            new, self._seen = f.calls[self._seen :], len(f.calls)
            if any(c.context > self.context for c in new):
                return Stop.CONTEXT
        if self._capped and f.cost_unknown:
            return Stop.BUDGET
        if self.budget is not None and f.cost is not None and f.cost > self.budget:
            return Stop.BUDGET
        if self.max_turns is not None and f.turns + f.turn_open > self.max_turns:
            return Stop.MAX_TURNS
        return None


def feedback_errors(text: str) -> list[str]:
    """The errors a check's feedback lists (its `- ` lines outside code), else the text itself."""
    errors, fenced = [], False
    for line in text.splitlines():
        if line.startswith("```"):
            fenced = not fenced
        elif not fenced and line.startswith("- "):
            errors.append(line[2:])
    return errors or [text.strip()]
