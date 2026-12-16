// Why the run cancelled a task (`PlanNode.cancelled`, from `cancels.jsonl`), in words.
import { msg } from '@lit/localize';

/**
 * Why the run cancelled a task: `unawaited` in words, a reason flow code gave (`Pending.cancel`) as it is;
 * '' when the run did not cancel it.
 */
export function cancelReason(reason: string | null | undefined): string {
  if (!reason) return '';
  if (reason === 'unawaited')
    return msg('No flow call waited for it', {
      id: 'cancel-unawaited',
      desc: 'Why the run cancelled a task: it was called with cancellable=True, and no flow call waited for its result any longer',
    });
  return reason;
}
