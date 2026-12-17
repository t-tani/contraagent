// The notices of `ca-task-view`'s task, in the rest about it: a short timeline, a notice its
// text (two lines at most, the whole in its tooltip) with when it was sent at the end of the first,
// then a line of who sent it, its id when flow code gave one, and what became of it (the first session
// handed it and where, why it was not sent, or that no session was handed it).
import type { TaskNotice } from '@contraagent/api';
import { html, nothing, type TemplateResult } from 'lit';
import { facts, localTime } from '../../words/format.js';
import {
  charactersText,
  handedMore,
  handedText,
  lifeHeading,
  noticeIdText,
  noticeIdTip,
  noticesCount,
  notHandedText,
  refusedText,
  refusedTip,
  senderText,
  senderTip,
} from '../../words/emitted.js';
import { goesOn, type TaskContext } from './context.js';

/** Whether a notice: handed to a session (`handed`), not sent (`refused`), or not handed (`waiting`). */
type NoticeState = 'handed' | 'refused' | 'waiting';

const stateOfNotice = (n: TaskNotice): NoticeState => (n.refused ? 'refused' : n.handed?.length ? 'handed' : 'waiting');

/** The mark of a notice's state, hidden from a screen reader: the words after it say it. */
const MARKS: Record<NoticeState, string> = { handed: '✓', refused: '✕', waiting: '◌' };

/**
 * What became of a notice, in words, and its tooltip: where the first session was handed it
 * (`+1` for each other session; the tooltip a line per session: when, where, which), why it was
 * not sent, or that no session was handed it.
 */
function outcome(c: TaskContext, n: TaskNotice, last: number): { text: string; tip: string } {
  if (n.refused) {
    const cut = n.length !== null && n.length !== undefined ? charactersText(n.length) : '';
    return { text: cut ? `${refusedText(n.refused)} (${cut})` : refusedText(n.refused), tip: refusedTip(n.refused) };
  }
  const handed = n.handed ?? [];
  const first = handed[0];
  if (first) {
    const more = handed.length > 1 ? ` ${handedMore(handed.length - 1)}` : '';
    return {
      text: handedText(first.point) + more,
      tip: handed.map((h) => facts(localTime(h.at, true), handedText(h.point), h.session)).join('\n'),
    };
  }
  // A notice the task's current life may still hand: the run goes on, the task is queued, runs or waits for an answer,
  // and, of flow code's, its outcome is not decided (`untaken`, its life ended first).
  const decided = n.outcome !== null && n.outcome !== undefined;
  return { text: notHandedText(!decided && goesOn(c) && n.life === last), tip: '' };
}

/** The task's notices, oldest first: nothing for a task sent none. A later start of the run that ran the task again begins with its heading. */
export function noticesSection(c: TaskContext): TemplateResult | typeof nothing {
  const all = c.notices;
  if (!all.length) return nothing;
  const last = Math.max(...all.map((n) => n.life));
  return html`<section class="notices">
    <h4 class="nh">${noticesCount(all.length)}</h4>
    <ol class="ntl">
      ${all.map((n, i) => {
        const state = stateOfNotice(n);
        const { text, tip } = outcome(c, n, last);
        const life = last > 0 && n.life !== all[i - 1]?.life ? html`<li class="nlife meta">${lifeHeading(n.life)}</li>` : nothing;
        return html`${life}<li class="nt" data-state=${state}>
          <div class="nhead">
            <span class="ntext" title=${n.text}>${n.text}${n.refused === 'long' ? '…' : ''}</span>
            <span class="meta nat" title=${localTime(n.at, true)}>${localTime(n.at)}</span>
          </div>
          <div class="meta nl"><span class="nfrom" title=${senderTip(n.sender)}>${senderText(n.sender)}</span> | ${
            n.id ? html`<span class="nid" title=${noticeIdTip()}>${noticeIdText(n.id)}</span> | ` : nothing
          }<span class="nout" title=${tip || nothing}><span class="mk" aria-hidden="true">${MARKS[state]}</span> ${text}</span></div>
        </li>`;
      })}
    </ol>
  </section>`;
}
