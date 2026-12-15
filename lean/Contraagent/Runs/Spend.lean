/-!
# The spend log of a run

What `src/contraagent/_internal/runs/spend.py` decides: the rows of a run's spend log
(`spend.jsonl`), and what a resume reads of them. The launches of a run share the run spend
cap (`max_run_spend_usd`), whose reservations and settles `Backends/Launch.lean` describes
(`RunSpend`). A reservation granted under the cap writes a `reserved` row before its launch
starts, and the settle after the launch writes a `charged` row with what the launch cost. A
launch of a run with no cap writes its `charged` row only. Each row is appended and flushed
before the call returns, so every append that returned is on disk, and a power loss may cut
only the append under way (`Runs/Files.lean`).

The log counts what every invocation of the run spent. A resume reads its rows once it ended
the line with no end (`Log.endLine`). What the rows charge is the sum of the `charged` rows
(`spentOf`). A task launches one round at a time, so a `charged` row is of the round of the last
reservation of its key that no `charged` row settled before it, and settles that reservation
alone. A reservation that no `charged` row settles is of a launch whose settle the end of the
earlier invocation cut, or that did not start, and no row holds its cost (`unsettled`). The
resume charges each of them at its reservation, the latest first (`chargeUnsettled`), appends those rows, and
begins the invocation's run spend cap with what the rows then charge and no reservation held. A
launch that the end cut is counted at its reservation, and may have cost one API call more.

A log holds two reservations of one key that no `charged` row settles only after an append that
failed while the run went on: a `charged` row that a full disk refused. A `charged` row of a
later round of the key then settles the later reservation and leaves the earlier one unsettled,
so the next resume counts it. A resume that cannot append its charges begins no invocation
(`Run._open_spend`), so no round settles a reservation that it left unsettled.

Left out: when a row was written, the JSON of its line, and an append that a full disk cuts
while the run goes on.
-/

namespace Contraagent

/-- A sum of money that launches spend (`cost_usd`), in a unit left open: costs are added,
taken from each other and compared, nothing else. -/
abbrev Cost := Int

/-- A row of the spend log (`SpendRow`). `reserved`: the launch of the task of `key` holds a
reservation of `amount` under the run spend cap, before it starts. `charged`: a launch of the
task of `key` cost `cost`, and the last reservation of the key that no `charged` row settled, if
there is one, is settled. -/
inductive SpendRow where
  | reserved (key : String) (amount : Cost)
  | charged (key : String) (cost : Cost)
  deriving DecidableEq, Repr

/-- What a row charges: the cost of a `charged` row, nothing of a `reserved` one. -/
def SpendRow.charge : SpendRow → Cost
  | .reserved _ _ => 0
  | .charged _ cost => cost

/-- What the rows of a spend log charge (`Spent.spent` of `parse`): the sum of the `charged`
rows. -/
def spentOf (rows : List SpendRow) : Cost :=
  (rows.map SpendRow.charge).sum

/-- The reservations `held` without the last of `key`, the one a `charged` row of `key` settles;
`held` when `key` holds none. -/
def settleLast (key : String) (held : List (String × Cost)) : List (String × Cost) :=
  (held.reverse.eraseP (·.1 == key)).reverse

/-- One row read after the reservations `held`: a `reserved` row adds its reservation, and a
`charged` row settles the last reservation of its key (`settleLast`). -/
def unsettledStep (held : List (String × Cost)) : SpendRow → List (String × Cost)
  | .reserved key amount => held ++ [(key, amount)]
  | .charged key _ => settleLast key held

/-- The reservations that no `charged` row settles (`Spent.open` of `parse`), each with its key
and its amount, in the order of the rows. -/
def unsettled (rows : List SpendRow) : List (String × Cost) :=
  rows.foldl unsettledStep []

/-- The rows a resume appends (`charge_open`): a `charged` row of each reservation that no
`charged` row settles, at its amount, the latest reservation first. A `charged` row settles the
last reservation of its key that no `charged` row settled, so the charges of any first rows of the
append settle the reservations they name. -/
def chargeUnsettled (rows : List SpendRow) : List SpendRow :=
  (unsettled rows).reverse.map fun held => .charged held.1 held.2

end Contraagent
