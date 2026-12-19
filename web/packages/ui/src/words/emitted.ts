// The rows a task emits while it runs (`TaskDetail.emitted`, the run feed's `emitted`),
// and the notices sent to it (`TaskDetail.notices`, the run feed's `notices`).
import type { NoticeRefusal, NoticeSender } from '@contraagent/api';
import { msg, str } from '@lit/localize';

/** A life of the task that holds no row, no question and no notice. */
export const noEmittedRows = (): string => msg('No emitted rows');

/** `1 emitted row`, `3 emitted rows`: how many rows a life of the task holds. */
export const emittedRowsCount = (n: number): string => (n === 1 ? msg('1 emitted row') : msg(str`${n} emitted rows`));

/** The column of the attempt that emitted a row, numbered from 1. */
export const emittedAttemptHeader = (): string => msg('Attempt', { id: 'emitted-attempt', desc: 'Column: the attempt that emitted a row' });

/** The column of each row's number in its life, for a screen reader (the column shows `#`). */
export const emittedNumberHeader = (): string => msg('Number', { desc: "Column: a row's number, in the order the task emitted it" });

/** The column of a row that is not a JSON object: its whole value. */
export const emittedValueHeader = (): string => msg('Value', { desc: 'Column: the whole value of an emitted row that is not an object' });

/**
 * One life of a task, when it has more than one: the first start of the run that ran it, or a
 * later one, numbered by the life's number (`Resumed run 2`) when the task has more than one
 * later one (`numbered`). A resume's own part of an arrival order is headed the same way.
 */
export const lifeHeading = (life: number, numbered = false): string =>
  life === 0
    ? msg('First run', { desc: 'The rows, questions and notices of the first start of the run that ran the task' })
    : numbered
      ? msg(str`Resumed run ${life}`, { desc: 'The rows, questions and notices of a task in the start of the run after its Nth resume' })
      : resumedRunText();

/** What came in a start of the run after a resume: a life of rows or notices, the rest of an arrival order. */
export const resumedRunText = (): string => msg('Resumed run');

/** The mark of a row a later start of the run copied into the task's new run from the run before it (`EmittedRow.carried_from`). */
export const carriedText = (): string =>
  msg('carried', { desc: 'A mark on an emitted row: a resumed run of the task kept it from the run of the task that the run stopped in' });

/** Where a carried row was first emitted, as the mark's tooltip says it, by the heading of that life: `Emitted in First run (carried_from)`. */
export const carriedTip = (heading: string): string =>
  msg(str`Emitted in ${heading} (carried_from)`, {
    desc: 'The tooltip of a carried row: the run of the task in which a session emitted it',
  });

/** A life that has no end: the run's process stopped while the task ran. */
export const cutLifeText = (): string => msg('The run stopped before this task ended');

/** `1 notice`, `3 notices`: how many notices a life of the task holds. */
export const noticesCount = (n: number): string => (n === 1 ? msg('1 notice') : msg(str`${n} notices`));

/** Who sent a notice: a person, or the flow's code. */
export const senderText = (sender: NoticeSender): string => (sender === 'flow' ? msg('From flow code') : msg('From a person'));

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
    case 'read':
      return msg('handed as the task read them', { desc: 'A notice a Python task read (contraagent.notices())' });
    default:
      return msg(str`handed at ${point}`);
  }
}

/** The id flow code gave a notice: `id review-1`. */
export const noticeIdText = (id: string): string => msg(str`id ${id}`, { desc: 'The id flow code gave a notice (Pending.notify(id=))' });

/** Where a notice's id comes from, as its tooltip names it. */
export const noticeIdTip = (): string => 'Pending.notify(id=)';

/** A notice no session was handed: one the task may still be handed (`pending`), or not. */
export const notHandedText = (pending: boolean): string => (pending ? msg('not handed yet') : msg('not handed'));

/** The sessions a notice was handed to past the first: `+1`. */
export const handedMore = (n: number): string => msg(str`+${n}`);

/** Why a notice of flow code was not sent, in words. */
function refusalText(reason: NoticeRefusal): string {
  switch (reason) {
    case 'ended':
      return msg('task ended', { desc: 'Why a notice was not sent: its task had ended' });
    case 'full':
      return msg('notice limit', { desc: 'Why a notice was not sent: the task had as many notices as its kind allows' });
    case 'long':
      return msg('length limit', { desc: 'Why a notice was not sent: it was longer than its kind allows' });
    case 'reused':
      return msg('id reused', {
        desc: 'Why a notice was not sent: in the same run of the task, flow code had sent a notice of the same id with another text',
      });
  }
}

/** Why a notice of flow code was not sent, after the state: `not sent | task ended`. */
export const refusedText = (reason: NoticeRefusal): string =>
  `${msg('not sent', { desc: 'A notice of flow code that was refused' })}: ${refusalText(reason)}`;

/** The cap behind a refusal, as its tooltip names it. */
export const refusedTip = (reason: NoticeRefusal): string =>
  reason === 'full' ? 'max_notices' : reason === 'long' ? 'max_notice_length' : '';

/** A text's length: `5230 characters`. */
export const charactersText = (n: number): string => msg(str`${n} characters`);
