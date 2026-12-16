import { describe, expect, it } from 'vitest';
import { costFact, costText, costTip, costWords } from './cost.js';

describe('cost', () => {
  it('writes a cost every session reported as it is, and nothing to report as —', () => {
    expect(costText(1.2)).toBe('$1.20');
    expect(costText(1.2, 0)).toBe('$1.20');
    expect(costText(null)).toBe('—');
    expect(costTip(1.2)).toBe('');
    // A line leaves out a cost with nothing to report (a Python task).
    expect(costFact(null, 0)).toBe('');
    expect(costFact(0.05)).toBe('$0.050');
  });

  it('writes a cost no session reported as not reported, never as $0', () => {
    expect(costText(null, 2)).toBe('not reported');
    expect(costFact(undefined, 1)).toBe('not reported');
    expect(costWords(null, 2)).toEqual({
      value: 'not reported',
      rest: '',
      tip: 'Not reported: agent sessions that ended with no cost reported',
    });
  });

  it('writes the cost reported and how many sessions reported none, the number first', () => {
    expect(costText(1.2, 3)).toBe('$1.20 | 3 not reported');
    expect(costWords(1.2, 3)).toMatchObject({ value: '$1.20', rest: '3 not reported' });
    expect(costTip(1.2, 3)).toBe('Not reported: agent sessions that ended with no cost reported; the cost is the sum of the others');
    // A cost of 0 reported beside sessions that reported none is still a cost reported.
    expect(costText(0, 1)).toBe('$0 | 1 not reported');
  });
});
