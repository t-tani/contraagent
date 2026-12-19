/-!
# A run's logs

What `append_lines` of `src/contraagent/_internal/runs/files.py` writes to a log, what
`end_line` writes, and which lines its readers read (`read_lines`, `read_log`). A log is a
file of lines, each ended by a newline. A write may be cut: a full disk or a host that lost
power leaves the first bytes of what was written, and a last line with no newline. A run
ends that line as it opens (`end_line`), before it reads the log. A reader of a run's rows
parses each complete line as a row (`parse_rows`), and passes over a line that is none, such
as the first bytes of a row that a cut write left (`RowFormat`). A reader that rests on a log
(`read_log`) may find no file, or a file it cannot read.

Left out: documents (`write_document`), which are replaced whole; reading by byte offset
and by blocks; the text of a line (a line here is its bytes) and the JSON a row is written
in; and the lock that keeps the lines of one call together.
-/

namespace Contraagent

/-- The newline byte. -/
def newline : UInt8 := 10

/-- A line of a log, without its newline: its bytes. -/
abbrev Line := List UInt8

/-- A log file. `lines`: its complete lines, each without its newline, the first first.
`tail`: what follows the last newline, a line with no end yet. -/
structure Log where
  lines : List Line := []
  tail : Line := []
  deriving DecidableEq, Repr

namespace Log

/-- The file with one more byte at its end. -/
def push (log : Log) (byte : UInt8) : Log :=
  if byte == newline then { lines := log.lines ++ [log.tail], tail := [] } else { log with tail := log.tail ++ [byte] }

/-- The file with bytes written at its end. -/
def write (log : Log) (bytes : List UInt8) : Log :=
  bytes.foldl push log

/-- The bytes one call of `append_lines` writes for `rows`, lines without a newline: a
newline first when the file's last line has no end, so that the rows are whole lines, then
each row with its newline. -/
def data (log : Log) (rows : List Line) : List UInt8 :=
  (if log.tail.isEmpty then [] else [newline]) ++ rows.flatMap (· ++ [newline])

/-- `append_lines`: the rows appended to the log, of which `written` bytes reach the file:
all of them, or fewer when the write is cut. A call with no row writes nothing. -/
def append (log : Log) (rows : List Line) (written : Nat) : Log :=
  if rows.isEmpty then log else log.write ((log.data rows).take written)

/-- `end_line`: a last line with no newline is ended by one, every byte of which reaches
the file before the run reads the log, so that the line is read from then on; a log whose
last line is ended is left as it is. -/
def endLine (log : Log) : Log :=
  if log.tail.isEmpty then log else { lines := log.lines ++ [log.tail], tail := [] }

/-- The complete lines of the log (`read_lines`): a last line with no newline is not read. -/
def read (log : Log) : List Line :=
  log.lines

end Log

/-- How a row of a log is written as a line and read back (the writer's `json.dumps`, and
`parse_rows`). A row's line holds no newline. A line that is the first bytes of a row's line,
and not all of it, is no row: a JSON object that is cut does not parse. -/
structure RowFormat (Row : Type) where
  render : Row → Line
  parse : Line → Option Row
  plain : ∀ row, newline ∉ render row
  whole : ∀ row, parse (render row) = some row
  cut : ∀ row line, line <+: render row → line ≠ render row → parse line = none

/-- The rows of a log (`parse_rows` of its complete lines): the complete lines that parse. -/
def Log.rows {Row : Type} (format : RowFormat Row) (log : Log) : List Row :=
  log.read.filterMap format.parse

/-- A log as a reader finds it (`read_log`): no file, a file it cannot read (a disk that
fails to read it, a folder in its place), or a file. -/
inductive Found where
  | absent
  | unreadable
  | present (log : Log)
  deriving DecidableEq, Repr

/-- What a reader that rests on a log reads of it (`read_log`): the complete lines of the
file, none when there is no file, and nothing when the file cannot be read, where the read
raises. What cannot be read is not known to be empty. -/
def Found.read : Found → Option (List Line)
  | .absent => some []
  | .unreadable => none
  | .present log => some log.read

end Contraagent
