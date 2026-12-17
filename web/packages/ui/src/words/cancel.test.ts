import { describe, expect, it } from 'vitest';
import { cancelReason } from './cancel.js';

describe('cancelReason', () => {
  it('names the cancel of a task no flow call waited for in words, and gives the reason of flow code as it is', () => {
    expect([cancelReason('unawaited'), cancelReason('the review found enough'), cancelReason(''), cancelReason(undefined)]).toEqual([
      'No flow call waited for it',
      'the review found enough',
      '',
      '',
    ]);
  });

  it('names a task that runs again after a resume as the cause of a cancel, and no cause of flow code', () => {
    expect([cancelReason('unawaited', 'redone'), cancelReason('unawaited', 'flow'), cancelReason('', 'redone')]).toEqual([
      'No flow call waited for it | Caused by a task that runs again after a resume',
      'No flow call waited for it',
      '',
    ]);
  });
});
