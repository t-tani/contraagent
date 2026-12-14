// The notices of `ca-task-view`'s task, in the rest about it: a short timeline, each
// notice's text and a line of facts (who sent it, when, and whether its sessions were
// handed it, or why it was not sent).
import type { TaskNotice } from '@contraagent/api';
import { html, nothing, type TemplateResult } from 'lit';
import { facts, localTime } from '../../words/format.js';
import {
  charactersText,
  handedSessions,
  handedText,
  lifeHeading,
  noticesCount,
  noticesTip,
  notHandedText,
  refusedText,
  refusedTip,
  senderText,
  senderTip,
} from '../../words/emitted.js';
import { isPy, stateOf, type TaskContext } from './context.js';

/** Whether a notice: handed to a session (`handed`), not sent (`refused`), or not handed (`waiting`). */
type NoticeState = 'handed' | 'refused' | 'waiting';

const stateOfNotice = (n: TaskNotice): NoticeState => (n.refused ? 'refused' : n.handed?.length ? 'handed' : 'waiting');

/** The mark of a notice's state, hidden from a screen reader: the words after it say it. */
const MARKS: Record<NoticeState, string> = { handed: '✓', refused: '✕', waiting: '◌' };

/** What became of a notice, after its mark: the point it was first handed at (and to how many sessions), why it was not sent, or that no session was handed it yet. */
function outcome(c: TaskContext, n: TaskNotice, last: number): { text: string; tip: string } {
  if (n.refused) {
    const cut = n.length !== null && n.length !== undefined ? charactersText(n.length) : '';
    return { text: facts(refusedText(n.refused), cut), tip: refusedTip(n.refused) };
  }
  const handed = n.handed ?? [];
  const first = handed[0];
  if (first) {
    const sessions = new Set(handed.map((h) => h.session)).size;
    return {
      text: facts(handedText(first.point), sessions > 1 ? handedSessions(sessions, isPy(c.detail)) : ''),
      tip: handed.map((h) => facts(localTime(h.at, true), handedText(h.point), h.session)).join('\n'),
    };
  }
  // A notice the task's current life may still hand: the run goes on, and the task is queued or runs.
  const state = stateOf(c);
  const open = c.runLive && n.life === last && (state === 'running' || state === 'waiting');
  return { text: notHandedText(open), tip: '' };
}

/** The task's notices, oldest first: nothing for a task sent none. A later start of the run that ran the task again begins with its heading. */
export function noticesSection(c: TaskContext): TemplateResult | typeof nothing {
  const all = c.notices;
  if (!all.length) return nothing;
  const last = Math.max(...all.map((n) => n.life));
  return html`<section class="notices">
    <h4 class="nh" title=${noticesTip()}>${noticesCount(all.length)}</h4>
    <ol class="ntl">
      ${all.map((n, i) => {
        const state = stateOfNotice(n);
        const { text, tip } = outcome(c, n, last);
        const life = last > 0 && n.life !== all[i - 1]?.life ? html`<li class="nlife meta">${lifeHeading(n.life)}</li>` : nothing;
        return html`${life}<li class="nt" data-state=${state}>
          <div class="ntext" title=${n.text}>${n.text}${n.refused === 'long' ? '…' : ''}</div>
          <div class="meta"><span title=${senderTip(n.sender)}>${senderText(n.sender)}</span> | <span title=${localTime(n.at, true)}>${localTime(n.at)}</span></div>
          <div class="meta nout" title=${tip || nothing}><span class="mk" aria-hidden="true">${MARKS[state]}</span> ${text}</div>
        </li>`;
      })}
    </ol>
  </section>`;
}
