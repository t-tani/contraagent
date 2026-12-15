// The questions pane of `ca-task-view`: each question the task's coding agent asked the
// flow code, the newest first, with its answer, the session it was handed to and when,
// and when it was asked; one table per life when the task ran in more than one start of
// the run, the latest first.
import type { TaskAnswer, TaskAsk } from '@contraagent/api';
import { html, nothing, type TemplateResult } from 'lit';
import { facts, localTime } from '../../../words/format.js';
import { answerHandedHeader, answerHeader, askedAtHeader, noValueText, questionHeader } from '../../../words/asks.js';
import { emittedAttemptHeader, emittedNumberHeader, handedMore, lifeHeading, notHandedText, refusedText } from '../../../words/emitted.js';
import { outcomeLabel } from '../../../words/outcome.js';
import { goesOn, type TaskContext } from '../context.js';

/** A JSON value in a cell: on one line, two lines at most, the whole laid out in its tooltip. */
const jsonCell = (v: unknown, cls = '') =>
  html`<span class="ev jmono ${cls}" title=${JSON.stringify(v, null, 2)}>${JSON.stringify(v)}</span>`;

/** A state in words after its mark, the mark hidden from a screen reader. */
const marked = (state: string, mark: string, words: string, tip = '') =>
  html`<span class="st" data-state=${state} title=${tip || nothing}><span class="mk" aria-hidden="true">${mark}</span> ${words}</span>`;

/** The answer: its JSON, why the run sent it with no value, that the question waits for one while its life goes on, or none (`—`). */
function answerCell(a: TaskAnswer | null | undefined, open: boolean) {
  if (!a) return open ? marked('asked', '◌', outcomeLabel('asked')) : html`<span class="jdim">—</span>`;
  if (a.no_value) return html`<span class="jdim" title=${a.no_value}>${noValueText(a.no_value)}</span>`;
  return jsonCell(a.value, a.refused ? 'refused' : '');
}

/** Whether a session was handed the answer, and when: the first session (`+1` for each other; the tooltip a line per session), not yet, never, or that it was not sent. */
function handedCell(a: TaskAnswer | null | undefined, open: boolean) {
  if (!a) return nothing;
  if (a.refused) return marked('refused', '✕', refusedText(a.refused));
  const handed = a.handed ?? [];
  const first = handed[0];
  if (!first) return marked('waiting', '◌', notHandedText(open));
  const more = handed.length > 1 ? ` ${handedMore(handed.length - 1)}` : '';
  const tip = handed.map((h) => facts(localTime(h.at, true), h.session)).join('\n');
  return marked('handed', '✓', localTime(first.at) + more, tip);
}

/** One life's questions, the newest first; `open`: the life goes on, so a question with no answer may still get one. */
function lifeTable(asks: readonly TaskAsk[], open: boolean) {
  const attempts = new Set(asks.map((q) => q.attempt)).size > 1;
  return html`<table class="erows asks">
    <thead>
      <tr>
        <th class="n"><span aria-hidden="true">#</span><span class="sr">${emittedNumberHeader()}</span></th>
        <th>${questionHeader()}</th>
        <th>${answerHeader()}</th>
        <th class="hd">${answerHandedHeader()}</th>
        ${attempts ? html`<th class="n">${emittedAttemptHeader()}</th>` : nothing}
        <th class="at">${askedAtHeader()}</th>
      </tr>
    </thead>
    <tbody>
      ${[...asks].reverse().map(
        (q) => html`<tr>
          <td class="n">${q.number + 1}</td>
          <td data-label=${questionHeader()}>${jsonCell(q.question)}</td>
          <td data-label=${answerHeader()}>${answerCell(q.answer, open)}</td>
          <td class="hd" data-label=${answerHandedHeader()}>${handedCell(q.answer, open)}</td>
          ${attempts ? html`<td class="n" data-label=${emittedAttemptHeader()}>${q.attempt + 1}</td>` : nothing}
          <td class="at" title=${facts(localTime(q.at, true), q.session)}>${localTime(q.at)}</td>
        </tr>`,
      )}
    </tbody>
  </table>`;
}

/**
 * The questions the task asked: the latest life's table, and the earlier lives' under it, each
 * headed by its start of the run when there is more than one. The latest life goes on while the
 * task does in a live run: a question of it with no answer waits for one, and an answer no
 * session was handed is still to be handed.
 */
export function asksPane(c: TaskContext): TemplateResult {
  const byLife = new Map<number, TaskAsk[]>();
  for (const q of c.asks) (byLife.get(q.life) ?? byLife.set(q.life, []).get(q.life))?.push(q);
  const lives = [...byLife.keys()].sort((a, b) => b - a);
  const latest = lives[0];
  const going = goesOn(c);
  return html`<div class="emitted">
    ${lives.map(
      (life) => html`<section>
        ${lives.length > 1 ? html`<div class="life"><h4 class="sect-h">${lifeHeading(life)}</h4></div>` : nothing}
        ${lifeTable(byLife.get(life) ?? [], going && life === latest)}
      </section>`,
    )}
  </div>`;
}
