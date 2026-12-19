// A task's outcome in words: its status, a count of tasks in a state, a plan
// state. The code's terms (`recovered`, `blocked`) stay in the data and in
// tooltips; the words are the reader's (packages/ui/WORDS.md).
import { planOutcome, type Outcome, type PlanNode } from '@contraagent/api';
import { msg, str } from '@lit/localize';

/** What happened to a task. */
export function outcomeLabel(o: Outcome): string {
  switch (o) {
    case 'done':
      return msg('done', { id: 'outcome-done', desc: 'The status of a task: done' });
    case 'recovered':
      return msg('done after retrying');
    case 'partial':
      return msg('partly done', {
        id: 'outcome-partial',
        desc: 'The status of a task whose output is a placeholder: a service it needed was unavailable (partial)',
      });
    case 'failed':
      return msg('failed');
    case 'not_started':
      return msg('not started');
    case 'running':
      return msg('running');
    case 'asked':
      return msg('waiting for an answer', {
        id: 'outcome-asked',
        desc: 'The status of a task that stopped and waits, queued, for the answer to a question it asked the flow code',
      });
    case 'waiting':
      return msg('waiting');
    case 'skipped':
      return msg('skipped');
    case 'cancelled':
      return msg('cancelled', {
        id: 'outcome-cancelled',
        desc: 'The status of a task that was stopped, or never started, because the flow code cancelled it or no part of the pipeline waited for its result any longer (cancelled)',
      });
  }
}

/** What happened to a task, in a run that is `live` or over: a task still waiting when the run ended is "not run". */
export const taskStatusLabel = (o: Outcome, live: boolean): string => (o === 'waiting' && !live ? msg('not run') : outcomeLabel(o));

/** A plan node's state (the task matrix, progress by kind). */
export const planStateLabel = (s: PlanNode['state']): string => outcomeLabel(planOutcome(s));

/**
 * How many tasks are in a state, number first: "3 failed", "2 not started".
 * A count only: a cause ("review · zeta failed") has its own message.
 * `not_run`: waiting when the run ended.
 */
export function stateCount(s: Outcome | 'not_run', n: number): string {
  switch (s) {
    case 'done':
      return msg(str`${n} done`);
    case 'recovered':
      return msg(str`${n} done after retrying`);
    case 'partial':
      return msg(str`${n} partly done`);
    case 'failed':
      return msg(str`${n} failed`);
    case 'not_started':
      return msg(str`${n} not started`);
    case 'running':
      return msg(str`${n} running`);
    case 'asked':
      return msg(str`${n} waiting for an answer`);
    case 'waiting':
      return msg(str`${n} waiting`);
    case 'skipped':
      return msg(str`${n} skipped`);
    case 'cancelled':
      return msg(str`${n} cancelled`);
    case 'not_run':
      return msg(str`${n} not run`);
  }
}
