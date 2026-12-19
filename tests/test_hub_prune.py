"""`Hub.prune`, the hub's retention: old runs go whole (records, transcripts' index rows,
segment objects and open segment files), live, unresponsive and recent runs stay, blobs go
by mark and sweep after their grace period, old heartbeats go; a dry run reports the same
and changes nothing; every step can be repeated after a crash. The hub remembers a run it
pruned: the run's relay, which still holds it, does not bring it back, unless it grows.

`HUBS` lists the stores under test: everything in memory, and Postgres with S3 (RustFS)."""

import dataclasses
import hashlib
import threading
import time
from collections.abc import Callable, Collection, Iterator
from datetime import UTC, datetime, timedelta
from pathlib import Path

import pytest

from contraagent._internal.hub.core import Hub, pruned_answer
from contraagent._internal.hub.protocol import DocumentPut, FileRef, Heartbeat, LogChunk, RecordBatch, RunLiveness, RunRef
from contraagent._internal.hub.segment_objects import MemorySegmentObjects, S3SegmentObjects
from contraagent._internal.hub.segments import MemorySegmentIndex, PostgresSegmentIndex, SegmentedStreamLogs
from contraagent._internal.hub.store import MemoryBlobs, MemoryHubStore, PrunedRun
from contraagent._internal.runs import layout
from hub_services import (
    hub_services,  # noqa: F401  # the fixture that gives a test the services' credentials
    postgres_dsn,
    s3_url,
)

pytestmark = pytest.mark.usefixtures("hub_services")

NOW = datetime.now(UTC).replace(microsecond=0)
OLD = NOW - timedelta(days=40)
RECENT = NOW - timedelta(days=1)
RETAIN = timedelta(days=30)
LOG, OTHER = layout.stream("summarize-a"), layout.stream("summarize-b")


def iso(at: datetime) -> str:
    return at.isoformat(timespec="milliseconds")


def _memory(tmp: Path) -> Hub:
    streams = SegmentedStreamLogs(tmp / "hot", MemorySegmentObjects(), MemorySegmentIndex(), block_bytes=1024, background=False)
    return Hub(MemoryHubStore(), MemoryBlobs(), streams=streams)


def _postgres_s3(tmp: Path) -> Hub:
    from contraagent._internal.hub.postgres import PostgresHubStore
    from contraagent._internal.hub.s3 import S3Blobs

    dsn = postgres_dsn()
    streams = SegmentedStreamLogs(tmp / "hot", S3SegmentObjects(s3_url()), PostgresSegmentIndex(dsn), block_bytes=1024, background=False)
    return Hub(PostgresHubStore(dsn), S3Blobs(s3_url()), streams=streams)


HUBS: dict[str, Callable[[Path], Hub]] = {"memory": _memory, "postgres-s3": _postgres_s3}


@pytest.fixture(params=sorted(HUBS))
def hub(request, tmp_path) -> Iterator[Hub]:
    hub = HUBS[request.param](tmp_path)
    yield hub
    hub.close()


def segmented(hub: Hub) -> SegmentedStreamLogs:
    assert isinstance(hub.streams, SegmentedStreamLogs)
    return hub.streams


def blob(hub: Hub, data: bytes) -> str:
    sha = hashlib.sha256(data).hexdigest()
    hub.put_blob(sha, data)
    return sha


#: A task's emitted rows and notices, as a run ships them with its other logs.
ROWS, NOTICES = layout.emitted("summarize-a"), layout.notices("summarize-a")


def ship(hub: Hub, run_id: str, at: datetime, *, host: str = "h1", uid: str | None = None, files: dict[str, str] | None = None) -> str:
    """A run with records (a task's emitted rows and notices among its logs), a file ref per
    `files` (path: sha256), a sealed transcript (`LOG`) and an open one (`OTHER`), all
    received at `at`; its hub name."""
    ref = RunRef(host_id=host, run_id=run_id, run_uid=uid or f"uid-{run_id}")
    refs = [FileRef(path=p, sha256=sha, size=1, mtime="m") for p, sha in (files or {}).items()]
    docs = [DocumentPut(name=layout.RUN_INFO, text=f'{{"run_id": "{run_id}"}}')]
    journal = LogChunk(log=layout.JOURNAL, offset=0, lines=['{"key": "summarize-a", "ok": true}'])
    rows = LogChunk(log=ROWS, offset=0, lines=['{"life": 0, "began": true}', '{"life": 0, "ended": true, "count": 0}'])
    notices = LogChunk(log=NOTICES, offset=0, lines=['{"sent": "Stop after step 2."}', '{"closed": true}'])
    hub.store.put_batch(RecordBatch(run=ref, logs=[journal, rows, notices], documents=docs, files=refs), iso(at))
    streams = hub.streams
    streams.append(ref.name, ref.run_uid, LOG, 0, [f'{{"i": {i}, "pad": "{"x" * 50}"}}' for i in range(200)], iso(at))
    streams.close(ref.name, ref.run_uid, LOG)
    streams.append(ref.name, ref.run_uid, OTHER, 0, ["open"], iso(at))
    return ref.name


def heartbeat(hub: Hub, host: str, at: datetime, alive: list[str] = ()) -> None:
    runs = [RunLiveness(run=RunRef(host_id=host, run_id=r, run_uid=f"uid-{r}"), alive=True, snapshot={}) for r in alive]
    hub.store.put_heartbeat(Heartbeat(host_id=host, sent_at=iso(at), interval_s=3, ttl_s=12, runs=runs), iso(at))


def objects_of(hub: Hub, name: str) -> list[str]:
    return segmented(hub).objects.keys(f"{name}/")


def hot_files_of(hub: Hub, tmp_path: Path) -> list[Path]:
    return [p for p in (tmp_path / "hot").rglob("*.jsonl")]


# --- runs --------------------------------------------------------------------------------


def test_old_runs_go_and_live_unresponsive_and_recent_runs_stay(hub, tmp_path):
    old = ship(hub, "old", OLD)
    recent = ship(hub, "recent", RECENT)
    live = ship(hub, "live", OLD, host="h2")
    heartbeat(hub, "h2", NOW - timedelta(seconds=5), alive=["live"])
    unresponsive = ship(hub, "lost", OLD, host="h3")
    heartbeat(hub, "h3", OLD, alive=["lost"])
    finished = ship(hub, "finished", OLD, host="h4")  # its host's last heartbeat reported it alive, but run.json says it finished
    finished_info = DocumentPut(name=layout.RUN_INFO, text='{"run_id": "finished", "finished_at": "x"}')
    hub.store.put_batch(
        RecordBatch(run=RunRef(host_id="h4", run_id="finished", run_uid="uid-finished"), documents=[finished_info]), iso(OLD)
    )
    heartbeat(hub, "h4", OLD, alive=["finished"])

    report = hub.prune(older_than=RETAIN, now=NOW)

    assert sorted(report.runs) == sorted([old, finished])
    assert report.kept_runs == {live: "live", unresponsive: "unresponsive"}
    assert sorted(e.name for e in hub.store.runs()) == sorted([recent, live, unresponsive])
    for name in (recent, live, unresponsive):
        uid = hub.store.entry(name).run_uid  # type: ignore[union-attr]
        assert hub.streams.count(name, uid, LOG) == 200 and hub.streams.read(name, uid, OTHER, 0) == (["open"], 1)
        assert hub.store.count(name, ROWS) == hub.store.count(name, NOTICES) == 2
    # a removed run's task logs go with it, and the hub remembers how many lines it held of them
    assert hub.store.count(old, ROWS) == hub.store.count(old, NOTICES) == -1
    pruned = hub.store.pruned(old)
    assert pruned is not None and pruned.logs[ROWS] == pruned.logs[NOTICES] == 2
    # a second prune finds nothing more to remove
    again = hub.prune(older_than=RETAIN, now=NOW)
    assert again.runs == [] and again.segments == [] and again.transcripts == []


def test_a_removed_runs_transcripts_go_index_rows_objects_and_open_segment_files(hub, tmp_path):
    old = ship(hub, "old", OLD)
    kept = ship(hub, "kept", RECENT)
    streams = segmented(hub)
    sealed = objects_of(hub, old)
    assert sealed and streams.index.segments(old, "uid-old", LOG)
    assert any(quote_part(old) in p.parts for p in hot_files_of(hub, tmp_path))

    report = hub.prune(older_than=RETAIN, now=NOW)

    assert report.runs == [old] and report.segments == sealed
    assert objects_of(hub, old) == [] and streams.index.segments(old, "uid-old", LOG) == []
    assert streams.index.logs(old, "uid-old") == [] and streams.index.activity(old, "uid-old") is None
    assert (old, "uid-old") not in streams.runs()
    assert not any(quote_part(old) in p.parts for p in hot_files_of(hub, tmp_path))
    assert hub.source().activity(old) is None and hub.source().runs() == [kept]
    assert objects_of(hub, kept) and any(quote_part(kept) in p.parts for p in hot_files_of(hub, tmp_path))


def quote_part(name: str) -> str:
    from urllib.parse import quote

    return quote(name, safe="")


def test_a_run_with_no_activity_time_stays(tmp_path):
    hub = _memory(tmp_path)
    hub.store.put_batch(RecordBatch(run=RunRef(host_id="h", run_id="r", run_uid="u")), "")
    report = hub.prune(older_than=RETAIN, now=NOW)
    assert report.runs == [] and report.kept_runs == {"r@h": "no activity"}


def test_transcripts_of_a_replaced_run_uid_go_once_old(hub, tmp_path):
    name = ship(hub, "r", OLD, uid="first")
    ship(hub, "r", RECENT, uid="second")  # a new run under the same name replaces the records
    report = hub.prune(older_than=RETAIN, now=NOW)
    assert report.runs == [] and report.transcripts == [(name, "first")]
    assert hub.streams.count(name, "first", LOG) == -1 and objects_of(hub, f"{name}/first") == []
    assert hub.streams.count(name, "second", LOG) == 200


# --- blobs -------------------------------------------------------------------------------


def test_a_blob_shared_with_a_kept_run_stays(hub, tmp_path):
    shared, own = blob(hub, b"shared"), blob(hub, b"only the old run")
    ship(hub, "old", OLD, files={"/w/a": shared, "/w/b": own})
    ship(hub, "kept", RECENT, files={"/w/a": shared})
    later = NOW + timedelta(days=2)  # every blob is past its grace period
    report = hub.prune(older_than=RETAIN, now=later)
    assert report.runs == ["old@h1"] and report.blobs == [own] and report.blob_bytes == len(b"only the old run")
    assert hub.blobs.has(shared) and not hub.blobs.has(own)
    got = hub.source().file("kept@h1", "/w/a")
    assert got is not None and (got.text, got.size, got.mtime) == ("shared", 6, "m")


def test_an_unreferenced_blob_stays_while_young_and_goes_when_old(hub, tmp_path):
    young = blob(hub, b"uploaded before its file ref")
    assert hub.prune(older_than=RETAIN, now=NOW).blobs == []
    assert hub.blobs.has(young)
    report = hub.prune(older_than=RETAIN, now=NOW + timedelta(days=2))
    assert report.blobs == [young] and not hub.blobs.has(young)
    assert hub.prune(older_than=RETAIN, now=NOW + timedelta(days=2), blob_grace=timedelta(days=3)).blobs == []


def test_a_blob_a_relay_asked_for_stays_while_its_file_ref_is_on_its_way(hub, tmp_path):
    """A relay that finds the hub holds a blob sends a file ref without the content. The
    blob may be old and named by no file ref yet: asking for it renews it, so a prune before
    the file ref arrives keeps it, also when the relay asks while the prune is under way,
    after the prune read the file refs."""
    grace = timedelta(seconds=1.5)  # S3 dates an object to the second
    asked, during, never = blob(hub, b"asked before the prune"), blob(hub, b"asked during the prune"), blob(hub, b"never asked")
    dated = max(item.modified for item in hub.blobs.items())
    while datetime.now(UTC) < dated + grace + timedelta(seconds=1.2):
        time.sleep(0.05)
    assert sorted(hub.prune(older_than=RETAIN, blob_grace=grace, dry_run=True).blobs) == sorted([asked, during, never])

    assert hub.has_blob(asked)  # a relay is about to send a file ref of it
    read = hub.store.referenced_blobs

    def read_then_a_relay_asks(excluding: Collection[str] = ()) -> set[str]:
        referenced = read(excluding)
        assert hub.has_blob(during)
        return referenced

    hub.store.referenced_blobs = read_then_a_relay_asks  # type: ignore[method-assign]
    try:
        report = hub.prune(older_than=RETAIN, blob_grace=grace)
    finally:
        hub.store.referenced_blobs = read  # type: ignore[method-assign]
    assert report.blobs == [never]
    assert hub.blobs.has(asked) and hub.blobs.has(during) and not hub.blobs.has(never)
    name = ship(hub, "new", NOW, files={"/w/a": asked, "/w/b": during})
    got = hub.source().file(name, "/w/a"), hub.source().file(name, "/w/b")
    assert [g.text if g is not None else None for g in got] == ["asked before the prune", "asked during the prune"]


# --- heartbeats --------------------------------------------------------------------------


def test_old_heartbeats_go_unless_they_report_an_unresponsive_run(hub, tmp_path):
    heartbeat(hub, "gone", OLD)
    heartbeat(hub, "up", NOW - timedelta(seconds=1))
    ship(hub, "lost", OLD, host="lost-host")
    heartbeat(hub, "lost-host", OLD, alive=["lost"])
    report = hub.prune(older_than=RETAIN, now=NOW)
    assert report.heartbeats == ["gone"] and report.kept_heartbeats == {"lost-host": "unresponsive run"}
    assert set(hub.store.heartbeats()) == {"up", "lost-host"}
    # once the unresponsive run is removed by hand, its host's heartbeat goes too
    hub.store.delete_run("lost@lost-host")
    assert hub.prune(older_than=RETAIN, now=NOW).heartbeats == ["lost-host"]


def test_the_heartbeat_of_a_host_that_is_up_stays_and_its_runs_stay_live(hub, tmp_path):
    """A relay with a TTL longer than the retention: its heartbeat is old and its host is
    still up, so the run it reports is live. A prune that removed the heartbeat would leave
    the run neither live nor unresponsive, and the next prune would remove it."""
    name = ship(hub, "busy", OLD, host="far")
    runs = [RunLiveness(run=RunRef(host_id="far", run_id="busy", run_uid="uid-busy"), alive=True, snapshot={})]
    ttl = (RETAIN + timedelta(days=20)) / timedelta(seconds=1)
    hub.store.put_heartbeat(Heartbeat(host_id="far", sent_at=iso(OLD), interval_s=3, ttl_s=ttl, runs=runs), iso(OLD))
    for _ in range(2):
        report = hub.prune(older_than=RETAIN, now=NOW)
        assert report.runs == [] and report.heartbeats == [] and report.kept_runs == {name: "live"}
    assert set(hub.store.heartbeats()) == {"far"} and [e.name for e in hub.store.runs()] == [name]


# --- a dry run ---------------------------------------------------------------------------


def test_a_dry_run_changes_nothing_and_reports_the_same(hub, tmp_path):
    shared, own, stray = blob(hub, b"shared"), blob(hub, b"own"), blob(hub, b"stray")
    ship(hub, "old", OLD, files={"/a": shared, "/b": own})
    ship(hub, "kept", RECENT, files={"/a": shared})
    ship(hub, "r", OLD, uid="first")
    ship(hub, "r", RECENT, uid="second")
    ship(hub, "lost", OLD, host="h3")
    heartbeat(hub, "h3", OLD, alive=["lost"])
    heartbeat(hub, "gone", OLD)
    later = NOW + timedelta(days=2)

    def state() -> tuple:
        streams = segmented(hub)
        runs = sorted(streams.runs())
        return (
            hub.store.runs(),
            {n: hub.store.activity(n) for n in (e.name for e in hub.store.runs())},
            runs,
            {r: (streams.logs(*r), streams.activity(*r), [streams.count(*r, lg) for lg in streams.logs(*r)]) for r in runs},
            streams.objects.keys(),
            sorted(hot_files_of(hub, tmp_path)),
            sorted(hub.store.heartbeats()),
            sorted(b.sha256 for b in hub.blobs.items()),
        )

    before = state()
    dry = hub.prune(older_than=RETAIN, now=later, dry_run=True)
    assert state() == before
    real = hub.prune(older_than=RETAIN, now=later)
    assert dataclasses.replace(dry, dry_run=False) == real
    assert real.runs == ["old@h1"] and real.transcripts == [("r@h1", "first")] and real.heartbeats == ["gone"]
    assert sorted(real.blobs) == sorted([own, stray]) and len(real.segments) == 2


# --- concurrency and crashes -------------------------------------------------------------


def test_a_prune_during_ingest_loses_nothing(hub, tmp_path):
    olds = [ship(hub, f"old{i}", OLD) for i in range(5)]
    ref = RunRef(host_id="h1", run_id="busy", run_uid="uid-busy")
    stop = threading.Event()
    sent = {"records": 0, "lines": 0}

    def ingest() -> None:
        while not stop.is_set() or sent["lines"] < 50:
            n = sent["lines"]
            hub.records(
                RecordBatch(
                    run=ref,
                    logs=[
                        LogChunk(log=layout.PLAN, offset=n, lines=[f"plan {n}"]),
                        LogChunk(log=LOG, offset=n, lines=[f"line {n}"]),
                    ],
                )
            )
            sent["lines"] = n + 1

    worker = threading.Thread(target=ingest)
    worker.start()
    try:
        report = hub.prune(older_than=RETAIN)
    finally:
        stop.set()
        worker.join()
    assert sorted(report.runs) == sorted(olds)
    n = sent["lines"]
    assert hub.store.lines("busy@h1", layout.PLAN) == ([f"plan {i}" for i in range(n)], n)
    assert hub.streams.read("busy@h1", "uid-busy", LOG, 0) == ([f"line {i}" for i in range(n)], n)
    assert hub.prune(older_than=RETAIN).runs == []


@pytest.mark.parametrize("log", [layout.PLAN, OTHER])
def test_a_run_that_a_batch_reaches_while_it_is_pruned_stays_whole(hub, tmp_path, log):
    """A prune reads a run's activity, finds it old, and removes the run. A batch that
    arrives between the two, of a record or of a transcript, dates the run before it stores
    a line: the removal goes by the activity as it is then, and leaves the run. It removed
    the run with the line, and remembered the run as pruned with the line counted, so the
    relay was told the hub held a line that it did not."""
    name = ship(hub, "old", OLD)
    ref = RunRef(host_id="h1", run_id="old", run_uid="uid-old")
    before = hub.streams.count(name, "uid-old", OTHER) if log == OTHER else 0
    logs = hub.streams.logs

    def a_batch_arrives_first(run: str, uid: str) -> list[str]:  # as the prune counts the run's transcripts
        hub.streams.logs = logs  # type: ignore[method-assign]
        accepted = hub.records(RecordBatch(run=ref, logs=[LogChunk(log=log, offset=before, lines=["new"])]))
        assert accepted.logs[log] == before + 1
        return logs(run, uid)

    hub.streams.logs = a_batch_arrives_first  # type: ignore[method-assign]
    report = hub.prune(older_than=RETAIN, now=NOW)
    assert report.runs == [] and report.segments == [] and hub.store.pruned(name) is None
    assert [e.name for e in hub.store.runs()] == [name]
    assert hub.store.lines(name, layout.JOURNAL)[1] == 1 and hub.streams.count(name, "uid-old", LOG) == 200
    held = hub.store.lines(name, log) if log == layout.PLAN else hub.streams.read(name, "uid-old", log, 0)
    assert held[0][-1] == "new"
    assert hub.prune(older_than=RETAIN, now=NOW).runs == []  # it is not old any more


def test_a_batch_that_is_stored_after_its_run_was_pruned_leaves_no_memory_of_the_prune(hub, tmp_path):
    """The hub finds no memory of a prune for a batch's run, the prune removes the run, and
    the batch is stored. A name then held both a run, of that batch alone, and the memory of
    the pruned one, by which the relay's next request was answered. Storing a batch ends
    the memory: the relay is told how little the hub holds, and sends the run again."""
    name = ship(hub, "old", OLD)
    ref = RunRef(host_id="h1", run_id="old", run_uid="uid-old")
    pruned = hub.store.pruned

    def then_the_prune_runs(run: str):
        hub.store.pruned = pruned  # type: ignore[method-assign]
        found = pruned(run)
        assert hub.prune(older_than=RETAIN, now=NOW).runs == [name]
        return found

    hub.store.pruned = then_the_prune_runs  # type: ignore[method-assign]
    accepted = hub.records(RecordBatch(run=ref, logs=[LogChunk(log=layout.JOURNAL, offset=1, lines=["later"])]))
    assert accepted.logs == {layout.JOURNAL: 0}  # fewer than the relay sent: it sends the run again
    assert hub.store.pruned(name) is None and [e.name for e in hub.store.runs()] == [name]
    again = hub.records(RecordBatch(run=ref, logs=[LogChunk(log=layout.JOURNAL, offset=0, lines=["first", "later"])]))
    assert again.logs == {layout.JOURNAL: 2} and hub.store.lines(name, layout.JOURNAL) == (["first", "later"], 2)


def test_appends_to_a_run_being_dropped_wait_and_start_anew(tmp_path):
    streams = SegmentedStreamLogs(tmp_path / "hot", MemorySegmentObjects(), MemorySegmentIndex(), block_bytes=256, background=False)
    errors: list[BaseException] = []

    def append_forever(stop: threading.Event) -> None:
        try:
            while not stop.is_set():
                held = streams.held("r@h", "u", LOG).held
                streams.append("r@h", "u", LOG, held, [f"line {held}"], "t")
        except BaseException as e:  # reported below
            errors.append(e)

    stop = threading.Event()
    worker = threading.Thread(target=append_forever, args=(stop,))
    worker.start()
    try:
        for _ in range(20):
            streams.close("r@h", "u", LOG)
            streams.drop("r@h", "u")
    finally:
        stop.set()
        worker.join()
    assert errors == []
    lines, total = streams.read("r@h", "u", LOG, 0)
    assert lines == [f"line {i}" for i in range(total)]  # every line since the last drop, from line 0


class CrashAfterIndexDrop(MemorySegmentIndex):
    """A memory index whose `drop` deletes the rows and then fails: a crash before the objects go."""

    crash = True

    def drop(self, name, uid):
        super().drop(name, uid)
        if self.crash:
            raise RuntimeError("crash after the index delete")


def test_a_crash_after_the_index_delete_leaves_a_pruned_run_and_objects_for_the_sweep(tmp_path):
    index = CrashAfterIndexDrop()
    streams = SegmentedStreamLogs(tmp_path / "hot", MemorySegmentObjects(), index, block_bytes=1024, background=False)
    hub = Hub(MemoryHubStore(), MemoryBlobs(), streams=streams)
    old = ship(hub, "old", OLD)
    sealed = objects_of(hub, old)
    with pytest.raises(RuntimeError):
        hub.prune(older_than=RETAIN, now=NOW)
    # The records went first, with the memory of the prune: the run's relay is answered by it.
    assert hub.store.entry(old) is None and hub.store.pruned(old) is not None
    # the index rows are gone, so no reader follows one to an object; the objects remain
    assert index.segments(old, "uid-old", LOG) == [] and objects_of(hub, old) == sealed
    index.crash = False
    assert hub.prune(older_than=RETAIN, now=NOW).runs == []  # nothing more to remove
    assert streams.sweep() == sealed and objects_of(hub, old) == []


def test_a_crash_before_the_transcripts_go_is_completed_by_a_second_prune(tmp_path):
    class Down(SegmentedStreamLogs):
        down = True

        def drop(self, name, uid, *, dry_run=False):
            if self.down and not dry_run:
                raise RuntimeError("crash before the transcripts go")
            return super().drop(name, uid, dry_run=dry_run)

    streams = Down(tmp_path / "hot", MemorySegmentObjects(), MemorySegmentIndex(), block_bytes=1024, background=False)
    hub = Hub(MemoryHubStore(), MemoryBlobs(), streams=streams)
    old = ship(hub, "old", OLD)
    sealed = objects_of(hub, old)
    with pytest.raises(RuntimeError):
        hub.prune(older_than=RETAIN, now=NOW)
    assert hub.store.entry(old) is None and objects_of(hub, old) == sealed
    streams.down = False
    report = hub.prune(older_than=RETAIN, now=NOW)
    assert report.runs == [] and report.transcripts == [(old, "uid-old")] and report.segments == sealed
    assert objects_of(hub, old) == []


# --- a pruned run and its relay ----------------------------------------------------------


def probe(hub: Hub, run_id: str, offsets: dict[str, int], lines: dict[str, list[str]] | None = None, uid: str | None = None):
    """What the hub answers the relay of `run_id` that names each log of `offsets` from that
    line on, with the lines of `lines`."""
    ref = RunRef(host_id="h1", run_id=run_id, run_uid=uid or f"uid-{run_id}")
    chunks = [LogChunk(log=log, offset=at, lines=(lines or {}).get(log, [])) for log, at in offsets.items()]
    return hub.records(RecordBatch(run=ref, logs=chunks))


def test_a_pruned_run_is_not_stored_again_when_its_relay_asks_what_the_hub_holds(hub, tmp_path):
    """The host of a pruned run still holds it, and its relay asks how many lines the hub
    holds. The hub answered none, the relay sent the run again, and the hub held it for
    another retention."""
    old = ship(hub, "old", OLD)
    assert hub.prune(older_than=RETAIN, now=NOW).runs == [old]
    pruned = hub.store.pruned(old)
    held = {layout.JOURNAL: 1, ROWS: 2, NOTICES: 2, LOG: 200, OTHER: 1}
    assert pruned is not None and pruned.run_uid == "uid-old" and pruned.logs == held
    asked = probe(hub, "old", held)
    assert asked.logs == held  # as the relay has it: nothing to send
    assert hub.store.entry(old) is None and hub.streams.logs(old, "uid-old") == []
    assert hub.prune(older_than=RETAIN, now=NOW).runs == []


def test_a_relay_that_lost_its_progress_does_not_bring_a_pruned_run_back(hub, tmp_path):
    old = ship(hub, "old", OLD)
    hub.prune(older_than=RETAIN, now=NOW)
    # It sends the run from its start: the hub says how far it held it, and takes no line.
    sent = probe(hub, "old", {layout.JOURNAL: 0, LOG: 0}, {layout.JOURNAL: ['{"key": "summarize-a", "ok": true}'], LOG: ["x"] * 50})
    assert sent.logs == {layout.JOURNAL: 1, LOG: 200}
    assert hub.store.entry(old) is None and hub.store.pruned(old) is not None


def test_a_pruned_run_that_grows_is_stored_again_from_its_start(hub, tmp_path):
    old = ship(hub, "old", OLD)
    hub.prune(older_than=RETAIN, now=NOW)
    grown = probe(hub, "old", {layout.JOURNAL: 1}, {layout.JOURNAL: ['{"key": "summarize-b", "ok": true}']})
    assert grown.logs == {layout.JOURNAL: 0}  # the hub holds none of it: the relay sends it all
    assert hub.store.pruned(old) is None and hub.store.entry(old) is not None
    again = probe(hub, "old", {layout.JOURNAL: 0}, {layout.JOURNAL: ["{}", "{}"]})
    assert again.logs == {layout.JOURNAL: 2}


def test_another_run_under_a_pruned_run_s_name_is_stored(hub, tmp_path):
    old = ship(hub, "old", OLD)
    hub.prune(older_than=RETAIN, now=NOW)
    new = probe(hub, "old", {layout.JOURNAL: 0}, uid="uid-new")
    assert new.logs == {layout.JOURNAL: 0}
    entry = hub.store.entry(old)
    assert entry is not None and entry.run_uid == "uid-new" and hub.store.pruned(old) is None


def test_a_log_the_pruned_run_s_record_does_not_count_is_answered_as_the_relay_has_it():
    """A chunk with no line is no new line, whatever its offset: the hub agrees with it."""
    pruned = PrunedRun("u", "t", {"journal.jsonl": 3})
    asks = [LogChunk(log="journal.jsonl", offset=5, lines=[]), LogChunk(log="streams/a.stream.jsonl", offset=7, lines=[])]
    assert pruned_answer(pruned, asks) == {"journal.jsonl": 5, "streams/a.stream.jsonl": 7}
    assert pruned_answer(pruned, [LogChunk(log="journal.jsonl", offset=0, lines=["a", "b", "c"])]) == {"journal.jsonl": 3}
    assert pruned_answer(pruned, [LogChunk(log="journal.jsonl", offset=2, lines=["c", "d"])]) is None
    assert pruned_answer(pruned, [LogChunk(log="streams/a.stream.jsonl", offset=0, lines=["new"])]) is None


def test_objects_left_by_a_crash_are_deleted_by_the_segment_sweep(tmp_path):
    index = CrashAfterIndexDrop()
    streams = SegmentedStreamLogs(tmp_path / "hot", MemorySegmentObjects(), index, block_bytes=1024, background=False)
    hub = Hub(MemoryHubStore(), MemoryBlobs(), streams=streams)
    old = ship(hub, "old", OLD)
    sealed = objects_of(hub, old)
    with pytest.raises(RuntimeError):
        hub.prune(older_than=RETAIN, now=NOW)
    assert streams.sweep() == sealed and objects_of(hub, old) == []
