# Transcript

`<cae-transcript>` shows a conversation with an agent on one line of time: the
session's start with who ran it, then the prompts, the answers, the model's
reasoning, lines of the agent's own log and a row per tool call that opens on
its command and output. Each item has a mark on the line, and the line runs
down the start of the content. A web search lists the pages it returned as
links; a page read shows its URL. Register it with
`@contraagent/elements/transcript/define`, which registers the `<cae-elapsed>`
it draws times with too; the types are in `@contraagent/elements/transcript`.

![A transcript of two sessions: an API request sent again, a web search with 2 results, a log line, 3 reads folded into one line, and the assistant's answer](images/transcript.webp)

<!-- not on the site -->
Live on this topic's page of the documentation site (`pnpm run docs` in `web/`).

::code{file="examples/transcript.ts"}

## Sections and items

The conversation comes in sections, one per session with the agent. Above two
sections, a picker shows one at a time; each section names itself (`title`),
can add short facts after its name (a model) and a mark of how it ended
(`verdict`: ✓ with the tone `done`, ✕ otherwise). A section starts with one
line: its `tags` (who ran it) as facts, and its `details`, folded texts that
open under the line, code (a command line) or prose (a prompt). A detail that
names a `copy` button has one while it is open. A `footer` after the items says
how the section ended, with a list (errors) or a note.

::code{file="../src/transcript/types.ts" from="export interface TranscriptSection {" to="/** Where the reader was in a transcript. */"}

An item is a prompt, a message or reasoning (markdown), an event (a mark, a
title and a detail), a line of the agent's own log, or a tool call. A prompt
and reasoning have a head; the agent's messages have none, and their mark
carries the name (`strings.assistant`) as its accessible name and tooltip. A
tool call shows a small square on the line, then its tool's icon, its name, its
summary and, when it did not simply finish, its status; open, its command and
its output each have a button that copies them. A call that runs has its square
and a line along its start in the running colour, and one that failed has them
in the failed colour; one that was still running when the transcript stopped
being live has its square in the attention colour.

::code{file="../src/transcript/types.ts" from="/** One tool call:" to="/** A labelled value in a section's head (who ran it). */"}

Three or more `read`, `grep` and `glob` calls in a row that all returned fold
into one line that counts the reads and the searches; it opens on the calls.
When the section shown has such lines, a switch above the content opens all of
them; when it has failed tool calls, the same place counts them, and a button
shows the next one.

## Following and reading

`shown` picks a section (0-based); null follows the latest. While the reader
is at the bottom, new content scrolls into view. Once they scroll up, it stays
where they are, and a button over the content counts what arrived below: `count`
is how much the transcript holds (by default its sections and items), so a host
that counts events sets it. A section that starts while the reader is scrolled
up in the latest one keeps the one they read on screen, and the button names
the new one. The button, or End, goes back to the end of the latest section
and follows it again.

`live` shows the end of the latest section as what runs now. A tool call that
runs and is the last item is that end, its line pulsing; a call that runs above
later items is named on a line of its own; with none, the line says the session
waits for its model. A time since
the start shows once the transcript saw it start: for an item that arrived
while it was shown, not for one that was there when it first drew. Without
`live`, a tool call with no result was interrupted.

A host that loads a transcript in pages sets `loading` until the first page
has arrived, and `earlier` to the number of lines before it that are not
loaded: a button then asks for them with `cae-load-earlier`, and the next
`sections` it gets is the content from further back. The line the reader was
looking at stays where it was on the screen. For another transcript, give it a
new element.

`memory` keeps what the reader opened and where they were: `isOpen` and
`setOpen` for the tool calls and the folded lines (`group:<first call's id>`,
and the switch that opens them all as `groups`), `scroll` and `setScroll` for
the position, which is restored once the content has arrived. Without it, all
of it lasts as long as the element. `reveal(id)` opens a tool call and scrolls
it into view once its section is shown; it returns that section's index for
the host to show.

## Events

- `cae-section-change` with `{index}`: the reader picked a section (null: the
  latest). The host sets `shown`.
- `cae-section-shown` with `{index}`: the section on screen changed (-1: none),
  also when a new section keeps the one being read.
- `cae-load-earlier`: the reader asked for the content before `earlier`.

## Look and words

Markdown is turned into HTML by `markdown` (`md` of
`@contraagent/elements/markdown` escapes the text); without it, answers and
reasoning show as plain text. `renderDetail` draws an open prose detail. The
parts are `picker`, `section`, `tag`, `bubble`, `line`, `tool`, `tool-body`
and `verdict`; `tagChips` and `tagStyles` draw tags elsewhere as chips. The
words are `strings` ([Strings](strings.md)): the picker's accessible name (not
shown) and tooltip, the heads and the messages' name, the tool calls' statuses
and copy buttons, the live end, the counts and the buttons above and over the
content.
