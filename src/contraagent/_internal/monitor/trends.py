"""Trends: what the runs of a period add up to, day by day.

A run's own views (`Monitor.plan`, `Monitor.runs`) say what one run did. Trends
say what the runs of a **period** (days `from`..`to`, inclusive, in a time zone)
did together: the cost of each day by kind, each kind's tasks, success and time,
each model's tokens and cost, the causes of failures, the tool calls refused, the safety stops,
each account's utilization, the rests and deferrals, and when runs start.

It works in two steps, so that any period, time zone or grouping costs little:

* `digest(source, run)`: what a run did, summed by 15-minute slot of UTC (`SLOT_S`):
  per kind its attempts, passes, time, cost, tokens and outcomes, with every wall time,
  so a median stays exact; per model its spend; each account's
  highest reading. Every time zone's offset is a multiple of 15 minutes, so a slot
  lies in one day and one hour of any period: a digest answers any period exactly. It
  depends only on the run's files, so it is kept: in memory, keyed by the run's
  `signature`, and, for a finished run in a runs directory, in the run's `trends.json`
  (`layout.TRENDS`), so a restarted monitor reads it back.
* `aggregate(digests, period, groups)`: the trends of a period over digests,
  with `bodies(view)`, the same numbers as panel bodies (`{"type": "blocks", ...}`)
  for a page that draws them without words of its own.

A journal row counts on the day of its `ts` (when the attempt ended) in the
period's time zone; a reading on the day and the hour it was received (each day's
and each hour's highest, not every reading); a run start on the day and hour of
`run.json`'s `started_at` (the latest start of a resumed run).
"""

from __future__ import annotations

from collections.abc import Iterable, Mapping
from dataclasses import dataclass
from datetime import date, datetime, timedelta
from typing import Any
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from pydantic import ValidationError

from contraagent._internal.dispatch.records import WINDOWS, RestEvent, window_words
from contraagent._internal.execution.schemas import DeferredRow
from contraagent._internal.monitor.aggregate import TOKENS, add_model_usage, model_usage, number, token_counts
from contraagent._internal.runs import layout
from contraagent._internal.runs.files import parse_rows
from contraagent._internal.runs.source import RunSource
from contraagent._internal.runs.spend import CostTotal
from contraagent._internal.runs.times import parse_iso

#: Bumped when a digest's shape changes: a kept digest of another version is made again.
DIGEST_VERSION = 14

#: A task's last attempt in a digest's `tasks` pairs, when its result was `partial` (1: passed, 0: not).
PARTIAL = 2

#: The runs the run list's panel body shows, the newest (`Trends.runs` holds every one).
BODY_RUNS = 50

#: The longest period, in days.
MAX_DAYS = 366

#: The period when none is given: the last 14 days, today included.
DEFAULT_DAYS = 14

#: The logs a digest reads; their sizes, with the run's start and finish, are its signature.
#: The fields of a `rests.jsonl` row a digest keeps.
_REST_FIELDS = {"ts", "event", "credential", "window", "pct", "cap", "rule", "until", "account", "reading"}

DIGEST_LOGS = (layout.JOURNAL, layout.LAUNCHES, layout.RESTS, layout.DEFERRED)

_WEEKDAYS = ("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")


class PeriodError(ValueError):
    """A period that cannot be read: a bad date, an unknown time zone, `from` after `to`, too long."""


@dataclass(frozen=True)
class Period:
    """Days `start`..`end`, both included, in the time zone `tz` (an IANA name)."""

    start: date
    end: date
    tz: str = "UTC"

    @classmethod
    def parse(cls, start: str = "", end: str = "", tz: str = "", *, today: date | None = None) -> Period:
        """A period from ISO dates (`YYYY-MM-DD`); `end` defaults to today in `tz`, `start`
        to `DEFAULT_DAYS` days before it (today included); `tz` defaults to UTC."""
        tz = tz or "UTC"
        try:
            zone = ZoneInfo(tz)
        except (ZoneInfoNotFoundError, ValueError):
            raise PeriodError(f"unknown time zone {tz!r}") from None
        try:
            last = date.fromisoformat(end) if end else (today or datetime.now(zone).date())
            first = date.fromisoformat(start) if start else last - timedelta(days=DEFAULT_DAYS - 1)
        except ValueError as exc:
            raise PeriodError(f"not a date (YYYY-MM-DD): {exc}") from None
        if first > last:
            raise PeriodError(f"from {first} is after to {last}")
        if (last - first).days + 1 > MAX_DAYS:
            raise PeriodError(f"{(last - first).days + 1} days: a period is at most {MAX_DAYS}")
        return cls(first, last, tz)

    @property
    def zone(self) -> ZoneInfo:
        return ZoneInfo(self.tz)

    @property
    def days(self) -> list[date]:
        return [self.start + timedelta(days=i) for i in range((self.end - self.start).days + 1)]

    @property
    def opens(self) -> datetime:
        """The period's first instant, as an aware time."""
        return datetime.combine(self.start, datetime.min.time(), self.zone)

    @property
    def closes(self) -> datetime:
        """The instant after the period."""
        return datetime.combine(self.end + timedelta(days=1), datetime.min.time(), self.zone)

    def day_of(self, ts: object) -> date | None:
        """The day of an ISO time in this period's time zone, when it is inside the period."""
        t = self._time_of(ts)
        return t.date() if t is not None else None

    def _time_of(self, ts: object) -> datetime | None:
        """An ISO time in this period's time zone, when it is inside the period."""
        t = parse_iso(ts)
        if t is None or not (self.opens <= t < self.closes):
            return None
        return t.astimezone(self.zone)

    def as_dict(self) -> dict[str, Any]:
        return {"from": self.start.isoformat(), "to": self.end.isoformat(), "tz": self.tz, "days": [d.isoformat() for d in self.days]}


# --- a run's digest --------------------------------------------------------------------

#: A digest's time unit: 15 minutes of UTC. Every time zone's offset is a multiple of it,
#: so a slot lies in one day and one hour of any period's time zone.
SLOT_S = 900


def _slot(ts: object) -> int | None:
    t = parse_iso(ts)
    return int(t.timestamp() // SLOT_S) if t is not None else None


def run_files(source: RunSource, run: str, infos: dict[str, Any] | None = None) -> tuple[dict[str, Any], dict[str, Any]]:
    """A run's `run.json` and its `signature`: what its digest depends on (its logs' sizes,
    and when it started and finished). `infos` keeps each run's `run.json` by its `stat`,
    so an unchanged one is not read again: a period over hundreds of runs asks for each."""
    info = run_info(source, run, infos)
    sizes = {log: source.size(run, log) for log in DIGEST_LOGS}
    return info, {**sizes, "started_at": info.get("started_at", ""), "finished_at": info.get("finished_at", "")}


def run_info(source: RunSource, run: str, infos: dict[str, Any] | None = None) -> dict[str, Any]:
    """A run's `run.json`, {} for none. `infos` keeps each run's `run.json` by its `stat`,
    so an unchanged one is not read again."""
    st = source.stat(run, layout.RUN_INFO)
    held = (infos or {}).get(run)
    if st is not None and held is not None and held[0] == st:
        info = held[1]
    else:
        info = source.info(run)
        if infos is not None and st is not None:
            infos[run] = (st, info)
    return info if isinstance(info, dict) else {}


def _kind_sums() -> dict[str, Any]:
    """A kind's sums in a slot of a digest, before its first attempt."""
    return {"n": 0, "ok": 0, "partial": 0, "wall": 0.0, "cost": None, "unknown": 0, "tokens": [0] * len(TOKENS), "stops": {}, "walls": []}


def _cost_of(k: Mapping[str, Any]) -> CostTotal:
    """A kind's cost in a slot of a digest."""
    return CostTotal(k["cost"], k["unknown"])


def _add_cost(k: dict[str, Any], cost: CostTotal) -> None:
    """Add `cost` to a kind's sums in a slot of a digest."""
    both = _cost_of(k) + cost
    k["cost"], k["unknown"] = both.cost, both.unknown


def digest(source, run: str) -> dict[str, Any]:
    """What a run did, by 15-minute slot of UTC (`SLOT_S`), as much as its trends need.

    `slots`: `[slot, {"last_ts", "kinds": {kind: {n, ok, partial, wall, cost, unknown, tokens, stops, walls}},
    "models": [...]}]`, oldest first: per kind its attempts, how many passed and how many
    were `partial` (ok, and counted apart from those that passed), their wall
    time, cost (null when none reported one), the launch rounds that reported no cost
    (`unknown`), tokens (`aggregate.TOKENS` order), outcomes, and their
    wall times, sorted (a median over a period stays exact, and joining runs is a list's
    `extend` and one sort); per model what its hops spent (`model_usage`, in order of first use).
    `kinds`: per kind its executor, its tasks, and the tasks whose last attempt passed
    (`tasks_ok`) and was partial (`tasks_partial`), over the whole run, and an implementation
    kind's `base_kind` (`plan.jsonl`); `tasks`: per kind, per task, its attempts as
    `slot, end, slot, end ...` (`end` 1 passed, `PARTIAL`, 0 neither;
    each slot counted from `span[0]`; the last attempt of a slot), for a period that cuts
    the run. `span`: the first and last slot
    of an attempt; `total`: the slots summed, in the same shape, for a period that holds
    the whole run within one of its days (most runs: a period then adds one entry per run,
    not one per slot). `quota`: `[slot, credential, account, window, highest pct]`, every
    window a reading names (`five_hour`, `seven_day` and any other in its `windows`, as
    `seven_day_opus`); `denied`: `[slot, tool, kind, count]`; `safety_stops`: `[slot, part,
    model, kind, count]`, by the attempt's end; `rests` (with the account
    and the reading a rule judged) and `deferred`: their rows."""
    info = source.info(run) or {}
    slots: dict[int, dict[str, Any]] = {}
    rows_of: dict[int, list[dict[str, Any]]] = {}
    kinds: dict[str, dict[str, Any]] = {}
    key_kind: dict[str, str] = {}
    attempts: dict[str, dict[str, list[int]]] = {}
    peaks: dict[tuple[int, str, str, str], float] = {}
    safety: dict[tuple[int, str, str, str], int] = {}
    for e in parse_rows(source.lines(run, layout.JOURNAL)[0]):
        key, kind = str(e.get("key", "")), str(e.get("kind", "?"))
        key_kind[key] = kind
        slot = _slot(e.get("ts"))
        for q in e.get("quota") or ():
            qs = _slot(q.get("observed_at")) if isinstance(q, dict) else None
            if qs is None:
                continue
            for w, pct in _reading_windows(q).items():
                at = (qs, str(q.get("credential", "")), str(q.get("account") or ""), w)
                peaks[at] = max(peaks.get(at, 0.0), pct)
        if slot is None:
            continue
        for stopped in e.get("safety_stops") or ():
            if isinstance(stopped, dict):
                at = (slot, str(stopped.get("part") or "unread"), str(stopped.get("model") or ""), kind)
                safety[at] = safety.get(at, 0) + 1
        partial = e.get("stop") == "partial"  # ok, and counted apart: not passed, not failed
        ok = bool(e.get("ok")) and not partial
        wall, cost, usage = number(e.get("wall_s")) or 0.0, CostTotal.read(e), token_counts(e.get("usage"))
        executor = e.get("executor") or "agent"
        s = slots.setdefault(slot, {"last_ts": "", "kinds": {}})
        s["last_ts"] = max(s["last_ts"], str(e.get("ts", "")))
        k = s["kinds"].setdefault(kind, _kind_sums())
        k["n"] += 1
        k["ok"] += ok
        k["partial"] += partial
        k["wall"] += wall
        _add_cost(k, cost)
        for i, name in enumerate(TOKENS):
            k["tokens"][i] += int((usage or {}).get(name, 0))
        stop = str(e.get("stop", ""))
        k["stops"][stop] = k["stops"].get(stop, 0) + 1
        k["walls"].append(wall)
        kinds.setdefault(kind, {"executor": executor, "tasks": 0, "tasks_ok": 0, "tasks_partial": 0})
        pairs = attempts.setdefault(kind, {}).setdefault(key, [])
        end = PARTIAL if partial else int(ok)
        if pairs and pairs[-2] == slot:
            pairs[-1] = end
        else:
            pairs += [slot, end]
        hops = [
            {"agent": h.get("agent", ""), "model": h.get("model", ""), **CostTotal.read(h).fields(),
             "wall_s": number(h.get("wall_s")) or 0.0, "usage": token_counts(h.get("usage")),
             "other_models": h.get("other_models") if isinstance(h.get("other_models"), dict) else {}}
            for h in e.get("hops") or () if isinstance(h, dict)
        ]  # fmt: skip
        rows_of.setdefault(slot, []).append({"executor": executor, "agent": e.get("agent", ""), "usage": usage, "hops": hops})
    for kind, keys in attempts.items():
        kinds[kind]["tasks"] = len(keys)
        kinds[kind]["tasks_ok"] = sum(pairs[-1] == 1 for pairs in keys.values())
        kinds[kind]["tasks_partial"] = sum(pairs[-1] == PARTIAL for pairs in keys.values())
    for row in parse_rows(line for line in source.lines(run, layout.PLAN)[0] if '"base_kind"' in line):
        if row.get("kind") in kinds and row.get("base_kind"):
            kinds[row["kind"]]["base_kind"] = str(row["base_kind"])
    total: dict[str, Any] = {"last_ts": "", "kinds": {}, "models": model_usage([r for slot in sorted(rows_of) for r in rows_of[slot]])}
    for slot in sorted(slots):
        s = slots[slot]
        total["last_ts"] = max(total["last_ts"], s["last_ts"])
        for kind, k in s["kinds"].items():
            k["walls"].sort()
            t = total["kinds"].setdefault(kind, _kind_sums())
            t["n"] += k["n"]
            t["ok"] += k["ok"]
            t["partial"] += k["partial"]
            t["wall"] += k["wall"]
            _add_cost(t, _cost_of(k))
            t["tokens"] = [a + b for a, b in zip(t["tokens"], k["tokens"], strict=True)]
            for stop, c in k["stops"].items():
                t["stops"][stop] = t["stops"].get(stop, 0) + c
            t["walls"] += k["walls"]
        s["models"] = model_usage(rows_of[slot])
    for t in total["kinds"].values():
        t["walls"].sort()
    denied: dict[tuple[int, str, str], int] = {}
    for launch in parse_rows(source.lines(run, layout.LAUNCHES)[0]):
        slot = _slot(launch.get("ts"))
        if slot is None:
            continue
        for d in launch.get("denied") or ():
            if isinstance(d, dict) and d.get("tool"):
                at = (slot, str(d["tool"]), key_kind.get(str(launch.get("label", "")), ""))
                denied[at] = denied.get(at, 0) + 1
    rests = []
    for r in parse_rows(source.lines(run, layout.RESTS)[0]):
        try:
            rests.append(RestEvent.model_validate(r).model_dump(mode="json", include=_REST_FIELDS, exclude_unset=True))
        except ValidationError:
            continue
    deferred = []
    for d in parse_rows(source.lines(run, layout.DEFERRED)[0]):
        try:
            row = DeferredRow.model_validate(d)
        except ValidationError:
            continue
        cause = row.cause.cause if row.cause is not None else ""
        deferred.append({"ts": row.ts, "key": row.key, "kind": row.kind, "cause": cause, "reason": row.reason[:240]})
    first = min(slots) if slots else 0
    return {
        "version": DIGEST_VERSION,
        "run": run,
        "run_group": info.get("run_group") or run,
        "host_id": info.get("host_id", ""),
        "started_at": info.get("started_at", ""),
        "finished_at": info.get("finished_at", ""),
        "stub": info.get("stub") is True,
        "span": [min(slots), max(slots)] if slots else None,
        "slots": [[slot, slots[slot]] for slot in sorted(slots)],
        "total": total,
        "kinds": kinds,
        "tasks": {kind: [[v - first if i % 2 == 0 else v for i, v in enumerate(p)] for p in ks.values()] for kind, ks in attempts.items()},
        "quota": [[slot, credential, account, window, pct] for (slot, credential, account, window), pct in sorted(peaks.items())],
        "denied": [[slot, tool, kind, n] for (slot, tool, kind), n in sorted(denied.items())],
        "safety_stops": [[slot, part, model, kind, n] for (slot, part, model, kind), n in sorted(safety.items())],
        "rests": rests,
        "deferred": deferred,
    }


def _reading_windows(q: Mapping[str, Any]) -> dict[str, float]:
    """A journal reading's windows and their utilization: `five_hour` and `seven_day`, and
    every other its `windows` names (a model's own week, `seven_day_opus`)."""
    out: dict[str, float] = {}
    for w in WINDOWS:
        pct = number(q.get(f"{w}_pct"))
        if pct is not None:
            out[w] = pct
    windows = q.get("windows")
    for w, v in windows.items() if isinstance(windows, Mapping) else ():
        pct = number(v.get("pct")) if isinstance(v, Mapping) else None
        if pct is not None and isinstance(w, str) and w and w not in out:
            out[w] = pct
    return out


def kept_form(dg: dict[str, Any]) -> dict[str, Any]:
    """A digest as `trends.json` keeps it: its total without the wall times its slots hold
    (`from_kept` puts them back), so a file holds each one once."""
    total = {**dg["total"], "kinds": {k: {f: v for f, v in t.items() if f != "walls"} for k, t in dg["total"]["kinds"].items()}}
    return {**dg, "total": total}


def from_kept(dg: dict[str, Any]) -> dict[str, Any]:
    """A digest read from `trends.json` (`kept_form`) made whole again: its total's wall times."""
    walls: dict[str, list[float]] = {}
    for _, s in dg["slots"]:
        for kind, k in s["kinds"].items():
            walls.setdefault(kind, []).extend(k["walls"])
    for kind, t in dg["total"]["kinds"].items():
        t["walls"] = sorted(walls.get(kind, []))
    return dg


def in_period(info: Mapping[str, Any], period: Period) -> bool:
    """Whether a run may have done something in `period`, by its `run.json` alone: first
    started before it closes (`first_started_at`, the start of its first invocation, else
    `started_at` for a run of an earlier release), and not finished before it opens. A run
    that does not say is kept."""
    started = parse_iso(info.get("first_started_at") or info.get("started_at"))
    finished = parse_iso(info.get("finished_at"))
    if started is not None and started >= period.closes:
        return False
    return not (finished is not None and finished < period.opens)


# --- the trends of a period ------------------------------------------------------------


def _round(v: float | None, n: int = 6) -> float | None:
    return round(v, n) if v is not None else None


def _median(walls: list[float]) -> float:
    """The median of `walls`, sorted (`statistics.median`, without sorting again)."""
    n = len(walls)
    if not n:
        return 0.0
    return walls[n // 2] if n % 2 else (walls[n // 2 - 1] + walls[n // 2]) / 2


class _Slots:
    """The day and the hour of each slot in a period, worked out once each."""

    def __init__(self, period: Period) -> None:
        self.period = period
        self.first = int(period.opens.timestamp()) // SLOT_S
        self.end = int(period.closes.timestamp()) // SLOT_S
        self._days: dict[int, int] = {}

    def holds(self, slot: int) -> bool:
        return self.first <= slot < self.end

    def day(self, slot: int) -> int:
        """The slot's day, as an index of the period's days."""
        d = self._days.get(slot)
        if d is None:
            local = datetime.fromtimestamp(slot * SLOT_S, self.period.zone).date()
            d = self._days[slot] = (local - self.period.start).days
        return d

    def hour(self, slot: int) -> int:
        """The slot's hour, counted from the period's first instant."""
        return (slot - self.first) * SLOT_S // 3600


def aggregate(digests: Iterable[dict[str, Any]], period: Period, groups: Mapping[str, str] | None = None) -> dict[str, Any]:
    """The trends of `period` over run `digests` (`digest`); `groups` maps a kind to the
    group it is counted in (the monitor's `groups`); an implementation kind it does not map is
    counted in its base kind's, each other kind in its own."""
    group_of = dict(groups or {})
    at = _Slots(period)
    days = [d.isoformat() for d in period.days]
    hours = (at.end - at.first) * SLOT_S // 3600
    daily: list[dict[str, Any]] = [{"day": d, "cost_usd": {}, "attempts": 0, "ok": 0, "partial": 0} for d in days]
    kinds: dict[str, dict[str, Any]] = {}
    walls: dict[str, list[float]] = {}
    stops: dict[str, dict[str, Any]] = {}
    denied: dict[str, dict[str, Any]] = {}
    safety: dict[tuple[str, str], dict[str, Any]] = {}
    models: dict[tuple[str, str], dict[str, Any]] = {}
    peaks: dict[tuple[str, str, str], dict[str, Any]] = {}
    rests, deferred, runs = [], [], []
    starts = [[0] * 24 for _ in _WEEKDAYS]
    totals = {"runs": 0, "attempts": 0, "ok": 0, "partial": 0, "cost_usd": None, "cost_unknown": 0, "wall_s": 0.0}
    totals["tokens"] = dict.fromkeys(TOKENS, 0)
    for dg in digests:
        run = dg["run"]
        span = dg["span"]
        if span is not None and at.holds(span[0]) and at.holds(span[1]) and at.day(span[0]) == at.day(span[1]):
            mine = [(span[0], dg["total"])]  # the whole run on one day: its sums, not its slots
        else:
            mine = [(slot, s) for slot, s in dg["slots"] if at.holds(slot)]
        started = period._time_of(dg.get("started_at"))
        if not mine and started is None:
            continue
        if started is not None:
            starts[started.weekday()][started.hour] += 1
        cost = CostTotal()
        n = ok = partial = 0
        wall = 0.0
        last = ""
        for slot, s in mine:
            d = daily[at.day(slot)]
            last = max(last, s["last_ts"])
            for kind, k in s["kinds"].items():
                group = group_of.get(kind) or dg["kinds"][kind].get("base_kind") or kind
                d["attempts"] += k["n"]
                d["ok"] += k["ok"]
                d["partial"] += k["partial"]
                if k["cost"] is not None:
                    d["cost_usd"][group] = round(d["cost_usd"].get(group, 0.0) + k["cost"], 6)
                cost += _cost_of(k)
                into = kinds.setdefault(
                    kind,
                    {"kind": kind, "group": group, "executor": dg["kinds"][kind]["executor"], "tasks": 0, "tasks_ok": 0,
                     "tasks_partial": 0, "attempts": 0, "ok": 0, "partial": 0, "wall_s": 0.0, "wall_s_median": 0.0, "cost_usd": None,
                     "cost_unknown": 0, "tokens": dict.fromkeys(TOKENS, 0)},
                )  # fmt: skip
                into["attempts"] += k["n"]
                into["ok"] += k["ok"]
                into["partial"] += k["partial"]
                into["wall_s"] += k["wall"]
                into.update((CostTotal.read(into) + _cost_of(k)).fields())
                for i, name in enumerate(TOKENS):
                    into["tokens"][name] += k["tokens"][i]
                    totals["tokens"][name] += k["tokens"][i]
                walls.setdefault(kind, []).extend(k["walls"])
                for stop, c in k["stops"].items():
                    st = stops.setdefault(stop, {"stop": stop, "attempts": 0, "kinds": {}})
                    st["attempts"] += c
                    st["kinds"][kind] = st["kinds"].get(kind, 0) + c
                n += k["n"]
                ok += k["ok"]
                partial += k["partial"]
                wall += k["wall"]
            for m in s["models"]:
                add_model_usage(models, m)
        # A task is one key of one run: its last attempt in the period says how it ended.
        whole = dg["span"] is not None and at.holds(dg["span"][0]) and at.holds(dg["span"][1])
        for kind, keys in dg["tasks"].items():
            if whole:
                k = dg["kinds"][kind]
                counted, passed, partly = k["tasks"], k["tasks_ok"], k["tasks_partial"]
            else:
                counted = passed = partly = 0
                first = dg["span"][0] if dg["span"] is not None else 0
                for pairs in keys:
                    end = None
                    for i in range(0, len(pairs), 2):
                        if at.holds(first + pairs[i]):
                            end = pairs[i + 1]
                    if end is not None:
                        counted += 1
                        passed += end == 1
                        partly += end == PARTIAL
            if counted and kind in kinds:
                kinds[kind]["tasks"] += counted
                kinds[kind]["tasks_ok"] += passed
                kinds[kind]["tasks_partial"] += partly
        totals.update((CostTotal.read(totals) + cost).fields())
        totals["attempts"] += n
        totals["ok"] += ok
        totals["partial"] += partial
        totals["wall_s"] += wall
        for slot, credential, account, window, pct in dg["quota"]:
            if at.holds(slot):
                p = peaks.setdefault((credential, account, window), {"daily": {}, "hourly": {}})
                day, hour = at.day(slot), at.hour(slot)
                p["daily"][day] = max(p["daily"].get(day, 0.0), pct)
                p["hourly"][hour] = max(p["hourly"].get(hour, 0.0), pct)
        for slot, tool, kind, c in dg["denied"]:
            if at.holds(slot):
                t = denied.setdefault(tool, {"tool": tool, "count": 0, "kinds": {}})
                t["count"] += c
                if kind:
                    t["kinds"][kind] = t["kinds"].get(kind, 0) + c
        for slot, part, model, kind, c in dg["safety_stops"]:
            if at.holds(slot):
                t = safety.setdefault((part, model), {"part": part, "model": model, "count": 0, "kinds": {}})
                t["count"] += c
                t["kinds"][kind] = t["kinds"].get(kind, 0) + c
        rests += [{**x, "run": run} for x in dg["rests"] if period.day_of(x.get("ts")) is not None]
        deferred += [{**x, "run": run} for x in dg["deferred"] if period.day_of(x.get("ts")) is not None]
        totals["runs"] += 1
        runs.append(
            {
                "run": run,
                "run_group": dg["run_group"],
                "host_id": dg["host_id"],
                "started_at": dg["started_at"],
                "finished_at": dg["finished_at"],
                "last_ts": last,
                "attempts": n,
                "ok": ok,
                "partial": partial,
                **cost.fields(),
                "wall_s": round(wall, 1),
                "stub": dg["stub"],
            }
        )
    for kind, k in kinds.items():
        k["wall_s"] = round(k["wall_s"], 1)
        k["wall_s_median"] = round(_median(sorted(walls.get(kind, []))), 1)
        k["cost_usd"] = _round(k["cost_usd"])
    totals["cost_usd"] = _round(totals["cost_usd"])
    totals["wall_s"] = round(totals["wall_s"], 1)
    runs.sort(key=lambda r: r["started_at"] or r["last_ts"], reverse=True)
    rests.sort(key=lambda r: r.get("ts") or "")
    deferred.sort(key=lambda r: r.get("ts") or "")
    causes: dict[str, int] = {}
    for d in deferred:
        causes[d["cause"]] = causes.get(d["cause"], 0) + 1
    quota = [
        {
            "credential": credential,
            "account": account,
            "window": window,
            "daily_peak": [p["daily"].get(i) for i in range(len(days))],
            "hourly_peak": [p["hourly"].get(h) for h in range(hours)],
        }
        for (credential, account, window), p in sorted(peaks.items())
    ]
    return {
        "period": period.as_dict(),
        "totals": totals,
        "daily": [{**d, "cost_usd": dict(sorted(d["cost_usd"].items()))} for d in daily],
        "kinds": sorted(kinds.values(), key=lambda k: (-(k["cost_usd"] or 0.0), k["kind"])),
        "models": list(models.values()),
        "stops": sorted(stops.values(), key=lambda s: (-s["attempts"], s["stop"])),
        "denials": sorted(denied.values(), key=lambda t: (-t["count"], t["tool"])),
        "safety_stops": sorted(safety.values(), key=lambda t: (-t["count"], t["part"], t["model"])),
        "quota": quota,
        "rests": rests,
        "deferred": deferred,
        "deferred_causes": dict(sorted(causes.items(), key=lambda c: -c[1])),
        "runs": runs,
        "starts": {"weekdays": list(_WEEKDAYS), "hours": list(range(24)), "counts": starts},
    }


# --- the same numbers as panel bodies --------------------------------------------------


def _usd(v: float | None) -> str:
    return "—" if v is None else f"${v:,.2f}" if v >= 1 else f"${v:.4f}".rstrip("0").rstrip(".") if v else "$0"


def _pct(v: float | None) -> str:
    return "—" if v is None else f"{round(v * 100)}%"


def _tokens(n: int) -> str:
    return f"{n / 1e6:.1f}M" if n >= 1e6 else f"{n / 1e3:.0f}k" if n >= 1e3 else str(n)


def _blocks(*items: dict[str, Any] | None) -> dict[str, Any]:
    return {"type": "blocks", "blocks": [x for x in items if x is not None]}


def _kind_tone(k: dict[str, Any]) -> dict[str, Any]:
    """A kind row's tone: failed when a task failed, attention when one was partial."""
    if k["tasks_ok"] + k["tasks_partial"] < k["tasks"]:
        return {"_tone": "failed"}
    return {"_tone": "attention"} if k["tasks_partial"] else {}


def bodies(view: dict[str, Any]) -> dict[str, dict[str, Any]]:
    """The trends as panel bodies (`{"type": "blocks", "blocks": [...]}`), one per section, in
    English: for a page that draws them without words of its own (a static export, a
    pipeline's panel that reuses one). The monitor's own view draws `view` in its words."""
    t, days = view["totals"], view["period"]["days"]
    groups = sorted({g for d in view["daily"] for g in d["cost_usd"]})
    attempts = t["attempts"]
    per_day = t["cost_usd"] / len(days) if t["cost_usd"] is not None else None
    overview = {
        "type": "tiles",
        "tiles": [
            {
                "id": "cost",
                "label": "Cost",
                "value": "not reported" if t["cost_usd"] is None and t["cost_unknown"] else _usd(t["cost_usd"]),
                "sub": [[f"{_usd(per_day)} a day", *([f"{t['cost_unknown']} not reported"] if t["cost_unknown"] else [])]],
            },
            {"id": "attempts", "label": "Attempts", "value": str(attempts), "sub": [[f"{t['runs']} runs"]]},
            {"id": "passed", "label": "Passed", "value": _pct(t["ok"] / attempts if attempts else None)},
            {
                "id": "tokens",
                "label": "Tokens",
                "value": _tokens(sum(t["tokens"][k] for k in ("input", "output", "cache_read", "cache_creation"))),
            },
        ],
    }
    cost = {
        "type": "columns",
        "title": "Cost per day",
        "x": [d[5:] for d in days],
        "series": [{"name": g, "values": [d["cost_usd"].get(g, 0.0) for d in view["daily"]]} for g in groups],
        "unit": "usd",
        "stacked": True,
    }
    kinds = {
        "type": "table",
        "columns": [
            {"id": "kind", "label": "Kind"},
            {"id": "tasks", "label": "Tasks", "align": "end"},
            {"id": "passed", "label": "Passed", "align": "end", "format": "pct"},
            {"id": "partial", "label": "Partial", "align": "end"},
            {"id": "attempts", "label": "Attempts", "align": "end"},
            {"id": "wall", "label": "Median time", "align": "end", "format": "duration"},
            {"id": "tokens", "label": "Tokens", "align": "end", "format": "tokens"},
            {"id": "cost", "label": "Cost", "align": "end", "format": "usd", "bar": True},
        ],
        "rows": [
            {
                "kind": k["kind"],
                "tasks": k["tasks"],
                "passed": k["tasks_ok"] / k["tasks"] if k["tasks"] else None,
                "partial": k["tasks_partial"],
                "attempts": k["attempts"],
                "wall": k["wall_s_median"],
                "tokens": sum(k["tokens"][x] for x in ("input", "output", "cache_read", "cache_creation")),
                "cost": k["cost_usd"],
                **_kind_tone(k),
            }
            for k in view["kinds"]
        ],
    }
    models = {
        "type": "table",
        "columns": [
            {"id": "model", "label": "Model"},
            {"id": "agent", "label": "Coding agent"},
            {"id": "sessions", "label": "Agent sessions", "align": "end"},
            *(
                {"id": k, "label": label, "align": "end", "format": "tokens"}
                for k, label in (("input", "Input"), ("output", "Output"), ("cache_read", "Cache read"), ("cache_creation", "Cache write"))
            ),
            {"id": "cost", "label": "Cost", "align": "end", "format": "usd", "bar": True},
        ],
        "rows": [
            {
                "model": m["model"],
                "agent": m["agent"],
                "sessions": m["sessions"],
                "input": m["input"],
                "output": m["output"],
                "cache_read": m["cache_read"],
                "cache_creation": m["cache_creation"],
                "cost": m["cost_usd"],
            }
            for m in view["models"]
        ],
    }
    failures = {
        "type": "table",
        "columns": [
            {"id": "stop", "label": "Outcome"},
            {"id": "attempts", "label": "Attempts", "align": "end", "bar": True},
            {"id": "kinds", "label": "Kinds"},
        ],
        "rows": [
            {"stop": s["stop"], "attempts": s["attempts"], "kinds": ", ".join(sorted(s["kinds"])), "_tone": "failed"}
            for s in view["stops"]
            if s["stop"] not in ("completed", "skipped", "partial", "cancelled")
        ],
    }
    denials = {
        "type": "table",
        "columns": [
            {"id": "tool", "label": "Tool"},
            {"id": "count", "label": "Refused", "align": "end", "bar": True},
            {"id": "kinds", "label": "Kinds"},
        ],
        "rows": [{"tool": d["tool"], "count": d["count"], "kinds": ", ".join(sorted(d["kinds"]))} for d in view["denials"]],
    }
    safety_stops = {
        "type": "table",
        "columns": [
            {"id": "part", "label": "Stopped"},
            {"id": "model", "label": "By model"},
            {"id": "count", "label": "Safety stops", "align": "end", "bar": True},
            {"id": "kinds", "label": "Kinds"},
        ],
        "rows": [
            {
                "part": s["part"],
                "model": s["model"],
                "count": s["count"],
                "kinds": ", ".join(f"{k} {n}" for k, n in sorted(s["kinds"].items())),
            }
            for s in view["safety_stops"]
        ],
    }
    # An account is named only where one credential has had two (a token was replaced).
    accounts: dict[str, set[str]] = {}
    for q in view["quota"]:
        accounts.setdefault(q["credential"], set()).add(q["account"])

    def series_name(q: dict[str, Any]) -> str:
        who = q["credential"] or "default"
        if len(accounts[q["credential"]]) > 1:
            who += f" ({q['account'] or 'unknown account'})"
        return f"{who} {window_words(q['window'])}"

    usage = {
        "type": "lines",
        "title": "Peak utilization per day",
        "x": [d[5:] for d in days],
        "series": [
            {"name": series_name(q), "values": [p / 100 if p is not None else None for p in q["daily_peak"]]} for q in view["quota"]
        ],
        "unit": "pct",
    }
    starts = {
        "type": "heatmap",
        "title": "Run starts by weekday and hour",
        "x": [f"{h:02d}" for h in view["starts"]["hours"]],
        "y": view["starts"]["weekdays"],
        "values": view["starts"]["counts"],
    }
    deferred = {
        "type": "hbars",
        "title": "Deferred tasks by cause",
        "bars": [{"label": c or "unknown", "value": n} for c, n in view["deferred_causes"].items()],
    }
    runs = {
        "type": "table",
        "columns": [
            {"id": "run", "label": "Run"},
            {"id": "started", "label": "Started", "format": "datetime"},
            {"id": "attempts", "label": "Attempts", "align": "end"},
            {"id": "passed", "label": "Passed", "align": "end", "format": "pct"},
            {"id": "cost", "label": "Cost", "align": "end", "format": "usd"},
            {"id": "wall", "label": "Time", "align": "end", "format": "duration"},
        ],
        "rows": [
            {
                "run": r["run"],
                "started": r["started_at"],
                "attempts": r["attempts"],
                "passed": r["ok"] / r["attempts"] if r["attempts"] else None,
                "cost": r["cost_usd"],
                "wall": r["wall_s"],
            }
            for r in view["runs"][:BODY_RUNS]
        ],
    }
    return {
        "overview": _blocks(overview, cost),
        "kinds": _blocks(kinds),
        "models": _blocks(models),
        "failures": _blocks(failures, deferred if view["deferred_causes"] else None),
        "denials": _blocks(denials),
        "safety_stops": _blocks(safety_stops),
        "quota": _blocks(usage),
        "starts": _blocks(starts),
        "runs": _blocks(runs),
    }
