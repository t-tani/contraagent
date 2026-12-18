// Why the run cancelled a task (`PlanNode.cancelled`, from `cancels.jsonl`), and its cause, in words.
import type { CancelCause } from '@contraagent/api';
import { msg } from '@lit/localize';

/**
 * Why the run cancelled a task: `unawaited` in words, a reason flow code gave (`Pending.cancel`) as it is;
 * after ` | `, a cause that is not flow code's own choice (`redone`: a task that runs again after a resume); '' when the run
 * did not cancel it.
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
  const caused = msg('Caused by a task that runs again after a resume', {
    id: 'cancel-cause-redone',
    desc: 'The cause of a cancel: another task was not run, failed or was partly done, and a resume runs that task again; it made the flow stop waiting for the cancelled task, so the cancel holds only in the invocation of the run that made it',
  });
  return `${why} | ${caused}`;
}
