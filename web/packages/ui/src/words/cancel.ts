// Why the run cancelled a task (`PlanNode.cancelled`, from `cancels.jsonl`), and its cause, in words.
import type { CancelCause } from '@contraagent/api';
import { msg } from '@lit/localize';

/**
 * Why the run cancelled a task: `unawaited` in words, a reason flow code gave (`Pending.cancel`) as it is;
 * after ` | `, a cancel that a resume runs again (`redone`: its flow call had received a deferred, failed or partial
 * result before it); '' when the run did not cancel it.
 */
export function cancelReason(reason: string | null | undefined, cause?: CancelCause | null): string {
  if (!reason) return '';
  const why =
    reason === 'unawaited'
      ? msg('No flow call waited for it', {
          id: 'cancel-unawaited',
          desc: 'Why the run cancelled a task: it was called with cancel_unawaited=True, and no flow call waited for its result any longer',
        })
      : reason;
  if (cause !== 'redone') return why;
  const caused = msg('Runs again on a resume', {
    id: 'cancel-cause-redone',
    desc: 'The cause of a cancel: the flow call that cancelled the task had received a result that a resume redoes, a task not run, failed or partly done; so the cancel holds only in the invocation of the run that made it, and a resume runs the cancelled task again',
  });
  return `${why} | ${caused}`;
}
