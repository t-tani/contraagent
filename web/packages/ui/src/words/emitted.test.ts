import { describe, expect, it } from 'vitest';
import { noticeIdText, refusedText, refusedTip } from './emitted.js';

describe('refusedText', () => {
  it('names each refusal of a notice in its own words, after the state', () => {
    expect((['ended', 'full', 'long', 'reused'] as const).map(refusedText)).toEqual([
      'not sent | task ended',
      'not sent | notice limit',
      'not sent | length limit',
      'not sent | id reused',
    ]);
  });

  it('names the cap behind a refusal in its tooltip, and none for a refusal no cap made', () => {
    expect((['ended', 'full', 'long', 'reused'] as const).map(refusedTip)).toEqual(['', 'max_notices', 'max_notice_length', '']);
  });
});

describe('noticeIdText', () => {
  it('shows the id flow code gave a notice as it was given', () => {
    expect(noticeIdText('review-1')).toBe('id review-1');
  });
});
