// The rows a task emits while it runs (`TaskDetail.emitted`, the run feed's `emitted`),
// and the notices sent to it (`TaskDetail.notices`, the run feed's `notices`).
import type { NoticeRefusal, NoticeSender } from '@contraagent/api';
import { msg, str } from '@lit/localize';

/** The task view that shows the rows a task emitted. */
export const emittedRowsLabel = (): string => msg('Emitted rows');

/** What emitted rows are, as the view's tooltip says it. */
export const emittedRowsTip = (): string => msg('Rows the task emitted one by one while it ran, before its output (emits)');

/** A life of the task that holds no row. */
export const noEmittedRows = (): string => msg('No emitted rows');

/** The column of when each row was emitted. */
export const emittedAtHeader = (): string => msg('Emitted at');

/** The column of the attempt that emitted a row, numbered from 1. */
export const emittedAttemptHeader = (): string => msg('Attempt', { id: 'emitted-attempt', desc: 'Column: the attempt that emitted a row' });

/** The column of each row's number in its life, for a screen reader (the column shows `#`). */
export const emittedNumberHeader = (): string => msg('Number', { desc: "Column: a row's number, in the order the task emitted it" });

/** The column of a row that is not a JSON object: its whole value. */
export const emittedValueHeader = (): string => msg('Value', { desc: 'Column: the whole value of an emitted row that is not an object' });

/** One life of a task's rows, when it has more than one: the first start of the run that ran it, or a later one. */
export const lifeHeading = (life: number): string =>
  life === 0 ? msg('First run', { desc: 'The rows or notices of the first start of the run that ran the task' }) : msg('Resumed run');

/** A life that has no end: the run's process stopped while the task ran. */
export const cutLifeText = (): string => msg('The run stopped before this task ended');

/** `1 emitted row`, `3 emitted rows`. */
export const emittedCount = (n: number): string => (n === 1 ? msg('1 emitted row') : msg(str`${n} emitted rows`));

/** `1 notice`, `3 notices`: the heading of a task's notices. */
export const noticesCount = (n: number): string => (n === 1 ? msg('1 notice') : msg(str`${n} notices`));

/** What notices are, as their heading's tooltip says it. */
export const noticesTip = (): string =>
  msg('Text sent to the task while it was queued or ran, which its agent session is handed (contraagent notice send, Pending.notify)');

/** Who sent a notice. */
export const senderText = (sender: NoticeSender): string => (sender === 'flow' ? msg('Sent by flow code') : msg('Sent by a person'));

/** How a sender sends, as its tooltip names it. */
export const senderTip = (sender: NoticeSender): string => (sender === 'flow' ? 'Pending.notify' : 'contraagent notice send');

/** Where a session was handed a notice (`NoticeHanding.point`); a point these words do not know, as it is recorded. */
export function handedText(point: string): string {
  switch (point) {
    case 'start':
      return msg('handed with the prompt', { desc: 'A notice given to an agent session with the prompt of its first round' });
    case 'resume':
      return msg("handed with the next round's prompt");
    case 'turn':
      return msg('handed after tool calls', {
        desc: "A notice given to the agent after its turn's tool calls, before its next model call",
      });
    case 'final':
      return msg('handed as the agent was about to stop');
    case 'asked':
      return msg('handed as the task asked', { desc: 'A notice a Python task read (contraagent.notices())' });
    default:
      return msg(str`handed at ${point}`);
  }
}

/** A notice no session was handed: one the task may still be handed (`pending`), or not. */
export const notHandedText = (pending: boolean): string => (pending ? msg('not handed yet') : msg('not handed'));

/** How many sessions a notice was handed to, when more than one: an agent task's agent sessions, a Python task's attempts. */
export const handedSessions = (n: number, python: boolean): string => (python ? msg(str`${n} attempts`) : msg(str`${n} agent sessions`));

/** Why a notice of flow code was not sent. */
export function refusedText(reason: NoticeRefusal): string {
  switch (reason) {
    case 'ended':
      return msg('not sent: the task had ended');
    case 'full':
      return msg('not sent: the notice limit was reached');
    default:
      return msg('not sent: longer than the length limit');
  }
}

/** The cap behind a refusal, as its tooltip names it. */
export const refusedTip = (reason: NoticeRefusal): string =>
  reason === 'full' ? 'max_notices' : reason === 'long' ? 'max_notice_length' : '';

/** A text's length: `5230 characters`. */
export const charactersText = (n: number): string => msg(str`${n} characters`);
