import Contraagent.Execution.Run
import Contraagent.Runs.Files

/-!
# The journal a resume reads

What `Journal` of `src/contraagent/_internal/execution/journal.py` gives a resume: the rows
of the journal's log (`rows`), each key's last row (`last_rows`), each key's place in the
journal (`places`), which orders the results a resume gives a flow, and the tasks an attempt
of which the run's end cut (`unfinished_keys`).

Left out: what a row holds beyond what a resume reads, and `launches.jsonl`.
-/

namespace Contraagent

/-- The rows of a journal (`Journal.rows`): the complete lines of its log that parse, in the
format a journal row is written in (`JournalRow.model_dump_json`). -/
def journalRows (format : RowFormat JournalRow) (log : Log) : List JournalRow :=
  log.rows format

/-- Each key's last row (`Journal.last_rows`): a row that a later row of its key follows is
left out. -/
def lastRows : List JournalRow → List JournalRow
  | [] => []
  | row :: rest => if rest.any (·.key == row.key) then lastRows rest else row :: lastRows rest

/-- Each key's place in the journal, from the row at `index` on: the index of the key's last
row. A key has one entry, in the order of the keys' last rows. -/
def placesFrom (index : Nat) : List JournalRow → List (Key × Nat)
  | [] => []
  | row :: rest =>
    if rest.any (·.key == row.key) then placesFrom (index + 1) rest
    else (row.key, index) :: placesFrom (index + 1) rest

/-- Each key's place in the order the journal recorded its tasks (`Journal.places`): the index
of its last row. A resume gives the flow driver the results of the tasks it skips in this
order (`FlowDriverState.followUp`). -/
def places (rows : List JournalRow) : List (Key × Nat) :=
  placesFrom 0 rows

/-- The rows a resume reads of the journal as it finds it (`Journal.read`): none when there
is no journal, and nothing when it cannot be read, where the run stops (`Found.read`). -/
def foundRows (format : RowFormat JournalRow) (found : Found) : Option (List JournalRow) :=
  found.read.map (·.filterMap format.parse)

/-- An in-flight marker as `unfinished_keys` reads it, given the rows of the journal: the
marker, with its task's key and how many rows the journal held when the task started, when it
reads. One that does not read names its task by its file when a row of the journal has its
key, and is given as one placed after every row (`rows.length`): its attempt may have begun
after any of them. In a run of run format 1, whose file names two keys can share, such a file
is given once for each key whose file it may be. One whose key no row has gives nothing: a
file name does not give its key back, and a task with no row is not skipped. -/
def readMarker (rows : List JournalRow) (marker : Key × Nat) (reads : Bool) : Option (Key × Nat) :=
  if reads then some marker
  else if rows.any (·.key == marker.1) then some (marker.1, rows.length)
  else none

/-- The keys of the tasks that were in flight when the run's process ended and whose
attempt left no row (`unfinished_keys`). `markers`: the in-flight markers the run left, as
`readMarker` reads them, each with its task's key and how many rows the journal held when the
task started. A marker is of an attempt that did not finish when the journal holds no row of
its key from that place on. -/
def unfinishedKeys (rows : List JournalRow) (markers : List (Key × Nat)) : List Key :=
  (markers.filter fun marker => !(rows.drop marker.2).any (·.key == marker.1)).map (·.1)

end Contraagent
